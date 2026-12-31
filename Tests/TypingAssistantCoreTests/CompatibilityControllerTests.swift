import AppKit
import ApplicationServices
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test @MainActor func selectionClipboardFallbackWorksWithoutAXRangeAndRestoresPasteboard() async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  harness.fallbackSelection = "l;ylfu"
  let custom = NSPasteboard.PasteboardType("dev.earthknow.test")
  let savedBytes = Data([10, 20, 30])
  harness.pasteboard.setData(savedBytes, forType: custom)

  let controller = harness.controller()
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .replaced)
  #expect(harness.fallbackSelection == "สวัสดี")
  #expect(harness.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(harness.pasteboard.data(forType: custom) == savedBytes)
  #expect(harness.pasteboard.reads == 2)  // One read for conversion and one for Paste.
  #expect(!controller.clipboardCaptureInFlight)
  #expect(harness.pasteboard.copiedString() == nil)
  #expect(harness.pasteboard.restores == 1)
  #expect(controller.hasSelectionUndo)

  #expect(await controller.undoSelectionFallback() == .undone)
  #expect(harness.fallbackSelection == "l;ylfu")
  #expect(harness.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!controller.hasSelectionUndo)

  #expect(await controller.performSelectionFallback(.rewrite, settings: .init()) == .unavailable)
  #expect(harness.copies == 1)
  #expect(harness.pastedText == ["สวัสดี"])
  #expect(harness.pasteboard.data(forType: custom) == savedBytes)
}

@Test(arguments: ["snapshot", "copy", "write"]) @MainActor
func selectionClipboardRefusesPasteWhenTheOriginalFieldDisappears(during: String) async {
  let harness = CompatibilityHarness()
  harness.fallbackSelection = "l;ylfu"
  #expect(harness.pasteboard.writeString("saved"))
  let loseFocus = { [unowned harness] in harness.focusAvailable = false }
  switch during {
  case "snapshot": harness.pasteboard.onSnapshot = loseFocus
  case "copy": harness.onCopy = loseFocus
  default: harness.pasteboard.onWrite = loseFocus
  }
  let controller = harness.controller()
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .stale)
  #expect(harness.copies == (during == "snapshot" ? 0 : 1))
  #expect(harness.pastedText.isEmpty)
  #expect(harness.pasteboard.copiedString() == "saved")
  #expect(!controller.hasSelectionUndo)
  #expect(harness.keyboardID == KeyboardLayout.english.rawValue)
}

@Test @MainActor func selectionClipboardStopsWhenSecureInputStartsDuringClipboardWrite() async {
  let harness = CompatibilityHarness()
  harness.fallbackSelection = "l;ylfu"
  let board = harness.pasteboard
  #expect(board.writeString("saved"))
  board.onWrite = { [unowned harness] in harness.secureInput = true }
  let controller = harness.controller()
  var committed = false
  let status = await controller.performSelectionFallback(
    .layout, settings: .init(), onCommitted: { committed = true })
  #expect(status == .stale)
  #expect(harness.copies == 1 && harness.pastedText.isEmpty)
  #expect(!committed && !controller.hasSelectionUndo)
  #expect(harness.keyboardID == KeyboardLayout.english.rawValue)
  #expect(board.copiedString() == "saved" && board.restores == 1)
}

@Test(arguments: ["field", "trust", "secureField", "secureInput"], [true, false]) @MainActor
func selectionClipboardRechecksAfterWindowLookup(change: String, beforePaste: Bool) async throws {
  let h = CompatibilityHarness()
  h.window = AXUIElementCreateApplication(811_001)
  h.fallbackSelection = "wmp"
  let controller = h.controller()
  let redirect = { [unowned h] in
    switch change {
    case "field": h.element = AXUIElementCreateApplication(811_003)
    case "trust": h.trusted = false
    case "secureField": h.subrole = kAXSecureTextFieldSubrole
    default: h.secureInput = true
    }
  }
  if beforePaste { h.pasteboard.onWrite = { [unowned h] in h.onWindowRead = redirect } }
  var committed = false
  let status = await controller.performSelectionFallback(
    .layout, settings: .init(), onCommitted: { committed = true })
  if beforePaste {
    #expect(status == .stale && !committed)
    #expect(h.pastedText.isEmpty && h.postedFlags.count == 2)
    #expect(h.keyboardID == KeyboardLayout.english.rawValue)
  } else {
    try #require(status == .replaced && committed)
    h.onWindowRead = redirect
    #expect(await controller.undoSelectionFallback() == .stale)
    #expect(h.fallbackSelection == "ไทย" && h.postedFlags.count == 4)
    #expect(h.keyboardID == KeyboardLayout.thai.rawValue)
  }
  #expect(!controller.hasSelectionUndo)
  #expect(h.pasteboard.restores == 1)
}

