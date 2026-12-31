import AppKit
import Foundation
import Testing
import TypingAssistantCore
import os

@testable import TypingAssistant

/// Synthetic CGEvents do not depend on the Mac's lock screen or mutate its Caps Lock state.
@MainActor private func simulatedInputMonitor(
  isOwnAppFrontmost: @escaping @MainActor () -> Bool = { false },
  readCapsLock: @escaping @MainActor () -> Bool = { false },
  restoreCapsLock: @escaping @Sendable (Bool) -> Void = { _ in }
) -> InputMonitor {
  InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: isOwnAppFrontmost,
    readCapsLock: readCapsLock, restoreCapsLock: restoreCapsLock)
}

@MainActor func drainInputQueue() async {
  await withCheckedContinuation { continuation in
    DispatchQueue.main.async { continuation.resume() }
  }
}

/// The settings saved for this app. A framework can register its own defaults at any time, as
/// Metal does when a window first draws, and those are not a change that a test made.
private func savedDefaults() -> [String: Any] {
  CFPreferencesCopyMultiple(
    nil, kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    as? [String: Any] ?? [:]
}

/// Restores the Settings keys a test changed, including keys absent before the test.
/// A key that the test changed without naming it here would change every later test.
@MainActor func preserveDefaults(_ keys: [String]) -> @MainActor () -> Void {
  let defaults = UserDefaults.standard
  let before = savedDefaults()
  return {
    for key in keys {
      if let value = before[key] {
        defaults.set(value, forKey: key)
      } else {
        defaults.removeObject(forKey: key)
      }
    }
    let after = savedDefaults()
    for key in Set(before.keys).union(after.keys).sorted()
    where before[key] as? NSObject != after[key] as? NSObject
      && !["NS", "Apple", "com.apple."].contains(where: { key.hasPrefix($0) })
    {
      Issue.record("This test also changes \(key). Add it to preserveDefaults.")
    }
  }
}

let featureKeys = ["aiEnabled", "captureTextEnabled", "checkEnglishEnabled", "voice"]

@MainActor func turnOn(_ features: OptionalFeature...) {
  for feature in features {
    switch feature {
    case .ai: Preferences.setAIEnabled(true)
    case .captureText: Preferences.setCaptureTextEnabled(true)
    case .check: Preferences.setChecksEnglish(true)
    case .voice:
      var voice = Preferences.voice()
      voice.enabled = true
      Preferences.setVoice(voice)
    }
  }
}

@Test @MainActor func aSettingThatATestForgetsToRestoreIsReported() {
  let key = "forgotten.\(UUID().uuidString)"
  defer { UserDefaults.standard.removeObject(forKey: key) }
  withKnownIssue {
    let restore = preserveDefaults(["appLanguage"])
    UserDefaults.standard.set(true, forKey: key)
    restore()
  } matching: {
    $0.comments.contains { $0.rawValue.contains(key) }
  }
}

@Test @MainActor func aDefaultThatAFrameworkRegistersIsNotReported() {
  let defaults = UserDefaults.standard
  let domain = UserDefaults.registrationDomain
  let registered = defaults.volatileDomain(forName: domain)
  defer { defaults.setVolatileDomain(registered, forName: domain) }
  let key = "registered.\(UUID().uuidString)"
  let restore = preserveDefaults(["appLanguage"])
  defaults.register(defaults: [key: true])
  #expect(defaults.bool(forKey: key))
  restore()
}

@Test @MainActor func aiPreferenceKeepsLegacyKeyAndSupportsTranslationAndRewrite() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let shortcut = Shortcut(key: 8, flags: [.maskControl, .maskCommand])
  #expect(!Preferences.aiEnabled(defaults: defaults))
  defaults.set(true, forKey: "aiEnabled")
  #expect(Preferences.aiEnabled(defaults: defaults))
  defaults.set(false, forKey: "aiEnabled")
  defaults.set(try JSONEncoder().encode(shortcut), forKey: "shortcut.translation")
  #expect(!Preferences.aiEnabled(defaults: defaults))
  #expect(Preferences.shortcut(.translation, defaults: defaults) == shortcut)
  #expect(
    Preferences.shortcut(.rewrite, defaults: defaults)
      == Shortcut(key: 25, flags: [.maskControl, .maskAlternate, .maskCommand]))
  #expect(ShortcutAction(rawValue: "createPrompt") == nil)
  #expect(ShortcutAction(rawValue: "selectionLayout") == nil)
  #expect(ShortcutAction(rawValue: "accept") == nil)
  #expect(ShortcutAction(rawValue: "mode") == nil)
}

@Test @MainActor func primaryShortcutDefaultsToShiftBackspaceAndIgnoresKeyRepeat() async {
  let defaults = UserDefaults.standard
  let restore = preserveDefaults(["shortcut.layout"])
  defer { restore() }
  defaults.removeObject(forKey: "shortcut.layout")
  #expect(Preferences.shortcut(.layout) == Shortcut(key: 51, flags: .maskShift))
  let monitor = simulatedInputMonitor()
  var received: [ShortcutAction] = []
  monitor.onAction = { action in received.append(action) }
  let event = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true)!
  event.flags = .maskShift
  #expect(monitor.handle(.keyDown, event) == nil)
  event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
  #expect(monitor.handle(.keyDown, event) == nil)
  #expect(monitor.handle(.keyUp, event) == nil)
  await drainInputQueue()
  #expect(received == [.layout])
}

@Test(arguments: [false, true]) @MainActor
func shortcutKeepsBackspaceUntilReleaseEvenWhenShiftLiftsFirst(switchApp: Bool) async throws {
  let restore = preserveDefaults(["shortcut.layout", "voice"])
  defer { restore() }
  Preferences.setVoice(VoicePreferences())
  UserDefaults.standard.removeObject(forKey: "shortcut.layout")
  let monitor = simulatedInputMonitor()
  var actions: [ShortcutAction] = []
  monitor.onAction = { actions.append($0) }
  let backspace = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true))
  let shift = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 56, keyDown: false))
  backspace.flags = .maskShift
  #expect(monitor.handle(.keyDown, backspace) == nil)
  shift.flags = []
  #expect(monitor.handle(.flagsChanged, shift) != nil)
  if switchApp {
    await drainInputQueue()
    monitor.activateApp(enabled: true, bundle: "test.editor")
  }
  backspace.flags = []
  backspace.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
  #expect(monitor.handle(.keyDown, backspace) == nil)
  backspace.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
  #expect(monitor.handle(.keyUp, backspace) == nil)

  // A fresh Backspace belongs to the editor, even if Shift is pressed before key-up.
  #expect(monitor.handle(.keyDown, backspace) != nil)
  backspace.flags = .maskShift
  #expect(monitor.handle(.keyUp, backspace) != nil)
  await drainInputQueue()
  #expect(actions == [.layout])
}

@Test @MainActor func customCaptureShortcutDoesNotTurnHeldSpaceIntoAPan() async throws {
  let restore = preserveDefaults(["shortcut.captureText"] + featureKeys)
  defer { restore() }
  Preferences.setVoice(VoicePreferences())
  turnOn(.captureText)
  #expect(Preferences.save(Shortcut(key: 49, flags: .maskControl), for: .captureText))
  let monitor = simulatedInputMonitor()
  var actions: [ShortcutAction] = []
  monitor.onAction = { actions.append($0) }
  let space = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true))
  space.flags = .maskControl
  #expect(monitor.handle(.keyDown, space) == nil)
  await drainInputQueue()
  #expect(actions == [.captureText])
  monitor.selectingScreenText = true
  space.flags = []
  space.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
  #expect(monitor.handle(.keyDown, space) == nil)
  #expect(!monitor.panningScreenText)
  #expect(monitor.handle(.keyUp, space) == nil)
  space.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
  #expect(monitor.handle(.keyDown, space) == nil)
  #expect(monitor.panningScreenText)
  monitor.activateApp(enabled: true, bundle: "test.editor")
  monitor.selectingScreenText = true
  space.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
  #expect(monitor.handle(.keyDown, space) == nil)
  #expect(!monitor.panningScreenText)
  #expect(monitor.handle(.keyUp, space) == nil)
}

@Test @MainActor func exceptionPreferencesStoreOnlyChangesToTheBuiltInWords() {
  let restore = preserveDefaults(["layoutExceptions"])
  defer { restore() }
  let defaults = UserDefaults.standard
  defaults.removeObject(forKey: "layoutExceptions")
  let settings = SettingsModel()
  settings.addException("  MYcli  ")
  settings.addException("MyCLI")
  settings.addException("two words")
  settings.removeException("df")
  #expect(
    defaults.dictionary(forKey: "layoutExceptions") as? [String: [String]]
      == ["added": ["mycli"], "removed": ["df"]])
  let reopened = SettingsModel()
  #expect(reopened.exceptions == LayoutExceptions.standard.subtracting(["df"]).union(["mycli"]))
  reopened.addException("DF")
  reopened.removeException("mycli")
  #expect(defaults.object(forKey: "layoutExceptions") == nil)
  #expect(Preferences.layoutSettings().exceptions.words == LayoutExceptions.standard)
}

@Test @MainActor func intactExceptionAdditionsSurviveMalformedRecordsAndLaterEdits() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let records: [[String: Any]] = [
    ["added": ["mycli"], "removed": ["df", 31] as [Any]],
    ["added": ["  MyCLI  "], "removed": ["df"], "unknown": 31],
  ]
  for record in records {
    defaults.set(record, forKey: "layoutExceptions")
    let words = Preferences.layoutSettings(defaults: defaults).exceptions.words
    #expect(words == LayoutExceptions.standard.union(["mycli"]))
    let stored = try #require(defaults.dictionary(forKey: "layoutExceptions"))
    #expect((stored as NSDictionary).isEqual(record as NSDictionary))

    Preferences.setExceptionWords(words.union(["othercli"]), defaults: defaults)
    let reopened = try #require(UserDefaults(suiteName: name))
    #expect(
      Preferences.layoutSettings(defaults: reopened).exceptions.words
        == LayoutExceptions.standard.union(["mycli", "othercli"]))
  }
}

@Test @MainActor func malformedExceptionRecordsRejectInvalidAdditionsAndKeepAllDefaults() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let records: [[String: Any]] = [
    ["added": ["mycli", 31] as [Any], "removed": ["df"]],
    ["added": ["mycli", "  "], "removed": ["df"], "unknown": 31],
    ["added": ["mycli", "two words"], "removed": ["df"], "unknown": 31],
  ]
  for record in records {
    defaults.set(record, forKey: "layoutExceptions")
    let words = Preferences.layoutSettings(defaults: defaults).exceptions.words
    #expect(words == LayoutExceptions.standard)
  }
}

@Test @MainActor func validExceptionRecordsHonorIntentionalRemovals() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  defaults.set(["added": ["mycli"], "removed": ["df"]], forKey: "layoutExceptions")
  #expect(
    Preferences.layoutSettings(defaults: defaults).exceptions.words
      == LayoutExceptions.standard.subtracting(["df"]).union(["mycli"]))
}

@Test @MainActor func simplifiedModesMapLegacySuggestToManualAndGateAICommands() {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = UserDefaults(suiteName: name)!
  defer { defaults.removePersistentDomain(forName: name) }
  #expect(Preferences.mode(defaults: defaults) == "Manual")
  #expect(Preferences.commandEnabled(.layout, defaults: defaults))
  let ai = [ShortcutAction.quickActions, .translation, .rewrite, .screenshot]
  for (writes, copies) in [(false, false), (false, true), (true, false), (true, true)] {
    Preferences.setAIEnabled(writes, defaults: defaults)
    Preferences.setCaptureTextEnabled(copies, defaults: defaults)
    #expect(Preferences.commandEnabled(.captureText, defaults: defaults) == copies)
    for action in ai {
      #expect(Preferences.commandEnabled(action, defaults: defaults) == writes)
    }
    #expect(Preferences.commandEnabled(.layout, defaults: defaults))
    #expect(Preferences.commandEnabled(.undo, defaults: defaults))
  }
  Preferences.selectMode("Auto", defaults: defaults)
  #expect(Preferences.mode(defaults: defaults) == "Auto")
  Preferences.selectMode("Suggest", defaults: defaults)
  #expect(Preferences.mode(defaults: defaults) == "Auto")
  defaults.set("Suggest", forKey: "layoutMode")
  #expect(Preferences.mode(defaults: defaults) == "Manual")
  Preferences.setAutoMode(true, defaults: defaults)
  #expect(Preferences.mode(defaults: defaults) == "Auto")
  Preferences.setAutoMode(false, defaults: defaults)
  #expect(Preferences.mode(defaults: defaults) == "Manual")
  #expect(Preferences.commandEnabled(.undo, defaults: defaults))
}

@Test @MainActor func inputMonitorCapturesManualAndAutoOnlyInEnabledApps()
  async throws
{
  let restore = preserveDefaults(["layoutMode", "aiEnabled"])
  defer { restore() }
  Preferences.selectMode("Manual")
  Preferences.setAIEnabled(true)
  let monitor = simulatedInputMonitor()
  var typingModes: [String] = []
  monitor.onTyping = { _, _, mode in typingModes.append(mode) }

  let typing = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  #expect(monitor.handle(.keyDown, typing) != nil)
  await drainInputQueue()
  // An activation discards pending keys from the previous app.
  _ = monitor.handle(.keyDown, typing)
  monitor.activateApp(enabled: false)
  let shortcut = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true))
  shortcut.flags = .maskShift
  #expect(monitor.handle(.keyDown, shortcut) != nil)
  #expect(monitor.handle(.keyDown, typing) != nil)
  Preferences.selectMode("Auto")
  monitor.refreshState()
  #expect(monitor.handle(.keyDown, typing) != nil)
  await drainInputQueue()
  monitor.activateApp(enabled: true)
  #expect(monitor.handle(.keyDown, typing) != nil)
  await drainInputQueue()
  #expect(typingModes == ["Manual", "Auto"])
}

@Test @MainActor func switchingApplicationsUsesTheOverrideOrTheCurrentGlobalMode() async throws {
  let restore = preserveDefaults(["layoutMode", "appModes"])
  defer { restore() }
  Preferences.setAutoMode(false)
  Preferences.setAppMode(.auto, for: "test.chat")
  Preferences.setAppMode(.manual, for: "test.editor")
  let monitor = simulatedInputMonitor()
  var received = [String]()
  monitor.onTyping = { _, _, mode in received.append(mode) }
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  for app in ["test.chat", "test.editor", "test.other"] {
    monitor.activateApp(enabled: true, bundle: app)
    _ = monitor.handle(.keyDown, key)
    await drainInputQueue()
    Preferences.setAutoMode(true)
    monitor.refreshState()
  }
  #expect(received == ["Auto", "Manual", "Auto"])
}

@Test @MainActor func updatingOneAppModeKeepsUnknownSiblingValues() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  defaults.set(["test.auto": "Auto", "test.future": "Future"], forKey: "appModes")
  Preferences.setAppMode(.manual, for: "test.auto", defaults: defaults)
  #expect(
    defaults.dictionary(forKey: "appModes") as? [String: String]
      == ["test.auto": "Manual", "test.future": "Future"])
  Preferences.setAppMode(.inherited, for: "test.auto", defaults: defaults)
  #expect(
    defaults.dictionary(forKey: "appModes") as? [String: String] == ["test.future": "Future"])
  Preferences.setAppMode(.auto, for: Preferences.ownBundle, defaults: defaults)
  #expect(
    defaults.dictionary(forKey: "appModes") as? [String: String] == ["test.future": "Future"])
}

