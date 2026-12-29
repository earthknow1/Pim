import AppKit
import Testing

@testable import TypingAssistantCore

@Test(arguments: [true, false]) @MainActor
func keyboardCountTimeoutLeavesInsertionPointIntact(rejectsSelect: Bool) async throws {
  let field = TestField("wmp wmp")
  field.rejectsSelect = rejectsSelect
  let original = try #require(field.context)
  let snapshot = TextSnapshot(
    context: original, range: NSRange(location: 4, length: 3), text: "wmp")
  let pid: pid_t = 999_977
  defer { FocusedElement.clearCache(for: pid) }
  field.readCharacterCount = { [unowned field] in
    _ = FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
      FocusedElement.query(AXUIElementCreateApplication(pid)) { .cannotComplete }
    }
    field.protected = FocusedElement.isCommandCoolingDown(pid: pid)
    return nil
  }
  var keys = 0
  let result = await KeyboardReplacement.replace(
    snapshot, with: "ไทย", field: field, modifiers: { [] },
    post: { event in
      if event.type == .keyDown {
        keys += 1
        field.view.moveLeftAndModifySelection(nil)
      }
      return true
    })
  #expect(FocusedElement.isCommandCoolingDown(pid: pid))
  #expect(keys == 0)
  #expect(field.view.selectedRange() == original.selection)
  field.insert("x")
  #expect(field.view.string == "wmp wmpx")
  guard case .notStarted = result else {
    Issue.record("A timed-out read started a write")
    return
  }
}

@Test @MainActor func aRefusedDirectWriteNoLongerCountsAsSubmitted() async throws {
  let field = TestField("prefix wmp")
  field.selectText("wmp")
  let selected = try #require(field.context)
  let tracker = RestoreSelection(selected)
  tracker.step = .select(selected.selection)
  tracker.began = true
  var snapshot = TextSnapshot(context: selected, range: selected.selection, text: "wmp")
  snapshot.restoreSelection = tracker
  var began: Bool?
  _ = await KeyboardReplacement.replace(
    snapshot, with: "ไทย", field: field,
    modifiers: {
      if began == nil { began = tracker.began }
      return []
    }, post: { _ in false })
  #expect(began == false)
}

/// A slow page can take a key after the last look, while its browser still answers with the old
/// text. That key has to find the word selected, or the fix lands beside the word.
@Test @MainActor func aLateKeyStillReplacesTheSelectedWord() async {
  let (field, commands) = commandFixture("I said wmp")
  var late: [String] = []
  field.keyboardEvents = { event in
    if event.type == .keyDown { late.append(NSEvent(cgEvent: event)?.characters ?? "") }
    return true
  }
  #expect(await commands.perform(.layout, settings: .init()) == .selectionLeft)
  #expect(late.count == 1 && field.view.string == "I said wmp")
  for text in late { field.insert(text) }
  #expect(field.view.string == "I said ไทย")
  field.keyboardEvents = nil
}

/// Both writers warn while the word is still selected, and an uncertain write starts no other one.
@Test(arguments: [true, false], ["ignored", "other text", "collapsed", "silent"])
@MainActor func anUnansweredSubmissionWarnsAboutTheSelectedWord(keys: Bool, reply: String) async {
  let (field, commands) = commandFixture("I said wmp")
  var writes = 0
  func submit() {
    writes += 1
    switch reply {
    case "other text":
      field.view.string = "I said abc"
      field.view.setSelectedRange(NSRange(location: 7, length: 3))
    case "collapsed": field.view.setSelectedRange(NSRange(location: 10, length: 0))
    case "silent": field.exposesContext = false
    default: break
    }
  }
  if !keys {
    field.usesSelectedText = true
    field.axWrite = { _, _ in submit() }
  }
  field.keyboardEvents = { event in
    if event.type == .keyDown { submit() }
    return true
  }
  let isSelected = reply == "ignored" || reply == "other text"
  let status = await commands.perform(.layout, settings: .init())
  #expect(status == (isSelected ? .selectionLeft : .unverified))
  #expect(writes == 1 && !commands.hasUndo)
  #expect(field.view.selectedRange().length == (reply == "collapsed" ? 0 : 3))
  field.axWrite = nil
  field.keyboardEvents = nil
}

/// A posted Undo can be slow or ignored. The user needs a selection warning, and only the user's
/// own Right arrow may collapse the selection before the next letter.
@Test @MainActor func anIgnoredKeyboardUndoWarnsBeforeTheNextLetter() async throws {
  let (field, commands) = commandFixture("I said wmp")
  field.useKeyboardTransport()
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  try #require(field.view.string == "I said ไทย")
  var downs = 0
  field.keyboardEvents = { event in
    if event.type == .keyDown { downs += 1 }
    return true
  }
  #expect(await commands.undo() == .selectionLeft)
  #expect(!commands.hasUndo && downs == 1)
  #expect(field.view.selectedRange() == NSRange(location: 7, length: 3))
  field.view.moveRight(nil)
  field.insert("x")
  #expect(field.view.string == "I said ไทยx")
}

@Test @MainActor func keyboardFinalReadFailureRestoresOwnedTemporarySelection() async throws {
  let field = TestField("wmp wmp")
  let original = try #require(field.context)
  let snapshot = TextSnapshot(
    context: original, range: NSRange(location: 4, length: 3), text: "wmp")
  field.setSelection = { [unowned field] range in
    field.view.setSelectedRange(range)
    guard range == snapshot.range else { return }
    let reads = field.rangeReadCount
    field.canReadRange = false
    field.onContextRead = { [unowned field] in
      if field.rangeReadCount > reads { field.canReadRange = true }
    }
  }
  var keys = 0
  let result = await KeyboardReplacement.replace(
    snapshot, with: "ไทย", field: field, modifiers: { [] },
    post: { event in
      if event.type == .keyDown {
        keys += 1
        field.insert(NSEvent(cgEvent: event)!.characters!)
      }
      return true
    })
  #expect(keys == 0)
  #expect(field.view.selectedRange() == original.selection)
  field.insert("x")
  #expect(field.view.string == "wmp wmpx")
  guard case .notStarted = result else {
    Issue.record("A failed final read must stop before typing")
    return
  }
}

@Test @MainActor func keyboardSourceChecksRequireExactUTF16Sequence() async throws {
  // The initial source check rejects a canonically equal Swift string with different UTF-16 units.
  let changed = TestField("\u{212B}")
  changed.view.setSelectedRange(NSRange(location: 0, length: 1))
  let changedSource = TextSnapshot(
    context: try #require(changed.context), range: NSRange(location: 0, length: 1),
    text: "\u{00C5}")
  var writes = 0
  let rejected = await KeyboardReplacement.replace(
    changedSource, with: "ไทย", field: changed, modifiers: { [] },
    post: { event in
      if event.type == .keyDown {
        writes += 1
        changed.insert(NSEvent(cgEvent: event)!.characters!)
      }
      return true
    })
  #expect(writes == 0)
  #expect(changed.view.string == "\u{212B}")
  if case .notStarted = rejected {
  } else {
    Issue.record("A different UTF-16 source must not be written")
  }

  // The final source read rejects the same substitution after earlier checks passed.
  let field = TestField("\u{00C5}")
  field.view.setSelectedRange(NSRange(location: 0, length: 1))
  let source = TextSnapshot(
    context: try #require(field.context), range: NSRange(location: 0, length: 1),
    text: "\u{00C5}")
  var contextReads = 0
  field.afterContextRead = { [unowned field] in
    contextReads += 1
    if contextReads == 3 {
      field.view.string = "\u{212B}"
      field.view.setSelectedRange(NSRange(location: 0, length: 1))
    }
  }
  var finalWrites = 0
  let finalResult = await KeyboardReplacement.replace(
    source, with: "ไทย", field: field, modifiers: { [] },
    post: { event in
      if event.type == .keyDown {
        finalWrites += 1
        field.insert(NSEvent(cgEvent: event)!.characters!)
      }
      return true
    })
  #expect(finalWrites == 0)
  #expect(field.view.string == "\u{212B}")
  if case .notStarted = finalResult {
  } else {
    Issue.record("A changed final UTF-16 source must stop before typing")
  }
}

