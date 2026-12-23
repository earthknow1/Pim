import AVFoundation

struct VoiceMicrophone: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
}

@MainActor protocol VoiceDecoder: AnyObject {
  func append(_ samples: [Float])
  func finish()
  func cancel()
}

extension AppleVoice: VoiceDecoder {}
extension LomasubVoice: VoiceDecoder {}

struct VoiceActivity {
  private var quietFrames = 0
  mutating func timedOut(after samples: [Float]) -> Bool {
    if samples.contains(where: { abs($0) >= 0.003 }) {
      quietFrames = 0
    } else {
      quietFrames += samples.count
    }
    return quietFrames >= 30 * 16_000
  }
}

struct VoiceAudioChunk: Sendable {
  let time: CMTimeRange
  let samples: [Float]

  func samples(since edit: CMTime?) -> [Float] {
    guard let edit, edit > time.start else { return samples }
    guard edit < time.end else { return [] }
    let offset = (edit - time.start).convertScale(16_000, method: .roundTowardPositiveInfinity)
    return Array(samples.dropFirst(Int(offset.value)))
  }
}

@MainActor final class VoiceSpeechSession {
  typealias Audio = AsyncThrowingStream<VoiceAudioChunk, Error>
  typealias Recording = (stream: Audio, continuation: Audio.Continuation)
  typealias StartDecoder =
    @MainActor (
      @escaping @MainActor (VoiceSpeechEvent) -> Void
    ) -> any VoiceDecoder
  private let startDecoder: StartDecoder?
  private let capture: @MainActor (String?) async throws -> Recording
  private let assets: VoiceAssets
  private var preparingLocalSpeech = false
  private var decoder: (any VoiceDecoder)?
  private(set) var segment = 0
  private var segmentStart: CMTime?
  private static let restartBufferFrames = 16_000 * 150 / 1_000
  private var freshSamples: [Float] = []
  private var task: Task<Void, Never>?
  private var pending: ((VoiceSpeechEvent) -> Void)?
  private var continuation: Audio.Continuation?

  init(
    assets: VoiceAssets = .shared,
    capture: @escaping @MainActor (String?) async throws -> Recording = VoiceCapture.open,
    startDecoder: StartDecoder? = nil
  ) {
    self.assets = assets
    self.startDecoder = startDecoder
    self.capture = capture
  }

  func start(
    _ preferences: VoicePreferences, stopOnSilence: Bool = true,
    latestEdit: @escaping @MainActor () -> CMTime? = { nil },
    onFirstSamples: @escaping @MainActor () -> Void = {},
    onEvent: @escaping @MainActor (VoiceSpeechEvent) -> Void
  ) {
    cancel()
    guard preferences.enabled else { return }
    pending = onEvent
    let nativeEngine = startDecoder == nil ? preferences.engine : nil
    preparingLocalSpeech = nativeEngine == .lomasub && assets.beginUse()
    task = Task { [self] in
      do {
        try Task.checkCancellation()
        if nativeEngine == .lomasub && !preparingLocalSpeech {
          throw VoiceSpeechError.modelUnavailable
        }
        if #unavailable(macOS 26), nativeEngine == .apple {
          try await AppleVoice.authorizeLegacy()
          try Task.checkCancellation()
        }
        let recording = try await capture(preferences.microphoneID)
        defer { recording.continuation.finish() }
        try Task.checkCancellation()
        pending = nil
        @MainActor func makeDecoder() -> any VoiceDecoder {
          let current = segment
          let send: @MainActor (VoiceSpeechEvent) -> Void = { [weak self] event in
            guard self?.segment == current else { return }
            onEvent(event)
          }
          if let startDecoder { return startDecoder(send) }
          switch preferences.engine {
          case .apple:
            let apple = AppleVoice()
            apple.start(language: preferences.language, onEvent: send)
            return apple
          case .lomasub:
            let local = LomasubVoice(assets: assets)
            local.start(onEvent: send)
            return local
          }
        }
        @MainActor func resumeDecoding() {
          decoder = makeDecoder()
          decoder?.append(freshSamples)
          freshSamples = []
        }
        decoder = makeDecoder()
        releasePreparation()
        continuation = recording.continuation
        var activity = VoiceActivity()
        var receivedSamples = false
        for try await chunk in recording.stream {
          try Task.checkCancellation()
          if let edit = latestEdit(), edit != segmentStart { restartDecoder(at: edit) }
          let samples = chunk.samples(since: segmentStart)
          guard !samples.isEmpty else { continue }
          if !receivedSamples {
            receivedSamples = true
            onFirstSamples()
          }
          if stopOnSilence && activity.timedOut(after: samples) {
            onEvent(.silence)
            break
          }
          if let decoder {
            decoder.append(samples)
          } else {
            freshSamples += samples
            if freshSamples.count >= Self.restartBufferFrames { resumeDecoding() }
          }
        }
        if !Task.isCancelled {
          if decoder == nil, !freshSamples.isEmpty { resumeDecoding() }
          if let decoder { decoder.finish() } else { onEvent(.final("")) }
        }
      } catch  where Task.isCancelled {
      } catch {
        releasePreparation()
        pending = nil
        onEvent(.failure(error as? VoiceSpeechError ?? .microphoneUnavailable))
      }
    }
  }

  func restartDecoder(at edit: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
    guard edit != segmentStart else { return }
    resetDecoder()
    segmentStart = edit
  }

  private func resetDecoder() {
    segment += 1
    decoder?.cancel()
    decoder = nil
    freshSamples = []
  }

  @discardableResult func finish() -> Bool {
    releasePreparation()
    if let continuation {
      continuation.finish()
      return true
    }
    task?.cancel()
    task = nil
    let waiting = pending
    pending = nil
    waiting?(.final(""))
    return false
  }

  func cancel() {
    releasePreparation()
    pending = nil
    continuation?.finish()
    continuation = nil
    task?.cancel()
    task = nil
    resetDecoder()
    segmentStart = nil
  }

  private func releasePreparation() {
    if preparingLocalSpeech { assets.endUse() }
    preparingLocalSpeech = false
  }

  static func microphones() -> [VoiceMicrophone] {
    AVCaptureDevice.DiscoverySession(
      deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
    )
    .devices.filter { $0.isConnected && $0.hasMediaType(.audio) }
    .map { VoiceMicrophone(id: $0.uniqueID, name: $0.localizedName) }
  }
}
