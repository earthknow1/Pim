import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

// Nothing here opens a window or makes a sound. The voice only writes down what it is given.

@MainActor final class QuietVoice: SpokenVoice {
  private(set) var said: [String] = []
  private(set) var stops = 0
  private(set) var isSpeaking = false
  /// macOS ignores a stop until the sound has begun.
  var begins = true
  func speak(_ text: String) {
    said.append(text)
    isSpeaking = true
  }
  func stop() {
    stops += 1
    if begins { isSpeaking = false }
  }
  func end() { isSpeaking = false }
}

/// Somebody at a Mac with VoiceOver on.
@MainActor final class SpokenRoom {
  var voiceOverIsOn = true
  var voiceOverIsReading = false
  private(set) var questions = 0
  let voice = QuietVoice()
  let start = ContinuousClock.now
  var time: ContinuousClock.Instant
  private(set) lazy var spoken = SpokenResult(
    isOn: { [unowned self] in voiceOverIsOn },
    isReading: { [weak self] in await self?.read() == true }, voice: voice,
    now: { [unowned self] in time })

  init() { time = start }
  private func read() -> Bool {
    questions += 1
    return voiceOverIsReading
  }
  func say(_ text: String) -> Bool {
    voice.end()
    time = start
    return spoken.say(text)
  }
  /// Lets the time pass in steps of a tenth of a second, as the app does.
  func wait(from first: Int, to last: Int) async {
    for tenth in first...last { await pass(to: .milliseconds(100 * tenth)) }
  }
  func pass(to moment: Duration) async {
    time = start + moment
    spoken.advance()
    await spoken.question?.value
  }
  func key(at moment: Duration) {
    time = start + moment
    spoken.inputArrived()
  }
  /// The next pause of somebody who asked for something just now.
  func pause() async {
    time += .seconds(1)
    spoken.advance()
    await spoken.question?.value
  }
}

@Test @MainActor func pimSpeaksAfterAPauseAndAfterVoiceOver() async {
  let room = SpokenRoom()
  #expect(room.say("Replaced"))
  await room.wait(from: 1, to: 4)
  // Asking Core Audio is only worth it once the typing has paused.
  #expect(room.voice.said.isEmpty && room.questions == 0)
  room.voiceOverIsReading = true
  await room.wait(from: 5, to: 12)
  #expect(room.voice.said.isEmpty && room.questions == 8)
  room.voiceOverIsReading = false
  await room.wait(from: 13, to: 40)
  #expect(room.voice.said == ["Replaced"] && room.questions == 9)
}

@Test @MainActor func aKeyStopsPimAndMovesAWaitingSentenceToTheNextPause() async {
  let room = SpokenRoom()
  #expect(room.say("Replaced"))
  await room.wait(from: 1, to: 3)
  room.key(at: .milliseconds(350))
  await room.wait(from: 4, to: 8)
  #expect(room.voice.said.isEmpty)
  await room.wait(from: 9, to: 9)
  #expect(room.voice.said == ["Replaced"] && room.voice.isSpeaking)
  room.key(at: .seconds(1))
  #expect(!room.voice.isSpeaking)
  // Somebody who never pauses is not told about an old change.
  #expect(room.say("Replaced"))
  for tenth in 1...100 {
    room.key(at: .milliseconds(100 * tenth))
    await room.wait(from: tenth, to: tenth)
  }
  await room.wait(from: 101, to: 120)
  #expect(room.voice.said.count == 1)
}