@Test(arguments: ["copy", "write", "lost", "stable"]) @MainActor
func selectionClipboardChecksTheRangeUntilPasteWithoutNotifications(during: String) async throws {
  let h = CompatibilityHarness()
  h.fallbackSelection = "wmp"
  h.selectedRange = NSRange(location: 0, length: 3)
  let controller = h.controller()
  let move = { [unowned h] in
    h.selectedRange = during == "lost" ? nil : NSRange(location: 4, length: 3)
  }
  switch during {
  case "copy": h.onCopy = move
  case "stable": break
  default: h.pasteboard.onWrite = move
  }
  let result = await controller.performSelectionFallback(.layout, settings: .init())
  if during == "stable" {
    try #require(result == .replaced && h.fallbackSelection == "ไทย")
    h.selectedRange = NSRange(location: 3, length: 0)
    #expect(await controller.undoSelectionFallback() == .undone)
  } else {
    #expect(result == .stale && h.pastedText.isEmpty)
  }
  #expect(h.fallbackSelection == "wmp")
  #expect(h.copies == 1 && h.pasteboard.restores == 1)
  #expect(!controller.hasSelectionUndo)
  #expect(h.keyboardID == KeyboardLayout.english.rawValue)
}

@Test @MainActor func selectionClipboardUndoRequiresTheOriginalFieldInTheSameApp() async {
  let harness = CompatibilityHarness()
  harness.fallbackSelection = "l;ylfu"
  let controller = harness.controller()
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .replaced)
  harness.focusAvailable = false
  #expect(await controller.undoSelectionFallback() == .stale)
  #expect(harness.postedFlags.count == 4)
  #expect(harness.keyboardID == KeyboardLayout.thai.rawValue)
  harness.focusAvailable = true
  #expect(await controller.undoSelectionFallback() == .noUndo)
}

@Test(arguments: [true, false]) @MainActor
func selectionClipboardChecksTheWindowEvenWhenAXHidesTheField(beforePaste: Bool) async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  harness.window = AXUIElementCreateApplication(811_001)
  harness.fallbackSelection = "l;ylfu"
  let controller = harness.controller()
  let switchWindow = { [unowned harness] in harness.window = AXUIElementCreateApplication(811_002) }
  if beforePaste { harness.onCopy = switchWindow }
  let status = await controller.performSelectionFallback(.layout, settings: .init())
  if beforePaste {
    #expect(status == .stale)
    #expect(harness.pastedText.isEmpty)
  } else {
    #expect(status == .replaced)
    switchWindow()
    #expect(await controller.undoSelectionFallback() == .stale)
    #expect(harness.fallbackSelection == "สวัสดี")
  }
  #expect(!controller.hasSelectionUndo)
}

@Test @MainActor func selectionClipboardUndoCannotReportSuccessWhenPostingFails() async {
  let harness = CompatibilityHarness()
  harness.fallbackSelection = "l;ylfu"
  let controller = harness.controller()
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .replaced)
  harness.canPost = false
  #expect(await controller.undoSelectionFallback() == .failed)
  #expect(harness.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(harness.fallbackSelection == "สวัสดี")
  harness.canPost = true
  #expect(await controller.undoSelectionFallback() == .undone)
}

@Test @MainActor func selectionClipboardDoesNotOverwriteACopyMadeWhileReadingTheSnapshot() async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  harness.fallbackSelection = "l;ylfu"
  let board = harness.pasteboard
  #expect(board.writeString("previous clipboard"))
  board.onSnapshot = { [unowned board] in
    #expect(board.writeString("new copy"))
  }
  let controller = harness.controller()
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .stale)
  #expect(board.copiedString() == "new copy")
  #expect(harness.copies == 0)
  #expect(harness.pastedText.isEmpty)
  #expect(!controller.hasSelectionUndo)
}

@Test(arguments: [false, true]) @MainActor
func selectionClipboardPreservesChangesDuringTheLastCheckBeforeCopy(hasSelection: Bool) async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  harness.fallbackSelection = hasSelection ? "l;ylfu" : nil
  let board = harness.pasteboard
  #expect(board.writeString("previous clipboard"))
  board.onSnapshot = { [unowned harness] in
    harness.onPIDRead = { [unowned harness] in
      harness.onPIDRead = {}
      #expect(harness.pasteboard.writeString("wmp"))
    }
  }
  let controller = harness.controller()
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .stale)
  #expect(harness.postedFlags.isEmpty)
  #expect(harness.pastedText.isEmpty)
  #expect(!controller.hasSelectionUndo)
  #expect(board.restores == 0)
  #expect(board.copiedString() == "wmp")
}

@Test @MainActor func selectionClipboardFallbackReturnsNoSelectionWhenNothingWasCopied() async {
  let harness = CompatibilityHarness()
  harness.fallbackSelection = nil
  let controller = harness.controller()
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .noSelection)
  #expect(harness.pastedText.isEmpty)
  #expect(!controller.hasSelectionUndo)
}

@Test(arguments: [true, false], ["wmp", "สวัสดี"]) @MainActor
func selectionClipboardDoesNotClaimAConcurrentWrite(duringCopy: Bool, copied: String) async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  harness.fallbackSelection = "l;ylfu"
  let board = harness.pasteboard
  #expect(board.writeString("previous clipboard"))
  let anotherCopy = { [unowned board] in
    board.clearContents()
    board.setString(copied, forType: .string)
  }
  if duringCopy { harness.onCopy = anotherCopy } else { board.onWrite = anotherCopy }
  let controller = harness.controller()
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .stale)
  #expect(harness.pastedText.isEmpty)
  #expect(!controller.hasSelectionUndo)
  #expect(board.restores == 0)
  #expect(board.copiedString() == copied)
}

