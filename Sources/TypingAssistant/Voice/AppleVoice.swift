import AVFoundation
import Speech

extension VoiceLanguage {
  var locale: Locale {
    switch self {
    case .system: Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
    case .thai: Locale(identifier: "th-TH")
    case .english: Locale(identifier: "en-US")
    }
  }
}

/// Before macOS 26, on-device recognition starts its text again after a pause. The result that closes
/// an utterance carries metadata, and the results after it hold only the next utterance.
struct AppleTranscript {
  private var finished = ""
  private var closed: (text: String, spoken: Range<TimeInterval>)?
  private var open: String?

  /// `spoken` is when a closed utterance was said, and nil while it is still open.
  mutating func add(_ text: String, spoken: Range<TimeInterval>?) -> String {
    if text.contains(where: { !$0.isWhitespace }) { open = text }
    if let open {
      if let closed {
        // The next result can correct the closed words instead of adding new ones. Its time
        // decides. Until it has one, the same words at the start count as the same utterance.
        let sameStart = Self.letters(open).hasPrefix(Self.letters(closed.text))
        let corrects =
          spoken.map {
            $0.lowerBound < closed.spoken.upperBound || ($0 == closed.spoken && sameStart)
          } ?? sameStart
        if !corrects {
          finished = joined(with: closed.text)
          self.closed = nil
        }
      }
      if let spoken {
        closed = (open, spoken)
        self.open = nil
      }
    } else if let spoken {
      closed?.spoken = spoken
    }
    return joined(with: open ?? closed?.text ?? "")
  }

  private func joined(with text: String) -> String {
    finished.isEmpty ? text : finished + " " + text
  }

  private static func letters(_ text: String) -> String {
    String(
      String.UnicodeScalarView(text.unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    ).lowercased()
  }
}

@MainActor final class AppleVoice {
  private let audio = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingOldest(1500))
  private var task: Task<Void, Never>?
  private var send: ((VoiceSpeechEvent) -> Void)?
  private var legacyTask: SFSpeechRecognitionTask?
  private var legacyRecognizer: SFSpeechRecognizer?
  private var transcript = AppleTranscript()

  func start(language: VoiceLanguage, onEvent: @escaping @MainActor (VoiceSpeechEvent) -> Void) {
    send = onEvent
    task = Task {
      do {
        if #available(macOS 26, *) {
          try await transcribe(language.locale)
        } else {
          try await transcribeLegacy(language.locale)
        }
      } catch  where Task.isCancelled {
      } catch {
        send?(.failure(error as? VoiceSpeechError ?? .recognitionFailed))
      }
    }
  }

  func append(_ samples: [Float]) {
    if case .dropped = audio.continuation.yield(samples) { send?(.failure(.recognitionFailed)) }
  }

  func finish() { audio.continuation.finish() }

  func cancel() {
    send = nil
    legacyTask?.cancel()
    legacyTask = nil
    legacyRecognizer = nil
    finish()
    task?.cancel()
    task = nil
  }

  static func onDeviceRequest() -> SFSpeechAudioBufferRecognitionRequest {
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    return request
  }

  static func authorizeLegacy() async throws {
    let allowed = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
    }
    if !allowed { throw VoiceSpeechError.speechPermission }
  }

  private func transcribeLegacy(_ locale: Locale) async throws {
    guard let recognizer = SFSpeechRecognizer(locale: locale),
      recognizer.supportsOnDeviceRecognition,
      let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
    else { throw VoiceSpeechError.languageUnavailable }
    let request = Self.onDeviceRequest()
    legacyRecognizer = recognizer
    legacyTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
      if let result {
        let heard = result.bestTranscription.formattedString
        let spoken = result.speechRecognitionMetadata.map {
          $0.speechStartTimestamp..<$0.speechStartTimestamp + max(0, $0.speechDuration)
        }
        let isFinal = result.isFinal
        Task { @MainActor [weak self] in
          guard let self else { return }
          let text = transcript.add(heard, spoken: spoken)
          send?(isFinal ? .final(text) : .partial(text))
        }
      } else if error != nil {
        Task { @MainActor [weak self] in self?.send?(.failure(.recognitionFailed)) }
      }
    }
    send?(.ready)
    for await chunk in audio.stream {
      try Task.checkCancellation()
      let length = AVAudioFrameCount(chunk.count)
      guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length),
        let pointer = buffer.floatChannelData?[0]
      else { throw VoiceSpeechError.recognitionFailed }
      buffer.frameLength = length
      pointer.update(from: chunk, count: chunk.count)
      request.append(buffer)
    }
    request.endAudio()
  }

  @available(macOS 26, *)
  private func transcribe(_ language: Locale) async throws {
    guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: language)
    else { throw VoiceSpeechError.languageUnavailable }
    let model = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [model]) {
      try Task.checkCancellation()
      try await request.downloadAndInstall()
    }
    let analyzer = SpeechAnalyzer(modules: [model])
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [model]),
      format.sampleRate == 16_000, format.channelCount == 1, format.commonFormat == .pcmFormatInt16
    else { throw VoiceSpeechError.languageUnavailable }
    try Task.checkCancellation()
    let inputs = audio.stream.compactMap { samples -> AnalyzerInput? in
      let count = AVAudioFrameCount(samples.count)
      guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
        let data = buffer.int16ChannelData?[0]
      else { return nil }
      buffer.frameLength = count
      for i in samples.indices {
        data[i] = Int16(clamping: Int(max(-1, min(1, samples[i])) * 32768))
      }
      return AnalyzerInput(buffer: buffer)
    }
    let results = Task {
      var confirmed = ""
      for try await result in model.results {
        try Task.checkCancellation()
        let segment = String(result.text.characters)
        let live = confirmed + segment
        if result.isFinal { confirmed = live }
        if !segment.isEmpty { send?(.partial(live)) }
      }
      return confirmed
    }
    defer { results.cancel() }
    do {
      send?(.ready)
      _ = try await analyzer.analyzeSequence(inputs)
      try Task.checkCancellation()
      try await analyzer.finalizeAndFinishThroughEndOfInput()
      let final = try await results.value
      send?(.final(final))
    } catch {
      await analyzer.cancelAndFinishNow()
      throw error
    }
  }
}
