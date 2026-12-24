import AppKit
import Testing
import os

@testable import TypingAssistant

@MainActor final class VoiceKeyboard {
  let input: InputMonitor
  let secure = OSAllocatedUnfairLock(initialState: false)
  var actions: [VoiceInputAction] = []
  var now = ContinuousClock.now

  init(shortcuts: VoiceShortcuts? = VoiceShortcuts(), ownApp: Bool = false) {
    input = InputMonitor(
      secureInputEnabled: { [secure] in secure.withLock { $0 } }, isOwnAppFrontmost: { ownApp },
      voiceShortcuts: { shortcuts })
    input.voiceFieldContains = { CGRect(x: 0, y: 0, width: 140, height: 80).contains($0) }
    input.onVoice = { [weak self] in self?.actions.append($0) }
  }

  @discardableResult func send(
    _ type: CGEventType, _ key: CGKeyCode, _ flags: CGEventFlags = [], repeated: Bool = false
  )
    -> Bool
  {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type != .keyUp)!
    event.flags = flags
    if repeated { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    now = now.advanced(by: .milliseconds(40))
    return input.handle(type, event, now: now) != nil
  }

  @discardableResult func mouse(
    _ type: CGEventType, at point: CGPoint = .init(x: 20, y: 50), clicks: Int64 = 1
  ) -> Bool {
    let button: CGMouseButton =
      type == .rightMouseDown || type == .rightMouseUp ? .right : .left
    let event = CGEvent(
      mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)!
    event.flags = []
    event.setIntegerValueField(.mouseEventClickState, value: clicks)
    now = now.advanced(by: .milliseconds(40))
    return input.handle(type, event, now: now) != nil
  }

  func tapFn() {
    send(.flagsChanged, 63, .maskSecondaryFn)
    send(.flagsChanged, 63)
  }

  func drain() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}

@Test @MainActor func voiceShortcutDoubleTapStartsHandsFreeAndNextTapStops() async {
  let keyboard = VoiceKeyboard()
  keyboard.tapFn()
  await keyboard.drain()
  #expect(keyboard.actions.isEmpty)
  keyboard.tapFn()
  await keyboard.drain()
  #expect(keyboard.actions == [.start])
  keyboard.tapFn()
  await keyboard.drain()
  #expect(keyboard.actions == [.start, .stop])
  #expect(keyboard.input.voiceIsActive)
  keyboard.input.resetVoice()
  #expect(!keyboard.input.voiceIsActive)
}

