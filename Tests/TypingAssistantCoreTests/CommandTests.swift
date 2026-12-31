import AppKit
import Testing

@testable import TypingAssistantCore

@Test @MainActor func primaryKeyKeepsTheNativeParagraphBoundary() async {
  let field = TestField("hellol;ylfu")
  field.nativeParagraphStart = 5
  let commands = CommandController(field: field) { _, _, _ in "" }
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "helloสวัสดี")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "hellol;ylfu")
}

@Test(arguments: [6, 20, 21, 511, 512, 513, 4096, 16_384, 21_730, 32_768], [false, true])
@MainActor func primaryLayoutConvertsSelectionAndSeparateUndoRestoresIt(length: Int, thai: Bool)
  async
{
  let source = String(repeating: thai ? "ส" : "l", count: length)
  let converted = String(repeating: thai ? "l" : "ส", count: length)
  let field = TestField("ก่อน 👩🏽‍💻 " + source + " หลัง")
  let keyboard = thai ? KeyboardLayout.thai : .english
  field.keyboardID = keyboard.rawValue
  let range = (field.view.string as NSString).range(of: source)
  let commands = CommandController(field: field)
  field.view.setSelectedRange(range)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ก่อน 👩🏽‍💻 " + converted + " หลัง")
  #expect(field.keyboardID == keyboard.opposite.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "ก่อน 👩🏽‍💻 " + source + " หลัง")
  #expect(field.keyboardID == keyboard.rawValue)
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func primaryKeyTogglesTheOriginalSelection() async {
  let original = "ก่อน l;ylfu หลัง"
  let field = TestField(original)
  field.view.setSelectedRange((original as NSString).range(of: "l;ylfu"))
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ก่อน สวัสดี หลัง")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.perform(.layout, settings: .init()) == .undone)
  #expect(field.view.string == original)
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ก่อน สวัสดี หลัง")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == original)
}

@Test @MainActor func layoutRepeatEndsOnInputSelectionExpiryAndOriginChanges() async {
  for change in ["typing", "click", "selection", "expiry", "origin", "edit"] {
    let (field, commands) = commandFixture("wmp l;ylfu 8iy[")
    field.selectText("l;ylfu 8iy[")
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    #expect(commands.canRepeatLayout)
    switch change {
    case "typing":
      commands.typed(" ", layout: .thai)
      field.insert(" ")
    case "click": commands.contextChanged()
    case "selection": field.selectText("wmp")
    case "expiry": commands.expireUndo()
    case "origin": field.origin = UUID()
    default:
      field.selectText("ครับ")
      field.insert("ภาษา")
    }
    #expect(await commands.perform(.layout, settings: .init()) == .replaced, "\(change)")
    #expect(field.view.string.contains("สวัสดี"), "\(change)")
    if change == "selection" { #expect(field.view.string == "ไทย สวัสดี ครับ") }
  }
}

@Test @MainActor func layoutRepeatDoesNotResumeAfterMovingTheSelectionBack() async {
  let (field, commands) = commandFixture("wmp l;ylfu 8iy[")
  field.selectText("l;ylfu 8iy[")
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  let caret = field.view.selectedRange()
  field.selectText("wmp")
  commands.textDidChange(checkingUndo: false)
  field.view.setSelectedRange(caret)
  commands.textDidChange(checkingUndo: false)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string.contains("สวัสดี"))
}

@Test(arguments: [[true], [false], [true, false], [false, true]], [false, true]) @MainActor
func movingAwayAndBackEndsBothLayoutDirections(notifications: [Bool], redo: Bool) async throws {
  let (field, commands) = commandFixture("wmp l;ylfu 8iy[")
  field.selectText("l;ylfu 8iy[")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  if redo { try #require(await commands.perform(.layout, settings: .init()) == .undone) }
  let caret = field.view.selectedRange()
  field.selectText(redo ? "8iy[" : "ครับ")
  for value in notifications { commands.textDidChange(valueChanged: value, checkingUndo: false) }
  field.view.setSelectedRange(caret)
  commands.textDidChange(checkingUndo: false)
  #expect(!commands.canRepeatLayout)
  #expect(commands.hasUndo == !redo)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(!commands.requiresVerifiedLayout)
  if !redo { #expect(field.view.string == "wmp สวัสดี 8iy[") }
}

@Test @MainActor func refusedUndoCannotReviveHistoryThatExpiredWhileWaiting() async {
  let (field, commands) = commandFixture("wmp")
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  field.useKeyboardTransport()
  field.keyboardModifiers = {
    commands.expireUndo()
    field.canReadRange = false
    return []
  }
  #expect(await commands.undo() == .failed)
  field.keyboardModifiers = { [] }
  field.canReadRange = true
  #expect(await commands.undo() == .noUndo)
  #expect(field.view.string == "ไทย")
}

@Test(arguments: [true, false], [true, false]) @MainActor
func selectionDuringRefusedRepeatEndsTheGestureButKeepsUndo(redo: Bool, valueChanged: Bool) async {
  let (field, commands) = commandFixture("wmp l;ylfu 8iy[")
  field.selectText("l;ylfu 8iy[")
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  if redo { #expect(await commands.perform(.layout, settings: .init()) == .undone) }
  let caret = field.view.selectedRange()
  field.useKeyboardTransport()
  var waiting = false
  field.keyboardModifiers = { [unowned field, unowned commands] in
    if waiting {
      let lastWord = redo ? "8iy[" : "ครับ"
      field.selectText(valueChanged ? lastWord : "wmp")
      commands.textDidChange(valueChanged: valueChanged, checkingUndo: false)
      return []
    }
    waiting = true
    return .maskShift
  }
  #expect(await commands.perform(.layout, settings: .init()) == .failed)
  field.keyboardModifiers = { [] }
  field.view.setSelectedRange(caret)
  commands.textDidChange(checkingUndo: false)
  #expect(!commands.canRepeatLayout)
  #expect(await commands.undo() == (redo ? .noUndo : .undone))
  #expect(field.view.string == "wmp l;ylfu 8iy[")
}

@Test(
  arguments: ["undo", "redo", "dedicated", "moved"],
  [[false], [true], [false, true], [true, false]])
@MainActor func restoreRefusesMovementBackDuringModifierWait(
  action: String, notifications: [Bool]
) async throws {
  let original = "wmp l;ylfu 8iy["
  let (field, commands) = commandFixture(original)
  field.selectText("l;ylfu 8iy[")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  let redo = action == "redo"
  if redo { try #require(await commands.perform(.layout, settings: .init()) == .undone) }
  if action == "moved" {
    field.selectText("wmp")
    commands.textDidChange(checkingUndo: false)
    try #require(!commands.canRepeatLayout && commands.hasUndo)
  }
  let entry = field.view.selectedRange()
  let keyboard = field.keyboardID
  field.useKeyboardTransport()
  let post = try #require(field.keyboardEvents)
  var events = 0
  field.keyboardEvents = { event in
    if event.type == .keyDown { events += 1 }
    return post(event)
  }
  var waiting = false
  field.keyboardModifiers = { [unowned field, unowned commands] in
    guard waiting else {
      waiting = true
      return .maskShift
    }
    if notifications == [false] && action != "moved" {
      field.selectText("wmp")
    } else if notifications.count == 2 {
      field.selectText(redo ? "l;ylfu 8iy[" : "สวัสดี ครับ")
    } else {
      field.selectText(redo ? "8iy[" : "ครับ")
    }
    for value in notifications { commands.textDidChange(valueChanged: value, checkingUndo: false) }
    field.view.setSelectedRange(entry)
    commands.textDidChange(checkingUndo: false)
    return []
  }
  let dedicated = action == "dedicated" || action == "moved"
  let result =
    dedicated ? await commands.undo() : await commands.perform(.layout, settings: .init())
  #expect(result == .failed)
  #expect(waiting && events == 0)
  #expect(field.view.string == (redo ? original : "wmp สวัสดี ครับ"))
  #expect(field.view.selectedRange() == entry)
  #expect(field.keyboardID == keyboard)
  #expect(!commands.canRepeatLayout)
  #expect(commands.hasUndo == !redo)
  field.keyboardModifiers = { [] }
  #expect(await commands.undo() == (redo ? .noUndo : .undone))
  #expect(field.view.string == original)
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.canRepeatLayout && !commands.hasUndo)
}

@Test(arguments: [false, true], ["selection", "value", "stationary"]) @MainActor
func freshLayoutChecksMovementThroughoutTheModifierWait(prior: Bool, change: String) async throws {
  let original = prior ? "l;ylfu wmp" : "wmp"
  let (field, commands) = commandFixture(original)
  if prior {
    field.selectText("l;ylfu")
    let settings = Settings(switchesKeyboardForManual: false)
    try #require(await commands.perform(.layout, settings: settings) == .replaced)
    field.view.setSelectedRange(NSRange(location: field.view.string.utf16.count, length: 0))
    commands.textDidChange(checkingUndo: false)
    try #require(commands.hasUndo && !commands.canRepeatLayout)
  }
  let source = field.view.string
  let entry = field.view.selectedRange()
  let revision = commands.undoSelectionRevision
  let moved = change != "stationary"
  field.useKeyboardTransport()
  let post = try #require(field.keyboardEvents)
  var keys = 0
  field.keyboardEvents = { event in
    if event.type == .keyDown { keys += 1 }
    return post(event)
  }
  var polls = 0
  field.keyboardModifiers = { [unowned field, unowned commands] in
    polls += 1
    if polls == 1 { return .maskShift }
    if moved { field.selectText("wmp") }
    commands.textDidChange(valueChanged: change == "value", checkingUndo: false)
    field.view.setSelectedRange(entry)
    commands.textDidChange(checkingUndo: false)
    return []
  }
  let status = await commands.perform(.layout, settings: .init())
  #expect(polls == 2 && keys == (moved ? 0 : 1))
  #expect((commands.undoSelectionRevision != revision) == moved)
  #expect(status == (moved ? .stale : .replaced))
  let converted = source.replacingOccurrences(of: "wmp", with: "ไทย")
  #expect(field.view.string == (moved ? source : converted))
  #expect(field.view.selectedRange() == entry)
  #expect(field.keyboardID == (moved ? KeyboardLayout.english : .thai).rawValue)
  #expect(commands.canRepeatLayout == !moved)
  #expect(commands.hasUndo == (prior || !moved))
  field.keyboardEvents = nil
  #expect(await commands.undo() == (prior || !moved ? .undone : .noUndo))
  #expect(field.view.string == (moved ? original : source))
}

@Test(arguments: ["ai", "selection", "auto"], [false, true]) @MainActor
func pendingReplacementChecksMovementBeforeContent(
  path: String, moved: Bool
) async throws {
  let automatic = path == "auto"
  let (field, commands) = commandFixture(automatic ? "" : "wmp")
  if automatic {
    commands.typed("wmp ", layout: .english)
    field.insert("wmp ")
    try #require(commands.detect(.auto) != nil)
  } else {
    field.selectText("wmp")
  }
  let source = field.view.string
  let entry = field.view.selectedRange()
  field.useKeyboardTransport()
  var polls = 0
  field.keyboardModifiers = { [unowned field, unowned commands] in
    polls += 1
    if polls == 1 { return .maskCommand }
    if moved { field.view.setSelectedRange(NSRange(location: 1, length: 0)) }
    commands.textDidChange(checkingUndo: false)
    field.view.setSelectedRange(entry)
    commands.textDidChange(checkingUndo: false)
    return []
  }
  let status: CommandStatus
  if path == "ai" {
    let selection = try commands.selectedTextForAI().get()
    status = await commands.replaceAI(selection, with: "answer")
  } else if automatic {
    status = await commands.acceptDetection()
  } else {
    status = await commands.perform(.layout, settings: .init())
  }
  #expect(polls == 2)
  #expect(status == (moved ? .stale : .replaced))
  let expected = path == "ai" ? "answer" : (automatic ? "ไทย " : "ไทย")
  #expect(field.view.string == (moved ? source : expected))
  #expect(commands.canRepeatLayout == (!moved && path != "ai"))
  #expect(commands.hasUndo == !moved)
}

@Test(arguments: ["layout", "undo", "repeat", "redo"], ["owned", "move", "rebound", "foreign"])
@MainActor func refusedSelectedTextRestoresTheCaretBeforeKeyboardFallback(
  action: String, change: String
) async throws {
  let (field, commands) = commandFixture("wmp")
  if action != "layout" {
    try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  }
  if action == "redo" {
    try #require(await commands.perform(.layout, settings: .init()) == .undone)
  }
  let entry = try #require(field.context)
  let before = field.view.string
  let keyboard = field.keyboardID
  let revision = commands.undoSelectionRevision
  var refused = 0
  field.usesSelectedText = true
  field.selectedTextStatus = .attributeUnsupported
  field.axWrite = { range, _ in
    #expect(range == NSRange(location: 0, length: 3))
    refused += 1
  }
  var polls = 0
  field.keyboardModifiers = { [unowned field, unowned commands] in
    polls += 1
    if polls == 1 { return .maskShift }
    #expect(field.context == entry)
    // AX publishes its cleanup only after the keyboard writer has yielded.
    commands.textDidChange(checkingUndo: false)
    if change != "owned" {
      if change == "foreign" {
        field.origin = UUID()
      } else {
        field.view.setSelectedRange(NSRange(location: 1, length: 0))
      }
      commands.textDidChange(checkingUndo: false)
      if change != "move" {
        field.origin = entry.origin
        field.view.setSelectedRange(entry.selection)
        commands.textDidChange(checkingUndo: false)
      }
    }
    return []
  }
  field.useKeyboardTransport()
  let post = try #require(field.keyboardEvents)
  var writes = 0
  field.keyboardEvents = { event in
    if event.type == .keyDown { writes += 1 }
    return post(event)
  }

  let status =
    action == "undo" ? await commands.undo() : await commands.perform(.layout, settings: .init())
  let moved = change != "owned"
  #expect(refused == 1 && polls == 2)
  #expect((commands.undoSelectionRevision != revision) == moved)
  #expect(writes == (moved ? 0 : 1))
  if moved {
    #expect(status == (action == "layout" ? .stale : .failed))
    #expect(field.view.string == before && field.keyboardID == keyboard)
  } else {
    let undoing = action == "undo" || action == "repeat"
    #expect(status == (undoing ? .undone : .replaced))
    #expect(field.view.string == (undoing ? "wmp" : "ไทย"))
    #expect(field.keyboardID == (undoing ? KeyboardLayout.english : .thai).rawValue)
    #expect(commands.canRepeatLayout == (action != "undo"))
  }
}

@Test(arguments: [false, true]) @MainActor
func keyboardSelectionMadeByRestoreStillAllowsRedo(valueChanged: Bool) async {
  let field = TestField("wmp")
  field.useKeyboardTransport()
  let commands = CommandController(field: field)
  field.setSelection = { [unowned field, unowned commands] selection in
    field.view.setSelectedRange(selection)
    commands.textDidChange(valueChanged: valueChanged, checkingUndo: false)
  }
  for status in [CommandStatus.replaced, .undone, .replaced] {
    #expect(await commands.perform(.layout, settings: .init()) == status)
  }
  #expect(field.view.string == "ไทย")
}

@Test(arguments: ["repeat", "before", "after"], [[false], [true], [false, true], [true, false]])
@MainActor func restoreAcceptsNotificationsFromItsOwnArrowSteps(
  action: String, notifications: [Bool]
) async throws {
  let (field, commands) = commandFixture("prefix wmp tail")
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  let repeating = action == "repeat"
  if !repeating {
    field.view.setSelectedRange(NSRange(location: action == "before" ? 4 : 14, length: 0))
    commands.textDidChange(checkingUndo: false)
  }
  field.rejectsSelect = true
  var arrows = 0
  field.keyboardEvents = { [unowned field, unowned commands] event in
    guard event.type == .keyDown else { return true }
    switch event.getIntegerValueField(.keyboardEventKeycode) {
    case 123 where event.flags.contains(.maskShift): field.view.moveLeftAndModifySelection(nil)
    case 123: field.view.moveLeft(nil)
    case 124: field.view.moveRight(nil)
    default:
      field.insert(NSEvent(cgEvent: event)!.characters!)
      commands.textDidChange(valueChanged: true)
      return true
    }
    arrows += 1
    for value in notifications { commands.textDidChange(valueChanged: value, checkingUndo: false) }
    return true
  }
  let result =
    repeating ? await commands.perform(.layout, settings: .init()) : await commands.undo()
  #expect(result == .undone)
  #expect(arrows >= 3)
  #expect(field.view.string == "prefix wmp tail")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(commands.canRepeatLayout == repeating)
  if repeating {
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    #expect(field.view.string == "prefix ไทย tail")
    #expect(commands.canRepeatLayout && commands.hasUndo)
  }
}

@Test(arguments: [false, true]) @MainActor
func restoreRejectsAnUnrelatedSelectionDuringItsOwnSelection(usesArrows: Bool) async throws {
  let (field, commands) = commandFixture("abc wmp")
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  let interrupt = { [unowned field, unowned commands] in
    let temporary = field.view.selectedRange()
    commands.textDidChange(checkingUndo: false)
    field.selectText("abc")
    commands.textDidChange(checkingUndo: false)
    field.view.setSelectedRange(temporary)
    commands.textDidChange(checkingUndo: false)
  }
  field.rejectsSelect = usesArrows
  field.setSelection = { [unowned field] range in
    field.view.setSelectedRange(range)
    if range.length > 0 { interrupt() }
  }
  field.useKeyboardTransport()
  let post = try #require(field.keyboardEvents)
  var writes = 0
  field.keyboardEvents = { [unowned field] event in
    let sent = post(event)
    if event.type == .keyDown {
      if event.getIntegerValueField(.keyboardEventKeycode) == 123 {
        if field.view.selectedRange().length == 3 { interrupt() }
      } else {
        writes += 1
      }
    }
    return sent
  }
  #expect(await commands.perform(.layout, settings: .init()) == .failed)
  #expect(writes == 0 && field.view.string == "abc ไทย")
  #expect(!commands.canRepeatLayout && commands.hasUndo)
  field.keyboardEvents = nil
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "abc wmp")
}

@Test(arguments: [false, true], ["none", "prefix", "caret"]) @MainActor
func aVerifiedRestoreOnlyRepeatsWithoutAnInterveningMove(redo: Bool, move: String) async throws {
  let moved = move != "none"
  let original = "wmp l;ylfu 8iy["
  let (field, commands) = commandFixture(original)
  field.selectText("l;ylfu 8iy[")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  if redo { try #require(await commands.perform(.layout, settings: .init()) == .undone) }
  field.replacementDelay = .milliseconds(5)
  field.onReplacement = { [unowned field, unowned commands] in
    field.onReplacement = {}
    let caret = field.view.selectedRange()
    commands.textDidChange(valueChanged: true)
    if moved {
      if move == "caret" {
        field.view.setSelectedRange(NSRange(location: 7, length: 0))
      } else {
        field.selectText("wmp")
      }
      commands.textDidChange(checkingUndo: false)
      field.view.setSelectedRange(caret)
      commands.textDidChange(checkingUndo: false)
    }
  }
  #expect(await commands.perform(.layout, settings: .init()) == (redo ? .replaced : .undone))
  #expect(field.view.string == (redo ? "wmp สวัสดี ครับ" : original))
  #expect(field.keyboardID == (redo ? KeyboardLayout.thai : .english).rawValue)
  #expect(commands.canRepeatLayout == !moved)
  #expect(commands.hasUndo == redo)
  if moved {
    #expect(await commands.undo() == (redo ? .undone : .noUndo))
    #expect(field.view.string == original)
  }
}

@Test @MainActor func aValueBeforeTheResultStillInvalidatesAStationaryDedicatedUndo() async throws {
  let (field, commands) = commandFixture("ไทย wmp ไทย")
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  field.view.setSelectedRange(NSRange(location: 0, length: 0))
  commands.textDidChange(checkingUndo: false)
  field.useKeyboardTransport()
  var waiting = false
  field.keyboardModifiers = { [unowned field, unowned commands] in
    if !waiting {
      waiting = true
      return .maskControl
    }
    field.view.insertText("", replacementRange: NSRange(location: 0, length: 4))
    commands.textDidChange(valueChanged: true)
    return []
  }
  #expect(await commands.undo() == .failed)
  #expect(field.view.string == "ไทย ไทย")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  field.keyboardModifiers = { [] }
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func cancelledSubmittedUndoCannotWriteAgainWhenThePrefixReturns() async {
  let field = TestField("wmp")
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  field.replacementDelay = .milliseconds(5)
  field.onReplacement = { [unowned commands] in
    commands.textDidChange(valueChanged: true)
    commands.contextChanged()
  }
  #expect(await commands.undo() == .stale)
  #expect(field.view.string == "wmp")
  field.replacementDelay = nil
  field.view.string = "ไทย"
  #expect(await commands.undo() == .noUndo)
  #expect(field.view.string == "ไทย")
}

@Test @MainActor func layoutRedoExpiresAndRespectsDisabledKeyboardSwitching() async {
  let (field, commands) = commandFixture("l;ylfu 8iy[")
  let settings = Settings(switchesKeyboardForManual: false)
  for expected in [CommandStatus.replaced, .undone, .replaced, .undone] {
    #expect(await commands.perform(.layout, settings: settings) == expected)
    #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  }
  #expect(commands.canRepeatLayout && !commands.hasUndo)
  commands.expireUndo()
  #expect(!commands.canRepeatLayout)
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func layoutAfterAIStartsANewCorrection() async {
  let field = TestField("original")
  let commands = CommandController(field: field) { _, _, _ in "wmp" }
  field.selectText("original")
  #expect(await commands.perform(.rewrite, settings: .init()) == .replaced)
  #expect(!commands.canRepeatLayout)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ไทย")
}

@Test @MainActor func primaryKeyWithoutSelectionReadsTextBeforeInsertionPoint() async {
  let (field, commands) = commandFixture("prefix l;ylfu")
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix สวัสดี")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.perform(.layout, settings: .init()) == .undone)
  #expect(field.view.string == "prefix l;ylfu")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: [
  ("พรุ่งนี้มี ", "meeting ", KeyboardLayout.thai, KeyboardLayout.thai),
  ("พรุ่งนี้มี", "meeting", .thai, .thai),
  ("นัด 09:30, #2 ", "meeting", .thai, .thai),
  ("พรุ่งนี้มี ", "meeting", .english, .english),
  ("พรุ่งนี้มี\n", "meeting", .thai, .english),
  ("09:30, ๑๒๓ ", "meeting", .thai, .english),
  ("please say ", "meeting", .thai, .english),
  ("นัด 09:30 แล้วเปิด ", "the build still fails", .thai, .thai),
  ("", "hello world ", .thai, .english),
  ("tomorrow ", "สวัสดี", .english, .thai),
  ("พรุ่งนี้ ", "สวัสดี", .english, .thai),
]) @MainActor func theKeyboardStaysThaiForEnglishInsideThai(
  lead: String, word: String, active: KeyboardLayout, expected: KeyboardLayout
) async throws {
  let isThai = word.unicodeScalars.contains { InsertionPointText.script(of: $0) == .thai }
  let typed = lead + (try #require(Keyboard.convert(word, from: isThai ? .thai : .english)))
  let (field, commands) = commandFixture(typed)
  field.keyboardID = active.rawValue
  for text in [lead + word, typed, lead + word] {
    #expect(
      await commands.perform(.layout, settings: .init()) == (text == typed ? .undone : .replaced))
    #expect(field.view.string == text)
    #expect(field.keyboardID == (text == typed ? active : expected).rawValue)
  }
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == typed && field.keyboardID == active.rawValue)
}

/// `me` is the Thai word `ทำ`, so the correction reaches only the word behind it.
@Test @MainActor func anEnglishSentenceFromTheThaiKeyboardGoesOnInEnglish() async throws {
  let typed = try #require(Keyboard.convert("please send the file to me today", from: .english))
  let (field, commands) = commandFixture(typed)
  field.keyboardID = KeyboardLayout.thai.rawValue
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string.hasSuffix(" ทำ today"))
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: [
  ("พรุ่งนี้มี ", true), ("มี", true), ("อยากให้ช่วยดูหน้านี้ให้หน่อยว่ามัน", true),
  ("ใช้ ", true), ("ขอ ", true), ("พรุ่งนี้มี ทำำะรืเ กับทีม ", true),
  ("ยสำฟหำ หำืก ะ้ำ ดรสำ ะน ทำ ", false), ("้ำสสน ", false), ("09:30, ๑๒๓ ", false), ("", false),
  ("please ", false),
]) @MainActor func onlyThaiThatReadsAsThaiGoesOnInThai(text: String, expected: Bool) {
  #expect(KeyboardLayout.thai.afterFix(behind: text) == (expected ? nil : .english))
  #expect(KeyboardLayout.english.afterFix(behind: text) == .thai)
}

/// The path in a prompt can be Thai. Words with marks are refused in a terminal, `word` has none.
@Test(arguments: [("เปิด ไนพก", true), ("ไนพก", false), ("", false)]) @MainActor
func aThaiPromptOfATerminalSaysNothingAboutTheKeyboard(typed: String, staysThai: Bool) async {
  let (field, commands) = commandFixture("~/งาน % " + (typed.isEmpty ? "ไนพก" : typed))
  field.isTerminal = true
  field.keyboardID = KeyboardLayout.thai.rawValue
  let status = await commands.performLayout(
    settings: .init(), preflight: commands.layoutPreflight, expected: nil, sourceReadable: true,
    typed: typed, onRefusal: { _ in })
  #expect(status == .replaced && field.view.string.hasSuffix("word"))
  #expect(field.keyboardID == (staysThai ? KeyboardLayout.thai : .english).rawValue)
}

@Test @MainActor func insertionPointRunStopsAtScriptChangeSpacesAndLineStart() async {
  let mixed = TestField("ก่อน helloสวัสดี l;ylfu\nกขค l;ylfu")
  let commands = CommandController(field: mixed)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(mixed.view.string == "ก่อน helloสวัสดี l;ylfu\nกขค สวัสดี")
  mixed.view.setSelectedRange(NSRange(location: ("ก่อน helloสวัสดี" as NSString).length, length: 0))
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(mixed.view.string == "ก่อน hellol;ylfu l;ylfu\nกขค สวัสดี")
  let oneSpace = TestField("prefix l;ylfu ")
  #expect(await CommandController(field: oneSpace).perform(.layout, settings: .init()) == .replaced)
  #expect(oneSpace.view.string == "prefix สวัสดี ")
  for text in ["prefix l;ylfu  ", "prefix l;ylfu\t", "prefix l;ylfu\n", "", "12:30 ", "🙂"] {
    let field = TestField(text)
    #expect(
      await CommandController(field: field).perform(.layout, settings: .init())
        == .nothingToConvert)
    #expect(field.view.string == text)
    #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  }
}

@Test @MainActor func insertionPointReadIsBoundedTo512Units() async {
  let exact = TestField("👩🏽‍💻\n" + String(repeating: "l", count: 512))
  #expect(await CommandController(field: exact).perform(.layout, settings: .init()) == .replaced)
  #expect(exact.view.string == "👩🏽‍💻\n" + String(repeating: "ส", count: 512))
  let over = TestField("👩🏽‍💻" + String(repeating: "l", count: 513))
  #expect(
    await CommandController(field: over).perform(.layout, settings: .init()) == .nothingToConvert)
  #expect(over.view.string == "👩🏽‍💻" + String(repeating: "l", count: 513))
  let window = TestField("👩🏽‍💻 " + String(repeating: "x", count: 509) + " l;ylfu")
  #expect(window.textBeforeInsertionPoint()?.snapshot.text.utf16.count == 512)
  #expect(await CommandController(field: window).perform(.layout, settings: .init()) == .replaced)
  #expect(window.view.string.hasSuffix(" สวัสดี"))
}

@Test func insertionPointReadKeepsAnEmojiAfterAnInlineObject() throws {
  let text = "\u{FFFC} 🙂l;ylfu "
  let units = Array(text.utf16)
  let window = try #require(
    InsertionPointText.readWindow(available: units.count) { length in
      let suffix = units.suffix(length)
      // The editor cannot read across the attachment, including its trailing separator.
      guard length <= units.count - 2,
        let first = suffix.first, !(0xDC00...0xDFFF).contains(first)
      else { return nil }
      return String(decoding: suffix, as: UTF16.self)
    })
  #expect(window.text == "🙂l;ylfu ")
  #expect(window.text.utf16.count == 9)
  #expect(window.truncated)
}

@Test(arguments: [true, false])
@MainActor func literalPreferenceAppliesToSelectionAndInsertionPointText(preserves: Bool) async {
  let settings = Settings(preservesLiterals: preserves)
  let field = TestField("ก่อน l;ylfu 12 09:30 หลัง")
  field.selectText("l;ylfu 12 09:30")
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: settings) == .replaced)
  let everything = Keyboard.convert("l;ylfu 12 09:30", from: .english)!
  #expect(everything != "สวัสดี 12 09:30")
  #expect(field.view.string == "ก่อน " + (preserves ? "สวัสดี 12 09:30" : everything) + " หลัง")
  // Digits attached to letters are part of the run and convert either way.
  let attached = TestField("prefix l;ylfu123")
  #expect(
    await CommandController(field: attached).perform(.layout, settings: settings) == .replaced)
  #expect(attached.view.string == "prefix " + Keyboard.convert("l;ylfu123", from: .english)!)
  let standalone = TestField("prefix 1,250.50")
  #expect(
    await CommandController(field: standalone).perform(.layout, settings: settings)
      == .nothingToConvert)
}

