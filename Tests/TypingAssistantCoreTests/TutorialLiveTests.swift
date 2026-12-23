import AVFoundation
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@MainActor private final class PracticeDecoder: VoiceDecoder {
  func append(_ samples: [Float]) {}
  func finish() {}
  func cancel() {}
}

@MainActor private func waitForPractice(_ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
  try #require(condition())
}

@Test @MainActor func tutorialLiveUsesCurrentInputAndRejectsLateResults() async throws {
  var pending: CheckedContinuation<String, Never>?
  var events = [DiagnosticEvent]()
  var inputs = [String]()
  var callbacks = [@MainActor (VoiceSpeechEvent) -> Void]()
  var audio = VoiceSpeechSession.Audio.makeStream()
  let speech = VoiceSpeechSession(
    capture: { _ in audio },
    startDecoder: { send in
      callbacks.append(send)
      return PracticeDecoder()
    })
  let live = TutorialLive(
    speech: speech, record: { events.append($0) },
    translate: { text in
      inputs.append(text)
      if text == "private draft" { return await withCheckedContinuation { pending = $0 } }
      return "private translation"
    })
  live.translate(" ", enabled: true)
  #expect(events.last?.status == "noText")
  live.translate("ignored", enabled: false)
  #expect(events.last?.status == "blocked")
  live.translate("private draft", enabled: true)
  try await waitForPractice { pending != nil }
  live.cancel()
  #expect(events.last?.status == "cancelled")
  live.translate("another message", enabled: true)
  try await waitForPractice { live.phase == .completed }
  pending?.resume(returning: "stale translation")
  await Task.yield()
  #expect(inputs == ["private draft", "another message"])
  #expect(live.output == "private translation")
  #expect(events.last?.status == CommandStatus.resultReady.rawValue)

  let preferences = VoicePreferences(enabled: true)
  live.startVoice(VoicePreferences(), prefix: "")
  #expect(callbacks.isEmpty && events.last?.status == "blocked")
  live.startVoice(preferences, prefix: "note ")
  try await waitForPractice { callbacks.count == 1 }
  audio.continuation.yield([0.1])
  try await waitForPractice { live.phase == .listening }
  callbacks[0](.partial("private"))
  #expect(live.output == "note private")
  live.stopVoice()
  #expect(live.phase == .finishing)
  callbacks[0](.final("private speech"))
  #expect(live.output == "note private speech" && live.phase == .completed)
  #expect(events.last?.status == "recognized")
  audio = VoiceSpeechSession.Audio.makeStream()
  live.startVoice(preferences, prefix: "")
  try await waitForPractice { callbacks.count == 2 }
  live.cancel()
  callbacks[1](.final("stale voice"))
  #expect(live.phase == .idle && live.output == nil)
  #expect(events.last?.status == "cancelled")
  let log = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
  #expect(!log.contains("private") && !log.contains("another message"))
}

@Test @MainActor func tutorialLiveClearsPartialSpeechOutputOnFailureAndEmptyFinal() async throws {
  var audio = VoiceSpeechSession.Audio.makeStream()
  var callbacks = [@MainActor (VoiceSpeechEvent) -> Void]()
  let speech = VoiceSpeechSession(
    capture: { _ in audio },
    startDecoder: { send in
      callbacks.append(send)
      return PracticeDecoder()
    })
  let live = TutorialLive(
    speech: speech, record: { _ in }, translate: { _ in throw CancellationError() })
  defer { live.cancel() }
  let preferences = VoicePreferences(enabled: true)

  live.startVoice(preferences, prefix: "note ")
  try await waitForPractice { callbacks.count == 1 }
  audio.continuation.yield([0.1])
  try await waitForPractice { live.phase == .listening }
  callbacks[0](.partial("partial"))
  #expect(live.output == "note partial")
  callbacks[0](.failure(.recognitionFailed))
  #expect(live.output == nil)
  guard case .failed = live.phase else {
    Issue.record("Expected voice failure")
    return
  }

  audio = VoiceSpeechSession.Audio.makeStream()
  live.startVoice(preferences, prefix: "")
  try await waitForPractice { callbacks.count == 2 }
  audio.continuation.yield([0.1])
  try await waitForPractice { live.phase == .listening }
  callbacks[1](.partial("draft"))
  #expect(live.output == "draft")
  callbacks[1](.final(""))
  #expect(live.output == nil)
  guard case .failed = live.phase else {
    Issue.record("Expected empty speech failure")
    return
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PIM_TUTORIAL_AUDIO"] != nil))
@MainActor func tutorialRecognizesAudioWithLomasub() async throws {
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["PIM_LOMASUB_HELPER"]))
  let file = try AVAudioFile(
    forReading: URL(fileURLWithPath: try #require(env["PIM_TUTORIAL_AUDIO"])))
  let buffer = try #require(
    AVAudioPCMBuffer(
      pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
  try file.read(into: buffer)
  let samples = Array(
    UnsafeBufferPointer(
      start: try #require(buffer.floatChannelData?[0]), count: Int(buffer.frameLength)))
  let source = VoiceSpeechSession.Audio.makeStream()
  let speech = VoiceSpeechSession(
    capture: { _ in source },
    startDecoder: { send in
      let decoder = LomasubVoice(helper: helper)
      decoder.start(onEvent: send)
      return decoder
    })
  let live = TutorialLive(
    speech: speech, record: { _ in }, translate: { _ in throw CancellationError() })
  defer { live.cancel() }
  live.startVoice(VoicePreferences(enabled: true, engine: .lomasub), prefix: "")
  source.continuation.yield(samples)
  try await waitForPractice { live.phase == .listening }
  live.stopVoice()
  for _ in 0..<170 where live.phase.busy { try await Task.sleep(for: .milliseconds(100)) }
  #expect(live.phase == .completed)
  #expect(live.output?.contains("พรุ่งนี้") == true || live.output?.contains("ประชุม") == true)
}
