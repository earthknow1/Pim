import Foundation
import Testing

@testable import TypingAssistantCore

struct SpellingReviewTests {
  private typealias Paragraph = SuggestionReader.Paragraph

  private func review(_ before: String, after: String = "", start: Int = 0) -> SpellingReview {
    let paragraph = Paragraph(before: before, after: after, start: start)
    var review = SpellingReview(field: UUID(), paragraph: paragraph, revision: 1)
    review.follow(paragraph, layouts: typed(before))
    look(&review)
    return review
  }

  private func typed(_ text: String) -> [KeyboardLayout?] {
    Array(repeating: .thai, count: text.utf16.count)
  }

  private func look(
    _ review: inout SpellingReview, in languages: Set<SpellingLanguage> = [.thai],
    outside blocked: [NSRange] = []
  ) {
    review.show(
      review.misspellings(in: languages, outside: blocked, exceptions: LayoutExceptions()))
  }

  private func mixed(_ before: String, start: Int = 0) -> SpellingReview {
    let paragraph = Paragraph(before: before, after: "", start: start)
    var review = SpellingReview(field: UUID(), paragraph: paragraph, revision: 1)
    review.follow(
      paragraph,
      layouts: before.utf16.map { unit in
        switch unit {
        case 0x0E01...0x0E5B: .thai
        case 0x20...0x7E: .english
        default: nil
        }
      })
    look(&review, in: [.thai, .english])
    return review
  }

  private func places(_ review: SpellingReview) -> [Int] { review.items.map(\.range.location) }

  @Test func eachRepeatHasItsOwnAnswerWhenWordsGrow() throws {
    var review = review("กะเพา กะเพา กะเพา", after: " ท้าย", start: 20)
    let ids = review.items.map(\.id)
    #expect(places(review) == [0, 6, 12])

    review.dismiss(ids[0])
    let edit = try #require(review.edit(for: ids[1], epoch: 3))
    #expect(edit.range == NSRange(location: 26, length: 5) && edit.replacement == "กะเพรา")
    #expect(edit.matches(review.paragraph, after: false))
    review.commit(edit)
    look(&review)
    #expect(edit.matches(review.paragraph, after: true))
    #expect(review.paragraph.before == "กะเพา กะเพรา กะเพา" && review.paragraph.after == " ท้าย")
    #expect(review.items.map(\.id) == [ids[2]] && places(review) == [13])
    #expect(review.edit(for: ids[1], epoch: 3) == nil, "it has its answer")
  }

  @Test func aShorterWordMovesTheOthersBackAndUndoRestoresTheText() throws {
    var review = review("อนุญาติ ไกล้")
    let ids = review.items.map(\.id)
    let edit = try #require(review.edit(for: ids[0], epoch: 0))
    review.commit(edit)
    look(&review)
    #expect(review.paragraph.before == "อนุญาต ไกล้" && places(review) == [7])

    let undo = edit.reversed()
    #expect(undo.range == NSRange(location: 0, length: 6) && undo.replacement == "อนุญาติ")
    #expect(undo.caret == edit.caret - 1 && undo.matches(review.paragraph, after: false))
    review.commit(undo)
    look(&review)
    #expect(undo.matches(review.paragraph, after: true) && places(review) == [0, 8])
    #expect(review.items[1].id == ids[1])
  }

  @Test func onlyTextThatWasTypedInThaiCounts() {
    let paragraph = Paragraph(before: "ไกล้ ไกล้", after: " ไกล้", start: 0)
    var review = SpellingReview(field: UUID(), paragraph: paragraph, revision: 1)
    look(&review)
    #expect(review.items.isEmpty, "nobody saw it being typed")
    review.follow(paragraph, layouts: Array(repeating: nil, count: 5) + typed("ไกล้"))
    look(&review)
    #expect(places(review) == [5])
    look(&review, outside: [NSRange(location: 6, length: 2)])
    #expect(review.items.isEmpty, "a layout correction goes first")
  }