@Test @MainActor func manualSelectionSkipsUnchangedLiteralsAndUnmappedText() async {
  for source in ["12 09:30", "🙂 🙂", "- 123"] {
    let (field, commands) = commandFixture("ก่อน " + source + " หลัง")
    field.selectText(source)
    let selection = field.view.selectedRange()
    #expect(await commands.perform(.layout, settings: .init()) == .unconvertibleSelection)
    #expect(!field.replacementStarted)
    #expect(field.view.selectedRange() == selection)
    #expect(field.keyboardID == KeyboardLayout.english.rawValue)
    #expect(!commands.hasUndo)
  }
}

@Test @MainActor func manualThaiMapPreservesZeroWidthSpaceAndUnchangedSelections() async {
  #expect(Keyboard.convert("\u{200B}", from: .thai) == nil)
  #expect(Keyboard.convert("🙂\u{200B}🙂", from: .thai) == nil)
  #expect(Keyboard.convert("12 \u{200B} 09:30", from: .thai) == "12 \u{200B} 09:30")
  #expect(Keyboard.convert("สวัสดี\u{200B}ครับ", from: .thai) == "l;ylfu\u{200B}8iy[")
  for source in ["\u{200B}", "🙂\u{200B}🙂", "12 \u{200B} 09:30"] {
    let (field, commands) = commandFixture("ก่อน " + source + " หลัง")
    field.keyboardID = KeyboardLayout.thai.rawValue
    field.selectText(source)
    let selection = field.view.selectedRange()
    #expect(
      await commands.perform(.layout, settings: .init()) == .unconvertibleSelection, "\(source)")
    #expect(!field.replacementStarted)
    #expect(field.view.selectedRange() == selection)
    #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
    #expect(!commands.hasUndo)
  }
  let mixed = TestField("ก่อน สวัสดี\u{200B}ครับ หลัง")
  mixed.keyboardID = KeyboardLayout.thai.rawValue
  mixed.selectText("สวัสดี\u{200B}ครับ")
  #expect(await CommandController(field: mixed).perform(.layout, settings: .init()) == .replaced)
  #expect(mixed.view.string == "ก่อน l;ylfu\u{200B}8iy[ หลัง")
  let field = TestField("l;ylfu \u{200B}")
  let commands = CommandController(field: field)
  field.selectText("l;ylfu")
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "สวัสดี \u{200B}")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  field.selectText("\u{200B}")
  let selection = field.view.selectedRange()
  #expect(await commands.perform(.layout, settings: .init()) == .unconvertibleSelection)
  #expect(field.view.string == "สวัสดี \u{200B}")
  #expect(field.view.selectedRange() == selection)
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "l;ylfu \u{200B}")
}

@Test @MainActor func primaryLayoutRejectsMixedLanguageSelectionWithoutTouchingText() async {
  let source = "helloครับ"
  let original = "ก่อน " + source + " หลัง"
  let field = TestField(original)
  field.view.setSelectedRange((original as NSString).range(of: source))
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .unconvertibleSelection)
  #expect(field.view.string == original)
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func failedCommandsKeepTheUndoRecordAndSelectionKeyNeedsASelection() async {
  let field = TestField("prefix l;ylfu")
  let commands = CommandController(field: field) { _, _, _ in "unused" }
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(
    await commands.perform(
      .translation, settings: .init())
      == .noSelection)
  #expect(await commands.perform(.rewrite, settings: .init()) == .noSelection)
  field.selectText("prefix สวัสดี")
  #expect(await commands.perform(.layout, settings: .init()) == .unconvertibleSelection)
  field.view.setSelectedRange(NSRange(location: field.view.string.utf16.count, length: 0))
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix l;ylfu")
}

@Test @MainActor func primaryLayoutRejectsOversizedSelectionWithoutTouchingText() async {
  let source = String(repeating: "l", count: 32_769)
  let field = TestField(source)
  field.view.setSelectedRange(NSRange(location: 0, length: source.utf16.count))
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .unavailable)
  #expect(field.view.string == source)
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func translationKeepsSelectionSizeLimit() async {
  let source = String(repeating: "x", count: 16_385)
  let field = TestField(source)
  field.view.setSelectedRange(NSRange(location: 0, length: source.utf16.count))
  let commands = CommandController(field: field) { _, _, _ in
    Issue.record("Translation must not receive an oversized Selection")
    return "replacement"
  }
  #expect(
    await commands.perform(.translation, settings: .init())
      == .unavailable)
  #expect(field.view.string == source)
}

@Test @MainActor func selectedLayoutAndRewritePreserveSurroundingTextAndUndo() async {
  let field = TestField("prefix l;ylfu suffix")
  field.view.setSelectedRange(NSRange(location: 7, length: 6))
  let commands = CommandController(field: field) { command, selection, _ in
    #expect(command == .rewrite)
    return selection.capitalized
  }
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix สวัสดี suffix")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix l;ylfu suffix")

  field.view.setSelectedRange(NSRange(location: 7, length: 6))
  #expect(await commands.perform(.rewrite, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix L;Ylfu suffix")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix l;ylfu suffix")
}

@Test @MainActor func keyboardSwitchLagDoesNotAbortLayoutReplacementOrUndo() async {
  let field = TestField("prefix l;ylfu")
  field.rejectsKeyboardSelect = true
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix สวัสดี")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix l;ylfu")
}

@Test @MainActor func autoDetectionReadsThePhraseFromTheFieldAndUndoRestoresIt() async {
  let (field, commands) = commandFixture("hello ")
  for key in ["l", ";", "y", "l", "f", "u", " ", "8", "i", "y", "["] {
    commands.typed(key, layout: .english)
    field.insert(key)
  }
  #expect(commands.detect(.suggest) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(commands.detect(.auto, autoConvertsOnSpace: false)?.converted == "สวัสดี ครับ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "hello สวัสดี ครับ")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "hello l;ylfu 8iy[")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test @MainActor func detectionNeedsTypingInThisFieldAndClearsOnInput() async {
  let (field, commands) = commandFixture("prefix l;ylf")
  #expect(commands.detect(.auto) == nil)
  for key in ["u", " "] {
    commands.typed(key, layout: .english)
    field.insert(key)
  }
  // The Typing run only signals typing here; the phrase itself comes from the field.
  #expect(commands.detect(.auto)?.converted == "สวัสดี ")
  #expect(commands.detect(.suggest)?.converted == "สวัสดี ")
  #expect(commands.detect(.suggest)?.source == "l;ylfu ")
  commands.typed("h", layout: .english)
  field.insert("h")
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == "prefix l;ylfu h")
  commands.invalidate()
  #expect(commands.detect(.auto) == nil)
}

@Test @MainActor func acceptedDetectionIsStaleAfterTheFieldChanges() async {
  let (field, commands) = commandFixture("prefix ")
  commands.typed("l;ylfu ", layout: .english)
  field.insert("l;ylfu ")
  #expect(commands.detect(.suggest) != nil)
  field.insert("x")
  #expect(await commands.acceptDetection() == .stale)
  #expect(field.view.string == "prefix l;ylfu x")
}

@Test func typingRunKeepsOneTrailingSpaceButNeverCrossesEnter() {
  var run = TypingRun()
  run.append("สวัสดีครับ", layout: .thai)
  run.append(" ", layout: .thai)
  #expect(run.text == "สวัสดีครับ ")
  run.append("\n", layout: .thai)
  #expect(run.text.isEmpty)
}

@Test @MainActor func convertsThaiVowelsAndToneMarksByPhysicalKeyboardPosition() {
  #expect(Keyboard.convert("l;ylfu ", from: .english) == "สวัสดี ")
  #expect(Keyboard.convert("สวัสดี ", from: .thai) == "l;ylfu ")
  #expect(Keyboard.convert("helloครับ", from: .english) == nil)
  #expect(Keyboard.convert("py'.=h'ko0ib'w,jwfhg]p", from: .english) == "ยังใช้งานจริงไม่ได้เลย")
}