@Test @MainActor func selectionClipboardFallbackRestoresClipboardAfterSlowCopy() async throws {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  harness.fallbackSelection = "l;ylfu"
  harness.copyDelay = .milliseconds(350)
  var copyDelivered = false
  harness.onCopy = { copyDelivered = true }
  #expect(harness.pasteboard.writeString("original clipboard"))

  let status = await harness.controller().performSelectionFallback(.layout, settings: .init())
  let deadline = ContinuousClock.now.advanced(by: .seconds(1))
  while !copyDelivered, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(copyDelivered)
  #expect(status == .replaced)
  #expect(harness.fallbackSelection == "สวัสดี")
  #expect(harness.pasteboard.copiedString() == "original clipboard")
}

@Test(arguments: [false, true]) @MainActor
func aCopyLimitedToThisMacStaysLimitedAfterTheFix(hostOnly: Bool) async {
  let harness = CompatibilityHarness()
  harness.fallbackSelection = "l;ylfu"
  let pasteboard = harness.pasteboard
  #expect(pasteboard.writeString("recognized text"))
  // An earlier Pim copy says nothing about what another app copied later.
  pasteboard.hostOnlyChangeCount = pasteboard.changeCount - (hostOnly ? 0 : 1)
  for _ in 0..<2 {
    #expect(
      await harness.controller().performSelectionFallback(.layout, settings: .init()) == .replaced)
    #expect(pasteboard.copiedString() == "recognized text")
    #expect((pasteboard.hostOnlyChangeCount == pasteboard.changeCount) == hostOnly)
    harness.fallbackSelection = "l;ylfu"
  }
}

@Test @MainActor func aCopyMadeInAnotherAppSurvivesAFixThatFoundNothing() async throws {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  #expect(harness.pasteboard.writeString("previous clipboard"))
  harness.onCopyAttempt = { [unowned harness] in
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(40))
      harness.frontmost = 42_425
      try? await Task.sleep(for: .milliseconds(80))
      harness.pasteboard.clearContents()
      harness.pasteboard.setString("copied in the next app", forType: .string)
    }
  }
  #expect(
    await harness.controller().performSelectionFallback(.layout, settings: .init()) == .stale)
  #expect(harness.pasteboard.copiedString() == "copied in the next app")
  #expect(harness.pasteboard.restores == 0 && harness.pastedText.isEmpty)
}

/// Pim looks every few milliseconds, so the switch and the copy can both be new when it looks.
@Test @MainActor func aCopyThatIsSeenTogetherWithTheAppSwitchSurvives() async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  #expect(harness.pasteboard.writeString("previous clipboard"))
  harness.onCopyAttempt = { [unowned harness] in
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(40))
      harness.frontmost = 42_425
      harness.pasteboard.clearContents()
      harness.pasteboard.setString("copied in the next app", forType: .string)
    }
  }
  #expect(
    await harness.controller().performSelectionFallback(.layout, settings: .init()) == .stale)
  #expect(harness.pasteboard.copiedString() == "copied in the next app")
  #expect(harness.pasteboard.restores == 0 && harness.pastedText.isEmpty)
}

/// The next app clears the board first and publishes later, as the target of a fix can.
@Test @MainActor func aSlowCopyInAnotherAppSurvivesAFixThatFoundNothing() async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  #expect(harness.pasteboard.writeString("previous clipboard"))
  var publication: Task<Void, Never>?
  harness.onCopyAttempt = { [unowned harness] in
    publication = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(40))
      harness.frontmost = 42_425
      try? await Task.sleep(for: .milliseconds(80))
      harness.pasteboard.clearContents()
      try? await Task.sleep(for: .milliseconds(20))
      harness.pasteboard.setString("copied in the next app", forType: .string)
    }
  }
  #expect(
    await harness.controller().performSelectionFallback(.layout, settings: .init()) == .stale)
  await publication?.value
  #expect(harness.pasteboard.copiedString() == "copied in the next app")
  #expect(harness.pasteboard.restores == 0 && harness.pastedText.isEmpty)
}

/// Spotlight can open before a slow app copies. The app behind it is still the front one, so the
/// copy is Pim's own.
@Test @MainActor func aPanelDuringTheCopyDoesNotCostTheClipboard() async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  harness.fallbackSelection = "I said l;ylfu"
  harness.copyDelay = .milliseconds(80)
  #expect(harness.pasteboard.writeString("previous clipboard"))
  harness.onCopyAttempt = { [unowned harness] in
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(20))
      harness.panelHasKeyboard = true
    }
  }
  #expect(
    await harness.controller().performSelectionFallback(.layout, settings: .init()) == .stale)
  #expect(harness.copies == 1 && harness.pastedText.isEmpty)
  #expect(harness.pasteboard.copiedString() == "previous clipboard")
}

@Test(arguments: [Duration?.none, .milliseconds(200)]) @MainActor
func aSlowAppNeverPastesTheClipboardFromBeforeTheFix(copyDelay: Duration?) async throws {
  let harness = CompatibilityHarness()
  // The first event of a process is slow to make, and that would count as a slow Copy.
  let source = try #require(CGEventSource(stateID: .privateState))
  _ = KeyboardReplacement.makeEvent(8, keyDown: true, source: source)
  harness.focusAvailable = false
  harness.fallbackSelection = "l;ylfu"
  harness.copyDelay = copyDelay
  harness.pasteDelay = .milliseconds(300)
  #expect(harness.pasteboard.writeString("original clipboard"))
  #expect(
    await harness.controller().performSelectionFallback(.layout, settings: .init()) == .replaced)
  let deadline = ContinuousClock.now.advanced(by: .seconds(1))
  while harness.pastedText.isEmpty, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(harness.pastedText == ["สวัสดี"])
  #expect(harness.pasteboard.copiedString() == "original clipboard")
}

