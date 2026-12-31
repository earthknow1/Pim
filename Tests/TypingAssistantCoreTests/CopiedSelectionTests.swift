import AppKit
import ApplicationServices
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

/// An AI command reads the Selection with Copy where the app shows Pim none (ADR 0015).
@Suite struct CopiedSelectionTests {
  /// An app without a readable field, with a clipboard that must come back.
  @MainActor private static func app(selecting text: String?) -> CompatibilityHarness {
    let h = CompatibilityHarness()
    h.focusAvailable = false
    h.fallbackSelection = text
    #expect(h.pasteboard.writeString("saved"))
    return h
  }

  /// The same app behind a session. `mayCopy` stands for a drag or another way to select.
  @MainActor private static func session(
    selecting text: String?, mayCopy: Bool = true,
    generate: @escaping @MainActor (Command, String, Settings) async throws -> String = {
      _, source, _ in "\(source)!"
    }
  ) -> SessionHarness {
    let h = SessionHarness("untouched", generate: generate)
    h.field.exposesContext = false
    h.clipboard.focusAvailable = false
    h.clipboard.fallbackSelection = text
    #expect(h.clipboard.pasteboard.writeString("saved"))
    h.allowsClipboardFallback = mayCopy
    return h
  }

  @MainActor private static func press(_ action: ShortcutAction, in h: SessionHarness) async {
    await h.session.handle(action, settings: .init(), invocation: .shortcut).value
  }

  /// Whatever a command does, the app gets no Paste and the user the old clipboard.
  @MainActor private static func expectNothingWritten(_ h: SessionHarness) {
    #expect(h.text == "untouched" && h.clipboard.pastedText.isEmpty && !h.commands.hasUndo)
    #expect(h.clipboard.pasteboard.copiedString() == "saved")
    #expect(!h.session.needsContextValidation)
  }

  // MARK: The clipboard

  @Test(arguments: ["see you soon", "one line\n", "two\nlines\n", "ภาษาไทย"]) @MainActor
  func theTextIsReadAndTheClipboardComesBack(selected: String) async {
    let h = Self.app(selecting: selected)
    let custom = NSPasteboard.PasteboardType("dev.earthknow.test")
    h.pasteboard.setData(Data([10, 20, 30]), forType: custom)
    let controller = h.controller()
    #expect(await controller.copySelection() == .success(selected))
    #expect(h.pasteboard.copiedString() == "saved")
    #expect(h.pasteboard.data(forType: custom) == Data([10, 20, 30]))
    #expect(h.copies == 1 && h.pasteboard.restores == 1 && h.pastedText.isEmpty)
    #expect(h.postedFlags == [.maskCommand, .maskCommand])
    #expect(!controller.hasSelectionUndo && !controller.clipboardCaptureInFlight)
    #expect(h.keyboardID == KeyboardLayout.english.rawValue)
  }

