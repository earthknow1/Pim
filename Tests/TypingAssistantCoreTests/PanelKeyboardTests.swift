import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

// These open the real floating panels, so they belong on an isolated Mac.

@MainActor private func type(
  _ key: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], in panel: NSWindow
) throws {
  let event = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, characters: characters,
      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key))
  panel.sendEvent(event)
}

@Test @MainActor func theResultPanelTakesTheKeyboardOnlyWhenAsked() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let window = AIResultWindow(panel: panel)
  defer { window.hide() }
  var changes: [Bool] = []
  window.onKeyboardChange = { changes.append($0) }
  let anchor = try topCenterTestAnchor()
  window.showProgress(.rewrite, anchor: anchor)
  window.takeKeyboard()
  // Pim still has to read the selection in the other app when the answer arrives.
  #expect(!window.hasKeyboard)
  window.show(
    .init(action: .rewrite, text: "Send the report.", anchor: anchor, canReplace: true))
  try await waitForQuickInput {
    (viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)?.window === panel
  }
  #expect(!window.hasKeyboard && changes.isEmpty)
  window.takeKeyboard()
  try await waitForQuickInput { window.hasKeyboard }
  #expect(changes == [true])
  let text = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  #expect(panel.firstResponder === text)
  window.onDismiss = { [weak window] in window?.hide() }
  try type(53, "\u{1b}", in: panel)
  #expect(!panel.isVisible && changes == [true, false])
}

/// VoiceOver makes a panel key when it moves into it, and typing would no longer reach the app.
@Test @MainActor func onlyPimGivesAPanelTheKeyboard() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let window = AIResultWindow(panel: panel)
  defer { window.hide() }
  window.show(
    .init(
      action: .rewrite, text: "Send the report.", anchor: try topCenterTestAnchor(),
      canReplace: true))
  try await waitForQuickInput {
    (viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)?.window === panel
  }
  func othersAsk() async throws {
    panel.makeKey()
    panel.makeKeyAndOrderFront(nil)
    try await Task.sleep(for: .milliseconds(100))
  }
  try await othersAsk()
  #expect(!window.hasKeyboard && panel.isVisible)
  window.takeKeyboard()
  try await waitForQuickInput { window.hasKeyboard }
  panel.releaseKeyboard()
  try await othersAsk()
  #expect(!window.hasKeyboard && panel.isVisible)
}

/// The user clicks back into the app while the result stays open.
@Test @MainActor func aPanelThatLostTheKeyboardAsksAgain() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let window = AIResultWindow(panel: panel)
  let draft = makeTestPanel()
  let quick = QuickActionsWindow(
    model: QuickInputModel { _, _, _ in .failure(.unavailable) }, panel: draft)
  // Only a floating panel can take the keyboard here, because the test app is not in front.
  let other = makeTestPanel()
  other.setFrame(NSRect(x: 100, y: 100, width: 200, height: 100), display: false)
  defer {
    window.hide()
    quick.hide()
    other.hideImmediately()
  }
  func moveElsewhere() async throws {
    other.takeKeyboard()
    try await waitForQuickInput { other.isKeyWindow }
    try await Task.sleep(for: .milliseconds(100))
  }
  let anchor = try topCenterTestAnchor()
  window.show(.init(action: .rewrite, text: "Send it.", anchor: anchor, canReplace: true))
  window.takeKeyboard()
  try await waitForQuickInput { window.hasKeyboard }
  try await moveElsewhere()
  panel.makeKeyAndOrderFront(nil)
  try await Task.sleep(for: .milliseconds(100))
  #expect(!window.hasKeyboard && panel.isVisible)
  window.takeKeyboard()
  try await waitForQuickInput { window.hasKeyboard }
  window.hide()

  // Spotlight and the emoji picker only borrow the keyboard from a draft.
  quick.show(preferred: .quickActions, selection: nil, anchor: anchor)
  try await waitForQuickInput { draft.isKeyWindow }
  try await moveElsewhere()
  draft.makeKey()
  try await waitForQuickInput { draft.isKeyWindow }

  // The language chooser replaces the empty draft in the same panel.
  try await moveElsewhere()
  quick.show(
    preferred: .translation, selection: .init(text: "12345", writable: nil), anchor: anchor)
  try #require(quick.isMenu)
  draft.makeKeyAndOrderFront(nil)
  try await Task.sleep(for: .milliseconds(100))
  #expect(!draft.isKeyWindow && draft.isVisible)
  quick.handle(.enter)
  try await waitForQuickInput { draft.isKeyWindow }
}