@Test @MainActor func layoutReplacementAndUndoRestoreExactTextAndKeyboard() async {
  let (field, commands) = commandFixture("ก่อนหน้า l;ylfu ")
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ก่อนหน้า สวัสดี ")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "ก่อนหน้า l;ylfu ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: [true, false]) @MainActor
func ambiguousSuffixRetiresUndoForBothDrafts(replaceAll: Bool) async throws {
  let field = TestField("private")
  let commands = CommandController(field: field) { _, _, _ in "Hello" }
  field.selectText("private")
  try #require(await commands.perform(.rewrite, settings: .init()) == .replaced)
  var invalidations = 0
  commands.onUndoInvalidated = { invalidations += 1 }
  field.replacementStarted = false
  let reads = field.rangeReadCount

  // The editor coalesces input and never reports the pre-paste selection.
  commands.contextChanged()
  if replaceAll { field.selectText("Hello") }
  field.insert(replaceAll ? "Hello Bob" : " Bob")
  commands.textDidChange(valueChanged: true, checkingUndo: false)
  try #require(field.view.string == "Hello Bob" && field.view.selectedRange().location == 9)
  #expect(field.rangeReadCount == reads + 1)
  #expect(!commands.hasUndo && invalidations == 1)
  #expect(await commands.undo() == .noUndo)
  #expect(!field.replacementStarted && field.view.string == "Hello Bob")
  #expect(field.view.selectedRange() == NSRange(location: 9, length: 0))

  field.view.string = "Hello"
  commands.textDidChange(valueChanged: true)
  #expect(await commands.undo() == .noUndo)
  #expect(!field.replacementStarted && field.view.string == "Hello" && invalidations == 1)
}

@Test(arguments: ["silent", "selection", "noCount", "staleCount", "movedBack", "repeat"])
@MainActor func unaccountedGrowthEndsLayoutHistory(change: String) async throws {
  let (field, commands) = commandFixture("Hi wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  try #require(field.view.string == "Hi ไทย" && commands.canRepeatLayout)
  field.replacementStarted = false
  let caret = field.view.selectedRange()
  field.selectText("ไทย")
  field.insert("ไทย Bob")
  switch change {
  case "selection": commands.textDidChange(checkingUndo: false)
  case "noCount", "staleCount":
    field.exposesCount = change != "noCount"
    field.reportedCount = 6
    commands.textDidChange(valueChanged: true, checkingUndo: false)
  case "movedBack":
    field.view.setSelectedRange(caret)
    commands.textDidChange(valueChanged: true, checkingUndo: false)
  case "repeat":
    field.view.setSelectedRange(caret)
    #expect(await commands.perform(.layout, settings: .init()) == .noUndo)
  default: break
  }
  if change != "silent" { #expect(!commands.hasUndo && !commands.canRepeatLayout) }
  field.exposesCount = true
  field.reportedCount = nil
  #expect(await commands.undo() == .noUndo)
  #expect(!field.replacementStarted && field.view.string == "Hi ไทย Bob")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  field.view.string = "Hi ไทย"
  field.view.setSelectedRange(caret)
  #expect(!commands.canRepeatLayout && !commands.hasUndo)
  #expect(await commands.undo() == .noUndo)
}

@Test(arguments: ["delivered", "pending", "wrongKeys", "overwrite", "extra", "late"])
@MainActor func onlyDeliveredMatchingKeysCanAccountForUndoSuffix(input: String) async throws {
  let field = TestField("private")
  let commands = CommandController(field: field) { _, _, _ in "Hello" }
  field.selectText("private")
  try #require(await commands.perform(.rewrite, settings: .init()) == .replaced)
  field.replacementStarted = false
  let pending = PendingCounter()
  commands.pendingTypingUnits = { pending.value }
  let suffix = " 🙂บ"
  let keys = input == "wrongKeys" ? " 🙂x" : suffix
  if input == "overwrite" { field.selectText("Hello") }
  field.insert(input == "overwrite" ? "Hello" + suffix : suffix)
  let delivered = input == "overwrite" ? "Hello" + keys : keys
  pending.value = delivered.utf16.count
  commands.textDidChange(valueChanged: true, checkingUndo: false)
  if input != "pending" {
    for key in delivered {
      pending.value -= String(key).utf16.count
      commands.typed(String(key), layout: .english, asynchronous: true)
    }
  }
  if input == "extra" { field.insert("!") }
  if input == "late" {
    field.useKeyboardTransport()
    var waiting = false
    field.keyboardModifiers = { [unowned field] in
      if !waiting {
        waiting = true
        return .maskCommand
      }
      let caret = field.view.selectedRange()
      field.view.string = "Hello 🙂x"
      field.view.setSelectedRange(caret)
      return []
    }
  }
  let status = await commands.undo()
  let allowed = input == "delivered"
  #expect(status == (allowed ? .undone : input == "late" ? .failed : .noUndo))
  #expect(field.replacementStarted == allowed)
  let expected = input == "late" ? "Hello 🙂x" : (allowed ? "private" : "Hello") + suffix
  #expect(field.view.string == expected + (input == "extra" ? "!" : ""))
  #expect(!commands.hasUndo && !commands.canRepeatLayout)
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func undoSurvivesTypingAndSelectionChangesOutsideTheResult() async {
  // (edit after the Replacement, Selection before Undo, text after Undo, Selection after Undo)
  let original = "ก่อน l;ylfu"
  let result = ("ก่อน สวัสดี" as NSString).length
  let cases: [(typed: String, selection: NSRange?, text: String, after: NSRange)] = [
    // Typed on: the new text stays and the Insertion point stays after it.
    (" ต่อ", nil, "ก่อน l;ylfu ต่อ", NSRange(location: 15, length: 0)),
    // Moved before the result: the Selection stays where it is.
    ("", NSRange(location: 0, length: 3), original, NSRange(location: 0, length: 3)),
    // A Selection after the result follows the length change.
    (
      " ต่อ", NSRange(location: result + 1, length: 3), "ก่อน l;ylfu ต่อ",
      NSRange(location: 12, length: 3)
    ),
    // Inside or across the result: an Insertion point after the restored text.
    ("", NSRange(location: 6, length: 0), original, NSRange(location: 11, length: 0)),
    (
      " ต่อ", NSRange(location: 3, length: result), "ก่อน l;ylfu ต่อ", NSRange(location: 11, length: 0)
    ),
  ]
  for (typed, selection, text, after) in cases {
    let (field, commands) = commandFixture(original)
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    for character in typed {
      commands.typed(String(character), layout: .thai)
      field.insert(String(character))
    }
    if let selection { field.view.setSelectedRange(selection) }
    commands.contextChanged()
    commands.validateContext()
    #expect(await commands.undo() == .undone, "\(text)")
    #expect(field.view.string == text)
    #expect(field.view.selectedRange() == after, "\(text)")
    #expect(field.keyboardID == KeyboardLayout.english.rawValue)
    #expect(await commands.undo() == .noUndo)
  }
}

@Test(
  arguments: ["capture", "recheck", "layout", "smartFix", "poll", "selection", "value", "AX"],
  ["longer", "shorter", "unchanged", "unknown", "invalid", "append"]
) @MainActor
func undoAppliesCountsToAnExistingOverlapBeforeSelectionConfirmation(path: String, edit: String)
  async throws
{
  let (field, commands) = commandFixture("wmp Jane")
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  field.selectText("ไทย")
  let selection = try commands.selectedTextForAI().get()
  switch edit {
  case "longer": field.insert("ไทย Bob")
  case "shorter": field.view.string = "ไทย!"
  case "unknown": field.exposesCount = false
  case "invalid": field.reportedCount = 2
  case "append":
    field.view.setSelectedRange(NSRange(location: 8, length: 0))
    commands.textDidChange(checkingUndo: false)
    commands.typed("!", layout: .english)
    field.insert("!")
  default: break
  }
  field.selectText("ไทย")
  field.replacementStarted = false
  var counts = 0
  field.onCountRead = { counts += 1 }
  switch path {
  case "poll": #expect(commands.stillSelects(selection) == (edit == "unchanged"))
  case "selection", "value":
    commands.textDidChange(valueChanged: path == "value", checkingUndo: false)
  case "AX":
    let element = AXUIElementCreateApplication(999_992)
    _ = AccessibilityText.readCharacterCount(
      of: element, tracked: element, origin: field.origin, observer: field.readObserver, minimum: 3
    ) { (.success, field.characterCount(in: field.origin) as NSNumber?) }
  default:
    // Interrupt the explicit command after a real count query, before it confirms the selection.
    field.onCountRead = {
      counts += 1
      withUnsafeCurrentTask { $0?.cancel() }
    }
    await Task { @MainActor in
      switch path {
      case "capture":
        #expect(throws: CommandStatus.stale) { try commands.selectedTextForAI().get() }
      case "recheck": #expect(!commands.recheckSelection(selection))
      default:
        let status = await commands.perform(.layout, settings: .init(smartFix: path == "smartFix"))
        #expect(status == .stale)
      }
    }.value
  }
  field.onCountRead = {}
  #expect(counts == 1)
  field.exposesCount = true
  field.reportedCount = nil
  let conflict = edit == "longer" || edit == "shorter"
  #expect(commands.hasUndo == !conflict)
  if conflict { field.view.string = "ไทย Jane" }
  let suffix = edit == "append" ? " Jane!" : " Jane"
  field.view.setSelectedRange(NSRange(location: field.view.string.utf16.count, length: 0))
  commands.textDidChange(valueChanged: true)
  #expect(await commands.undo() == (conflict ? .noUndo : .undone))
  #expect(field.replacementStarted == !conflict)
  #expect(field.view.string == (conflict ? "ไทย" : "wmp") + suffix)
  #expect(field.keyboardID == (conflict ? KeyboardLayout.thai : .english).rawValue)
}

@Test @MainActor func aCountConflictWhileWaitingStopsAnAlreadyClaimedUndo() async throws {
  let (field, commands) = commandFixture("wmp Jane")
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  field.selectText("ไทย")
  let selection = try commands.selectedTextForAI().get()
  field.useKeyboardTransport()
  let post = try #require(field.keyboardEvents)
  var posted = 0
  field.keyboardEvents = { event in
    posted += 1
    return post(event)
  }
  var waiting = false
  field.keyboardModifiers = { [unowned field, unowned commands] in
    if !waiting {
      waiting = true
      return .maskShift
    }
    field.insert("ไทย Bob")
    field.selectText("ไทย")
    #expect(!commands.stillSelects(selection))
    field.view.string = "ไทย Jane"
    field.selectText("ไทย")
    return []
  }
  #expect(await commands.undo() == .failed)
  #expect(waiting && posted == 0)
  #expect(field.view.string == "ไทย Jane")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  field.keyboardModifiers = { [] }
  #expect(await commands.undo() == .noUndo)
}

@Test(arguments: ["recheck", "cancelled", "moved", "foreign"]) @MainActor
func undoUsesTheCountFromTheOriginalFieldEvenWhenACommandStops(stage: String) async throws {
  let (field, commands) = commandFixture("Hi wmp")
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  let origin = field.origin
  field.selectText("Hi")
  let selection = try commands.selectedTextForAI().get()
  if stage == "foreign" { field.origin = UUID() }
  field.view.string = "Hi "
  field.selectText("Hi")
  if stage == "recheck" {
    #expect(!commands.recheckSelection(selection))
  } else {
    field.onCountRead = { [unowned field] in
      field.onCountRead = {}
      if stage == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
      if stage == "moved" { field.selectText("H") }
    }
    let status = await Task { @MainActor in
      if case .failure(let status) = commands.selectedTextForAI() { return status }
      return CommandStatus.resultReady
    }.value
    #expect(status == (stage == "foreign" ? .resultReady : .stale))
  }
  field.origin = origin
  field.view.string = "Hi ไทย"
  field.replacementStarted = false
  let changed = stage != "foreign"
  #expect(await commands.undo() == (changed ? .undoTextChanged : .undone))
  #expect(field.view.string == (changed ? "Hi ไทย" : "Hi wmp"))
  #expect(field.keyboardID == (changed ? KeyboardLayout.thai : .english).rawValue)
  #expect(field.replacementStarted == !changed)
}

@Test(arguments: ["short", "negative", "selection", "verified", "readback"]) @MainActor
func undoDistinguishesShortFieldsFromInconsistentCounts(stage: String) async throws {
  let (field, commands) = commandFixture("wmp")
  if stage == "readback" { field.reportedCount = 0 }
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  field.reportedCount = nil
  if stage == "short" { field.view.string = "ไ" }
  field.selectText("ไ")
  switch stage {
  case "negative": field.reportedCount = -1
  case "selection": field.reportedCount = 0
  case "verified": field.reportedCount = 1
  default: break
  }
  let reads = field.rangeReadCount
  commands.textDidChange(checkingUndo: stage == "verified")
  #expect(field.rangeReadCount == reads + (stage == "verified" ? 1 : 0))
  let changed = stage == "short"
  #expect(commands.hasUndo == !changed)
  field.reportedCount = nil
  field.view.string = "ไทย"
  #expect(await commands.undo() == (changed ? .undoTextChanged : .undone))
  #expect(field.view.string == (changed ? "ไทย" : "wmp"))
}

@Test @MainActor func emptyPreflightRetiresUndoBeforeAnEmptyLayoutCommand() async throws {
  let (field, commands) = commandFixture("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  field.view.string = ""
  let reads = field.rangeReadCount
  let target = AXUIElementCreateApplication(999_992)
  let (status, count) = AccessibilityText.readCharacterCount(
    of: target, tracked: target, origin: field.origin, observer: field.readObserver, minimum: 0
  ) { (.success, field.view.string.utf16.count as NSNumber) }
  try #require(
    AccessibilityText.zeroSelectionReadable(
      characterCountStatus: status, characterCount: count, supportsStringForRange: true
    ) { _ in
      Issue.record("An empty readable field needs no indexed read")
      return (.failure, nil)
    })
  try #require(await commands.perform(.layout, settings: .init()) == .nothingToConvert)
  #expect(field.rangeReadCount == reads)
  field.insert("ไทย")
  commands.textDidChange(valueChanged: true)
  #expect(await commands.undo() == .undoTextChanged)
  #expect(field.view.string == "ไทย" && field.keyboardID == KeyboardLayout.thai.rawValue)
}

@Test @MainActor func onlyCurrentAndConsistentAXCountsCanRetireUndo() async throws {
  let (field, commands) = commandFixture("wmp wmp")
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  let previous = try #require(field.readObserver)
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  let target = AXUIElementCreateApplication(999_992)
  let other = AXUIElementCreateApplication(999_993)
  let current = try #require(field.readObserver)
  func report(
    _ status: AXError, _ count: Int, target element: AXUIElement, observer: TextReadObserver,
    minimum: Int = 0
  ) {
    _ = AccessibilityText.readCharacterCount(
      of: element, tracked: target, origin: field.origin, observer: observer, minimum: minimum
    ) { (status, count as NSNumber) }
  }
  field.view.setSelectedRange(NSRange(location: 4, length: 3))
  commands.textDidChange(checkingUndo: false)
  report(.success, 8, target: target, observer: previous)
  report(.success, 8, target: other, observer: current)
  let origin = field.origin
  field.origin = UUID()
  report(.success, 8, target: target, observer: current)
  field.origin = origin
  report(.success, 0, target: target, observer: previous)
  report(.success, 0, target: other, observer: current)
  report(.cannotComplete, 0, target: target, observer: current)
  report(.attributeUnsupported, 0, target: target, observer: current)
  report(.success, -1, target: target, observer: current)
  report(.success, 2, target: target, observer: current, minimum: 3)
  report(.success, 7, target: target, observer: current)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "ไทย wmp")
}

@Test(arguments: ["verified", "cancelled", "moved"]) @MainActor
func undoUsesOnlyCompletedSelectionRechecksBeforeARefusedReplace(read: String) async throws {
  let field = TestField("private Jane")
  let commands = CommandController(field: field) { _, _, _ in "Hello" }
  field.selectText("private")
  try #require(await commands.perform(.rewrite, settings: .init()) == .replaced)
  field.selectText("Jane")
  let selection = try commands.selectedTextForAI().get()
  field.selectText("Hello")
  commands.textDidChange()
  field.selectText("Jane")
  field.onCountRead = { [unowned field] in
    field.onCountRead = {}
    if read == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
    if read == "moved" { field.selectText("Hello") }
  }
  let status = await Task { @MainActor in
    await commands.replaceAI(selection, with: "answer", eligible: { false })
  }.value
  try #require(status == .stale && field.view.string == "Hello Jane")
  let verified = read == "verified"
  if !verified { field.selectText("Hello") }
  field.insert(verified ? "Bob" : "Hello Bob")
  field.replacementStarted = false
  #expect(await commands.undo() == .noUndo)
  #expect(!field.replacementStarted)
  #expect(field.view.string == (verified ? "Hello Bob" : "Hello Bob Jane"))
}

@Test(arguments: ["smartFix", "replace"]) @MainActor
func conflictingTextDuringSelectionRecheckRetiresUndo(command: String) async throws {
  let field = TestField("private")
  let commands = CommandController(field: field) { _, _, _ in "Hello" }
  field.selectText("private")
  try #require(await commands.perform(.rewrite, settings: .init()) == .replaced)
  field.selectText("Hello")
  let reads = field.rangeReadCount
  field.onContextRead = { [unowned field] in
    guard field.rangeReadCount > reads else { return }
    field.onContextRead = {}
    field.view.string = "Other"
    field.selectText("Other")
  }
  let status: CommandStatus
  if command == "smartFix" {
    status = await commands.perform(.layout, settings: .init(smartFix: true))
  } else {
    let selection = try commands.selectedTextForAI().get()
    status = await commands.replaceAI(selection, with: "answer")
  }
  try #require(status == .stale && field.view.string == "Other")
  field.insert("Hello")
  #expect(await commands.undo() == .undoTextChanged)
  #expect(field.view.string == "Hello")
}

@Test(arguments: ["moved", "cancelled", "revised", "unreadable"]) @MainActor
func interruptedSmartFixCannotForgetAnObservedOverlap(interruption: String) async throws {
  let field = TestField("private Jane")
  let commands = CommandController(field: field) { _, _, _ in "Hello" }
  field.selectText("private")
  try #require(await commands.perform(.rewrite, settings: .init()) == .replaced)
  field.selectText("Hello")
  commands.textDidChange()
  field.selectText("Jane")
  let reads = field.rangeReadCount
  field.onContextRead = { [unowned field, unowned commands] in
    guard field.rangeReadCount > reads else { return }
    field.onContextRead = {}
    switch interruption {
    case "moved": field.selectText("Hello")
    case "cancelled": withUnsafeCurrentTask { $0?.cancel() }
    case "unreadable": field.canReadRange = false
    default:
      field.selectText("Hello")
      commands.textDidChange(valueChanged: true)
      field.selectText("Jane")
    }
  }
  let status = await Task { @MainActor in
    await commands.perform(.layout, settings: .init(smartFix: true))
  }.value
  #expect(status == .stale)
  field.canReadRange = true
  field.selectText("Hello")
  field.insert("Hello Bob")
  #expect(await commands.undo() == .noUndo)
  #expect(field.view.string == "Hello Bob Jane")
}

@Test(arguments: ["selection", "caret", "partial", "partialConflict", "foreign", "noCount"])
@MainActor
func undoUsesOnlyTheObservedIntersectionInTheSameField(read: String) async throws {
  let (field, commands) = commandFixture("🙂 wmp")
  let origin = field.origin
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  try #require(field.view.string == "🙂 ไทย" && field.keyboardID == KeyboardLayout.thai.rawValue)
  commands.contextChanged()
  if read == "foreign" { field.origin = UUID() }
  if read == "noCount" { field.exposesCount = false }
  field.view.string = read == "caret" ? "🙂 123" : "🙂 ไXย"
  switch read {
  case "selection":
    field.selectText("ไX")
    try #require(await commands.perform(.layout, settings: .init()) == .unconvertibleSelection)
  case "caret":
    field.view.setSelectedRange(NSRange(location: 6, length: 0))
    try #require(await commands.perform(.layout, settings: .init()) == .nothingToConvert)
  default:
    field.selectText(read == "partial" ? "🙂 ไ" : "🙂 ไX")
    _ = try commands.selectedTextForAI().get()
  }
  field.origin = origin
  field.view.string = "🙂 ไทย"
  let changed = read != "partial" && read != "foreign"
  #expect(await commands.undo() == (changed ? .undoTextChanged : .undone))
  #expect(field.view.string == (changed ? "🙂 ไทย" : "🙂 wmp"))
  #expect(field.keyboardID == (changed ? KeyboardLayout.thai : .english).rawValue)
}

@Test(arguments: ["cancelled", "moved", "switched", "revised", "foreign"]) @MainActor
func aConflictSurvivesInterruptionAfterReadingAISelection(change: String) async throws {
  let field = TestField("private")
  let commands = CommandController(field: field) { _, _, _ in "Hello" }
  field.selectText("private")
  try #require(await commands.perform(.rewrite, settings: .init()) == .replaced)
  let origin = field.origin
  if change == "foreign" { field.origin = UUID() }
  field.view.string = "Other"
  field.selectText("Other")
  field.onCountRead = { [unowned field, unowned commands] in
    field.onCountRead = {}
    field.view.string = "Hello"
    field.selectText("Hello")
    switch change {
    case "cancelled": withUnsafeCurrentTask { $0?.cancel() }
    case "moved": field.selectText("Hel")
    case "revised": commands.textDidChange(valueChanged: true, checkingUndo: false)
    case "foreign": field.origin = origin
    default: field.origin = UUID()
    }
  }
  let status = await Task { @MainActor in
    if case .failure(let status) = commands.selectedTextForAI() { return status }
    return CommandStatus.resultReady
  }.value
  try #require(status == .stale)
  field.origin = origin
  #expect(await commands.undo() == (change == "foreign" ? .undone : .undoTextChanged))
  #expect(field.view.string == (change == "foreign" ? "private" : "Hello"))
}

@Test(arguments: ["noMatch", "candidate", "unchanged", "unreadable"]) @MainActor
func autoReadsProtectUndoEvenWithoutAConversion(stage: String) async throws {
  let field = TestField("private")
  let commands = CommandController(field: field) { _, _, _ in "l;ylf" }
  field.selectText("private")
  try #require(await commands.perform(.rewrite, settings: .init()) == .replaced)
  for key in ["u", " "] {
    commands.typed(key, layout: .english)
    field.insert(key)
  }
  if stage == "candidate" {
    try #require(commands.detect(.auto)?.source == "l;ylfu ")
  }
  let changed = stage == "candidate" || stage == "noMatch"
  if changed {
    field.view.string = "123456 "
    field.view.setSelectedRange(NSRange(location: 7, length: 0))
  }
  let reads = field.rangeReadCount
  if stage == "candidate" {
    commands.validateContext(checkingUndo: false)
    #expect(!commands.hasCandidate)
  } else {
    field.canReadRange = stage != "unreadable"
    #expect((commands.detect(.auto) != nil) == (stage == "unchanged"))
    field.canReadRange = true
  }
  if stage != "unreadable" { #expect(field.rangeReadCount == reads + 1) }
  field.view.string = "l;ylfu "
  #expect(await commands.undo() == (changed ? .undoTextChanged : .undone))
  #expect(field.view.string == (changed ? "l;ylfu " : "privateu "))
}

@Test(arguments: ["repeat", "undo", "unreadable"]) @MainActor
func aRefusedRestoreCannotReviveAContradictedResult(stage: String) async throws {
  let (field, commands) = commandFixture("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  let caret = field.view.selectedRange()
  if stage == "repeat" {
    field.view.string = "123"
    field.view.setSelectedRange(caret)
    let reads = field.rangeReadCount
    field.onContextRead = { [unowned field] in
      guard field.rangeReadCount > reads else { return }
      field.onContextRead = {}
      field.canReadRange = false
    }
    try #require(await commands.perform(.layout, settings: .init()) == .unavailable)
  } else {
    field.useKeyboardTransport()
    var readsAtChange: Int?
    field.keyboardModifiers = { [unowned field] in
      guard readsAtChange == nil else { return [] }
      readsAtChange = field.rangeReadCount
      if stage == "unreadable" {
        field.canReadRange = false
      } else {
        field.view.string = "123"
        field.view.setSelectedRange(caret)
      }
      return .maskShift
    }
    try #require(await commands.undo() == .failed)
    let reads = try #require(readsAtChange)
    try #require(field.rangeReadCount == reads + 1)
    field.keyboardEvents = nil
  }
  field.canReadRange = true
  field.view.string = "ไทย"
  #expect(await commands.undo() == (stage == "unreadable" ? .undone : .undoTextChanged))
  #expect(field.view.string == (stage == "unreadable" ? "wmp" : "ไทย"))
  #expect(field.keyboardID == (stage == "unreadable" ? KeyboardLayout.english : .thai).rawValue)
}

@Test @MainActor func undoMovesALaterSelectionByTheLengthChange() async {
  let result = NSRange(location: 10, length: 8)
  func after(_ location: Int, _ length: Int = 0) -> NSRange {
    CommandController.selectionAfterUndo(
      NSRange(location: location, length: length), result: result, restored: 3)
  }
  #expect(after(18) == NSRange(location: 13, length: 0))
  #expect(after(25, 4) == NSRange(location: 20, length: 4))
  #expect(after(2, 8) == NSRange(location: 2, length: 8))
  #expect(after(10) == NSRange(location: 10, length: 0))
  #expect(after(12) == NSRange(location: 13, length: 0))
  #expect(after(5, 30) == NSRange(location: 13, length: 0))
  // A translation result is longer than its source; text typed after it stays in place.
  let field = TestField("ก่อน hello")
  field.view.setSelectedRange(NSRange(location: 5, length: 5))
  let commands = CommandController(field: field) { _, _, _ in "a much longer result" }
  #expect(
    await commands.perform(.translation, settings: .init())
      == .replaced)
  commands.typed(" ต่อ", layout: .thai)
  field.insert(" ต่อ")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "ก่อน hello ต่อ")
  #expect(field.view.selectedRange() == NSRange(location: 14, length: 0))
}

@Test @MainActor func undoRefusesOnceTheResultMovedChangedOrLeftItsTextOrigin() async {
  for change in 0..<3 {
    let (field, commands) = commandFixture("prefix l;ylfu")
    var invalidations = 0
    commands.onUndoInvalidated = { invalidations += 1 }
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    switch change {
    case 0: field.view.insertText("x", replacementRange: NSRange(location: 9, length: 1))
    case 1: field.view.insertText("x", replacementRange: NSRange(location: 0, length: 0))
    default: field.origin = UUID()
    }
    let expected = field.view.string
    #expect(await commands.undo() == (change == 2 ? .noUndo : .undoTextChanged))
    #expect(invalidations == 1)
    #expect(field.view.string == expected)
    #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
    // The reason stays until a new command has work to do.
    #expect(await commands.undo() == (change == 2 ? .noUndo : .undoTextChanged))
    #expect(await commands.perform(.translation, settings: .init()) == .noSelection)
    #expect(await commands.undo() == (change == 2 ? .noUndo : .undoTextChanged))
    if change < 2 {
      #expect(await commands.perform(.layout, settings: .init()) == .replaced)
      #expect(await commands.undo() == .undone)
      #expect(await commands.undo() == .noUndo)
    }
  }
}

@Test @MainActor func undoLifetimeEndsOnceAndReplacementStillNeedsItsSelection() async {
  let (_, commands) = commandFixture("l;ylfu")
  var invalidations = 0
  commands.onUndoInvalidated = { invalidations += 1 }
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  commands.typed("x", layout: .thai)
  commands.expireUndo()
  commands.expireUndo()
  #expect(invalidations == 1)
  #expect(await commands.undo() == .noUndo)
  // Relaxing the gate is for Undo only: a Replacement still fails when the Selection moves.
  let late = TestField("ก่อน hello หลัง")
  late.view.setSelectedRange(NSRange(location: 5, length: 5))
  let ai = CommandController(field: late) { _, _, _ in
    late.view.setSelectedRange(NSRange(location: 0, length: 0))
    return "result"
  }
  #expect(
    await ai.perform(.translation, settings: .init()) == .stale)
  #expect(late.view.string == "ก่อน hello หลัง")
}

@MainActor func commandFixture(_ text: String) -> (TestField, CommandController) {
  let field = TestField(text)
  return (field, CommandController(field: field))
}

@MainActor private func waitUntil(
  _ description: String,
  timeout: Duration = .seconds(3),
  sourceLocation: SourceLocation = #_sourceLocation,
  _ condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while !condition() {
    guard ContinuousClock.now < deadline else {
      try #require(
        condition(), "Timed out after \(timeout) waiting for \(description)",
        sourceLocation: sourceLocation)
      return
    }
    try Task.checkCancellation()
    await Task.yield()
  }
}

