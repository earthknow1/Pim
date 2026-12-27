import AppKit
import Testing

@testable import TypingAssistant

@Test @MainActor func translationComparisonShowsTheOriginalOnlyWhenRequested() {
  let original = "ตามงาน PO-742 ก่อน 16:30"
  let translation = "Follow up on PO-742 before 16:30."
  let result = ResultComparison(
    action: .translation, original: original, answer: translation,
    mode: .onDemand)
  #expect(result.label == "Show Original")
  #expect(result.content.string == translation)
  let both = result.toggled()
  #expect(both.label == "Hide Original")
  #expect(both.content.string == "Original\n\(original)\n\nTranslation\n\(translation)")
  #expect(both.toggled().content.string == translation)
  let hidden = ResultComparison(
    action: .translation, original: original, answer: translation,
    mode: .off)
  #expect(hidden.label == nil && hidden.toggled().content.string == translation)
}

@Test @MainActor func rewriteHighlightsReplacementsWithoutSplittingThaiOrEmoji() async throws {
  let original = "ช่วยส่งไฟล์เก่า 👩🏽‍💻 on Friday"
  let answer = "ช่วยส่งไฟล์ใหม่ 👩🏽‍💻 on Monday"
  let result = ResultComparison(action: .rewrite, original: original, answer: answer, mode: .always)
  #expect(result.label == "Hide Changes")
  let display = result.content
  let text = display.string as NSString
  let old = try #require(Range(text.range(of: "Friday"), in: display.string))
  let new = try #require(Range(text.range(of: "Monday"), in: display.string))
  #expect(
    display.attribute(
      .strikethroughStyle, at: old.lowerBound.utf16Offset(in: display.string),
      effectiveRange: nil) != nil)
  #expect(
    display.attribute(
      .underlineStyle, at: new.lowerBound.utf16Offset(in: display.string),
      effectiveRange: nil) != nil)
  #expect(display.string.components(separatedBy: "👩🏽‍💻").count == 2)
  #expect(result.toggled().content.string == answer)
  #expect(!display.string.contains("�"))
  let large = ResultComparison(
    action: .rewrite, original: String(repeating: "กิ", count: 8000),
    answer: "สวัสดี", mode: .always)
  #expect(await large.prepareChanges())
  #expect(large.content.string.contains("สวัสดี"))
}

@Test @MainActor func rewriteKeepsAnswerSpellingAndExactHighlightRanges() {
  func check(
    _ original: String, _ answer: String, display: String, removed: [String], added: [String]
  ) {
    let result = ResultComparison(
      action: .rewrite, original: original, answer: answer, mode: .always)
    let content = result.content
    #expect(content.string.utf8.elementsEqual(display.utf8))
    func ranges(_ key: NSAttributedString.Key) -> [NSRange] {
      var marks: [NSRange] = []
      content.enumerateAttribute(key, in: NSRange(location: 0, length: content.length)) {
        value, range, _ in
        if value != nil { marks.append(range) }
      }
      return marks
    }
    let text = display as NSString
    #expect(ranges(.strikethroughStyle) == removed.map { text.range(of: $0) })
    #expect(ranges(.underlineStyle) == added.map { text.range(of: $0) })
  }

  let old = "Old\nstatus\nfor\nthe\nteam"
  let new = "New update from our group"
  check(old, new, display: old + " " + new, removed: [old], added: [new])

  // Canonically equal words have different UTF-16 lengths in the two versions.
  check(
    old + "\ncafé 👩🏽‍💻 red café end", new + " cafe\u{301} 👩🏽‍💻 blue cafe\u{301} done",
    display: old + "\n " + new + " cafe\u{301} 👩🏽‍💻 red blue cafe\u{301} end done",
    removed: [old + "\n", "red", "end"], added: [new + " ", "blue", "done"])

  check(
    "café glace\u{301} sucre\u{301}", "cafe\u{301} chaud sucré",
    display: "cafe\u{301} glace\u{301} chaud sucré",
    removed: ["glace\u{301}"], added: ["chaud"])
}

