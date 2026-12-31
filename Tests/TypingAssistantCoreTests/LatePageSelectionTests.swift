import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

/// A busy editor accepts requests in order but still reports the old caret until it wakes.
@Test(arguments: ["", "I said ", "one\nI said ", "กุ้ง\nI said ", "🙂\nI said "]) @MainActor
func aBusyPageGetsTheCaretBehindASelectionItTakesLate(prefix: String) async {
  let h = SessionHarness(prefix + "wmp", method: .keyboard)
  defer { h.close() }
  h.session.typed("wmp", layout: .english, mode: "Manual")
  let caret = h.range
  var requests: [NSRange] = []
  h.field.setSelection = { requests.append($0) }
  await h.perform(.layout)
  #expect(h.statuses.last == CommandStatus.failed.message)
  #expect(!h.commands.hasUndo && h.keyboard == KeyboardLayout.english.rawValue)
  #expect(requests == [NSRange(location: prefix.utf16.count, length: 3), caret])
  requests.forEach(h.field.view.setSelectedRange)
  h.field.insert("x")
  #expect(h.text == prefix + "wmpx")
  #expect(h.range == NSRange(location: caret.location + 1, length: 0))
}

/// A command without recent typing can otherwise copy and paste over its own late selection.
@Test @MainActor func aTimedOutWordNeverBecomesAClipboardSelection() async {
  let h = SessionHarness("I said wmp", method: .keyboard)
  defer { h.close() }
  h.useClipboardWithoutFocus("wmp")
  h.field.setSelection = { _ in }
  await h.perform(.layout)
  #expect(h.statuses.last == CommandStatus.failed.message)
  #expect(h.clipboard.postedFlags.isEmpty && h.pasted.isEmpty)
}

@Test(arguments: [0, 3], [false, true]) @MainActor
func aBusyPageKeepsTheNewCaretOrSelection(length: Int, duringRead: Bool) async {
  let (field, commands) = commandFixture("I said wmp")
  field.useKeyboardTransport()
  let moved = NSRange(location: 2, length: length)
  var requests: [NSRange] = []
  field.setSelection = { [unowned field] range in
    requests.append(range)
    if duringRead {
      field.afterRead = { [unowned field] _ in field.view.setSelectedRange(moved) }
    } else {
      field.view.setSelectedRange(moved)
    }
  }
  _ = await commands.perform(.layout, settings: .init())
  #expect(requests == [NSRange(location: 7, length: 3)])
  #expect(field.view.selectedRange() == moved && field.view.string == "I said wmp")
}

private enum PageChange: CaseIterable {
  case typing, click, field, keyboard, source, count, missingCount, silence
}

@Test(arguments: PageChange.allCases) @MainActor
private func aLateCaretRequiresTheSameUndisturbedWord(_ change: PageChange) async {
  let (field, commands) = commandFixture("I said wmp")
  field.useKeyboardTransport()
  let caret = field.view.selectedRange()
  var requests: [NSRange] = []
  field.setSelection = { [unowned field, unowned commands] range in
    requests.append(range)
    switch change {
    case .typing: commands.pendingTypingUnits = { 1 }
    case .click: commands.hasPendingKeyOrClick = { true }
    case .field: field.origin = UUID()
    case .keyboard: field.keyboardIsElsewhere = true
    case .source:
      field.view.string = "I said cat"
      field.view.setSelectedRange(caret)
    case .count: field.reportedCount = caret.location + 1
    case .missingCount: field.exposesCount = false
    case .silence: field.exposesContext = false
    }
  }
  _ = await commands.perform(.layout, settings: .init())
  #expect(requests == [NSRange(location: 7, length: 3)])
  #expect(field.view.string == (change == .source ? "I said cat" : "I said wmp"))
  #expect(field.view.selectedRange() == caret && !commands.hasUndo)
}

/// The accepted word can finally appear during the last context check of the caret request.
@Test @MainActor func aSelectionThatArrivesAtTheCaretRequestStillGetsCleanedUp() async {
  let (field, commands) = commandFixture("I said wmp")
  field.useKeyboardTransport()
  let word = NSRange(location: 7, length: 3)
  var requests: [NSRange] = []
  field.beforeSelect = { [unowned field] range in
    if range == word.endCaret { field.view.setSelectedRange(word) }
  }
  field.setSelection = { [unowned field] range in
    requests.append(range)
    if range == word.endCaret { field.view.setSelectedRange(range) }
  }
  _ = await commands.perform(.layout, settings: .init())
  #expect(requests == [word, word.endCaret])
  field.insert("x")
  #expect(field.view.string == "I said wmpx")
}

/// Even when the caret cannot be queued, the original selection may still take effect.
@Test(arguments: [false, true]) @MainActor
func aLatePageNeverGetsAPasteWhenTheCaretIsRefused(missingCount: Bool) async {
  let h = SessionHarness("I said wmp", method: .keyboard)
  defer { h.close() }
  h.useClipboardWithoutFocus("wmp")
  h.field.exposesCount = !missingCount
  var requests: [NSRange] = []
  h.field.setSelection = { [unowned h] range in
    requests.append(range)
    h.field.rejectsSelect = true
  }
  await h.perform(.layout)
  #expect(requests == [NSRange(location: 7, length: 3)])
  #expect(h.clipboard.postedFlags.isEmpty && h.pasted.isEmpty)
  #expect(h.text == "I said wmp" && !h.commands.hasUndo)
}