private enum CopyInterruption: CaseIterable {
  case cancelled, invalidated, selectionChanged, invalidatedDuringRead
}

@Test(arguments: CopyInterruption.allCases) @MainActor
private func selectionClipboardSkipsStaleReadsAndRestoresTheCopy(_ reason: CopyInterruption) async {
  let h = CompatibilityHarness()
  let board = h.pasteboard
  board.setString("saved", forType: .string)
  h.fallbackSelection = "wmp"
  let controller = h.controller()
  switch reason {
  case .cancelled: h.onCopy = { withUnsafeCurrentTask { $0?.cancel() } }
  case .invalidated: h.onCopy = { controller.invalidate() }
  case .selectionChanged: h.onCopy = { controller.selectionDidChange() }
  case .invalidatedDuringRead:
    // Without the post-read check an empty string would return .unavailable.
    h.fallbackSelection = ""
    board.onRead = { [unowned controller] in controller.invalidate() }
  }

  var committed = false
  let task = Task {
    await controller.performSelectionFallback(
      .layout, settings: .init(), onCommitted: { committed = true })
  }
  #expect(await task.value == .stale)
  #expect(board.reads == (reason == .invalidatedDuringRead ? 1 : 0))
  #expect(board.restores == 1 && board.string(forType: .string) == "saved")
  #expect(h.copies == 1 && h.postedFlags.count == 2 && h.pastedText.isEmpty)
  #expect(!committed && !controller.hasSelectionUndo && !controller.clipboardCaptureInFlight)
}

@Test(arguments: [false, true]) @MainActor
func selectionClipboardFallbackRestoresOwnedSnapshotAfterCancellation(committed: Bool) async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  harness.fallbackSelection = "l;ylfu"
  harness.copyDelay = .milliseconds(25)
  let custom = NSPasteboard.PasteboardType("dev.earthknow.test")
  let original = [
    [
      (NSPasteboard.PasteboardType.string, Data("original clipboard".utf8)),
      (custom, Data([10, 20, 30])),
    ],
    [(custom, Data([40, 50, 60]))],
  ]
  harness.pasteboard.restore(
    original, replacing: harness.pasteboard.changeCount, hostOnly: false)
  let controller = harness.controller()
  if !committed {
    harness.onCopyAttempt = { withUnsafeCurrentTask { $0?.cancel() } }
  }

  let task = Task {
    await controller.performSelectionFallback(
      .layout, settings: .init(),
      onCommitted: {
        if committed { withUnsafeCurrentTask { $0?.cancel() } }
      })
  }
  #expect(await task.value == (committed ? .replaced : .stale))
  #expect(task.isCancelled)
  #expect(harness.copies == 1)
  #expect(harness.pastedText == (committed ? ["สวัสดี"] : []))
  #expect(controller.hasSelectionUndo == committed)
  #expect(!controller.clipboardCaptureInFlight)
  #expect(harness.pasteboard.restores == 2)
  #expect(
    harness.pasteboard.snapshot().map { Dictionary(uniqueKeysWithValues: $0) }
      == original.map { Dictionary(uniqueKeysWithValues: $0) })
}

@Test @MainActor func selectionClipboardFallbackPostsOnlyCommandForCopyPasteAndUndo() async {
  let harness = CompatibilityHarness()
  harness.focusAvailable = false
  harness.fallbackSelection = "l;ylfu"
  let controller = harness.controller()

  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .replaced)
  #expect(harness.fallbackSelection == "สวัสดี")
  #expect(await controller.undoSelectionFallback() == .undone)
  #expect(harness.fallbackSelection == "l;ylfu")
  #expect(harness.postedFlags == Array(repeating: .maskCommand, count: 6))
}

@Test @MainActor func selectionClipboardFallbackNeverCopiesFromNonAXDisabledOrInvalidState() async {
  let harness = CompatibilityHarness()
  harness.fallbackSelection = "secret"
  harness.secureInput = true
  let controller = harness.controller()
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .unavailable)
  #expect(harness.copies == 0)
  #expect(harness.pastedText.isEmpty)
}

/// A letter or a click can come while Pim still builds the shortcut, which would then reach
/// another place. ⌘C, ⌘V and ⌘Z all ask last.
@Test(arguments: [8, 9, 6] as [CGKeyCode]) @MainActor
func aWaitingKeyStopsEachShortcut(key: CGKeyCode) async {
  let h = CompatibilityHarness()
  h.fallbackSelection = "wmp"
  #expect(h.pasteboard.writeString("saved"))
  let earlier = key == 8 ? 0 : key == 9 ? 1 : 2
  var built = 0
  h.onEventSource = { [unowned h] in
    if built == earlier { h.hasPendingKeyOrClick = true }
    built += 1
  }
  let controller = h.controller()
  let status = await controller.performSelectionFallback(.layout, settings: .init())
  if key == 6 {
    #expect(status == .replaced)
    #expect(await controller.undoSelectionFallback() == .stale)
    #expect(h.fallbackSelection == "ไทย" && controller.hasSelectionUndo)
  } else {
    #expect(status == .stale && !controller.hasSelectionUndo)
    #expect(h.fallbackSelection == "wmp" && h.pastedText.isEmpty)
    #expect(h.keyboardID == KeyboardLayout.english.rawValue)
  }
  #expect(built == earlier + 1 && h.postedFlags.count == earlier * 2)
  #expect(h.pasteboard.copiedString() == "saved")
}

