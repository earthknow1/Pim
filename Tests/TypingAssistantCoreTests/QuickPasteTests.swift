import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor private struct PasteFixture {
  let board: NSPasteboard
  let panel: AIFloatingPanel
  let window: QuickActionsWindow
  let anchor: AIResultAnchor

  init(_ model: QuickInputModel) throws {
    launchTestApp()
    anchor = try topCenterTestAnchor()
    board = NSPasteboard.withUniqueName()
    panel = makeTestPanel()
    window = QuickActionsWindow(model: model, panel: panel, pasteboard: { [board] in board })
  }

  func openSelectedDraft() throws -> NSTextView {
    window.show(preferred: .quickActions, selection: nil, anchor: anchor)
    let editor = try #require(panel.firstResponder as? NSTextView)
    editor.insertText("Please review this", replacementRange: editor.selectedRange())
    editor.setSelectedRange(NSRange(location: 7, length: 6))
    return editor
  }

  func blur() {
    window.windowDidResignKey(.init(name: NSWindow.didResignKeyNotification, object: panel))
  }

  func close() {
    window.hide()
    board.releaseGlobally()
  }
}

@Test @MainActor func quickPasteDuringOpeningKeepsArrowCommandSelection() async throws {
  let model = QuickInputModel { _, _, _ in
    Issue.record("Paste and navigation must wait for confirmation")
    return .failure(.unavailable)
  }
  let fixture = try PasteFixture(model)
  defer { fixture.close() }
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  let window = fixture.window
  window.onModeChange = { monitor.quickMode = $0 }
  monitor.onQuickKey = { [weak window] in window?.handle($0) }
  let text = "Review this draft."
  fixture.board.setString(text, forType: .string)
  monitor.quickMode = .opening
  let paste = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
  paste.flags = .maskCommand
  #expect(monitor.handle(.keyDown, paste) == nil)
  #expect(monitor.handle(.keyUp, paste) == nil)
  #expect(model.text.isEmpty)

  window.show(preferred: .quickActions, selection: nil, anchor: fixture.anchor)
  try await waitForQuickInput {
    (viewWithID("ai.quick.input", in: fixture.panel.contentView) as? NSTextView)?.string == text
  }
  #expect(model.action == .translation)
  let left = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0,
      windowNumber: fixture.panel.windowNumber, context: nil, characters: "\u{f702}",
      charactersIgnoringModifiers: "\u{f702}", isARepeat: false, keyCode: 123))
  fixture.panel.sendEvent(left)
  #expect(model.action == .rewrite && model.phase == .editing)
}

@Test @MainActor func failedImagePasteRestoresTheDraftSelection() async throws {
  let (wait, finish) = AsyncStream<Void>.makeStream()
  defer { finish.finish() }
  let model = QuickInputModel(
    scan: { _ in
      for await _ in wait {}
      throw QuickInput.Failure.noText
    },
    generate: { _, _, _ in .failure(.unavailable) })
  let fixture = try PasteFixture(model)
  defer { fixture.close() }
  fixture.board.setData(Data([1]), forType: .png)
  let range = try fixture.openSelectedDraft().selectedRange()
  fixture.window.handle(.paste)
  try await waitForQuickInput { viewWithID("ai.quick.input", in: fixture.panel.contentView) == nil }
  #expect(model.phase == .reading)
  finish.finish()
  try await waitForQuickInput { fixture.panel.firstResponder is NSTextView }
  #expect(model.text == "Please review this" && model.error == QuickInput.Failure.noText.rawValue)
  let restored = try #require(fixture.panel.firstResponder as? NSTextView)
  #expect(restored.selectedRange() == range)
  restored.insertText("send", replacementRange: restored.selectedRange())
  #expect(model.text == "Please send this")
}

