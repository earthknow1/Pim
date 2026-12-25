import ApplicationServices
import Foundation
import Testing

@testable import WordWriter

@MainActor @Suite struct WordWriterTests {
  /// The new word can be as long as the old one, longer or shorter.
  @Test func replacesOnlyTheWordAndTakesItBackAtOnce() async throws {
    let texts = [
      (Scene.text, Scene.old, Scene.new, "อย่าลืมส่ง invoice ให้ลูกค้า"),
      ("my adress ok\nend", "adress", "address", "my address ok\nend"),
      ("ดื่ม กาแฟฟฟ นะ\nend", "กาแฟฟฟ", "กาแฟ", "ดื่ม กาแฟ นะ\nend"),
    ]
    for (text, old, new, wanted) in texts {
      let caret = text.utf16.count - (text.hasSuffix("\nend") ? 4 : 0)
      let scene = Scene(text, word: old, new: new, caret: caret)
      let outcome = await scene.writer.apply(try scene.offer())
      #expect(scene.field.text == wanted)
      #expect(scene.right == true && scene.field.calls == 1)
      let moved = caret + new.utf16.count - old.utf16.count
      #expect(scene.field.selection == NSRange(location: moved, length: 0))
      guard case .done(let undo?) = outcome else {
        Issue.record("The plain case has to work: \(outcome.name)")
        continue
      }
      #expect(await scene.writer.apply(undo).name == "done")
      #expect(scene.field.text == text)
      #expect(scene.field.selection == NSRange(location: caret, length: 0))
    }
  }

  /// "not" on the wrong layout begins with a mark. In front of it no letter may stand.
  @Test(arguments: ["ok ", "", "one\n", "😀 "])
  func aWordMayBeginWithAMark(_ front: String) async throws {
    let scene = Scene(front + "ืนะ okay", word: "ืนะ", new: "not")
    guard case .done(let undo?) = await scene.writer.apply(try scene.offer()) else {
      Issue.record("Such a word has to work")
      return
    }
    #expect(scene.field.text == front + "not okay")
    #expect(await scene.writer.apply(undo).name == "done")
    #expect(scene.field.text == front + "ืนะ okay")
  }

  /// The call that comes too late for its place lands at the beginning of the text.
  @Test func aWordDeletedAtTheEndIsTold() async throws {
    let scene = Scene()
    let edit = try scene.offer()
    scene.field.afterLook[2] = {
      let before = $0.inputs
      $0.delete(back: 18)
      $0.inputs = before
    }
    #expect(await scene.writer.apply(edit).name == "unsure different")
    #expect(scene.field.text == "invoiceอย่าลืมส่ง" && scene.right == false)
  }

  // MARK: No clear answer

  /// Neither a second press nor another writer may send the call again.
  @Test func aCallThatMayStillComeStopsTheDocumentForAll() async throws {
    let manners: [StandInField.Manner] = [
      .yesAndNothing, .lostAndNever, .lostAndLate(.seconds(5)), .yesAndLate(.seconds(5)),
    ]
    for manner in manners {
      let scene = Scene("my adress ok", word: "adress", new: "address")
      scene.field.manner = manner
      let edit = try scene.offer()
      #expect(await scene.writer.apply(edit).name == "unsure mayStillCome")
      #expect(await scene.writer.apply(edit).name == "unchanged stopped")
      let field = scene.field
      let other = WordWriter(now: { field.time }, wait: { field.wait($0) })
      #expect(await other.apply(edit).name == "unchanged stopped")
      field.wait(.seconds(60))
      #expect(field.calls == 1 && scene.right != false)
    }
  }

  /// The person corrects the word by hand while the call has no answer. It can still run later.
  @Test func aWordWrittenByHandIsNotDone() async throws {
    let scene = Scene("my adress ok", word: "adress", new: "address")
    scene.field.manner = .lostAndLate(.seconds(5))
    let edit = try scene.offer()
    scene.field.afterCall = {
      $0.click(at: 5)
      $0.type("d")
      $0.click(at: $0.units.count)
    }
    #expect(await scene.writer.apply(edit).name == "unsure mayStillCome")
  }

  @Test func aSilentFieldIsNotDone() async throws {
    let scene = Scene()
    let edit = try scene.offer()
    scene.field.afterCall = { $0.silent = true }
    #expect(await scene.writer.apply(edit).name == "unsure unreadable")
  }

  @Test func onlyAClearNoCountsAsNo() {
    for error in [AXError.cannotComplete, .failure, .noValue] {
      #expect(TextEditField.reply(error, nil) == .lost)
    }
    #expect(TextEditField.reply(.success, nil) == .lost)
    #expect(TextEditField.reply(.success, true) == .yes)
    #expect(TextEditField.reply(.success, false) == .no)
    #expect(TextEditField.reply(.parameterizedAttributeUnsupported, nil) == .no)
  }