/// A mock callback's reply can arrive before or after the test starts waiting.
@MainActor private final class PendingReply {
  private var continuation: CheckedContinuation<String, Never>?
  private var reply: String?

  var isWaiting: Bool { continuation != nil }

  func wait() async -> String {
    if let reply { return reply }
    return await withCheckedContinuation { continuation in
      self.continuation = continuation
    }
  }

  /// The first reply wins so cleanup can finish a late waiter without a double resume.
  func resume(with reply: String) {
    guard self.reply == nil else { return }
    self.reply = reply
    continuation?.resume(returning: reply)
    continuation = nil
  }
}

@MainActor final class TestField: TextAccess {
  let view = NSTextView()
  var readObserver: TextReadObserver?
  var origin = UUID()
  var keyboardID = KeyboardLayout.english.rawValue
  var protected = false
  var keyboardIsElsewhere = false
  /// As in the app, a panel hides the field except from Pim's own write.
  private(set) var isWriting = false
  private var isHidden: Bool { protected || (keyboardIsElsewhere && !isWriting) }
  /// macOS is asked whether the keyboard is still here. A key or a panel can come meanwhile.
  var onKeyboardQuestion: () -> Void = {}
  var afterKeyboardQuestion: () -> Void = {}
  var isTerminal = false
  /// A web editor in which a write could join two lines.
  var hidesLineEnds = false
  var lineRefusal = CommandStatus.lineBelow
  func refusal(toPasteOver context: TextContext) -> CommandStatus? {
    hidesLineEnds ? lineRefusal : nil
  }
  var exposesContext = true
  var canReadRange = true
  var rejectReadAcross: Int?
  var mayRead: (NSRange) -> Bool = { _ in true }
  var rejectsSplitSurrogates = false
  var readTimesOut = false
  var rangeReadCount = 0
  var rangeContext: (() -> TextContext?)?
  var nativeParagraphStart: Int?
  var replacementDelay: Duration?
  var replacementStarted = false
  /// Chromium keeps the Selection on the replaced text instead of collapsing it.
  var retainsSelection = false
  var corruptsReplacement = false
  var dropsReplacement = false
  var collapses = 0
  var axWrite: ((NSRange, String) -> Void)?
  var usesSelectedText = false
  var selectedTextStatus: AXError = .success
  var beforeWrite: () -> Void = {}
  var refusesWrite = false
  var onReplacement: () -> Void = {}
  enum AXRefusal { case range, selectedText, lostReply }
  var axRefusal: AXRefusal?
  var forDictation = false
  /// An app that takes a write through one of the two AX setters. The checks around the setter are
  /// the ones of `AccessibilityText.write`, in the same order.
  struct AXSetter {
    enum Kind { case range, selectedText }
    let kind: Kind
    /// The app is in front and no password field has the focus.
    let isFront: @MainActor () -> Bool
    let write: @MainActor (NSRange, String) -> (status: AXError, accepted: Bool?)
  }
  var axSetter: AXSetter?
  /// `AccessibilityText` keeps the field of a write and reads it without asking for the focus.
  private(set) var readsSavedField = false
  var willReplace: () -> Void = {}
  var keyboardEvents: (@MainActor (CGEvent) -> Bool)?
  var canDispatch: (ReplacementEvidence) -> Bool = { _ in true }
  var keyboardModifiers: @MainActor () -> CGEventFlags = { [] }
  var onContextRead: () -> Void = {}
  var afterContextRead: () -> Void = {}
  var readCharacterCount: (() -> Int?)?
  var onCountRead: () -> Void = {}
  var exposesCount = true
  var reportedCount: Int?
  /// A selection that a text view would move to whole letters.
  var reportedSelection: NSRange?
  var afterRead: ((NSRange) -> Void)?

  init(_ text: String) {
    view.string = text
    view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
  }

  func insert(_ text: String) {
    view.insertText(text, replacementRange: view.selectedRange())
  }

  func selectText(_ text: String) {
    view.setSelectedRange((view.string as NSString).range(of: text))
  }

  func useKeyboardTransport() {
    keyboardEvents = { [unowned self] event in
      guard event.type == .keyDown else { return true }
      switch event.getIntegerValueField(.keyboardEventKeycode) {
      case 123 where event.flags.contains(.maskShift): view.moveLeftAndModifySelection(nil)
      case 123: view.moveLeft(nil)
      case 124: view.moveRight(nil)
      default: insert(NSEvent(cgEvent: event)!.characters!)
      }
      return true
    }
  }

  // As in KeyboardFocus, a live temporary selection gets no new system question.
  private var lastKeyboardAnswer = true
  private func keyboardStays() -> Bool {
    onKeyboardQuestion()
    defer { afterKeyboardQuestion() }
    lastKeyboardAnswer = !keyboardIsElsewhere
    return lastKeyboardAnswer
  }

  var context: TextContext? {
    onContextRead()
    defer { afterContextRead() }
    return isHidden || !exposesContext
      ? nil : TextContext(origin: origin, selection: reportedSelection ?? view.selectedRange())
  }

  func paragraphStart(in origin: UUID) -> Int? {
    view.selectedRange().length == 0 ? nativeParagraphStart : nil
  }

  func characterCount(in origin: UUID) -> Int? {
    onCountRead()
    guard exposesCount && origin == self.origin && !protected else { return nil }
    if let readCharacterCount { return readCharacterCount() }
    return reportedCount ?? view.string.utf16.count
  }

