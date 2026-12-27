import Foundation
import Testing

@testable import TypingAssistantCore

private func makeCorrection(
  _ location: Int, _ length: Int, _ replacement: String, from typedIn: KeyboardLayout = .english,
  sentence: NSRange
) -> LayoutCorrection {
  LayoutCorrection(
    range: NSRange(location: location, length: length), replacement: replacement, typedIn: typedIn,
    confidence: 1, isCertain: true, reason: "test", sentence: sentence)
}

@Test func sentenceEditPreservesPermittedNormalizationsAndRejectsOtherDifferences() throws {
  let field = UUID()
  let exceptions = LayoutExceptions()

  // NBSP between two corrected words is tolerated and preserved verbatim.
  let nbspShown = "l;ylfu\u{A0}l;ylfu"
  let nbspSentence = NSRange(location: 0, length: nbspShown.utf16.count)
  let nbspQuestion = LayoutQuestion(
    text: "l;ylfu l;ylfu",
    layouts: Array(repeating: .english, count: nbspShown.utf16.count),
    activeLayout: .english, caret: nbspShown.utf16.count, mode: .suggest)
  let nbspAnswer = LayoutAnswer(
    corrections: [
      makeCorrection(0, 6, "สวัสดี", sentence: nbspSentence),
      makeCorrection(7, 6, "สวัสดี", sentence: nbspSentence),
    ],
    nextLayout: nil, sentence: nbspSentence, activeSentence: nbspSentence)
  let nbspParagraph = SuggestionReader.Paragraph(before: nbspShown, after: "", start: 0)
  let nbspEdit = try #require(
    SentenceEdit(
      nbspQuestion, nbspAnswer, paragraph: nbspParagraph, field: field, epoch: 0, revision: 1,
      exceptions: exceptions))
  #expect(nbspEdit.original == "l;ylfu\u{A0}l;ylfu")
  #expect(nbspEdit.result == "สวัสดี\u{A0}สวัสดี")
  #expect(nbspEdit.replacement == "สวัสดี\u{A0}สวัสดี")
  #expect(nbspEdit.matches(nbspParagraph, after: false))
  #expect(
    nbspEdit.matches(
      SuggestionReader.Paragraph(before: "สวัสดี\u{A0}สวัสดี", after: "", start: 0), after: true))
  // Exact before/after validation still rejects an ASCII space where NBSP was expected.
  #expect(
    !nbspEdit.matches(
      SuggestionReader.Paragraph(before: "สวัสดี สวัสดี", after: "", start: 0), after: true))

  // Smart quotes in earlier typed words are tolerated and preserved.
  let quoteShown = "it’s “hi” l;ylfu"
  let quoteSentence = NSRange(location: 0, length: quoteShown.utf16.count)
  let quoteQuestion = LayoutQuestion(
    text: "it's \"hi\" l;ylfu",
    layouts: Array(repeating: .english, count: quoteShown.utf16.count),
    activeLayout: .english, caret: quoteShown.utf16.count, mode: .auto)
  let quoteAnswer = LayoutAnswer(
    corrections: [makeCorrection(10, 6, "สวัสดี", sentence: quoteSentence)],
    nextLayout: .thai, sentence: quoteSentence, activeSentence: quoteSentence)
  let quoteParagraph = SuggestionReader.Paragraph(before: quoteShown, after: "", start: 0)
  let quoteEdit = try #require(
    SentenceEdit(
      quoteQuestion, quoteAnswer, paragraph: quoteParagraph, field: field, epoch: 0, revision: 2,
      exceptions: exceptions))
  #expect(quoteEdit.original == quoteShown)
  #expect(quoteEdit.result == "it’s “hi” สวัสดี")
  #expect(quoteEdit.range == NSRange(location: 10, length: 6))

  // Smart quote inside the corrected word itself is handled and reversed back to the shown quote.
  let wordQuoteQuestion = LayoutQuestion(
    text: "'ko", layouts: [.english, .english, .english],
    activeLayout: .english, caret: 3, mode: .suggest)
  let wordQuoteSentence = NSRange(location: 0, length: 3)
  let wordQuoteAnswer = LayoutAnswer(
    corrections: [makeCorrection(0, 3, "งาน", sentence: wordQuoteSentence)],
    nextLayout: nil, sentence: wordQuoteSentence, activeSentence: wordQuoteSentence)
  let wordQuoteParagraph = SuggestionReader.Paragraph(before: "‘ko", after: "", start: 0)
  let wordQuoteEdit = try #require(
    SentenceEdit(
      wordQuoteQuestion, wordQuoteAnswer, paragraph: wordQuoteParagraph, field: field, epoch: 0,
      revision: 3, exceptions: exceptions))
  #expect(wordQuoteEdit.original == "‘ko")
  #expect(wordQuoteEdit.result == "งาน")
  #expect(wordQuoteEdit.suggestion.word == .init(typed: "‘ko", replacement: "งาน"))
  #expect(wordQuoteEdit.reversed(revision: 4, layout: .english).result == "‘ko")

  // Non-permitted differences are rejected.
  #expect(
    SentenceEdit(
      nbspQuestion, nbspAnswer,
      paragraph: SuggestionReader.Paragraph(before: "l;ylfu/l;ylfu", after: "", start: 0),
      field: field, epoch: 0, revision: 1, exceptions: exceptions) == nil)
  #expect(
    SentenceEdit(
      nbspQuestion, nbspAnswer,
      paragraph: SuggestionReader.Paragraph(before: "l;ylfu\tl;ylfu", after: "", start: 0),
      field: field, epoch: 0, revision: 1, exceptions: exceptions) == nil)

  // Reverse normalization (NBSP in question, ASCII space in field) is rejected.
  let reverseQuestion = LayoutQuestion(
    text: "l;ylfu\u{A0}l;ylfu",
    layouts: Array(repeating: .english, count: 13),
    activeLayout: .english, caret: 13, mode: .suggest)
  #expect(
    SentenceEdit(
      reverseQuestion, nbspAnswer,
      paragraph: SuggestionReader.Paragraph(before: "l;ylfu l;ylfu", after: "", start: 0),
      field: field, epoch: 0, revision: 1, exceptions: exceptions) == nil)

  // Normalization in untyped (pasted) text or behind the caret is rejected.
  let untypedQuoteQuestion = LayoutQuestion(
    text: "it's l;ylfu",
    layouts: [nil, nil, nil, nil, nil, .english, .english, .english, .english, .english, .english],
    activeLayout: .english, caret: 11, mode: .suggest)
  let untypedSentence = NSRange(location: 0, length: 11)
  let untypedAnswer = LayoutAnswer(
    corrections: [makeCorrection(5, 6, "สวัสดี", sentence: untypedSentence)],
    nextLayout: nil, sentence: untypedSentence, activeSentence: untypedSentence)
  #expect(
    SentenceEdit(
      untypedQuoteQuestion, untypedAnswer,
      paragraph: SuggestionReader.Paragraph(before: "it’s l;ylfu", after: "", start: 0),
      field: field, epoch: 0, revision: 1, exceptions: exceptions) == nil)

  let afterQuestion = LayoutQuestion(
    text: "l;ylfu end",
    layouts: [.english, .english, .english, .english, .english, .english, nil, nil, nil, nil],
    activeLayout: .english, caret: 6, mode: .suggest)
  let afterSentence = NSRange(location: 0, length: 6)
  let afterAnswer = LayoutAnswer(
    corrections: [makeCorrection(0, 6, "สวัสดี", sentence: afterSentence)],
    nextLayout: nil, sentence: afterSentence, activeSentence: afterSentence)
  #expect(
    SentenceEdit(
      afterQuestion, afterAnswer,
      paragraph: SuggestionReader.Paragraph(before: "l;ylfu", after: "\u{A0}end", start: 0),
      field: field, epoch: 0, revision: 1, exceptions: exceptions) == nil)
}