  @Test func undoNeedsTheUntouchedText() async throws {
    let changes: [(String, (StandInField) -> Void)] = [
      ("unchanged changed", { $0.type("ด") }),
      ("unchanged changed", { $0.click(at: $0.units.count) }),
      ("unchanged changed", { $0.click(at: 1) }),
      ("unchanged changed", { $0.edit(0..<0, "x") }),
      ("unchanged expired", { $0.wait(.seconds(61)) }),
    ]
    for (wanted, change) in changes {
      let scene = Scene()
      guard case .done(let undo?) = await scene.writer.apply(try scene.offer()) else {
        Issue.record("The first write has to work")
        continue
      }
      change(scene.field)
      #expect(await scene.writer.apply(undo).name == wanted)
      #expect(scene.field.calls == 1)
    }
  }

  /// With two copies of the word, a deleted one in front would lead Undo to the other.
  @Test func undoNeverReachesAnotherCopy() async throws {
    let scene = Scene("ไทย wmp ไทย ", word: "wmp", new: "ไทย")
    guard case .done(let undo?) = await scene.writer.apply(try scene.offer()) else {
      Issue.record("The first write has to work")
      return
    }
    scene.field.click(at: 4)
    scene.field.delete(back: 4)
    scene.field.click(at: 8)
    #expect(scene.field.text == "ไทย ไทย ")
    #expect(await scene.writer.apply(undo).name == "unchanged changed")
  }

  // MARK: Counting keys and clicks

  /// The key is counted, but its letter has not reached the text yet. The count has to be older
  /// than the look, for an offer and for its Undo.
  @Test func aKeyOnItsWayIsNoticed() async throws {
    let offer = Scene()
    offer.field.afterLook[1] = { $0.inputs?.keys += 1 }
    #expect(await offer.writer.apply(try offer.offer()).name == "unchanged changed")
    #expect(offer.field.calls == 0)

    let undo = Scene()
    let edit = try undo.offer()
    undo.field.afterLook[3] = { $0.inputs?.keys += 1 }
    guard case .done(let back?) = await undo.writer.apply(edit) else {
      Issue.record("The first write has to work")
      return
    }
    #expect(await undo.writer.apply(back).name == "unchanged changed")
    #expect(undo.field.calls == 1)
  }

  /// ⌥⌫, ⌘⌫ or ⌘Z in the last moment. The call would hit what stands there now.
  @Test func aKeyBeforeTheCallStopsIt() async throws {
    let text = "อย่าลืมส่ง รือนรแำ \nบรรทัดต่อไป"
    let caret = (text as NSString).range(of: "\n").location
    let away: (StandInField) -> Void = { $0.delete(back: Scene.old.utf16.count + 1) }
    let apply = Scene(text, caret: caret)
    let edit = try apply.offer()
    apply.field.afterLook[2] = away
    #expect(await apply.writer.apply(edit).name == "unchanged changed")
    #expect(apply.field.calls == 0)

    let undo = Scene(text, caret: caret)
    guard case .done(let back?) = await undo.writer.apply(try undo.offer()) else {
      Issue.record("The first write has to work")
      return
    }
    undo.field.afterLook[4] = away
    #expect(await undo.writer.apply(back).name == "unchanged changed")
    #expect(undo.field.calls == 1)
  }

  /// Without the counter that word is written over the next line, which is damage.
  @Test func withoutTheCounterTheSameKeyDamagesTheText() async throws {
    let text = "อย่าลืมส่ง รือนรแำ \nบรรทัดต่อไป"
    let scene = Scene(text, caret: (text as NSString).range(of: "\n").location)
    let edit = try scene.offer()
    scene.field.afterLook[2] = {
      let before = $0.inputs
      $0.delete(back: Scene.old.utf16.count + 1)
      $0.inputs = before
    }
    #expect(await scene.writer.apply(edit).name == "unsure different")
    #expect(scene.right == false)
  }

  @Test func withoutACounterNothingIsWritten() async throws {
    let scene = Scene()
    let edit = try scene.offer()
    scene.field.inputs = nil
    #expect(await scene.writer.apply(edit).name == "unchanged uncounted")
    #expect(throws: WordRefusal.uncounted) { try scene.offer() }
    #expect(scene.field.calls == 0)
  }

  @Test func aLetterOfTheAppIsNotTyping() async throws {
    for click in [false, true] {
      let scene = Scene("ก ดนนกก", word: "ดนนก", new: "food")
      let edit = try scene.offer()
      scene.field.afterLook[2] = { $0.edit(2..<2, "x") }
      if click { scene.field.afterCall = { $0.click(at: $0.units.count) } }
      #expect(await scene.writer.apply(edit).name == "unsure different")
      #expect(scene.right == false)
    }
  }