@Test @MainActor func settingsControlOriginalAndChangesSeparatelyForQuickActions() async throws {
  let restore = preserveDefaults(["comparison.translation", "comparison.rewrite"])
  defer { restore() }
  let settings = SettingsModel()
  settings.setComparison(.always, for: .translation)
  settings.setComparison(.off, for: .rewrite)
  #expect(SettingsModel().comparison(for: .translation) == .always)
  let input = QuickInputModel { _, _, _ in .success(("Answer", nil)) }
  input.edit("Original text")
  input.run(.translation)
  try await waitForQuickInput { input.phase == .ready }
  #expect(input.display?.content.string.contains("Original text") == true)
  input.toggleComparison()
  #expect(input.display?.content.string == "Answer")
  #expect(Preferences.comparison(.translation) == .always)
  input.run(.rewrite)
  try await waitForQuickInput { input.phase == .ready }
  #expect(input.display?.label == nil)
  input.reset()
  #expect(input.display == nil)
}

@Test @MainActor func longComparisonMarksEditsWithoutRepeatingTheUnchangedParagraphs() async throws
{
  let first = String(repeating: "Keep this paragraph. ", count: 260)
  let last = String(repeating: "ส่วนนี้ยังเหมือนเดิม ", count: 180)
  let original = first + "Before Friday" + last
  let answer = first + "Before Monday" + last
  let compared = ResultComparison(
    action: .rewrite, original: original, answer: answer, mode: .always)
  #expect(compared.firstChange == nil)
  #expect(await compared.prepareChanges())
  let result = compared.content
  let firstChange = try #require(compared.firstChange)
  #expect((result.string as NSString).substring(with: firstChange) == "Friday")
  #expect(result.string == first + "Before Friday Monday" + last)
  #expect(compared.toggled().firstChange == nil)
  #expect(compared.toggled().toggled().firstChange == firstChange)
  #expect(result.string.components(separatedBy: first).count == 2)
  #expect(result.string.components(separatedBy: last).count == 2)
  #expect(result.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) == nil)
  #expect(result.attribute(.underlineStyle, at: result.length - 2, effectiveRange: nil) == nil)
  #expect(compared.toggled().content.string == answer)
}

@Test @MainActor func distantEditsKeepRepeatedMiddleParagraphsAligned() async {
  let paragraph = "The items below are unchanged. 👩🏽‍💻\n"
  let middle = String(repeating: paragraph, count: 340)
  let answer = "Monday morning\n" + middle + "Approved"
  let compared = ResultComparison(
    action: .rewrite, original: "Friday\n" + middle + "Open", answer: answer, mode: .always)
  #expect(await compared.prepareChanges())
  let content = compared.content
  let middleRange = (content.string as NSString).range(of: middle)
  #expect(middleRange.location != NSNotFound)
  #expect(content.string.components(separatedBy: paragraph).count == 341)
  if middleRange.location != NSNotFound {
    content.enumerateAttributes(in: middleRange) { attributes, _, _ in
      #expect(attributes[.strikethroughStyle] == nil && attributes[.underlineStyle] == nil)
    }
  }
  #expect(compared.toggled().content.string == answer)
}

@Test @MainActor func longComparisonCancelsWithoutPublishingAndCachesOnlyItsOwnAnswer() async {
  let original = String(repeating: "Please review Friday. ", count: 220)
  let answer = String(repeating: "Please review Monday. ", count: 220)
  let result = ResultComparison(
    action: .rewrite, original: original, answer: answer, mode: .onDemand)
  let first = result.toggled()
  #expect(first.preparationID != nil && first.content.string == answer)
  let task = Task { await first.prepareChanges() }
  task.cancel()
  #expect(await task.value == false)
  #expect(first.preparationID != nil)
  #expect(await first.prepareChanges())
  let displayed = first.content
  let collapsed = first.toggled()
  #expect(collapsed.content.string == answer)
  let again = collapsed.toggled()
  #expect(again.preparationID == nil)
  #expect(again.content === displayed)
  #expect(await again.prepareChanges() == false)
  let next = ResultComparison(action: .rewrite, original: original, answer: "Other", mode: .always)
  #expect(next.preparationID != nil && next.content.string == "Other")
}