@Test(arguments: [true, false], [3, 7]) @MainActor
func keyboardSelectionPreservesANewerOccurrence(beforeSelection: Bool, length: Int) async throws {
  let field = TestField("wmp wmp")
  let target = NSRange(location: 4, length: 3)
  let newer = NSRange(location: 0, length: length)
  let snapshot = TextSnapshot(context: try #require(field.context), range: target, text: "wmp")
  field.setSelection = { [unowned field] range in
    field.view.setSelectedRange(!beforeSelection && range == target ? newer : range)
  }
  field.useKeyboardTransport()
  let result = await KeyboardReplacement.replace(
    snapshot, with: "ไทย", field: field, modifiers: { [] },
    eventSource: {
      if beforeSelection { field.view.setSelectedRange(newer) }
      return CGEventSource(stateID: .privateState)
    }, post: try #require(field.keyboardEvents))
  #expect(field.view.string == "wmp wmp")
  #expect(field.view.selectedRange() == newer)
  guard case .notStarted = result else {
    Issue.record("The stale target was selected")
    return
  }
}

@Test(arguments: [true, false]) @MainActor
func keyboardRefusesDriftBeforePosting(firstChunk: Bool) async throws {
  let field = TestField("wmp wmp")
  field.view.setSelectedRange(NSRange(location: 4, length: 3))
  let context = try #require(field.context)
  let snapshot = TextSnapshot(context: context, range: context.selection, text: "wmp")
  var writes = 0
  let result = await KeyboardReplacement.replace(
    snapshot, with: "1234567890123456X", field: field, forDictation: true, modifiers: { [] },
    mayBegin: { _ in
      if writes == (firstChunk ? 0 : 1) {
        field.afterContextRead = { [unowned field] in
          field.afterContextRead = {}
          field.selectText("wmp")
        }
      }
      return true
    },
    post: { event in
      if event.type == .keyDown {
        writes += 1
        field.insert(NSEvent(cgEvent: event)!.characters!)
      }
      return true
    })
  #expect(writes == (firstChunk ? 0 : 1))
  #expect(field.view.string == (firstChunk ? "wmp wmp" : "wmp 1234567890123456"))
  #expect(field.view.selectedRange() == NSRange(location: 0, length: 3))
  switch (firstChunk, result) {
  case (true, .notStarted), (false, .unverified): break
  default: Issue.record("Only the first submitted chunk can leave a pending write")
  }
}

@Test @MainActor func keyboardRejectsContradictoryCount() async throws {
  let field = TestField("abcde")
  field.selectText("abcde")
  field.readCharacterCount = { 3 }
  let context = try #require(field.context)
  let snapshot = TextSnapshot(context: context, range: context.selection, text: "abcde")
  var writes = 0
  let result = await KeyboardReplacement.replace(
    snapshot, with: "1234567890123456X", field: field, modifiers: { [] },
    post: { event in
      if event.type == .keyDown {
        writes += 1
        if writes == 1 { field.view.setSelectedRange(NSRange(location: 0, length: 3)) }
        field.insert(NSEvent(cgEvent: event)!.characters!)
      }
      return true
    })
  #expect(writes == 0)
  #expect(field.view.string == "abcde")
  guard case .sourceChanged = result else {
    Issue.record("The count excludes the source")
    return
  }
}

@Test @MainActor func keyboardCanWriteWithoutCount() async {
  let (field, commands) = commandFixture("prefix wmp")
  field.readCharacterCount = { nil }
  field.useKeyboardTransport()
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix ไทย")
}

@Test @MainActor
func keyboardReplacementRechecksSelectionAfterFinalValidationForUndo() async throws {
  let field = TestField("wmp end")
  let context = try #require(field.context)
  let source = TextSnapshot(context: context, range: NSRange(location: 0, length: 3), text: "wmp")
  let result = await KeyboardReplacement.replace(
    source, with: "ไทย", caret: .bestEffort(context.selection), field: field, modifiers: { [] },
    eventSource: {
      field.origin = UUID()
      return CGEventSource(stateID: .privateState)
    },
    post: { _ in
      Issue.record("A caret walk must not send keys to the newly focused field")
      return false
    })
  #expect(field.view.selectedRange() == context.selection)
  guard case .notStarted = result else {
    Issue.record("Undo must leave the other field alone")
    return
  }
}

@Test @MainActor func keyboardReplacementRechecksSelectionAfterFinalValidation() async throws {
  let field = TestField("wmp wmp")
  field.selectText("wmp")
  let context = try #require(field.context)
  let source = TextSnapshot(context: context, range: context.selection, text: "wmp")
  let newer = NSRange(location: 4, length: 3)
  let result = await KeyboardReplacement.replace(
    source, with: "ไทย", field: field, modifiers: { [] },
    mayBegin: { _ in
      field.view.setSelectedRange(newer)
      return true
    },
    post: { event in
      if event.type == .keyDown { field.insert("ไทย") }
      return true
    })
  #expect(field.view.string == "wmp wmp")
  #expect(field.view.selectedRange() == newer)
  guard case .notStarted = result else {
    Issue.record("The second occurrence must not receive the first occurrence's edit")
    return
  }
}

@Test @MainActor func keyboardReplacementRejectsPartialDeletionBeforeContinuing() async throws {
  let field = TestField("abcde")
  field.selectText("abcde")
  let context = try #require(field.context)
  let source = TextSnapshot(context: context, range: context.selection, text: "abcde")
  var writes = 0
  let result = await KeyboardReplacement.replace(
    source, with: "1234567890123456X", field: field, modifiers: { [] },
    post: { event in
      if event.type == .keyDown {
        writes += 1
        if writes == 1 { field.view.setSelectedRange(NSRange(location: 0, length: 3)) }
        field.insert(NSEvent(cgEvent: event)!.characters!)
      }
      return true
    })
  #expect(writes == 1)
  #expect(field.view.string == "1234567890123456de")
  guard case .unverified = result else {
    Issue.record("The editor retained part of the source despite matching text and caret")
    return
  }
}

@Test @MainActor func keyboardReplacementConvertsRunAndSelectionAndRestoresOriginal() async {
  let field = TestField("prefix ")
  field.view.isAutomaticQuoteSubstitutionEnabled = false
  field.keyboardEvents = { event in
    guard event.type == .keyDown else { return true }
    if event.getIntegerValueField(.keyboardEventKeycode) == 123 {
      field.view.moveLeftAndModifySelection(nil)
    } else {
      let text = NSEvent(cgEvent: event)!.characters!
      // A Unicode event must not split surrogate pairs or contain a control-only command.
      #expect(!text.contains("\u{FFFD}"))
      #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text == " ")
      field.insert(text)
    }
    return true
  }
  let commands = CommandController(field: field)
  for text in ["l", ";", "y", "l", "f", "u"] {
    commands.typed(text, layout: .english)
    field.insert(text)
  }
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix สวัสดี")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix l;ylfu")
  for (source, expected) in [
    ("l;ylfu\n\nl;ylfu\t👩🏽‍💻", "สวัสดี\n\nสวัสดี\t👩🏽‍💻"),
    ("l;ylfu\r\nl;ylfu", "สวัสดี\r\nสวัสดี"),
    ("l;ylfu\n- l;ylfu\n- l;ylfu", "สวัสดี\n- สวัสดี\n- สวัสดี"),
    ("ik8kl,,9b 1,250.50 [km", "ราคาสมมติ 1,250.50 บาท"),
    ("l;ylfu 12 09:30", "สวัสดี 12 09:30"),
  ] {
    commands.invalidate()
    field.view.string = "ก่อน " + source + " หลัง"
    field.selectText(source)
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    #expect(field.view.string == "ก่อน " + expected + " หลัง")
    #expect(await commands.undo() == .undone)
    #expect(field.view.string == "ก่อน " + source + " หลัง")
  }

  field.view.string = "prefix this are wrong suffix"
  field.view.setSelectedRange(NSRange(location: 7, length: 14))
  let ai = CommandController(field: field) { _, selection, _ in
    #expect(selection == "this are wrong")
    return "This is correct. 👩🏽‍💻"
  }
  #expect(
    await ai.perform(.translation, settings: .init())
      == .replaced)
  #expect(field.view.string == "prefix This is correct. 👩🏽‍💻 suffix")
  #expect(await ai.undo() == .undone)
  #expect(field.view.string == "prefix this are wrong suffix")
}