  func read(_ range: NSRange, in origin: UUID, checking: (TextContext?) -> Bool) -> String? {
    rangeReadCount += 1
    if let rangeContext {
      let current = rangeContext()
      guard checking(current), current?.origin == origin else { return nil }
    }
    if readTimesOut {
      _ = FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
        FocusedElement.query(AXUIElementCreateApplication(999_994)) { .cannotComplete }
      }
      return nil
    }
    guard origin == self.origin, !isHidden, canReadRange, mayRead(range), range.location >= 0,
      NSMaxRange(range) <= view.string.utf16.count
    else { return nil }
    if rejectsSplitSurrogates, range.length > 0,
      (0xDC00...0xDFFF).contains((view.string as NSString).character(at: range.location))
    {
      return nil
    }
    if let rejectReadAcross, range.location <= rejectReadAcross,
      NSMaxRange(range) > rejectReadAcross
    {
      return nil
    }
    let text = (view.string as NSString).substring(with: range)
    readObserver?.observe(origin, .text(range, text))
    afterRead?(range)
    return text
  }

  var rejectsSelect = false
  var beforeSelect: (NSRange) -> Void = { _ in }
  var onRejectedSelection: (() -> Void)?
  var setSelection: ((NSRange) -> Void)?

  func replace(
    _ snapshot: TextSnapshot, with text: FieldText, caret: CaretTarget,
    evidence: ReplacementEvidence, mayBegin: @MainActor (NSRange) -> Bool
  ) async -> WriteResult {
    let text = text.string
    guard evidence.confirm(matches(snapshot)) else { return .notStarted }
    guard !hidesLineEnds else { return .refused(lineRefusal) }
    isWriting = true
    defer { isWriting = false }
    willReplace()
    func keyboardWrite() async -> WriteResult {
      guard let keyboardEvents else { return .notStarted }
      // In-memory events only. Creating a private source requires a live WindowServer.
      return await KeyboardReplacement.replace(
        snapshot, with: text, caret: caret, field: self, evidence: evidence,
        forDictation: forDictation, modifiers: keyboardModifiers,
        eventSource: {
          CGEventSource(stateID: .privateState) ?? CGEventSource(stateID: .combinedSessionState)
        }, checkKeyboard: keyboardStays,
        keyboardStays: {
          self.origin == snapshot.context.origin && !self.protected && !self.keyboardIsElsewhere
            && self.lastKeyboardAnswer
        },
        mayBegin: mayBegin,
        post: {
          self.canDispatch(evidence)
            && KeyboardReplacement.mayPost(
              $0, evidence: evidence, keyboardStays: self.lastKeyboardAnswer)
            && keyboardEvents($0)
        })
    }
    if let axSetter {
      let direct = await write(
        snapshot, with: text, through: axSetter, caret: caret, evidence: evidence,
        mayBegin: mayBegin)
      if forDictation || evidence.isHeldBack { return direct }
      return await AccessibilityText.replaceWithKeyboardFallback(
        direct, canFallback: { evidence.mayPrepare && self.matches(snapshot) },
        keyboardWrite: keyboardWrite)
    }
    if let axRefusal {
      let direct: WriteResult
      if axRefusal == .selectedText {
        direct = await AccessibilityText.replaceSelectedText(
          snapshot, with: text, caret: caret, evidence: evidence,
          context: { self.context }, read: read,
          select: {
            self.beforeSelect($0)
            self.view.setSelectedRange($0)
            return true
          },
          characterCount: { self.characterCount(in: snapshot.context.origin) },
          confirmedCount: characterCount(ifMatching:), forDictation: forDictation,
          mayPrepareSelection: {
            !snapshot.isAutoCorrection || mayBegin(snapshot.context.selection)
          },
          mayBegin: { mayBegin(snapshot.range) }, checkKeyboard: keyboardStays,
          keyboardStays: { self.lastKeyboardAnswer && self.origin == snapshot.context.origin },
          write: { _ in
            self.replacementStarted = true
            return .attributeUnsupported
          })
      } else {
        guard
          var length = evidence.measure(
            characterCount(in: snapshot.context.origin), replacing: snapshot, with: text)
        else { return .sourceChanged }
        direct = await AccessibilityText.replaceRange(
          snapshot, with: text, caret: caret,
          window: { self.textBeforeInsertionPoint { evidence.confirm($0 == snapshot.context) } },
          matches: {
            mayBegin(snapshot.context.selection)
              && evidence.confirm(self.matches($0) && self.context == $0.context)
          },
          matchesCount: { length.stillMatches(self.characterCount(ifMatching: snapshot.context)) },
          maySubmit: { evidence.mayWrite(ifKeyboardStays: self.keyboardStays()) },
          write: { _, _ in
            self.replacementStarted = true
            return axRefusal == .lostReply ? (.cannotComplete, nil) : (.success, false)
          },
          readback: { range, text, caret in
            await self.replacementReadback(
              origin: snapshot.context.origin, range: range, text: text, caret: caret,
              expectedCharacterCount: length.expected, source: snapshot)
          })
      }
      if forDictation || evidence.isHeldBack { return direct }
      return await AccessibilityText.replaceWithKeyboardFallback(
        direct, canFallback: { evidence.mayPrepare && self.matches(snapshot) },
        keyboardWrite: keyboardWrite)
    }
    if let axWrite {
      let origin = snapshot.context.origin
      if usesSelectedText {
        let direct = await AccessibilityText.replaceSelectedText(
          snapshot, with: text, caret: caret, evidence: evidence, context: { self.context },
          read: read,
          select: { range in
            guard let current = self.context, current.origin == origin else { return false }
            return self.select(range, from: current)
          },
          characterCount: { self.characterCount(in: origin) },
          confirmedCount: characterCount(ifMatching:), forDictation: forDictation,
          mayPrepareSelection: {
            !snapshot.isAutoCorrection || mayBegin(snapshot.context.selection)
          },
          mayBegin: { mayBegin(snapshot.range) }, checkKeyboard: keyboardStays,
          keyboardStays: { self.lastKeyboardAnswer && self.origin == snapshot.context.origin },
          write: { value in
            axWrite(self.view.selectedRange(), value)
            return self.selectedTextStatus
          })
        if evidence.isHeldBack { return direct }
        return await AccessibilityText.replaceWithKeyboardFallback(
          direct,
          canFallback: {
            self.keyboardEvents != nil && evidence.mayPrepare && self.matches(snapshot)
          },
          keyboardWrite: keyboardWrite)
      }
      return await AccessibilityText.replaceRange(
        snapshot, with: text, caret: caret, window: textBeforeInsertionPoint,
        matches: { mayBegin(snapshot.context.selection) && evidence.confirm(self.matches($0)) },
        maySubmit: { evidence.mayWrite(ifKeyboardStays: self.keyboardStays()) },
        write: { range, value in
          axWrite(range, value)
          return (.success, true)
        },
        readback: { range, value, target in
          await self.waitForReplacement(
            origin: origin, range: range, text: value, caret: target,
            observing: snapshot.restoreSelection, layout: snapshot.layoutWrite,
            read: { self.read(range, in: origin) }, confirm: { self.context == $0 })
        })
    }
    if keyboardEvents != nil { return await keyboardWrite() }
    beforeWrite()
    guard !refusesWrite, mayBegin(snapshot.context.selection) else { return .notStarted }
    replacementStarted = true
    snapshot.layoutWrite?.submit(
      NSRange(location: snapshot.range.location, length: text.utf16.count),
      replacing: snapshot.context.selection)
    if let replacementDelay {
      Task { @MainActor in
        try? await Task.sleep(for: replacementDelay)
        // A field that acknowledges the write and keeps its text.
        guard !dropsReplacement else { return }
        let written = corruptsReplacement ? text + "!" : text
        view.insertText(written, replacementRange: snapshot.range)
        if retainsSelection {
          view.setSelectedRange(
            NSRange(location: snapshot.range.location, length: written.utf16.count))
        }
        onReplacement()
      }
      return WriteResult(
        readback: await replacementReadback(
          origin: snapshot.context.origin,
          range: NSRange(location: snapshot.range.location, length: text.utf16.count), text: text,
          caret: caret, expectedCharacterCount: nil, source: snapshot))
    }
    view.insertText(text, replacementRange: snapshot.range)
    if case .bestEffort(let selection) = caret, !rejectsSelect { view.setSelectedRange(selection) }
    guard let context else { return .unverified }
    return .written(
      TextSnapshot(
        context: context,
        range: NSRange(location: snapshot.range.location, length: text.utf16.count), text: text))
  }

  private func readSaved(_ range: NSRange, in origin: UUID) -> String? {
    readsSavedField = true
    defer { readsSavedField = false }
    return read(range, in: origin, checking: { _ in true })
  }

  private func write(
    _ snapshot: TextSnapshot, with text: String, through setter: AXSetter, caret: CaretTarget,
    evidence: ReplacementEvidence, mayBegin: @MainActor (NSRange) -> Bool
  ) async -> WriteResult {
    let origin = snapshot.context.origin
    let minimum = max(NSMaxRange(snapshot.range), NSMaxRange(snapshot.context.selection))
    func observed(_ count: Int?) -> Int? {
      if let count, count >= minimum { readObserver?.observe(origin, .count(count)) }
      return count
    }
    if setter.kind == .selectedText {
      return await AccessibilityText.replaceSelectedText(
        snapshot, with: text, caret: caret, evidence: evidence, context: { self.context },
        read: readSaved,
        select: { range in
          self.beforeSelect(range)
          if self.rejectsSelect { return false }
          if let setSelection = self.setSelection {
            setSelection(range)
          } else {
            self.view.setSelectedRange(range)
          }
          return true
        },
        characterCount: { observed(self.characterCount(in: origin)) },
        confirmedCount: { observed(self.characterCount(ifMatching: $0)) },
        forDictation: forDictation,
        mayPrepareSelection: { !snapshot.isAutoCorrection || mayBegin(snapshot.context.selection) },
        mayBegin: { mayBegin(snapshot.range) }, checkKeyboard: keyboardStays,
        keyboardStays: {
          self.origin == origin && setter.isFront() && self.lastKeyboardAnswer
        },
        write: { setter.write(snapshot.range, $0).status })
    }
    guard
      var length = evidence.measure(
        observed(characterCount(in: origin)), replacing: snapshot, with: text)
    else { return .sourceChanged }
    return await AccessibilityText.replaceRange(
      snapshot, with: text, caret: caret,
      window: {
        let window = self.textBeforeInsertionPoint { evidence.confirm($0 == snapshot.context) }
        return evidence.confirm(snapshot.allowsAlignment(window)) ? window : nil
      },
      matches: {
        evidence.mayPrepare && mayBegin(snapshot.context.selection)
          && evidence.confirm(self.matches($0) && self.context == $0.context)
      },
      matchesCount: {
        length.stillMatches(observed(self.characterCount(ifMatching: snapshot.context)))
      },
      maySubmit: {
        evidence.mayWrite(ifKeyboardStays: self.keyboardStays())
          && evidence.permitsPreparation(forDictation: self.forDictation) {
            mayBegin(snapshot.context.selection)
          }
      },
      write: setter.write,
      readback: { range, text, caret in
        await self.verifiedReplacement(
          origin: origin, range: range, text: text, caret: caret,
          expectedCharacterCount: length.expected, source: snapshot, placeholder: nil)?.snapshot
      })
  }

  func select(
    _ range: NSRange, from expected: TextContext, maySelect: @MainActor () -> Bool,
    onMismatch: @MainActor (TextContext?) -> Void
  ) -> Bool {
    beforeSelect(range)
    guard matchesContext(expected, onMismatch: onMismatch), maySelect() else {
      return false
    }
    if rejectsSelect {
      onRejectedSelection?()
      return false
    }
    if view.selectedRange().length > 0, range.length == 0 { collapses += 1 }
    if let setSelection { setSelection(range) } else { view.setSelectedRange(range) }
    return true
  }

  var beforeHolds: () -> Void = {}
  var afterHolds: () -> Void = {}

  /// The app reads the saved field here, so a panel in front of it changes nothing.
  func holds(_ snapshot: TextSnapshot) -> Bool {
    beforeHolds()
    let writes = isWriting
    isWriting = true
    defer {
      isWriting = writes
      afterHolds()
    }
    return read(snapshot.range, in: snapshot.context.origin).map {
      matchesSourceText($0, expected: snapshot.text)
    } ?? false
  }

  var rejectsKeyboardSelect = false

  func selectKeyboard(_ id: String) -> Bool {
    if rejectsKeyboardSelect { return false }
    keyboardID = id
    return true
  }
}

@Test(
  arguments: [
    "selection", "value", "both", "delayed", "atWrite", "move", "origin", "wrongPrefix", "rebound",
  ])
@MainActor func keyboardUndoChecksThePublishedCombiningMarkExpansion(change: String) async throws {
  let prefix = change == "wrongPrefix" ? "x" : ""
  let (field, commands) = commandFixture(prefix + "กy[")
  let suffix = NSRange(location: prefix.utf16.count + 1, length: 2)
  let cluster = NSRange(location: prefix.utf16.count, length: 3)
  let entry = NSRange(location: 0, length: 0)
  field.view.setSelectedRange(suffix)
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  try #require(field.view.string == prefix + "กับ")
  field.view.setSelectedRange(entry)
  commands.textDidChange(checkingUndo: false)
  let revision = commands.undoSelectionRevision
  let moved = ["move", "origin", "wrongPrefix", "rebound"].contains(change)
  var requests: [NSRange] = []
  field.setSelection = { [unowned field, unowned commands] requested in
    requests.append(requested)
    guard requested == suffix else {
      field.view.setSelectedRange(requested)
      commands.textDidChange()
      return
    }
    let publish = { [unowned field, unowned commands] in
      let origin = field.origin
      if change == "origin" { field.origin = UUID() }
      field.view.setSelectedRange(
        change == "wrongPrefix" ? NSRange(location: 0, length: 4) : cluster)
      if change == "atWrite" { return }
      commands.textDidChange(valueChanged: change == "value", checkingUndo: false)
      if change == "rebound" {
        let last = NSRange(location: 2, length: 1)
        field.view.setSelectedRange(last)
        #expect(field.view.selectedRange() == last)
        commands.textDidChange(checkingUndo: false)
        field.view.setSelectedRange(cluster)
        commands.textDidChange(checkingUndo: false)
      }
      if change == "both" { commands.textDidChange(valueChanged: true) }
      if change == "move" {
        field.view.setSelectedRange(entry)
        commands.textDidChange(checkingUndo: false)
      }
      if change == "move" || change == "origin" {
        field.origin = origin
        field.view.setSelectedRange(cluster)
        commands.textDidChange(checkingUndo: false)
      }
    }
    if change == "delayed" { Task { @MainActor in publish() } } else { publish() }
  }
  var writes: [String] = []
  field.keyboardEvents = { [unowned field, unowned commands] event in
    if event.type == .keyDown {
      let text = NSEvent(cgEvent: event)!.characters!
      if change == "atWrite" { commands.textDidChange(checkingUndo: false) }
      writes.append(text)
      field.insert(text)
      commands.textDidChange(valueChanged: true)
    }
    return true
  }
  let status = await commands.undo()
  #expect(requests.first == suffix)
  #expect((commands.undoSelectionRevision != revision) == moved)
  #expect(status == (moved ? CommandStatus.failed : .undone))
  #expect(writes == (moved ? [] : ["กy["]))
  #expect(field.view.string == prefix + (moved ? "กับ" : "กy["))
  #expect(field.keyboardID == (moved ? KeyboardLayout.thai : .english).rawValue)
  #expect(!commands.canRepeatLayout && commands.hasUndo == moved)
}

@Test(arguments: [false, true]) @MainActor
func abortedKeyboardUndoRecognizesOnlyItsOwnReturnToTheEntryCaret(interrupted: Bool) async throws {
  let (field, commands) = commandFixture("wmp tail")
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  let entry = NSRange(location: 8, length: 0)
  field.view.setSelectedRange(entry)
  commands.textDidChange()
  let revision = commands.undoSelectionRevision
  field.rejectsSelect = true
  var arrows = 0
  var restored: [NSRange] = []
  field.setSelection = { [unowned field, unowned commands] range in
    restored.append(range)
    field.view.setSelectedRange(range)
    commands.textDidChange()
  }
  field.keyboardEvents = { [unowned field, unowned commands] event in
    if event.type == .keyUp { return true }
    #expect(event.getIntegerValueField(.keyboardEventKeycode) == 123)
    arrows += 1
    guard arrows == 1 else { return false }
    field.view.moveLeft(nil)
    commands.textDidChange()
    field.rejectsSelect = false
    if interrupted {
      let current = field.view.selectedRange()
      field.view.setSelectedRange(entry)
      commands.textDidChange()
      field.view.setSelectedRange(current)
      commands.textDidChange()
    }
    return true
  }
  #expect(await commands.undo() == .failed)
  #expect(arrows == (interrupted ? 1 : 2))
  #expect(restored == [entry] && field.view.selectedRange() == entry)
  #expect((commands.undoSelectionRevision != revision) == interrupted)
  #expect(commands.hasUndo && field.view.string == "ไทย tail")
  field.keyboardEvents = nil
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp tail")
}

@Test(arguments: ["retained", "move", "rebound", "logical"])
@MainActor func indexedUndoTracksTheExpandedWriteUntilTheEditorCollapsesIt(
  publication: String
) async throws {
  let (field, commands) = commandFixture("กy[")
  let logical = NSRange(location: 1, length: 2)
  let full = NSRange(location: 0, length: 3)
  field.view.setSelectedRange(logical)
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  try #require(field.view.string == "กับ")
  let revision = commands.undoSelectionRevision
  let moved = publication != "retained"
  var writes = 0
  field.axWrite = { [unowned field, unowned commands] range, text in
    field.axWrite = nil
    writes += 1
    #expect(range == full && text == "กy[")
    field.view.insertText(text, replacementRange: range)
    field.view.setSelectedRange(publication == "logical" ? logical : full)
    commands.textDidChange(valueChanged: true)
    if publication == "move" {
      field.view.setSelectedRange(NSRange(location: 1, length: 0))
      commands.textDidChange()
      field.view.setSelectedRange(full)
      commands.textDidChange()
    }
    if publication == "logical" {
      field.view.setSelectedRange(full.endCaret)
      commands.textDidChange()
    }
  }
  field.setSelection = { [unowned field, unowned commands] range in
    field.view.setSelectedRange(range)
    commands.textDidChange()
    if publication == "rebound" {
      field.view.setSelectedRange(full)
      commands.textDidChange()
      field.view.setSelectedRange(range)
      commands.textDidChange()
    }
  }
  #expect(await commands.perform(.layout, settings: .init()) == .undone)
  #expect(writes == 1 && field.view.string == "กy[")
  #expect((commands.undoSelectionRevision != revision) == moved)
  #expect(commands.canRepeatLayout == !moved)
  if !moved {
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    #expect(field.view.string == "กับ" && commands.hasUndo)
  }
}

@Test @MainActor func delayedRangeReplacementAndUndoWaitForVerifiedText() async {
  let field = TestField("ก่อน 👩🏽‍💻 l;ylfu ")
  field.replacementDelay = .milliseconds(20)
  let commands = CommandController(field: field)
  field.onReplacement = { commands.textDidChange() }
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ก่อน 👩🏽‍💻 สวัสดี ")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "ก่อน 👩🏽‍💻 l;ylfu ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(field.collapses == 0)
}

@Test @MainActor func chromiumReadbackCollapsesRetainedSelectionBeforeRetainingUndo() async {
  let field = TestField("prefix l;ylfu suffix")
  field.replacementDelay = .milliseconds(20)
  field.retainsSelection = true
  field.view.setSelectedRange(NSRange(location: 7, length: 6))
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix สวัสดี suffix")
  #expect(field.view.selectedRange() == NSRange(location: 13, length: 0))
  #expect(field.collapses == 1)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix l;ylfu suffix")
  #expect(field.collapses == 2)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix สวัสดี suffix")
}

@Test @MainActor func chromiumReadbackStillFailsWhenTextDiffers() async {
  let field = TestField("prefix l;ylfu suffix")
  field.replacementDelay = .milliseconds(20)
  field.retainsSelection = true
  field.corruptsReplacement = true
  field.view.setSelectedRange(NSRange(location: 7, length: 6))
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .unverified)
  #expect(field.collapses == 0)
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func invalidationDuringReadbackCannotRetainUndo() async throws {
  let field = TestField("original")
  field.replacementDelay = .milliseconds(20)
  field.view.setSelectedRange(NSRange(location: 0, length: 8))
  let commands = CommandController(field: field) { _, _, _ in "replacement" }
  let task = Task {
    await commands.perform(.translation, settings: .init())
  }
  defer { task.cancel() }
  try await waitUntil("replacement to start") { field.replacementStarted }
  commands.invalidate()
  #expect(await task.value == .stale)
  #expect(await commands.undo() == .noUndo)
  #expect(
    await commands.perform(.translation, settings: .init())
      == .noSelection)
}

@Test(arguments: [true, false]) @MainActor
func layoutWriteOutcomeDecidesWhetherEarlierUndoSurvives(written: Bool) async {
  let field = TestField("wmp l;ylfu")
  field.view.setSelectedRange(NSRange(location: 0, length: 3))
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ไทย l;ylfu")
  field.view.setSelectedRange((field.view.string as NSString).range(of: "l;ylfu"))
  if written {
    field.replacementDelay = .milliseconds(20)
    field.onReplacement = { commands.contextChanged() }
    #expect(await commands.perform(.layout, settings: .init()) == .stale)
    #expect(field.view.string == "ไทย สวัสดี")
  } else {
    field.useKeyboardTransport()
    var waiting = false
    field.keyboardModifiers = {
      if !waiting {
        waiting = true
        commands.contextChanged()
        return .maskCommand
      }
      return []
    }
    #expect(await commands.perform(.layout, settings: .init()) == .stale)
    #expect(waiting)
    #expect(field.view.string == "ไทย l;ylfu")
  }
  field.replacementDelay = nil
  field.keyboardEvents = nil
  #expect(await commands.undo() == (written ? .noUndo : .undone))
  #expect(field.view.string == (written ? "ไทย สวัสดี" : "wmp l;ylfu"))
}

@Test @MainActor func undoInvalidationNotifiesOnceAfterExternalTextDrift() async {
  let (field, commands) = commandFixture("l;ylfu")
  var invalidations = 0
  commands.onUndoInvalidated = { invalidations += 1 }
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  field.view.string = "changed directly"
  commands.validateContext()
  commands.validateContext()
  #expect(invalidations == 1)
  #expect(await commands.undo() == .undoTextChanged)
}

@Test @MainActor func undoInvalidationDoesNotFireForVerifiedReplacementOrUndo() async {
  let field = TestField("l;ylfu")
  field.replacementDelay = .milliseconds(1)
  let commands = CommandController(field: field)
  var invalidations = 0
  commands.onUndoInvalidated = { invalidations += 1 }
  field.onReplacement = { commands.textDidChange() }
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  commands.validateContext()
  #expect(invalidations == 0)
  #expect(await commands.undo() == .undone)
  #expect(invalidations == 0)
}

@Test @MainActor func readbackRejectsUnchangedTextMovedCaretAndOrigin() async {
  let field = TestField("original")
  let range = NSRange(location: 0, length: 8)
  #expect(
    await field.replacementReadback(origin: field.origin, range: range, text: "replaced") == nil)
  field.view.string = "replaced"
  field.view.setSelectedRange(NSRange(location: 0, length: 0))
  #expect(
    await field.replacementReadback(origin: field.origin, range: range, text: "replaced") == nil)
  #expect(await field.replacementReadback(origin: UUID(), range: range, text: "replaced") == nil)
  let cancelled = Task {
    await field.replacementReadback(origin: field.origin, range: range, text: "replaced") == nil
  }
  cancelled.cancel()
  #expect(await cancelled.value)
  #expect(field.collapses == 0)
}

