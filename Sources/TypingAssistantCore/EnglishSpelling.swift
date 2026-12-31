import Foundation

struct EnglishSpelling: Sendable {
  static let shared = EnglishSpelling(words: LayoutDetection.resource("en_words", extension: "txt"))

  private let ranks: [String: Int]

  init(words: Data) {
    let lines = String(decoding: words, as: UTF8.self).split(separator: "\n")
    ranks = Dictionary(
      zip(lines.map { String($0) }, 0...), uniquingKeysWith: { first, _ in first })
  }

  func suspects(in units: [UInt16], caret: Int, eligible: IndexSet) -> [Range<Int>] {
    var result: [Range<Int>] = []
    var start = 0
    while start < caret {
      guard Self.isLetter(units[start]) else {
        start += 1
        continue
      }
      let end = units[start...].firstIndex { !Self.isLetter($0) } ?? units.count
      let range = start..<end
      start = end
      guard end <= caret, Self.lengths.contains(range.count),
        eligible.contains(integersIn: range), Self.isWhole(range, in: units)
      else { continue }
      let word = String(decoding: units[range], as: UTF16.self).lowercased()
      if Self.reviewed[word] != nil || !isKnown(word) { result.append(range) }
    }
    return result
  }

  func match(
    _ range: Range<Int>, in text: SpellingText, exceptions: LayoutExceptions
  ) -> SpellingMatch? {
    let typed = String(decoding: text.units[range], as: UTF16.self)
    let word = typed.lowercased()
    guard !exceptions.words.contains(word) else { return nil }
    let (isLower, isUpper) = (typed == word, typed == typed.uppercased())
    let isCapital = String(typed.dropFirst()) == String(word.dropFirst())
    guard isCapital || (isUpper && typed.count > 5) else { return nil }
    let isFirst = !text.units[text.start..<range.lowerBound].contains(where: Self.isWord)
    let mayGuess = isLower || (isCapital && isFirst)
    guard let fix = Self.reviewed[word] ?? (mayGuess ? guess(word) : nil) else { return nil }
    var replacement = fix
    if isUpper {
      replacement = fix.uppercased()
    } else if !isLower {
      replacement = fix.prefix(1).uppercased() + String(fix.dropFirst())
    }
    return SpellingMatch(
      language: .english, range: NSRange(range), typed: typed, replacement: replacement)
  }

  private static let lengths = 3...24

  private static func isLetter(_ unit: UInt16) -> Bool {
    (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
  }

  private static func isWord(_ unit: UInt16) -> Bool { isLetter(unit) || isThai(unit) }

  private static func isThai(_ unit: UInt16) -> Bool { (0x0E01...0x0E5B).contains(unit) }

  private static func isWhole(_ range: Range<Int>, in units: [UInt16]) -> Bool {
    let before = units[..<range.lowerBound].last { !opening.contains($0) }
    let after = units[range.upperBound...].first { !closing.contains($0) }
    return before.map(isBreak) ?? true && after.map(isBreak) ?? true
  }

  private static let opening = Set("(['\"\u{2018}\u{201C}".utf16)
  private static let closing = Set(".,!?;:)]'\"\u{2019}\u{201D}".utf16)

  private static func isBreak(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x09, 0x0A, 0x0D, 0x20, 0xA0, 0x2028, 0x2029, 0x200B: true
    case 0x2013, 0x2014, 0x2026, 0xD800...0xDFFF: true
    default: isThai(unit)
    }
  }

  func isKnown(_ word: String) -> Bool {
    ranks[word] != nil || Self.modern.contains(word)
  }

  /// The rest of the list also holds common misspellings.
  func isFrequent(_ word: String) -> Bool { ranks[word].map { $0 < Self.frequent } ?? false }

  /// "Adress" is "address" with one slip inside. "Reposted" is a word of its own, and so may "vlog" be.
  func isSlip(_ word: String, of right: String) -> Bool {
    guard isFrequent(right), !isFrequent(word),
      !["re", "un", "pre", "dis", "mis", "non", "out", "over", "sub"].contains(where: {
        word.hasPrefix($0) && isFrequent(String(word.dropFirst($0.count)))
      })
    else { return false }
    let (typed, meant) = (Array(word.utf8), Array(right.utf8))
    let head = zip(typed, meant).prefix { $0 == $1 }.count
    let rest = (typed.dropFirst(head), meant.dropFirst(head))
    let tail = zip(rest.0.reversed(), rest.1.reversed()).prefix { $0 == $1 }.count
    let (gone, come) = (Array(rest.0.dropLast(tail)), Array(rest.1.dropLast(tail)))
    let isOneSlip = max(gone.count, come.count) == 1 || (gone.count == 2 && gone == come.reversed())
    return isOneSlip && Self.isLikely(typed, for: meant)
  }

  private static let frequent = 10_000
  private static let rivals = 25_000
  private static let letters = Array(UInt8(ascii: "a")...UInt8(ascii: "z"))

  private func guess(_ word: String) -> String? {
    let typed = Array(word.utf8)
    guard typed.count >= 5 else { return nil }
    var found: (word: String, rank: Int)?
    var isAmbiguous = false
    func consider(_ units: [UInt8]) {
      let word = String(decoding: units, as: UTF8.self)
      guard let rank = ranks[word], rank < Self.rivals, word != found?.word else { return }
      if found != nil { isAmbiguous = true }
      found = (word, rank)
    }
    for index in 0...typed.count where !isAmbiguous {
      for letter in Self.letters {
        var longer = typed
        longer.insert(letter, at: index)
        consider(longer)
      }
      guard index < typed.count else { break }
      var changed = typed
      changed.remove(at: index)
      consider(changed)
      for letter in Self.letters {
        changed = typed
        changed[index] = letter
        consider(changed)
      }
      guard index + 1 < typed.count else { continue }
      changed = typed
      changed.swapAt(index, index + 1)
      consider(changed)
    }
    guard !isAmbiguous, let found, found.rank < Self.frequent,
      Self.isLikely(typed, for: Array(found.word.utf8))
    else { return nil }
    return found.word
  }

  private static func isLikely(_ typed: [UInt8], for word: [UInt8]) -> Bool {
    let same = zip(typed, word).prefix(while: { $0 == $1 }).count
    if typed.count != word.count {
      return typed.count >= 6 && same > 0 && same < min(typed.count, word.count)
    }
    guard same > 0, same < typed.count - 1 else { return false }
    return typed.count >= (typed.sorted() == word.sorted() ? 5 : 7)
  }

  private static let modern: Set<String> = [
    "backend", "backends", "codecs", "longan", "patreon", "refactor", "refactors", "shader",
    "shaders", "sharded", "throughput", "upsert", "watchos",
  ]

  private static let reviewed: [String: String] = {
    let bytes = LayoutDetection.resource("english-spelling", extension: "tsv")
    var pairs: [String: String] = [:]
    for line in String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline) {
      let pair = line.split(separator: "\t")
      guard pair.count == 2 else { continue }
      pairs[String(pair[0])] = String(pair[1])
    }
    return pairs
  }()
}
