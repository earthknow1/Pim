import AVFAudio
import AppKit
import CoreAudio

/// VoiceOver drops an announcement while its cursor is in another app. So with VoiceOver on, Pim
/// says a short sentence itself. Callers pass Pim's own copy, never text from a field.
@MainActor final class SpokenResult {
  typealias Instant = ContinuousClock.Instant

  private struct Waiting {
    let text: String
    let asked: Instant
    var lastInput: Instant
  }

  private let isOn: () -> Bool
  private let isReading: @Sendable () async -> Bool
  private let voice: any SpokenVoice
  private let now: () -> Instant
  /// False while speech would be written down by dictation, or while Pim sees no keys.
  var maySpeak: () -> Bool = { true }
  private var waiting: Waiting?
  /// Asks away from the main thread whether VoiceOver is reading. A question that nobody needs any
  /// more still keeps its place until it ends, so that two never run together.
  private(set) var question: Task<Void, Never>?
  private var needsAnswer = false
  private var sawSilence = false
  private var wantsSentence = false
  private lazy var check = RepeatingCheck(
    every: 0.1,
    while: { [weak self] in
      guard let self else { return false }
      return waiting != nil || voice.isSpeaking
    },
    check: { [weak self] in self?.advance() })

  /// Silent, and without a question to macOS. Only the app itself uses `voiceOver`.
  init(
    isOn: @escaping () -> Bool = { false },
    isReading: @escaping @Sendable () async -> Bool = { false },
    voice: any SpokenVoice = VoiceOverVoice(), now: @escaping () -> Instant = { .now }
  ) {
    self.isOn = isOn
    self.isReading = isReading
    self.voice = voice
    self.now = now
  }

  static func voiceOver() -> SpokenResult {
    SpokenResult(
      isOn: { NSWorkspace.shared.isVoiceOverEnabled },
      isReading: { await VoiceOverOutput.isOpen() })
  }

  /// False when VoiceOver is off, and then nothing is said.
  func say(_ text: String) -> Bool {
    stop()
    guard isOn() else { return false }
    waiting = Waiting(text: text, asked: now(), lastInput: now())
    check.update()
    return true
  }

  /// Runs while a sentence waits or is being said. Typing and VoiceOver come first.
  func advance() {
    guard isOn(), maySpeak() else {
      stop()
      return
    }
    if let waiting, now() - waiting.asked >= .seconds(10) { self.waiting = nil }
    // macOS ignores a stop that comes before the sentence has begun, so ask until it has ended.
    if voice.isSpeaking {
      if !wantsSentence { voice.stop() }
      return
    }
    guard let waiting, now() - waiting.lastInput >= .milliseconds(500), question == nil else {
      return
    }
    needsAnswer = true
    question = Task { [weak self, isReading] in
      let reading = await isReading()
      self?.answer(reading)
    }
  }

  private func answer(_ reading: Bool) {
    question = nil
    if !reading { sawSilence = true }
    guard needsAnswer, let waiting else { return }
    guard isOn(), maySpeak() else {
      stop()
      return
    }
    let age = now() - waiting.asked
    // An open output can be silent for good. It counts for long only once it was seen closed.
    if age >= .seconds(10) || reading && (sawSilence || age < .seconds(3)) { return }
    self.waiting = nil
    wantsSentence = true
    voice.speak(waiting.text)
    check.update()
  }

  /// A key or click ends a sentence, and one that has not begun waits for the next pause.
  func inputArrived() {
    waiting?.lastInput = now()
    endSentence()
  }

  /// Something newer happened, or the user went to another app.
  func stop() {
    waiting = nil
    endSentence()
  }

  private func endSentence() {
    needsAnswer = false
    wantsSentence = false
    if voice.isSpeaking { voice.stop() }
  }
}

@MainActor protocol SpokenVoice {
  /// From `speak` until the sentence is known to have ended.
  var isSpeaking: Bool { get }
  func speak(_ text: String)
  func stop()
}

/// The voice, rate and volume that the user chose for VoiceOver.
@MainActor final class VoiceOverVoice: NSObject, SpokenVoice, AVSpeechSynthesizerDelegate {
  // Created by the first sentence, so nobody without VoiceOver pays for it.
  private var synthesizer: AVSpeechSynthesizer?
  private var sentence: AVSpeechUtterance?
  /// The synthesizer itself says no until the sound begins, which can take a while.
  var isSpeaking: Bool { sentence != nil }

  func speak(_ text: String) {
    let sentence = AVSpeechUtterance(string: text)
    sentence.prefersAssistiveTechnologySettings = true
    let synthesizer = synthesizer ?? AVSpeechSynthesizer()
    synthesizer.delegate = self
    self.synthesizer = synthesizer
    self.sentence = sentence
    synthesizer.speak(sentence)
  }

  func stop() { synthesizer?.stopSpeaking(at: .immediate) }

  private func ended(_ id: ObjectIdentifier) {
    if let sentence, ObjectIdentifier(sentence) == id { self.sentence = nil }
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
  ) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in ended(id) }
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
  ) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in ended(id) }
  }
}

/// macOS does not say whether VoiceOver is speaking. Core Audio tells, without a permission, whether
/// a process has a sound output open. It answers with an error before macOS 14.2.
enum VoiceOverOutput {
  /// Finding the process and asking Core Audio can both wait, so they stay off the main thread.
  static func isOpen() async -> Bool {
    await Task.detached { isOpen(bundle: "com.apple.VoiceOver") }.value
  }

  static func isOpen(bundle: String) -> Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundle).contains {
      var pid = $0.processIdentifier
      let process = read(
        kAudioHardwarePropertyTranslatePIDToProcessObject,
        of: AudioObjectID(kAudioObjectSystemObject), given: &pid)
      guard let process, process != kAudioObjectUnknown else { return false }
      return read(kAudioProcessPropertyIsRunningOutput, of: process) == 1
    }
  }

  /// Both properties are 32 bits wide.
  private static func read(
    _ selector: AudioObjectPropertySelector, of object: AudioObjectID,
    given pid: UnsafeMutablePointer<pid_t>? = nil
  ) -> UInt32? {
    var address = AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(
      object, &address, pid == nil ? 0 : UInt32(MemoryLayout<pid_t>.size), pid, &size, &value)
    return status == noErr ? value : nil
  }
}