@Test(arguments: ["ตัวอย่าง", "ทดสอบ"]) @MainActor
func keyboardReplacementConvertsCombiningVowelTail(prefix: String) async {
  for automatic in [false, true] {
    let field = TestField(automatic ? "" : prefix + "ืนไ")
    field.useKeyboardTransport()
    let commands = CommandController(field: field)
    if automatic {
      commands.typed(prefix + "ืนไ ", layout: .thai)
      field.insert(prefix + "ืนไ ")
      #expect(commands.detect(.auto)?.converted == "now ")
      #expect(await commands.acceptDetection() == .replaced)
    } else {
      #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    }
    let space = automatic ? " " : ""
    #expect(field.view.string == prefix + "now" + space)
    #expect(await commands.undo() == .undone)
    #expect(field.view.string == prefix + "ืนไ" + space)
  }
}

@Test @MainActor func keyboardReplacementSelectsTheWholeClusterBeforeTyping() async {
  let prefix = "ทดสอบ\nอีก "
  let original = prefix + "ืนกำ"
  let field = TestField(original)
  var firstSelection: NSRange?
  field.setSelection = { [weak field] range in
    if firstSelection == nil { firstSelection = range }
    field?.view.setSelectedRange(range)
  }
  field.keyboardEvents = { [weak field] event in
    guard event.type == .keyDown else { return true }
    guard let field, let text = NSEvent(cgEvent: event)?.characters else { return false }
    field.view.insertText(text, replacementRange: field.view.selectedRange())
    return true
  }
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(firstSelection == NSRange(location: prefix.utf16.count - 1, length: 5))
  #expect(field.view.string == prefix + "node")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == original)
}

@Test @MainActor func keyboardReplacementRejectsWrongSelectionAndStopsOnFocusChange() async {
  let (field, commands) = commandFixture("prefix ")
  field.insert("l;ylfu")
  // This editor accepts events but does not move its Selection.
  field.rejectsSelect = true
  field.keyboardEvents = { _ in true }
  // Nothing was typed, so this is a failed command, not an unverified write.
  #expect(await commands.perform(.layout, settings: .init()) == .failed)
  #expect(field.view.string == "prefix l;ylfu")
  #expect(await commands.undo() == .noUndo)

  field.view.setSelectedRange(NSRange(location: 7, length: 6))
  field.keyboardEvents = { event in
    if event.type == .keyDown {
      // Focus changes while the first event is in flight.
      field.origin = UUID()
      field.view.string = "new field"
      commands.invalidate()
    }
    return true
  }
  #expect(await commands.perform(.layout, settings: .init()) == .stale)
  #expect(field.view.string == "new field")
  #expect(await commands.undo() == .noUndo)
}

/// How the field answers the arrow keys that move the Insertion point before Undo types.
private enum ArrowBehaviour { case acceptsSelection, arrows, stuck, overshoots }

@Test(arguments: [
  (ArrowBehaviour.acceptsSelection, true), (.arrows, true), (.arrows, false), (.stuck, true),
  (.overshoots, true), (.overshoots, false),
]) @MainActor
private func keyboardUndoMovesTheInsertionPointToTheResultBeforeTyping(
  behaviour: ArrowBehaviour, caretAfterResult: Bool
) async {
  let field = TestField("ก่อน wmp")
  field.rejectsSelect = behaviour != .acceptsSelection
  var arrows: [Int64] = []
  var typedAfterArrows = 0
  field.keyboardEvents = { event in
    guard event.type == .keyDown else { return true }
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    let shift = event.flags.contains(.maskShift)
    switch (code, shift) {
    case (123, true): field.view.moveLeftAndModifySelection(nil)
    case (123, false), (124, false):
      arrows.append(code)
      if behaviour == .stuck { return true }
      let steps = behaviour == .overshoots ? 2 : 1
      for _ in 0..<steps {
        if code == 123 { field.view.moveLeft(nil) } else { field.view.moveRight(nil) }
      }
    default:
      if !arrows.isEmpty { typedAfterArrows += 1 }
      field.insert(NSEvent(cgEvent: event)!.characters!)
    }
    return true
  }
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  commands.typed(" ab", layout: .english)
  field.insert(" ab")
  // The result is `ไทย` at 5..<8; the Insertion point sits after ` ab` or before the result.
  field.view.setSelectedRange(NSRange(location: caretAfterResult ? 11 : 3, length: 0))
  let status = await commands.undo()
  switch behaviour {
  case .acceptsSelection:
    #expect(status == .undone && arrows.isEmpty)
    #expect(field.view.string == "ก่อน wmp ab")
    #expect(field.view.selectedRange() == NSRange(location: caretAfterResult ? 11 : 3, length: 0))
    if caretAfterResult {
      field.insert("x")
      #expect(field.view.string == "ก่อน wmp abx")
    }
  case .arrows:
    #expect(status == .undone)
    #expect(!arrows.isEmpty && arrows.allSatisfy { $0 == (caretAfterResult ? 123 : 124) })
    #expect(field.view.string == "ก่อน wmp ab")
    // This transport leaves the Insertion point after the restored text.
    #expect(field.view.selectedRange() == NSRange(location: 8, length: 0))
  case .stuck, .overshoots:
    // Nothing was typed: the command failed, the text stays and the Undo record is still true.
    #expect(status == .failed)
    #expect(typedAfterArrows == 0)
    #expect(field.view.string == "ก่อน ไทย ab")
    field.rejectsSelect = false
    #expect(await commands.undo() == .undone)
    #expect(field.view.string == "ก่อน wmp ab")
  }
}

@Test @MainActor func keyboardUndoStopsIfTheCaretRequestSawAnotherSelection() async throws {
  let field = TestField("wmp abc")
  let original = try #require(field.context)
  let source = TextSnapshot(context: original, range: NSRange(location: 0, length: 3), text: "wmp")
  field.rejectsSelect = true
  var interrupted = false
  field.beforeSelect = { [unowned field] range in
    guard range == source.range.endCaret else { return }
    interrupted = true
    field.view.string = "wmp wmp"
    field.selectText("wmp")
    field.afterContextRead = { [unowned field] in
      field.afterContextRead = {}
      field.view.setSelectedRange(original.selection)
    }
  }
  var downs = 0
  let result = await KeyboardReplacement.replace(
    source, with: "ไทย", caret: .bestEffort(original.selection), field: field, modifiers: { [] },
    post: { event in
      guard event.type == .keyDown else { return true }
      downs += 1
      if event.getIntegerValueField(.keyboardEventKeycode) == 123 {
        if event.flags.contains(.maskShift) {
          field.view.moveLeftAndModifySelection(nil)
        } else {
          field.view.moveLeft(nil)
        }
      } else {
        field.insert("ไทย")
      }
      return true
    })
  #expect(interrupted && downs == 0)
  #expect(field.context == original)
  #expect(field.view.string == "wmp wmp")
  if case .notStarted = result { return }
  Issue.record("An interrupted caret request must stop before navigation or content")
}

@Test @MainActor func keyboardUndoWalksOverClustersSelectionsAndRefusesAFarInsertionPoint() async {
  func field(_ text: String) -> TestField {
    let field = TestField(text)
    field.rejectsSelect = true
    field.keyboardEvents = { event in
      guard event.type == .keyDown else { return true }
      let shift = event.flags.contains(.maskShift)
      switch event.getIntegerValueField(.keyboardEventKeycode) {
      case 123 where shift: field.view.moveLeftAndModifySelection(nil)
      case 123: field.view.moveLeft(nil)
      case 124: field.view.moveRight(nil)
      default:
        field.insert(NSEvent(cgEvent: event)!.characters!)
      }
      return true
    }
    return field
  }
  // One arrow key crosses a whole emoji cluster: a step of many UTF-16 units is still a step.
  let emoji = field("ก่อน wmp")
  let first = CommandController(field: emoji)
  #expect(await first.perform(.layout, settings: .init()) == .replaced)
  first.typed(" 👩🏽‍💻 ต่อ", layout: .english)
  emoji.insert(" 👩🏽‍💻 ต่อ")
  #expect(await first.undo() == .undone)
  #expect(emoji.view.string == "ก่อน wmp 👩🏽‍💻 ต่อ")
  // A Selection made to look at the text collapses with one Left, then the walk continues.
  let selected = field("ก่อน wmp")
  let second = CommandController(field: selected)
  #expect(await second.perform(.layout, settings: .init()) == .replaced)
  second.typed(" ต่อท้าย", layout: .english)
  selected.insert(" ต่อท้าย")
  selected.view.setSelectedRange(NSRange(location: 9, length: 4))
  #expect(await second.undo() == .undone)
  #expect(selected.view.string == "ก่อน wmp ต่อท้าย")
  // Too far to walk: nothing is typed and the text stays.
  let far = field("wmp")
  let third = CommandController(field: far)
  #expect(await third.perform(.layout, settings: .init()) == .replaced)
  let tail = " " + String(repeating: "a", count: KeyboardReplacement.longestCaretWalk + 1)
  third.typed(tail, layout: .english)
  far.insert(tail)
  #expect(await third.undo() == .failed)
  #expect(far.view.string == "ไทย" + tail)
  // Back near the result the same record still restores.
  far.view.setSelectedRange(NSRange(location: 3, length: 0))
  #expect(await third.undo() == .undone)
  #expect(far.view.string == "wmp" + tail)
}

@Test @MainActor func keyboardReplacementBatchesWholeThaiAndEmojiClusters() throws {
  let text = String(repeating: "a", count: 12) + "ก้👩🏽‍💻\n\tสวัสดี"
  let chunks = try #require(KeyboardReplacement.unicodeChunks(text))
  #expect(chunks == [String(repeating: "a", count: 12) + "ก้", "👩🏽‍💻\n\tสวัสดี"])
  #expect(chunks.allSatisfy { $0.utf16.count <= 16 })
  #expect(chunks.flatMap { Array($0) } == Array(text))
}

@Test @MainActor func keyboardReplacementUsesVerifiedAXSelectionBeforeArrows() async {
  let field = TestField("prefix wmp")
  var keys: [Int64] = []
  field.keyboardEvents = { event in
    guard event.type == .keyDown else { return true }
    keys.append(event.getIntegerValueField(.keyboardEventKeycode))
    field.insert(NSEvent(cgEvent: event)!.characters!)
    return true
  }
  #expect(await CommandController(field: field).perform(.layout, settings: .init()) == .replaced)
  #expect(keys == [0])
  #expect(field.view.string == "prefix ไทย")
}

@Test(arguments: [
  "0123456789abcde\n\n", "0123456789abcde\n\t",
  String(repeating: "a", count: 16) + "\n", "👩🏽‍💻\n",
]) @MainActor
func keyboardChunksKeepSeparatorsWithGraphemes(text: String) throws {
  let chunks = try #require(KeyboardReplacement.unicodeChunks(text))
  #expect(chunks.joined() == text)
  #expect(
    chunks.allSatisfy { chunk in
      chunk.utf16.count <= 16 && !chunk.allSatisfy { $0.isNewline || $0 == "\t" }
    })
  // A separator in the middle never starts a chunk either.
  let more = try #require(KeyboardReplacement.unicodeChunks(text + "more"))
  #expect(more.joined() == text + "more")
  #expect(more.allSatisfy { !$0.first!.isNewline && $0.first! != "\t" })
  let cluster = "a" + String(repeating: "\u{0301}", count: 15)
  #expect(KeyboardReplacement.unicodeChunks(cluster + "\n") == nil)
  #expect(KeyboardReplacement.unicodeChunks("a" + String(repeating: "\n", count: 16) + "b") == nil)
}