@Test @MainActor func inputMonitorQueuesTypingAndInvalidationInOrder() async throws {
  @MainActor final class Focus {
    var ownAppFrontmost = true
  }

  let restore = preserveDefaults(["shortcut.layout"])
  defer { restore() }
  #expect(Preferences.save(Shortcut(key: 51, flags: .maskShift), for: .layout))
  let focus = Focus()
  let monitor = simulatedInputMonitor(isOwnAppFrontmost: { focus.ownAppFrontmost })
  var received: [String] = []
  monitor.onTyping = { [weak monitor] _, _, _ in
    received.append("typing \(monitor?.pendingTypingUnits ?? -1)")
  }
  monitor.onAction = { _ in received.append("action") }
  monitor.onInvalidate = { received.append("invalidate") }

  let shortcut = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true))
  shortcut.flags = .maskShift
  #expect(monitor.handle(.keyDown, shortcut) != nil)
  focus.ownAppFrontmost = false
  monitor.refreshState()

  let typing = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  let units = Array("😀".utf16)
  typing.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
  let click = try #require(
    CGEvent(
      mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
      mouseButton: .left))
  _ = monitor.handle(.leftMouseDown, click)
  _ = monitor.handle(.leftMouseDown, click)
  _ = monitor.handle(.keyDown, typing)
  _ = monitor.handle(.leftMouseDown, click)
  #expect(monitor.handle(.keyDown, shortcut) == nil)
  _ = monitor.handle(.leftMouseDown, click)
  #expect(monitor.pendingTypingUnits == 2)
  #expect(received.isEmpty)
  await drainInputQueue()
  #expect(received == ["invalidate", "typing 0", "invalidate", "action", "invalidate"])

  received.removeAll()
  _ = monitor.handle(.leftMouseDown, click)
  #expect(monitor.handle(.keyDown, shortcut) == nil)
  #expect(monitor.hasPendingInput)
  await drainInputQueue()
  #expect(!monitor.hasPendingInput)
  #expect(received == ["invalidate", "action"])

  received.removeAll()
  _ = monitor.handle(.keyDown, typing)
  monitor.stop()
  _ = monitor.handle(.keyDown, typing)
  #expect(monitor.pendingTypingUnits == 2)
  await drainInputQueue()
  #expect(received == ["invalidate", "typing 0"])
}

@Test @MainActor func inputMonitorDeliversConfirmedSelectionDragOnMainThread() async {
  let monitor = simulatedInputMonitor()
  monitor.onAction = { _ in Issue.record("Dragging alone must not run a command") }
  let start = CGPoint(x: 20, y: 50)
  let end = CGPoint(x: 84, y: 50)
  var received: [InputMonitor.SelectionDrag] = []
  monitor.onSelectionDragEnded = {
    #expect(Thread.isMainThread)
    received.append($0)
  }

  await withCheckedContinuation { (handled: CheckedContinuation<Void, Never>) in
    DispatchQueue.global(qos: .userInteractive).async {
      defer { handled.resume() }
      #expect(!Thread.isMainThread)
      for (type, point): (CGEventType, CGPoint) in [
        (.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end),
      ] {
        guard
          let event = CGEvent(
            mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        else {
          Issue.record("Unable to create pointer event")
          return
        }
        #expect(monitor.handle(type, event) != nil)
      }
    }
  }
  await drainInputQueue()
  #expect(received == [.init(start: start, end: end)])
}

@Test @MainActor func inputMonitorIgnoresClicksJitterAndUnpairedDragEvents() async throws {
  let monitor = simulatedInputMonitor()
  let start = CGPoint(x: 20, y: 50)
  let moved = CGPoint(x: 84, y: 50)
  let jitter = CGPoint(x: 21, y: 50)
  var received: [InputMonitor.SelectionDrag] = []
  monitor.onSelectionDragEnded = { received.append($0) }

  func send(_ type: CGEventType, _ point: CGPoint, clicks: Int64 = 1) throws {
    let event = try #require(
      CGEvent(
        mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
    event.setIntegerValueField(.mouseEventClickState, value: clicks)
    #expect(monitor.handle(type, event) != nil)
  }

  // Buttons and double-click selections must not schedule the badge.
  try send(.leftMouseDown, start)
  try send(.leftMouseUp, start)
  try send(.leftMouseDown, start, clicks: 2)
  try send(.leftMouseUp, start, clicks: 2)
  try send(.leftMouseDown, start)
  try send(.leftMouseUp, moved)
  try send(.leftMouseDragged, moved)
  try send(.leftMouseUp, moved)

  try send(.leftMouseDown, start)
  try send(.leftMouseDragged, jitter)
  try send(.leftMouseUp, jitter)
  try send(.leftMouseDown, start)
  try send(.leftMouseDragged, moved)
  await drainInputQueue()
  #expect(received.isEmpty)  // Not until the user releases.
  try send(.leftMouseUp, moved)
  try send(.leftMouseUp, moved)
  await drainInputQueue()
  #expect(received == [.init(start: start, end: moved)])

  try send(.leftMouseDown, start)
  try send(.leftMouseDragged, moved)
  monitor.stop()
  try send(.leftMouseUp, moved)
  monitor.paused = true
  try send(.leftMouseDown, start)
  try send(.leftMouseDragged, moved)
  try send(.leftMouseUp, moved)
  await drainInputQueue()
  #expect(received.count == 1)
}

@Test @MainActor func secureInputNeverReceivesQuickActionsOrTyping() async throws {
  let monitor = InputMonitor(secureInputEnabled: { true }, isOwnAppFrontmost: { false })
  monitor.quickMode = .menu
  monitor.onAction = { _ in Issue.record("Secure shortcut") }
  monitor.onQuickKey = { _ in Issue.record("Secure menu key") }
  monitor.onTyping = { _, _, _ in Issue.record("Secure typing") }
  for code: CGKeyCode in [22, 23, 26, 28, 25, 29, 9, 36, 0] {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    event.flags =
      code == 9
      ? .maskCommand : code > 0 && code < 36 ? [.maskControl, .maskAlternate, .maskCommand] : []
    #expect(monitor.handle(.keyDown, event) != nil)
  }
  await drainInputQueue()
}

@Test @MainActor func disabledFeatureShortcutsPassThrough() async {
  let keys = featureKeys + ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(keys)
  defer { restore() }
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  let monitor = simulatedInputMonitor()
  var received: [ShortcutAction] = []
  monitor.onAction = { action in received.append(action) }
  let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]

  let capture = CGEvent(keyboardEventSource: nil, virtualKey: 26, keyDown: true)!
  capture.flags = flags
  for ai in [false, true] {
    Preferences.setAIEnabled(ai)
    Preferences.setCaptureTextEnabled(false)
    monitor.refreshState()
    received.removeAll()
    #expect(monitor.handle(.keyDown, capture) != nil)
    #expect(monitor.handle(.keyUp, capture) != nil)
    await drainInputQueue()
    #expect(received.isEmpty)

    Preferences.setCaptureTextEnabled(true)
    monitor.refreshState()
    #expect(monitor.handle(.keyDown, capture) == nil)
    #expect(monitor.handle(.keyUp, capture) == nil)
    await drainInputQueue()
    #expect(received == [.captureText])
  }

  for (key, action) in [
    (Int64(23), ShortcutAction.screenshot), (Int64(28), .translation), (Int64(25), .rewrite),
    (Int64(29), .quickActions),
  ] {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true)!
    event.flags = flags
    Preferences.setAIEnabled(false)
    monitor.refreshState()
    received.removeAll()
    #expect(monitor.handle(.keyDown, event) != nil)
    await drainInputQueue()
    #expect(received.isEmpty)

    Preferences.setAIEnabled(true)
    monitor.refreshState()
    #expect(monitor.handle(.keyDown, event) == nil)
    await drainInputQueue()
    #expect(received == [action])
  }
  for key: CGKeyCode in [20, 21] {
    let old = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true)!
    old.flags = flags
    #expect(monitor.handle(.keyDown, old) != nil)
  }
}

@Test @MainActor func defaultUndoLeavesEditorUndoAndRedoAlone() async throws {
  let keys = ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(keys + ["aiEnabled"])
  defer { restore() }
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  Preferences.setAIEnabled(false)
  let monitor = simulatedInputMonitor()
  var actions: [ShortcutAction] = []
  monitor.onAction = { actions.append($0) }
  for flags: CGEventFlags in [.maskCommand, [.maskCommand, .maskShift]] {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 6, keyDown: true))
    event.flags = flags
    #expect(monitor.handle(.keyDown, event) != nil)
  }
  let undo = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 22, keyDown: true))
  undo.flags = [.maskControl, .maskAlternate, .maskCommand]
  #expect(monitor.handle(.keyDown, undo) == nil)
  #expect(monitor.handle(.keyUp, undo) == nil)
  await drainInputQueue()
  #expect(actions == [.undo])
}

@Test @MainActor func newDefaultsRespectPersonalShortcuts() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  #expect(Preferences.shortcut(.quickActions, defaults: defaults).title == "⌃⌥⌘0")
  #expect(Preferences.shortcut(.screenshot, defaults: defaults).title == "⌃⌥⌘5")
  #expect(Preferences.shortcut(.captureText, defaults: defaults).title == "⌃⌥⌘7")
  defaults.set(
    try JSONEncoder().encode(ShortcutAction.screenshot.defaultShortcut), forKey: "shortcut.rewrite")
  #expect(Preferences.shortcut(.screenshot, defaults: defaults) == .unassigned)
  defaults.removeObject(forKey: "shortcut.rewrite")
  defaults.set(
    try JSONEncoder().encode(ShortcutAction.captureText.defaultShortcut),
    forKey: "shortcut.translation")
  #expect(Preferences.shortcut(.captureText, defaults: defaults) == .unassigned)
  #expect(Preferences.shortcut(.translation, defaults: defaults).title == "⌃⌥⌘7")
  defaults.removeObject(forKey: "shortcut.translation")
  #expect(Preferences.shortcut(.rewrite, defaults: defaults).title == "⌃⌥⌘9")
  #expect(Preferences.shortcut(.translation, defaults: defaults).title == "⌃⌥⌘8")
  #expect(Preferences.shortcut(.undo, defaults: defaults).title == "⌃⌥⌘6")
  let six = ShortcutAction.undo.defaultShortcut
  defaults.set(try JSONEncoder().encode(six), forKey: "shortcut.layout")
  #expect(Preferences.shortcut(.layout, defaults: defaults) == six)
  #expect(Preferences.shortcut(.undo, defaults: defaults) == .unassigned)
  let custom = ShortcutAction.quickActions.defaultShortcut
  defaults.set(try JSONEncoder().encode(custom), forKey: "shortcut.translation")
  #expect(Preferences.shortcut(.quickActions, defaults: defaults) == .unassigned)
  #expect(Preferences.shortcut(.translation, defaults: defaults) == custom)
}

@Test @MainActor func persistedNumberRowDefaultsMigrateOnceWithoutTakingPersonalShortcuts() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let previous: [ShortcutAction: Int64] = [
    .screenshot: 22, .quickActions: 26, .rewrite: 28, .translation: 25, .undo: 29,
  ]
  let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
  for (action, code) in previous {
    let binding = Shortcut(key: code, flags: flags)
    defaults.set(try JSONEncoder().encode(binding), forKey: "shortcut.\(action.rawValue)")
  }
  Preferences.migrateShortcutDefaults(defaults: defaults)
  for action in ShortcutAction.allCases {
    #expect(Preferences.shortcut(action, defaults: defaults) == action.defaultShortcut)
  }
  #expect(Preferences.shortcut(.captureText, defaults: defaults).label(thai: false) == "⌃⌥⌘7")
  #expect(Preferences.shortcut(.screenshot, defaults: defaults).label(thai: false) == "⌃⌥⌘5")

  // Reassigning 6 to Screenshot after the upgrade must survive a relaunch.
  let six = Shortcut(key: 22, flags: flags)
  defaults.set(try JSONEncoder().encode(six), forKey: "shortcut.screenshot")
  Preferences.migrateShortcutDefaults(defaults: defaults)
  #expect(Preferences.shortcut(.screenshot, defaults: defaults) == six)
  #expect(Preferences.shortcut(.undo, defaults: defaults) == .unassigned)
}

@Test @MainActor func shortcutMigrationKeepsCustomActionsAndModifiers() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let customized = Shortcut(key: 26, flags: [.maskCommand, .maskShift])
  let reserved = ShortcutAction.translation.defaultShortcut
  defaults.set(try JSONEncoder().encode(customized), forKey: "shortcut.quickActions")
  defaults.set(try JSONEncoder().encode(reserved), forKey: "shortcut.layout")
  Preferences.migrateShortcutDefaults(defaults: defaults)
  #expect(Preferences.shortcut(.quickActions, defaults: defaults) == customized)
  #expect(Preferences.shortcut(.layout, defaults: defaults) == reserved)
  #expect(Preferences.shortcut(.translation, defaults: defaults) == .unassigned)
  #expect(Preferences.shortcut(.screenshot, defaults: defaults).title == "⌃⌥⌘5")
  #expect(Preferences.shortcut(.captureText, defaults: defaults).title == "⌃⌥⌘7")
}

@Test @MainActor func freshAndSecondLaunchKeepScreenCaptureDefaultsWithoutWritingKeys() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let first = try #require(UserDefaults(suiteName: name))
  defer { first.removePersistentDomain(forName: name) }
  let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
  let diagnostics = URL.temporaryDirectory.appending(path: "pim-diagnostics-\(UUID())")
  Preferences.migrateDefaults(defaults: first, diagnosticsDirectory: diagnostics)
  #expect(first.bool(forKey: "migratedNumberRowShortcuts"))
  #expect(first.object(forKey: "shortcut.captureText") == nil)
  #expect(first.object(forKey: "shortcut.screenshot") == nil)
  #expect(Preferences.shortcut(.captureText, defaults: first) == Shortcut(key: 26, flags: flags))
  #expect(Preferences.shortcut(.screenshot, defaults: first) == Shortcut(key: 23, flags: flags))
  #expect(!Preferences.commandEnabled(.captureText, defaults: first))
  let second = try #require(UserDefaults(suiteName: name))
  Preferences.migrateDefaults(defaults: second, diagnosticsDirectory: diagnostics)
  #expect(second.object(forKey: "shortcut.captureText") == nil)
  #expect(second.object(forKey: "shortcut.screenshot") == nil)
  #expect(Preferences.shortcut(.captureText, defaults: second) == Shortcut(key: 26, flags: flags))
  #expect(Preferences.shortcut(.screenshot, defaults: second) == Shortcut(key: 23, flags: flags))
}

@MainActor private func features(_ defaults: UserDefaults) -> Set<OptionalFeature> {
  Set(OptionalFeature.allCases.filter { Preferences.featureEnabled($0, defaults: defaults) })
}

@MainActor private func launchTwice(
  with saved: [String: Any], _ check: (UserDefaults) -> Void
) throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let before = try #require(UserDefaults(suiteName: name))
  defer { before.removePersistentDomain(forName: name) }
  for (key, value) in saved { before.set(value, forKey: key) }
  let diagnostics = URL.temporaryDirectory.appending(path: "pim-diagnostics-\(UUID())")
  for _ in 0..<2 {
    let defaults = try #require(UserDefaults(suiteName: name))
    Preferences.migrateDefaults(defaults: defaults, diagnosticsDirectory: diagnostics)
    check(defaults)
  }
}

@Test @MainActor func aFreshMacStartsWithSuggestAloneAndEveryOptionalFeatureOff() throws {
  for saved in [[:], ["appLanguage": "thai"]] as [[String: Any]] {
    try launchTwice(with: saved) { defaults in
      #expect(features(defaults).isEmpty)
      let record = LabsRecord(defaults: defaults, folder: .temporaryDirectory)
      #expect(record.isOn && !record.spellingEnabled && !record.webEditors)
      #expect(record.keepsWords == nil && Preferences.mode(defaults: defaults) == "Manual")
    }
  }
}

@Test(
  arguments: [
    ["migratedNumberRowShortcuts": true], ["hasSeenPermissionSetup": true],
    ["layoutMode": "Manual"],
    ["layoutMode": "Auto"], ["layoutMode": "Suggest"], ["automaticModels": true],
    ["modelMode": "apple"],
  ] as [[String: any Sendable]])