  @Test func neverMoreLettersThanKeys() async throws {
    for (letters, wanted) in [("ด", "done, no undo"), ("ดด", "unsure different")] {
      let scene = Scene()
      let edit = try scene.offer()
      scene.field.afterCall = { $0.type(letters) }
      #expect(await scene.writer.apply(edit).name == wanted)
      #expect(scene.right == true)
    }
  }

  @Test func whatThePersonDoesAfterTheCallIsTheirOwn() async throws {
    let events: [(StandInField) -> Void] = [
      { $0.type("ด") }, { $0.type("\n") }, { $0.delete() }, { $0.click(at: 2) },
    ]
    for event in events {
      let scene = Scene()
      let edit = try scene.offer()
      scene.field.afterCall = event
      #expect(await scene.writer.apply(edit).name == "done, no undo")
      #expect(scene.right == true)
    }
  }

  @Test func aCaretThatMovesByItselfIsNotDone() async throws {
    let scene = Scene()
    let edit = try scene.offer()
    scene.field.afterCall = { $0.selection.location = 3 }
    #expect(await scene.writer.apply(edit).name == "unsure caret")
  }

  /// A typed letter leaves the Insertion point behind it, not a selection.
  @Test func aSelectionBehindATypedLetterIsNotDone() async throws {
    let scene = Scene()
    let edit = try scene.offer()
    scene.field.afterCall = {
      $0.type("ด")
      $0.selection = NSRange(location: 1, length: 2)
    }
    #expect(await scene.writer.apply(edit).name == "unsure different")
  }

  @Test func aChangeBehindTheCaretIsTold() async throws {
    let scene = Scene("a wmp ok\nnext line", word: "wmp", new: "map", caret: 8)
    let edit = try scene.offer()
    scene.field.afterLook[2] = { $0.edit(10..<11, "z") }
    #expect(await scene.writer.apply(edit).name == "unsure different")
  }

  @Test func theCounterCountsWhatCanChangeText() {
    let counter = InputCounter()
    #expect(counter.count == nil)
    counter.setRunning(true)
    let start = counter.count!
    for type in [.keyDown, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
      as [CGEventType]
    { counter.saw(type) }
    #expect(
      counter.count == InputCount(keys: start.keys + 2, others: start.others + 3))
    for type in [.keyUp, .flagsChanged, .scrollWheel, .mouseMoved, .leftMouseUp] as [CGEventType] {
      counter.saw(type)
    }
    #expect(counter.count == InputCount(keys: start.keys + 2, others: start.others + 3))
    counter.saw(.tapDisabledByTimeout)
    #expect(counter.count == InputCount(keys: start.keys + 2, others: start.others + 4))
    counter.setRunning(false)
    #expect(counter.count == nil)
    counter.setRunning(true)
    #expect(counter.count != InputCount(keys: start.keys + 2, others: start.others + 4))
  }

  // MARK: Who has the keyboard

  @Test func onlyAClearYesWrites() async throws {
    for (answer, wanted) in [(KeyboardAnswer.no, "elsewhere"), (.noAnswer, "noAnswer")] {
      let scene = Scene()
      let edit = try scene.offer()
      scene.field.answer = answer
      #expect(await scene.writer.apply(edit).name == "unchanged \(wanted)")
      #expect(scene.field.calls == 0)
      #expect(throws: WordRefusal.self) { try scene.offer() }
    }
  }

  /// The call names its field, so a panel that opens after the question changes nothing.
  @Test func aPanelAfterTheQuestionLeavesTheOfferedWord() async throws {
    let scene = Scene()
    let edit = try scene.offer()
    scene.field.afterLook[2] = { $0.answer = .no }
    #expect(await scene.writer.apply(edit).name == "done")
    #expect(scene.field.calls == 1 && scene.right == true)
  }

  @Test func theQuestionHasThreeAnswers() {
    let field = AXUIElementCreateApplication(11)
    let panel = AXUIElementCreateApplication(12)
    func ask(_ app: pid_t?, _ focused: AXUIElement?, own: Bool = false) -> KeyboardAnswer {
      var question = KeyboardQuestion()
      question.ownPanelHasKeyboard = { own }
      question.focusedApp = { app }
      question.focusedField = { focused }
      return question.ask(for: field, of: 11)
    }
    #expect(ask(11, field) == .yes)
    #expect(ask(12, panel) == .no)
    #expect(ask(11, panel) == .no)
    #expect(ask(11, field, own: true) == .no)
    // Silence, half an answer, and a helper that shows the same field.
    #expect(ask(nil, nil) == .noAnswer)
    #expect(ask(11, nil) == .noAnswer)
    #expect(ask(nil, field) == .noAnswer)
    #expect(ask(12, nil) == .noAnswer)
    #expect(ask(12, field) == .noAnswer)
  }

