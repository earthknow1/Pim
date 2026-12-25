import AppKit
import CoreMedia
import Testing

@testable import TypingAssistant

/// One dictation with a microphone and a decoder that are not real. Sounds are only written down.
@MainActor private final class Dictation {
  final class Decoder: VoiceDecoder {
    var samples: [Float] = []
    func append(_ samples: [Float]) { self.samples += samples }
    func finish() {}
    func cancel() {}
  }

  let microphone = VoiceSpeechSession.Audio.makeStream()
  let decoder = Decoder()
  var isOpen = false
  var sounds: [DictationSounds.Sound] = []
  /// Where macOS is in the sound, nil when it does not play.
  var position: TimeInterval? = 0
  var stopped = false
  private(set) var controller: VoiceController!

  init(voiceOver: Bool, plays: Bool = true) {
    let speech = VoiceSpeechSession(
      capture: { [microphone] _ in microphone },
      startDecoder: { [unowned self] _ in
        isOpen = true
        return decoder
      })
    controller = VoiceController(
      field: TestField("draft"), speech: speech, mayWrite: { true }, record: { _ in },
      statusChanged: { _ in }, failure: { Issue.record("Unexpected \($0)") },
      sounds: DictationSounds(
        isOn: { voiceOver },
        play: { [unowned self] in
          sounds.append($0)
          guard plays else { return nil }
          return DictationSounds.Playing(
            position: { [unowned self] in position }, stop: { [unowned self] in stopped = true })
        }))
  }

  func start() async throws {
    controller.start(VoicePreferences(enabled: true))
    try await until { self.isOpen }
  }
  func hear(_ value: Float, at time: CMTime, tenths: Int) {
    microphone.continuation.yield(
      VoiceAudioChunk(
        time: CMTimeRange(start: time, duration: CMTime(value: Int64(tenths), timescale: 10)),
        samples: Array(repeating: value, count: 1_600 * tenths)))
  }
  func until(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !condition(), ContinuousClock.now < deadline { await Task.yield() }
    try #require(condition())
  }
}

private func now() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
private func seconds(_ value: Double) -> CMTime {
  CMTime(seconds: value, preferredTimescale: 16_000)
}

/// Gives the session the time to take what is in the microphone's stream.
@MainActor private func settle() async { for _ in 0..<20 { await Task.yield() } }

@Test(arguments: [false, true]) @MainActor
func theDecoderNeverHearsTheSoundThatStartsDictation(isLate: Bool) async throws {
  let dictation = Dictation(voiceOver: true)
  defer { dictation.controller.interrupt() }
  try await dictation.start()
  dictation.hear(0.1, at: now(), tenths: 1)
  try await dictation.until { dictation.sounds == [.start] }
  if isLate { try await Task.sleep(for: .milliseconds(300)) }
  // macOS only begins now. The first 40 ms are audible.
  for position in [0, 0.01, 0.05, 0.09] {
    dictation.position = position
    dictation.hear(0.1, at: now(), tenths: 1)
    await settle()
  }
  #expect(dictation.decoder.samples.isEmpty)
  dictation.position = 0.1
  let before = now()
  // Half of this buffer was recorded while the sound could still be heard.
  dictation.hear(0.2, at: before - seconds(0.1), tenths: 2)
  try await dictation.until { !dictation.decoder.samples.isEmpty }
  let after = now()
  let kept = Double(dictation.decoder.samples.count) / 16_000
  #expect(kept <= 0.1 + 0.001 && kept >= 0.1 - (after - before).seconds - 0.001)
  dictation.hear(0.3, at: now() + seconds(0.2), tenths: 1)
  try await dictation.until { dictation.decoder.samples.last == 0.3 }
  #expect(!dictation.decoder.samples.contains(0.1) && !dictation.stopped)
  dictation.controller.finish()
  #expect(dictation.sounds == [.start, .stop])
}

@Test @MainActor func aSoundThatDoesNotPlayCostsNoWords() async throws {
  let dictation = Dictation(voiceOver: true, plays: false)
  defer { dictation.controller.interrupt() }
  try await dictation.start()
  dictation.hear(0.1, at: now(), tenths: 1)
  dictation.hear(0.2, at: now(), tenths: 1)
  try await dictation.until { dictation.decoder.samples.count == 3_200 }
}

@Test @MainActor func aSoundThatNeverBeginsIsTakenBackAfterASecond() async throws {
  let dictation = Dictation(voiceOver: true)
  defer { dictation.controller.interrupt() }
  try await dictation.start()
  dictation.hear(0.1, at: now(), tenths: 1)
  try await dictation.until { dictation.sounds == [.start] }
  try await Task.sleep(for: .milliseconds(1_050))
  #expect(!dictation.stopped && dictation.decoder.samples.isEmpty)
  dictation.hear(0.2, at: now(), tenths: 1)
  dictation.hear(0.3, at: now() + seconds(0.1), tenths: 1)
  try await dictation.until { dictation.decoder.samples.last == 0.3 }
  #expect(dictation.stopped)
}

@Test @MainActor func dictationWithoutVoiceOverMakesNoSoundAndLosesNothing() async throws {
  let dictation = Dictation(voiceOver: false)
  defer { dictation.controller.interrupt() }
  try await dictation.start()
  dictation.hear(0.1, at: now(), tenths: 1)
  dictation.hear(0.2, at: now(), tenths: 1)
  try await dictation.until { dictation.decoder.samples.count == 3_200 }
  dictation.controller.finish()
  #expect(dictation.sounds.isEmpty)
}

@Test @MainActor func soundsMarkOnlyTheTimeInWhichPimListens() async throws {
  // Escape, another app or an error ends it without the last step.
  let interrupted = Dictation(voiceOver: true)
  try await interrupted.start()
  interrupted.hear(0.1, at: now(), tenths: 1)
  try await interrupted.until { interrupted.sounds == [.start] }
  // Moving the caret starts the decoder again while Pim still listens.
  interrupted.controller.handle(.edit, preferences: VoicePreferences(enabled: true))
  #expect(interrupted.sounds == [.start])
  interrupted.controller.interrupt()
  #expect(interrupted.sounds == [.start, .stop])
  // The microphone never gave a sound.
  let silent = Dictation(voiceOver: true)
  try await silent.start()
  silent.controller.interrupt()
  #expect(silent.sounds.isEmpty)
}

@Test(arguments: DictationSounds.Sound.allCases) @MainActor
func everyDictationSoundComesWithMacOS(sound: DictationSounds.Sound) {
  // Loaded only, never played.
  #expect(NSSound(named: sound.rawValue) != nil)
}