/// The user went back into the empty draft while Translate was still reading the selection.
@Test @MainActor func aLateLanguageChooserLeavesADraftInUseAlone() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let quick = QuickActionsWindow(
    model: QuickInputModel { _, _, _ in .failure(.unavailable) }, panel: panel)
  defer { quick.hide() }
  var modes: [InputMonitor.QuickMode?] = []
  quick.onModeChange = { modes.append($0) }
  let anchor = try topCenterTestAnchor()
  quick.show(preferred: .quickActions, selection: nil, anchor: anchor)
  try await waitForQuickInput { panel.isKeyWindow }
  let shown = quick.show(
    preferred: .translation, selection: .init(text: "12345", writable: nil), anchor: anchor)
  #expect(!shown && !quick.isMenu && panel.isKeyWindow && modes.last == .editor)
}

/// Selecting text to copy it needs the keyboard, a button does not. A click on a real text view
/// would run an event loop inside the test, and its end also ends the test process.
@Test @MainActor func aClickTakesTheKeyboardOnlyWhereItIsNeeded() async throws {
  final class Target: NSView {
    var needsKeyboard = false
    override var needsPanelToBecomeKey: Bool { needsKeyboard }
    override var acceptsFirstResponder: Bool { needsKeyboard }
    var onClick: () -> Void = {}
    override func mouseDown(with event: NSEvent) { onClick() }
  }
  launchTestApp()
  let panel = makeTestPanel()
  defer { panel.hideImmediately() }
  panel.setFrame(NSRect(x: 200, y: 200, width: 200, height: 100), display: false)
  let target = Target(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
  panel.contentView = target
  panel.orderFrontRegardless()
  func click() throws {
    panel.sendEvent(
      try #require(
        NSEvent.mouseEvent(
          with: .leftMouseDown, location: NSPoint(x: 100, y: 50), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
  }
  try click()
  panel.makeKey()
  try await Task.sleep(for: .milliseconds(100))
  #expect(!panel.isKeyWindow)
  target.needsKeyboard = true
  try click()
  try await waitForQuickInput { panel.isKeyWindow }
  // Replace gives the keyboard back while its click is still being handled.
  target.onClick = { panel.releaseKeyboard() }
  try click()
  panel.makeKey()
  try await Task.sleep(for: .milliseconds(100))
  #expect(!panel.isKeyWindow)
}

@Test @MainActor func replaceFromTheKeyboardGivesItBackFirst() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let window = AIResultWindow(panel: panel)
  defer { window.hide() }
  var steps: [String] = []
  window.whenKeyboardReturns = { [weak window] work in
    steps.append(window?.hasKeyboard == false ? "returned" : "still inside")
    work()
  }
  window.onReplace = { _ in steps.append("replace") }
  let anchor = try topCenterTestAnchor()
  window.show(
    .init(action: .rewrite, text: "Send the report.", anchor: anchor, canReplace: true))
  window.takeKeyboard()
  try await waitForQuickInput { window.hasKeyboard }
  let replace = try #require(
    SettingsAX.application.windows.first { $0.id == "ai.result.window" }?.find("ai.result.replace"))
  #expect(replace.pressInEventLoop() == .success)
  try await waitForQuickInput { steps.contains("replace") }
  #expect(steps == ["returned", "replace"] && panel.isVisible)
  // Without the keyboard inside, nothing waits.
  steps = []
  #expect(replace.pressInEventLoop() == .success)
  #expect(steps == ["replace"])
}

@Test @MainActor func replaceBelongsToTheAnswerItWasPressedFor() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let window = AIResultWindow(panel: panel)
  defer { window.hide() }
  var waiting: (() -> Void)?
  var replaced: [UUID] = []
  window.whenKeyboardReturns = { waiting = $0 }
  window.onReplace = { replaced.append($0) }
  let anchor = try topCenterTestAnchor()
  func press() throws {
    let replace = try #require(
      SettingsAX.application.windows.first { $0.id == "ai.result.window" }?
        .find("ai.result.replace"))
    #expect(replace.pressInEventLoop() == .success)
  }
  for back in [true, false] {
    let answer = CommandSession.AIResult(
      action: .rewrite, text: "Rewritten.", anchor: anchor, canReplace: true)
    let previousText = viewWithID("ai.result.text", in: panel.contentView) as? NSTextView
    window.show(answer)
    try await waitForQuickInput {
      guard let text = viewWithID("ai.result.text", in: panel.contentView) as? NSTextView else {
        return false
      }
      return text !== previousText && text.window === panel && text.string == answer.text
    }
    window.takeKeyboard()
    try await waitForQuickInput { window.hasKeyboard }
    try press()
    try await waitForQuickInput { waiting != nil }
    // Back shows the translation again while the app still gets its keyboard.
    if back {
      window.show(.init(action: .translation, text: "Before.", anchor: anchor, canReplace: true))
    }
    waiting?()
    waiting = nil
    #expect(replaced == (back ? [] : [answer.id]))
  }
}