@Test @MainActor func unreadableRangesAreRejectedBeforeReplacement() async {
  let field = TestField("original")
  field.view.setSelectedRange(NSRange(location: 0, length: 8))
  field.canReadRange = false
  let commands = CommandController(field: field) { _, _, _ in
    Issue.record("Translation must not receive an unreadable Selection")
    return "replacement"
  }
  #expect(
    await commands.perform(
      .translation, settings: .init())
      == .unavailable)
  #expect(field.view.string == "original")
  field.view.setSelectedRange(NSRange(location: 8, length: 0))
  #expect(await commands.perform(.layout, settings: .init()) == .unavailable)
  #expect(field.view.string == "original")
}

@Test(arguments: [true, false])
@MainActor func typingRunSurvivesValidationBeforeKeyCommit(commitEachKey: Bool) async {
  let (field, commands) = commandFixture("")
  let observations = [NSText.didChangeNotification, NSTextView.didChangeSelectionNotification].map {
    name in
    NotificationCenter.default.addObserver(forName: name, object: field.view, queue: .main) { _ in
      MainActor.assumeIsolated { commands.textDidChange() }
    }
  }
  defer { observations.forEach(NotificationCenter.default.removeObserver) }
  let keys = ["l", ";", "y", "l", "f", "u", " "]
  for key in keys {
    commands.typed(key, layout: .english)
    commands.validateContext()
    if commitEachKey { field.insert(key) }
  }
  if !commitEachKey {
    for key in keys {
      field.insert(key)
      commands.validateContext()
    }
  }
  #expect(commands.detect(.auto)?.converted == "สวัสดี ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "สวัสดี ")
}

@Test @MainActor func newerCommandWinsAndUndoPreservesUnicodeExactly() async throws {
  let field = TestField("ต้นทาง 👩🏽‍💻 สวัสดี จบ")
  let selection = (field.view.string as NSString).range(of: "👩🏽‍💻 สวัสดี")
  field.view.setSelectedRange(selection)
  let oldReply = PendingReply()
  var calls = 0
  let commands = CommandController(field: field) { _, _, _ in
    calls += 1
    if calls == 1 { return await oldReply.wait() }
    return "Hello 🎉"
  }
  let old = Task {
    await commands.perform(
      .translation, settings: .init())
  }
  defer {
    old.cancel()
    oldReply.resume(with: "obsolete")
  }
  try await waitUntil("first translation to await its reply") { oldReply.isWaiting }
  #expect(
    await commands.perform(
      .translation, settings: .init()) == .replaced
  )
  oldReply.resume(with: "obsolete")
  #expect(await old.value == .stale)
  #expect(field.view.string == "ต้นทาง Hello 🎉 จบ")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "ต้นทาง 👩🏽‍💻 สวัสดี จบ")
}

@Test(arguments: [false, true])
@MainActor func pendingTypingCannotAuthorizeUncommittedOrMovedText(commit: Bool) async {
  let (field, commands) = commandFixture("prefix ")
  commands.typed("l", layout: .english)
  commands.validateContext()
  if commit {
    field.insert("l")
    commands.validateContext()
    field.view.setSelectedRange(NSRange(location: 7, length: 0))
    commands.validateContext()
    field.view.setSelectedRange(NSRange(location: 8, length: 0))
  }
  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == (commit ? "prefix l" : "prefix "))
}

@Test @MainActor func translationReceivesOnlySelectionAndRepeatedKeyStartsANewCommand() async {
  let field = TestField("ไม่ส่งส่วนนี้ this are wrong ไม่ส่งท้าย")
  field.replacementDelay = .milliseconds(20)
  let range = (field.view.string as NSString).range(of: "this are wrong")
  field.view.setSelectedRange(range)
  var seen: [String] = []
  let controller = CommandController(field: field) { command, selection, settings in
    #expect(command == .translation)
    seen.append(selection)
    return "This is wrong."
  }
  #expect(
    await controller.perform(
      .translation, settings: .init())
      == .replaced)
  #expect(seen == ["this are wrong"])
  #expect(field.view.string == "ไม่ส่งส่วนนี้ This is wrong. ไม่ส่งท้าย")
  // The Selection collapsed, so the same translation key asks for a Selection instead of undoing.
  #expect(
    await controller.perform(
      .translation, settings: .init())
      == .noSelection)
  #expect(seen.count == 1)
  #expect(field.view.string == "ไม่ส่งส่วนนี้ This is wrong. ไม่ส่งท้าย")
  field.selectText("This is wrong.")
  #expect(
    await controller.perform(
      .translation, settings: .init())
      == .replaced)
  #expect(seen == ["this are wrong", "This is wrong."])
  #expect(await controller.undo() == .undone)
  #expect(field.view.string == "ไม่ส่งส่วนนี้ This is wrong. ไม่ส่งท้าย")
  #expect(await controller.undo() == .noUndo)
}

@Test @MainActor func lateTranslationCannotReplaceAfterAnOriginRangeOrTextChange() async throws {
  for change in 0..<5 {
    let field = TestField("original")
    field.view.setSelectedRange(NSRange(location: 0, length: 8))
    let reply = PendingReply()
    let controller = CommandController(field: field) { _, _, _ in
      await reply.wait()
    }
    let operation = Task {
      await controller.perform(.translation, settings: .init())
    }
    defer {
      operation.cancel()
      reply.resume(with: "late output")
    }
    try await waitUntil("translation to await its reply") { reply.isWaiting }
    switch change {
    case 0: field.origin = UUID()
    case 1: field.view.setSelectedRange(NSRange(location: 0, length: 0))
    case 2: field.view.string = "modified"
    case 3: controller.invalidate()  // Includes moving away and back before the answer arrives.
    default: field.protected = true
    }
    reply.resume(with: "late output")
    #expect(await operation.value == .stale)
    #expect(field.view.string == (change == 2 ? "modified" : "original"))
  }
}

@Test @MainActor func failuresProtectedInputsAndEmptySelectionPreserveText() async {
  let field = TestField("original")
  let controller = CommandController(field: field) { _, _, _ in " " }
  #expect(
    await controller.perform(
      .translation, settings: .init()) == .noSelection)
  field.view.setSelectedRange(NSRange(location: 0, length: 8))
  #expect(
    await controller.perform(
      .translation, settings: .init()) == .failed)
  field.protected = true
  #expect(
    await controller.perform(
      .translation, settings: .init()) == .unavailable)
  #expect(await controller.perform(.layout, settings: .init()) == .unavailable)
  #expect(field.view.string == "original")
}

@Test @MainActor func primaryKeyConvertsOnlyTheUnknownTailOfAThaiRun() async {
  let (field, commands) = commandFixture("ไม่ทำงานอีกีหำพ")
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ไม่ทำงานอีกuser")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "ไม่ทำงานอีกีหำพ")
}

@Test @MainActor func primaryKeyRecoversTheMistypedSentenceAndUndoRestoresAllOfIt() async {
  let mistyped = Keyboard.convert("the build still fails", from: .english)!
  let original = "ประชุมวันนี้ \(mistyped) "
  let field = TestField(original)
  field.keyboardID = KeyboardLayout.thai.rawValue
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ประชุมวันนี้ the build still fails ")
  #expect(field.view.selectedRange().location == (field.view.string as NSString).length)
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(commands.replacedBeyondLastWordSpan)
  for _ in 0..<2 {
    #expect(await commands.perform(.layout, settings: .init()) == .undone)
    #expect(field.view.string == original)
    #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
    #expect(!commands.hasUndo)
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    #expect(field.view.string == "ประชุมวันนี้ the build still fails ")
    #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  }
  let sentence = TestField(original)
  sentence.keyboardID = KeyboardLayout.thai.rawValue
  let recovered = CommandController(field: sentence)
  #expect(await recovered.perform(.layout, settings: .init()) == .replaced)
  #expect(await recovered.undo() == .undone)
  #expect(sentence.view.string == original)
  #expect(sentence.keyboardID == KeyboardLayout.thai.rawValue)
}

@Test @MainActor func undoIsCancelledSafelyWhileItWaitsForTheReadback() async throws {
  let (field, commands) = commandFixture("ก่อน wmp")
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  field.replacementDelay = .milliseconds(20)
  field.replacementStarted = false
  let task = Task { await commands.undo() }
  defer { task.cancel() }
  try await waitUntil("undo readback to start") { field.replacementStarted }
  commands.invalidate()
  #expect(await task.value == .stale)
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func editedResultIsReportedOnlyInTheFieldThatHeldIt() async {
  let (field, commands) = commandFixture("ก่อน wmp")
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  field.view.string = "ก่อน ไxย"
  commands.validateContext()
  #expect(await commands.undo() == .undoTextChanged)
  field.origin = UUID()
  commands.contextChanged()
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func editBeforeTheResultEndsUndoEvenWhenTheSameTextSitsAtTheOldOffsets() async {
  let thai = Keyboard.convert("ok", from: .english)!
  #expect(thai.utf16.count == 2)
  // `<thai> ok <thai>`: converting the middle word gives three equal words.
  let field = TestField("\(thai) ok \(thai)")
  field.view.setSelectedRange(NSRange(location: 3, length: 2))
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "\(thai) \(thai) \(thai)")
  // A click before the result alone keeps the record.
  field.view.setSelectedRange(NSRange(location: 3, length: 0))
  commands.textDidChange()
  // Deleting the first word moves the result; its old offsets now hold the untouched third word.
  field.view.insertText("", replacementRange: NSRange(location: 0, length: 3))
  commands.textDidChange(valueChanged: true)
  // The readback cannot tell, so the record ends without claiming an edit it cannot prove.
  #expect(await commands.undo() == .noUndo)
  #expect(field.view.string == "\(thai) \(thai)")
}

@MainActor private final class PendingCounter {
  var value = 0
}

@Test @MainActor func asyncPostCommitTypingRunConvertsInAutoMode() async {
  let field = TestField("prefix ")
  let pendingUnits = PendingCounter()
  let commands = CommandController(field: field)
  commands.pendingTypingUnits = { pendingUnits.value }
  for key in ["l", ";", "y", "l", "f", "u", " "] {
    // Target receives and commits the key while the background tap queues `onTyping`.
    pendingUnits.value = key.utf16.count
    field.insert(key)
    commands.textDidChange(valueChanged: true)
    pendingUnits.value = 0
    commands.typed(key, layout: .english, asynchronous: true)
  }
  #expect(commands.detect(.auto)?.converted == "สวัสดี ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "prefix สวัสดี ")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix l;ylfu ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test @MainActor
func asyncBurstAndMixedCommitOrderConvertWhileCaretMoveAndUncommittedKeyStillReject()
  async
{
  // Subcase A: burst where the target commits "l;y" before queued `typed` blocks drain.
  let burstField = TestField("prefix ")
  let pendingUnits = PendingCounter()
  let burst = CommandController(field: burstField)
  burst.pendingTypingUnits = { pendingUnits.value }
  burstField.insert("l;y")
  pendingUnits.value = 3
  burst.textDidChange(valueChanged: true)
  for key in ["l", ";", "y"] {
    pendingUnits.value -= key.utf16.count
    burst.typed(key, layout: .english, asynchronous: true)
    if pendingUnits.value > 0 { #expect(burst.detect(.auto) == nil) }
  }
  for key in ["l", "f", "u", " "] {
    burstField.insert(key)
    burst.typed(key, layout: .english, asynchronous: true)
  }
  #expect(burst.detect(.auto)?.converted == "สวัสดี ")
  #expect(await burst.acceptDetection() == .replaced)
  #expect(burstField.view.string == "prefix สวัสดี ")

  // Subcase B: mixed pre-commit key 1 and post-commit remaining keys.
  let mixedField = TestField("prefix ")
  let mixed = CommandController(field: mixedField)
  mixed.typed("l", layout: .english, asynchronous: true)
  mixedField.insert("l")
  for key in [";", "y", "l", "f", "u", " "] {
    mixedField.insert(key)
    mixed.typed(key, layout: .english, asynchronous: true)
  }
  #expect(mixed.detect(.auto)?.converted == "สวัสดี ")

  // Subcase C: caret moved backward after async typing invalidates the run.
  let movedField = TestField("prefix ")
  let moved = CommandController(field: movedField)
  for key in ["l", ";", "y", "l", "f", "u", " "] {
    movedField.insert(key)
    moved.typed(key, layout: .english, asynchronous: true)
  }
  let endLocation = movedField.view.selectedRange().location
  movedField.view.setSelectedRange(NSRange(location: endLocation - 1, length: 0))
  moved.validateContext()
  movedField.view.setSelectedRange(NSRange(location: endLocation, length: 0))
  #expect(moved.detect(.auto) == nil)

  // Subcase D: uncommitted non-space key cannot trigger Auto detection on a trailing space.
  let uncommittedField = TestField("prefix l;ylfu ")
  let uncommitted = CommandController(field: uncommittedField)
  uncommitted.typed("x", layout: .english, asynchronous: true)
  #expect(uncommitted.detect(.auto) == nil)

  // Subcase E: pending queued units keep `detect(.auto)` paused until drained.
  let queuedField = TestField("prefix ")
  let queuedUnits = PendingCounter()
  let queued = CommandController(field: queuedField)
  queued.pendingTypingUnits = { queuedUnits.value }
  for key in ["l", ";", "y", "l", "f", "u", " "] {
    queuedField.insert(key)
    queued.typed(key, layout: .english, asynchronous: true)
  }
  queuedUnits.value = 1
  #expect(queued.detect(.auto) == nil)
  queuedUnits.value = 0
  #expect(queued.detect(.auto)?.converted == "สวัสดี ")
}

@Test @MainActor func backgroundInputBudgetTimeoutDoesNotDropUndoRecord() async {
  let (field, commands) = commandFixture("prefix l;ylfu ")
  var invalidations = 0
  commands.onUndoInvalidated = { invalidations += 1 }
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "prefix สวัสดี ")
  #expect(commands.hasUndo)

  field.readTimesOut = true
  FocusedElement.withInputBudget {
    commands.validateContext(checkingUndo: true)
  }
  #expect(commands.hasUndo)
  #expect(invalidations == 0)

  field.readTimesOut = false
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix l;ylfu ")
}

@Test @MainActor func manualSelectionRepairsMixedScriptsAndSwitchesOnlyForOneDirection() async {
  for (source, expected, keyboard) in [
    ("hello l;ylfu ครับ", "hello สวัสดี ครับ", KeyboardLayout.thai),
    ("l;ylfu อีกีหำพ", "สวัสดี อีกuser", .english),
  ] {
    let field = TestField(source)
    field.view.setSelectedRange(NSRange(location: 0, length: source.utf16.count))
    let commands = CommandController(field: field)
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    #expect(field.view.string == expected)
    #expect(field.keyboardID == keyboard.rawValue)
    #expect(await commands.undo() == .undone)
    #expect(field.view.string == source)
    #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  }
}

@Test(arguments: [1, 16]) @MainActor
func manualCaretReadsAValidSuffixAfterAnInlineObject(spaces: Int) async {
  let prefix = String(repeating: "ข้อความ ", count: 25) + "\u{FFFC}"
  let suffix = String(repeating: " ", count: spaces)
  let field = TestField(prefix + suffix + "l;ylfu")
  field.rejectReadAcross = prefix.utf16.count - 1
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == prefix + suffix + "สวัสดี")
}

@Test @MainActor func replacementReadbackKeepsEditorNormalizedSpacesInUndoSnapshot() async {
  let field = TestField("l;ylfu ")
  field.replacementDelay = .milliseconds(5)
  field.onReplacement = {
    field.view.string = field.view.string.replacingOccurrences(of: " ", with: "\u{00A0}")
    field.view.setSelectedRange(NSRange(location: field.view.string.utf16.count, length: 0))
  }
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "สวัสดี\u{00A0}")
  field.onReplacement = {}
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "l;ylfu ")
  let range = NSRange(location: 0, length: field.view.string.utf16.count)
  #expect(
    await field.replacementReadback(origin: field.origin, range: range, text: "l;ylfu\u{00A0}")
      == nil)
}

@Test @MainActor func manualNeutralSymbolsUseTheKeyboardForCaretAndSelection() async {
  for (source, abc, thai) in [
    (".", "ใ", "\""), ("?", "ฦ", "M"), ("\"", ".", "W"), ("/", "ฝ", "2"), ("-", "ข", "`"),
  ] {
    for (layout, expected) in [(KeyboardLayout.english, abc), (.thai, thai)] {
      for selected in [false, true] {
        let field = TestField(source)
        field.keyboardID = layout.rawValue
        if selected { field.view.setSelectedRange(NSRange(location: 0, length: 1)) }
        let commands = CommandController(field: field)
        #expect(
          await commands.perform(.layout, settings: .init()) == .replaced, "\(source) \(layout)")
        #expect(field.view.string == expected)
        #expect(field.keyboardID == layout.opposite.rawValue)
      }
    }
  }
  for (source, expected) in [("/_", "23"), ("/ภ", "24"), ("ๅ/_ภ", "1234")] {
    let field = TestField(source)
    field.keyboardID = KeyboardLayout.thai.rawValue
    #expect(await CommandController(field: field).perform(.layout, settings: .init()) == .replaced)
    #expect(field.view.string == expected)
  }
  for literal in ["123", "12:30", "- "] {
    let field = TestField(literal)
    #expect(
      await CommandController(field: field).perform(.layout, settings: .init()) == .nothingToConvert
    )
    #expect(field.view.string == literal)
  }
}

@Test @MainActor func manualCaretConvertsMidLineNeutralMarkersAndKeepsLineStartLists() async {
  for (source, keyboard, expected) in [
    ("้ำสสน + ", KeyboardLayout.thai, "hello ! "),
    ("้ำสสน +", .thai, "hello !"),
    ("้ำสสน / ", .thai, "hello 2 "),
    ("l;ylfu - ", .english, "สวัสดี ข "),
    ("l;ylfu + ", .english, "สวัสดี ๙ "),
    ("l;ylfu * ", .english, "สวัสดี ๕ "),
    ("hello + ", .thai, "hello ! "),
    ("hello - ", .english, "hello ข "),
  ] {
    let field = TestField(source)
    field.keyboardID = keyboard.rawValue
    #expect(
      await CommandController(field: field).perform(.layout, settings: .init()) == .replaced,
      "\(source)")
    #expect(field.view.string == expected, "\(source)")
  }
  for (source, expected) in [
    ("- l;ylfu", "- สวัสดี"),
    ("  * l;ylfu", "  * สวัสดี"),
    ("+ l;ylfu", "+ สวัสดี"),
    ("hello\n- l;ylfu", "hello\n- สวัสดี"),
  ] {
    let field = TestField(source)
    #expect(
      await CommandController(field: field).perform(.layout, settings: .init()) == .replaced,
      "\(source)")
    #expect(field.view.string == expected, "\(source)")
  }
  for marker in ["- ", "* ", "+ "] {
    let field = TestField(marker)
    #expect(
      await CommandController(field: field).perform(.layout, settings: .init())
        == .nothingToConvert, "\(marker)")
    #expect(field.view.string == marker)
  }
  for prefix in ["- ", "-\u{00A0}", "\u{00A0}* ", "\t+\u{00A0}"] {
    let source = prefix + "l;ylfu"
    let selection = TestField(source)
    selection.selectText(source)
    #expect(
      await CommandController(field: selection).perform(.layout, settings: .init()) == .replaced)
    #expect(selection.view.string == prefix + "สวัสดี")
  }
}