  // MARK: Long texts

  @Test func theLongestTextLeavesRoomToGrow() async throws {
    func scene(_ length: Int, _ new: String) -> Scene {
      let end = " wmp ok"
      return Scene(
        String(repeating: "a", count: length - end.utf16.count) + end, word: "wmp", new: new)
    }
    for (new, typed) in [("map", false), ("longer", false), ("longer", true)] {
      let long = scene(50_000, new)
      let edit = try long.offer()
      if typed { long.field.afterCall = { $0.type("x") } }
      #expect(await long.writer.apply(edit).name == (typed ? "done, no undo" : "done"))
    }
    let shorter = scene(50_000, "m")
    guard case .done(let undo?) = await shorter.writer.apply(try shorter.offer()) else {
      Issue.record("The first write has to work")
      return
    }
    #expect(await shorter.writer.apply(undo).name == "done")
    #expect(throws: WordRefusal.tooLong) { try scene(50_001, "map").offer() }
    #expect(throws: WordRefusal.tooLong) {
      try scene(100, String(repeating: "b", count: 904)).offer()
    }
  }

  // MARK: The text moves between the last look and the call

  /// This cannot be prevented. Reading the same place again does not even notice it.
  @Test(arguments: ["x", "กก", "อย่าลืมส่ง รือนรแำ "])
  func movedTextIsToldAndNotRepaired(_ added: String) async throws {
    let careless = Scene()
    careless.field.edit(0..<0, added)
    _ = careless.field.replace(careless.word, with: Scene.new)
    let place = NSRange(location: careless.word.location, length: Scene.new.utf16.count)
    #expect((careless.field.text as NSString).substring(with: place) == Scene.new)
    #expect(careless.right == false)

    let scene = Scene()
    let edit = try scene.offer()
    scene.field.afterLook[2] = { $0.edit(0..<0, added) }
    #expect(await scene.writer.apply(edit).name == "unsure different")
    #expect(scene.right == false && scene.field.calls == 1)
    #expect(await scene.writer.apply(edit).name == "unchanged stopped")
  }

  @Test func aChangeSinceTheOfferIsLeftAlone() async throws {
    let changes: [(String, (StandInField) -> Void)] = [
      ("changed", { $0.edit(0..<0, "x") }), ("changed", { $0.click(at: 14) }),
      // The app moves the Insertion point, and nobody counts that.
      ("changed", { $0.selection.location -= 1 }),
      ("composing", { $0.composing = true }),
      ("selection", { $0.selection = NSRange(location: 2, length: 3) }),
    ]
    for (wanted, change) in changes {
      let scene = Scene()
      let edit = try scene.offer()
      change(scene.field)
      #expect(await scene.writer.apply(edit).name == "unchanged \(wanted)")
      #expect(scene.field.calls == 0)
    }
  }

  @Test func noOfferWithoutAWholeWordBeforeTheCaret() {
    func refusal(_ text: String, _ word: NSRange, _ caret: Int, _ new: String = "X") -> WordRefusal?
    {
      do {
        _ = try WordEdit(word, as: new, in: StandInField(text, caret: caret))
        return nil
      } catch { return error }
    }
    let word = NSRange(location: 2, length: 3)
    // A mark, SARA AM, half of a pair, and a mark as the new beginning behind a letter.
    #expect(refusal("ก น้ำ ข", NSRange(location: 3, length: 2), 7) == .splitsCharacter)
    #expect(refusal("ก กำ ข", NSRange(location: 3, length: 1), 6) == .splitsCharacter)
    #expect(refusal("a 😀 b", NSRange(location: 3, length: 1), 6) == .splitsCharacter)
    #expect(refusal("กwmp b", NSRange(location: 1, length: 3), 6, "ำก") == .splitsCharacter)
    #expect(refusal("กืนะ b", NSRange(location: 1, length: 3), 6) == .splitsCharacter)
    // Swift itself would cut here, in front of a Burmese vowel sign.
    #expect(refusal("က\u{102C}mp b", NSRange(location: 1, length: 3), 6) == .splitsCharacter)
    for caret in [0, 2, 3, 5] { #expect(refusal("a wmp b", word, caret) == .caretNotBehind) }
    #expect(refusal("a wmp b", NSRange(location: 2, length: 9), 7) == .changed)
    #expect(refusal("a wmp b", word, 7, "wmp") == .notAWord)
    #expect(refusal("a wmp b", word, 7, "a\nb") == .notAWord)
    #expect(refusal("a wmp b", word, 7) == nil)
  }
}