@Test @MainActor func anAnswerThatArrivesInAKeyPanelIsReadable() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in .success(("Send the report.", "Local")) }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  var said: [(text: String, interrupts: Bool)] = []
  quick.onAnnounce = { said.append(($0, $1)) }
  quick.show(preferred: .rewrite, selection: nil, anchor: try topCenterTestAnchor())
  try await waitForQuickInput { panel.isKeyWindow }
  model.edit("send report")
  model.run(.rewrite)
  try await waitForQuickInput { model.phase == .ready }
  try await waitForQuickInput {
    (panel.firstResponder as? NSTextView)?.accessibilityIdentifier() == "ai.result.text"
  }
  #expect(
    said.map(\.text) == [
      Announcement.progress(.rewrite),
      Announcement.answer("Send the report.", for: .rewrite, entry: nil),
    ])
  #expect(said.allSatisfy { !$0.interrupts })
}

@Test @MainActor func anAnswerBehindAnotherAppNamesTheWayBackToQuickActions() async throws {
  let restore = preserveDefaults(["appLanguage", "shortcut.quickActions"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "shortcut.quickActions")
  Preferences.setLanguage(.english)
  launchTestApp()
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in .success(("Send the report.", "Local")) }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  var said: [String] = []
  quick.onAnnounce = { text, _ in said.append(text) }
  quick.show(preferred: .rewrite, selection: nil, anchor: try topCenterTestAnchor())
  try await waitForQuickInput { panel.isKeyWindow }
  model.edit("send report")
  panel.releaseKeyboard()
  try #require(!panel.isKeyWindow)
  model.run(.rewrite)
  try await waitForQuickInput { model.phase == .ready }
  try await waitForQuickInput { said.count == 2 }
  #expect(said.last?.contains("Control F6") == false)
  #expect(
    said.last?.hasSuffix("Press Control Option Command 0 to go back to Quick Actions.") == true)
}

@Test @MainActor func closingAResultLeavesAnIdleDraftIdle() async throws {
  launchTestApp()
  let draft = makeTestPanel()
  let quick = QuickActionsWindow(
    model: QuickInputModel { _, _, _ in .failure(.unavailable) }, panel: draft)
  let window = AIResultWindow(panel: makeTestPanel())
  defer {
    window.hide()
    quick.hide()
  }
  let anchor = try topCenterTestAnchor()
  quick.show(preferred: .quickActions, selection: nil, anchor: anchor)
  try await waitForQuickInput { draft.isKeyWindow }
  draft.releaseKeyboard()
  try #require(!draft.isKeyWindow)
  window.show(.init(action: .rewrite, text: "Send it.", anchor: anchor, canReplace: true))
  window.takeKeyboard()
  try await waitForQuickInput { window.hasKeyboard }
  window.hide()
  try await Task.sleep(for: .milliseconds(200))
  #expect(!draft.isKeyWindow && draft.isVisible)
}

