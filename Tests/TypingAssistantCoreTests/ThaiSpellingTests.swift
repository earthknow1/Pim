import Foundation
import Testing

@testable import TypingAssistantCore

struct ThaiSpellingTests {
  private func matches(
    _ text: String, caret: Int? = nil, excluding: Set<String> = []
  ) -> [SpellingMatch] {
    SpellingMatch.all(
      in: text, caret: caret ?? text.utf16.count,
      eligible: [.thai: IndexSet(integersIn: 0..<text.utf16.count)],
      exceptions: LayoutExceptions(words: excluding))
  }

  @Test func spellingKeepsOccurrencesInTheCurrentSentence() {
    let start = "พรุ้งนี้จะไปกินข้าว"
    #expect(matches(start).map(\.replacement) == ["พรุ่งนี้"])
    let full = start + "ไกล้บ้าน"
    #expect(matches(full).map(\.typed) == ["พรุ้งนี้", "ไกล้"])
    #expect(matches(full).map(\.replacement) == ["พรุ่งนี้", "ใกล้"])
    #expect(matches("พรุ่งนี้จะไปกินข้าวใกล้บ้าน").isEmpty)
    #expect(matches(full + " แล้วไปไกล้โรงเรียน").map(\.typed) == ["พรุ้งนี้", "ไกล้", "ไกล้"])
    #expect(matches(full + "! แม่อนุญาติแล้ว").map(\.replacement) == ["อนุญาต"])
    #expect(matches(full + "\nสวัดดี").map(\.replacement) == ["สวัสดี"])
    #expect(matches("กะเพา อนุญาติ").map(\.replacement) == ["กะเพรา", "อนุญาต"])
  }

  @Test func spellingUsesOnlyEligibleWholeGraphemesBeforeTheCaret() throws {
    let prefix = "🏡 e\u{301} อยู่"
    let first = prefix + "ไกล้"
    let text = first + "บ้าน พรุ้งนี้"
    let word = try #require(matches(text, caret: first.utf16.count).first)
    #expect(word.range == NSRange(location: prefix.utf16.count, length: "ไกล้".utf16.count))
    #expect(matches(text, caret: first.utf16.count).count == 1)
    var seen = IndexSet(integersIn: 0..<first.utf16.count)
    seen.remove(word.range.location + 1)
    #expect(
      SpellingMatch.all(
        in: text, caret: text.utf16.count, eligible: [.thai: seen], exceptions: .init()
      )
      .isEmpty)
    #expect(matches("ไกล้้").isEmpty)
    #expect(matches("ไกล้\u{301}", caret: "ไกล้".utf16.count).isEmpty)
    #expect(matches("ไกล้", caret: -1).isEmpty)
    #expect(matches("ไกล้", caret: Int.max).isEmpty)
    #expect(!String(reflecting: word).contains("ไกล้"))
    #expect(Mirror(reflecting: word).children.isEmpty)
  }

  @Test func spellingSkipsProtectedTextAndExceptions() {
    for token in [
      "https://example.com/ไกล้", "www.example.org/พรุ้งนี้", "test@ไกล้.com",
      "/tmp/สวัดดี.txt", "รหัส \u{60}โอกาศ\u{60}", "#ไกล้", "@พรุ้งนี้", "ไกล้บ้าน.swift",
    ] {
      #expect(matches(token).isEmpty, "Protected: \(token)")
    }
    #expect(matches("https://example.com/ไกล้ พรุ้งนี้").map(\.typed) == ["พรุ้งนี้"])
    #expect(matches("ที่นี่ไกล้บ้าน", excluding: ["ไกล้"]).isEmpty)
    #expect(matches("สวัดดี พรุ้งนี้", excluding: ["สวัดดี"]).map(\.typed) == ["พรุ้งนี้"])
    #expect(matches("พรุ้งนี้มีงาน 10.30 น. ครับ").map(\.typed) == ["พรุ้งนี้"])
    #expect(matches("โอกาศดู https://example.org/hello").map(\.typed) == ["โอกาศ"])
    #expect(matches("พรุ้งนี้มีงาน 10.30 น").map(\.typed) == ["พรุ้งนี้"])
    #expect(matches("กระเพาะอาหาร ร้องไห้ ขออนุญาต เริ่มใหม่ กฎหมาย ผัดกะเพรา").isEmpty)
  }

  @Test func aTimeOrAnAbbreviationDoesNotDismissEarlierWords() {
    #expect(matches("พรุ้งนี้ ๑๒.๓๐ น. เจอกันไกล้บ้าน").map(\.typed) == ["พรุ้งนี้", "ไกล้"])
    #expect(matches("กฏหมาย พ.ศ. ๒๕๖๘").map(\.typed) == ["กฏหมาย"])
    #expect(matches("สวัดดี ดร.สมชาย").map(\.typed) == ["สวัดดี"])
    #expect(matches("สวัดดีครับ. พรุ้งนี้ไปไหน").map(\.typed) == ["พรุ้งนี้"])
    #expect(matches("พรุ้งนี้ไปไหน? ").map(\.typed) == ["พรุ้งนี้"], "no other sentence has begun")
    #expect(matches("อนุญาตให้แก้ไขสัญญานี้ได้ พรุ่งนี้มีประชุมใกล้บ้าน").isEmpty)
    #expect(matches("สวัสดีครับ สั่งผัดกะเพรากับไข่เจียว ขอบคุณค่ะ").isEmpty)
  }

  @Test func bundledCorrectionsAreUnambiguousAndDoNotChain() throws {
    let url = try #require(
      LayoutDetection.resourceBundle.url(forResource: "thai-spelling", withExtension: "tsv"))
    let lines = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline)
    try #require(!lines.isEmpty)
    var seen = Set<String>()
    for line in lines {
      let columns = line.split(separator: "\t").map(String.init)
      try #require(columns.count == 2)
      let (typed, replacement) = (columns[0], columns[1])
      #expect(seen.insert(typed).inserted)
      #expect(matches(typed).map(\.replacement) == [replacement], "\(line)")
      #expect(matches(replacement).isEmpty, "\(line)")
    }
  }
}
