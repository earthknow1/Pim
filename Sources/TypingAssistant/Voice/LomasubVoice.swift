import Accelerate
import Foundation

/// One isolated MLX worker per utterance. The pipe never receives a file path
/// for audio, and its stderr cannot enter diagnostics.
private final class LomasubWorker: Sendable {
  private let process = Process()
  private let writer: FileHandle
  private let reader: FileHandle

  init(helper: URL, model: URL) throws {
    let input = Pipe()
    let output = Pipe()
    writer = input.fileHandleForWriting
    reader = output.fileHandleForReading
    process.executableURL = helper
    process.arguments = [model.path]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
      throw VoiceSpeechError.recognitionFailed
    }
    try process.run()
  }

  func abort() {
    // SIGTERM may be ignored by a process launched from Pim.
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
  }

  private func read(_ count: Int) throws -> Data {
    var bytes = Data()
    while bytes.count < count {
      guard let data = try reader.read(upToCount: count - bytes.count), !data.isEmpty else {
        throw VoiceSpeechError.recognitionFailed
      }
      bytes.append(data)
    }
    return bytes
  }

  func waitUntilReady() async throws {
    guard try read(4) == Data("PIM1".utf8) else { throw VoiceSpeechError.recognitionFailed }
  }

  func transcribe(_ samples: [Float]) async throws -> String {
    var size = UInt32(samples.count).littleEndian
    try writer.write(contentsOf: withUnsafeBytes(of: &size) { Data($0) })
    try writer.write(contentsOf: samples.withUnsafeBytes { Data($0) })
    let length = try read(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    guard length <= 65_536 else { throw VoiceSpeechError.recognitionFailed }
    return String(data: try read(Int(length)), encoding: .utf8) ?? ""
  }
}

/// Accepts 16 kHz mono Float PCM while the model starts up.
@MainActor final class LomasubVoice {
  private let assets: VoiceAssets
  private var ownsAssets = false
  private let helper: URL
  private let timeout: Duration
  private var callback: (@MainActor (VoiceSpeechEvent) -> Void)?
  private var worker: LomasubWorker?
  private var task: Task<Void, Never>?
  private var deadline: Task<Void, Never>?
  private var samples: [Float] = []
  private var finishing = false
  private var submitted = 0
  private var latest = ""
  private var committed = ""
  private var overlaps = false
  private var acceptedSpan = 0

  init(
    assets: VoiceAssets = .shared,
    helper: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/PimLomasub"),
    timeout: Duration = .seconds(15)
  ) {
    self.assets = assets
    self.helper = helper
    self.timeout = timeout
  }

  private func armDeadline() {
    deadline?.cancel()
    deadline = Task { [weak self, timeout] in
      do { try await Task.sleep(for: timeout) } catch { return }
      self?.complete(.failure(.recognitionFailed))
    }
  }

  func start(onEvent: @escaping @MainActor (VoiceSpeechEvent) -> Void) {
    cancel()
    callback = onEvent
    ownsAssets = assets.beginUse()
    guard ownsAssets else {
      complete(.failure(.modelUnavailable))
      return
    }
    armDeadline()
    task = Task {
      do {
        let model = try await assets.verifiedDirectory()
        try Task.checkCancellation()
        let child = try LomasubWorker(helper: helper, model: model)
        worker = child
        try await child.waitUntilReady()
        try Task.checkCancellation()
        deadline?.cancel()
        task = nil
        onEvent(.ready)
        submit()
      } catch {
        if !Task.isCancelled { complete(.failure(.modelUnavailable)) }
      }
    }
  }

  func append(_ chunk: [Float]) {
    guard callback != nil, !finishing else { return }
    samples.append(contentsOf: chunk)
    submit()
  }

  func finish() {
    finishing = true
    submit()
  }

  func cancel() {
    callback = nil
    deadline?.cancel()
    deadline = nil
    task?.cancel()
    task = nil
    worker?.abort()
    worker = nil
    if ownsAssets { assets.endUse() }
    ownsAssets = false
    samples = []
    finishing = false
    submitted = 0
    latest = ""
    committed = ""
    overlaps = false
    acceptedSpan = 0
  }

  private func complete(_ event: VoiceSpeechEvent) {
    let receive = callback
    cancel()
    receive?(event)
  }

  private func joined(_ text: String) -> String {
    if text.isEmpty { return latest }
    if committed.isEmpty { return text }
    if overlaps {
      let tail = committed.suffix(40)
      for length in stride(from: min(tail.count, text.count), through: 2, by: -1) {
        if tail.suffix(length).elementsEqual(text.prefix(length)) {
          return committed + text.dropFirst(length)
        }
      }
    }
    let needsSpace = committed.last?.isWhitespace != true && text.first?.isWhitespace != true
    return committed + (needsSpace ? " " : "") + text
  }

  /// Prefer a 320 ms pause. During uninterrupted speech, overlap half a second
  /// at the quietest 80 ms between seconds 14 and 17, as in the MLX evaluation.
  private func segment() -> (count: Int, overlap: Int) {
    let count = min(samples.count, 20 * 16_000)
    guard count >= 10 * 16_000 else { return (count, 0) }
    let energies = samples.withUnsafeBufferPointer { audio in
      (0..<(count / 320)).map { index -> Float in
        var rms: Float = 0
        vDSP_rmsqv(audio.baseAddress! + index * 320, 1, &rms, 320)
        return rms
      }
    }
    let threshold = max(0.003, min(0.014, energies.sorted()[energies.count * 85 / 100] * 0.14))
    var end = energies.count
    for i in energies.indices.reversed() {
      if energies[i] >= threshold { end = i }
      if end >= 400 && end - i >= 16 { return ((end - 8) * 320, 0) }
    }
    guard count >= 18 * 16_000 else { return (count, 0) }
    var best = Float.infinity
    var cut = 700
    for i in 700...866 {
      let energy = energies[i..<(i + 4)].reduce(0, +)
      if energy < best {
        best = energy
        cut = i + 2
      }
    }
    return (cut * 320, 8000)
  }

  private func submit() {
    guard let worker, task == nil else { return }
    if finishing && submitted == samples.count {
      complete(.final(latest))
      return
    }
    // Coalesce input received during a decode instead of queuing old hypotheses.
    guard finishing || samples.count - submitted >= 8000 else { return }
    let (count, overlap) = segment()
    let split = count < samples.count
    let frame = Array(samples.prefix(count))
    submitted = frame.count
    armDeadline()
    task = Task {
      do {
        // V2 rejects near-silence and clips of 150 ms or less before MLX.
        let audible = frame.count > 2400 && frame.contains(where: { abs($0) >= 0.002 })
        let raw = audible ? try await worker.transcribe(frame) : ""
        try Task.checkCancellation()
        deadline?.cancel()
        let text = joined(raw)
        let changed = text != latest
        if changed { latest = text }
        if split {
          let rejectedShorterSplit = raw.isEmpty && acceptedSpan > frame.count
          committed = latest
          overlaps = rejectedShorterSplit ? false : overlap > 0
          samples.removeFirst(rejectedShorterSplit ? acceptedSpan : frame.count - overlap)
          submitted = 0
          acceptedSpan = 0
        } else if !raw.isEmpty {
          acceptedSpan = frame.count
        }
        task = nil
        if finishing && submitted == samples.count {
          complete(.final(latest))
          return
        }
        if changed && !finishing { callback?(.partial(text)) }
        submit()
      } catch {
        if !Task.isCancelled { complete(.failure(.recognitionFailed)) }
      }
    }
  }
}