@Test @MainActor func pastingTwiceKeepsTheTypedDraft() throws {
  let model = QuickInputModel { _, _, _ in .failure(.unavailable) }
  let fixture = try PasteFixture(model)
  defer { fixture.close() }
  let editor = try fixture.openSelectedDraft()
  fixture.board.setString("read", forType: .string)
  fixture.window.handle(.paste)
  #expect(model.text == "Please read this")
  // The first paste leaves the arrow keys on Translate and Rewrite.
  try #require(fixture.panel.firstResponder !== editor)
  fixture.window.handle(.paste)
  #expect(model.text == "Please readread this" && model.phase == .editing)
}

@Test @MainActor func failedPasteFromLanguageChooserLetsANewDraftTranslate() async throws {
  var submitted: String?
  let model = QuickInputModel { _, text, _ in
    submitted = text
    return .success(("คำตอบ", nil))
  }
  let fixture = try PasteFixture(model)
  defer { fixture.close() }
  fixture.window.show(
    preferred: .translation, selection: .init(text: "สองภาษา with English", writable: nil),
    anchor: fixture.anchor)
  fixture.window.handle(.confirm)
  #expect(fixture.window.isMenu)
  fixture.window.handle(.paste)
  #expect(!fixture.window.isMenu && model.error == QuickInput.Failure.unavailable.rawValue)
  let editor = try #require(fixture.panel.firstResponder as? NSTextView)
  let text = "Please review the document."
  editor.insertText(text, replacementRange: editor.selectedRange())
  #expect(model.canRun && submitted == nil)
  fixture.window.handle(.confirm)
  try #require(model.phase == .generating)
  try await waitForQuickInput { model.phase == .ready }
  #expect(submitted == text)
}

@Test(arguments: [ShortcutAction.translation, .rewrite], [false, true]) @MainActor
func blurredQuickDraftLeavesDirectShortcutsToTheSelection(
  action: ShortcutAction, hasAnswer: Bool
) async throws {
  var requests = [String]()
  let selected = "Please check the new selection."
  let field = TestField(selected)
  let commands = CommandController(
    field: field,
    generate: { command, text, _ in
      requests.append("\(command.rawValue) \(text)")
      return "Result for \(text)"
    })
  let model = QuickInputModel { command, text, options in
    await commands.generateAI(command, source: text, settings: .init(ai: options))
  }
  let fixture = try PasteFixture(model)
  defer { fixture.close() }
  let window = fixture.window
  var mode: InputMonitor.QuickMode?
  window.onModeChange = { mode = $0 }
  let clipboard = CompatibilityHarness()
  let session = CommandSession(
    commands: commands, compatibility: clipboard.controller(),
    target: { _ in .init(method: .clipboardFree, blocked: nil, bundle: "test.editor") },
    resultMode: { _ in .suggestFirst }, emit: { _ in })
  defer { session.invalidate() }
  window.show(preferred: .quickActions, selection: nil, anchor: fixture.anchor)
  let draft = "Please keep my original draft."
  model.edit(draft)
  if hasAnswer {
    #expect(window.shortcut(action))
    try await waitForQuickInput { model.phase == .ready }
    #expect(requests == ["\(action.rawValue) \(draft)"])
    requests.removeAll()
  }
  fixture.blur()
  try #require(window.isVisible && mode == nil)
  field.selectText(selected)
  if !window.shortcut(action) {
    await session.handle(action, invocation: .shortcut).value
  }
  try await waitForQuickInput { model.phase != .generating }
  #expect(requests == ["\(action.rawValue) \(selected)"])
  #expect(field.view.string == selected)
  try #require(session.canDismissAI)
  if hasAnswer {
    #expect(!window.dismissOnEscape(selectionActive: session.canDismissAI))
    session.dismissAIResult()
  }
  #expect(window.shortcut(.quickActions))
  #expect(mode == .editor && model.text == draft)
  #expect(model.answer?.text == (hasAnswer ? "Result for \(draft)" : nil))
  #expect(window.dismissOnEscape(selectionActive: session.canDismissAI))
  #expect(!window.isVisible && session.canDismissAI == !hasAnswer)
}