@Test @MainActor func voiceShortcutHoldStartsBeforeRelease() async throws {
  let keyboard = VoiceKeyboard()
  #expect(keyboard.send(.flagsChanged, 63, .maskSecondaryFn))
  for _ in 0..<100 where keyboard.actions.isEmpty {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(keyboard.actions == [.startHold])
  #expect(keyboard.send(.flagsChanged, 63))
  await keyboard.drain()
  #expect(keyboard.actions == [.startHold, .stop])
}

@Test @MainActor func voiceShortcutFnDeleteEditsDuringHandsFreeDictation() async {
  let keyboard = VoiceKeyboard()
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  #expect(keyboard.send(.flagsChanged, 63, .maskSecondaryFn))
  #expect(keyboard.send(.keyDown, 117, .maskSecondaryFn))
  #expect(keyboard.send(.keyUp, 117, .maskSecondaryFn))
  #expect(keyboard.send(.flagsChanged, 63))
  await keyboard.drain()
  #expect(keyboard.actions == [.start, .edit])
  #expect(keyboard.input.voiceIsActive)
  keyboard.tapFn()
  await keyboard.drain()
  #expect(keyboard.actions.last == .stop)
}

@Test(arguments: [CGKeyCode(36), 76, 0], [false, true]) @MainActor
func voiceShortcutTypingOrReturnForwardsAndRejectsLateWrites(
  key: CGKeyCode, finishing: Bool
) async {
  let keyboard = VoiceKeyboard()
  keyboard.tapFn()
  keyboard.tapFn()
  if finishing { keyboard.tapFn() }
  await keyboard.drain()
  #expect(keyboard.input.voiceIsActive)
  #expect(keyboard.send(.keyDown, key))
  #expect(!keyboard.input.voiceIsActive)
  await keyboard.drain()
  #expect(keyboard.actions.last == .interrupt)
}

@Test(arguments: [false, true])
@MainActor func voiceBackspaceKeepsTheMicrophoneActive(held: Bool) async throws {
  let keyboard = VoiceKeyboard()
  if held {
    keyboard.send(.flagsChanged, 63, .maskSecondaryFn)
    for _ in 0..<100 where keyboard.actions.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
  } else {
    keyboard.tapFn()
    keyboard.tapFn()
  }
  await keyboard.drain()
  try #require(keyboard.actions == [held ? .startHold : .start])
  for key: CGKeyCode in [51, 117, 123, 124, 125, 126, 115, 116, 119, 121] {
    let flags: CGEventFlags =
      key >= 123 ? [.maskSecondaryFn, .maskNumericPad] : (held ? .maskSecondaryFn : [])
    #expect(keyboard.send(.keyDown, key, flags))
    #expect(keyboard.send(.keyDown, key, flags, repeated: true))
    #expect(keyboard.send(.keyUp, key, flags))
    await keyboard.drain()
    #expect(keyboard.actions.suffix(2) == [.edit, .edit])
  }
  #expect(keyboard.mouse(.leftMouseDown))
  #expect(keyboard.mouse(.leftMouseUp))
  await keyboard.drain()
  #expect(keyboard.actions == [held ? .startHold : .start] + Array(repeating: .edit, count: 21))
  #expect(keyboard.input.voiceIsActive)
  if held { keyboard.send(.flagsChanged, 63) } else { keyboard.tapFn() }
  await keyboard.drain()
  #expect(keyboard.actions.last == .stop)
  #expect(keyboard.send(.keyDown, 51))
  await keyboard.drain()
  #expect(keyboard.actions.last == .interrupt)
}

@Test(arguments: ["select", "shortcut", "drag", "doubleClick", "secure", "outside"])
@MainActor func voiceShortcutStopsOnSelectionAndUnsafeEdits(reason: String) async {
  let keyboard = VoiceKeyboard()
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  switch reason {
  case "select": keyboard.send(.keyDown, 123, .maskShift)
  case "shortcut": keyboard.send(.keyDown, 51, .maskCommand)
  case "doubleClick": keyboard.mouse(.leftMouseDown, clicks: 2)
  case "outside": keyboard.mouse(.leftMouseDown, at: CGPoint(x: 200, y: 50))
  case "secure":
    keyboard.secure.withLock { $0 = true }
    keyboard.mouse(.leftMouseDown)
  default:
    keyboard.mouse(.leftMouseDown)
    keyboard.mouse(.leftMouseDragged, at: CGPoint(x: 100, y: 50))
    keyboard.mouse(.leftMouseUp, at: CGPoint(x: 100, y: 50))
  }
  await keyboard.drain()
  #expect(!keyboard.input.voiceIsActive)
  #expect(keyboard.actions.last == .interrupt)
}

@Test @MainActor func voiceShortcutEscapeCancelsAndConsumesOnlyItsOwnKeystroke() async {
  let keyboard = VoiceKeyboard()
  #expect(keyboard.send(.keyDown, 53))
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  #expect(!keyboard.send(.keyDown, 53))
  #expect(!keyboard.input.voiceIsActive)
  await keyboard.drain()
  #expect(keyboard.actions == [.start, .cancel])
  keyboard.input.resetVoice()
  #expect(!keyboard.send(.keyUp, 53))
  #expect(keyboard.send(.keyDown, 53))
}

@Test @MainActor func voiceShortcutCustomToggleCapturesOnlyAssignedChordOnce() async {
  let modifiers: CGEventFlags = [.maskControl, .maskShift]
  var shortcuts = VoiceShortcuts()
  shortcuts.single = Shortcut(key: 2, flags: modifiers)
  let keyboard = VoiceKeyboard(shortcuts: shortcuts)
  #expect(keyboard.send(.keyDown, 2, .maskControl))
  #expect(!keyboard.send(.keyDown, 2, modifiers))
  #expect(!keyboard.send(.keyDown, 2, modifiers, repeated: true))
  #expect(!keyboard.send(.keyUp, 2))
  await keyboard.drain()
  #expect(keyboard.actions == [.start])
  #expect(!keyboard.send(.keyDown, 2, modifiers))
  #expect(!keyboard.send(.keyUp, 2, modifiers))
  await keyboard.drain()
  #expect(keyboard.actions == [.start, .stop])
}

@Test @MainActor func voiceShortcutReleasesItsKeyAfterAMissedKeyUp() async {
  var shortcuts = VoiceShortcuts()
  shortcuts.single = Shortcut(key: 49, flags: .maskAlternate)
  let keyboard = VoiceKeyboard(shortcuts: shortcuts)
  #expect(!keyboard.send(.keyDown, 49, .maskAlternate))
  keyboard.secure.withLock { $0 = true }
  #expect(keyboard.send(.keyUp, 49, .maskAlternate))
  keyboard.secure.withLock { $0 = false }
  #expect(keyboard.send(.keyDown, 49))
  #expect(keyboard.send(.keyDown, 49, repeated: true))
  #expect(keyboard.send(.keyUp, 49))
}

@Test(arguments: [CGKeyCode(61), 62]) @MainActor
func voiceShortcutRightModifierDoubleTapDoesNotCaptureOtherKeys(key: CGKeyCode) async {
  var shortcuts = VoiceShortcuts()
  shortcuts.twice = Shortcut(key: Int64(key), flags: [])
  shortcuts.hold = .unassigned
  let flag: CGEventFlags = key == 61 ? .maskAlternate : .maskControl
  let keyboard = VoiceKeyboard(shortcuts: shortcuts)
  keyboard.tapFn()
  keyboard.tapFn()
  #expect(keyboard.send(.flagsChanged, key, flag))
  #expect(keyboard.send(.keyDown, 13, flag))
  #expect(keyboard.send(.flagsChanged, key))
  #expect(keyboard.send(.flagsChanged, key, flag))
  #expect(keyboard.send(.flagsChanged, key))
  await keyboard.drain()
  #expect(keyboard.actions.isEmpty)
  #expect(keyboard.send(.flagsChanged, key, flag))
  #expect(keyboard.send(.flagsChanged, key))
  await keyboard.drain()
  #expect(keyboard.actions == [.start])
  keyboard.tapFn()
  await keyboard.drain()
  #expect(keyboard.actions == [.start])
  #expect(keyboard.send(.flagsChanged, key, flag))
  await keyboard.drain()
  #expect(keyboard.actions == [.start, .stop])
}

@Test @MainActor func voiceShortcutModifierCombinationsDoNotArmDictation() async throws {
  let keyboard = VoiceKeyboard()
  #expect(keyboard.send(.flagsChanged, 63, .maskSecondaryFn))
  #expect(keyboard.send(.keyDown, 123, .maskSecondaryFn))
  #expect(keyboard.send(.keyUp, 123, .maskSecondaryFn))
  #expect(keyboard.send(.flagsChanged, 63))
  #expect(keyboard.send(.flagsChanged, 63, [.maskSecondaryFn, .maskShift]))
  #expect(keyboard.send(.flagsChanged, 63, .maskShift))
  #expect(keyboard.send(.flagsChanged, 63, .maskSecondaryFn))
  #expect(keyboard.send(.flagsChanged, 56, [.maskSecondaryFn, .maskShift]))
  try await Task.sleep(for: .milliseconds(330))
  #expect(!keyboard.input.voiceIsActive)
  #expect(keyboard.actions.isEmpty)
}

@Test(arguments: ["pause", "app", "disabled", "stop", "picker", "AI"])
@MainActor func voiceShortcutContextChangesInterruptActiveCapture(change: String) async {
  let keyboard = VoiceKeyboard()
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  switch change {
  case "pause": keyboard.input.paused = true
  case "app": keyboard.input.activateApp(enabled: true, bundle: "different.app")
  case "disabled": keyboard.input.activateApp(enabled: false)
  case "stop": keyboard.input.stop()
  case "picker": keyboard.input.quickMode = .picking
  default: keyboard.input.dismissesAIOnEscape = true
  }
  #expect(!keyboard.input.voiceIsActive)
  await keyboard.drain()
  #expect(keyboard.actions == [.start, .interrupt])
}

@Test(arguments: ["disabled", "pause", "secure", "own", "editor", "menu", "result", "app"])
@MainActor func voiceShortcutUnavailableContextsLeaveKeysAlone(reason: String) async {
  let keyboard = VoiceKeyboard(
    shortcuts: reason == "disabled" ? nil : VoiceShortcuts(), ownApp: reason == "own")
  switch reason {
  case "pause": keyboard.input.paused = true
  case "secure": keyboard.secure.withLock { $0 = true }
  case "editor": keyboard.input.quickMode = .editor
  case "menu": keyboard.input.quickMode = .menu
  case "result": keyboard.input.dismissesAIOnEscape = true
  case "app": keyboard.input.activateApp(enabled: false)
  default: break
  }
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  #expect(keyboard.actions.isEmpty)
}

@Test(arguments: ["secure", "rightClick", "timeout", "interrupted"])
@MainActor func voiceShortcutPrivacyBoundaryStopsPendingAndActiveVoice(reason: String) async throws
{
  let keyboard = VoiceKeyboard()
  func interrupt() {
    switch reason {
    case "secure":
      keyboard.secure.withLock { $0 = true }
    case "rightClick": keyboard.mouse(.rightMouseDown)
    case "timeout": keyboard.send(.tapDisabledByTimeout, 0)
    default: keyboard.send(.tapDisabledByUserInput, 0)
    }
  }
  keyboard.send(.flagsChanged, 63, .maskSecondaryFn)
  interrupt()
  try await Task.sleep(for: .milliseconds(330))
  #expect(keyboard.actions.isEmpty)
  keyboard.secure.withLock { $0 = false }
  keyboard.send(.flagsChanged, 63)
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  #expect(keyboard.actions == [.start])
  interrupt()
  if reason == "secure" { keyboard.send(.keyDown, 0) }
  #expect(!keyboard.input.voiceIsActive)
  await keyboard.drain()
  #expect(keyboard.actions == [.start, .interrupt])
}

@Test @MainActor func voiceShortcutDoubleTapNeedsTwoCleanTaps() async {
  let keyboard = VoiceKeyboard()
  keyboard.tapFn()
  keyboard.now = keyboard.now.advanced(by: .seconds(1))
  keyboard.tapFn()
  keyboard.send(.flagsChanged, 63, .maskSecondaryFn)
  #expect(keyboard.send(.keyDown, 123, .maskSecondaryFn))
  keyboard.send(.flagsChanged, 63)
  await keyboard.drain()
  #expect(keyboard.actions.isEmpty)
}

@Test @MainActor func voiceShortcutReturnBeforeDeliveryNeverStartsListening() async {
  let keyboard = VoiceKeyboard()
  keyboard.tapFn()
  keyboard.tapFn()
  #expect(keyboard.send(.keyDown, 36))
  await keyboard.drain()
  #expect(keyboard.actions.isEmpty)
}

@Test(arguments: [CGKeyCode(53), 36])
@MainActor func voiceShortcutRestartCannotAuthorizeThePreviousDraft(key: CGKeyCode) async throws {
  let keyboard = VoiceKeyboard()
  let field = TestField("draft")
  let voice = VoiceSession(
    field: field, mayWrite: { [unowned keyboard] in keyboard.input.voiceIsActive })
  keyboard.input.onVoice = { [unowned keyboard] action in
    keyboard.actions.append(action)
    if action == .cancel || action == .interrupt {
      voice.interrupt()
      keyboard.input.resetVoice()
    }
  }
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  let old = try #require(voice.begin(engine: .apple))

  keyboard.send(.keyDown, key)
  keyboard.send(.keyUp, key)
  keyboard.tapFn()
  keyboard.tapFn()
  await voice.receive(.final(" stale"), for: old)
  await keyboard.drain()
  #expect(field.view.string == "draft")
  #expect(keyboard.actions == [.start, key == 53 ? .cancel : .interrupt, .start])
  #expect(keyboard.input.voiceIsActive)
}

@Test @MainActor func voiceShortcutCustomHoldEndsWhenARequiredModifierLifts() async throws {
  var shortcuts = VoiceShortcuts()
  shortcuts.hold = Shortcut(key: 40, flags: [.maskCommand, .maskShift])
  let keyboard = VoiceKeyboard(shortcuts: shortcuts)
  #expect(!keyboard.send(.keyDown, 40, [.maskCommand, .maskShift]))
  try await Task.sleep(for: .milliseconds(330))
  try #require(keyboard.actions == [.startHold])
  #expect(keyboard.send(.flagsChanged, 55, .maskShift))
  await keyboard.drain()
  #expect(keyboard.actions == [.startHold, .stop])
  #expect(!keyboard.send(.keyUp, 40))
  await keyboard.drain()
  #expect(keyboard.actions == [.startHold, .stop])
}

@Test @MainActor func voiceShortcutMatchingChordTakesPriorityOverSoloModifier() async {
  var shortcuts = VoiceShortcuts()
  shortcuts.hold = Shortcut(key: 61, flags: [])
  shortcuts.twice = .unassigned
  shortcuts.single = Shortcut(key: 2, flags: .maskAlternate)
  let keyboard = VoiceKeyboard(shortcuts: shortcuts)
  #expect(keyboard.send(.flagsChanged, 61, .maskAlternate))
  #expect(!keyboard.send(.keyDown, 2, .maskAlternate))
  #expect(!keyboard.send(.keyUp, 2, .maskAlternate))
  #expect(keyboard.send(.flagsChanged, 61))
  await keyboard.drain()
  #expect(keyboard.actions == [.start])
}

@Test @MainActor func voiceBackspaceKeepsTheMicrophoneActive() async {
  let keyboard = VoiceKeyboard()
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  #expect(keyboard.send(.keyDown, 51))
  #expect(keyboard.input.voiceIsActive)
}

@Test @MainActor func voiceShortcutClickBeforeStartCannotRetargetDictation() async {
  let keyboard = VoiceKeyboard()
  let field = TestField("draft")
  let voice = VoiceSession(
    field: field, mayWrite: { [unowned keyboard] in keyboard.input.voiceIsActive })
  var request: UUID?
  keyboard.input.onVoice = { action in
    switch action {
    case .start: request = voice.begin(engine: .apple)
    case .edit: voice.followCaret()
    default: voice.interrupt()
    }
  }
  keyboard.tapFn()
  keyboard.tapFn()
  #expect(keyboard.mouse(.leftMouseDown))
  field.origin = UUID()
  await keyboard.drain()
  if let request { await voice.receive(.final(" wrong field"), for: request) }
  #expect(request == nil)
  #expect(field.view.string == "draft")
  #expect(!keyboard.input.voiceIsActive)
}

@Test(arguments: [false, true])
@MainActor func voiceShortcutEditPrecedesQueuedPartial(validate: Bool) async throws {
  let keyboard = VoiceKeyboard()
  let field = TestField("draft ")
  let voice = VoiceSession(
    field: field, mayWrite: { [unowned keyboard] in keyboard.input.voiceIsActive },
    latestEdit: { [unowned keyboard] in keyboard.input.voiceEditTime })
  keyboard.input.onVoice = { action in
    if action == .edit { voice.followCaret() }
  }
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.partial("wordX"), for: id)
  #expect(keyboard.send(.keyDown, 51))
  field.view.deleteBackward(nil)
  if validate { voice.validateContext() }
  await voice.receive(.partial("wordX stale"), for: id)
  await keyboard.drain()
  #expect(voice.isActive)
  await voice.receive(.final(" next"), for: id)
  #expect(field.view.string == "draft word next")
  #expect(await voice.undo())
  #expect(field.view.string == "draft word")
}

@Test(arguments: [true, false])
@MainActor func voiceShortcutLateOutsideClickDoesNotCancelRestart(hold: Bool) async throws {
  let keyboard = VoiceKeyboard()
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  try #require(keyboard.actions == [.start])
  let outside = CGPoint(x: 200, y: 50)
  keyboard.mouse(.leftMouseDown, at: outside)
  keyboard.mouse(.leftMouseUp, at: outside)
  keyboard.send(.keyDown, 53)
  keyboard.send(.keyUp, 53)
  if hold {
    keyboard.send(.flagsChanged, 63, .maskSecondaryFn)
    for _ in 0..<100 where keyboard.actions.count < 3 {
      try await Task.sleep(for: .milliseconds(10))
    }
  } else {
    keyboard.tapFn()
    keyboard.tapFn()
  }
  await keyboard.drain()
  #expect(keyboard.actions == [.start, .interrupt, hold ? .startHold : .start])
  #expect(keyboard.input.voiceIsActive)
  keyboard.input.resetVoice()
}