@Test func sentenceEditExcludesOnlySkippedOccurrenceAndKeepsWordExclusionAPI() throws {
  let field = UUID()
  let exceptions = LayoutExceptions()
  let text = "l;ylfu l;ylfu"
  let sentence = NSRange(location: 0, length: text.utf16.count)
  let question = LayoutQuestion(
    text: text,
    layouts: Array(repeating: .english, count: text.utf16.count),
    activeLayout: .english, caret: text.utf16.count, mode: .suggest)
  let answer = LayoutAnswer(
    corrections: [
      makeCorrection(0, 6, "สวัสดี", sentence: sentence),
      makeCorrection(7, 6, "สวัสดี", sentence: sentence),
    ],
    nextLayout: nil, sentence: sentence, activeSentence: sentence)
  // Non-zero paragraph start verifies absolute field range matching.
  let paragraph = SuggestionReader.Paragraph(before: text, after: "", start: 6)
  let word = Suggestion.Word(typed: "l;ylfu", replacement: "สวัสดี")

  let latestSkipped = SentenceEdit.Occurrence(
    range: NSRange(location: 13, length: 6), word: word)
  let earlierOnly = try #require(
    SentenceEdit(
      question, answer, paragraph: paragraph, field: field, epoch: 0, revision: 1,
      exceptions: exceptions, excludingOccurrences: [latestSkipped]))
  #expect(earlierOnly.ranges == [NSRange(location: 6, length: 6)])
  #expect(earlierOnly.result == "สวัสดี l;ylfu")
  #expect(earlierOnly.suggestion.range == NSRange(location: 0, length: 6))

  let bothSkipped: Set<SentenceEdit.Occurrence> = [
    latestSkipped,
    .init(range: NSRange(location: 6, length: 6), word: word),
  ]
  #expect(
    SentenceEdit(
      question, answer, paragraph: paragraph, field: field, epoch: 0, revision: 1,
      exceptions: exceptions, excludingOccurrences: bothSkipped) == nil)

  // Existing Set<Suggestion.Word> exclusion parameter remains supported.
  #expect(
    SentenceEdit(
      question, answer, paragraph: paragraph, field: field, epoch: 0, revision: 1,
      exceptions: exceptions, excluding: [word]) == nil)
}