@MainActor func anUpgradeKeepsWhatWorkedAndNeverTurnsSuggestOn(saved: [String: any Sendable])
  throws
{
  try launchTwice(with: saved) { defaults in
    #expect(features(defaults) == [.ai, .captureText], "\(saved)")
    #expect(!LabsRecord(defaults: defaults, folder: .temporaryDirectory).isOn, "\(saved)")
    let auto = saved["layoutMode"] as? String == "Auto"
    #expect(Preferences.mode(defaults: defaults) == (auto ? "Auto" : "Manual"))
  }
}

@Test @MainActor func aSavedShortcutAloneCountsAsAnUpgrade() throws {
  let shortcut = try JSONEncoder().encode(Shortcut(key: 17, flags: .maskCommand))
  try launchTwice(with: ["shortcut.rewrite": shortcut]) {
    #expect(features($0) == [.ai, .captureText])
  }
}

@Test(arguments: [false, true], [false, true])
@MainActor func explicitChoicesSurviveEveryLaunch(on: Bool, ranBefore: Bool) throws {
  let voice = try JSONEncoder().encode(VoicePreferences(enabled: on))
  var saved: [String: Any] = [
    "aiEnabled": on, "captureTextEnabled": on, "voice": voice, LabsRecord.switchKey: on,
    LabsRecord.spellingKey: on, "checkEnglishEnabled": on,
  ]
  if ranBefore { saved["migratedNumberRowShortcuts"] = true }
  try launchTwice(with: saved) { defaults in
    #expect(features(defaults) == (on ? Set(OptionalFeature.allCases) : []))
    let record = LabsRecord(defaults: defaults, folder: .temporaryDirectory)
    #expect(record.isOn == on && record.spellingEnabled == on)
  }
}

private enum ShortcutHistory: CaseIterable { case clean, upgraded, upgradedWithSameKey }

@Test(arguments: ShortcutHistory.allCases) @MainActor
private func turnedOffShortcutStaysOffAcrossLaunchesAndMigration(history: ShortcutHistory) throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let diagnostics = URL.temporaryDirectory.appending(path: "pim-diagnostics-\(UUID())")
  func launch() throws -> UserDefaults {
    let defaults = try #require(UserDefaults(suiteName: name))
    Preferences.migrateDefaults(defaults: defaults, diagnosticsDirectory: diagnostics)
    return defaults
  }
  let before = try #require(UserDefaults(suiteName: name))
  defer { before.removePersistentDomain(forName: name) }
  let chord: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
  if history != .clean { before.set(true, forKey: "aiEnabled") }
  if history == .upgradedWithSameKey {
    // 0.9 stored its own Translate default, which the first launch after an upgrade releases.
    before.set(
      try JSONEncoder().encode(Shortcut(key: 25, flags: chord)), forKey: "shortcut.translation")
  }

  // Nothing changes until the user turns a shortcut off.
  let first = try launch()
  for action in ShortcutAction.allCases {
    #expect(Preferences.shortcut(action, defaults: first) == action.defaultShortcut)
    #expect(!Preferences.shortcutIsOff(action, defaults: first))
  }
  #expect(Preferences.save(.unassigned, for: .translation, defaults: first))

  for _ in 0..<2 {
    let next = try launch()
    #expect(Preferences.shortcut(.translation, defaults: next) == .unassigned)
    #expect(Preferences.shortcutIsOff(.translation, defaults: next))
    #expect(
      Preferences.shortcut(.rewrite, defaults: next) == ShortcutAction.rewrite.defaultShortcut)
  }
  // The freed keys can go to another command, and a new choice turns the shortcut on again.
  let last = try launch()
  let translate = ShortcutAction.translation.defaultShortcut
  #expect(Preferences.save(translate, for: .rewrite, defaults: last))
  #expect(!Preferences.save(translate, for: .translation, defaults: last))
  let other = Shortcut(key: 17, flags: chord)
  #expect(Preferences.save(other, for: .translation, defaults: last))
  #expect(!Preferences.shortcutIsOff(.translation, defaults: last))
  // Two commands may both be off. A key taken elsewhere is missing, not off.
  #expect(Preferences.save(.unassigned, for: .undo, defaults: last))
  #expect(Preferences.save(.unassigned, for: .translation, defaults: last))
  #expect(
    Preferences.save(ShortcutAction.screenshot.defaultShortcut, for: .undo, defaults: last)
      == false)
}

@Test @MainActor func turnedOffShortcutReachesTheAppAndLeavesNoKeyInHints() throws {
  let keys = ["voice", "appLanguage"] + ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(keys)
  defer { restore() }
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  Preferences.setLanguage(.english)
  let layout = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true))
  layout.flags = .maskShift
  let on = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  #expect(on.handle(.keyDown, layout) == nil)
  #expect(Preferences.save(.unassigned, for: .layout))
  #expect(Preferences.save(.unassigned, for: .undo))
  let off = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  #expect(off.handle(.keyDown, layout) != nil)
  // The tutorial keeps working from its own button.
  let hint = TutorialShortcuts.load().hint(for: .layout, language: .english)
  #expect(!hint.isConfigured && hint.caption == "No shortcut set")
  #expect(TutorialShortcuts.load().keyCodes(for: .layout).isEmpty)
  #expect(S.confirmation("Replaced", S.undoHint, Preferences.shortcut(.undo)) == "✓ Replaced")
  #expect(
    S.confirmation("Replaced", S.undoHint, ShortcutAction.undo.defaultShortcut)
      == "✓ Replaced · ⌃⌥⌘6 to undo")
}

@Test @MainActor func captureTextShortcutRejectsConflictsAndPreservesVoiceBindings() throws {
  let keys = ["voice"] + ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(keys)
  defer { restore() }
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
  let capture = Shortcut(key: 26, flags: flags)
  let screenshot = Shortcut(key: 23, flags: flags)
  #expect(Preferences.shortcut(.captureText).label(thai: false) == "⌃⌥⌘7")
  #expect(Preferences.shortcut(.screenshot).label(thai: false) == "⌃⌥⌘5")
  #expect(!Preferences.save(screenshot, for: .captureText))
  #expect(!Preferences.save(capture, for: .screenshot))
  #expect(!Preferences.saveVoiceShortcut(capture, for: .single))
  #expect(!Preferences.saveVoiceShortcut(screenshot, for: .single))
  let customVoice = Shortcut(key: 8, flags: [.maskControl, .maskShift])
  #expect(Preferences.saveVoiceShortcut(customVoice, for: .single))
  #expect(!Preferences.save(customVoice, for: .captureText))
  #expect(Preferences.voice().shortcuts.single == customVoice)
  let custom = Shortcut(key: 7, flags: [.maskControl, .maskShift])
  #expect(Preferences.save(custom, for: .captureText))
  #expect(Preferences.shortcut(.captureText) == custom)
  #expect(!Preferences.save(custom, for: .screenshot))
  #expect(!Preferences.saveVoiceShortcut(custom, for: .twice))
  #expect(Preferences.shortcut(.screenshot).label(thai: false) == "⌃⌥⌘5")
}

@Test @MainActor func upgradePreservesExplicitBindingsAndVoiceChoices() throws {
  let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  defaults.set(true, forKey: "migratedNumberRowShortcuts")
  let oldCapture = Shortcut(key: 26, flags: flags)
  defaults.set(try JSONEncoder().encode(oldCapture), forKey: "shortcut.screenshot")
  let customTranslation = Shortcut(key: 8, flags: [.maskControl, .maskCommand])
  defaults.set(try JSONEncoder().encode(customTranslation), forKey: "shortcut.translation")
  Preferences.migrateShortcutDefaults(defaults: defaults)
  #expect(Preferences.shortcut(.screenshot, defaults: defaults) == oldCapture)
  #expect(Preferences.shortcut(.captureText, defaults: defaults) == .unassigned)
  #expect(Preferences.shortcut(.translation, defaults: defaults) == customTranslation)
  #expect(defaults.object(forKey: "shortcut.captureText") == nil)

  let otherName = TestSettings.suite("TypingAssistantTests")
  let other = try #require(UserDefaults(suiteName: otherName))
  defer { other.removePersistentDomain(forName: otherName) }
  other.set(true, forKey: "migratedNumberRowShortcuts")
  var voice = VoicePreferences()
  voice.shortcuts.single = Shortcut(key: 23, flags: flags)
  Preferences.setVoice(voice, defaults: other)
  Preferences.migrateShortcutDefaults(defaults: other)
  #expect(Preferences.shortcut(.screenshot, defaults: other) == .unassigned)
  #expect(
    Preferences.shortcut(.captureText, defaults: other) == Shortcut(key: 26, flags: flags))
  #expect(Preferences.voice(defaults: other) == voice)
}

@Test(arguments: [true, false], [ShortcutAction.quickActions, .rewrite, .translation]) @MainActor
func quickActionsReservesFastPasteWhileWaitingForAccessibility(opened: Bool, action: ShortcutAction)
  async throws
{
  let name = "shortcut.\(action.rawValue)"
  let restore = preserveDefaults(["aiEnabled", name])
  defer { restore() }
  Preferences.setAIEnabled(true)
  UserDefaults.standard.removeObject(forKey: name)
  let monitor = simulatedInputMonitor()
  var keys = [InputMonitor.QuickKey]()
  monitor.onQuickKey = { keys.append($0) }
  let open = try #require(
    CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(action.defaultShortcut.key), keyDown: true))
  open.flags = [.maskControl, .maskAlternate, .maskCommand]
  let paste = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
  paste.flags = .maskCommand
  func navigateAndConfirm() throws {
    for code: CGKeyCode in [123, 124, 36, 76] {
      let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      key.flags = []
      #expect(monitor.handle(.keyDown, key) == nil)
      #expect(monitor.handle(.keyUp, key) == nil)
    }
  }
  #expect(monitor.handle(.keyDown, open) == nil)
  try navigateAndConfirm()
  #expect(monitor.handle(.keyDown, paste) == nil)
  #expect(monitor.handle(.keyUp, paste) == nil)
  await drainInputQueue()
  try navigateAndConfirm()
  await drainInputQueue()
  #expect(keys.isEmpty)
  monitor.quickMode = opened ? .editor : nil
  #expect(keys == (opened ? [.paste] : []))
  monitor.quickMode = nil
  monitor.quickMode = .menu
  #expect(keys.count == (opened ? 1 : 0))
}

@Test(arguments: [false, true]) @MainActor
func selectorToQuickActionsKeepsFastPasteUntilEditorOpens(pasteDuringPreparation: Bool)
  async throws
{
  for selector in [ShortcutAction.screenshot, .captureText] {
    for opens in [true, false] {
      try await quickOpeningScenario(
        from: .selector(selector), paste: pasteDuringPreparation ? .preparing : .queued,
        opens: opens)
    }
  }
}

private struct ChooserOrder {
  enum Key {
    case open, paste, confirm, left, right, translate, rewrite, escape, capture, screenshot
    case drain, duringOpen, changeClipboard, moveSelection, replaceMenu, blur, deny, failFirst
  }
  enum Outcome {
    case editor(Command)
    case selection(Command)
    case draft, closed, busy, moved, menu, released
  }
  let keys: [Key]
  let outcome: Outcome
}

@Test(arguments: [
  ChooserOrder(keys: [.open, .paste, .rewrite], outcome: .editor(.rewrite)),
  .init(keys: [.open, .confirm, .paste], outcome: .selection(.translation)),
  .init(keys: [.open, .paste, .confirm], outcome: .editor(.translation)),
  .init(keys: [.open, .paste, .open], outcome: .draft),
  .init(keys: [.open, .paste, .translate], outcome: .editor(.translation)),
  .init(keys: [.open, .left, .confirm, .paste], outcome: .selection(.rewrite)),
  .init(keys: [.open, .open, .paste, .left, .confirm], outcome: .editor(.rewrite)),
  .init(keys: [.open, .paste, .open, .confirm], outcome: .editor(.translation)),
  .init(keys: [.open, .paste, .paste, .open], outcome: .draft),
  .init(keys: [.open, .paste, .escape], outcome: .closed),
  .init(keys: [.capture, .open, .paste, .rewrite], outcome: .editor(.rewrite)),
  .init(keys: [.capture, .drain, .open, .paste, .rewrite], outcome: .editor(.rewrite)),
  .init(keys: [.open, .paste, .screenshot, .open, .rewrite], outcome: .editor(.rewrite)),
  .init(keys: [.open, .paste, .rewrite], outcome: .busy),
  .init(keys: [.open, .duringOpen, .paste, .rewrite], outcome: .editor(.rewrite)),
  .init(keys: [.open, .duringOpen, .confirm, .paste], outcome: .selection(.translation)),
  .init(
    keys: [.paste, .drain, .changeClipboard, .open, .paste, .rewrite],
    outcome: .editor(.rewrite)),
  .init(keys: [.open, .drain, .paste, .rewrite], outcome: .editor(.rewrite)),
  .init(keys: [.open, .paste, .drain, .rewrite], outcome: .editor(.rewrite)),
  .init(keys: [.open, .drain, .confirm, .paste], outcome: .selection(.translation)),
  .init(
    keys: [.left, .drain, .capture, .drain, .escape, .drain, .open, .right, .drain, .confirm],
    outcome: .selection(.translation)),
  .init(
    keys: [
      .left, .drain, .capture, .drain, .escape, .drain, .open, .drain, .right, .drain, .confirm,
    ],
    outcome: .selection(.translation)),
  .init(
    keys: [.left, .drain, .capture, .drain, .capture, .drain, .open, .right, .drain, .confirm],
    outcome: .selection(.translation)),
  .init(keys: [.capture, .drain, .open, .left, .drain, .confirm], outcome: .selection(.rewrite)),
  .init(keys: [.capture, .drain, .open, .confirm, .paste], outcome: .selection(.translation)),
  .init(keys: [.capture, .drain, .open, .paste, .left, .confirm], outcome: .editor(.rewrite)),
  .init(keys: [.capture, .open, .left, .confirm], outcome: .selection(.rewrite)),
  .init(
    keys: [.capture, .drain, .open, .duringOpen, .left, .confirm], outcome: .selection(.rewrite)),
  .init(
    keys: [.left, .drain, .capture, .drain, .open, .right, .confirm, .paste],
    outcome: .selection(.translation)),
  .init(keys: [.capture, .drain, .open, .left, .open, .confirm], outcome: .selection(.rewrite)),
  .init(
    keys: [.capture, .drain, .open, .left, .capture, .open, .confirm],
    outcome: .selection(.rewrite)),
  .init(keys: [.capture, .drain, .open, .left, .paste, .confirm], outcome: .editor(.rewrite)),
  .init(keys: [.capture, .drain, .open, .paste, .confirm], outcome: .editor(.translation)),
  .init(
    keys: [.capture, .drain, .escape, .drain, .open, .paste, .confirm, .left],
    outcome: .editor(.translation)),
  .init(
    keys: [.capture, .drain, .open, .paste, .left, .confirm, .right],
    outcome: .editor(.rewrite)),
  .init(
    keys: [.failFirst, .capture, .drain, .open, .paste, .confirm, .left],
    outcome: .editor(.translation)),
  .init(
    keys: [.failFirst, .open, .paste, .left, .confirm, .right], outcome: .editor(.rewrite)),
  .init(
    keys: [.left, .drain, .capture, .drain, .moveSelection, .open, .right, .drain, .confirm],
    outcome: .moved),
  .init(keys: [.left, .confirm, .replaceMenu], outcome: .menu),
  .init(keys: [.open, .left, .confirm, .replaceMenu], outcome: .menu),
  .init(keys: [.capture, .drain, .open, .left, .confirm, .replaceMenu], outcome: .menu),
  .init(keys: [.screenshot, .drain, .open, .left, .confirm], outcome: .menu),
  .init(keys: [.screenshot, .open, .left, .confirm], outcome: .menu),
  .init(keys: [.screenshot, .drain, .open, .left, .confirm, .paste], outcome: .draft),
  .init(
    keys: [.capture, .drain, .open, .left, .capture, .drain, .open, .right, .confirm],
    outcome: .selection(.translation)),
  .init(keys: [.capture, .drain, .deny, .open, .left, .confirm, .paste], outcome: .released),
  .init(keys: [.paste, .drain, .blur, .capture, .drain, .open, .left, .confirm], outcome: .draft),
  .init(
    keys: [.paste, .drain, .blur, .screenshot, .drain, .open, .left, .confirm], outcome: .draft),
  .init(keys: [.blur, .open, .left, .confirm], outcome: .selection(.rewrite)),
]) @MainActor
private func visibleChooserKeepsKeysInOrder(order: ChooserOrder) async throws {
  try await quickOpeningScenario(from: .ordered(order), paste: .none, opens: true)
}