  @Test func aChangedWordIsANewQuestion() {
    var review = review("ไกล้ ไกล้")
    let first = review.items[0].id
    review.dismiss(review.items[1].id)
    review.follow(Paragraph(before: "ไกล้ ไกล", after: "", start: 0))
    look(&review)
    #expect(review.items.map(\.id) == [first])
    let again = "ไกล้ ไกล้"
    review.follow(Paragraph(before: again, after: "", start: 0), layouts: typed(again))
    look(&review)
    #expect(places(review) == [0, 5] && review.items[0].id == first)
  }

  @Test func anOtherWriterMovesTheWordsButAddsNone() {
    var review = review("ไกล้ จะ ไกล้")
    let ids = review.items.map(\.id)
    review.follow(Paragraph(before: "ไกล้ กะเพา จะ ไกล้", after: "", start: 0))
    look(&review)
    #expect(review.items.map(\.id) == ids && places(review) == [0, 14])
  }

  @Test func aPastedRepeatNeverInheritsTheOriginalRow() throws {
    var review = review("ไกล้บ้าน")
    let id = try #require(review.items.first?.id)
    review.follow(Paragraph(before: "ไกล้สวน ไกล้บ้าน", after: "", start: 0))
    look(&review)
    #expect(review.edit(for: id, epoch: 0)?.range.location != 0)
    #expect(review.items.allSatisfy { $0.range.location == "ไกล้สวน ".utf16.count })
  }

  @Test func ambiguousExternalChangesInvalidateOnlyTheUncertainRow() throws {
    var review = review("พรุ้งนี้ ไกล้")
    let rows = review.items
    try #require(rows.count == 2)
    review.follow(Paragraph(before: "พรุ้งนี้ ไกล้ ไกล้", after: "", start: 0))
    look(&review)
    #expect(review.items == [rows[0]])
    #expect(review.edit(for: rows[1].id, epoch: 0) == nil)
  }

  @Test func aLongParagraphKeepsItsWordsWhileTheReadingSlides() {
    let filler = String(repeating: "กา", count: 40)
    var review = review("กขค" + filler + "ไกล้", start: 100)
    let id = review.items[0].id
    review.follow(Paragraph(before: filler + "ไกล้นะ", after: "", start: 103))
    look(&review)
    #expect(review.items.map(\.id) == [id] && places(review) == [80])
    #expect(review.edit(for: id, epoch: 0)?.range == NSRange(location: 183, length: 4))
    review.follow(Paragraph(before: filler + "ไกล้นะ", after: "", start: 500))
    look(&review)
    #expect(review.edit(for: id, epoch: 0)?.range == NSRange(location: 580, length: 4))
  }