@Test @MainActor func keyboardChunksRefuseInteriorSeparatorsThatCannotFitBehindTheirGrapheme() {
  let cluster = "a" + String(repeating: "\u{0301}", count: 15)
  #expect(KeyboardReplacement.unicodeChunks(cluster + "\nx") == nil)
  #expect(KeyboardReplacement.unicodeChunks(cluster + "\tx") == nil)
  #expect(KeyboardReplacement.unicodeChunks("👨‍👩‍👧‍👦\r\n\r\n\r\nx") == nil)
}

@Test @MainActor func keyboardChunksKeepExactFitsAndLeadingSeparators() {
  let exact = "👨‍👩‍👧‍👦\r\n\r\n\t"
  #expect(KeyboardReplacement.unicodeChunks("a" + exact + "x") == ["a", exact, "x"])
  let leading = "\r\n\r\n\t👨‍👩‍👧‍👦"
  #expect(KeyboardReplacement.unicodeChunks(leading + "x") == [leading, "x"])
  #expect(KeyboardReplacement.unicodeChunks(leading + "\nx") == nil)
}

@Test(arguments: [true, false]) @MainActor
func invalidatedLayoutDoesNotWriteAfterWaitingForModifiers(automatic: Bool) async throws {
  let (field, commands) = commandFixture("")
  field.useKeyboardTransport()
  let source = automatic ? "wmp " : "wmp"
  if automatic { commands.typed(source, layout: .english) }
  field.insert(source)
  if automatic { _ = try #require(commands.detect(.auto)) }
  let originalCaret = field.view.selectedRange()
  var waiting = false
  field.keyboardModifiers = {
    if waiting {
      commands.contextChanged()
      return []
    }
    waiting = true
    return .maskShift
  }
  defer { field.keyboardModifiers = { [] } }
  let status =
    automatic
    ? await commands.acceptDetection()
    : await commands.perform(.layout, settings: .init())
  #expect(status == .stale)
  #expect(field.view.string == source)
  #expect(field.view.selectedRange() == originalCaret)
  #expect(!commands.hasUndo)
}

@Test(arguments: [true, false]) @MainActor
func keyboardReplacementWaitsForAcceptedAXSelection(commit: Bool) async {
  let field = TestField("prefix wmp")
  field.setSelection = { range in
    if commit {
      Task {
        do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        field.view.setSelectedRange(range)
      }
    }
  }
  var keys: [Int64] = []
  field.keyboardEvents = { event in
    guard event.type == .keyDown else { return true }
    keys.append(event.getIntegerValueField(.keyboardEventKeycode))
    field.insert(NSEvent(cgEvent: event)!.characters!)
    return true
  }
  let status = await CommandController(field: field).perform(.layout, settings: .init())
  #expect(status == (commit ? .replaced : .failed))
  #expect(keys == (commit ? [0] : []))
  #expect(field.view.string == (commit ? "prefix ไทย" : "prefix wmp"))
}

/// Selects after Pim gave up its wait of 100 ms, however slow the Mac is. The first read behind
/// that time can still belong to the wait.
@MainActor private func selectTooLate(_ range: NSRange, in field: TestField) {
  let late = ContinuousClock.now.advanced(by: .milliseconds(150))
  var waited = false
  field.onContextRead = { [unowned field] in
    guard ContinuousClock.now >= late else { return }
    guard waited else {
      waited = true
      return
    }
    field.onContextRead = {}
    field.view.setSelectedRange(range)
  }
}

@Test(arguments: [true, false]) @MainActor
func keyboardAbortedSelectionWaitRestoresLateAXPublication(cancel: Bool) async throws {
  let field = TestField("prefix wmp")
  let original = try #require(field.context)
  let source = TextSnapshot(context: original, range: NSRange(location: 7, length: 3), text: "wmp")
  var events = 0
  let writer = Task { @MainActor in
    let result = await KeyboardReplacement.replace(
      source, with: "ไทย", field: field, modifiers: { [] },
      post: { _ in
        events += 1
        return true
      })
    if case .notStarted = result { return true }
    return false
  }
  // Every accepted setter publishes asynchronously, including any restoration.
  var publications: [Task<Void, Never>] = []
  field.setSelection = { [unowned field] range in
    if !cancel && range == source.range { return selectTooLate(range, in: field) }
    publications.append(
      Task { @MainActor in
        if cancel && range == source.range { writer.cancel() }
        try? await Task.sleep(for: .milliseconds(50))
        field.view.setSelectedRange(range)
      })
  }
  #expect(await writer.value)
  #expect(field.view.selectedRange() == original.selection)
  for publication in publications { await publication.value }
  #expect(!publications.isEmpty)
  #expect(events == 0)
  #expect(field.view.selectedRange() == original.selection)
  field.insert("x")
  #expect(field.view.string == "prefix wmpx")
}

@Test(arguments: [true, false], [true, false]) @MainActor
func keyboardOnlyRelinquishesSelectionAfterPostingContent(rejectDown: Bool, loseFocus: Bool)
  async throws
{
  let field = TestField("prefix wmp")
  let original = try #require(field.context)
  let source = TextSnapshot(context: original, range: NSRange(location: 7, length: 3), text: "wmp")
  var attempts: [CGEventType] = []
  let result = await KeyboardReplacement.replace(
    source, with: "ไทย", field: field, modifiers: { [] },
    post: { event in
      attempts.append(event.type)
      // A submitted key-down may not have appeared in AX when key-up is refused.
      if event.type == .keyDown && !rejectDown { return true }
      if loseFocus { field.origin = UUID() }
      return false
    })
  #expect(attempts == (rejectDown ? [.keyDown] : [.keyDown, .keyUp]))
  let expected = rejectDown && !loseFocus ? original.selection : source.range
  #expect(field.view.selectedRange() == expected)
  switch (rejectDown, result) {
  case (true, .notStarted), (false, .unverified): break
  default: Issue.record("Only an accepted content event can leave a pending write")
  }
}

private enum SelectionInterruption: CaseIterable {
  case selection, source, length, origin, protected
}

@Test(arguments: SelectionInterruption.allCases) @MainActor
private func keyboardCancelledSelectionStopsOnDrift(_ change: SelectionInterruption) async throws {
  let field = TestField("prefix wmp")
  let source = TextSnapshot(
    context: try #require(field.context), range: NSRange(location: 7, length: 3), text: "wmp")
  let newer = NSRange(location: 0, length: 6)
  var requests: [NSRange] = []
  field.setSelection = { [unowned field] range in
    requests.append(range)
    guard range == source.range else { return }
    withUnsafeCurrentTask { $0?.cancel() }
    field.onContextRead = { [unowned field] in
      field.onContextRead = {}
      switch change {
      case .selection: break
      case .source: field.view.string = "prefix abc"
      case .length: field.insert("!")
      case .origin: field.origin = UUID()
      case .protected: field.protected = true
      }
      field.view.setSelectedRange(change == .selection ? newer : source.range)
    }
  }
  let writer = Task { @MainActor in
    let result = await KeyboardReplacement.replace(
      source, with: "ไทย", field: field, modifiers: { [] },
      post: { _ in
        Issue.record("The cancelled writer must not post keys")
        return false
      })
    if case .notStarted = result { return true }
    return false
  }
  #expect(await writer.value)
  #expect(requests == [source.range])
  #expect(field.view.selectedRange() == (change == .selection ? newer : source.range))
}

@Test @MainActor func keyboardUndoAcceptsAnExpandedCombiningMarkSelectionFromAMovedCaret() async {
  let (field, commands) = commandFixture("กy[")
  field.view.setSelectedRange(NSRange(location: 1, length: 2))
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "กับ")

  field.view.setSelectedRange(NSRange(location: 0, length: 0))
  field.setSelection = { [unowned field] range in
    // The AX setter publishes the whole cluster even though Undo requests only its suffix.
    field.view.setSelectedRange(
      range == NSRange(location: 1, length: 2) ? NSRange(location: 0, length: 3) : range)
  }
  field.keyboardEvents = { [unowned field] event in
    if event.type == .keyDown {
      field.insert(NSEvent(cgEvent: event)!.characters!)
    }
    return true
  }
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "กy[")
}