private enum OpeningSource {
  case ordered(ChooserOrder)
  case selector(ShortcutAction)
  case cancellingRewrite(ShortcutAction)
  case resumingDraft(ShortcutAction)
  case supersededDuringDelivery(ShortcutAction)
  case selectionShortcut(ShortcutAction)
  case choosingSelection(CGKeyCode)
  case screenshotFromEditor, finishingBeforeShortcut
  case normal, escape, screenshot, captureText, repeatedShortcut, menuReplacement
  case finishingBeforeEscape, visibleMenu, visibleEditor
}

private enum OpeningPaste: CaseIterable { case none, queued, preparing }

@Test(
  arguments: [
    OpeningSource.normal, .escape, .screenshot, .captureText, .repeatedShortcut,
    .visibleMenu, .visibleEditor, .screenshotFromEditor, .menuReplacement,
    .choosingSelection(28), .choosingSelection(25), .choosingSelection(36),
  ],
  OpeningPaste.allCases
) @MainActor
private func quickActionsPasteBelongsOnlyToLatestOpening(
  source: OpeningSource, paste: OpeningPaste
) async throws {
  try await quickOpeningScenario(from: source, paste: paste, opens: true)
  if paste == .queued {
    try await quickOpeningScenario(from: source, paste: paste, opens: false)
  }
}

@Test(arguments: [ShortcutAction.translation, .rewrite, .quickActions], [false, true]) @MainActor
func cancellingTranslationRewriteKeepsEditorKeysAcrossQueuedShortcut(
  action: ShortcutAction, paste: Bool
) async throws {
  try await quickOpeningScenario(
    from: .cancellingRewrite(action), paste: paste ? .queued : .none, opens: true)
}

@Test(arguments: [ShortcutAction.translation, .rewrite]) @MainActor
func visibleChooserKeepsKeysInOrderAfterRewriteCancellation(action: ShortcutAction) async throws {
  try await quickOpeningScenario(from: .resumingDraft(action), paste: .queued, opens: true)
}

@Test(arguments: [ShortcutAction.rewrite, .captureText], [false, true]) @MainActor
func onlyLatestShortcutCanPasteDuringDelivery(action: ShortcutAction, fresh: Bool) async throws {
  try await quickOpeningScenario(
    from: .supersededDuringDelivery(action), paste: fresh ? .queued : .none, opens: true)
}

@Test(arguments: [ShortcutAction.translation, .rewrite]) @MainActor
func selectionGenerationDoesNotReplayPasteIntoTheNextChooser(action: ShortcutAction) async throws {
  try await quickOpeningScenario(from: .selectionShortcut(action), paste: .queued, opens: true)
}

@Test @MainActor func finishingEditorKeepsKeysForQueuedShortcut() async throws {
  try await quickOpeningScenario(from: .finishingBeforeShortcut, paste: .queued, opens: true)
}

@Test @MainActor func finishingEditorCannotConsumePasteForQueuedReopening() async throws {
  try await quickOpeningScenario(from: .finishingBeforeEscape, paste: .queued, opens: true)
}

@MainActor private func quickOpeningScenario(
  from source: OpeningSource, paste timing: OpeningPaste, opens: Bool
) async throws {
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  turnOn(.ai, .captureText)
  launchTestApp()
  let monitor = simulatedInputMonitor()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  var clipboardText = "Explicit paste"
  board.setString(clipboardText, forType: .string)
  var reads = 0
  let panel = makeTestPanel()
  let translated = "สวัสดี"
  var rewrite: CheckedContinuation<Void, Never>?
  defer { rewrite?.resume() }
  var editorInputs: [String] = []
  var editorCommands: [Command] = []
  let failFirst =
    if case .ordered(let order) = source {
      order.keys.contains(.failFirst)
    } else {
      false
    }
  let model = QuickInputModel { command, text, _ in
    editorInputs.append(text)
    editorCommands.append(command)
    if failFirst && editorCommands.count == 1 { return .failure(.modelFailed) }
    if command == .rewrite && text == translated {
      await withCheckedContinuation { rewrite = $0 }
    }
    return .success((translated, nil))
  }
  let chooser = QuickActionsWindow(
    model: model, panel: panel,
    pasteboard: {
      reads += 1
      return board
    })
  defer { chooser.hide() }
  var available = opens
  var beforePresentation: (() -> Void)?
  var releasePreparation: CheckedContinuation<Void, Never>? = nil
  var session: CommandSession! = nil
  let compatibility = CompatibilityHarness()
  func refreshCommandRouting() {
    if monitor.quickMode == .opening && !session.openingQuickActions { monitor.quickMode = nil }
    monitor.dismissesAIOnEscape =
      session.canDismissAI || chooser.isVisible || monitor.screenCaptureID != nil
  }
  let field = TestField("Selected")
  var generated: [String] = []
  var selectionCommands: [Command] = []
  var selectionTask: Task<Void, Never>?
  var shortcutTask: Task<Void, Never>?
  var canReplace = false
  let commands = CommandController(field: field) { command, text, _ in
    if case .ordered = source {
      selectionCommands.append(command)
      generated.append(text)
      return "Rewritten"
    }
    if case .selectionShortcut = source {
      generated.append(text)
      return "Result"
    }
    Issue.record("Opening Quick Actions must not generate text")
    return "unexpected"
  }
  session = CommandSession(
    commands: commands,
    compatibility: compatibility.controller(),
    prepareTarget: {
      if case .ordered = source { return }
      await withCheckedContinuation { releasePreparation = $0 }
    },
    target: { _ in
      guard available else { return nil }
      return .init(method: .clipboardFree, blocked: nil, bundle: "com.example.source")
    },
    resultMode: { _ in
      if case .ordered = source { return .replaceWhenPossible }
      return .suggestFirst
    },
    emit: { effect in
      if case .showAIResult(let result) = effect { canReplace = result.canReplace }
      guard case .showQuickActions(let action, let selection, _, let onPresented) = effect else {
        return
      }
      beforePresentation?()
      beforePresentation = nil
      if chooser.show(preferred: action, selection: selection, anchor: nil) { onPresented?() }
    },
    onActiveWorkChange: { active in
      monitor.hasActiveSessionWork = active
      refreshCommandRouting()
    })
  defer {
    chooser.onModeChange = { _ in }
    chooser.onChoice = { _, _, _, _ in }
    monitor.onAction = { _ in }
    monitor.onQuickKey = { _ in }
    monitor.onActionAtPoint = { _, _, _ in }
    monitor.onDismissAI = {}
    releasePreparation?.resume()
    releasePreparation = nil
    session.invalidate()
  }
  chooser.onModeChange = { mode in
    monitor.quickMode = mode
    refreshCommandRouting()
  }
  var choices: [String] = []
  var chosenActions: [ShortcutAction] = []
  chooser.onChoice = { action, selection, anchor, options in
    chosenActions.append(action)
    choices.append(selection.text)
    selectionTask = session.handle(
      action, settings: Settings(ai: options), anchor: anchor, invocation: .choice(selection))
  }
  monitor.onQuickKey = { key in
    guard chooser.isVisible else { return }
    chooser.handle(key)
  }
  monitor.onDismissAI = {
    if monitor.screenCaptureID != nil {
      monitor.trackScreenCapture(nil, copiesText: false)
      refreshCommandRouting()
      return
    }
    if chooser.dismissOnEscape(selectionActive: session.canDismissAI) { return }
    if session.cancelTranslationRewrite() { return }
    session.dismissAIResult()
    refreshCommandRouting()
  }
  var selector: ShortcutAction?
  monitor.onActionAtPoint = { action, _, id in
    defer { refreshCommandRouting() }
    if case .ordered = source, !available { return }
    if monitor.screenCaptureID != nil {
      // ScreenshotCapture.cancel calls onEnd before runCommand starts the next session.
      monitor.trackScreenCapture(nil, copiesText: false)
      refreshCommandRouting()
      if action == selector { return }
    }
    if action.isScreenCapture {
      if action == .screenshot && chooser.hasDraft { return }
      guard session.prepareScreenshot() else {
        Issue.record("Screen command did not cancel the opening")
        return
      }
      selector = action
      if action == .captureText { chooser.releaseMenuKeys() } else { chooser.hide() }
      monitor.trackScreenCapture(id, copiesText: action == .captureText)
    } else if chooser.isVisible {
      chooser.shortcut(action)
    } else {
      shortcutTask = session.handle(
        action, settings: Settings(ai: Preferences.aiOptions()), anchor: nil, invocation: .shortcut)
    }
  }
  func key(_ code: CGKeyCode, _ flags: CGEventFlags) throws -> CGEvent {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    event.flags = flags
    return event
  }
  let shortcuts: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
  let open = try key(29, shortcuts)
  let paste = try key(9, .maskCommand)
  let escape = try key(53, [])
  func press(_ event: CGEvent) {
    #expect(monitor.handle(.keyDown, event) == nil)
    #expect(monitor.handle(.keyUp, event) == nil)
  }
  func release() {
    releasePreparation?.resume()
    releasePreparation = nil
  }
  func openQuickActions() {
    press(open)
    if timing == .queued { press(paste) }
  }

  switch source {
  case .ordered(let order):
    if case .moved = order.outcome { field.view.string = "Selected Selected" }
    field.selectText("Selected")
    await session.handle(.quickActions).value
    try #require(chooser.isMenu && monitor.quickMode == .menu)
    if case .busy = order.outcome { chooser.clipboardBusy = { true } }
    var duringOpen = false
    var interleaved: [CGEvent] = []
    monitor.onAction = { action in
      guard action == .quickActions else { return }
      interleaved.forEach(press)
      interleaved.removeAll()
    }
    for step in order.keys {
      let event: CGEvent
      switch step {
      case .open: event = open
      case .paste: event = paste
      case .confirm: event = try key(36, [])
      case .left: event = try key(123, [])
      case .right: event = try key(124, [])
      case .translate: event = try key(28, shortcuts)
      case .rewrite: event = try key(25, shortcuts)
      case .escape: event = escape
      case .capture: event = try key(26, shortcuts)
      case .screenshot: event = try key(23, shortcuts)
      case .drain:
        await drainInputQueue()
        continue
      case .failFirst: continue
      case .duringOpen:
        duringOpen = true
        continue
      case .moveSelection:
        field.view.setSelectedRange(NSRange(location: 9, length: 8))
        continue
      case .replaceMenu:
        // A different presentation can have identical text and a valid write target.
        chooser.hide()
        let snapshot = try commands.selectedTextForAI().get()
        chooser.show(
          preferred: .quickActions, selection: .init(text: snapshot.text, writable: snapshot),
          anchor: nil)
        continue
      case .blur:
        chooser.releaseMenuKeys()
        let lostFocus = Notification(name: NSWindow.didResignKeyNotification, object: panel)
        chooser.windowDidResignKey(lostFocus)
        try #require(chooser.isVisible && monitor.quickMode == nil)
        continue
      case .deny:
        available = false
        continue
      case .changeClipboard:
        clipboardText = "New text"
        board.clearContents()
        board.setString(clipboardText, forType: .string)
        continue
      }
      if duringOpen { interleaved.append(event) } else { press(event) }
    }
    await drainInputQueue()
    if duringOpen { await drainInputQueue() }
    await shortcutTask?.value
    await selectionTask?.value
    try await waitForQuickInput { model.phase != .generating }
    if case .moved = order.outcome {
      #expect(chosenActions == [.translation])
      #expect(choices == ["Selected"])
      #expect(generated.isEmpty && editorInputs.isEmpty && reads == 0)
      #expect(!canReplace && !field.replacementStarted)
      #expect(field.view.string == "Selected Selected")
      #expect(field.view.selectedRange() == NSRange(location: 9, length: 8))
    } else if case .selection(let command) = order.outcome {
      #expect(chosenActions.map { $0.aiCommand } == [command])
      #expect(choices == ["Selected"])
      #expect(generated == ["Selected"])
      #expect(selectionCommands == [command])
      #expect(reads == 0)
      #expect(editorInputs == [])
      #expect(editorCommands == [])
      #expect(canReplace == (command == .translation))
      #expect(field.replacementStarted == (command == .rewrite))
      #expect(field.view.string == (command == .rewrite ? "Rewritten" : "Selected"))
    } else {
      #expect(choices == [])
      #expect(generated == [])
      #expect(selectionCommands == [])
      #expect(!canReplace)
      #expect(!field.replacementStarted)
      #expect(field.view.string == "Selected")
      if case .editor(let command) = order.outcome {
        #expect(editorInputs == [model.text])
        #expect(editorCommands == [command])
        #expect(model.action.aiCommand == command)
        if failFirst {
          try #require(model.phase == .failed)
          model.run(model.action)
          try await waitForQuickInput { model.phase != .generating }
          #expect(editorCommands == [command, command])
        }
        #expect(model.phase == .ready && model.answer?.text == translated)
      } else {
        #expect(editorInputs.isEmpty)
      }
      switch order.outcome {
      case .menu, .released:
        #expect(chooser.isMenu && model.action == .translation && reads == 0)
        #expect(monitor.quickMode == (available ? .menu : nil))
      case .busy:
        #expect(reads == 0 && model.text.isEmpty && model.error != nil)
      case .closed:
        #expect(reads == 1 && !chooser.isVisible && monitor.quickMode == nil)
      default:
        #expect(reads == order.keys.filter { $0 == .paste }.count)
        #expect(monitor.quickMode == .editor)
        if case .draft = order.outcome { #expect(model.action == .translation) }
        if order.keys.contains(.changeClipboard) {
          // A focused editor can insert into the previous draft at the caret.
          #expect(model.text.contains(clipboardText))
        } else {
          #expect(model.text == clipboardText)
        }
      }
    }
    return
  case .cancellingRewrite(let action), .supersededDuringDelivery(let action),
    .resumingDraft(let action):
    chooser.show(preferred: .quickActions, selection: nil, anchor: nil)
    model.edit("Hello")
    model.options.target = .thai
    chooser.shortcut(.translation)
    try await waitForQuickInput { model.canRewriteTranslation }
    model.rewriteTranslation(tone: .concise)
    try await waitForQuickInput { rewrite != nil }
    try #require(monitor.quickMode == .editor && model.phase == .generating)
    var typed = 0
    var invalidations = 0
    monitor.onTyping = { _, _, _ in typed += 1 }
    monitor.onInvalidate = { invalidations += 1 }
    let letter = try key(0, [])
    let shortcut = try key(CGKeyCode(action.defaultShortcut.key), shortcuts)
    press(escape)
    if case .resumingDraft = source {
      press(open)
      press(paste)
      press(shortcut)
    } else if case .supersededDuringDelivery = source {
      monitor.onAction = { first in
        guard first == .translation else { return }
        press(shortcut)
        if action == .captureText {
          #expect(monitor.handle(.keyDown, paste) != nil)
          #expect(monitor.handle(.keyUp, paste) != nil)
          press(open)
        }
        if timing == .queued { press(paste) }
      }
      press(try key(28, shortcuts))
      press(paste)
      await drainInputQueue()
    } else {
      press(shortcut)
      if timing == .queued { press(paste) }
    }
    #expect(monitor.handle(.keyDown, letter) != nil)
    #expect(monitor.pendingTypingUnits == 0)
    await drainInputQueue()
    #expect(chooser.isVisible && monitor.quickMode == .editor)
    if case .resumingDraft = source {
      try await waitForQuickInput { model.phase != .generating }
      #expect(editorInputs == ["Hello", translated, clipboardText])
      #expect(editorCommands.last == action.aiCommand)
    }
    if case .cancellingRewrite = source {
      #expect(model.action == (action == .quickActions ? .translation : action))
    }
    #expect(reads == (timing == .none ? 0 : 1))
    #expect(model.text == (timing == .none ? "Hello" : clipboardText))
    #expect(monitor.handle(.keyDown, letter) != nil)
    #expect(monitor.pendingTypingUnits == 0)
    let enter = try key(36, [])
    #expect(monitor.handle(.keyDown, enter) != nil)
    await drainInputQueue()
    #expect(typed == 0 && invalidations == 0)
    return
  case .finishingBeforeShortcut:
    press(open)
    try await waitForQuickInput { releasePreparation != nil }
    let shortcut = try key(25, shortcuts)
    beforePresentation = {
      press(shortcut)
      press(paste)
    }
    release()
    try await waitForQuickInput { chooser.isVisible }
    await drainInputQueue()
    #expect(monitor.quickMode == .editor && model.action == .rewrite)
    #expect(reads == 1 && model.text == clipboardText)
    return
  case .selectionShortcut(let action):
    field.selectText("Selected")
    press(try key(CGKeyCode(action.defaultShortcut.key), shortcuts))
    press(paste)
    try await waitForQuickInput { releasePreparation != nil }
    release()
    try await waitForQuickInput { !generated.isEmpty }
    #expect(generated == ["Selected"] && reads == 0 && monitor.quickMode == nil)
    #expect(monitor.handle(.keyDown, paste) != nil)
    #expect(monitor.handle(.keyUp, paste) != nil)
    press(open)
    try await waitForQuickInput { releasePreparation != nil }
    release()
    try await waitForQuickInput { chooser.isVisible }
    #expect(chooser.isMenu && monitor.quickMode == .menu && reads == 0)
    press(paste)
    await drainInputQueue()
    #expect(reads == 1 && model.text == clipboardText && monitor.quickMode == .editor)
    return
  case .choosingSelection(let code):
    chooser.show(
      preferred: .quickActions, selection: .init(text: "Selected", writable: nil), anchor: nil)
    press(try key(code, code == 36 ? [] : shortcuts))
    openQuickActions()
    await drainInputQueue()
    #expect(choices == ["Selected"])
  case .screenshotFromEditor:
    chooser.show(preferred: .quickActions, selection: nil, anchor: nil)
    press(try key(23, shortcuts))
    openQuickActions()
  case .normal:
    openQuickActions()
  case .selector(let selector):
    monitor.trackScreenCapture(UUID(), copiesText: selector == .captureText)
    monitor.dismissesAIOnEscape = true
    openQuickActions()
  case .escape, .screenshot, .captureText, .repeatedShortcut, .menuReplacement:
    press(open)
    try await waitForQuickInput { releasePreparation != nil }
    press(paste)
    clipboardText = "New clipboard"
    board.clearContents()
    board.setString(clipboardText, forType: .string)
    // Queue the replacement before main delivers Escape or starts the screen command.
    if case .escape = source { press(escape) }
    if case .screenshot = source { press(try key(23, shortcuts)) }
    if case .captureText = source { press(try key(26, shortcuts)) }
    if case .menuReplacement = source {
      // The menu bar starts a new opening directly on main.
      monitor.quickMode = .opening
      session.handle(.quickActions)
      refreshCommandRouting()
      if timing == .queued { press(paste) }
    } else {
      openQuickActions()
    }
    await drainInputQueue()
    release()
  case .visibleMenu, .visibleEditor:
    let menu = if case .visibleMenu = source { true } else { false }
    chooser.show(
      preferred: .quickActions,
      selection: menu ? .init(text: "Selected", writable: nil) : nil, anchor: nil)
    try await waitForQuickInput { monitor.quickMode == (menu ? .menu : .editor) }
    press(escape)
    openQuickActions()
  case .finishingBeforeEscape:
    press(open)
    try await waitForQuickInput { releasePreparation != nil }
    // The tap can get ahead of main even while the first editor is mounting.
    beforePresentation = {
      press(escape)
      openQuickActions()
    }
    release()
  }
  try await waitForQuickInput { releasePreparation != nil }
  #expect(monitor.quickMode == .opening)
  if timing == .preparing { press(paste) }
  #expect(reads == 0 && !chooser.isVisible && model.text.isEmpty)
  release()
  if opens {
    try await waitForQuickInput { chooser.isVisible }
    await drainInputQueue()
    #expect(reads == (timing == .none ? 0 : 1))
    #expect(model.text == (timing == .none ? "" : clipboardText))
    #expect(monitor.quickMode == .editor)
  } else {
    try await waitForQuickInput { monitor.quickMode == nil }
    await drainInputQueue()
    #expect(reads == 0 && !chooser.isVisible && model.text.isEmpty)
    let later = try key(9, .maskCommand)
    #expect(monitor.handle(.keyDown, later) != nil)
    #expect(monitor.handle(.keyUp, later) != nil)
    available = true
    press(open)
    try await waitForQuickInput { releasePreparation != nil }
    release()
    try await waitForQuickInput { chooser.isVisible }
    await drainInputQueue()
    #expect(reads == 0 && model.text.isEmpty && monitor.quickMode == .editor)
  }
}

@Test @MainActor func quickMenuKeysStayOutOfTheSourceAndEditorTypingStaysLocal() async throws {
  let monitor = simulatedInputMonitor()
  var choices: [InputMonitor.QuickKey] = []
  var typing: [String] = []
  monitor.onQuickKey = { choices.append($0) }
  monitor.onTyping = { text, _, _ in typing.append(text) }
  for code: CGKeyCode in [123, 124, 9, 36, 76] {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    key.flags = code == 9 ? .maskCommand : []
    monitor.quickMode = .menu
    #expect(monitor.handle(.keyDown, key) == nil)
    // Deliver to this menu, then close it before autorepeat and key-up.
    await drainInputQueue()
    monitor.quickMode = nil
    key.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(monitor.handle(.keyDown, key) == nil)
    #expect(monitor.handle(.keyUp, key) == nil)
    key.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    #expect(monitor.handle(.keyDown, key) != nil)
  }
  monitor.quickMode = .editor
  for code: CGKeyCode in [0, 36, 51, 123, 124] {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    key.flags = code == 51 ? .maskShift : []
    #expect(monitor.handle(.keyDown, key) != nil)
  }
  await drainInputQueue()
  #expect(choices == [.left, .right, .paste, .confirm, .confirm])
  #expect(typing.isEmpty)
}

@Test @MainActor func capsLockNoDelayDefaultsOnAndPersists() {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = UserDefaults(suiteName: name)!
  defer { defaults.removePersistentDomain(forName: name) }
  #expect(Preferences.capsLockNoDelay(defaults: defaults))
  Preferences.setCapsLockNoDelay(false, defaults: defaults)
  #expect(!Preferences.capsLockNoDelay(defaults: UserDefaults(suiteName: name)!))
  Preferences.setCapsLockNoDelay(true, defaults: defaults)
  #expect(Preferences.capsLockNoDelay(defaults: UserDefaults(suiteName: name)!))
}

@Test @MainActor func languageAndLocalizedStringsFollowPreference() {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = UserDefaults(suiteName: name)!
  defer { defaults.removePersistentDomain(forName: name) }
  #expect(Preferences.language(defaults: defaults) == .system)
  #expect(Preferences.resolvedLanguage(defaults: defaults, system: ["th-TH", "en"]) == .thai)
  #expect(Preferences.resolvedLanguage(defaults: defaults, system: ["en-US"]) == .english)
  #expect(Preferences.resolvedLanguage(defaults: defaults, system: []) == .english)

  Preferences.setLanguage(.thai)
  let otherKey = Shortcut(key: 96, flags: [.maskCommand])
  #expect(otherKey.title == "⌘ปุ่ม 96" && otherKey.label(thai: false) == "⌘Key 96")
  #expect(S.autoFix.s == "แก้ผิดแป้นอัตโนมัติ")
  #expect(ShortcutAction.undo.title == "คืนข้อความเดิม")
  #expect(S.disableIn("Safari") == "ปิด Pim ใน Safari")
  #expect(ModelMode.allCases.map(\.title) == ["Apple", "ให้ Pim เลือก", "กำหนดเอง"])
  #expect(S.undoHint("แทนแล้ว", "⌃⌥⌘6") == "✓ แทนแล้ว · กด ⌃⌥⌘6 เพื่อคืนข้อความ")
  Preferences.setLanguage(.english)
  #expect(otherKey.title == "⌘Key 96")
  #expect(S.autoFix.s == "Auto-fix wrong keyboard layout")
  #expect(ShortcutAction.undo.title.hasPrefix("Undo"))
  #expect(S.disableIn("Safari") == "Turn off Pim in Safari")
  #expect(ModelMode.allCases.map(\.title) == ["Apple", "Let Pim choose", "Custom"])
}

@Test @MainActor func appOverridesKeepExplicitOnAndOffWhenOneValueIsInvalid() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let overrides: [String: Any] = ["test.on": true, "test.off": false, "test.invalid": "false"]
  defaults.set(overrides, forKey: "appOverrides")

  #expect(Preferences.appOverrides(defaults: defaults) == ["test.on": true, "test.off": false])
  #expect(!Preferences.assistantEnabled(in: "test.off", defaults: defaults))
  #expect(Preferences.assistantEnabled(in: "test.invalid", defaults: defaults))
  #expect(Preferences.assistantEnabled(in: "test.missing", defaults: defaults))
}