/// An app that got the key-down also gets the key-up, whatever comes in between.
@Test @MainActor func aKeyDuringPasteDoesNotKeepItsKeyDown() async {
  let h = CompatibilityHarness()
  h.fallbackSelection = "wmp"
  h.onPosted = { [unowned h] in if h.postedFlags.count == 3 { h.hasPendingKeyOrClick = true } }
  #expect(
    await h.controller().performSelectionFallback(.layout, settings: .init()) == .replaced)
  #expect(h.hasPendingKeyOrClick && h.postedFlags.count == 4 && h.pastedText == ["ไทย"])
}

/// What editors write next to the text when ⌘C had nothing selected.
private let wholeLineMarks: [(type: String, data: Data)] = [
  ("zed-metadata", Data(#"[{"len":14,"is_entire_line":true,"first_line_indent":0}]"#.utf8)),
  ("org.mozilla.custom-clipdata", vsCodeMetadata(emptySelection: true)),
  ("org.chromium.web-custom-data", vsCodeMetadata(emptySelection: true)),
]

/// Browsers store the types of a page as UTF-16 behind a binary header.
private func vsCodeMetadata(emptySelection: Bool) -> Data {
  let json = #"{"version":1,"isFromEmptySelection":\#(emptySelection),"mode":"plaintext"}"#
  return Data([0, 0, 4]) + ("vscode-editor-data" + json).data(using: .utf16LittleEndian)!
}

/// Zed and web code editors copy the line of the cursor when nothing is selected. Pasting it
/// leaves the old word and puts a second, converted line behind it.
@Test(arguments: [nil, 0, 1, 2] as [Int?]) @MainActor
func aWholeLineCopyIsNotTakenForASelection(mark: Int?) async {
  let h = CompatibilityHarness()
  h.focusAvailable = false
  // The marks also cover the last line of a file, which has no line break to copy.
  h.fallbackSelection = mark == nil ? "I said l;ylfu\n" : "I said l;ylfu"
  #expect(h.pasteboard.writeString("saved"))
  if let mark {
    let mark = wholeLineMarks[mark]
    h.onCopy = { [unowned h] in h.pasteboard.setData(mark.data, forType: .init(mark.type)) }
  }
  let controller = h.controller()
  let status = await controller.performSelectionFallback(.layout, settings: .init())
  #expect(status == (mark == nil ? .unconvertibleSelection : .noSelection))
  #expect(h.copies == 1 && h.pastedText.isEmpty)
  #expect(h.pasteboard.copiedString() == "saved" && !controller.hasSelectionUndo)
  #expect(h.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: ["l;ylfu", "l;ylfu\n8iy[\n", "\nl;ylfu"]) @MainActor
func aRealSelectionFromACodeEditorIsStillConverted(copied: String) async {
  for mark in [
    ("zed-metadata", Data(#"[{"len":14,"is_entire_line":false}]"#.utf8)),
    ("org.mozilla.custom-clipdata", vsCodeMetadata(emptySelection: false)),
  ] {
    let h = CompatibilityHarness()
    h.focusAvailable = false
    h.fallbackSelection = copied
    h.onCopy = { [unowned h] in h.pasteboard.setData(mark.1, forType: .init(mark.0)) }
    let status = await h.controller().performSelectionFallback(.layout, settings: .init())
    #expect(status == .replaced && h.pastedText.count == 1)
  }
}

@Test @MainActor func aWholeLineThatTheFieldReportsAsSelectedIsStillConverted() async {
  let h = CompatibilityHarness()
  h.fallbackSelection = "l;ylfu\n"
  h.selectedRange = NSRange(location: 0, length: 7)
  #expect(
    await h.controller().performSelectionFallback(.layout, settings: .init()) == .replaced)
  #expect(h.pastedText == ["สวัสดี\n"])
}

/// Simulates the pasteboard server without depending on a GUI login session or desktop clipboard.
@MainActor
final class MemoryCompatibilityPasteboard: CompatibilityPasteboard {
  typealias Item = CompatibilityPasteboard.Item
  private(set) var changeCount = 0
  private var items: [Item] = []

  var onSnapshot: () -> Void = {}
  var onRead: () -> Void = {}
  var onWrite: () -> Void = {}

  func snapshot() -> [Item] {
    defer { onSnapshot() }
    return items
  }

  private(set) var reads = 0
  func copiedString() -> String? {
    reads += 1
    defer { onRead() }
    return string(forType: .string)
  }

  var holdsProtectedCopy: Bool {
    items.contains { NSPasteboard.isProtected($0.map(\.0)) }
  }

  var isCleared: Bool { items.isEmpty }
  var hasPublishedTypes: Bool { !items.isEmpty && items.allSatisfy { !$0.isEmpty } }

  var rejectsWrites = false

  func writeString(_ text: String) -> Bool {
    FieldText(text, atPrompt: false)
      .flatMap { writeString($0, replacing: changeCount) }?.written == true
  }

  func writeString(_ text: FieldText, replacing revision: Int) -> (claimed: Int, written: Bool)? {
    guard !rejectsWrites, changeCount == revision else { return nil }
    clearContents()
    let claimed = changeCount
    setString(text.string, forType: .string)
    onWrite()
    return (claimed, true)
  }

  private(set) var restores = 0
  var hostOnlyChangeCount: Int?

  func restore(_ items: [Item], replacing revision: Int, hostOnly: Bool) {
    guard changeCount == revision else { return }
    defer { hostOnlyChangeCount = hostOnly ? changeCount : nil }
    restores += 1
    clearContents()
    self.items = items
  }

  // NSPasteboard increments the count when ownership changes, once for all written types.
  func clearContents() {
    items = []
    changeCount += 1
  }

  func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) {
    if items.isEmpty { items = [[]] }
    items[0].removeAll { $0.0 == type }
    items[0].append((type, data))
  }

  func data(forType type: NSPasteboard.PasteboardType) -> Data? {
    items.lazy.compactMap { $0.first(where: { $0.0 == type })?.1 }.first
  }

  func setString(_ string: String, forType type: NSPasteboard.PasteboardType) {
    setData(Data(string.utf8), forType: type)
  }

  func string(forType type: NSPasteboard.PasteboardType) -> String? {
    data(forType: type).flatMap { String(data: $0, encoding: .utf8) }
  }
}

@MainActor
final class CompatibilityHarness {
  let pid: pid_t = 42_424
  var frontmost: pid_t?
  var panelHasKeyboard = false
  var hasPendingKeyOrClick = false
  var onEventSource: () -> Void = {}
  var onPosted: () -> Void = {}
  var element = AXUIElementCreateApplication(811_004)
  let pasteboard = MemoryCompatibilityPasteboard()
  var fallbackSelection: String?
  var keyboardID = KeyboardLayout.english.rawValue
  var secureInput = false
  var trusted = true
  var isTerminal = false
  var subrole: String?
  var selectedRange: NSRange?
  var onWindowRead: () -> Void = {}
  var focusAvailable = true
  var window: AXUIElement?
  var canPost = true
  var focusReads = 0
  var pastedText: [String] = []
  var postedFlags: [CGEventFlags] = []
  var copies = 0
  var copyDelay: Duration?
  var pasteDelay: Duration?
  var onPIDRead: () -> Void = {}
  var onCopyAttempt: () -> Void = {}
  var onCopy: () -> Void = {}
  private var previousSelection: String?

  func controller() -> CompatibilityController {
    CompatibilityController(pasteboard: pasteboard, environment: environment)
  }

  private var environment: ReplacementEnvironment {
    ReplacementEnvironment(
      processTrusted: { [unowned self] in self.trusted },
      secureInputEnabled: { [unowned self] in self.secureInput },
      frontmostPID: { [unowned self] in
        self.onPIDRead()
        return self.panelHasKeyboard ? nil : self.frontmost ?? self.pid
      },
      frontAppPID: { [unowned self] in self.frontmost ?? self.pid },
      focusedElement: { [unowned self] _ in
        self.focusReads += 1
        return self.focusAvailable ? self.element : nil
      },
      focusedWindow: { [unowned self] _ in
        self.onWindowRead()
        return self.window
      },
      subrole: { [unowned self] _ in
        if let subrole = self.subrole { return (.success, subrole) }
        return (.attributeUnsupported, nil)
      },
      selectedRange: { [unowned self] _ in self.selectedRange },
      isTerminal: { [unowned self] _ in self.isTerminal },
      keyboardID: { [unowned self] in self.keyboardID },
      selectKeyboard: { [unowned self] requested in
        self.keyboardID = requested
        return true
      },
      hasPendingKeyOrClick: { [unowned self] in self.hasPendingKeyOrClick },
      eventSource: { [unowned self] in
        self.onEventSource()
        return self.canPost ? CGEventSource(stateID: .privateState) : nil
      },
      post: { [unowned self] event, pid in self.post(event, to: pid) })
  }

  private func post(_ event: CGEvent, to pid: pid_t) {
    precondition(pid == self.pid)
    postedFlags.append(event.flags)
    onPosted()
    let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
    guard event.type == .keyDown else { return }
    if key == 8 && event.flags.contains(.maskCommand) {
      onCopyAttempt()
      guard let copied = fallbackSelection else { return }
      copies += 1
      let write = { [unowned self] in
        pasteboard.clearContents()
        pasteboard.setString(copied, forType: .string)
        onCopy()
      }
      if let copyDelay {
        Task { @MainActor in
          try? await Task.sleep(for: copyDelay)
          write()
        }
      } else {
        write()
      }
      return
    }
    if key == 9 && event.flags.contains(.maskCommand) {
      let read = { [unowned self] in
        guard let pasted = pasteboard.copiedString() else { return }
        pastedText.append(pasted)
        previousSelection = fallbackSelection
        fallbackSelection = pasted
      }
      if let pasteDelay {
        Task { @MainActor in
          try? await Task.sleep(for: pasteDelay)
          read()
        }
      } else {
        read()
      }
    } else if key == 6 && event.flags.contains(.maskCommand) {
      fallbackSelection = previousSelection
      previousSelection = nil
    }
  }
}

@Test @MainActor func selectionClipboardFallbackRepairsMixedScripts() async {
  let fallback = CompatibilityHarness()
  fallback.fallbackSelection = "l;ylfu อีกีหำพ"
  let commands = fallback.controller()
  #expect(await commands.performSelectionFallback(.layout, settings: .init()) == .replaced)
  #expect(fallback.fallbackSelection == "สวัสดี อีกuser")
  #expect(fallback.keyboardID == KeyboardLayout.english.rawValue)
}

@Test @MainActor func selectionClipboardCommitsBeforePasteboardCleanupAndPreservesNewCopy()
  async throws
{
  let harness = CompatibilityHarness()
  harness.fallbackSelection = "l;ylfu"
  let controller = harness.controller()
  var committed = false
  let task = Task {
    await controller.performSelectionFallback(
      .layout, settings: .init(),
      onCommitted: {
        committed = true
      })
  }
  let deadline = ContinuousClock.now.advanced(by: .seconds(1))
  while harness.pastedText.isEmpty, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(1))
  }
  #expect(harness.pastedText == ["สวัสดี"])
  #expect(committed)
  #expect(controller.hasSelectionUndo)
  #expect(harness.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(controller.clipboardCaptureInFlight)
  #expect(harness.pasteboard.writeString("copied by user"))
  task.cancel()
  #expect(await task.value == .replaced)
  #expect(controller.hasSelectionUndo)
  #expect(harness.pasteboard.copiedString() == "copied by user")
}

@Test @MainActor func selectionClipboardMarksTemporaryTextForClipboardManagers() throws {
  let pasteboard = NSPasteboard.withUniqueName()
  defer { pasteboard.releaseGlobally() }
  let initial = pasteboard.changeCount
  let text = try #require(FieldText("test selection", atPrompt: false))
  let write = try #require(pasteboard.writeString(text, replacing: initial))
  #expect(write.written && write.claimed == pasteboard.changeCount)
  #expect(write.claimed == initial + 1)
  let stale = try #require(FieldText("stale replacement", atPrompt: false))
  #expect(pasteboard.writeString(stale, replacing: initial) == nil)
  pasteboard.restore([], replacing: initial, hostOnly: false)
  let item = try #require(pasteboard.pasteboardItems?.first)
  for marker in ["org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"] {
    #expect(item.types.contains(.init(marker)))
  }
  #expect(item.string(forType: .string) == "test selection")
}

@Test @MainActor func selectionClipboardSkipsCopyWhileCommandIsCoolingDown() async {
  let harness = CompatibilityHarness()
  let element = AXUIElementCreateApplication(harness.pid)
  defer { FocusedElement.clearCache(for: harness.pid) }
  FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
    _ = FocusedElement.query(element) { .cannotComplete }
  }
  #expect(
    await harness.controller().performSelectionFallback(.layout, settings: .init()) == .unavailable)
  #expect(harness.focusReads == 0)
  #expect(harness.copies == 0)
}