@Test @MainActor func replaceGetsTheKeyboardBackPastAnIdleDraft() async throws {
  launchTestApp()
  let draft = makeTestPanel()
  let quick = QuickActionsWindow(
    model: QuickInputModel { _, _, _ in .failure(.unavailable) }, panel: draft)
  let window = AIResultWindow(panel: makeTestPanel())
  let keyboard = KeyboardReturn()
  defer {
    keyboard.stop()
    window.hide()
    quick.hide()
  }
  let anchor = try topCenterTestAnchor()
  quick.show(preferred: .quickActions, selection: nil, anchor: anchor)
  try await waitForQuickInput { draft.isKeyWindow }
  draft.releaseKeyboard()
  window.show(.init(action: .rewrite, text: "Send it.", anchor: anchor, canReplace: true))
  window.takeKeyboard()
  try await waitForQuickInput { window.hasKeyboard }
  window.onKeyboardChange = { $0 ? keyboard.stop() : keyboard.start() }
  window.whenKeyboardReturns = { keyboard.start(then: $0) }
  var ran = false
  window.afterReturningKeyboard { ran = true }
  try await waitForQuickInput { ran }
  #expect(!window.hasKeyboard && !draft.isKeyWindow && draft.isVisible)
}

@Test @MainActor func aReadyAnswerInterruptsOncePerClipboardError() async throws {
  launchTestApp()
  let model = QuickInputModel { _, _, _ in .success(("Send the report.", "Local")) }
  let quick = QuickActionsWindow(model: model, panel: makeTestPanel())
  defer { quick.hide() }
  quick.show(preferred: .rewrite, selection: nil, anchor: try topCenterTestAnchor())
  model.edit("send report")
  model.run(.rewrite)
  try await waitForQuickInput { model.phase == .ready }

  var said: [(text: String, interrupts: Bool)] = []
  quick.onAnnounce = { said.append(($0, $1)) }
  model.report(.busy)
  model.report(.busy)
  model.report(.copyFailed)
  model.changed()
  #expect(
    said.map(\.text) == [
      QuickInput.Failure.busy.rawValue,
      QuickInput.Failure.copyFailed.rawValue,
    ])
  #expect(said.allSatisfy { $0.interrupts })
}

@Test @MainActor func aFailedDraftInterruptsWithItsReasonOnce() async throws {
  launchTestApp()
  let model = QuickInputModel { _, _, _ in .failure(.modelFailed) }
  let quick = QuickActionsWindow(model: model, panel: makeTestPanel())
  defer { quick.hide() }
  var said: [(text: String, interrupts: Bool)] = []
  quick.onAnnounce = { said.append(($0, $1)) }
  quick.show(preferred: .rewrite, selection: nil, anchor: try topCenterTestAnchor())
  model.edit("send report")
  model.run(.rewrite)
  try await waitForQuickInput { model.phase == .failed }
  model.changed()
  model.changed()
  #expect(said.count == 2 && said.last?.interrupts == true)
  #expect(said.last?.text == model.error)

  model.report(.busy)
  model.report(.busy)
  model.changed()
  #expect(said.count == 3 && said.last?.interrupts == true)
  #expect(said.last?.text == QuickInput.Failure.busy.rawValue)
}

@Test @MainActor func tabReachesToneAndLanguageAndReturnStillRunsTheSelection() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in .failure(.unavailable) }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  var modes: [InputMonitor.QuickMode?] = []
  var steps: [String] = []
  var said: [String] = []
  quick.onModeChange = { modes.append($0) }
  quick.onAnnounce = { text, _ in said.append(text) }
  quick.onMenuKeyboardChange = { steps.append($0 ? "inside" : "outside") }
  quick.whenKeyboardReturns = { _, work in
    steps.append("returned")
    work()
  }
  quick.onChoice = { action, selection, _, options in
    steps.append("\(action.rawValue) \(selection.text) \(options.tone.rawValue)")
  }
  quick.show(
    preferred: .quickActions, selection: .init(text: "send report", writable: nil),
    anchor: try topCenterTestAnchor())
  #expect(!panel.isKeyWindow && modes.last == .menu)
  #expect(said == [Announcement.chooser(model.action, needsTarget: false)])
  quick.handle(.left)
  #expect(said.last == ShortcutAction.rewrite.title)
  quick.handle(.enter)
  try await waitForQuickInput { panel.isKeyWindow }
  #expect(quick.isMenu && modes.last == .editor)
  model.options.tone = .formal
  try type(36, "\r", in: panel)
  try await waitForQuickInput { !quick.isVisible }
  #expect(steps == ["inside", "outside", "returned", "rewrite send report formal"])
}