@Test(arguments: [true, false]) @MainActor
func keyboardReplacementRestoresSelectionWhenExpansionCannotBeUsed(expandsRight: Bool)
  async throws
{
  let field = TestField("กัx")
  let original = NSRange(location: 2, length: 0)
  let source = NSRange(location: 1, length: 1)
  field.view.setSelectedRange(original)
  field.setSelection = { [unowned field] range in
    let cluster = NSRange(location: 0, length: 2)
    if expandsRight && (range == source || range == cluster) {
      field.view.setSelectedRange(NSRange(location: 0, length: 3))
      return
    }
    field.view.setSelectedRange(
      range == source ? cluster : range)
  }
  let snapshot = TextSnapshot(context: try #require(field.context), range: source, text: "ั")
  // The leading cluster fits on its own, but exceeds 16 units after reinserting the base.
  let oversizedWithPrefix = String(repeating: "\u{0301}", count: 16) + "x"
  let result = await KeyboardReplacement.replace(
    snapshot, with: expandsRight ? "y" : oversizedWithPrefix, field: field, modifiers: { [] },
    post: { _ in
      Issue.record("The keyboard must stay idle when the expanded range cannot be replaced")
      return false
    })
  guard case .notStarted = result else {
    Issue.record("The replacement should stop before typing")
    return
  }
  #expect(field.view.selectedRange() == original)
  #expect(field.view.string == "กัx")
}

@Test @MainActor func keyboardReplacementReadsSelectionAtTheDeadline() async {
  let field = TestField("prefix wmp")
  field.setSelection = { [unowned field] range in
    let settledAt = ContinuousClock.now.advanced(by: .milliseconds(100))
    field.onContextRead = { [unowned field] in
      if ContinuousClock.now >= settledAt {
        field.view.setSelectedRange(range)
        field.onContextRead = {}
      }
    }
  }
  field.keyboardEvents = { [unowned field] event in
    if event.type == .keyDown {
      field.insert(NSEvent(cgEvent: event)!.characters!)
    }
    return true
  }
  #expect(await CommandController(field: field).perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix ไทย")
}

@Test @MainActor func dictationRevisesAndRemovesOnlyVerifiedTextInLaterParagraphs() async throws {
  let prefix = "บรรทัดแรก\n\nสอง "
  let field = TestField(prefix)
  func replace(_ source: TextSnapshot, with text: String) async throws -> TextSnapshot {
    let result = await KeyboardReplacement.replace(
      source, with: text, field: field, forDictation: true, modifiers: { [] },
      eventSource: { CGEventSource(stateID: .combinedSessionState) },
      post: { event in
        if event.type == .keyDown {
          if event.getIntegerValueField(.keyboardEventKeycode) == 51 {
            #expect(field.view.selectedRange().length > 0)
            field.view.deleteBackward(nil)
          } else {
            field.insert(NSEvent(cgEvent: event)!.characters!)
          }
        }
        return true
      })
    guard case .written(let written) = result else {
      Issue.record("Expected a verified edit")
      throw CocoaError(.fileWriteUnknown)
    }
    return written
  }
  let caret = try #require(field.context)
  let initial = TextSnapshot(context: caret, range: caret.selection, text: "")
  let first = try await replace(initial, with: "ไทยมากกว่า 16 ตัวอักษร")
  #expect(field.view.string == prefix + "ไทยมากกว่า 16 ตัวอักษร")
  let revision = try await replace(first, with: "ไทย")
  #expect(field.view.string == prefix + "ไทย")
  _ = try await replace(revision, with: "")
  #expect(field.view.string == prefix)
}

@Test(arguments: [false, true]) @MainActor
func keyboardPreparationDoesNotCommitAWrite(revoke: Bool) async throws {
  let field = TestField("before wmp")
  let context = try #require(field.context)
  let range = NSRange(location: 7, length: 3)
  let source = TextSnapshot(context: context, range: range, text: "wmp")
  var current = true
  var admissions: [NSRange] = []
  var writes = 0
  field.beforeSelect = { _ in
    if revoke { current = false }
  }
  var selections: [NSRange] = []
  field.setSelection = { [unowned field] requested in
    selections.append(requested)
    field.view.setSelectedRange(requested)
  }
  let result = await KeyboardReplacement.replace(
    source, with: "ไทย", field: field, evidence: .init(commandIsCurrent: { current }),
    modifiers: { [] },
    mayBegin: { _ in
      admissions.append(field.view.selectedRange())
      return current
    },
    post: { event in
      if event.type == .keyDown {
        writes += 1
        field.insert(NSEvent(cgEvent: event)!.characters!)
      }
      return true
    })
  #expect(selections == (revoke ? [] : [range]))
  #expect(admissions == (revoke ? [] : [range]))
  #expect(writes == (revoke ? 0 : 1))
  switch (revoke, result) {
  case (true, .notStarted), (false, .written): break
  default: Issue.record("Unexpected result after selection preparation")
  }
  field.insert("x")
  #expect(field.view.string == (revoke ? "before wmpx" : "before ไทยx"))
}

private enum VoiceRevision: CaseIterable {
  case released, selecting, selected, finalCount, stable, lostReadback
}

@Test(arguments: VoiceRevision.allCases) @MainActor
private func keyboardChecksVoiceRevisionBeforeSelectingAndTyping(_ change: VoiceRevision)
  async throws
{
  let prefix = "บรรทัดแรก\n\nสอง "
  let field = TestField(prefix + "draft")
  let original = try #require(field.context)
  let range = NSRange(location: prefix.utf16.count, length: 5)
  let source = TextSnapshot(context: original, range: range, text: "draft")
  var current = true
  var polls = 0
  var selectedCounts = 0
  var requests: [NSRange] = []
  var writes = 0
  field.readCharacterCount = { [unowned field] in
    if field.view.selectedRange() == range {
      selectedCounts += 1
      if change == .finalCount && selectedCounts == 2 { current = false }
    }
    return field.view.string.utf16.count
  }
  field.beforeSelect = { [unowned field] requested in
    if change == .selecting && requested == range {
      field.afterContextRead = { current = false }
    }
  }
  field.setSelection = { [unowned field] requested in
    requests.append(requested)
    if change == .selected { current = false }
    Task { @MainActor in field.view.setSelectedRange(requested) }
  }
  let result = await KeyboardReplacement.replace(
    source, with: "ไทย", field: field, forDictation: true,
    modifiers: {
      polls += 1
      if polls == 1 { return .maskAlternate }
      if change == .released { current = false }
      return []
    }, mayBegin: { _ in current },
    post: { event in
      if event.type == .keyDown {
        writes += 1
        field.insert(NSEvent(cgEvent: event)!.characters!)
        if change == .lostReadback { field.protected = true }
      }
      return true
    })
  let submitted = change == .stable || change == .lostReadback
  #expect(!Task.isCancelled && polls == 2 && current == submitted)
  switch change {
  case .released, .selecting: #expect(requests.isEmpty)
  case .selected, .finalCount: #expect(requests == [range, original.selection])
  case .stable, .lostReadback: #expect(requests == [range])
  }
  switch (change, result) {
  case (.stable, .written(let verified)):
    #expect(verified.text == "ไทย" && verified.context == field.context)
  case (.lostReadback, .unverified): break
  case (_, .notStarted) where !submitted: break
  default: Issue.record("Unexpected result for a Voice revision")
  }
  #expect(writes == (submitted ? 1 : 0))
  field.insert("x")
  #expect(field.view.string == prefix + (submitted ? "ไทยx" : "draftx"))
}

@Test @MainActor func dictationWaitsForAHeldVoiceModifierAndRechecksCancellation() async throws {
  let field = TestField("ก่อน\n")
  let context = try #require(field.context)
  let caret = TextSnapshot(context: context, range: context.selection, text: "")
  let release = ContinuousClock.now.advanced(by: .milliseconds(1_100))
  let result = await KeyboardReplacement.replace(
    caret, with: "หลัง", field: field, forDictation: true,
    modifiers: { ContinuousClock.now < release ? .maskAlternate : [] },
    eventSource: { CGEventSource(stateID: .combinedSessionState) },
    post: { event in
      #expect(ContinuousClock.now >= release)
      if event.type == .keyDown { field.insert(NSEvent(cgEvent: event)!.characters!) }
      return true
    })
  guard case .written(let updated) = result else {
    Issue.record("Voice stopped before Option was released")
    return
  }
  let cancelled = await KeyboardReplacement.replace(
    updated, with: "late", field: field, forDictation: true,
    modifiers: { .maskControl }, mayBegin: { _ in false },
    post: { _ in
      Issue.record("Typed after Escape")
      return false
    })
  guard case .notStarted = cancelled else {
    Issue.record("Expected cancellation")
    return
  }
  #expect(field.view.string == "ก่อน\nหลัง")
}

private enum AXSelectionAbort: CaseIterable {
  case layout
  case lateExpansion, cancelledExpansion, lateUndoCluster, failedRead, invalidated
}

@Test(arguments: AXSelectionAbort.allCases) @MainActor
private func keyboardAwaitsRestorationOfAbortedAXSelection(_ reason: AXSelectionAbort) async throws
{
  if reason == .layout {
    let (field, commands) = commandFixture("ทดสอบืนไx")
    let caret = NSRange(location: "ทดสอบืนไ".utf16.count, length: 0)
    field.view.setSelectedRange(caret)
    var publications: [Task<Void, Never>] = []
    var requests: [NSRange] = []
    field.setSelection = { [unowned field] range in
      requests.append(range)
      publications.append(
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(150))
          let expanded = NSRange(location: range.location, length: range.length + 1)
          field.view.setSelectedRange(range == caret ? caret : expanded)
        })
    }
    field.useKeyboardTransport()
    let status = await commands.perform(.layout, settings: .init())
    #expect(status == .failed)
    #expect(field.view.selectedRange() == caret)
    for publication in publications { await publication.value }
    #expect(requests == [NSRange(location: caret.location - 4, length: 4), caret])
    field.insert("z")
    #expect(field.view.string == "ทดสอบืนไzx")
    return
  }
  let moved = reason == .lateUndoCluster
  let expanded = moved || reason == .lateExpansion || reason == .cancelledExpansion
  let field = TestField(expanded ? "กัx" : "prefix wmp")
  if expanded { field.view.setSelectedRange(NSRange(location: moved ? 0 : 2, length: 0)) }
  let original = try #require(field.context)
  let source = TextSnapshot(
    context: original,
    range: expanded ? NSRange(location: 1, length: 1) : NSRange(location: 7, length: 3),
    text: expanded ? "ั" : "wmp")
  var publications: [Task<Void, Never>] = []
  var requests: [NSRange] = []
  field.setSelection = { [unowned field] range in
    requests.append(range)
    let selecting = range != original.selection
    // Fail the source read, not the recovery read if the AX publication misses its deadline.
    // Restoration remains asynchronous so the writer must still wait for the caret.
    if selecting && reason == .failedRead {
      field.view.setSelectedRange(range)
      let reads = field.rangeReadCount
      field.canReadRange = false
      field.onContextRead = { [unowned field] in
        if field.rangeReadCount > reads { field.canReadRange = true }
      }
      return
    }
    if selecting && reason == .cancelledExpansion { withUnsafeCurrentTask { $0?.cancel() } }
    if expanded && selecting {
      return selectTooLate(NSRange(location: 0, length: moved ? 2 : 3), in: field)
    }
    publications.append(
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(50))
        field.view.setSelectedRange(range)
      })
  }
  let writer = Task { @MainActor in
    let result = await KeyboardReplacement.replace(
      source, with: "y", caret: moved ? .bestEffort(original.selection) : .endOfResult,
      field: field, modifiers: { [] }, mayBegin: { _ in reason != .invalidated },
      post: { _ in
        Issue.record("An aborted selection must not reach the content transport")
        return false
      })
    if case .notStarted = result { return true }
    return false
  }
  #expect(await writer.value)
  #expect(field.view.selectedRange() == original.selection)
  for publication in publications { await publication.value }
  let target = expanded && !moved ? NSRange(location: 0, length: 2) : source.range
  #expect(requests == [target, original.selection])
  field.insert("x")
  #expect(field.view.string == (expanded ? (moved ? "xกัx" : "กัxx") : "prefix wmpx"))
}