@Test @MainActor func selectionClipboardRejectsAnyConcealedPasteboardItem() {
  let pasteboard = NSPasteboard.withUniqueName()
  defer { pasteboard.releaseGlobally() }
  let visible = NSPasteboardItem()
  visible.setString("public test text", forType: .string)
  let concealed = NSPasteboardItem()
  concealed.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
  pasteboard.clearContents()
  #expect(pasteboard.writeObjects([visible, concealed]))
  #expect(pasteboard.copiedString() == nil)
}

@Test @MainActor func selectionClipboardDoesNotRestoreOverAChangedClipboardDuringPaste() async {
  let harness = CompatibilityHarness()
  harness.fallbackSelection = "l;ylfu"
  let controller = harness.controller()
  let work = Task { await controller.performSelectionFallback(.layout, settings: .init()) }
  let deadline = ContinuousClock.now.advanced(by: .seconds(1))
  while harness.pastedText.isEmpty, ContinuousClock.now < deadline {
    try? await Task.sleep(for: .milliseconds(5))
  }
  #expect(!harness.pastedText.isEmpty)
  _ = harness.pasteboard.writeString("clipboard changed")
  #expect(await work.value == .replaced)
  #expect(harness.pasteboard.copiedString() == "clipboard changed")
  #expect(harness.pasteboard.restores == 0)
}