/// Core Audio can take its time. The answer must not bring back what a key has moved.
@Test @MainActor func anAnswerThatCameTooLateSaysNothingAndIsNeverAskedForTwice() async throws {
  let voice = QuietVoice()
  let (delay, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  let start = ContinuousClock.now
  var time = start
  let spoken = SpokenResult(
    isOn: { true },
    isReading: {
      for await _ in delay {}
      return false
    }, voice: voice, now: { time })
  #expect(spoken.say("Replaced"))
  time = start + .milliseconds(500)
  spoken.advance()
  let late = try #require(spoken.question)
  time = start + .milliseconds(650)
  spoken.inputArrived()
  time = start + .milliseconds(1_200)
  spoken.advance()
  // Still the same question, although a key came and the next pause is over.
  try #require(spoken.question == late)
  // Release all readers. A duplicate must never consume the only reply and strand the first task.
  release.finish()
  await late.value
  #expect(voice.said.isEmpty && spoken.question == nil)
  spoken.advance()
  let fresh = try #require(spoken.question)
  await fresh.value
  #expect(voice.said == ["Replaced"])
  voice.end()
  // An answer that takes too long is no reason to talk about an old change.
  #expect(spoken.say("Replaced"))
  time += .seconds(1)
  spoken.advance()
  let expired = try #require(spoken.question)
  time += .seconds(9)
  await expired.value
  #expect(voice.said.count == 1)
}

/// Closing a gate while Core Audio is being asked drops the sentence, as an advance would.
@Test(arguments: [false, true]) @MainActor
func aSentenceWhoseGateClosesWhileAskingIsDropped(maySpeakCloses: Bool) async throws {
  let voice = QuietVoice()
  let (delay, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  let start = ContinuousClock.now
  var time = start
  var voiceOverIsOn = true
  var allowed = true
  let spoken = SpokenResult(
    isOn: { voiceOverIsOn },
    isReading: {
      for await _ in delay {}
      return false
    }, voice: voice, now: { time })
  spoken.maySpeak = { allowed }
  #expect(spoken.say("Replaced"))
  time = start + .milliseconds(500)
  spoken.advance()
  let blocked = try #require(spoken.question)
  if maySpeakCloses { allowed = false } else { voiceOverIsOn = false }
  // The answer arrives while the gate is closed.
  release.finish()
  await blocked.value
  #expect(voice.said.isEmpty && spoken.question == nil)
  // The gate opens again before the next pause. The old message is gone.
  if maySpeakCloses { allowed = true } else { voiceOverIsOn = true }
  time = start + .milliseconds(1_200)
  spoken.advance()
  if let question = spoken.question { await question.value }
  #expect(voice.said.isEmpty)
  // A fresh message at the next pause is still said.
  #expect(spoken.say("Fresh"))
  time += .milliseconds(500)
  spoken.advance()
  let fresh = try #require(spoken.question)
  await fresh.value
  #expect(voice.said == ["Fresh"])
}

/// macOS took 0.1 s to begin a sentence, ignored a stop before that and said all of it.
@Test @MainActor func aSentenceThatBeginsLateIsStoppedUntilItHasEnded() async {
  let room = SpokenRoom()
  room.voice.begins = false
  #expect(room.say("One"))
  await room.wait(from: 1, to: 5)
  #expect(room.voice.said == ["One"])
  room.key(at: .milliseconds(510))
  #expect(room.spoken.say("Two"))
  // The start takes longer than a second. Pim keeps asking and does not say the next sentence.
  await room.wait(from: 6, to: 25)
  #expect(room.voice.said == ["One"] && room.voice.isSpeaking && room.voice.stops > 15)
  room.voice.begins = true
  await room.wait(from: 26, to: 26)
  #expect(!room.voice.isSpeaking)
  await room.wait(from: 27, to: 27)
  #expect(room.voice.said == ["One", "Two"])
}

/// Core Audio reports an open output, and an open output can be silent for good.
@Test @MainActor func anOutputThatNeverClosesDoesNotSilencePim() async {
  let room = SpokenRoom()
  room.voiceOverIsReading = true
  #expect(room.say("Replaced"))
  await room.wait(from: 1, to: 29)
  #expect(room.voice.said.isEmpty)
  await room.wait(from: 30, to: 30)
  #expect(room.voice.said == ["Replaced"])

  // Once it was seen closed, open means that VoiceOver is reading, and Pim never talks over it.
  room.voiceOverIsReading = false
  #expect(room.say("One"))
  await room.wait(from: 1, to: 6)
  room.voiceOverIsReading = true
  #expect(room.say("Two"))
  await room.wait(from: 1, to: 120)
  #expect(room.voice.said == ["Replaced", "One"])
}

@Test @MainActor func pimSaysNothingWithoutVoiceOverOrWhereItMustNotSpeak() async {
  let room = SpokenRoom()
  room.voiceOverIsOn = false
  #expect(!room.say("Replaced"))
  room.voiceOverIsOn = true
  #expect(room.say("Replaced"))
  room.voiceOverIsOn = false
  await room.wait(from: 1, to: 6)
  room.voiceOverIsOn = true
  await room.wait(from: 7, to: 20)
  #expect(room.voice.said.isEmpty)
  // Dictation would write the words down, and a password field hides the keys that stop them.
  var allowed = true
  room.spoken.maySpeak = { allowed }
  #expect(room.say("Replaced"))
  allowed = false
  await room.wait(from: 1, to: 6)
  allowed = true
  await room.wait(from: 7, to: 20)
  #expect(room.voice.said.isEmpty)
  // A newer message or another app ends the wait.
  #expect(room.say("Replaced"))
  room.spoken.stop()
  await room.wait(from: 1, to: 20)
  #expect(room.voice.said.isEmpty)
}

/// Pim watches its own sentence to the end, with the timer of the app.
@Test(arguments: [false, true]) @MainActor
func aSentenceEndsWhenVoiceOverGoesOffOrAPasswordFieldOpens(password: Bool) async throws {
  let room = SpokenRoom()
  var allowed = true
  room.spoken.maySpeak = { allowed }
  #expect(room.say("Replaced"))
  room.time += .seconds(1)
  let deadline = ContinuousClock.now.advanced(by: .seconds(5))
  while !room.voice.isSpeaking, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(room.voice.isSpeaking)
  try await Task.sleep(for: .milliseconds(250))
  #expect(room.voice.isSpeaking)
  if password { allowed = false } else { room.voiceOverIsOn = false }
  while room.voice.isSpeaking, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(!room.voice.isSpeaking)
}

@Test(arguments: [AppLanguage.thai, .english]) @MainActor
func aSilentCorrectionIsSaidByPimWithVoiceOverAndPostedWithoutIt(language: AppLanguage) async {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  Preferences.setLanguage(language)
  let room = SpokenRoom()
  var posted: [String] = []
  let delegate = AppDelegate(
    messages: MessageLog(announce: { text, _ in posted.append(text) }), spokenResult: room.spoken)
  // A password field somewhere on this Mac must not decide the test.
  room.spoken.maySpeak = { true }
  let text = CommandStatus.replaced.message
  #expect(text == (language == .thai ? "แทนที่แล้ว" : "Replaced"))
  delegate.present(.announce(text))
  await room.pause()
  #expect(room.voice.said == [text] && posted.isEmpty)
  room.voiceOverIsOn = false
  delegate.present(.announce(text))
  await room.pause()
  #expect(room.voice.said == [text] && posted == [text])
}

/// Without its listener Pim sees no key that could stop the sentence.
@Test @MainActor func theAppSaysNothingWhileItCannotSeeTheKeys() async {
  let room = SpokenRoom()
  let input = InputMonitor(secureInputEnabled: { false })
  let delegate = AppDelegate(
    input: input, messages: MessageLog(announce: { _, _ in }), spokenResult: room.spoken)
  #expect(!input.isRunning && !input.paused)
  delegate.present(.announce("Replaced"))
  await room.pause()
  await room.pause()
  withExtendedLifetime(delegate) {
    #expect(room.voice.said.isEmpty && room.questions == 0)
  }
}

@Test @MainActor func theAppOfATestIsSilentAndDoesNotAskForVoiceOver() {
  var posted: [String] = []
  let delegate = AppDelegate(messages: MessageLog(announce: { text, _ in posted.append(text) }))
  delegate.present(.announce("Replaced"))
  #expect(posted == ["Replaced"])
}
