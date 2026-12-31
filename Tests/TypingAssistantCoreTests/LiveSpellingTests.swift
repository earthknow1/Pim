import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor @Suite(.serialized) struct LiveSpellingTests {
  private func text(_ desk: PretendDesk) -> String { desk.field.state.withLock { $0.text } }
  private func caret(_ desk: PretendDesk) -> Int { desk.field.state.withLock { $0.caret } }
  private func writes(_ desk: PretendDesk) -> [NSRange] { desk.field.state.withLock { $0.writes } }

  private func type(_ text: String, showing words: [String], at desk: PretendDesk) async {
    desk.type(text, .thai)
    #expect(await desk.wait { desk.spelling.words == words }, "\(desk.spelling.words)")
  }

  private func press(_ row: Int, _ action: SpellingAction = .apply, at desk: PretendDesk) {
    guard desk.spelling.rows.indices.contains(row) else {
      Issue.record("no row \(row)")
      return
    }
    desk.spelling.onAction(desk.spelling.rows[row].id, action)
  }

  @Test func everyTypoStaysOnTheListWhileTyping() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("พรุ้งนี้จะไปกินข้าวไกล้บ้าน", showing: ["พรุ้งนี้", "ไกล้"], at: desk)
    let rows = desk.spelling.rows
    #expect(rows.map(\.replacement) == ["พรุ่งนี้", "ใกล้"] && desk.spelling.writable)
    #expect(desk.monitor.spellingBox == PretendSpellingDisplay.box)
    #expect(desk.record.status == .shown)

    await type("คุณครูอนุญาติแล้ว", showing: ["พรุ้งนี้", "ไกล้", "อนุญาติ"], at: desk)
    #expect(Array(desk.spelling.rows.prefix(2)) == rows)
    #expect(text(desk) == "พรุ้งนี้จะไปกินข้าวไกล้บ้านคุณครูอนุญาติแล้ว" && writes(desk).isEmpty)
    #expect(desk.display.content == nil && desk.labs.session?.ownsAuto == false)
    #expect(desk.record.counts.isEmpty && desk.record.recent.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: desk.folder.path))
  }

  @Test func correctTextShowsNothing() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    desk.type("พรุ่งนี้จะไปกินข้าวใกล้บ้าน คุณครูอนุญาตแล้ว", .thai)
    await desk.settle()
    #expect(desk.spelling.rows.isEmpty && !desk.made.contains("spelling"))
    #expect(desk.monitor.spellingBox == nil)
  }

  @Test func aClickFixesOnlyItsOwnRepeat() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    let word = "กะเพา"
    await type("กะเพา กะเพา กะเพา", showing: [word, word, word], at: desk)
    let rows = desk.spelling.rows
    press(1, at: desk)
    press(1, at: desk)
    #expect(await desk.wait { desk.spelling.rows == [rows[0], rows[2]] })
    #expect(text(desk) == "กะเพา กะเพรา กะเพา" && caret(desk) == 18)
    #expect(writes(desk) == [NSRange(location: 6, length: 5)])

    press(0, .dismiss, at: desk)
    #expect(await desk.wait { desk.spelling.rows == [rows[2]] })
    desk.type("ครับ")
    desk.rest()
    await desk.settle()
    #expect(desk.spelling.rows == [rows[2]], "a dismissed word does not come back")
    press(0, at: desk)
    #expect(await desk.wait { desk.spelling.rows.isEmpty && desk.monitor.spellingBox == nil })
    #expect(text(desk) == "กะเพา กะเพรา กะเพราครับ")
    #expect(writes(desk).last == NSRange(location: 13, length: 5))
    #expect(desk.layout == .thai && desk.warnings == 0)
  }

  @Test func twoQuickClicksFixTwoWords() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("อนุญาติ กะเพา", showing: ["อนุญาติ", "กะเพา"], at: desk)
    press(0, at: desk)
    press(1, at: desk)
    #expect(await desk.wait { desk.spelling.rows.isEmpty })
    #expect(text(desk) == "อนุญาต กะเพรา" && writes(desk).count == 2)
  }

  @Test func undoBringsBackTheWordAndItsRow() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("อนุญาติแล้ว", showing: ["อนุญาติ"], at: desk)
    press(0, at: desk)
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    // The row goes after Undo is there. The old row would answer the wait below too early.
    #expect(await desk.wait { desk.spelling.rows.isEmpty })
    #expect(text(desk) == "อนุญาตแล้ว" && caret(desk) == 10)
    desk.press(22, [.maskControl, .maskAlternate, .maskCommand])
    #expect(await desk.wait { desk.spelling.words == ["อนุญาติ"] })
    #expect(text(desk) == "อนุญาติแล้ว" && caret(desk) == 11 && writes(desk).count == 2)
    #expect(desk.labs.session?.handle(.undo) == false && desk.layout == .thai)
  }

  @Test(arguments: [false, true])
  func layoutShortcutNeverUndoesASpellingClick(suggest: Bool) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.record.setOn(suggest)
    await desk.turnOnSpelling()
    await type("อนุญาติ", showing: ["อนุญาติ"], at: desk)
    press(0, at: desk)
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    var actions: [ShortcutAction] = []
    desk.monitor.onAction = { actions.append($0) }
    desk.press(51, .maskShift)
    await desk.settle()
    #expect(actions == [.layout])
    #expect(writes(desk).count == 1 && text(desk) == "อนุญาต")
  }

  @Test func aLaterKeyEndsUndo() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("ไกล้", showing: ["ไกล้"], at: desk)
    press(0, at: desk)
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    desk.type("ๆ")
    await desk.settle()
    #expect(desk.labs.session?.handle(.undo) == false && text(desk) == "ใกล้ๆ")
  }

  @Test func theListOutlivesTheKeys() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("กะเพา ไกล้", showing: ["กะเพา", "ไกล้"], at: desk)
    let rows = desk.spelling.rows
    desk.now += .seconds(61)
    #expect(await desk.wait { desk.letters == 0 })
    await desk.settle()
    #expect(desk.spelling.rows == rows)
    // Backspace takes off a letter that is no longer in the history.
    desk.delete()
    #expect(await desk.wait { desk.spelling.rows == [rows[0]] })
    desk.type("ครับ")
    await desk.settle()
    #expect(desk.spelling.rows == [rows[0]])
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "กะเพรา ไกลครับ" })
  }

  @Test func aWordThatIsRetypedIsANewQuestion() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("ไกล้", showing: ["ไกล้"], at: desk)
    press(0, .dismiss, at: desk)
    #expect(await desk.wait { desk.spelling.rows.isEmpty })
    desk.delete()
    await desk.settle()
    await type("้", showing: ["ไกล้"], at: desk)
  }

  @Test func theRowFollowsAnEditFromSomewhereElse() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("จะไปไกล้", showing: ["ไกล้"], at: desk)
    let rows = desk.spelling.rows
    desk.field.edit {
      $0.text = "ครับ " + $0.text
      $0.caret += 5
    }
    press(0, at: desk)
    await desk.settle()
    #expect(writes(desk).isEmpty && desk.spelling.rows == rows, "a stale click is not repeated")
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "ครับ จะไปใกล้" })
  }

  @Test(arguments: ["text", "selection", "caret", "secure", "composition", "focus", "key", "rule"])
  func aStaleClickWritesNothing(_ change: String) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("จะไปไกล้", showing: ["ไกล้"], at: desk)
    switch change {
    case "text": desk.field.edit { $0.text = "จะไปใกล้" }
    case "selection": desk.field.edit { $0.selected = 1 }
    case "caret": desk.field.edit { $0.caret = 0 }
    case "secure": desk.field.edit { $0.isProtected = true }
    case "composition": desk.field.edit { $0.hasKeyboard = false }
    case "focus": desk.field.edit { $0.identity += 1 }
    case "key": desk.press(0)
    default: Preferences.setAssistantEnabled(false, for: "test.notepad", defaults: desk.defaults)
    }
    let before = text(desk)
    press(0, at: desk)
    await desk.settle()
    #expect(writes(desk).isEmpty && text(desk) == before && desk.warnings == 0)
    #expect(desk.monitor.editTicket.withLock { $0 == nil })
  }

  @Test(arguments: [
    "click", "focus", "launcher", "secure", "selection", "caret", "pause", "off",
  ])
  func everythingIsForgottenAt(_ reason: String) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("จะไปไกล้", showing: ["ไกล้"], at: desk)
    switch reason {
    case "click": desk.mouse(.leftMouseDown, at: CGPoint(x: 600, y: 600))
    case "focus": desk.focusMoved.withLock { $0 }?()
    case "launcher": desk.front = nil
    case "secure": desk.field.edit { $0.isProtected = true }
    case "selection": desk.field.edit { $0.selected = 1 }
    case "caret": desk.field.edit { $0.caret = 0 }
    case "pause": desk.monitor.paused = true
    default:
      desk.record.setSpelling(.thai, enabled: false)
      desk.labs.update()
    }
    #expect(
      await desk.wait {
        desk.spelling.rows.isEmpty && desk.monitor.spellingBox == nil
          && desk.labs.session?.holdsText != true
      })
    await desk.settle()
    #expect(desk.spelling.rows.isEmpty && writes(desk).isEmpty)
  }

  @Test(arguments: [false, true]) func aWriteThatCannotBeVerifiedIsNotRepeated(
    keepsCaret: Bool
  ) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("กะเพา ไกล้", showing: ["กะเพา", "ไกล้"], at: desk)
    desk.field.edit {
      $0.refuses = !keepsCaret
      $0.keepsCaret = keepsCaret
    }
    press(0, at: desk)
    #expect(await desk.wait { desk.warnings == 1 && desk.spelling.rows.isEmpty })
    await desk.settle()
    #expect(writes(desk).count == 1 && desk.labs.session?.handle(.undo) == false)
  }

  @Test(arguments: [("กะเพา", "กะเพรา"), ("อนุญาติ", "อนุญาต")])
  func theCaretMayArriveAfterTheText(_ typed: String, _ corrected: String) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type(typed, showing: [typed], at: desk)
    desk.field.edit { $0.keepsCaret = true }
    press(0, at: desk)
    #expect(await desk.wait { !writes(desk).isEmpty })
    try? await Task.sleep(for: .milliseconds(35))
    desk.field.edit { $0.caret = corrected.utf16.count }
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    #expect(desk.warnings == 0 && text(desk) == corrected && writes(desk).count == 1)
  }

  @Test(arguments: [ReadOnlyAttribute.webName, .webClasses])
  func tokenFieldsAreNeverReadEvenIfTheNameChanges(_ attribute: ReadOnlyAttribute) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.handlesLinks = true
    desk.record.setWebEditors(true)
    desk.record.setOn(true)
    desk.field.edit { $0.isWeb = true }
    await desk.turnOnSpelling()
    desk.field.edit { $0.names[attribute] = "deviceToken" }
    desk.type("ไกล้", .thai)
    await desk.settle()
    #expect(desk.spelling.rows.isEmpty && desk.field.state.withLock { $0.texts.isEmpty })
  }

  @Test func aLaterCaretCannotExpandTheSpellingRead() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("ไกล้", showing: ["ไกล้"], at: desk)
    desk.field.edit {
      $0.text += String(repeating: "ก", count: 4000)
      $0.caret = $0.text.utf16.count
    }
    press(0, at: desk)
    await desk.settle()
    #expect(writes(desk).isEmpty)
    #expect(desk.field.state.withLock { $0.texts.allSatisfy { $0.utf16.count <= 1000 } })
  }

  // MARK: Fields and places

  @Test(arguments: [
    (ReadOnlyAttribute.label, "Address and search"), (.name, "urlField"),
    (.hint, "Access token"), (.title, "Device token"), (.label, "รหัสผ่าน"),
  ])
  func aNativeFieldThatIsNoPlaceForSentencesIsNotRead(
    _ attribute: ReadOnlyAttribute, _ name: String
  ) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.field.edit { $0.names[attribute] = name }
    desk.record.setSpelling(.thai, enabled: true)
    desk.labs.update()
    #expect(await desk.wait { desk.record.status == .closedField })
    desk.type("ไกล้", .thai)
    await desk.settle()
    #expect(desk.letters == 0 && desk.spelling.rows.isEmpty)
    #expect(desk.field.state.withLock { $0.texts.isEmpty })
  }

  @Test func aWebEditorWithoutBoundsStillGetsItsList() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.handlesLinks = true
    desk.record.setWebEditors(true)
    desk.field.edit {
      $0.isWeb = true
      $0.missingBounds = true
    }
    await desk.turnOnSpelling()
    await type("จะไปไกล้", showing: ["ไกล้"], at: desk)
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "จะไปใกล้" })
  }

  @Test func aFieldThatPimCannotWriteToOnlyShowsTheList() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.field.edit { $0.canReplace = false }
    await desk.turnOnSpelling()
    await type("จะไปไกล้", showing: ["ไกล้"], at: desk)
    #expect(!desk.spelling.writable)
    press(0, at: desk)
    await desk.settle()
    #expect(writes(desk).isEmpty)
  }

  @Test func theListStepsAsideForAScrollAndWithoutRoom() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("จะไปไกล้", showing: ["ไกล้"], at: desk)
    let rows = desk.spelling.rows
    desk.scroll()
    #expect(await desk.wait { desk.spelling.rows.isEmpty && desk.monitor.spellingBox == nil })
    desk.rest()
    #expect(await desk.wait { desk.spelling.rows == rows })
    desk.spelling.hasRoom = false
    desk.type("ครับ")
    #expect(await desk.wait { desk.spelling.rows.isEmpty && desk.monitor.spellingBox == nil })
    desk.spelling.hasRoom = true
    #expect(await desk.wait { desk.spelling.rows == rows })
  }

  // MARK: Together with the layout

  @Test func layoutAloneNeverLooksAtTheSpelling() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.type("จะไปไกล้", .thai)
    desk.rest()
    await desk.settle()
    #expect(!desk.made.contains("spelling") && desk.monitor.spellingBox == nil)
  }

  @Test func theListStaysAfterALayoutSuggestionIsAccepted() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.record.setOn(true)
    await desk.turnOnSpelling()
    await desk.typeWrongWord()
    await type("ไกล้", showing: ["ไกล้"], at: desk)
    #expect(await desk.wait { desk.display.word == "meeting" })
    let rows = desk.spelling.rows
    #expect(await desk.wait { desk.spelling.avoiding == desk.monitor.suggestionBox })
    desk.display.onPress(0)
    #expect(await desk.wait { text(desk) == "พรุ่งนี้มี meeting ไกล้" })
    #expect(await desk.wait { desk.display.content == nil && desk.spelling.rows == rows })
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "พรุ่งนี้มี meeting ใกล้" })
    #expect(desk.record.counts == ["Notepad": .init(shown: 1, right: 1)])
    #expect(desk.record.recent.map(\.word.replacement) == ["meeting"])
  }

  @Test(arguments: [false, true])
  func spellingFirstPreservesTheLayoutSuggestionAndUndo(_ undo: Bool) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.record.setOn(true)
    await desk.turnOnSpelling()
    await desk.typeWrongWord()
    await type("อนุญาติ", showing: ["อนุญาติ"], at: desk)
    #expect(await desk.wait { desk.display.word == "meeting" })
    press(0, at: desk)
    #expect(await desk.wait { desk.spelling.rows.isEmpty && writes(desk).count == 1 })
    #expect(desk.display.word == "meeting")
    if undo {
      desk.press(22, [.maskControl, .maskAlternate, .maskCommand])
      #expect(await desk.wait { desk.spelling.words == ["อนุญาติ"] })
      #expect(desk.display.word == "meeting")
    }
    desk.press(51, .maskShift)
    let expected = "พรุ่งนี้มี meeting " + (undo ? "อนุญาติ" : "อนุญาต")
    #expect(await desk.wait { text(desk) == expected })
    #expect(writes(desk).count == (undo ? 3 : 2))
  }

  @Test func spellingUndoInAWebEditorWithAClickOnlyLayoutOffer() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.handlesLinks = true
    desk.record.setWebEditors(true)
    desk.record.setOn(true)
    desk.field.edit {
      $0.isWeb = true
      $0.missingBounds = true
    }
    await desk.turnOnSpelling()
    await desk.typeWrongWord()
    await type("ไกล้", showing: ["ไกล้"], at: desk)
    let original = text(desk)
    press(0, at: desk)
    #expect(await desk.wait { desk.spelling.rows.isEmpty && desk.display.word == "meeting" })
    #expect(text(desk).hasSuffix("ใกล้"))
    #expect(desk.monitor.editTicket.withLock { $0?.command(for: .layout) == nil })
    var fallback: [ShortcutAction] = []
    desk.monitor.onAction = { fallback.append($0) }
    desk.press(22, [.maskControl, .maskAlternate, .maskCommand])
    #expect(await desk.wait { desk.spelling.words == ["ไกล้"] })
    #expect(text(desk) == original && writes(desk).count == 2 && fallback.isEmpty)
    #expect(desk.display.word == "meeting")
  }

  @Test func autoFixesTheLayoutAndLeavesTheSpellingToThePerson() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    Preferences.setAutoMode(true, defaults: desk.defaults)
    await desk.turnOnSpelling()
    #expect(desk.labs.session?.ownsAuto == true)
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.layout == .thai })
    await type(" ไกล้", showing: ["ไกล้"], at: desk)
    desk.rest()
    await desk.settle()
    #expect(text(desk) == "สวัสดี ไกล้" && writes(desk).count == 1)
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "สวัสดี ใกล้" })
    #expect(writes(desk).count == 2 && desk.layout == .thai)
  }

  private func turnOn(_ languages: Set<SpellingLanguage>, at desk: PretendDesk) async {
    for language in languages { desk.record.setSpelling(language, enabled: true) }
    desk.labs.update()
    #expect(await desk.wait { desk.record.status == .listening })
  }

  private func undo(at desk: PretendDesk) async {
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    desk.press(22, [.maskControl, .maskAlternate, .maskCommand])
  }

  @Test func mixedWordsAreFixedInAnyOrderAndUndone() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    let head = String(repeating: "a", count: 39) + "\n🙂 "
    desk.field.edit {
      $0.text = head
      $0.caret = head.utf16.count
    }
    await turnOn([.thai, .english], at: desk)
    desk.type("Speling ", .english)
    desk.type("ไกล้ ", .thai)
    #expect(await desk.wait { desk.spelling.words == ["Speling", "ไกล้"] })
    let rows = desk.spelling.rows
    #expect(rows.map(\.replacement) == ["Spelling", "ใกล้"] && writes(desk).isEmpty)

    press(0, at: desk)
    #expect(await desk.wait { desk.spelling.rows == [rows[1]] })
    #expect(text(desk) == head + "Spelling ไกล้ " && caret(desk) == 57)
    #expect(writes(desk) == [NSRange(location: 43, length: 7)])
    await undo(at: desk)
    #expect(await desk.wait { desk.spelling.words == ["Speling", "ไกล้"] })
    #expect(text(desk) == head + "Speling ไกล้ " && caret(desk) == 56)

    press(1, at: desk)
    #expect(await desk.wait { desk.spelling.words == ["Speling"] })
    press(0, at: desk)
    #expect(await desk.wait { desk.spelling.rows.isEmpty })
    #expect(text(desk) == head + "Spelling ใกล้ " && writes(desk).count == 4)
    #expect(desk.record.counts.isEmpty && desk.record.recent.isEmpty && desk.warnings == 0)
    #expect(!FileManager.default.fileExists(atPath: desk.folder.path))
  }

  @Test func anEnglishWordWaitsForItsEndOrForARest() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await turnOn([.english], at: desk)
    desk.type("my freind")
    await desk.settle()
    #expect(desk.spelling.rows.isEmpty && !desk.made.contains("spelling"))
    desk.rest()
    #expect(await desk.wait { desk.spelling.words == ["freind"] })
    desk.type("s")
    #expect(await desk.wait { desk.spelling.rows.isEmpty })
    await desk.settle()
    #expect(desk.spelling.rows.isEmpty)
    desk.type(".")
    #expect(await desk.wait { desk.spelling.words == ["freinds"] })
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "my friends." && desk.spelling.rows.isEmpty })
  }

  @Test(arguments: SpellingLanguage.allCases)
  func aLanguageThatIsOffShowsNothing(_ language: SpellingLanguage) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await turnOn([language], at: desk)
    desk.type("hosptial ", .english)
    desk.type("ไกล้ ", .thai)
    let word = language == .thai ? "ไกล้" : "hosptial"
    #expect(await desk.wait { desk.spelling.words == [word] })
    desk.rest()
    await desk.settle()
    #expect(desk.spelling.words == [word])
  }

  @Test func turningEnglishOffStopsItsRowsAndItsClicks() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await turnOn([.thai, .english], at: desk)
    desk.type("recieve ", .english)
    desk.type("ไกล้ ", .thai)
    #expect(await desk.wait { desk.spelling.words == ["recieve", "ไกล้"] })
    let thai = Array(desk.spelling.rows.suffix(1))
    desk.record.setSpelling(.english, enabled: false)
    press(0, at: desk)
    #expect(await desk.wait { desk.spelling.rows == thai })
    await desk.settle()
    #expect(writes(desk).isEmpty && desk.spelling.words == ["ไกล้"])
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "recieve ใกล้ " })
  }

  @Test func turningEnglishOffKeepsItsUndo() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await turnOn([.thai, .english], at: desk)
    desk.type("recieve ")
    #expect(await desk.wait { desk.spelling.words == ["recieve"] })
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "receive " })
    desk.record.setSpelling(.english, enabled: false)
    await undo(at: desk)
    #expect(await desk.wait { text(desk) == "recieve " })
    await desk.settle()
    #expect(desk.spelling.rows.isEmpty)
  }

  @Test func pastedEnglishIsNotChecked() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.field.edit {
      $0.text = "seperate "
      $0.caret = 9
    }
    await turnOn([.thai, .english], at: desk)
    desk.type("recieve ")
    #expect(await desk.wait { desk.spelling.words == ["recieve"] })
    desk.field.edit {
      $0.text += "freind "
      $0.caret += 7
    }
    desk.type("adress ")
    #expect(await desk.wait { desk.spelling.words == ["recieve", "adress"] })
    #expect(text(desk) == "seperate recieve freind adress ")
  }

  @Test(arguments: ["text", "focus", "secure", "key"])
  func aStaleEnglishClickWritesNothing(_ change: String) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await turnOn([.english], at: desk)
    desk.type("recieve ")
    #expect(await desk.wait { desk.spelling.words == ["recieve"] })
    switch change {
    case "text": desk.field.edit { $0.text = "receive " }
    case "focus": desk.field.edit { $0.identity += 1 }
    case "secure": desk.field.edit { $0.isProtected = true }
    default: desk.press(0)
    }
    let before = text(desk)
    press(0, at: desk)
    await desk.settle()
    #expect(writes(desk).isEmpty && text(desk) == before && desk.warnings == 0)
  }

  @Test func autoLeavesEnglishSpellingToThePerson() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    Preferences.setAutoMode(true, defaults: desk.defaults)
    await turnOn([.english], at: desk)
    desk.type("please recieve ")
    #expect(await desk.wait { desk.spelling.words == ["recieve"] })
    desk.rest()
    await desk.settle()
    #expect(text(desk) == "please recieve " && writes(desk).isEmpty)
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "please receive " })
  }

  @Test func englishRowsStayBesideALayoutSuggestion() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.record.setOn(true)
    await turnOn([.english], at: desk)
    await desk.typeWrongWord()
    desk.type("freind ", .english)
    #expect(await desk.wait { desk.spelling.words == ["freind"] })
    #expect(await desk.wait { desk.display.word == "meeting" })
    let rows = desk.spelling.rows
    desk.display.onPress(0)
    #expect(await desk.wait { text(desk) == "พรุ่งนี้มี meeting freind " })
    #expect(await desk.wait { desk.display.content == nil && desk.spelling.rows == rows })
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "พรุ่งนี้มี meeting friend " })
    #expect(desk.record.counts == ["Notepad": .init(shown: 1, right: 1)])
    #expect(desk.record.recent.map(\.word.replacement) == ["meeting"])
  }

  @Test func spellingWorksWithoutTheLayoutEngine() async {
    let desk = PretendDesk(loads: false)
    defer { desk.clear() }
    await desk.turnOnSpelling()
    await type("จะไปไกล้", showing: ["ไกล้"], at: desk)
    press(0, at: desk)
    #expect(await desk.wait { text(desk) == "จะไปใกล้" })
  }
}
