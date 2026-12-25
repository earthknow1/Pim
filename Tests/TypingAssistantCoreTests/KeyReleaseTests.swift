import AppKit
import Testing
import TypingAssistantCore
import os

@testable import TypingAssistant

// Something happens while a key is held or while a press still waits. Found by the random orders in
// RandomKeyTests.swift, RandomCapsLockTests.swift and RandomUndoKeyTests.swift.
//
// The app must see both halves of a press or neither. A remote desktop or a game goes on with a key
// until it sees the release.

@Test @MainActor func theAppGetsTheReleaseOfAnEscapeThatItGot() throws {
  let keyboard = VoiceKeyboard(shortcuts: nil)
  try #require(keyboard.send(.keyDown, 53))
  // A translation starts before the finger is up.
  keyboard.input.dismissesAIOnEscape = true
  #expect(!keyboard.send(.keyDown, 53, repeated: true))
  #expect(keyboard.send(.keyUp, 53))
  // The next Escape is for the translation, both halves of it.
  #expect(!keyboard.send(.keyDown, 53))
  keyboard.input.dismissesAIOnEscape = false
  #expect(!keyboard.send(.keyUp, 53))
}

@Test @MainActor func aDictationKeyStaysWithPimUntilItIsReleased() throws {
  let chord = Shortcut(key: 2, flags: .maskControl)
  let keyboard = VoiceKeyboard(
    shortcuts: VoiceShortcuts(hold: .fn, twice: .fn, single: chord, followsHold: false))
  try #require(!keyboard.send(.keyDown, 2, .maskControl))
  // Quick Actions opens before the finger is up.
  keyboard.input.quickMode = .menu
  #expect(!keyboard.send(.keyDown, 2, repeated: true))
  #expect(!keyboard.send(.keyUp, 2))
}

@Test(arguments: [36, 48, 76, 123, 124]) @MainActor
func theAppGetsTheReleaseOfAKeyThatWasHeldWhenAChooserOpened(key: CGKeyCode) throws {
  let keyboard = VoiceKeyboard(shortcuts: nil)
  try #require(keyboard.send(.keyDown, key))
  keyboard.input.quickMode = .menu
  // The chooser keeps the repeats from the app, where they would replace the selection.
  #expect(!keyboard.send(.keyDown, key, repeated: true))
  #expect(keyboard.send(.keyUp, key))
}

@Test @MainActor func theAppGetsTheReleaseOfAKeyThatRepeatedInADraft() throws {
  let keyboard = VoiceKeyboard(shortcuts: nil)
  try #require(keyboard.send(.keyDown, 48))
  // The draft gets the keyboard while the key is held, and closes again before the finger is up.
  keyboard.input.quickMode = .editor
  #expect(keyboard.send(.keyDown, 48, repeated: true))
  keyboard.input.quickMode = nil
  #expect(keyboard.send(.keyUp, 48))
}

@Test @MainActor func anEscapeThatPimTookStaysOutOfTheNextApp() throws {
  let keyboard = VoiceKeyboard(shortcuts: nil)
  keyboard.input.activateApp(enabled: true, bundle: "test.first")
  keyboard.input.dismissesAIOnEscape = true
  try #require(!keyboard.send(.keyDown, 53))
  keyboard.input.dismissesAIOnEscape = false
  keyboard.input.activateApp(enabled: true, bundle: "test.second")
  // There it would close a dialog that the user has not even seen.
  #expect(!keyboard.send(.keyDown, 53, repeated: true))
  #expect(!keyboard.send(.keyUp, 53))
}

/// The first press still waits for the app to name its text field. That answer, a second press and
/// a click on another word can arrive together when Pim was busy.
@Test(arguments: [1, 2]) @MainActor
func aClickStopsEveryFixThatStillWaits(presses: Int) async throws {
  let h = SessionHarness("wmp l;ylfu")
  defer { h.close() }
  let settings = Settings(switchesKeyboardForManual: false)
  var answer: CheckedContinuation<Void, Never>?
  h.prepareTarget = { await withCheckedContinuation { answer = $0 } }
  var fixes = [h.session.handle(.layout, settings: settings)]
  try await h.waitUntil { answer != nil }
  h.prepareTarget = {}
  answer?.resume()
  if presses == 2 { fixes.append(h.session.handle(.layout, settings: settings)) }
  h.range = NSRange(location: 3, length: 0)
  h.session.contextChanged()
  for fix in fixes { await fix.value }
  #expect(h.text == "wmp l;ylfu")
}

/// A busy Mac can put the lock back after the finger is up.
@Test(arguments: [20, 90]) @MainActor
func capsLockShortcutWorksAgainWithShiftStillDown(putBackAfter: Int) async throws {
  let restore = preserveDefaults(["shortcut.layout", "voice"])
  defer { restore() }
  try #require(Preferences.save(Shortcut(key: 57, flags: .maskShift), for: .layout))
  let wanted = OSAllocatedUnfairLock(initialState: [Bool]())
  let monitor = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil },
    readCapsLock: { false }, restoreCapsLock: { on in wanted.withLock { $0.append(on) } })
  var actions: [ShortcutAction] = []
  monitor.onAction = { actions.append($0) }
  let start = ContinuousClock.now
  func report(locked: Bool, after time: Int) throws {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 57, keyDown: true))
    event.type = .flagsChanged
    event.flags = locked ? [.maskShift, .maskAlphaShift] : .maskShift
    #expect(monitor.handle(.flagsChanged, event, now: start + .milliseconds(time)) == nil)
  }
  // The press turns the lock on, macOS turns it off again, and the finger goes up after 60 ms.
  try report(locked: true, after: 0)
  if putBackAfter < 60 {
    try report(locked: false, after: putBackAfter)
    try report(locked: false, after: 60)
  } else {
    try report(locked: true, after: 60)
    try report(locked: false, after: putBackAfter)
  }
  try report(locked: true, after: 200)
  await drainInputQueue()
  #expect(actions == [.layout, .layout])
  #expect(wanted.withLock { $0 } == [false, false])
}