@Test @MainActor func autoWaitsForTheTypedSuffixEvenWhenTheFieldAlreadyEndsInSpace() async {
  let (field, commands) = commandFixture("wmp ")
  let pending = PendingCounter()
  commands.pendingTypingUnits = { pending.value }
  pending.value = 1
  commands.typed("x", layout: .english, asynchronous: true)
  pending.value = 0
  commands.typed(" ", layout: .english, asynchronous: true)
  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == "wmp ")
}

@Test(arguments: ["p ", "wmp "], [false, true]) @MainActor
func autoRejectsUncommittedMatchingBurst(run: String, unrelatedChange: Bool) async {
  let (field, commands) = commandFixture("wmp ")
  let pending = PendingCounter()
  commands.pendingTypingUnits = { pending.value }
  if unrelatedChange { commands.textDidChange(valueChanged: true) }
  pending.value = run.utf16.count
  for key in run {
    pending.value -= 1
    commands.typed(String(key), layout: .english, asynchronous: true)
  }
  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == "wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: ["p ", "wmp "], [false, true]) @MainActor
func autoAcceptsCommittedBurst(run: String, committedBeforeDelivery: Bool) async {
  let (field, commands) = commandFixture(String("wmp ".dropLast(run.count)))
  let pending = PendingCounter()
  commands.pendingTypingUnits = { pending.value }
  pending.value = run.utf16.count
  if committedBeforeDelivery {
    field.insert(run)
    commands.textDidChange(valueChanged: true)
  }
  for key in run {
    pending.value -= 1
    commands.typed(String(key), layout: .english, asynchronous: true)
  }
  if !committedBeforeDelivery { field.insert(run) }
  #expect(commands.detect(.auto)?.converted == "ไทย ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "ไทย ")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp ")
}

@Test(arguments: [" ", "\n"], [false, true]) @MainActor
func autoRejectsChangedTokenBoundary(prefix: String, duringWrite: Bool) async throws {
  let (field, commands) = commandFixture(prefix)
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  _ = try #require(commands.detect(.auto))
  func changePrefix() {
    field.view.string = "@wmp "
    field.view.setSelectedRange(NSRange(location: 5, length: 0))
  }
  if duringWrite {
    field.useKeyboardTransport()
    var waiting = false
    field.keyboardModifiers = {
      if !waiting {
        waiting = true
        return .maskShift
      }
      changePrefix()
      return []
    }
  } else {
    changePrefix()
    commands.textDidChange(valueChanged: true)
  }
  defer { field.keyboardModifiers = { [] } }
  let status = await commands.acceptDetection()
  #expect(status == .stale || status == .nothingToConvert)
  #expect(field.view.string == "@wmp ")
  #expect(field.view.selectedRange() == NSRange(location: 5, length: 0))
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: ["hello ", "wmp "]) @MainActor
func autoRejectsCaretDriftWhileReadingTheWindow(typed: String) async {
  let (field, commands) = commandFixture("wmp \n")
  commands.typed(typed, layout: .english)
  field.insert(typed)
  let original = field.view.selectedRange()
  var reads = 0
  field.onContextRead = {
    reads += 1
    if reads == 2 { field.view.setSelectedRange(NSRange(location: 4, length: 0)) }
  }
  #expect(commands.detect(.auto) == nil)
  field.onContextRead = {}
  field.view.setSelectedRange(original)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == "wmp \n" + typed)
}

@Test @MainActor func autoSkipsUnsupportedInputSources() {
  let (field, commands) = commandFixture("")
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  field.keyboardID = "test.ime"
  #expect(commands.detect(.auto) == nil)
}

@Test @MainActor func queuedTypingBeforeAutoAcceptancePreservesThePreviousUndo() async throws {
  let (field, commands) = commandFixture("wmp")
  let settings = Settings(switchesKeyboardForManual: false)
  #expect(await commands.perform(.layout, settings: settings) == .replaced)
  commands.typed(" l;ylfu ", layout: .english)
  field.insert(" l;ylfu ")
  _ = try #require(commands.detect(.auto))
  commands.pendingTypingUnits = { 1 }
  #expect(await commands.acceptDetection() == .stale)
  #expect(!commands.hasCandidate)
  #expect(field.view.string == "ไทย l;ylfu ")
  commands.pendingTypingUnits = { 0 }
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp l;ylfu ")
}

@Test(arguments: [false, true], [false, true]) @MainActor
func autoRejectsNewInputWhileWaitingToWrite(ime: Bool, priorUndo: Bool) async throws {
  let (field, commands) = commandFixture(priorUndo ? "wmp" : "")
  if priorUndo {
    let settings = Settings(switchesKeyboardForManual: false)
    #expect(await commands.perform(.layout, settings: settings) == .replaced)
  }
  let input = priorUndo ? " l;ylfu " : "wmp "
  commands.typed(input, layout: .english)
  field.insert(input)
  _ = try #require(commands.detect(.auto))
  field.useKeyboardTransport()
  let pending = PendingCounter()
  commands.pendingTypingUnits = { pending.value }
  var waiting = false
  field.keyboardModifiers = {
    if !waiting {
      waiting = true
      return .maskShift
    }
    if ime { field.keyboardID = "test.ime" } else { pending.value = 1 }
    return []
  }
  #expect(await commands.acceptDetection() == .stale)
  #expect(field.view.string == (priorUndo ? "ไทย l;ylfu " : "wmp "))
  #expect(field.keyboardID == (ime ? "test.ime" : KeyboardLayout.english.rawValue))
  field.keyboardModifiers = { [] }
  field.keyboardEvents = nil
  field.keyboardID = KeyboardLayout.english.rawValue
  pending.value = 0
  #expect(commands.hasUndo == priorUndo)
  if priorUndo {
    #expect(await commands.undo() == .undone)
    #expect(field.view.string == "wmp l;ylfu ")
  }
}

@Test(arguments: [false, true]) @MainActor
func autoDiscardsUndoAfterAnUnverifiedWrite(interrupted: Bool) async throws {
  let (field, commands) = commandFixture("wmp")
  let settings = Settings(switchesKeyboardForManual: false)
  #expect(await commands.perform(.layout, settings: settings) == .replaced)
  commands.typed(" l;ylfu ", layout: .english)
  field.insert(" l;ylfu ")
  _ = try #require(commands.detect(.auto))
  field.keyboardEvents = { event in
    if event.type == .keyDown { return true }
    if interrupted { commands.contextChanged() }
    return false
  }
  let status = await commands.acceptDetection()
  field.keyboardEvents = nil
  // The app took the key and showed nothing, so the word that Pim selected is still selected.
  #expect(status == (interrupted ? .stale : .selectionLeft))
  #expect(field.view.selectedRange().length > 0)
  #expect(!commands.hasUndo)
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: [
  (base: "wmp", burst: " p ", committed: 1, expected: "wmp "),
  (base: "prefix wmp", burst: " wmp ", committed: 1, expected: "prefix wmp "),
  (base: "prefix wm", burst: "p wmp ", committed: 2, expected: "prefix wmp "),
])
@MainActor func autoRejectsPartiallyCommittedMatchingBurst(
  base: String, burst: String, committed: Int, expected: String
) async {
  let (field, commands) = commandFixture(base)
  let pending = PendingCounter()
  commands.pendingTypingUnits = { pending.value }
  pending.value = burst.utf16.count
  for (index, key) in burst.enumerated() {
    pending.value -= 1
    commands.typed(String(key), layout: .english, asynchronous: true)
    if index < committed { field.insert(String(key)) }
  }
  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == expected)
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@MainActor private func deliverBurst(
  _ keys: String, to commands: CommandController, afterCallbacks: (Int) -> Void = { _ in }
) {
  let pending = PendingCounter()
  pending.value = keys.utf16.count
  commands.pendingTypingUnits = { pending.value }
  afterCallbacks(0)
  for (index, key) in keys.enumerated() {
    let text = String(key)
    pending.value -= text.utf16.count
    commands.typed(text, layout: .english, asynchronous: true)
    afterCallbacks(index + 1)
  }
}