private enum ArrowAbort: CaseIterable {
  case refusedContent, invalidated, refusedSecondDown, refusedFirstUp, cancelledInFlight
  case stuckSecondStep
}

@Test(arguments: ArrowAbort.allCases) @MainActor
private func keyboardRecoversAnAbortedArrowSelection(_ reason: ArrowAbort) async throws {
  let (field, commands) = commandFixture("prefix wmp")
  field.rejectsSelect = true
  let original = try #require(field.context)
  var steps = 0
  var content = 0
  var collapses = 0
  var pending: Task<Void, Never>?
  field.keyboardEvents = { [unowned field, unowned commands] event in
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    if event.type == .keyUp { return !(code == 123 && reason == .refusedFirstUp) }
    switch code {
    case 123:
      #expect(event.flags.contains(.maskShift))
      if steps == 1 && reason == .refusedSecondDown { return false }
      if steps == 1 && reason == .stuckSecondStep { return true }
      steps += 1
      if reason == .cancelledInFlight || reason == .refusedFirstUp {
        if reason == .cancelledInFlight { withUnsafeCurrentTask { $0?.cancel() } }
        pending = Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(20))
          field.view.moveLeftAndModifySelection(nil)
        }
      } else {
        field.view.moveLeftAndModifySelection(nil)
        if steps == 3 && reason == .invalidated { commands.contextChanged() }
      }
    case 124:
      #expect(event.flags.isEmpty)
      collapses += 1
      pending = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(20))
        field.view.moveRight(nil)
      }
    default:
      #expect(code == 0)
      content += 1
      return false
    }
    return true
  }
  let writer = Task { @MainActor in await commands.perform(.layout, settings: .init()) }
  let status = await writer.value
  #expect(status == (reason == .cancelledInFlight || reason == .invalidated ? .stale : .failed))
  #expect(field.view.selectedRange() == original.selection)
  await pending?.value
  #expect(steps == (reason == .invalidated || reason == .refusedContent ? 3 : 1))
  #expect(content == (reason == .refusedContent ? 1 : 0))
  #expect(collapses == 1)
  #expect(!commands.hasUndo)
  field.insert("x")
  #expect(field.view.string == "prefix wmpx")
}

