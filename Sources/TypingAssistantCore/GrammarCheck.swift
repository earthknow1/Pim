import Foundation

/// Which changes of a corrected English text count, and what each one says about the mistake.
///
/// The model only corrects. Now and then it also "corrects" a right sentence, so two answers have to
/// agree on a change, and changes of style, names, numbers and code are left out. What the words do
/// not prove is a doubt, for someone to judge who sees both sentences. The rule behind a change comes
/// from the two words, never from the model, so Pim cannot show a reason that is made up.
package struct GrammarCheck: Equatable, Sendable {
  package struct Mistake: Equatable, Sendable {
    /// Where the words were in the source. Empty for a missing word.
    package let range: NSRange
    package let wrong: String
    package let right: String
    /// Nil when the words do not show what sort of mistake it was.
    package let kind: GrammarRule.Kind?
    /// Nil when nothing certain can be said about the change.
    package let rule: GrammarRule?
  }

  /// One line of the source with what the model answered to each question about it.
  package struct Passage: Sendable {
    package let range: NSRange
    package let answers: [String]
    package init(range: NSRange, answers: [String]) {
      self.range = range
      self.answers = answers
    }
  }

  /// A sentence of the source that the answers correct.
  package struct Sentence: Equatable, Sendable {
    package let range: NSRange
    package let corrected: String
    package let mistakes: [Mistake]
    /// The corrected sentence with one change left out, for each change that the words do not prove.
    package let doubts: [String]
  }

  package let text: String
  package let sentences: [Sentence]
  package var mistakes: [Mistake] { sentences.flatMap(\.mistakes) }

  package init(_ source: String, passages: [Passage]) {
    self.init(
      source,
      sentences: passages.flatMap { passage in
        Self.sentences(
          in: (source as NSString).substring(with: passage.range), at: passage.range.location,
          by: passage.answers)
      })
  }

  /// The source with only these of its sentences corrected.
  package init(_ source: String, sentences: [Sentence]) {
    let result = NSMutableString(string: source)
    for sentence in sentences.reversed() {
      result.replaceCharacters(in: sentence.range, with: sentence.corrected)
    }
    text = result as String
    self.sentences = sentences
  }

  /// One line has no context but its own: the line above ends without a full stop as often as not.
  private static func sentences(
    in line: String, at start: Int, by answers: [String]
  ) -> [Sentence] {
    guard !answers.isEmpty, !answers.contains(where: { $0.contains(where: \.isNewline) }) else {
      return []
    }
    let before = GrammarWords(line)
    let facts = GrammarFacts(line, before)
    let readings = answers.map { answer in
      GrammarChange.all(from: line, to: answer).filter {
        !$0.isStyle(in: line) && !facts.allowsBoth($0)
      }
    }
    let protected = TranslationRules.protectedRanges(in: line, compactCodes: true)
    let changes = facts.agreed(readings).filter { change in
      !protected.contains {
        NSIntersectionRange($0, change.range).length > 0
          || ($0.location < change.range.location && change.range.location < NSMaxRange($0))
      }
    }

    var shift = 0
    let places = changes.map { change in
      defer { shift += change.replacement.utf16.count - change.range.length }
      return change.newLocation(shiftedBy: shift)
    }
    let whole = NSRange(location: 0, length: line.utf16.count)
    let text = GrammarChange.applying(changes[...], to: line, in: whole)
    // A word can also grow into a link or a piece of code from the outside.
    func fragments(_ text: String) -> [String] {
      TranslationRules.protectedRanges(in: text, compactCodes: true)
        .map { (text as NSString).substring(with: $0) }.sorted()
    }
    guard fragments(line) == fragments(text) else { return [] }
    let after = GrammarWords(text)
    let verdicts = zip(changes, places).map { change, place in
      GrammarExplanation.verdict(on: change, at: place, before: before, after: after)
    }
    func inSource(_ range: NSRange) -> NSRange {
      NSRange(location: start + range.location, length: range.length)
    }
    return facts.sentences(of: changes).map { range, changed in
      Sentence(
        range: inSource(range),
        corrected: GrammarChange.applying(changes[changed], to: line, in: range),
        mistakes: changed.map { place in
          Mistake(
            range: inSource(changes[place].words), wrong: changes[place].wrong,
            right: changes[place].right, kind: verdicts[place].kind, rule: verdicts[place].rule)
        },
        doubts: changed.filter { !verdicts[$0].isProven }.map { doubt in
          GrammarChange.applying(
            changes[changed.lowerBound..<doubt] + changes[(doubt + 1)..<changed.upperBound],
            to: line, in: range)
        })
    }
  }

  /// The lines to ask about, without indents and list marks, so that a model cannot lose them.
  package static func passages(in source: String) -> [NSRange] {
    let contents = source as NSString
    var ranges: [NSRange] = []
    // Also a block that the selection cuts off before its end.
    let code = source.ranges(of: /```(?s:.*?)(?:```|\z)/).map { NSRange($0, in: source) }
    contents.enumerateSubstrings(
      in: NSRange(location: 0, length: contents.length), options: .byLines
    ) { line, range, _, _ in
      guard let line, !code.contains(where: { NSIntersectionRange($0, range).length > 0 }) else {
        return
      }
      let mark = line.prefixMatch(of: /\s*(?:(?:[-*•–>]|#{1,6}|\d+[.)]|\[[ xX]?\])\s+)*/)
      let lead = mark.map { line[$0.range].utf16.count } ?? 0
      let body = (line as NSString).substring(from: lead)
      let end = body.replacing(/\s+$/, with: "").utf16.count
      guard isEnglish(body) else { return }
      ranges.append(NSRange(location: range.location + lead, length: end))
    }
    return ranges
  }

  /// A name or a code word alone is not a sentence, and Thai text has other rules.
  static func isEnglish(_ line: String) -> Bool {
    let latin = line.unicodeScalars.count { $0.isASCII && $0.properties.isAlphabetic }
    let others = line.unicodeScalars.count { !$0.isASCII && $0.properties.isAlphabetic }
    return latin > others && line.split(whereSeparator: \.isWhitespace).count > 1
  }
}

/// A word, a number or one mark, without the space around it.
struct GrammarToken: Equatable {
  let text: String
  let range: NSRange
  var lower: String { text.lowercased().replacing("’", with: "'") }
  var isWord: Bool { text.contains(where: { $0.isLetter || $0.isNumber }) }
  /// "Dr." and "Dr" are the same title, and "p.m." and "pm" the same time.
  var plain: String {
    let text = text.replacing("’", with: "'")
    if text.wholeMatch(of: /(?:[A-Za-z]\.)+[A-Za-z]?/) != nil {
      return text.replacing(".", with: "")
    }
    return isWord && text.hasSuffix(".") ? String(text.dropLast()) : text
  }

  /// The dot of "Dr." ends no sentence.
  private static let pattern = try? NSRegularExpression(
    pattern: #"(?i:\b(?:mr|mrs|ms|dr|prof|st|vs|etc|e\.g|i\.e|a\.m|p\.m)\.(?![\p{L}\p{N}]))|"#
      + #"[\p{L}\p{M}\p{N}]+(?:['’.:@/_-][\p{L}\p{M}\p{N}]+)*|\S"#)

  static func all(in text: String) -> [Self] {
    let contents = text as NSString
    let all = NSRange(location: 0, length: contents.length)
    return (pattern?.matches(in: text, range: all) ?? []).map {
      Self(text: contents.substring(with: $0.range), range: $0.range)
    }
  }
}

struct GrammarChange: Equatable {
  /// What to replace in the source, with the space that has to go or come.
  let range: NSRange
  let replacement: String
  /// The words themselves, to show and to explain.
  let words: NSRange
  let wrong: String
  let right: String

  /// Where the new words, or the gap that the old ones left, begin in the corrected text.
  func newLocation(shiftedBy shift: Int) -> Int {
    let lead = (replacement as NSString).range(of: right)
    return range.location + shift
      + (right.isEmpty || lead.location == NSNotFound ? 0 : lead.location)
  }

  static func applying(_ changes: ArraySlice<Self>, to line: String, in range: NSRange) -> String {
    let result = NSMutableString(string: (line as NSString).substring(with: range))
    for change in changes.reversed() {
      let place = NSRange(
        location: change.range.location - range.location, length: change.range.length)
      result.replaceCharacters(in: place, with: change.replacement)
    }
    return result as String
  }

  static func all(from source: String, to answer: String) -> [Self] {
    let old = GrammarToken.all(in: source)
    let new = GrammarToken.all(in: answer)
    func same(_ token: GrammarToken) -> String { token.text.replacing("’", with: "'") }
    var removed = IndexSet()
    var added = IndexSet()
    for change in new.map(same).difference(from: old.map(same)) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): added.insert(offset)
      }
    }
    var parts: [(old: Range<Int>, new: Range<Int>)] = []
    var (i, j) = (0, 0)
    while i < old.count || j < new.count {
      let start = (i, j)
      while removed.contains(i) { i += 1 }
      while added.contains(j) { j += 1 }
      if start != (i, j) { parts.append((start.0..<i, start.1..<j)) }
      i += 1
      j += 1
    }
    parts = joiningMoves(parts, old, new)
    return parts.map { part in
      make(part.old, part.new, source as NSString, old, answer as NSString, new)
    }
  }

  /// "where is he" and "where he is" differ in two places, but it is one mistake.
  private static func joiningMoves(
    _ parts: [(old: Range<Int>, new: Range<Int>)], _ old: [GrammarToken], _ new: [GrammarToken]
  ) -> [(old: Range<Int>, new: Range<Int>)] {
    var result: [(old: Range<Int>, new: Range<Int>)] = []
    for part in parts {
      guard let last = result.last else {
        result.append(part)
        continue
      }
      let gap = old[last.old.upperBound..<part.old.lowerBound]
      func moves(_ a: ArraySlice<GrammarToken>, _ b: ArraySlice<GrammarToken>) -> Bool {
        let words = Set(a.filter(\.isWord).map(\.lower)).subtracting(GrammarWords.small)
        return !words.isDisjoint(with: b.map(\.lower))
      }
      let pronouns = [old[last.old], new[last.new], old[part.old], new[part.new]]
        .allSatisfy { $0.count == 1 && GrammarWords.person($0.first?.lower ?? "") != nil }
      // A word that only went here and only came there is a move over any distance.
      let isPure = (last.new.isEmpty && part.old.isEmpty) || (last.old.isEmpty && part.new.isEmpty)
      if gap.count <= 6 || isPure, !gap.contains(where: \.endsSentence),
        moves(old[last.old], new[part.new]) || moves(new[last.new], old[part.old])
          || (pronouns && gap.count == 1 && gap.first?.lower == "and")
      {
        result[result.count - 1] = (
          last.old.lowerBound..<part.old.upperBound, last.new.lowerBound..<part.new.upperBound
        )
      } else {
        result.append(part)
      }
    }
    return result
  }

  private static func make(
    _ i: Range<Int>, _ j: Range<Int>, _ source: NSString, _ old: [GrammarToken],
    _ answer: NSString, _ new: [GrammarToken]
  ) -> Self {
    func span(_ tokens: ArraySlice<GrammarToken>) -> NSRange? {
      guard let first = tokens.first, let last = tokens.last else { return nil }
      return NSUnionRange(first.range, last.range)
    }
    /// The space in front of a token. The ends of the text have none that a change may touch.
    func gap(_ index: Int, _ tokens: [GrammarToken], _ text: NSString) -> String {
      guard index > 0, index < tokens.count else { return "" }
      let start = NSMaxRange(tokens[index - 1].range)
      return text.substring(
        with: NSRange(location: start, length: tokens[index].range.location - start))
    }
    let (wrong, right) = (span(old[i]), span(new[j]))
    let end = i.upperBound > 0 ? NSMaxRange(old[i.upperBound - 1].range) : 0
    let next = i.upperBound < old.count ? old[i.upperBound].range.location : end
    let start = i.lowerBound > 0 ? NSMaxRange(old[i.lowerBound - 1].range) : wrong?.location ?? next
    let (front, back) = (gap(i.lowerBound, old, source), gap(i.upperBound, old, source))

    // The answer says where a space belongs, the source says which one, such as a tab.
    var words = right.map(answer.substring(with:)) ?? ""
    if i.count == j.count, i.count > 1 {
      words = zip(i, j).reduce(into: "") { text, pair in
        let (mine, answered) = (gap(pair.0, old, source), gap(pair.1, new, answer))
        if pair.0 > i.lowerBound, !answered.isEmpty { text += mine.isEmpty ? answered : mine }
        text += new[pair.1].text
      }
    }
    var lead = ""
    var trail = ""
    if right == nil {
      let isInside = i.lowerBound > 0 && i.upperBound < old.count
      let answered = gap(j.lowerBound, new, answer)
      if isInside, !answered.isEmpty {
        // A tab holds a table together, one more space holds nothing.
        let known = [front, back, answered].filter { !$0.isEmpty }
        lead = known.first { $0.contains { $0 != " " } } ?? known.first ?? ""
      }
    } else {
      let (before, behind) = (gap(j.lowerBound, new, answer), gap(j.upperBound, new, answer))
      if !before.isEmpty { lead = front.isEmpty ? before : front }
      let isFree = wrong != nil || before.isEmpty
      if !behind.isEmpty { trail = isFree && !back.isEmpty ? back : behind }
      // A word for a word leaves the space in front of a comma to the writer.
      if let a = old[i].first, let b = new[j].first, a.isWord == b.isWord, !front.isEmpty {
        lead = front
      }
      if let a = old[i].last, let b = new[j].last, a.isWord == b.isWord, !back.isEmpty {
        trail = back
      }
    }
    return Self(
      range: NSRange(location: start, length: next - start),
      replacement: lead + words + trail,
      words: wrong ?? NSRange(location: next, length: 0),
      wrong: wrong.map(source.substring(with:)) ?? "", right: words)
  }

  /// Both sides are right English, or the model does not know what it changed.
  func isStyle(in source: String) -> Bool {
    let old = GrammarToken.all(in: wrong)
    let new = GrammarToken.all(in: right)
    func plain(_ tokens: [GrammarToken]) -> [String] {
      tokens.filter { !",;:\"“”‘'’—–-.…".contains($0.text) }
        .flatMap { Self.long($0.plain) }.map(Self.american)
    }
    if plain(old) == plain(new) || old.contains(where: { Self.chat.contains($0.lower) }) {
      return true
    }
    // Two sentences instead of a comma.
    if old.contains(where: { !$0.isWord }), new.contains(where: { !$0.isWord }),
      plain(old).map({ $0.lowercased() }) == plain(new).map({ $0.lowercased() })
    {
      return true
    }
    // A statement is not a question with a typing mistake, unless it is built like one.
    if new.contains(where: { $0.text == "?" }), !old.contains(where: { $0.text == "?" }),
      !asks(in: source)
    {
      let contents = source as NSString
      let end = NSMaxRange(words)
      let rest = contents.substring(from: end).prefix(1)
      if old.contains(where: { ".!".contains($0.text) }) || rest == "." { return true }
    }
    // A name that the model does not know. A capital alone may be the mistake.
    let kept = Set(new.map(\.owner))
    let starts = isSentenceStart(in: source)
    return old.enumerated().contains { index, token in
      guard let first = token.text.first, first.isUppercase, !(starts && index == 0) else {
        return false
      }
      return !kept.contains(token.owner) && token.lower.split(separator: "'").first != "i"
        && !new.contains { GrammarWords.calendar.contains($0.lower) }
    }
  }

  /// Written this way on purpose.
  private static let chat: Set = [
    "wanna", "gonna", "gotta", "gotcha", "dunno", "kinda", "lemme", "gimme", "cuz", "ya", "u", "r",
    "ur", "thx", "pls", "plz", "tmr", "ppl",
  ]

  private func asks(in source: String) -> Bool {
    let lead = GrammarToken.all(in: (source as NSString).substring(to: words.location))
    let start = lead.lastIndex(where: \.endsSentence).map { $0 + 1 } ?? 0
    return GrammarWords.asks(lead[start...].map(\.lower))
  }

  private func isSentenceStart(in source: String) -> Bool {
    let before = (source as NSString).substring(to: words.location)
    return before.trimmingCharacters(in: .whitespaces).last.map { ".!?\n:".contains($0) } ?? true
  }

  /// "it's" and "it is" are the same to a reader.
  static func long(_ word: String) -> [String] {
    let lower = word.lowercased()
    let whole = ["won't": "will not", "can't": "can not", "cannot": "can not", "let's": "let us"]
    if let known = whole[lower] { return known.split(separator: " ").map(String.init) }
    for (short, long) in [
      ("n't", "not"), ("'re", "are"), ("'ve", "have"), ("'ll", "will"), ("'m", "am"),
    ] where lower.hasSuffix(short) {
      return [String(word.dropLast(short.count)), long]
    }
    // Also a possessive, but then the other side has no "is" to match it.
    if lower.hasSuffix("'s"),
      ["it's", "he's", "she's", "that's", "there's", "what's", "where's"]
        .contains(lower)
    {
      return [String(word.dropLast(2)), "is"]
    }
    return [word]
  }

  /// One spelling for the pairs that British and American English write differently.
  private static func american(_ word: String) -> String {
    let same = [
      "grey": "gray", "programme": "program", "programmes": "programs", "defence": "defense",
      "licence": "license", "practise": "practice", "maths": "math", "mum": "mom",
      "cheque": "check", "tyre": "tire", "ok": "okay", "towards": "toward", "learnt": "learned",
      "burnt": "burned", "dreamt": "dreamed", "spelt": "spelled", "catalogue": "catalog",
      "dialogue": "dialog", "jewellery": "jewelry", "ageing": "aging", "e-mail": "email",
    ]
    if let known = same[word.lowercased()] { return known }
    var result = word
    for (pattern, plain) in [
      ("(?<=[a-z]{2})our(?=s?$|ed$|ing$|ite|ful|able|hood|ly$)", "or"),
      ("(?<=[a-z]{3})is(?=e[ds]?$|ing$|er|ation)", "iz"), ("(?<=[a-z]{2}t)re(?=s?$)", "er"),
      ("(?<=trave|cance|labe|mode|leve|signa|fue|counse|marve)ll(?=ed$|ing$|er)", "l"),
    ] {
      result = result.replacingOccurrences(of: pattern, with: plain, options: .regularExpression)
    }
    return result
  }
}