@Test(arguments: [ShortcutAction.translation, .rewrite]) @MainActor
func quickShortcutWithoutSelectionPreservesTheBlurredDraft(action: ShortcutAction) throws {
  let model = QuickInputModel { _, _, _ in
    Issue.record("Opening the editor must not submit the draft")
    return .failure(.unavailable)
  }
  let fixture = try PasteFixture(model)
  defer { fixture.close() }
  let window = fixture.window
  let editor = try fixture.openSelectedDraft()
  let range = editor.selectedRange()
  fixture.blur()
  #expect(!window.shortcut(action))
  #expect(window.show(preferred: action, selection: nil, anchor: fixture.anchor))
  #expect(model.text == "Please review this" && model.phase == .editing && model.action == action)
  #expect(fixture.panel.firstResponder === editor && editor.selectedRange() == range)
}

@Test @MainActor func unclearSelectionCannotReplaceABlurredDraft() throws {
  let model = QuickInputModel { _, _, _ in .failure(.unavailable) }
  let fixture = try PasteFixture(model)
  defer { fixture.close() }
  let window = fixture.window
  window.show(preferred: .quickActions, selection: nil, anchor: fixture.anchor)
  model.edit("Keep my original draft.")
  fixture.blur()
  let shown = window.show(
    preferred: .translation, selection: .init(text: "สองภาษา with English", writable: nil),
    anchor: fixture.anchor)
  #expect(!shown)
  #expect(!window.isMenu && model.text == "Keep my original draft.")
}

@Test(arguments: [false, true], [false, true]) @MainActor
func rejectedPasteSupersedesPendingQuickInput(recognizing: Bool, busy: Bool) async throws {
  let image = try #require(
    CGContext(
      data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )?.makeImage())
  @MainActor final class Pending {
    var reply: CheckedContinuation<Void, Never>?
    var cancelled: Bool?

    func wait() async {
      await withCheckedContinuation { reply = $0 }
      cancelled = Task.isCancelled
    }
  }
  let pending = Pending()
  var events = [DiagnosticEvent]()
  let model = QuickInputModel(
    scan: { _ in
      await pending.wait()
      return .init(image: image, text: "Late OCR result")
    },
    diagnose: { events.append($0) },
    generate: { _, _, _ in
      await pending.wait()
      return .success(("Late answer", nil))
    })
  let fixture = try PasteFixture(model)
  defer { fixture.close() }
  let window = fixture.window
  let range = try fixture.openSelectedDraft().selectedRange()
  if recognizing {
    fixture.board.setData(Data([1]), forType: .png)
    window.handle(.paste)
  } else {
    window.handle(.confirm)
  }
  try await waitForQuickInput {
    pending.reply != nil && viewWithID("ai.quick.input", in: fixture.panel.contentView) == nil
  }
  fixture.board.clearContents()
  window.clipboardBusy = { busy }
  let paste = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
      windowNumber: fixture.panel.windowNumber, context: nil, characters: "v",
      charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
  fixture.panel.sendEvent(paste)
  let failure: QuickInput.Failure = busy ? .busy : .unavailable
  #expect(model.error == failure.rawValue)
  pending.reply?.resume()
  try await waitForQuickInput {
    pending.cancelled != nil && model.phase != .reading && model.phase != .generating
  }
  #expect(pending.cancelled == true)
  #expect(events.map(\.status) == ["cancelled", busy ? "busy" : "unavailable"])
  #expect(model.text == "Please review this" && model.image == nil)
  #expect(model.phase == .editing && model.answer == nil && model.error == failure.rawValue)
  try await waitForQuickInput { fixture.panel.firstResponder is NSTextView }
  let restored = try #require(fixture.panel.firstResponder as? NSTextView)
  #expect(restored.selectedRange() == range)
  restored.insertText("send", replacementRange: restored.selectedRange())
  #expect(model.text == "Please send this" && model.error == nil)
}