@Test @MainActor func unchangedRewritesSkipComparisonAndRespectTheDisplaySetting() {
  for text in ["ส่งรายงาน", String(repeating: "ช่วยตรวจรายงานก่อนส่งลูกค้า ", count: 80)] {
    for mode in ComparisonMode.allCases {
      let result = ResultComparison(action: .rewrite, original: text, answer: text, mode: mode)
      #expect(result.isUnchanged == (mode != .off))
      #expect(result.label == nil && result.preparationID == nil && result.firstChange == nil)
      #expect(result.content.string == text)
    }
    let missing = ResultComparison(action: .rewrite, original: nil, answer: text, mode: .always)
    #expect(!missing.isUnchanged && missing.label == nil && missing.preparationID == nil)
  }
}

@Test @MainActor func anInsertionHighlightsTextEvenWhenOnlyItsFormattingChanges() throws {
  let original = "Send report"
  let answer = "Send report by Friday"
  let result = ResultComparison(
    action: .rewrite, original: original, answer: answer, mode: .onDemand)
  #expect(result.firstChange == nil && result.label == "Show Changes")
  let shown = result.toggled()
  let change = try #require(shown.firstChange)
  #expect(shown.content.string == answer)
  #expect((answer as NSString).substring(with: change) == " by Friday")
  #expect(shown.content.attribute(.underlineStyle, at: change.location, effectiveRange: nil) != nil)
  #expect(shown.toggled().firstChange == nil)
}

@Test @MainActor func equalTranslationStillKeepsReviewAndOriginalToggle() {
  let text = "Do not send the contract."
  let result = ResultComparison(action: .translation, original: text, answer: text, mode: .off)
  #expect(!result.isUnchanged && result.label == "Hide Original")
  #expect(result.content.string.contains("An instruction or condition may have changed"))
  #expect(result.content.string.contains(text))
  #expect(result.firstChange == nil)
  #expect(result.toggled().label == "Show Original")
  #expect(result.toggled().content.string == text)
}

@Test @MainActor func previewHeightCapsLongDocumentsAndFitsShortThaiText() {
  let line = "ตรวจรายงานเวลา 16:30 ก่อนส่ง"
  for maximum in [CGFloat(220), CGFloat(280)] {
    let one = ResultComparison(action: .translation, original: nil, answer: line, mode: .off)
    let short = AIResultWindow.measureTextHeight(one.content, width: 348, maxHeight: maximum)
    #expect(!short.scrollable && short.height < maximum)
    let many = ResultComparison(
      action: .translation, original: nil, answer: String(repeating: line + "\n", count: 400),
      mode: .off)
    let long = AIResultWindow.measureTextHeight(many.content, width: 348, maxHeight: maximum)
    #expect(long.scrollable && long.height == maximum)
  }
}

@Test @MainActor func translationComparisonPairsParagraphsAcrossLineEndings() {
  let original = "First\r\nline\r\n\r\nSecond"
  let answer = "หนึ่ง\n\nสอง"
  let display = ResultComparison(
    action: .translation, original: original, answer: answer, mode: .always)
  #expect(
    display.content.string
      == "Original\nFirst\r\nline\n\nTranslation\nหนึ่ง\n\nOriginal\nSecond\n\nTranslation\nสอง")
  #expect(display.toggled().content.string == answer)

  let different = ResultComparison(
    action: .translation, original: original, answer: "รวมกัน", mode: .always)
  #expect(different.content.string == "Original\n\(original)\n\nTranslation\nรวมกัน")
}

@Test @MainActor func voiceOverHearsWhichWordsARewriteRemovedAndAdded() throws {
  let display = ResultComparison(
    action: .rewrite, original: "Send it on Friday", answer: "Send it on Monday", mode: .always
  ).content
  let spoken = ResultComparison.namingChanges(
    NSAttributedString(string: display.string), from: display)
  func name(of word: String) -> String? {
    let range = (spoken.string as NSString).range(of: word)
    let notes =
      spoken.attribute(
        .accessibilityAnnotationTextAttribute, at: range.location, effectiveRange: nil)
      as? [[NSAccessibility.AnnotationAttributeKey: Any]]
    return notes?.first?[.label] as? String
  }
  #expect(name(of: "Friday") == "Removed" && name(of: "Monday") == "Added")
  #expect(name(of: "Send") == nil)
}