@Test(arguments: SelectionInterruption.allCases, [true, false]) @MainActor
private func keyboardArrowAbortPreservesDrift(_ change: SelectionInterruption, rejectDown: Bool)
  async throws
{
  let field = TestField("prefix wmp")
  field.rejectsSelect = true
  let source = TextSnapshot(
    context: try #require(field.context), range: NSRange(location: 7, length: 3), text: "wmp")
  let newer = NSRange(location: 0, length: 6)
  let result = await KeyboardReplacement.replace(
    source, with: "ไทย", field: field, modifiers: { [] },
    post: { event in
      let code = event.getIntegerValueField(.keyboardEventKeycode)
      guard code != 123 else {
        if event.type == .keyDown { field.view.moveLeftAndModifySelection(nil) }
        return true
      }
      #expect(code == 0)
      if !rejectDown && event.type == .keyDown { return true }
      switch change {
      case .selection: field.view.setSelectedRange(newer)
      case .source:
        field.view.string = "prefix abc"
        field.view.setSelectedRange(source.range)
      case .length:
        field.view.string = "prefix wmp!"
        field.view.setSelectedRange(source.range)
      case .origin: field.origin = UUID()
      case .protected: field.protected = true
      }
      return false
    })
  #expect(field.view.selectedRange() == (change == .selection ? newer : source.range))
  switch (rejectDown, result) {
  case (true, .notStarted), (false, .unverified): break
  default: Issue.record("Only a posted key-down can leave content pending")
  }
}

@Test(arguments: [true, false]) @MainActor
func keyboardLeadingMarkDoesNotClaimChangedTextOrUnrelatedSelection(changedText: Bool)
  async throws
{
  let field = TestField("กัxyz")
  field.view.setSelectedRange(NSRange(location: 2, length: 0))
  let source = TextSnapshot(
    context: try #require(field.context), range: NSRange(location: 1, length: 1), text: "ั")
  let newer = NSRange(location: 0, length: changedText ? 3 : 5)
  var requests = 0
  field.setSelection = { [unowned field] range in
    requests += 1
    if requests == 1 {
      if changedText { field.view.string = "ขัxyz" }
      field.view.setSelectedRange(newer)
    } else {
      field.view.setSelectedRange(range)
    }
  }
  let result = await KeyboardReplacement.replace(
    source, with: "y", field: field, modifiers: { [] },
    post: { _ in
      Issue.record("A changed selection must stop the writer")
      return false
    })
  #expect(requests == 1)
  #expect(field.view.selectedRange() == newer)
  guard case .notStarted = result else {
    Issue.record("A changed selection must not authorize text submission")
    return
  }
}

@Test(arguments: [true, false], [1, 2]) @MainActor
func keyboardUndoSettlesAnInterruptedCaretWalk(cancel: Bool, step: Int) async throws {
  let field = TestField("ก่อน wmp")
  let commands = CommandController(field: field)
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  commands.typed(" ab", layout: .english)
  field.insert(" ab")
  let entry = try #require(field.context)
  field.rejectsSelect = true
  var lefts = 0
  var pending: Task<Void, Never>?
  field.keyboardEvents = { [unowned field] event in
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    if event.type == .keyUp { return cancel || code != 123 || lefts != step }
    #expect(event.flags.isEmpty)
    if code == 123 {
      lefts += 1
      if lefts < step { field.view.moveLeft(nil) }
      if lefts == step {
        if cancel { withUnsafeCurrentTask { $0?.cancel() } }
        pending = Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(20))
          field.view.moveLeft(nil)
        }
      }
    } else if code == 124 {
      field.view.moveRight(nil)
    } else {
      Issue.record("Unexpected content event")
    }
    return true
  }
  let undo = Task { @MainActor in await commands.undo() }
  let status = await undo.value
  #expect(status != .undone)
  #expect(lefts == step)
  #expect(field.context == entry)
  await pending?.value
  #expect(field.context == entry)
  field.insert("x")
  #expect(field.view.string == "ก่อน ไทย abx")
}