@Test(arguments: [0, 1, 3]) @MainActor
func autoRejectsValueChangeForOnlyTheLeadingSpace(notifyAfterCallbacks: Int) async {
  let (field, commands) = commandFixture("wmp")
  deliverBurst(" p ", to: commands) { count in
    guard count == notifyAfterCallbacks else { return }
    field.insert(" ")
    commands.textDidChange(valueChanged: true)
  }
  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == "wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: [false, true]) @MainActor
func autoWaitsForTheSecondOfTwoIdenticalWords(notify: Bool) async {
  let (field, commands) = commandFixture("prefix wmp ")
  deliverBurst("wmp wmp ", to: commands)
  field.insert("wmp ")
  if notify { commands.textDidChange(valueChanged: true) }
  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == "prefix wmp wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: 0...6, [false, true]) @MainActor
func autoAcceptsEarlyUnitsWithLaterCaretProgress(early: Int, selectionEvent: Bool) async {
  let (field, commands) = commandFixture("prefix ")
  let burst = "l;ylfu "
  if early > 0 { field.insert(String(burst.prefix(early))) }
  deliverBurst(burst, to: commands)
  field.insert(String(burst.dropFirst(early)))
  if selectionEvent { commands.textDidChange() }
  #expect(commands.detect(.auto)?.converted == "สวัสดี ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "prefix สวัสดี ")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix l;ylfu ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: [false, true]) @MainActor
func autoAcceptsACompletePhraseWhenItsFirstWordCannotExplainTheSuffix(notify: Bool) async {
  let (field, commands) = commandFixture("prefix ")
  let burst = "l;ylfu 8iy[ "
  field.insert("l;ylfu ")
  deliverBurst(burst, to: commands) { count in
    guard count == 0 && notify else { return }
    field.insert("8iy[ ")
    commands.textDidChange(valueChanged: true)
  }
  if !notify { field.insert("8iy[ ") }
  #expect(commands.detect(.auto)?.converted == "สวัสดี ครับ ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "prefix สวัสดี ครับ ")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "prefix " + burst)
}

@Test @MainActor func autoRejectsAnOlderEditWhileTheLeadingSpaceIsQueued() async {
  let (field, commands) = commandFixture("wm")
  deliverBurst(" p ", to: commands) { count in
    if count == 0 {
      commands.textDidChange(valueChanged: true)
      field.insert("p")
    }
    if count == 1 { field.insert(" ") }
  }
  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == "wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: [2, 7]) @MainActor
func autoNeedsProgressFromAnEarlySelectionNotification(early: Int) async {
  let (field, commands) = commandFixture("prefix ")
  let burst = "l;ylfu "
  deliverBurst(burst, to: commands) { count in
    guard count == 0 else { return }
    field.insert(String(burst.prefix(early)))
    commands.textDidChange()
    if early < burst.count { field.insert(String(burst.dropFirst(early))) }
  }
  let shouldCorrect = early < burst.count
  #expect((commands.detect(.auto) != nil) == shouldCorrect)
  #expect(await commands.acceptDetection() == (shouldCorrect ? .replaced : .nothingToConvert))
  #expect(field.view.string == (shouldCorrect ? "prefix สวัสดี " : "prefix l;ylfu "))
  #expect(await commands.undo() == (shouldCorrect ? .undone : .noUndo))
  #expect(field.view.string == "prefix l;ylfu ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test @MainActor func autoRejectsAValueChangeOutsideTheQueuedKeysReach() async {
  let (field, commands) = commandFixture("prefix wmp ")
  deliverBurst("wmp ", to: commands) { count in
    guard count == 0 else { return }
    field.view.setSelectedRange(NSRange(location: 0, length: 0))
    commands.textDidChange(valueChanged: true)
    field.view.setSelectedRange(NSRange(location: field.view.string.utf16.count, length: 0))
  }
  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == "prefix wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: ["", "wm"]) @MainActor
func autoAcceptsDelayedValueChangeAfterQueuedKeysDrain(base: String) async {
  let (field, commands) = commandFixture(base)
  let pending = PendingCounter()
  commands.pendingTypingUnits = { pending.value }
  let run = base.isEmpty ? "wmp " : "p "
  pending.value = run.utf16.count
  field.insert(run)
  for key in run {
    pending.value -= 1
    commands.typed(String(key), layout: .english, asynchronous: true)
  }
  commands.textDidChange(valueChanged: true)
  #expect(commands.detect(.auto)?.converted == "ไทย ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "ไทย ")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: [false, true]) @MainActor
func autoAcceptsIntermediateValueChangeBeforeQueuedCallbacks(selectionEvent: Bool) async {
  let (field, commands) = commandFixture("")
  let pending = PendingCounter()
  commands.pendingTypingUnits = { pending.value }
  pending.value = 4
  field.insert("w")
  commands.textDidChange(valueChanged: true)
  field.insert("mp ")
  if selectionEvent { commands.textDidChange(valueChanged: false) }
  for key in "wmp " {
    pending.value -= 1
    commands.typed(String(key), layout: .english, asynchronous: true)
  }
  #expect(commands.detect(.auto)?.converted == "ไทย ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "ไทย ")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test @MainActor func autoInterruptionDoesNotLoseDedicatedUndo() async throws {
  let (field, commands) = commandFixture("wmp")
  let settings = Settings(switchesKeyboardForManual: false)
  try #require(await commands.perform(.layout, settings: settings) == .replaced)
  commands.manualInput(" wmp")
  field.insert(" wmp")
  deliverBurst(" p ", to: commands) { count in
    if count == 1 { commands.contextChanged() }
  }
  field.insert(" ")
  commands.textDidChange(valueChanged: true)
  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: [false, true], [false, true]) @MainActor
func autoRejectsDelayedSpaceBetweenDrainedBatches(notify: Bool, previousUndo: Bool) async throws {
  let (field, commands) = commandFixture("wmp")
  if previousUndo {
    let settings = Settings(switchesKeyboardForManual: false)
    try #require(await commands.perform(.layout, settings: settings) == .replaced)
    commands.manualInput(" wmp")
    field.insert(" wmp")
  }
  deliverBurst(" ", to: commands)
  commands.typingQueueDrained()
  commands.contextChanged()
  deliverBurst("p ", to: commands)
  commands.typingQueueDrained()
  field.insert(" ")
  if notify { commands.textDidChange(valueChanged: true) }

  #expect(commands.detect(.auto) == nil)
  #expect(await commands.acceptDetection() == .nothingToConvert)
  #expect(field.view.string == (previousUndo ? "ไทย wmp " : "wmp "))
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(await commands.undo() == .noUndo)
  #expect(field.view.string == (previousUndo ? "ไทย wmp " : "wmp "))

  field.insert("p ")
  deliverBurst("l;ylfu ", to: commands)
  field.insert("l;ylfu ")
  #expect(commands.detect(.auto)?.converted == "สวัสดี ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string.hasSuffix("wmp p l;ylfu "))
}

@Test(arguments: [false, true]) @MainActor
func autoDistinguishesRepeatedWordsAcrossDrainedBatches(complete: Bool) async {
  let (field, commands) = commandFixture("prefix ")
  deliverBurst("wmp ", to: commands)
  commands.typingQueueDrained()
  commands.contextChanged()
  deliverBurst("wmp ", to: commands)
  commands.typingQueueDrained()
  let delivered = complete ? "wmp wmp " : "wmp "
  field.insert(delivered)
  commands.textDidChange(valueChanged: true)

  #expect((commands.detect(.auto) != nil) == complete)
  #expect(await commands.acceptDetection() == (complete ? .replaced : .nothingToConvert))
  #expect(field.keyboardID == (complete ? KeyboardLayout.thai : .english).rawValue)
  #expect(await commands.undo() == (complete ? .undone : .noUndo))
  #expect(field.view.string == "prefix " + delivered)
}

@Test(arguments: ["😀", "ab"]) @MainActor
func autoRechecksTruncatedWindowAtScalarBoundary(leading: String) async throws {
  let prefix = leading + String(repeating: " ", count: 507)
  let (field, commands) = commandFixture(prefix)
  field.rejectsSplitSurrogates = true
  deliverBurst("wmp ", to: commands)
  field.insert("wmp ")
  let window = try #require(field.textBeforeInsertionPoint())
  #expect(window.truncated)
  #expect(window.snapshot.range.location == (leading == "😀" ? 2 : 1))
  #expect(commands.detect(.auto)?.converted == "ไทย ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == prefix + "ไทย ")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == prefix + "wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: ["notification", "accept", "modifiers", "range", "keyboard", "arrows"]) @MainActor
func autoRejectsChangedNativeParagraph(stage: String) async throws {
  let (field, commands) = commandFixture("\n")
  field.nativeParagraphStart = 1
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  _ = try #require(commands.detect(.auto))
  func changeParagraph() {
    field.view.string = "@wmp "
    field.view.setSelectedRange(NSRange(location: 5, length: 0))
    field.nativeParagraphStart = 0
  }
  if stage == "range" {
    field.beforeWrite = changeParagraph
  } else if stage == "keyboard" || stage == "arrows" {
    field.useKeyboardTransport()
    field.rejectsSelect = stage == "arrows"
    field.keyboardModifiers = {
      changeParagraph()
      return []
    }
  } else if stage == "modifiers" {
    field.useKeyboardTransport()
    var waiting = false
    field.keyboardModifiers = {
      if waiting {
        changeParagraph()
        return []
      }
      waiting = true
      return .maskShift
    }
  } else {
    changeParagraph()
    if stage == "notification" {
      commands.textDidChange(valueChanged: true)
      #expect(!commands.hasCandidate)
    }
  }
  defer {
    field.beforeWrite = {}
    field.keyboardModifiers = { [] }
  }
  let status = await commands.acceptDetection()
  #expect(status == .stale || status == .nothingToConvert)
  #expect(field.view.string == "@wmp ")
  #expect(field.view.selectedRange() == NSRange(location: 5, length: 0))
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(
  arguments: ["clipped", "absent", "partial", "newline"], ["accept", "write", "stable", "atStart"])
@MainActor func autoChecksParagraphAgainstSpan(window: String, stage: String) async throws {
  let prefix: String =
    switch window {
    case "clipped": String(repeating: "a", count: 548) + " "
    case "partial": String(repeating: "a", count: 40) + " "
    case "newline": "\n"
    default: ""
    }
  let (field, commands) = commandFixture(prefix + "wmp ")
  if window != "absent" { field.nativeParagraphStart = 0 }
  if window == "partial" { field.rejectReadAcross = 15 }
  deliverBurst("wmp ", to: commands)
  field.insert("wmp ")
  let caret = field.view.selectedRange()
  let candidate = try #require(commands.detect(.auto))
  #expect(candidate.source == "wmp wmp ")

  let split = prefix.utf16.count + 4
  if stage == "accept" {
    field.nativeParagraphStart = split
  } else if stage == "write" {
    field.beforeWrite = { [unowned field] in field.nativeParagraphStart = split }
  } else if stage == "atStart" {
    field.nativeParagraphStart = prefix.utf16.count
  }

  let status = await commands.acceptDetection()
  #expect(field.view.selectedRange() == caret)
  if stage == "stable" || stage == "atStart" {
    #expect(status == .replaced)
    #expect(field.view.string == prefix + "ไทย ไทย ")
    #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
    #expect(await commands.undo() == .undone)
  } else {
    #expect(status == .stale)
    #expect(!field.replacementStarted)
    #expect(!commands.hasUndo)
  }
  #expect(field.view.string == prefix + "wmp wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(
  arguments: [false, true], [NSRange(location: 3, length: 1), NSRange(location: 4, length: 4)])
@MainActor func autoRequiresTheOriginalCaretBeforeSelection(keyboard: Bool, moved: NSRange)
  async throws
{
  let (field, commands) = commandFixture("wmp")
  let settings = Settings(switchesKeyboardForManual: false)
  try #require(await commands.perform(.layout, settings: settings) == .replaced)
  commands.manualInput("\n")
  field.insert("\n")
  deliverBurst("wmp ", to: commands)
  field.insert("wmp ")
  _ = try #require(commands.detect(.auto))

  field.replacementStarted = false
  var selections = 0
  field.setSelection = { [unowned field] range in
    selections += 1
    field.view.setSelectedRange(range)
  }
  if keyboard {
    field.useKeyboardTransport()
    field.keyboardModifiers = { [unowned field] in
      field.view.setSelectedRange(moved)
      return []
    }
  } else {
    field.beforeWrite = { [unowned field] in field.view.setSelectedRange(moved) }
  }

  #expect(await commands.acceptDetection() == .stale)
  #expect(selections == 0)
  #expect(!field.replacementStarted)
  #expect(field.view.selectedRange() == moved)
  #expect(field.view.string == "ไทย\nwmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  field.beforeWrite = {}
  field.keyboardEvents = nil
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp\nwmp ")
}

@Test(arguments: ["cancel", "invalidate", "rebound"]) @MainActor
func autoRejectsInterruptionDuringTheFinalRangeCheck(change: String) async throws {
  let (field, commands) = commandFixture("\n")
  deliverBurst("wmp ", to: commands)
  field.insert("wmp ")
  let caret = field.view.selectedRange()
  _ = try #require(commands.detect(.auto))
  field.beforeWrite = { [unowned field, unowned commands] in
    if change == "rebound" { field.view.setSelectedRange(NSRange(location: 0, length: 1)) }
    field.afterRead = { [unowned field, unowned commands] _ in
      field.afterRead = nil
      switch change {
      case "cancel": withUnsafeCurrentTask { $0?.cancel() }
      case "invalidate": commands.contextChanged()
      default: field.view.setSelectedRange(caret)
      }
    }
  }

  let operation = Task { @MainActor in await commands.acceptDetection() }
  #expect(await operation.value == .stale)
  #expect(!field.replacementStarted)
  #expect(field.view.string == "\nwmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: ["moved", "collapsed", "rebound", "stable"], [false, true])
@MainActor func autoRequiresTheVerifiedSelectionDuringTheWindowRead(change: String, arrows: Bool)
  async throws
{
  let (field, commands) = commandFixture("\n")
  field.useKeyboardTransport()
  field.rejectsSelect = arrows
  var writes = 0
  let post = try #require(field.keyboardEvents)
  field.keyboardEvents = { event in
    if event.type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 0 {
      writes += 1
    }
    return post(event)
  }
  deliverBurst("wmp ", to: commands)
  field.insert("wmp ")
  let caret = field.view.selectedRange()
  let source = NSRange(location: 1, length: 4)
  let moved = change == "collapsed" ? caret : NSRange(location: 0, length: 1)
  _ = try #require(commands.detect(.auto))

  var checked = false
  field.afterRead = { [unowned field] range in
    guard range == NSRange(location: 0, length: 5), field.view.selectedRange() == source else {
      return
    }
    checked = true
    field.afterRead = nil
    if change == "stable" { return }
    field.view.setSelectedRange(moved)
    if change == "rebound" {
      // Only the first observation reports a different selection.
      var reads = 0
      field.onContextRead = { [unowned field] in
        reads += 1
        if reads == 2 { field.view.setSelectedRange(source) }
      }
    }
  }

  let status = await commands.acceptDetection()
  #expect(checked)
  if change == "stable" {
    #expect(status == .replaced)
    #expect(writes == 1)
    #expect(field.view.string == "\nไทย ")
    #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
    #expect(await commands.undo() == .undone)
  } else {
    // A word that comes back selected would be replaced by the next letter.
    #expect(status == (change == "rebound" ? .selectionLeft : .stale))
    #expect(writes == 0)
    if change != "rebound" { #expect(field.view.selectedRange() == moved) }
    #expect(!commands.hasUndo)
  }
  #expect(field.view.string == "\nwmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: ["prefix", "interruption", "paragraph", "partial", "rebound", "stable"]) @MainActor
func autoRechecksBeforeShiftLeftAfterSelectionRefusal(change: String) async throws {
  let (field, commands) = commandFixture("\n")
  field.useKeyboardTransport()
  let post = try #require(field.keyboardEvents)
  var arrows = 0
  field.keyboardEvents = { event in
    if event.type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 123 {
      arrows += 1
    }
    return post(event)
  }
  field.rejectsSelect = true
  field.onRejectedSelection = { [unowned field, unowned commands] in
    field.onRejectedSelection = nil
    switch change {
    case "prefix", "rebound":
      field.view.string = "@wmp "
      field.view.setSelectedRange(NSRange(location: 5, length: 0))
      if change == "rebound" {
        field.afterRead = { [unowned field] _ in
          field.afterRead = nil
          field.view.string = "\nwmp "
          field.view.setSelectedRange(NSRange(location: 5, length: 0))
        }
      }
    case "partial":
      field.nativeParagraphStart = 2
      field.rejectReadAcross = 2
      field.afterRead = { [unowned field] _ in
        field.nativeParagraphStart = nil
        field.rejectReadAcross = nil
      }
    case "interruption": commands.hasPendingAutoInterruption = { true }
    case "paragraph": field.nativeParagraphStart = 2
    default: break
    }
  }
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  _ = try #require(commands.detect(.auto))
  let status = await commands.acceptDetection()
  #expect(field.onRejectedSelection == nil)
  #expect(field.view.selectedRange() == NSRange(location: 5, length: 0))
  if change == "stable" {
    #expect(arrows == 4)
    #expect(status == .replaced)
    #expect(field.view.string == "\nไทย ")
    #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
    #expect(commands.hasUndo)
  } else {
    #expect(arrows == 0)
    #expect(status != .replaced)
    #expect(field.view.string == (change == "prefix" ? "@wmp " : "\nwmp "))
    #expect(field.keyboardID == KeyboardLayout.english.rawValue)
    #expect(!commands.hasUndo)
  }
}

@Test @MainActor func autoRejectsConflictingParagraphBeforeShiftLeft() async throws {
  let (field, commands) = commandFixture("\n")
  field.nativeParagraphStart = 1
  field.useKeyboardTransport()
  field.rejectsSelect = true
  field.onRejectedSelection = { [unowned field] in
    field.view.string = "@wmp "
    field.view.setSelectedRange(NSRange(location: 5, length: 0))
    field.nativeParagraphStart = 0
    // The cluster read saw the changed marker even if a later query returns the old one.
    field.afterRead = { [unowned field] _ in field.nativeParagraphStart = 1 }
  }
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  _ = try #require(commands.detect(.auto))
  #expect(await commands.acceptDetection() != .replaced)
  #expect(field.view.string == "@wmp ")
  #expect(field.view.selectedRange() == NSRange(location: 5, length: 0))
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: [0, 1], [false, true]) @MainActor
func autoKeepsParagraphBoundaryAfterUnreadableNeighbor(scenario: Int, keyboard: Bool) async {
  let field = TestField(scenario == 0 ? "\u{FFFC}" : "hello😀")
  field.nativeParagraphStart = scenario == 0 ? 1 : 7
  field.rejectReadAcross = scenario == 0 ? 0 : 6
  if keyboard { field.useKeyboardTransport() }
  let base = field.view.string
  let commands = CommandController(field: field)
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  #expect(commands.detect(.auto)?.converted == "ไทย ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == base + "ไทย ")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == base + "wmp ")
}

@Test @MainActor func autoRejectsBoundaryMutationDuringDetection() async {
  let (field, commands) = commandFixture("\n")
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  var mutated = false
  field.afterRead = { _ in
    guard !mutated else { return }
    mutated = true
    field.view.string = "@wmp "
    field.view.setSelectedRange(NSRange(location: 5, length: 0))
  }
  _ = commands.detect(.auto)
  field.afterRead = nil
  let status = await commands.acceptDetection()
  #expect(status == .stale || status == .nothingToConvert)
  #expect(field.view.string == "@wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: [true, false]) @MainActor
func autoClearsEditedResultUndoStatusAfterWrite(expire: Bool) async throws {
  let (field, commands) = commandFixture("wmp")
  let settings = Settings(switchesKeyboardForManual: false)
  #expect(await commands.perform(.layout, settings: settings) == .replaced)
  field.view.string = "ไxย"
  field.view.setSelectedRange(NSRange(location: 3, length: 0))
  commands.validateContext()
  commands.typed(" l;ylfu ", layout: .english)
  field.insert(" l;ylfu ")
  _ = try #require(commands.detect(.auto))
  if expire {
    #expect(await commands.acceptDetection() == .replaced)
    commands.expireUndo()
  } else {
    field.keyboardEvents = { $0.type == .keyDown }
    #expect(await commands.acceptDetection() == .selectionLeft)
    field.keyboardEvents = nil
  }
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func autoAcceptsEditorNBSPWhenTypingRunEndsInSpace() async {
  let (field, commands) = commandFixture("")
  commands.typed("l;ylfu ", layout: .english)
  field.insert("l;ylfu\u{00A0}")
  #expect(commands.detect(.auto)?.converted == "สวัสดี\u{00A0}")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "สวัสดี\u{00A0}")
}

@Test @MainActor func delayedCaretCheckMustRespectTheMoreRecentSelectionCount() async throws {
  let (field, commands) = commandFixture("wmp Jane")
  field.selectText("wmp")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  field.view.setSelectedRange(NSRange(location: 8, length: 0))
  field.insert("!")
  field.selectText("ไทย")
  commands.textDidChange(checkingUndo: false)
  // The count is back at the original eight, but the selection was observed at nine.
  field.view.string = "ไทย June"
  field.view.setSelectedRange(NSRange(location: 0, length: 0))
  var counts = 0
  field.onCountRead = { [unowned field] in
    counts += 1
    field.exposesCount = counts == 1
  }
  commands.textDidChange(valueChanged: true)
  field.onCountRead = {}
  field.exposesCount = true
  field.view.string = "ไทย June!"
  field.replacementStarted = false
  #expect(await commands.undo() == .noUndo)
  #expect(!field.replacementStarted && field.view.string == "ไทย June!")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
}

@Test @MainActor func delayedValueChangeAtZeroKeepsUndoWhileResultIsIntact() async {
  let field = TestField("ok")
  field.view.setSelectedRange(NSRange(location: 0, length: 2))
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  commands.textDidChange(valueChanged: true)
  #expect(commands.canRepeatLayout)
  field.view.setSelectedRange(NSRange(location: 0, length: 0))
  commands.textDidChange(valueChanged: true)
  #expect(commands.canRepeatLayout)
  field.view.setSelectedRange(NSRange(location: 2, length: 0))
  commands.textDidChange(checkingUndo: false)
  #expect(commands.canRepeatLayout)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "ok")
}

@Test @MainActor func undoDoesNotReplaceAnIdenticalResultShiftedIntoTheOldRange() async {
  let field = TestField("l;ylfuสวัสดี")
  field.view.setSelectedRange(NSRange(location: 0, length: 6))
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "สวัสดีสวัสดี")

  field.view.insertText("", replacementRange: NSRange(location: 0, length: 6))
  field.view.setSelectedRange(NSRange(location: 0, length: 0))
  commands.textDidChange(valueChanged: true)

  #expect(await commands.undo() == .undoTextChanged)
  #expect(field.view.string == "สวัสดี")
}

@Test @MainActor func layoutSelectionCannotOverwriteAnInlineAttachment() async throws {
  let field = TestField("hello ")
  let attachment = NSTextAttachment()
  let storage = try #require(field.view.textStorage)
  storage.append(NSAttributedString(attachment: attachment))
  storage.append(NSAttributedString(string: " l;ylfu ครับ"))
  field.view.setSelectedRange(NSRange(location: 0, length: storage.length))
  #expect(
    await CommandController(field: field).perform(.layout, settings: .init())
      == .unconvertibleSelection)
  #expect(storage.string == "hello \u{FFFC} l;ylfu ครับ")
  #expect(
    storage.attribute(.attachment, at: 6, effectiveRange: nil) as? NSTextAttachment === attachment)
}

@Test func sourceAndReadbackCheckByteLengthsIncludingEmptyText() {
  #expect(matchesSourceText("", expected: ""))
  #expect(matchesReplacementText("", expected: ""))
  #expect(!matchesSourceText("a", expected: "a\0"))
  #expect(!matchesReplacementText("a", expected: "a\0"))
}

@Test func sourceAndReadbackCompareExactTextPastEmbeddedNulls() {
  let prefix = String(repeating: "กิ 👨‍💻\0", count: 1_000)
  let source = prefix + "e\u{0301}"
  let copy = String(decoding: Array(source.utf8), as: UTF8.self)
  #expect(matchesSourceText(copy, expected: source))
  #expect(matchesReplacementText(copy, expected: source))

  // The two acute accents are canonically equivalent and have the same byte length.
  let changed = prefix + "e\u{0341}"
  #expect(!matchesSourceText(changed, expected: source))
  #expect(!matchesReplacementText(changed, expected: source))
}

@Test func sourceAndReadbackPreserveBridgedUTF16Comparisons() {
  let units = Array(repeating: UInt16(0x0E01), count: 32) + [0xD800]
  let bridged = NSString(characters: units, length: units.count) as String
  let repaired = String(decoding: units, as: UTF16.self)
  // Foundation may repair the unpaired surrogate when bridging.
  let exact = bridged.utf16.elementsEqual(repaired.utf16)
  #expect(matchesSourceText(bridged, expected: repaired) == exact)
  #expect(matchesReplacementText(bridged, expected: repaired) == exact)
  #expect(matchesSourceText(repaired, expected: bridged) == exact)
  #expect(matchesReplacementText(repaired, expected: bridged) == exact)
}

@Test func replacementReadbackOnlyAllowsNBSPInPlaceOfASCIISpace() {
  #expect(!matchesSourceText("ก\u{00A0}👨‍💻", expected: "ก 👨‍💻"))
  #expect(matchesReplacementText("ก\u{00A0}👨‍💻\u{00A0}", expected: "ก 👨‍💻 "))
  #expect(!matchesReplacementText("a b c", expected: "a\u{00A0}b c"))
  #expect(matchesReplacementText("a\u{00A0}b c", expected: "a b c"))
  #expect(!matchesReplacementText("a b\u{00A0}c", expected: "a\u{00A0}b c"))
}

@Test(arguments: [TestField.AXRefusal.range, .selectedText], [true, false]) @MainActor
func aiRefusalKeepsAnObservedSelectionChange(refusal: TestField.AXRefusal, moved: Bool)
  async throws
{
  let (field, commands) = commandFixture("same same")
  field.selectText("same")
  field.useKeyboardTransport()
  field.axRefusal = refusal
  let selection = try commands.selectedTextForAI().get()
  var first = true
  let status = await commands.replaceAI(selection, with: "done") {
    if first && moved {
      field.view.setSelectedRange(NSRange(location: 5, length: 4))
      field.afterContextRead = { [unowned field] in
        field.afterContextRead = {}
        field.selectText("same")
      }
    }
    first = false
    return true
  }
  #expect(!first)
  #expect(status == (moved ? .stale : .replaced))
  #expect(field.view.string == (moved ? "same same" : "done same"))
  #expect(commands.hasUndo == !moved)
}

@MainActor @Test func aiKeyboardWriteRejectsAnIdenticalReplacementWhileReleasingShortcutModifiers()
  async throws
{
  let field = TestField("same same")
  let selected = NSRange(location: 0, length: 4)
  field.view.setSelectedRange(selected)
  field.useKeyboardTransport()
  let commands = CommandController(field: field)
  let selection = try commands.selectedTextForAI().get()
  var polls = 0
  field.keyboardModifiers = {
    polls += 1
    if polls == 1 { return .maskShift }
    field.view.string = "same else"
    field.view.setSelectedRange(selected)
    commands.textDidChange(valueChanged: true)
    return []
  }
  let status = await commands.replaceAI(selection, with: "changed")
  #expect(polls >= 2)
  #expect(status != .replaced)
  #expect(field.view.string == "same else")
  #expect(!commands.hasUndo)
}

@Test(arguments: [false, true]) @MainActor
func dedicatedUndoObservesSelectionMovementBeforeRedo(moved: Bool) async throws {
  let (field, commands) = commandFixture("wmp l;ylfu 8iy[")
  field.selectText("l;ylfu 8iy[")
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  try #require(await commands.perform(.layout, settings: .init()) == .undone)
  let caret = field.view.selectedRange()
  if moved { field.selectText("8iy[") }
  #expect(await commands.undo() == .noUndo)
  #expect(field.view.string == "wmp l;ylfu 8iy[")
  field.view.setSelectedRange(caret)
  #expect(commands.canRepeatLayout == !moved)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(commands.requiresVerifiedLayout == !moved)
}

@Test(arguments: ["\u{200B}", "\u{FEFF}"])
@MainActor func manualSelectionsKeepLiteralsBesideEditorBoundaries(marker: String) async {
  let source = "l;ylfu 12" + marker + "09:30" + marker + "- l;ylfu"
  let field = TestField(source)
  field.keyboardID = KeyboardLayout.english.rawValue
  field.selectText(source)
  let commands = CommandController(field: field)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "สวัสดี 12" + marker + "09:30" + marker + "- สวัสดี")
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == source)
  for literal in ["12" + marker, marker + "12", marker + "16:30" + marker] {
    let digits = TestField(literal)
    digits.keyboardID = KeyboardLayout.english.rawValue
    digits.selectText(literal)
    let status = await CommandController(field: digits).perform(.layout, settings: .init())
    #expect(status == .unconvertibleSelection)
    #expect(!digits.replacementStarted && digits.view.string == literal)
    #expect(digits.keyboardID == KeyboardLayout.english.rawValue)
  }
}

@Test @MainActor func autoRechecksTheWholeResultAfterChunkReadback() async throws {
  let (field, commands) = commandFixture("")
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  _ = try #require(commands.detect(.auto))
  field.useKeyboardTransport()
  var fired = false
  field.afterRead = { [unowned field] _ in
    guard !fired, field.view.string == "ไทย " else { return }
    fired = true
    let selection = field.view.selectedRange()
    field.view.string = "xxxx"
    field.view.setSelectedRange(selection)
  }
  let status = await commands.acceptDetection()
  #expect(fired)
  #expect(status == .unverified)
  #expect(!commands.hasUndo)
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}