  @Test(arguments: ["zed", "file", "blank", "nothing"]) @MainActor
  func whatIsNoSelectionIsNotRead(copied: String) async {
    let h = Self.app(selecting: copied == "nothing" ? nil : copied == "blank" ? " \n" : "notes.txt")
    h.onCopy = { [unowned h] in
      switch copied {
      case "zed":
        h.pasteboard.setData(
          Data(#"[{"len":9,"is_entire_line":true}]"#.utf8), forType: .init("zed-metadata"))
      case "file":
        h.pasteboard.setData(Data("file:///tmp/notes.txt".utf8), forType: .fileURL)
      default: break
      }
    }
    #expect(await h.controller().copySelection() == .failure(.noSelection))
    #expect(h.pasteboard.copiedString() == "saved")
  }

  @Test @MainActor func aWholeLineThatTheFieldReportsAsSelectedIsRead() async {
    let h = Self.app(selecting: "notes")
    h.focusAvailable = true
    h.selectedRange = NSRange(location: 0, length: 5)
    h.onCopy = { [unowned h] in
      h.pasteboard.setData(
        Data(#"[{"len":5,"is_entire_line":true}]"#.utf8), forType: .init("zed-metadata"))
    }
    #expect(await h.controller().copySelection() == .success("notes"))
  }

  @Test(arguments: ["password on the clipboard", "secure input", "password field", "a click"])
  @MainActor func copyIsNotPressed(because reason: String) async {
    let h = Self.app(selecting: "see you soon")
    var expected = CommandStatus.unavailable
    switch reason {
    case "password on the clipboard":
      h.pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
      expected = .clipboardProtected
    case "secure input": h.secureInput = true
    case "password field":
      h.focusAvailable = true
      h.subrole = kAXSecureTextFieldSubrole
    default:
      h.hasPendingKeyOrClick = true
      expected = .stale
    }
    let before = h.pasteboard.changeCount
    #expect(await h.controller().copySelection() == .failure(expected))
    #expect(h.postedFlags.isEmpty && h.pasteboard.changeCount == before)
  }

  @Test(arguments: ["app", "window", "another copy"]) @MainActor
  func aMoveDuringCopyReadsNothing(to other: String) async {
    let h = Self.app(selecting: "see you soon")
    h.window = AXUIElementCreateApplication(811_001)
    h.onCopy = { [unowned h] in
      switch other {
      case "app": h.frontmost = 42_425
      case "window": h.window = AXUIElementCreateApplication(811_002)
      default:
        h.pasteboard.clearContents()
        h.pasteboard.setString("copied by hand", forType: .string)
      }
    }
    #expect(await h.controller().copySelection() == .failure(.stale))
    #expect(
      h.pasteboard.copiedString() == (other == "another copy" ? "copied by hand" : "saved"))
  }

  @Test @MainActor func anAppThatOnlyEmptiesTheClipboardDoesNotCostIt() async {
    let h = Self.app(selecting: nil)
    h.onCopyAttempt = { [unowned h] in h.pasteboard.clearContents() }
    #expect(await h.controller().copySelection() == .failure(.unavailable))
    #expect(h.pasteboard.copiedString() == "saved")
  }

  // MARK: The commands

  @Test(arguments: [ShortcutAction.translation, .rewrite, .check]) @MainActor
  func theAnswerIsShownAndNeverWritten(action: ShortcutAction) async {
    let h = Self.session(selecting: "see you soon")
    defer { h.close() }
    h.resultMode = .replaceWhenPossible
    await Self.press(action, in: h)
    #expect(h.aiResult?.text == "see you soon!" && h.aiResult?.original == "see you soon")
    #expect(h.aiResult?.canReplace == false && h.quickActions == nil)
    #expect(h.counted == ["\(action.rawValue) standard resultReady"])
    await h.session.replaceAIResult()
    Self.expectNothingWritten(h)
  }

  /// Somebody who opens Quick Actions to type in it has selected nothing.
  @Test(arguments: [ShortcutAction.translation, .quickActions], [true, false]) @MainActor
  func withoutASelectionTheWindowOpensAsBefore(action: ShortcutAction, mayCopy: Bool) async {
    let h = Self.session(selecting: mayCopy ? nil : "the line of the cursor", mayCopy: mayCopy)
    defer { h.close() }
    await Self.press(action, in: h)
    #expect(h.quickActions?.action == action && h.quickActions?.selection == nil)
    #expect(h.clipboard.postedFlags.count == (mayCopy ? 2 : 0) && h.aiResult == nil)
    Self.expectNothingWritten(h)
  }

  @Test @MainActor func aReadableSelectionNeedsNoCopy() async {
    let h = SessionHarness("see you soon") { _, _, _ in "an answer" }
    defer { h.close() }
    h.allowsClipboardFallback = true
    h.clipboard.fallbackSelection = "another text"
    h.resultMode = .suggestFirst
    h.field.selectText("see you soon")
    await Self.press(.rewrite, in: h)
    #expect(h.aiResult?.original == "see you soon" && h.aiResult?.canReplace == true)
    #expect(h.clipboard.postedFlags.isEmpty)
  }

  @Test @MainActor func aCommandFromTheMenuDoesNotPressCopy() async {
    let h = Self.session(selecting: "see you soon")
    defer { h.close() }
    await h.perform(.quickActions)
    #expect(h.quickActions?.action == .quickActions && h.quickActions?.selection == nil)
    #expect(h.clipboard.postedFlags.isEmpty)
  }

  @Test @MainActor func theChooserKeepsTheTextThatWasCopied() async throws {
    let h = Self.session(selecting: "see you soon")
    defer { h.close() }
    await Self.press(.quickActions, in: h)
    let selection = try #require(h.quickActions?.selection)
    #expect(selection.text == "see you soon" && selection.isCopy && selection.writable == nil)
    // The app may show something else by now. The chooser still shows this text.
    h.clipboard.fallbackSelection = "another text"
    await h.session.handle(.check, settings: .init(), invocation: .choice(selection)).value
    #expect(h.aiResult?.original == "see you soon" && h.aiResult?.canReplace == false)
    #expect(h.clipboard.copies == 1 && h.counted == ["check standard resultReady"])
    Self.expectNothingWritten(h)
  }

  @Test @MainActor func theLanguageChooserKeepsTheTextThatWasCopied() async throws {
    let h = Self.session(selecting: "123 abc") { _, source, settings in
      guard settings.ai.target != nil else { throw TranslationFailure.undeterminedLanguage }
      return "\(source)!"
    }
    defer { h.close() }
    await Self.press(.translation, in: h)
    let selection = try #require(h.quickActions?.selection)
    #expect(h.quickActions?.action == .translation && selection.isCopy)
    var options = AIOptions()
    options.target = .thai
    await h.session.handle(
      .translation, settings: Settings(ai: options), invocation: .choice(selection)
    ).value
    #expect(h.aiResult?.text == "123 abc!" && h.clipboard.copies == 1)
  }

  @Test @MainActor func theSameShortcutCopiesTheAnswerUntilSomethingHappens() async {
    var questions = 0
    let h = Self.session(selecting: "see you soon") { _, source, _ in
      questions += 1
      return "\(source)!"
    }
    defer { h.close() }
    await Self.press(.translation, in: h)
    #expect(h.aiResult?.repeatUses == .copy)
    await Self.press(.translation, in: h)
    #expect(h.copiedResult == "see you soon!" && questions == 1 && h.clipboard.copies == 1)

    await Self.press(.translation, in: h)
    h.copiedResult = nil
    h.session.contextChanged()
    #expect(h.aiResult?.repeatUses == nil)
    h.clipboard.fallbackSelection = "see you later"
    await Self.press(.translation, in: h)
    #expect(h.aiResult?.text == "see you later!" && h.copiedResult == nil)
    #expect(questions == 3 && h.clipboard.copies == 3)
  }

  @Test @MainActor func aFailedCommandCanRunAgainWithoutASecondCopy() async throws {
    var questions = 0
    let h = Self.session(selecting: "see you soon") { _, source, _ in
      questions += 1
      if questions == 1 { throw CommandStatus.modelFailed }
      return "\(source)!"
    }
    defer { h.close() }
    await Self.press(.rewrite, in: h)
    let failure = try #require(h.session.failure)
    #expect(failure.source == "see you soon")
    await h.session.retryFailedAI(failure.id)
    #expect(h.aiResult?.text == "see you soon!" && h.aiResult?.canReplace == false)
    #expect(h.clipboard.copies == 1)
    Self.expectNothingWritten(h)
  }

  @Test @MainActor func aPasswordOnTheClipboardIsExplained() async {
    let h = Self.session(selecting: "see you soon")
    defer { h.close() }
    h.clipboard.pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    await Self.press(.translation, in: h)
    #expect(h.notice == CommandStatus.clipboardProtected.message && h.quickActions == nil)
    await Self.press(.quickActions, in: h)
    #expect(h.quickActions != nil && h.quickActions?.selection == nil)
    #expect(h.clipboard.postedFlags.isEmpty)
  }

  @Test @MainActor func aCopiedTextThatIsTooLongSaysSo() async {
    let h = Self.session(selecting: String(repeating: "word ", count: 20_000))
    defer { h.close() }
    await Self.press(.translation, in: h)
    #expect(h.notice == CommandStatus.modelInputTooLong.message && h.quickActions == nil)
    Self.expectNothingWritten(h)
  }

  @Test @MainActor func aKeyDuringCopyStopsTheCommand() async {
    let h = Self.session(selecting: "see you soon")
    defer { h.close() }
    h.clipboard.onCopy = { [unowned h] in h.session.contextChanged() }
    await Self.press(.translation, in: h)
    #expect(h.aiResult == nil && h.quickActions == nil)
    Self.expectNothingWritten(h)
  }

  /// An empty window would look as if nothing had been selected.
  @Test @MainActor func anotherWindowDuringCopyIsExplained() async {
    let h = Self.session(selecting: "see you soon")
    defer { h.close() }
    h.clipboard.window = AXUIElementCreateApplication(811_001)
    h.clipboard.onCopy = { [unowned h] in
      h.clipboard.window = AXUIElementCreateApplication(811_002)
    }
    await Self.press(.translation, in: h)
    #expect(h.notice == CommandStatus.stale.message && h.quickActions == nil && h.aiResult == nil)
    Self.expectNothingWritten(h)
  }

  @Test @MainActor func aTraceTellsThatItWasCopiedAndNothingOfTheText() async throws {
    for (selected, end) in [("Meet at Nakhon Pathom", "resultReady"), (nil, "editorOpened")] {
      let h = Self.session(selecting: selected)
      defer { h.close() }
      await Self.press(.translation, in: h)
      let ends = h.events.filter { $0.status != nil }
      #expect(ends.map { $0.status ?? "" } == [end])
      #expect(ends.first?.action == "translation")
      #expect(ends.first?.method == (selected == nil ? "clipboardFree" : "standard"))
      let written = String(decoding: try JSONEncoder().encode(h.events), as: UTF8.self)
      #expect(!written.contains("Nakhon") && !written.contains("saved"))
    }
  }

  // MARK: What looks like a selection

  private enum Input: Sendable {
    case mouse(CGEventType, x: Double, clicks: Int64 = 1, flags: CGEventFlags = [])
    case key(CGKeyCode, CGEventFlags = [])
  }

  @MainActor private static func looksSelected(_ inputs: [Input]) throws -> Bool {
    let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
    monitor.onAction = { _ in }
    try send(inputs, to: monitor)
    return monitor.mayHaveSelectedText
  }

  @MainActor private static func send(_ inputs: [Input], to monitor: InputMonitor) throws {
    for input in inputs {
      switch input {
      case .mouse(let type, let x, let clicks, let flags):
        let event = try #require(
          CGEvent(
            mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: 50),
            mouseButton: .left))
        event.setIntegerValueField(.mouseEventClickState, value: clicks)
        event.flags = flags
        _ = monitor.handle(type, event)
      case .key(let key, let flags):
        for isDown in [true, false] {
          let event = try #require(
            CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: isDown))
          event.flags = flags
          _ = monitor.handle(isDown ? .keyDown : .keyUp, event)
        }
      }
    }
  }

  private static let drag: [Input] = [
    .mouse(.leftMouseDown, x: 20), .mouse(.leftMouseDragged, x: 84), .mouse(.leftMouseUp, x: 84),
  ]
  private static let click: [Input] = [.mouse(.leftMouseDown, x: 20), .mouse(.leftMouseUp, x: 20)]

  @Test @MainActor func aDragAClickOrAKeyThatSelectsIsNoticed() throws {
    #expect(try Self.looksSelected(Self.drag))
    #expect(try Self.looksSelected(Self.click + [.mouse(.leftMouseDown, x: 20, clicks: 2)]))
    #expect(try Self.looksSelected([.mouse(.leftMouseDown, x: 20, flags: .maskShift)]))
    #expect(try Self.looksSelected([.key(0, .maskCommand)]))
    for arrow: CGKeyCode in [115, 116, 119, 121, 123, 124, 125, 126] {
      #expect(try Self.looksSelected([.key(arrow, [.maskShift, .maskSecondaryFn])]))
      #expect(try Self.looksSelected([.key(arrow, [.maskShift, .maskAlternate])]))
    }
    // Copy and the keys of a shortcut leave it alone.
    #expect(try Self.looksSelected(Self.drag + [.key(8, .maskCommand)]))
  }

  @Test @MainActor func whateverEndsASelectionIsNoticed() throws {
    #expect(try !Self.looksSelected([]))
    #expect(try !Self.looksSelected(Self.click))
    #expect(try !Self.looksSelected(Self.drag + Self.click))
    for key: CGKeyCode in [0, 49, 51, 123] {
      #expect(try !Self.looksSelected(Self.drag + [.key(key)]))
    }
    #expect(try !Self.looksSelected(Self.drag + [.key(9, .maskCommand)]))
  }

  @Test @MainActor func theShortcutItselfKeepsTheSelectionAndAnotherAppEndsIt() async throws {
    let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
    var pressed: [ShortcutAction] = []
    monitor.onAction = { pressed.append($0) }
    monitor.activateApp(enabled: true, bundle: "com.example.canvas")
    try Self.send(Self.drag, to: monitor)
    let shortcut = Preferences.shortcut(.layout)
    try Self.send(
      [.key(CGKeyCode(shortcut.key), CGEventFlags(rawValue: shortcut.modifiers))], to: monitor)
    await drainInputQueue()
    #expect(pressed == [.layout] && monitor.mayHaveSelectedText)
    monitor.activateApp(enabled: true, bundle: "com.example.notes")
    #expect(!monitor.mayHaveSelectedText)
  }
}