@Test(arguments: SelectionInterruption.allCases) @MainActor
private func keyboardCaretRecoveryStopsAtObservableChanges(_ change: SelectionInterruption)
  async throws
{
  let field = TestField("ก่อน wmp")
  let commands = CommandController(field: field)
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  commands.typed(" ab", layout: .english)
  field.insert(" ab")
  field.rejectsSelect = true
  var keys: [Int64] = []
  field.keyboardEvents = { [unowned field] event in
    guard event.type == .keyDown else { return true }
    keys.append(event.getIntegerValueField(.keyboardEventKeycode))
    guard keys.count == 1 else { return false }
    withUnsafeCurrentTask { $0?.cancel() }
    switch change {
    case .source: field.view.string = "ก่อน abc ab"
    case .length: field.insert("!")
    case .origin: field.origin = UUID()
    case .protected: field.protected = true
    case .selection: break
    }
    field.view.setSelectedRange(
      change == .selection
        ? NSRange(location: 0, length: 3) : NSRange(location: 10, length: 0))
    return true
  }
  let undo = Task { @MainActor in await commands.undo() }
  #expect(await undo.value != .undone)
  #expect(keys == [123])
  #expect(field.view.selectedRange().location == (change == .selection ? 0 : 10))
}

private enum VoiceSubmission: CaseIterable {
  case insert, delete, laterChunk, uninterrupted
}

@Test(arguments: VoiceSubmission.allCases) @MainActor
private func keyboardRechecksVoicePermissionAtContentSubmission(_ operation: VoiceSubmission)
  async throws
{
  let field = TestField("draft")
  let context = try #require(field.context)
  let deleting = operation == .delete
  let range = deleting ? NSRange(location: 0, length: 5) : context.selection
  let snapshot = TextSnapshot(context: context, range: range, text: deleting ? "draft" : "")
  let first = "1234567890123456"
  var active = true
  var submissions = 0
  let result = await KeyboardReplacement.replace(
    snapshot, with: deleting ? "" : first + "X", field: field, forDictation: true,
    modifiers: { [] },
    mayBegin: { _ in
      if operation != .uninterrupted, submissions == (operation == .laterChunk ? 1 : 0) {
        field.afterContextRead = { active = false }
      }
      return active
    },
    post: { event in
      if event.type == .keyDown {
        submissions += 1
        if deleting {
          field.view.deleteBackward(nil)
        } else {
          field.insert(NSEvent(cgEvent: event)!.characters!)
        }
      }
      return true
    })
  #expect(active == (operation == .uninterrupted))
  switch (operation, result) {
  case (.uninterrupted, .written):
    #expect(submissions == 2 && field.view.string == "draft" + first + "X")
  case (.laterChunk, .unverified):
    #expect(submissions == 1 && field.view.string == "draft" + first)
  case (.insert, .notStarted), (.delete, .notStarted):
    #expect(submissions == 0 && field.view.string == "draft")
    #expect(field.view.selectedRange() == context.selection)
  default: Issue.record("Unexpected Voice delivery: \(submissions) key-downs, \(field.view.string)")
  }
}

@Test(arguments: VoiceSubmission.allCases) @MainActor
private func keyboardChecksCountBeforeDictationKeys(_ operation: VoiceSubmission) async throws {
  let field = TestField("draft")
  let context = try #require(field.context)
  let deleting = operation == .delete
  let range = deleting ? NSRange(location: 0, length: 5) : context.selection
  let source = TextSnapshot(context: context, range: range, text: deleting ? "draft" : "")
  let first = "1234567890123456"
  var writes = 0
  var armed = false
  let result = await KeyboardReplacement.replace(
    source, with: deleting ? "" : first + "X", field: field, forDictation: true, modifiers: { [] },
    mayBegin: { _ in
      if !armed, operation != .uninterrupted, writes == (operation == .laterChunk ? 1 : 0) {
        armed = true
        field.onContextRead = { [unowned field] in
          field.onContextRead = {}
          let selection = field.view.selectedRange()
          field.view.string += " draft"
          field.view.setSelectedRange(selection)
        }
      }
      return true
    },
    post: { event in
      if event.type == .keyDown {
        writes += 1
        if deleting {
          field.view.deleteBackward(nil)
        } else {
          field.insert(NSEvent(cgEvent: event)!.characters!)
        }
      }
      return true
    })
  #expect(armed == (operation != .uninterrupted))
  switch operation {
  case .insert, .delete:
    #expect(writes == 0)
    #expect(field.view.selectedRange() == context.selection)
    field.insert("x")
    #expect(field.view.string == "draftx draft")
    guard case .sourceChanged = result else {
      Issue.record("The field changed before the first key")
      return
    }
  case .laterChunk:
    #expect(writes == 1)
    #expect(field.view.string == "draft" + first + " draft")
    guard case .unverified = result else {
      Issue.record("The first key was already submitted")
      return
    }
  case .uninterrupted:
    #expect(writes == 2)
    #expect(field.view.string == "draft" + first + "X")
    guard case .written = result else {
      Issue.record("Expected both chunks to verify")
      return
    }
  }
}