@Test(arguments: [false, nil]) @MainActor
func editingOrRemovingAnAppPreservesOtherOverrides(value: Bool?) throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let overrides: [String: Any] = [
    "test.on": true, "test.off": false, "test.invalid": "false", "test.edit": true,
  ]
  defaults.set(overrides, forKey: "appOverrides")

  Preferences.setAssistantEnabled(value, for: "test.edit", defaults: defaults)

  let stored = try #require(defaults.dictionary(forKey: "appOverrides"))
  #expect(stored["test.on"] as? Bool == true)
  #expect(stored["test.off"] as? Bool == false)
  #expect(stored["test.invalid"] as? String == "false")
  if let value {
    #expect(stored["test.edit"] as? Bool == value)
  } else {
    #expect(stored["test.edit"] == nil)
  }
}

@Test @MainActor func perAppKeyboardLanguageIsStoredPerBundleAndStopsWhilePaused() {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = UserDefaults(suiteName: name)!
  defer { defaults.removePersistentDomain(forName: name) }
  #expect(Preferences.perAppKeyboards(defaults: defaults).isEmpty)
  Preferences.setPerAppKeyboard(.english, for: "com.example.Terminal", defaults: defaults)
  Preferences.setPerAppKeyboard(.thai, for: "com.example.Chat", defaults: defaults)
  Preferences.setPerAppKeyboard(.thai, for: Preferences.ownBundle, defaults: defaults)
  let table = Preferences.perAppKeyboards(defaults: UserDefaults(suiteName: name)!)
  #expect(table == ["com.example.Terminal": .english, "com.example.Chat": .thai])
  func keyboard(_ bundle: String?, paused: Bool = false) -> KeyboardLayout? {
    Preferences.keyboardOnActivation(of: bundle, table: table, paused: paused)
  }
  #expect(keyboard("com.example.Terminal") == .english)
  #expect(keyboard("com.example.Chat") == .thai)
  #expect(keyboard("com.example.Other") == nil && keyboard(nil) == nil)
  #expect(keyboard("com.example.Terminal", paused: true) == nil)
  #expect(
    Preferences.keyboardOnActivation(
      of: Preferences.ownBundle, table: [Preferences.ownBundle: .thai], paused: false) == nil)
  Preferences.setPerAppKeyboard(nil, for: "com.example.Chat", defaults: defaults)
  #expect(Preferences.perAppKeyboards(defaults: defaults) == ["com.example.Terminal": .english])
}

@Test @MainActor func removingAppWithOnlyRememberedKeyboardPreservesMixedSiblingRules() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let selected = "test.selected"
  let other = "test.other"
  let malformed = "test.malformed"
  Preferences.setAssistantEnabled(true, for: selected, defaults: defaults)
  defaults.set([selected: "test.ime", other: "test.other.ime"], forKey: "lastUsedKeyboards")
  let mixedModes: [String: Any] = [other: "Auto", malformed: 17]
  let mixedKeyboards: [String: Any] = [other: KeyboardLayout.thai.rawValue, malformed: 23]
  defaults.set(mixedModes, forKey: "appModes")
  defaults.set(mixedKeyboards, forKey: "perAppKeyboards")

  Preferences.setAssistantEnabled(nil, for: selected, defaults: defaults)

  let modes = try #require(defaults.dictionary(forKey: "appModes"))
  #expect(modes[other] as? String == "Auto")
  #expect(modes[malformed] as? Int == 17)
  let fixed = try #require(defaults.dictionary(forKey: "perAppKeyboards"))
  #expect(fixed[other] as? String == KeyboardLayout.thai.rawValue)
  #expect(fixed[malformed] as? Int == 23)
  #expect(
    defaults.dictionary(forKey: "lastUsedKeyboards") as? [String: String]
      == [other: "test.other.ime"])
}

@Test(arguments: ["Manual", "Future"], [KeyboardLayout.english.rawValue, "test.future.ime"])
@MainActor func removingAppClearsOnlyItsMixedTableRules(mode: String, keyboard: String) throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let selected = "test.selected"
  let other = "test.other"
  let malformed = "test.malformed"
  Preferences.setAssistantEnabled(true, for: selected, defaults: defaults)
  let mixedModes: [String: Any] = [selected: mode, other: "Auto", malformed: 17]
  let mixedKeyboards: [String: Any] = [
    selected: keyboard, other: KeyboardLayout.thai.rawValue, malformed: 23,
  ]
  defaults.set(mixedModes, forKey: "appModes")
  defaults.set(mixedKeyboards, forKey: "perAppKeyboards")

  Preferences.setAssistantEnabled(nil, for: selected, defaults: defaults)

  let modes = try #require(defaults.dictionary(forKey: "appModes"))
  #expect(modes[selected] == nil)
  #expect(modes[other] as? String == "Auto")
  #expect(modes[malformed] as? Int == 17)
  let fixed = try #require(defaults.dictionary(forKey: "perAppKeyboards"))
  #expect(fixed[selected] == nil)
  #expect(fixed[other] as? String == KeyboardLayout.thai.rawValue)
  #expect(fixed[malformed] as? Int == 23)
  #expect(Preferences.appModes(defaults: defaults).isEmpty)
  #expect(Preferences.perAppKeyboards(defaults: defaults).isEmpty)
}

@Test @MainActor func removingAppClearsItsModeAndFixedKeyboard() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let selected = "test.selected"
  let other = "test.other"
  Preferences.setAssistantEnabled(true, for: selected, defaults: defaults)
  defaults.set([selected: "Manual", other: "Auto"], forKey: "appModes")
  defaults.set(
    [selected: KeyboardLayout.english.rawValue, other: KeyboardLayout.thai.rawValue],
    forKey: "perAppKeyboards")

  Preferences.setAssistantEnabled(nil, for: selected, defaults: defaults)

  #expect(defaults.dictionary(forKey: "appModes") as? [String: String] == [other: "Auto"])
  #expect(
    defaults.dictionary(forKey: "perAppKeyboards") as? [String: String]
      == [other: KeyboardLayout.thai.rawValue])
}

