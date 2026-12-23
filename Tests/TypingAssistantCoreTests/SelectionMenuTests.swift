import AppKit
import Testing

@testable import TypingAssistant

@MainActor private func escape(_ panel: NSWindow) throws {
  let event = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
  panel.sendEvent(event)
}

@Test @MainActor func closingSelectionMenuKeepsPasteReservedForOpeningQuickActions() throws {
  let app = launchTestApp()
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  let button = SelectionButton()
  let delegate = AppDelegate(input: monitor, selectionButton: button)
  defer {
    button.hide()
    withExtendedLifetime(delegate) {}
  }
  var received: [InputMonitor.QuickKey] = []
  monitor.onQuickKey = { received.append($0) }
  let screen = try #require(NSScreen.main?.visibleFrame)
  button.show(.init(position: .mouse, mouse: .zero, selection: nil, visible: screen))
  let window = try #require(
    app.windows.first { $0.accessibilityIdentifier() == "ai.selection.window" })
  let ui = try #require(SettingsAX.application.windows.first { $0.id == "ai.selection.window" })
  try #require(ui.find("ai.selection.button")).click(in: window)
  try #require(monitor.dismissesAIOnEscape)
  monitor.quickMode = .opening
  let paste = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
  paste.flags = .maskCommand
  #expect(monitor.handle(.keyDown, paste) == nil)
  button.hide()
  #expect(!monitor.dismissesAIOnEscape)
  #expect(monitor.quickMode == .opening)
  #expect(received.isEmpty)
  monitor.quickMode = .editor
  #expect(received == [.paste])
}

@Test @MainActor func selectionMenuTracksEscapeAndClosesBeforeDispatchingTheCommand() async throws {
  let app = launchTestApp()
  let visible = try #require(NSScreen.main?.visibleFrame)
  let selection = NSRect(x: visible.midX, y: visible.midY, width: 80, height: 20)
  let button = SelectionButton()
  defer { button.hide() }
  var menuStates: [Bool] = []
  button.onMenuVisibilityChange = { [weak button] in
    menuStates.append(button?.isMenuVisible == true)
  }
  var command: ShortcutAction?
  button.onCommand = { action, anchor, _ in
    #expect(menuStates.last == false)
    #expect(anchor.selection == selection)
    command = action
  }
  button.show(.init(position: .selection, mouse: .zero, selection: selection, visible: visible))
  let badge = try #require(
    app.windows.first { $0.accessibilityIdentifier() == "ai.selection.window" })
  let menu = try #require(
    app.windows.first { $0.accessibilityIdentifier() == "ai.commands.window" })
  try await waitForQuickInput { badge.isVisible }
  let mark = try #require(
    SettingsAX.application.windows.first { $0.id == "ai.selection.window" }?.find(
      "ai.selection.button"))
  #expect(badge.frame.size == NSSize(width: 26, height: 26))
  #expect(mark.name.contains("Pim"))
  try mark.click(in: badge)
  try await waitForQuickInput { menu.isVisible }
  #expect(!badge.isKeyWindow && !menu.isKeyWindow)
  try escape(menu)
  #expect(!menu.isVisible && badge.isVisible && command == nil)
  try mark.click(in: badge)
  try await waitForQuickInput { menu.isVisible }
  let row = try #require(
    SettingsAX.application.windows.first { $0.id == "ai.commands.window" }?.find(
      "ai.commands.rewrite"))
  try row.click(in: menu)
  #expect(command == .rewrite && !menu.isVisible)
  #expect(menuStates == [true, false, true, false])
}

@Test @MainActor func escapeDismissesTheResultWithoutTextFocus() throws {
  launchTestApp()
  let panel = makeTestPanel()
  let window = AIResultWindow(panel: panel)
  defer { window.hide() }
  window.onDismiss = { [weak window] in window?.hide() }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let anchor = AIResultAnchor(position: .topCenter, mouse: .zero, selection: nil, visible: screen)
  window.showProgress(.translation, anchor: anchor)
  try escape(panel)
  #expect(!panel.isVisible)
  window.show(.init(action: .translation, text: "ส่งรายงาน", anchor: anchor, canReplace: false))
  panel.makeFirstResponder(nil)
  try escape(panel)
  #expect(!panel.isVisible)
}