@Test @MainActor func pasteInTheChooserStillGivesTheKeyboardBackOnce() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let pasteboard = NSPasteboard.withUniqueName()
  let quick = QuickActionsWindow(
    model: QuickInputModel { _, _, _ in .failure(.unavailable) }, panel: panel,
    pasteboard: { pasteboard })
  defer {
    quick.hide()
    pasteboard.releaseGlobally()
  }
  pasteboard.setString("another text", forType: .string)
  var steps: [Bool] = []
  quick.onMenuKeyboardChange = { steps.append($0) }
  quick.show(
    preferred: .quickActions, selection: .init(text: "send report", writable: nil),
    anchor: try topCenterTestAnchor())
  quick.handle(.enter)
  try await waitForQuickInput { panel.isKeyWindow }
  quick.handle(.paste)
  #expect(!quick.isMenu && steps == [true])
  panel.releaseKeyboard()
  try await waitForQuickInput { !panel.isKeyWindow }
  #expect(steps == [true, false])
  quick.hide()
  #expect(steps == [true, false])
}

@Test @MainActor func returnLeadsToTheMissingLanguageInsteadOfDoingNothing() async throws {
  let restore = preserveDefaults(["translationTarget"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "translationTarget")
  launchTestApp()
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in .failure(.unavailable) }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  var chosen: AIOptions?
  quick.onChoice = { _, _, _, options in chosen = options }
  quick.show(
    preferred: .translation, selection: .init(text: "12345", writable: nil),
    anchor: try topCenterTestAnchor())
  try #require(model.needsTranslationTarget && model.options.target == nil)
  quick.handle(.confirm)
  try await waitForQuickInput { panel.isKeyWindow }
  #expect(quick.isMenu && chosen == nil)
  model.options.target = .thai
  try type(36, "\r", in: panel)
  try await waitForQuickInput { chosen != nil }
  #expect(chosen?.target == .thai)
}

@Test @MainActor func progressAndAnswersReachVoiceOverFromTheRealApp() async throws {
  let restore = preserveDefaults(["appLanguage", "shortcut.rewrite"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "shortcut.rewrite")
  Preferences.setLanguage(.english)
  launchTestApp()
  var said: [(text: String, interrupts: Bool)] = []
  let delegate = AppDelegate(messages: MessageLog(announce: { said.append(($0, $1)) }))
  defer {
    delegate.present(.hideAIResult)
    delegate.settingsWindow.window.close()
  }
  // The app wires its panels when it finishes launching. Only the notices are wired here.
  let anchor = try topCenterTestAnchor()
  delegate.present(.showAIProgress(.rewrite, anchor: anchor, progress: AIRequestProgress()))
  delegate.present(.announce("Replaced"))
  #expect(said.map(\.text) == ["Rewriting", "Replaced"])
  #expect(said.allSatisfy { !$0.interrupts })
}

@Test @MainActor func everyFloatingControlHasAName() async throws {
  launchTestApp()
  let window = AIResultWindow(panel: makeTestPanel())
  let quick = QuickActionsWindow(
    model: QuickInputModel { _, _, _ in .failure(.unavailable) }, panel: makeTestPanel())
  defer {
    window.hide()
    quick.hide()
  }
  let anchor = try topCenterTestAnchor()
  window.show(
    .init(
      action: .rewrite, text: "Send the report.", anchor: anchor, canReplace: true,
      original: "send report"))
  quick.show(preferred: .quickActions, selection: nil, anchor: anchor)
  try await Task.sleep(for: .milliseconds(200))
  let roles = [kAXButtonRole, kAXPopUpButtonRole, kAXCheckBoxRole, kAXMenuButtonRole]
  func controls(_ element: SettingsAX) -> [SettingsAX] {
    (roles.contains(element.string(kAXRoleAttribute)) ? [element] : [])
      + element.children.flatMap(controls)
  }
  for id in ["ai.result.window", "ai.quick.window"] {
    let tree = try #require(SettingsAX.application.windows.first { $0.id == id })
    let found = controls(tree)
    #expect(found.count >= 4)
    for control in found {
      #expect(!control.name.isEmpty, "Unnamed control \(control.id) in \(id)")
    }
  }
}