@Test @MainActor func perAppKeyboardCleanupTouchesOnlySelectedStringInMixedTable() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let selected = "test.selected"
  let blank = "test.blank"
  let malformed = "test.malformed"
  let remembered: [String: Any] = [
    selected: KeyboardLayout.thai.rawValue, blank: "", malformed: 17,
  ]
  defaults.set(remembered, forKey: "lastUsedKeyboards")
  defaults.set([blank: KeyboardLayout.thai.rawValue], forKey: "perAppKeyboards")
  Preferences.setPerAppKeyboard(.english, for: selected, defaults: defaults)
  var stored = try #require(defaults.dictionary(forKey: "lastUsedKeyboards"))
  #expect(stored[selected] == nil)
  #expect(stored[blank] as? String == "")
  #expect(stored[malformed] as? Int == 17)
  #expect(
    Preferences.perAppKeyboards(defaults: defaults) == [selected: .english, blank: .thai])
  Preferences.setPerAppKeyboard(nil, for: blank, defaults: defaults)
  stored = try #require(defaults.dictionary(forKey: "lastUsedKeyboards"))
  #expect(stored[blank] == nil)
  #expect(stored[malformed] as? Int == 17)
  #expect(Preferences.perAppKeyboards(defaults: defaults) == [selected: .english])
}

@Test @MainActor func malformedRememberedEntryStaysAndDoesNotActivateHiddenChoices() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let malformed = "test.malformed"
  let other = "test.other"
  let remembered: [String: Any] = [
    malformed: 17, other: KeyboardLayout.thai.rawValue,
  ]
  defaults.set(remembered, forKey: "lastUsedKeyboards")
  defaults.set([other: KeyboardLayout.english.rawValue], forKey: "perAppKeyboards")
  Preferences.setPerAppKeyboard(nil, for: malformed, defaults: defaults)
  let stored = try #require(defaults.dictionary(forKey: "lastUsedKeyboards"))
  #expect(stored[malformed] as? Int == 17)
  #expect(stored[other] as? String == KeyboardLayout.thai.rawValue)
  #expect(Preferences.lastUsedKeyboards(defaults: defaults)[other] == nil)
  let fixed = Preferences.perAppKeyboards(defaults: defaults)
  #expect(Preferences.keyboardOnActivation(of: other, table: fixed, paused: false) == .english)
}

@Test @MainActor func lateAppActivationsCannotSwitchOrLearnAnotherAppsKeyboard() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let app = "test.chat"
  let thai = KeyboardLayout.thai.rawValue
  func activate(frontmost: String?) -> String? {
    Preferences.keyboardIDOnActivation(
      of: app, frontmost: frontmost, current: thai, paused: false, defaults: defaults)
  }

  Preferences.setPerAppKeyboard(.english, for: app, defaults: defaults)
  #expect(activate(frontmost: "test.editor") == nil)
  let selected = try #require(activate(frontmost: app))
  #expect(KeyboardLayout(sourceID: selected) == .english)
  #expect(selected == Keyboard.sourceID(for: .english))
  #expect(Preferences.perAppKeyboards(defaults: defaults)[app] == .english)
  Preferences.useLastKeyboard(for: app, defaults: defaults)
  #expect(activate(frontmost: "test.editor") == nil)
  #expect(activate(frontmost: nil) == nil)
  #expect(Preferences.lastUsedKeyboards(defaults: defaults)[app] == "")
  #expect(activate(frontmost: app) == nil)
  #expect(Preferences.lastUsedKeyboards(defaults: defaults)[app] == thai)
  #expect(activate(frontmost: "test.editor") == nil)
}

@Test @MainActor func lastUsedWaitsForTheMatchingActivationBeforeLearningSourceChanges() {
  let restore = preserveDefaults(["perAppKeyboards", "lastUsedKeyboards", "appOverrides"])
  defer { restore() }
  let app = "test.chat"
  let thai = KeyboardLayout.thai.rawValue
  Preferences.setAssistantEnabled(false, for: app)
  Preferences.useLastKeyboard(for: app)
  Preferences.rememberKeyboard(thai, for: app, paused: false)
  var source = KeyboardLayout.english.rawValue
  var selected: [String] = []
  var paused = false
  let keyboard = AppKeyboardSession(
    paused: { paused }, frontmost: { app }, currentID: { source }, select: { selected.append($0) })
  keyboard.start(in: "test.previous")

  keyboard.activate("test.late") { app }
  keyboard.sourceChanged(in: app)
  #expect(selected.isEmpty)
  #expect(Preferences.lastUsedKeyboards()[app] == thai)
  keyboard.activate(app) {
    keyboard.sourceChanged(in: app)
    return app
  }
  #expect(selected == [thai])
  source = "test.ime"
  keyboard.sourceChanged(in: "test.other")
  #expect(Preferences.lastUsedKeyboards()[app] == thai)
  keyboard.sourceChanged(in: app)
  #expect(Preferences.lastUsedKeyboards()[app] == source)

  paused = true
  source = "test.paused"
  keyboard.sourceChanged(in: app)
  keyboard.activate(app) { app }
  #expect(selected == [thai])
  #expect(Preferences.lastUsedKeyboards()[app] == "test.ime")
  paused = false
  keyboard.start(in: app)
  source = "test.resumed"
  keyboard.sourceChanged(in: app)
  #expect(Preferences.lastUsedKeyboards()[app] == source)
}

@Test @MainActor func keyboardActivationRechecksFocusAfterInvalidatingThePreviousSession() {
  let restore = preserveDefaults(["perAppKeyboards", "lastUsedKeyboards"])
  defer { restore() }
  let app = "test.editor"
  var frontmost = app
  var selected: [String] = []
  let keyboard = AppKeyboardSession(
    paused: { false }, frontmost: { frontmost }, currentID: { frontmost + ".source" },
    select: { selected.append($0) })
  func switchDuringRefresh() {
    frontmost = app
    keyboard.activate(app) {
      frontmost = "test.other"
      return app
    }
  }
  Preferences.setPerAppKeyboard(.thai, for: app)
  switchDuringRefresh()
  #expect(selected.isEmpty)
  Preferences.useLastKeyboard(for: app)
  switchDuringRefresh()
  #expect(Preferences.lastUsedKeyboards()[app] == "")
  frontmost = app
  keyboard.activate(app) { app }
  #expect(Preferences.lastUsedKeyboards()[app] == app + ".source")
}

@Test @MainActor func lastUsedKeyboardFollowsAnAppEvenWithAssistanceOffAndForgetsOnRemove() {
  let restore = preserveDefaults([
    "perAppKeyboards", "appOverrides", "lastUsedKeyboards", "appModes",
  ])
  defer { restore() }
  let app = "test.remember"
  let other = "test.other"
  let model = SettingsModel()
  model.setKeyboard(.lastUsed, for: app)
  model.setMode(.manual, for: app)
  model.setAssistant(false, for: app)
  let abc = KeyboardLayout.english.rawValue
  let thai = KeyboardLayout.thai.rawValue
  func activate(paused: Bool) -> String? {
    Preferences.keyboardIDOnActivation(of: app, frontmost: app, current: abc, paused: paused)
  }
  #expect(activate(paused: false) == nil)
  Preferences.rememberKeyboard(thai, for: app, paused: false)
  Preferences.rememberKeyboard(abc, for: app, paused: true)
  Preferences.rememberKeyboard(abc, for: other, paused: false)
  #expect(activate(paused: true) == nil)
  #expect(activate(paused: false) == thai)
  #expect(Preferences.lastUsedKeyboards()[other] == nil)
  #expect(SettingsModel().keyboard(for: app) == .lastUsed)
  model.setAssistant(nil, for: app)
  #expect(!model.configuredApps.contains(app))
  #expect(Preferences.lastUsedKeyboards()[app] == nil && Preferences.appModes()[app] == nil)
}

@Test @MainActor func usageCountHoldsOnlyCountsPerCommandMethodAppAndResult() {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = UserDefaults(suiteName: name)!
  defer { defaults.removePersistentDomain(forName: name) }
  let day = Date(timeIntervalSince1970: 1_790_000_000)
  for _ in 0..<2 {
    UsageCount.record(
      action: .layout, method: .clipboardFree, bundle: "com.example.Editor", status: .replaced,
      defaults: defaults, today: day)
  }
  UsageCount.record(
    action: nil, method: .keyboard, bundle: nil, status: .unverified, defaults: defaults,
    today: day.addingTimeInterval(86_400 * 3))
  let stored = defaults.dictionary(forKey: UsageCount.countsKey)
  #expect(
    stored as? [String: Int] == [
      "layout|clipboardFree|com.example.Editor|replaced": 2, "auto|keyboard|unknown|unverified": 1,
    ])
  #expect(defaults.string(forKey: UsageCount.sinceKey) == "2026-09-21")
  #expect(
    Set(defaults.persistentDomain(forName: name)?.keys.map { $0 } ?? [])
      == [UsageCount.countsKey, UsageCount.sinceKey])
  for action in ShortcutAction.allCases {
    let key = UsageCount.key(action: action, method: .standard, bundle: "b", status: .stale)
    #expect(key == "\(action.rawValue)|standard|b|stale")
  }
}

@Test(arguments: [false, true]) @MainActor
func inputMonitorTranslatesKeyFromActiveLayoutEvenWithStaleEventUnicode(shift: Bool) async throws {
  let layout = try #require(Keyboard.currentID.flatMap(KeyboardLayout.init(sourceID:)))
  let monitor = simulatedInputMonitor()
  var captured: [(text: String, layout: KeyboardLayout)] = []
  monitor.onTyping = { text, capturedLayout, _ in
    captured.append((text, capturedLayout))
  }

  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 37, keyDown: true))
  event.flags = shift ? .maskShift : []
  let english = shift ? "L" : "l"
  let thai = shift ? "ศ" : "ส"
  let staleCharacter = layout == .english ? thai : english
  let staleUnits = Array(staleCharacter.utf16)
  event.keyboardSetUnicodeString(stringLength: staleUnits.count, unicodeString: staleUnits)

  #expect(monitor.handle(.keyDown, event) != nil)
  await drainInputQueue()
  let item = try #require(captured.first)
  #expect(item.layout == layout)
  #expect(item.text == (layout == .english ? english : thai))
  #expect(Keyboard.convert(item.text, from: item.layout) == staleCharacter)
}

@Test(arguments: [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput], [false, true])
@MainActor
func disabledTapStaysOffWithoutPermission(event: CGEventType, allowed: Bool) async throws {
  let monitor = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, mayRunTap: { allowed })
  var lost = 0
  monitor.onAccessLost = { lost += 1 }
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  #expect(monitor.handle(event, key) != nil)
  await drainInputQueue()
  #expect(lost == (allowed ? 0 : 1))
}

@Test @MainActor func inputRecoveryStartsOncePerGrantAndWaitsForExplicitResume() {
  let monitor = simulatedInputMonitor()
  var recovery = InputRecovery()
  var running = false
  var starts = 0
  var stops = 0
  var canStart = false
  func recover(_ trigger: InputRecovery.Trigger, trusted: Bool) -> String? {
    recovery.enable(
      monitor, on: trigger, access: trusted ? .allApps : .missing, running: running, bundle: nil
    ) {
      starts += 1
      running = canStart
      return running
    } stop: {
      stops += 1
      running = false
    }
  }

  #expect(recover(.request, trusted: false) == S.needsAccessibility.s)
  #expect(recover(.poll, trusted: false) == nil)
  #expect(starts == 0)
  #expect(recover(.poll, trusted: true) == S.stopped.s)
  #expect(recover(.poll, trusted: true) == nil)
  #expect(starts == 1)
  canStart = true
  #expect(recover(.request, trusted: true) == S.ready.s)
  #expect(recover(.poll, trusted: true) == nil)
  #expect(starts == 2 && running)
  // Without the permission a running event tap blocks every key on the Mac, also while paused.
  for paused in [false, true] {
    monitor.paused = paused
    #expect(recover(.poll, trusted: false) == S.needsAccessibility.s)
    #expect(recover(.poll, trusted: false) == nil)
    #expect(!running)
    #expect(recover(.poll, trusted: true) == (paused ? nil : S.ready.s))
    #expect(running == !paused)
  }
  #expect(starts == 3 && stops == 2)
  // The system can keep saying yes. A new grant must still get one more try.
  monitor.paused = false
  #expect(recover(.poll, trusted: true) == nil)
  recovery.retryOnNextPoll()
  #expect(recover(.poll, trusted: true) == S.ready.s)
  starts = 2

  monitor.paused = true
  running = false
  canStart = false
  #expect(recover(.poll, trusted: false) == nil)
  #expect(recover(.request, trusted: false) == S.needsAccessibility.s)
  #expect(recover(.poll, trusted: true) == nil)
  #expect(recover(.poll, trusted: true) == nil)
  #expect(starts == 2 && monitor.paused)
  #expect(recover(.request, trusted: true) == S.stopped.s)
  #expect(starts == 3 && monitor.paused)
  canStart = true
  #expect(recover(.request, trusted: true) == S.ready.s)
  #expect(starts == 4 && running && !monitor.paused)
}

@Test @MainActor func inputRecoveryRestartsAListenerThatEndedWithoutANotice() {
  let monitor = simulatedInputMonitor()
  var recovery = InputRecovery()
  var running = false
  var starts = 0
  var refused = false
  var works = true
  var trusted = true
  func recover(_ trigger: InputRecovery.Trigger) -> String? {
    recovery.enable(
      monitor, on: trigger, access: trusted ? .allApps : .missing, running: running, bundle: nil
    ) {
      starts += 1
      running = works && !refused
      return !refused
    } stop: {
      running = false
    }
  }
  /// The listener ends while the permission stays, then the poll runs every second.
  func pollAfterItEnds() -> [String?] {
    running = false
    return (0..<4).map { _ in recover(.poll) }
  }

  #expect(recover(.request) == S.ready.s)
  #expect(recover(.poll) == nil)
  #expect(starts == 1)

  // One that is only off between two polls comes back by itself.
  running = false
  #expect(recover(.poll) == nil)
  running = true
  #expect(recover(.poll) == nil)
  #expect(starts == 1)

  // Every end gets one new start.
  for restart in 2...3 {
    #expect(pollAfterItEnds() == [nil, S.ready.s, nil, nil])
    #expect(starts == restart && running)
  }

  // A listener that starts but does not work is not started again every second.
  works = false
  #expect(pollAfterItEnds() == [nil, S.ready.s, nil, nil])
  #expect(starts == 4)

  // Neither is a refused one. The menu offers Try again.
  works = true
  #expect(recover(.request) == S.ready.s)
  #expect(recover(.poll) == nil)
  refused = true
  #expect(pollAfterItEnds() == [nil, S.stopped.s, nil, nil])
  #expect(starts == 6)

  // Pause keeps the listener off until the user resumes.
  refused = false
  #expect(recover(.request) == S.ready.s)
  #expect(recover(.poll) == nil)
  monitor.paused = true
  #expect(pollAfterItEnds() == [nil, nil, nil, nil])
  #expect(starts == 7 && monitor.paused)
  #expect(recover(.request) == S.ready.s)
  #expect(starts == 8 && !monitor.paused)

  // A listener can end before the first poll sees it work.
  recovery = InputRecovery()
  #expect(recover(.request) == S.ready.s)
  #expect(pollAfterItEnds() == [nil, S.ready.s, nil, nil])
  #expect(starts == 9)

  // Neither a long time without permission nor a long pause uses up the new start.
  running = false
  trusted = false
  #expect((0..<5).allSatisfy { _ in recover(.poll) == nil })
  trusted = true
  #expect(recover(.poll) == S.ready.s)
  #expect(pollAfterItEnds() == [nil, S.ready.s, nil, nil])
  #expect(starts == 11)
  monitor.paused = true
  #expect(pollAfterItEnds() == [nil, nil, nil, nil])
  #expect(recover(.request) == S.ready.s)
  #expect(pollAfterItEnds() == [nil, S.ready.s, nil, nil])
  #expect(starts == 13)

  // Try again after a failed start gives a new one too.
  refused = true
  #expect(pollAfterItEnds() == [nil, S.stopped.s, nil, nil])
  refused = false
  #expect(recover(.request) == S.ready.s)
  #expect(pollAfterItEnds() == [nil, S.ready.s, nil, nil])
  #expect(starts == 16)
}

