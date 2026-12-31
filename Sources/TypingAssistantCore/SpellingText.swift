import Foundation

package enum SpellingLanguage: String, CaseIterable, Hashable, Sendable {
  case thai, english
}

package struct SpellingMatch: Equatable, Sendable, CustomReflectable, CustomStringConvertible {
  package let language: SpellingLanguage
  package let range: NSRange
  package let typed: String
  package let replacement: String

  package var description: String { "SpellingMatch" }
  package var customMirror: Mirror { Mirror(self, children: []) }

  package static func all(
    in text: String, caret: Int, eligible: [SpellingLanguage: IndexSet],
    exceptions: LayoutExceptions
  ) -> [SpellingMatch] {
    guard caret > 0, caret <= text.utf16.count else { return [] }
    let units = Array(text.utf16)
    let thai = eligible[.thai] ?? []
    let hasThai = ThaiSpelling.mayMatch(units[..<caret], eligible: thai)
    var suspects: [Range<Int>] = []
    if let english = eligible[.english], !english.isEmpty {
      suspects = EnglishSpelling.shared.suspects(in: units, caret: caret, eligible: english)
    }
    guard hasThai || !suspects.isEmpty,
      let sentence = SpellingText(text, units: units, caret: caret, exceptions: exceptions)
    else { return [] }
    var result =
      hasThai ? ThaiSpelling.matches(in: sentence, eligible: thai, exceptions: exceptions) : []
    for range in suspects where sentence.isProse(range) {
      if let match = EnglishSpelling.shared.match(range, in: sentence, exceptions: exceptions) {
        result.append(match)
      }
    }
    return result.sorted { $0.range.location < $1.range.location }
  }
}

struct SpellingText: CustomReflectable, CustomStringConvertible {
  let units: [UInt16]
  let caret: Int
  let start: Int
  let edges: IndexSet
  let protected: IndexSet

  var description: String { "SpellingText" }
  var customMirror: Mirror { Mirror(self, children: []) }

  init?(_ text: String, units: [UInt16], caret: Int, exceptions: LayoutExceptions) {
    var edges = IndexSet(text.indices.map { $0.utf16Offset(in: text) })
    edges.insert(units.count)
    guard edges.contains(caret) else { return nil }

    var protected = exceptions.protectedRanges(in: text)
    func protect(_ range: NSRange) {
      protected.insert(integersIn: range.location..<NSMaxRange(range))
    }
    TranslationRules.protectedRanges(in: text).forEach(protect)
    for abbreviation in text.matches(of: /(?:^|\s)(?:[ก-ฮ]\.)+|(?:^|\s)(?:ดร|นพ|พญ)\./) {
      protect(NSRange(abbreviation.range, in: text))
    }
    for abbreviation in text.matches(
      of: /(?:^|[\s\(])(?:Dr|Mr|Mrs|Ms|Prof|St|vs|[A-Za-z](?:\.[A-Za-z])+)\./)
    {
      protect(NSRange(abbreviation.range, in: text))
    }
    for token in text.split(whereSeparator: \.isWhitespace) {
      if token.contains(where: { "@#_/\\`".contains($0) })
        || token.contains(/\.[A-Za-z][A-Za-z0-9]+/)
      {
        protect(NSRange(token.startIndex..<token.endIndex, in: text))
      }
    }

    self.units = units
    self.caret = caret
    self.edges = edges
    self.protected = protected
    start = Self.sentenceStart(units[..<caret], protected: protected)
  }

  func isProse(_ range: Range<Int>) -> Bool {
    range.lowerBound >= start && range.upperBound <= caret && edges.contains(range.lowerBound)
      && edges.contains(range.upperBound) && !protected.intersects(integersIn: range)
  }

  private static func sentenceStart(_ text: ArraySlice<UInt16>, protected: IndexSet) -> Int {
    var hasText = false
    for i in text.indices.reversed() {
      switch text[i] {
      case 0x0A, 0x0D, 0x2028, 0x2029: return i + 1
      case 0x2E, 0x21, 0x3F, 0x2026, 0x3002, 0xFF01, 0xFF1F, 0x0E5A, 0x0E5B:
        if hasText, !protected.contains(i) { return i + 1 }
      case 0x20, 0xA0, 0x22, 0x27, 0x29, 0x5D, 0x2019, 0x201D: continue
      default: hasText = true
      }
    }
    return 0
  }
}
