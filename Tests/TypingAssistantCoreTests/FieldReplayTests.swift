import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor @Suite(.serialized) struct FieldReplayTests {
  private enum Word: CaseIterable {
    case greeting, meeting

    var typed: String { self == .greeting ? "l;ylfu" : "ทำำะรืเ" }
    var corrected: String { self == .greeting ? "สวัสดี" : "meeting" }
    var layout: KeyboardLayout { self == .greeting ? .english : .thai }
    var correctedLayout: KeyboardLayout { self == .greeting ? .thai : .english }
    var sentence: (typed: String, corrected: String) {
      switch self {
      case .greeting: (typed, corrected)
      case .meeting: ("พรุ่งนี้มี ทำำะรืเ ", "พรุ่งนี้มี meeting ")
      }
    }
  }

  private func press(
    _ actions: ShortcutAction..., in text: String, at selection: NSRange, habits: AppHabits,
    keyboard: KeyboardLayout = .english, clipboard: ClipboardEntry = .plain,
    isPassword: Bool = false
  ) async -> TextWorld {
    let events: [TextEvent] =
      (isPassword ? [.turnsIntoPassword] : []) + actions.map(TextEvent.press)
    let world = TextWorld(
      TextScenario(
        habits: habits, text: text, selection: selection, keyboard: keyboard,
        clipboard: clipboard, steps: events.map { TextStep(wait: 1, event: $0) }))
    await world.run()
    #expect(world.faults.isEmpty && world.knownLimits.isEmpty, "\(world.log)")
    return world
  }

  private func statuses(_ world: TextWorld) -> [CommandStatus?] {
    world.records.map { $0.status }
  }

  private func convertAndUndo(_ word: Word, _ way: AppHabits.Way, isSelected: Bool) async {
    let text = "🙂\n\(word.typed)\n🙂"
    let end = 3 + word.typed.utf16.count
    let selection =
      isSelected
      ? NSRange(location: 3, length: word.typed.utf16.count) : NSRange(location: end, length: 0)
    let habits = AppHabits(way: way)

    let converted = await press(
      .layout, in: text, at: selection, habits: habits, keyboard: word.layout)
    #expect(statuses(converted) == [.replaced])
    let expectedWrites: [TestField.AXSetter.Kind] =
      switch way {
      case .range: [.range]
      case .selectedText: [.selectedText]
      default: []
      }
    #expect(converted.records.flatMap(\.axWrites) == expectedWrites)
    #expect(converted.records.first?.pasted == false && converted.board.reads == 0)
    #expect(converted.main.string == "🙂\n\(word.corrected)\n🙂")
    #expect(
      converted.main.selection
        == NSRange(location: 3 + word.corrected.utf16.count, length: 0))
    #expect(KeyboardLayout(sourceID: converted.field.keyboardID) == word.correctedLayout)

    let undone = await press(
      .layout, .undo, in: text, at: selection, habits: habits, keyboard: word.layout)
    #expect(statuses(undone) == [.replaced, .undone])
    #expect(undone.records.flatMap(\.axWrites) == expectedWrites + expectedWrites)
    #expect(!undone.records.contains(where: \.pasted) && undone.board.reads == 0)
    #expect(undone.main.string == text)
    #expect(undone.main.selection == NSRange(location: end, length: 0))
    #expect(undone.field.keyboardID == word.layout.rawValue)
  }

  @Test(arguments: [AppHabits.Way.selectedText, .range], Word.allCases)
  private func nativeShortcutAtTheCaret(_ way: AppHabits.Way, _ word: Word) async {
    await convertAndUndo(word, way, isSelected: false)
  }

  @Test(arguments: [AppHabits.Way.selectedText, .range])
  func nativeShortcutOnASelection(_ way: AppHabits.Way) async {
    await convertAndUndo(.greeting, way, isSelected: true)
  }

  @Test(arguments: [AppHabits.Way.keys, .arrowKeys], Word.allCases)
  private func keyboardShortcutInAFieldWithoutAnAXWriter(_ way: AppHabits.Way, _ word: Word) async {
    await convertAndUndo(word, way, isSelected: false)
  }

  @Test(arguments: Word.allCases)
  private func selectionIsPastedOnceAndTheClipboardComesBack(_ word: Word) async {
    let world = await press(
      .layout, in: "🙂 \(word.typed) end",
      at: NSRange(location: 3, length: word.typed.utf16.count), habits: AppHabits(way: .hidden),
      keyboard: word.layout)
    #expect(statuses(world) == [.replaced])
    #expect(world.records.first?.pasted == true && world.records.flatMap(\.axWrites).isEmpty)
    #expect(world.main.string == "🙂 \(word.corrected) end")
    #expect(world.main.edits.count == 1)
    #expect(world.board.string(forType: .string) == "8iy[ copy 1")
    #expect(KeyboardLayout(sourceID: world.field.keyboardID) == word.correctedLayout)
  }

  @Test(arguments: [false, true])
  func selectionIsNeededWhereTheCaretIsHidden(copiesLine: Bool) async {
    let world = await press(
      .layout, in: "l;ylfu", at: NSRange(location: 6, length: 0),
      habits: AppHabits(way: .hidden, copiesLine: copiesLine))
    #expect(
      statuses(world) == [copiesLine ? .unconvertibleSelection : .noInsertionPoint])
    #expect(world.main.string == "l;ylfu" && world.main.edits.isEmpty)
    #expect(world.board.string(forType: .string) == "8iy[ copy 1")
  }

  @Test(arguments: [ClipboardEntry.password, .temporary])
  func blockedClipboardIsNotRead(_ entry: ClipboardEntry) async {
    let world = await press(
      .layout, in: "l;ylfu", at: NSRange(location: 0, length: 6),
      habits: AppHabits(way: .hidden), clipboard: entry)
    #expect(statuses(world) == [.clipboardProtected])
    #expect(world.main.edits.isEmpty && world.board.reads == 0)
  }

  @Test(arguments: [AppHabits.Way.selectedText, .range, .hidden])
  func blockedPasswordIgnoresTheShortcut(_ way: AppHabits.Way) async {
    let world = await press(
      .layout, in: "l;ylfu", at: NSRange(location: 0, length: 6), habits: AppHabits(way: way),
      isPassword: true)
    #expect(statuses(world) == [.unavailable])
    #expect(world.main.edits.isEmpty)
    #expect(world.field.rangeReadCount == 0 && world.board.reads == 0)
  }

  private func open(_ editor: ObservedEditor, optsIn: Bool = true) -> PretendDesk {
    let desk = PretendDesk()
    desk.field.edit { $0 = editor.state }
    desk.handlesLinks = editor == .webTextArea
    desk.record.setWebEditors(desk.handlesLinks && optsIn)
    return desk
  }

  private func text(_ desk: PretendDesk) -> String { desk.field.state.withLock { $0.text } }
  private func caret(_ desk: PretendDesk) -> Int { desk.field.state.withLock { $0.caret } }
  private func writes(_ desk: PretendDesk) -> [NSRange] { desk.field.state.withLock { $0.writes } }
  private func canUndo(_ desk: PretendDesk) -> Bool {
    desk.monitor.editTicket.withLock { $0?.undo == true }
  }

  private func suggestAndUndo(_ word: Word, in editor: ObservedEditor) async {
    let desk = open(editor)
    defer { desk.clear() }
    await desk.turnOn()
    let (typed, corrected) = word.sentence
    desk.type(typed, word.layout)
    desk.rest()
    #expect(await desk.wait { desk.display.word == word.corrected })
    #expect(text(desk) == typed && writes(desk).isEmpty)

    desk.display.onPress(0)
    desk.display.onPress(0)
    #expect(await desk.wait { canUndo(desk) })
    #expect(text(desk) == corrected && caret(desk) == corrected.utf16.count)
    #expect(writes(desk).count == 1)

    #expect(desk.labs.session?.handle(.undo) == true)
    #expect(await desk.wait { text(desk) == typed })
    await desk.settle()
    #expect(caret(desk) == typed.utf16.count && writes(desk).count == 2)
    #expect(desk.layout == word.layout && desk.warnings == 0)
  }

  private func autoCorrectAndUndo(in editor: ObservedEditor) async {
    let desk = open(editor)
    defer { desk.clear() }
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.labs.update()
    #expect(await desk.wait { desk.labs.session?.ownsAuto == true })
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.layout == .thai && canUndo(desk) })
    #expect(text(desk) == "สวัสดี" && writes(desk).count == 1)

    #expect(desk.labs.session?.handle(.undo) == true)
    #expect(await desk.wait { desk.layout == .english })
    await desk.settle()
    #expect(text(desk) == "l;ylfu" && writes(desk).count == 2 && desk.warnings == 0)
  }

  private func correctBothSpellings(in editor: ObservedEditor) async {
    let desk = open(editor)
    defer { desk.clear() }
    await desk.turnOnSpelling()
    desk.type("พรุ้งนี้จะไปกินข้าวไกล้บ้าน", .thai)
    #expect(await desk.wait { desk.spelling.words == ["พรุ้งนี้", "ไกล้"] })
    let rows = desk.spelling.rows
    guard rows.count == 2 else { return }
    #expect(rows.map(\.replacement) == ["พรุ่งนี้", "ใกล้"] && writes(desk).isEmpty)

    desk.spelling.onAction(rows[1].id, .apply)
    #expect(await desk.wait { desk.spelling.rows == [rows[0]] })
    #expect(text(desk) == "พรุ้งนี้จะไปกินข้าวใกล้บ้าน")
    #expect(writes(desk) == [NSRange(location: 19, length: 4)])

    desk.spelling.onAction(rows[0].id, .apply)
    #expect(await desk.wait { desk.spelling.rows.isEmpty && canUndo(desk) })
    #expect(text(desk) == "พรุ่งนี้จะไปกินข้าวใกล้บ้าน")
    #expect(writes(desk).last == NSRange(location: 0, length: 8) && writes(desk).count == 2)

    #expect(desk.labs.session?.handle(.undo) == true)
    #expect(await desk.wait { desk.spelling.words == ["พรุ้งนี้"] })
    #expect(text(desk) == "พรุ้งนี้จะไปกินข้าวใกล้บ้าน" && writes(desk).count == 3)
    #expect(desk.layout == .thai && desk.warnings == 0)
  }

  private func correctEnglishAndUndo(in editor: ObservedEditor) async {
    let desk = open(editor)
    defer { desk.clear() }
    desk.record.setSpelling(.english, enabled: true)
    desk.labs.update()
    #expect(await desk.wait { desk.record.status == .listening })
    desk.type("My freind likes speling ", .english)
    #expect(await desk.wait { desk.spelling.words == ["freind", "speling"] })
    guard let second = desk.spelling.rows.last else { return }
    #expect(writes(desk).isEmpty && second.replacement == "spelling")
    desk.spelling.onAction(second.id, .apply)
    #expect(await desk.wait { desk.spelling.words == ["freind"] && canUndo(desk) })
    #expect(text(desk) == "My freind likes spelling " && caret(desk) == 25)
    #expect(writes(desk) == [NSRange(location: 16, length: 7)])
    #expect(desk.labs.session?.handle(.undo) == true)
    #expect(await desk.wait { desk.spelling.words == ["freind", "speling"] })
    #expect(text(desk) == "My freind likes speling " && caret(desk) == 24)
    #expect(writes(desk).count == 2 && desk.warnings == 0)
    #expect(desk.record.counts.isEmpty && desk.record.recent.isEmpty)
  }

  @Test(arguments: ObservedEditor.native, Word.allCases)
  private func nativeSuggestion(_ editor: ObservedEditor, _ word: Word) async {
    await suggestAndUndo(word, in: editor)
  }

  @Test(arguments: ObservedEditor.native)
  func nativeAuto(_ editor: ObservedEditor) async { await autoCorrectAndUndo(in: editor) }

  @Test(arguments: ObservedEditor.native)
  func nativeSpelling(_ editor: ObservedEditor) async { await correctBothSpellings(in: editor) }

  @Test(arguments: ObservedEditor.native)
  func nativeEnglishSpelling(_ editor: ObservedEditor) async {
    await correctEnglishAndUndo(in: editor)
  }

  @Test(arguments: Word.allCases) private func webSuggestion(_ word: Word) async {
    await suggestAndUndo(word, in: .webTextArea)
  }

  @Test func webAuto() async { await autoCorrectAndUndo(in: .webTextArea) }

  @Test func webSpelling() async { await correctBothSpellings(in: .webTextArea) }

  @Test func webEnglishSpelling() async { await correctEnglishAndUndo(in: .webTextArea) }

  private enum Barrier: CaseIterable {
    case webWithoutOptIn, browserToolbar, webPassword
    case password, protectedContent, secretName, dialog, timeout
    case opaqueScrollArea, opaqueWindow

    var editor: ObservedEditor {
      switch self {
      case .webWithoutOptIn, .browserToolbar, .webPassword: .webTextArea
      case .opaqueScrollArea: .opaqueScrollArea
      case .opaqueWindow: .opaqueWindow
      default: .textEdit
      }
    }

    func apply(to state: inout PretendField.State) {
      switch self {
      case .browserToolbar: state.ancestors = [.window]
      case .webPassword, .password: state.subrole = "AXSecureTextField"
      case .protectedContent: state.isProtected = true
      case .secretName: state.names[.hint] = "PIN"
      case .dialog: state.ancestors = [.scrollArea, .init(role: "AXWindow", subrole: "AXDialog")]
      case .timeout: state.errors[.label] = .cannotComplete
      case .webWithoutOptIn, .opaqueScrollArea, .opaqueWindow: break
      }
    }

    var status: LabsRecord.Status {
      switch self {
      case .dialog, .timeout: .silentField
      default: .closedField
      }
    }
  }

  @Test(arguments: Barrier.allCases) private func blockedEditorIsNotRead(_ barrier: Barrier) async {
    let desk = open(barrier.editor, optsIn: barrier != .webWithoutOptIn)
    defer { desk.clear() }
    desk.field.edit { barrier.apply(to: &$0) }
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.record.setOn(true)
    desk.record.setSpelling(.thai, enabled: true)
    desk.record.setSpelling(.english, enabled: true)
    desk.labs.update()
    #expect(await desk.wait { desk.record.status == barrier.status })
    desk.type("l;ylfu ")
    desk.type("ไกล้", .thai)
    desk.type(" speling ", .english)
    desk.rest()
    await desk.settle()
    #expect(desk.field.state.withLock { $0.texts.isEmpty && $0.writes.isEmpty })
    #expect(desk.letters == 0 && desk.display.content == nil && desk.spelling.rows.isEmpty)
  }

  @Test(arguments: ["focus", "password", "dialog"])
  func blockedOfferIsNotWrittenAfterTheFieldChanges(_ change: String) async {
    let desk = open(.textEdit)
    defer { desk.clear() }
    await desk.turnOn()
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    switch change {
    case "focus": desk.field.edit { $0.identity += 1 }
    case "password": desk.field.edit { $0.subrole = "AXSecureTextField" }
    default:
      desk.field.edit {
        $0.ancestors = [.scrollArea, .init(role: "AXWindow", subrole: "AXDialog")]
      }
    }
    desk.display.onPress(0)
    await desk.settle()
    #expect(writes(desk).isEmpty && text(desk) == "l;ylfu")
    #expect(!canUndo(desk) && desk.record.recent.isEmpty && desk.layout == .english)
  }
}