@Test(arguments: [false, true]) @MainActor
func aNewListenerClosesAChooserWhoseReturnWouldReachTheEditor(accessLost: Bool) throws {
  launchTestApp()
  let visible = try #require(NSScreen.main?.visibleFrame)
  let anchor = AIResultAnchor(position: .topCenter, mouse: .zero, selection: nil, visible: visible)
  let monitor = simulatedInputMonitor()
  let model = QuickInputModel { _, _, _ in .failure(.unavailable) }
  let quick = QuickActionsWindow(model: model, panel: makeTestPanel())
  defer { quick.hide() }
  quick.onModeChange = { monitor.quickMode = $0 }
  func returnReachesTheEditor() throws -> Bool {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true))
    key.flags = []
    return monitor.handle(.keyDown, key) != nil
  }
  /// What `InputRecovery` and `InputMonitor.start` do around a new event tap. Without the
  /// permission the old one only stops.
  func restartTheListener() {
    if !accessLost { monitor.activateApp(enabled: true) }
    monitor.stop()
    quick.listenerRestarted()
  }

  quick.show(
    preferred: .quickActions, selection: .init(text: "Original", writable: nil), anchor: anchor)
  #expect(try quick.isMenu && !returnReachesTheEditor())
  restartTheListener()
  #expect(try !quick.isVisible && returnReachesTheEditor())

  quick.show(preferred: .quickActions, selection: nil, anchor: anchor)
  model.edit("Keep this draft")
  restartTheListener()
  #expect(quick.isVisible && model.text == "Keep this draft")
}

@Test @MainActor func resumeRestoresCapsLockChangedWhilePaused() async throws {
  let restore = preserveDefaults(["shortcut.layout"])
  defer { restore() }
  try #require(Preferences.save(Shortcut(key: 57, flags: .maskShift), for: .layout))
  let restorations = OSAllocatedUnfairLock(initialState: [Bool]())
  let locked = OSAllocatedUnfairLock(initialState: false)
  let monitor = simulatedInputMonitor(
    readCapsLock: { locked.withLock { $0 } },
    restoreCapsLock: { enabled in restorations.withLock { $0.append(enabled) } })
  var recovery = InputRecovery()
  func resume() -> String? {
    recovery.enable(monitor, on: .request, access: .allApps, running: true, bundle: nil) {
      Issue.record("Resume must reuse the active tap")
      return false
    } stop: {
    }
  }
  var actions: [ShortcutAction] = []
  monitor.onAction = { actions.append($0) }
  let caps = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 57, keyDown: true))
  let shift = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 56, keyDown: true))

  monitor.paused = true
  locked.withLock { $0 = true }
  caps.flags = .maskAlphaShift
  shift.flags = [.maskAlphaShift, .maskShift]
  #expect(monitor.handle(.flagsChanged, caps) != nil)
  #expect(monitor.handle(.flagsChanged, shift) != nil)
  #expect(resume() == S.ready.s)

  let now = ContinuousClock.now
  caps.flags = .maskShift
  #expect(monitor.handle(.flagsChanged, caps, now: now) == nil)
  await drainInputQueue()
  #expect(actions == [.layout])
  #expect(restorations.withLock { $0 } == [true])

  // A release during Pause must not suppress the next press inside the old bounce window.
  monitor.paused = true
  caps.flags = [.maskAlphaShift, .maskShift]
  #expect(monitor.handle(.flagsChanged, caps, now: now.advanced(by: .milliseconds(10))) != nil)
  #expect(resume() == S.ready.s)
  #expect(monitor.handle(.flagsChanged, caps, now: now.advanced(by: .milliseconds(100))) == nil)
  await drainInputQueue()
  #expect(actions == [.layout, .layout])
  #expect(restorations.withLock { $0 } == [true])
}

@Test(arguments: [50, 400], [false, true]) @MainActor
func capsLockUndoFiresOnceAcrossPressAndRelease(heldMilliseconds: Int, restoring: Bool) async throws
{
  let restore = preserveDefaults(["shortcut.undo"])
  defer { restore() }
  #expect(Preferences.save(Shortcut(key: 57, flags: [.maskControl, .maskShift]), for: .undo))
  let restorations = OSAllocatedUnfairLock(initialState: [Bool]())
  let monitor = simulatedInputMonitor(
    restoreCapsLock: { enabled in restorations.withLock { $0.append(enabled) } })
  monitor.capsLocked = false
  var actions: [ShortcutAction] = []
  monitor.onAction = { action in actions.append(action) }
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 57, keyDown: true))
  let now = ContinuousClock.now
  event.flags = [.maskControl, .maskShift]
  if restoring { event.flags.insert(.maskAlphaShift) }
  #expect(monitor.handle(.flagsChanged, event, now: now) == nil)
  await drainInputQueue()
  #expect(actions == [.undo])
  if restoring {
    event.flags.remove(.maskAlphaShift)
    #expect(monitor.handle(.flagsChanged, event, now: now.advanced(by: .milliseconds(5))) == nil)
  }
  #expect(
    monitor.handle(.flagsChanged, event, now: now.advanced(by: .milliseconds(heldMilliseconds)))
      == nil)
  #expect(
    monitor.handle(.keyUp, event, now: now.advanced(by: .milliseconds(heldMilliseconds))) == nil)
  await drainInputQueue()
  #expect(actions == [.undo])
  #expect(restorations.withLock { $0 } == (restoring ? [false] : []))
}

@Test(arguments: [false, true]) @MainActor
func rapidLayoutAndCapsLockUndoFireOnEveryPress(togglesLock: Bool) async throws {
  let restore = preserveDefaults(["shortcut.layout", "shortcut.undo"])
  defer { restore() }
  #expect(Preferences.save(Shortcut(key: 51, flags: .maskShift), for: .layout))
  #expect(Preferences.save(Shortcut(key: 57, flags: [.maskControl, .maskShift]), for: .undo))
  let monitor = simulatedInputMonitor()
  monitor.capsLocked = false
  var actions: [ShortcutAction] = []
  monitor.onAction = { action in actions.append(action) }
  let layout = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true))
  layout.flags = .maskShift
  let caps = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 57, keyDown: true))
  let shortcut: CGEventFlags = [.maskControl, .maskShift]
  let start = ContinuousClock.now

  for cycle in 0..<10 {
    let now = start.advanced(by: .milliseconds(cycle * 50))
    #expect(monitor.handle(.keyDown, layout, now: now) == nil)
    #expect(monitor.handle(.keyUp, layout, now: now.advanced(by: .milliseconds(1))) == nil)
    caps.flags = togglesLock ? shortcut.union(.maskAlphaShift) : shortcut
    #expect(monitor.handle(.flagsChanged, caps, now: now.advanced(by: .milliseconds(2))) == nil)
    caps.flags = shortcut
    if togglesLock {
      #expect(monitor.handle(.flagsChanged, caps, now: now.advanced(by: .milliseconds(4))) == nil)
    }
    #expect(monitor.handle(.flagsChanged, caps, now: now.advanced(by: .milliseconds(5))) == nil)
    #expect(!monitor.capsLocked)
  }

  await drainInputQueue()
  #expect(actions == Array(repeating: [.layout, .undo], count: 10).flatMap { $0 })
}

@Test @MainActor func capsLockRestorationIgnoresEarlyModifierReleaseAndResyncsOnTyping()
  async throws
{
  let restore = preserveDefaults(["shortcut.undo"])
  defer { restore() }
  #expect(Preferences.save(Shortcut(key: 57, flags: [.maskControl, .maskShift]), for: .undo))
  let monitor = simulatedInputMonitor()
  monitor.capsLocked = false
  var actions: [ShortcutAction] = []
  monitor.onAction = { action in actions.append(action) }
  let caps = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 57, keyDown: true))
  let keyEvent = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  let now = ContinuousClock.now
  caps.flags = [.maskControl, .maskShift, .maskAlphaShift]
  #expect(monitor.handle(.flagsChanged, caps, now: now) == nil)
  keyEvent.flags = [.maskAlphaShift]
  _ = monitor.handle(.keyDown, keyEvent, now: now.advanced(by: .milliseconds(10)))
  caps.flags = [.maskAlphaShift]
  _ = monitor.handle(.flagsChanged, caps, now: now.advanced(by: .milliseconds(20)))
  #expect(!monitor.capsLocked)
  caps.flags = []
  _ = monitor.handle(.flagsChanged, caps, now: now.advanced(by: .milliseconds(30)))
  #expect(!monitor.capsLocked)
  await drainInputQueue()
  #expect(actions == [.undo])
  // The alpha-shift state can change while secure input prevents the tap seeing Caps Lock.
  _ = monitor.handle(.keyDown, keyEvent, now: now.advanced(by: .milliseconds(300)))
  #expect(monitor.capsLocked)
}

@Test @MainActor func heldEscapeDoesNotInvalidateAnAIWriteAfterDismissal() async throws {
  let monitor = simulatedInputMonitor()
  monitor.hasActiveSessionWork = true
  monitor.dismissesAIOnEscape = true
  var received: [String] = []
  monitor.onDismissAI = { [weak monitor] in
    received.append("dismiss")
    monitor?.dismissesAIOnEscape = false
  }
  monitor.onInvalidate = { received.append("invalidate") }
  let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
  let up = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false))
  down.flags = []
  up.flags = []
  #expect(monitor.handle(.keyDown, down) == nil)
  await drainInputQueue()
  #expect(received == ["dismiss"])
  down.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
  #expect(monitor.handle(.keyDown, down) == nil)
  #expect(monitor.handle(.keyUp, up) == nil)
  await drainInputQueue()
  #expect(received == ["dismiss"])

  down.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
  #expect(monitor.handle(.keyDown, down) != nil)
  #expect(monitor.handle(.keyUp, up) != nil)
  await drainInputQueue()
  #expect(received == ["dismiss", "invalidate"])
}

@Test @MainActor func escapeCaptureEndsWhenTheTapStopsOrIsDisabled() throws {
  let monitor = simulatedInputMonitor()
  let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
  let up = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false))
  down.flags = []
  up.flags = []
  for interruption: CGEventType? in [.tapDisabledByTimeout, .tapDisabledByUserInput, nil] {
    monitor.dismissesAIOnEscape = true
    #expect(monitor.handle(.keyDown, down) == nil)
    monitor.dismissesAIOnEscape = false
    if let interruption {
      _ = monitor.handle(interruption, down)
    } else {
      monitor.stop()
    }
    #expect(monitor.handle(.keyUp, up) != nil)
  }
}

@Test @MainActor func aiResultClicksPassThroughWithoutCancellingWritesOrStartingSelectionDrags()
  async throws
{
  let monitor = simulatedInputMonitor()
  monitor.hasActiveSessionWork = true
  monitor.scrollTargets.result = .init(
    id: UUID(), bounds: CGRect(x: 100, y: 100, width: 100, height: 100))
  var invalidations = 0
  var drags = 0
  monitor.onInvalidate = { invalidations += 1 }
  monitor.onSelectionDragEnded = { _ in drags += 1 }
  let inside = CGPoint(x: 120, y: 120)
  let outside = CGPoint(x: 40, y: 120)
  func send(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton = .left) throws {
    let event = try #require(
      CGEvent(
        mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button))
    #expect(monitor.handle(type, event) != nil)
  }

  try send(.rightMouseDown, inside, .right)
  try send(.otherMouseDown, inside, .center)
  try send(.leftMouseDown, inside)
  monitor.scrollTargets.result = nil  // Close can hide the panel before the queue drains.
  try send(.leftMouseDragged, outside)
  try send(.leftMouseUp, outside)
  await drainInputQueue()
  #expect(invalidations == 0 && drags == 0)

  try send(.leftMouseDown, inside)
  await drainInputQueue()
  #expect(invalidations == 1)
}

@Test(arguments: [false, true]) @MainActor
func manualScrollDismissesPendingOrVisibleSelectionOnce(drainBeforeScroll: Bool) async throws {
  let restore = preserveDefaults(["layoutMode"])
  defer { restore() }
  Preferences.selectMode("Manual")
  let monitor = simulatedInputMonitor()
  var received: [String] = []
  monitor.onSelectionDragEnded = { _ in received.append("drag") }
  monitor.onScrollAfterDrag = { received.append("dismiss") }
  monitor.onInvalidate = { received.append("invalidate") }
  let start = CGPoint(x: 10, y: 30)
  let end = CGPoint(x: 80, y: 30)
  for (type, point): (CGEventType, CGPoint) in [
    (.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end),
  ] {
    let event = try #require(
      CGEvent(
        mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
    #expect(monitor.handle(type, event) != nil)
  }
  if drainBeforeScroll {
    let touch = try #require(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)
    )
    touch.setIntegerValueField(
      .scrollWheelEventScrollPhase, value: Int64(CGScrollPhase.mayBegin.rawValue))
    #expect(monitor.handle(.scrollWheel, touch) != nil)
    await drainInputQueue()
    #expect(received == ["invalidate", "drag"])
  }
  let wheel = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0))
  #expect(monitor.handle(.scrollWheel, wheel) != nil)
  await drainInputQueue()
  #expect(monitor.handle(.scrollWheel, wheel) != nil)
  await drainInputQueue()
  #expect(received == ["invalidate", "drag", "dismiss"])
}

@Test @MainActor func aQueuedScrollCountsAsPendingInput() async throws {
  let monitor = simulatedInputMonitor()
  monitor.hasActiveSessionWork = true
  let wheel = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0))
  #expect(monitor.handle(.scrollWheel, wheel) != nil)
  #expect(monitor.hasPendingInput)
  await drainInputQueue()
  #expect(!monitor.hasPendingInput)
}

@Test @MainActor func manualScrollInvalidatesOnlyWhenSessionWorkOrTypingIsPending()
  async throws
{
  let restore = preserveDefaults(["layoutMode"])
  defer { restore() }
  Preferences.selectMode("Manual")
  let monitor = simulatedInputMonitor()
  var invalidations = 0
  monitor.onInvalidate = { invalidations += 1 }
  let event = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
  #expect(monitor.handle(.scrollWheel, event) != nil)
  await drainInputQueue()
  #expect(invalidations == 0)
  monitor.hasActiveSessionWork = true
  _ = monitor.handle(.scrollWheel, event)
  await drainInputQueue()
  #expect(invalidations == 1)
  monitor.hasActiveSessionWork = false
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  _ = monitor.handle(.keyDown, key)
  _ = monitor.handle(.scrollWheel, event)
  await drainInputQueue()
  #expect(invalidations == 2)
}