  @Test func textFromALayoutCorrectionIsChecked() throws {
    let keys = "l;yffu"
    let sentence = NSRange(location: 0, length: 6)
    let paragraph = Paragraph(before: keys, after: "", start: 4)
    let edit = try #require(
      SentenceEdit(
        LayoutQuestion(
          text: keys, layouts: Array(repeating: .english, count: 6), activeLayout: .english,
          caret: 6, mode: .suggest),
        LayoutAnswer(
          corrections: [
            LayoutCorrection(
              range: sentence, replacement: "สวัดดี", typedIn: .english, confidence: 1,
              isCertain: true, reason: "test", sentence: sentence)
          ], nextLayout: nil, sentence: sentence, activeSentence: sentence),
        paragraph: paragraph, field: UUID(), epoch: 0, revision: 1,
        exceptions: LayoutExceptions()))
    var review = SpellingReview(field: UUID(), paragraph: paragraph, revision: 1)
    look(&review)
    #expect(review.items.isEmpty)
    review.commit(edit)
    look(&review)
    #expect(review.items.map(\.replacement) == ["สวัสดี"] && places(review) == [0])
  }

  @Test func theSecondOfTwoLanguagesCanBeFixedFirst() throws {
    var review = mixed("🙂 Speling ไกล้ adress ", start: 40)
    let ids = review.items.map(\.id)
    #expect(review.items.map(\.language) == [.english, .thai, .english])
    #expect(places(review) == [3, 11, 16])

    let thai = try #require(review.edit(for: ids[1], epoch: 0))
    #expect(thai.range == NSRange(location: 51, length: 4) && thai.language == .thai)
    review.commit(thai)
    look(&review, in: [.thai, .english])
    #expect(review.items.map(\.id) == [ids[0], ids[2]])

    let english = try #require(review.edit(for: ids[0], epoch: 0))
    #expect(english.range == NSRange(location: 43, length: 7) && english.language == .english)
    review.commit(english)
    look(&review, in: [.thai, .english])
    #expect(review.paragraph.before == "🙂 Spelling ใกล้ adress ")
    #expect(review.items.map(\.id) == [ids[2]] && places(review) == [17])

    let undo = english.reversed()
    #expect(undo.range == NSRange(location: 43, length: 8) && undo.language == .english)
    review.commit(undo)
    look(&review, in: [.thai, .english])
    #expect(review.items.map(\.typed) == ["Speling", "adress"] && places(review) == [3, 16])
    #expect(review.items[1].id == ids[2])
  }

  @Test func eachLanguageChecksOnlyWhatWasTypedInIt() {
    let text = "adress adress ไกล้ "
    let paragraph = Paragraph(before: text, after: "", start: 0)
    var review = SpellingReview(field: UUID(), paragraph: paragraph, revision: 1)
    let end: [KeyboardLayout?] = [nil, nil, nil, nil, nil, .english, .english]
    review.follow(paragraph, layouts: end)
    look(&review, in: [.thai, .english])
    #expect(review.items.isEmpty)
    let pasted = [KeyboardLayout?](repeating: nil, count: 7)
    let english = [KeyboardLayout?](repeating: .english, count: 7)
    review.follow(paragraph, layouts: pasted + english + typed("ไกล้"))
    look(&review, in: [.thai, .english])
    #expect(places(review) == [7, 14])
    look(&review, in: [.english], outside: [NSRange(location: 14, length: 4)])
    #expect(places(review) == [7])
    look(&review, in: [.thai, .english], outside: [NSRange(location: 9, length: 1)])
    #expect(places(review) == [14], "a layout correction goes first")
    look(&review, in: [])
    #expect(review.items.isEmpty)
  }

  @Test func aDismissedEnglishWordStaysAwayWhileOthersChange() throws {
    var review = mixed("อนุญาติ adress adress ")
    let ids = review.items.map(\.id)
    try #require(ids.count == 3)
    review.dismiss(ids[1])
    review.commit(try #require(review.edit(for: ids[0], epoch: 0)))
    look(&review, in: [.thai, .english])
    #expect(review.items.map(\.id) == [ids[2]] && places(review) == [14])
  }

  @Test func onlyAnEnglishWordAtTheCaretIsUnfinished() {
    func unfinished(_ text: String) -> [Bool] {
      let review = mixed(text)
      return review.misspellings(
        in: [.thai, .english], outside: [], exceptions: LayoutExceptions()
      ).map(review.isUnfinished)
    }
    #expect(unfinished("adress adress") == [false, true])
    #expect(unfinished("adress ") == [false])
    #expect(unfinished("ไกล้") == [false])
  }

  @Test func theListBeginsAtItsSentence() {
    #expect(
      review("มาแล้ว! ไกล้ ไกล้", start: 10).target
        == .init(
          range: NSRange(location: 23, length: 4), typed: "ไกล้", sentence: 18, caret: 27))
    #expect(review("ใกล้").target == nil)
  }

  @Test func printingShowsNoText() throws {
    let review = review("ไกล้")
    let edit = try #require(review.edit(for: review.items[0].id, epoch: 0))
    for value in [review, review.items[0], edit] as [Any] {
      var text = ""
      dump(value, to: &text)
      #expect(!"\(value) \(String(reflecting: value)) \(text)".contains("ไกล้"))
    }
  }
}