@Test @MainActor func selectionClipboardFallbackRefusesSelectionAcrossAnInlineObject() async {
  let selection = "hello \u{FFFC} l;ylfu ครับ"
  let fallback = CompatibilityHarness()
  fallback.fallbackSelection = selection
  #expect(
    await fallback.controller().performSelectionFallback(.layout, settings: .init())
      == .unconvertibleSelection)
  #expect(fallback.pastedText.isEmpty)
  #expect(fallback.fallbackSelection == selection)
}

@Test(
  arguments: [
    "org.nspasteboard.ConcealedType", "com.agilebits.onepassword",
    "org.nspasteboard.TransientType", "de.petermaurer.TransientPasteboardType",
    "com.typeit4me.clipping", "Pasteboard generator type",
  ], [true, false]) @MainActor
func aCopiedPasswordNeverEntersTheClipboardRepair(mark: String, hasSelection: Bool) async {
  let h = CompatibilityHarness()
  h.focusAvailable = false
  h.fallbackSelection = hasSelection ? "l;ylfu" : nil
  h.pasteboard.setString("synthetic secret", forType: .string)
  h.pasteboard.setData(Data(), forType: .init(mark))
  let revision = h.pasteboard.changeCount
  var snapshots = 0
  h.pasteboard.onSnapshot = { snapshots += 1 }
  let controller = h.controller()
  var committed = false
  let status = await controller.performSelectionFallback(
    .layout, settings: .init(), onCommitted: { committed = true })
  #expect(status == .clipboardProtected)
  // Not even read, so the secret never enters the memory of Pim.
  #expect(snapshots == 0 && h.postedFlags.isEmpty && h.pasteboard.restores == 0)
  #expect(h.pasteboard.changeCount == revision)
  #expect(h.pasteboard.string(forType: .string) == "synthetic secret")
  #expect(h.fallbackSelection == (hasSelection ? "l;ylfu" : nil) && !committed)
  #expect(!controller.hasSelectionUndo && !controller.clipboardCaptureInFlight)

  // Copying anything else makes the same field work again.
  h.fallbackSelection = "l;ylfu"
  h.pasteboard.clearContents()
  h.pasteboard.setString("ordinary text", forType: .string)
  #expect(await controller.performSelectionFallback(.layout, settings: .init()) == .replaced)
  #expect(h.fallbackSelection == "สวัสดี")
  #expect(h.pasteboard.copiedString() == "ordinary text")
}