@Test @MainActor func aiResultOwnsScrollGestureAndMomentumWithoutInvalidatingSource()
  async throws
{
  let monitor = simulatedInputMonitor()
  monitor.hasActiveSessionWork = true
  let id = UUID()
  let inside = CGPoint(x: 120, y: 120)
  let outside = CGPoint(x: 60, y: 60)
  monitor.scrollTargets.result = .init(
    id: id, bounds: CGRect(x: 100, y: 100, width: 100, height: 100))
  var delivered: [UUID] = []
  var invalidations = 0
  monitor.onResultScroll = { _, owner in delivered.append(owner) }
  monitor.onInvalidate = { invalidations += 1 }

  func wheel(
    at point: CGPoint, phase: CGScrollPhase? = nil, momentum: CGMomentumScrollPhase = .none
  ) throws -> CGEvent {
    let event = try #require(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0,
        wheel3: 0))
    event.location = point
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
    event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
    return event
  }

  #expect(monitor.handle(.scrollWheel, try wheel(at: inside, phase: .began)) == nil)
  #expect(monitor.handle(.scrollWheel, try wheel(at: outside, phase: .changed)) == nil)
  #expect(monitor.handle(.scrollWheel, try wheel(at: outside, phase: .ended)) == nil)
  monitor.scrollTargets.result = nil
  #expect(monitor.handle(.scrollWheel, try wheel(at: outside, momentum: .begin)) == nil)
  #expect(monitor.handle(.scrollWheel, try wheel(at: outside, momentum: .end)) == nil)
  await drainInputQueue()
  #expect(delivered == Array(repeating: id, count: 5))
  #expect(invalidations == 0)

  monitor.scrollTargets.result = .init(
    id: id, bounds: CGRect(x: 100, y: 100, width: 100, height: 100))
  #expect(monitor.handle(.scrollWheel, try wheel(at: outside, phase: .began)) != nil)
  // The event still reports the old point, but the live cursor is over the result.
  #expect(
    monitor.handle(.scrollWheel, try wheel(at: outside, phase: .changed), scrollPointer: inside)
      == nil)
  #expect(monitor.handle(.scrollWheel, try wheel(at: inside, phase: .cancelled)) == nil)
  await drainInputQueue()
  #expect(invalidations == 1)

  #expect(monitor.handle(.scrollWheel, try wheel(at: inside)) == nil)
  #expect(monitor.handle(.scrollWheel, try wheel(at: outside)) != nil)
  await drainInputQueue()
  #expect(delivered == Array(repeating: id, count: 8))
  #expect(invalidations == 2)

  // A new answer at the same point must not inherit an earlier answer's gesture.
  let next = UUID()
  delivered.removeAll()
  #expect(monitor.handle(.scrollWheel, try wheel(at: inside, phase: .began)) == nil)
  monitor.scrollTargets.result = .init(
    id: next, bounds: CGRect(x: 100, y: 100, width: 100, height: 100))
  #expect(monitor.handle(.scrollWheel, try wheel(at: inside, phase: .changed)) == nil)
  #expect(monitor.handle(.scrollWheel, try wheel(at: inside, phase: .ended)) == nil)
  // An independent wheel notch belongs to the new answer, but cannot transfer the swipe.
  #expect(monitor.handle(.scrollWheel, try wheel(at: inside)) == nil)
  #expect(monitor.handle(.scrollWheel, try wheel(at: inside, momentum: .begin)) == nil)
  #expect(monitor.handle(.scrollWheel, try wheel(at: inside, momentum: .end)) == nil)
  #expect(monitor.handle(.scrollWheel, try wheel(at: inside, phase: .began)) == nil)
  await drainInputQueue()
  #expect(delivered == [id, id, id, next, id, id, next])
  #expect(invalidations == 2)
}

@Test @MainActor func aiPresentationAndModelPreferencesAreIndependent() throws {
  let name = TestSettings.suite("ai-preferences")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }

  #expect(Preferences.showsSelectionButton(defaults: defaults))
  #expect(Preferences.resultPosition(defaults: defaults) == .selection)
  for route in ModelRoute.allCases {
    #expect(Preferences.modelID(route, defaults: defaults) == LocalModel.appleID)
  }

  #expect(Preferences.resultMode(.translation, defaults: defaults) == .suggestFirst)
  #expect(Preferences.resultMode(.rewrite, defaults: defaults) == .suggestFirst)

  let local = try #require(LocalModel.catalog.first)
  Preferences.setResultMode(.suggestFirst, for: .translation, defaults: defaults)
  Preferences.setResultMode(.replaceWhenPossible, for: .rewrite, defaults: defaults)
  Preferences.setModelID(local.id, for: .rewriteThai, defaults: defaults)
  Preferences.setShowsNotice(false, for: .layout, defaults: defaults)
  Preferences.setShowsSelectionButton(false, defaults: defaults)
  Preferences.setResultPosition(.mouse, defaults: defaults)

  let reopened = try #require(UserDefaults(suiteName: name))
  #expect(Preferences.resultMode(.translation, defaults: reopened) == .suggestFirst)
  #expect(Preferences.resultMode(.rewrite, defaults: reopened) == .replaceWhenPossible)
  #expect(Preferences.modelID(.thaiToEnglish, defaults: reopened) == LocalModel.appleID)
  #expect(Preferences.modelID(.rewriteThai, defaults: reopened) == local.id)
  #expect(Preferences.noticesEnabled(defaults: reopened))
  #expect(!Preferences.showsNotice(.layout, defaults: reopened))
  #expect(Preferences.showsNotice(.translation, defaults: reopened))
  #expect(!Preferences.showsSelectionButton(defaults: reopened))
  #expect(Preferences.resultPosition(defaults: reopened) == .mouse)

  Preferences.setNoticesEnabled(false, defaults: reopened)
  #expect(!Preferences.noticesEnabled(defaults: reopened))
  #expect(!Preferences.showsNotice(.translation, defaults: reopened))
  #expect(!Preferences.showsNotice(.rewrite, defaults: reopened))
  #expect(Preferences.showsCommandNotice(.translation, defaults: reopened))
  Preferences.setNoticesEnabled(true, defaults: reopened)
  #expect(Preferences.showsNotice(.translation, defaults: reopened))
  #expect(!Preferences.showsNotice(.layout, defaults: reopened))
}

@Test @MainActor func modelPreferencesInheritLegacyChoicesAndResetOnlyRemovedModels() throws {
  let name = TestSettings.suite("model-routes")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let first = LocalModel.chinda4.id
  let second = LocalModel.packs.contains(.gemmaANE) ? LocalModel.gemmaANE.id : LocalModel.appleID
  defaults.set(first, forKey: "aiModel.translation")
  defaults.set(second, forKey: "aiModel.rewrite")
  func choices(_ store: UserDefaults) -> [String] {
    ModelRoute.allCases.map { Preferences.modelID($0, defaults: store) }
  }
  #expect(choices(defaults) == [first, first, LocalModel.appleID, second, second])
  Preferences.setModelID(LocalModel.appleID, for: .englishToThai, defaults: defaults)
  Preferences.setModelID(first, for: .rewriteEnglish, defaults: defaults)
  let reopened = try #require(UserDefaults(suiteName: name))
  #expect(choices(reopened) == [first, LocalModel.appleID, LocalModel.appleID, second, first])
  if second != LocalModel.appleID {
    Preferences.clearModelID(second, defaults: reopened)
    #expect(
      choices(reopened)
        == [first, LocalModel.appleID, LocalModel.appleID, LocalModel.appleID, first])
    #expect(reopened.object(forKey: "aiModel.rewrite") == nil)
    #expect(reopened.string(forKey: "aiModel.translation") == first)
  }
  Preferences.clearModelID(first, defaults: reopened)
  #expect(
    choices(reopened) == Array(repeating: LocalModel.appleID, count: ModelRoute.allCases.count))
  #expect(reopened.object(forKey: "aiModel.translation") == nil)
  reopened.set("unknown-model", forKey: "aiModel.translation.th")
  #expect(Preferences.modelID(.thaiToEnglish, defaults: reopened) == LocalModel.appleID)
}

@Test @MainActor func openQuickActionPickerOwnsReturnEscapeAndArrowKeys() async throws {
  let monitor = simulatedInputMonitor()
  monitor.quickMode = .picking
  monitor.dismissesAIOnEscape = true
  var dismissed = false
  var changes = 0
  monitor.onDismissAI = { dismissed = true }
  monitor.onInvalidate = { changes += 1 }
  for code: CGKeyCode in [36, 53, 123, 124] {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    key.flags = []
    #expect(monitor.handle(.keyDown, key) != nil)
  }
  await drainInputQueue()
  #expect(!dismissed && changes == 0)
  monitor.quickMode = .menu
  let confirm = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true))
  confirm.flags = []
  #expect(monitor.handle(.keyDown, confirm) == nil)
}

@Test @MainActor func savedTranslationTargetIgnoresObsoleteLanguagesAndKeepsTheOriginalSetting()
  throws
{
  let suite = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  #expect(Preferences.translationTarget(defaults: defaults) == .thai)
  for identifier in ["fr", "ja", "en-US", "th-TH", ""] {
    defaults.set(identifier, forKey: "translationTarget")
    let options = Preferences.aiOptions(defaults: defaults)
    #expect(options.target == nil)
    #expect(options.preferredTarget == (identifier == "en-US" ? .english : .thai))
    #expect(defaults.string(forKey: "translationTarget") == identifier)
  }
  Preferences.setTranslationTarget(.english, defaults: defaults)
  Preferences.setTranslationTarget(.init(identifier: "fr"), defaults: defaults)
  #expect(Preferences.aiOptions(defaults: defaults).preferredTarget == .english)
  Preferences.setTranslationTarget(nil, defaults: defaults)
  #expect(Preferences.translationTarget(defaults: defaults) == .thai)
  #expect(defaults.object(forKey: "translationTarget") == nil)
}

@Test(arguments: [ShortcutAction.screenshot, .captureText]) @MainActor
func screenshotShortcutReservesEscapeButNeverStealsPaste(_ action: ShortcutAction) async throws {
  let keys = featureKeys + ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(keys)
  defer { restore() }
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  turnOn(.ai, .captureText)
  let monitor = simulatedInputMonitor()
  var events: [String] = []
  monitor.onAction = { events.append($0.rawValue) }
  monitor.onActionAtPoint = { [weak monitor] action, _, id in
    monitor?.trackScreenCapture(id, copiesText: action == .captureText)
  }
  monitor.onDismissAI = { events.append("cancel") }
  let trigger = try #require(
    CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(action.defaultShortcut.key), keyDown: true))
  trigger.flags = [.maskControl, .maskAlternate, .maskCommand]
  let paste = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
  paste.flags = .maskCommand
  let cancel = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
  cancel.flags = []
  #expect(monitor.handle(.keyDown, trigger) == nil)
  #expect(monitor.quickMode == nil)
  #expect(monitor.handle(.keyDown, cancel) == nil)
  #expect(monitor.handle(.keyUp, cancel) == nil)
  #expect(monitor.handle(.keyDown, paste) != nil)
  await drainInputQueue()
  #expect(events == [action.rawValue, "cancel"])
  monitor.paused = true
  #expect(monitor.handle(.keyDown, trigger) != nil)
  monitor.paused = false
  monitor.activateApp(enabled: false)
  #expect(monitor.handle(.keyDown, trigger) != nil)
}

@Test(arguments: [false, true], [false, true]) @MainActor
func captureTextLeavesPasteWithTheSourceUntilQuickActionsReopens(opening: Bool, cancel: Bool)
  async throws
{
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  turnOn(.ai, .captureText)
  _ = NSApplication.shared
  let monitor = simulatedInputMonitor()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  board.setString("Explicit paste", forType: .string)
  var reads = 0
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in .failure(.failed) }
  let chooser = QuickActionsWindow(
    model: model, panel: panel,
    pasteboard: {
      reads += 1
      return board
    })
  defer { chooser.hide() }
  chooser.onModeChange = { monitor.quickMode = $0 }
  monitor.onQuickKey = { [weak chooser] in chooser?.handle($0) }
  monitor.onActionAtPoint = { [weak monitor, weak chooser] action, _, id in
    monitor?.trackScreenCapture(id, copiesText: action == .captureText)
    if action == .captureText {
      chooser?.releaseMenuKeys()
    } else {
      chooser?.shortcut(action)
    }
  }
  monitor.onDismissAI = { [weak monitor] in monitor?.trackScreenCapture(nil, copiesText: true) }
  func showChooser() {
    chooser.show(
      preferred: .quickActions, selection: .init(text: "Selected", writable: nil), anchor: nil)
  }
  func key(_ code: CGKeyCode, _ flags: CGEventFlags) throws -> CGEvent {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    event.flags = flags
    return event
  }
  let shortcuts: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
  let paste = try key(9, .maskCommand)
  if opening { monitor.quickMode = .opening } else { showChooser() }
  let capture = try key(26, shortcuts)
  #expect(monitor.handle(.keyDown, capture) == nil)
  if cancel {
    let escape = try key(53, [])
    #expect(monitor.handle(.keyDown, escape) == nil)
  }
  #expect(monitor.handle(.keyDown, paste) != nil)
  #expect(monitor.handle(.keyUp, paste) != nil)
  if opening { showChooser() }
  await drainInputQueue()
  #expect(reads == 0)
  #expect(chooser.isMenu && !panel.isKeyWindow && model.text.isEmpty)

  let reopen = try key(29, shortcuts)
  #expect(monitor.handle(.keyDown, reopen) == nil)
  await drainInputQueue()
  #expect(monitor.handle(.keyDown, paste) == nil)
  await drainInputQueue()
  #expect(reads == 1 && model.text == "Explicit paste")
}

@Test @MainActor func screenshotEscapeFollowsTheImageIntoQuickActions() async throws {
  let monitor = simulatedInputMonitor()
  let id = UUID()
  monitor.trackScreenCapture(id, copiesText: false)
  monitor.dismissesAIOnEscape = true
  #expect(!monitor.allowsScreenCopy(id))
  var dismissed = false
  monitor.onDismissAI = { dismissed = true }
  let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
  escape.flags = []
  #expect(monitor.handle(.keyDown, escape) == nil)
  monitor.trackScreenCapture(nil, copiesText: false)
  monitor.quickMode = .editor
  await drainInputQueue()
  #expect(dismissed)
}

@Test @MainActor func perAppAIPreferencesInheritIndependentlyAndClearOnRemoval() throws {
  let key = TestSettings.suite("PimTests")
  let d = try #require(UserDefaults(suiteName: key))
  defer { d.removePersistentDomain(forName: key) }
  let chat = "test.chat"
  let mail = "test.mail"
  Preferences.setAssistantEnabled(true, for: chat, defaults: d)
  d.set("formal", forKey: "rewriteTone")
  Preferences.setAppAI(.init(tone: .friendly), for: chat, defaults: d)
  Preferences.setAppAI(.init(rewrite: .replaceWhenPossible), for: mail, defaults: d)
  #expect(Preferences.aiOptions(in: chat, defaults: d).tone == .friendly)
  #expect(Preferences.aiOptions(in: mail, defaults: d).tone == .formal)
  #expect(Preferences.resultMode(.translation, in: chat, defaults: d) == .suggestFirst)
  #expect(Preferences.resultMode(.translation, in: mail, defaults: d) == .suggestFirst)
  #expect(Preferences.resultMode(.rewrite, in: chat, defaults: d) == .suggestFirst)
  #expect(Preferences.resultMode(.rewrite, in: mail, defaults: d) == .replaceWhenPossible)
  Preferences.setAssistantEnabled(nil, for: chat, defaults: d)
  #expect(Preferences.appAI(in: chat, defaults: d) == AppAIRule())
  #expect(Preferences.aiOptions(in: chat, defaults: d).tone == .formal)
  #expect(Preferences.appAI(in: mail, defaults: d).rewrite == .replaceWhenPossible)
}

@Test(arguments: [nil, "upgrade", "suggestFirst", "replaceWhenPossible"]) @MainActor
func legacyTranslateRulesAlwaysPreviewOnBothLaunches(legacy: String?) throws {
  let suite = TestSettings.suite("PimTests.translate-preview")
  let first = try #require(UserDefaults(suiteName: suite))
  defer { first.removePersistentDomain(forName: suite) }
  let bundle = "test.editor"
  if let legacy {
    first.set(ModelMode.custom.rawValue, forKey: "modelMode")
    Preferences.setTaskModel(LocalModel.chinda4.id, for: .translation, defaults: first)
    first.set("replaceWhenPossible", forKey: "resultMode.rewrite")
    var app = ["tone": "formal", "rewrite": "suggestFirst"]
    if legacy != "upgrade" {
      first.set(legacy, forKey: "resultMode.translation")
      app["translation"] = legacy
    }
    first.set([bundle: app], forKey: "appAI")
  }
  let models = LocalModelStore()
  for defaults in [first, try #require(UserDefaults(suiteName: suite))] {
    #expect(Preferences.resultMode(.translation, defaults: defaults) == .suggestFirst)
    #expect(Preferences.resultMode(.translation, in: bundle, defaults: defaults) == .suggestFirst)
    #expect(
      Preferences.resultMode(.rewrite, defaults: defaults)
        == (legacy == nil ? .suggestFirst : .replaceWhenPossible))
    #expect(Preferences.resultMode(.rewrite, in: bundle, defaults: defaults) == .suggestFirst)
    #expect(
      Preferences.aiOptions(in: bundle, defaults: defaults).tone
        == (legacy == nil ? .standard : .formal))
    #expect(
      models.selectedID(for: .englishToThai, defaults: defaults)
        == (legacy == nil ? LocalModel.appleID : LocalModel.chinda4.id))
  }
}