@Test @MainActor func aMarkOnAnyClipboardItemProtectsIt() {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  func write(_ marks: String?...) {
    board.clearContents()
    #expect(
      board.writeObjects(
        marks.map { mark in
          let item = NSPasteboardItem()
          item.setString("synthetic", forType: .string)
          if let mark { item.setData(Data(), forType: .init(mark)) }
          return item
        }))
  }
  #expect(!board.holdsProtectedCopy)
  write(nil)
  #expect(!board.holdsProtectedCopy)
  // Text that an app made without Copy, such as a generated link, is not a secret.
  write("org.nspasteboard.AutoGeneratedType")
  #expect(!board.holdsProtectedCopy)
  write(nil, "org.nspasteboard.ConcealedType")
  #expect(board.holdsProtectedCopy)
  write("org.nspasteboard.TransientType")
  #expect(board.holdsProtectedCopy)
  // Declared without contents, as some password managers do.
  board.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil)
  board.setString("synthetic", forType: .string)
  #expect(board.holdsProtectedCopy)
}

@Test(arguments: [
  "org.nspasteboard.ConcealedType", "com.agilebits.onepassword",
  "org.nspasteboard.TransientType", "de.petermaurer.TransientPasteboardType",
  "com.typeit4me.clipping", "Pasteboard generator type", "unknown",
]) @MainActor
func aNewProtectedOrUnreadableCopyIsNeverClaimed(mark: String) async {
  let h = CompatibilityHarness()
  let board = h.pasteboard
  board.setString("previous", forType: .string)
  h.fallbackSelection = nil
  h.onCopyAttempt = {
    board.clearContents()
    if mark != "unknown" {
      board.setString("wmp", forType: .string)
      board.setData(Data(), forType: .init(mark))
    }
  }
  let started = ContinuousClock.now
  let status = await h.controller().performSelectionFallback(.layout, settings: .init())
  if mark == "unknown" {
    #expect(started.duration(to: .now) >= .milliseconds(600))
    #expect(status == .unavailable && board.restores == 1 && board.reads == 0)
    #expect(board.string(forType: .string) == "previous")
  } else {
    #expect(status == .clipboardProtected)
    #expect(board.changeCount == 1 && board.restores == 0 && board.reads == 0)
  }
  #expect(h.pastedText.isEmpty && h.postedFlags.count == 2)
}

@Test(arguments: [false, true]) @MainActor
func copyWaitsForTheSameRevisionToPublishItsTypes(protected: Bool) async {
  let h = CompatibilityHarness()
  let board = h.pasteboard
  board.setString("note", forType: .string)
  h.fallbackSelection = nil
  var publication: Task<Void, Never>?
  h.onCopyAttempt = {
    board.clearContents()
    publication = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(20))
      #expect(board.changeCount == 1)
      board.setString("wmp", forType: .string)
      if protected { board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) }
    }
  }
  let status = await h.controller().performSelectionFallback(.layout, settings: .init())
  #expect(board.hasPublishedTypes)
  await publication?.value
  if protected {
    #expect(status == .clipboardProtected && board.holdsProtectedCopy)
    #expect(board.restores == 0 && board.reads == 0 && board.changeCount == 1)
    #expect(h.pastedText.isEmpty && board.string(forType: .string) == "wmp")
  } else {
    #expect(status == .replaced && h.pastedText == ["ไทย"])
    #expect(board.restores == 1 && board.string(forType: .string) == "note")
  }
}

@Test @MainActor func switchingAppsWhileTheTargetPublishesKeepsTheOldClipboard() async {
  let h = CompatibilityHarness()
  let board = h.pasteboard
  board.setString("note", forType: .string)
  h.fallbackSelection = nil
  var publication: Task<Void, Never>?
  h.onCopyAttempt = {
    // The target clears the board while it is in front, and only then the user leaves it.
    board.clearContents()
    h.frontmost = h.pid + 1
    publication = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(20))
      board.setString("wmp", forType: .string)
    }
  }
  let status = await h.controller().performSelectionFallback(.layout, settings: .init())
  await publication?.value
  #expect(status == .stale && h.pastedText.isEmpty)
  #expect(board.restores == 1 && board.string(forType: .string) == "note")
}
