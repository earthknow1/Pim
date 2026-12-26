import Foundation
import NaturalLanguage
import Observation
import TypingAssistantCore

/// A single spelling is kept in either language. A pair works in both directions.
struct GlossaryEntry: Hashable {
  let term: String
  let translation: String

  init(_ term: String, _ translation: String = "") {
    self.term = term.trimmingCharacters(in: .whitespaces)
    self.translation = translation.trimmingCharacters(in: .whitespaces)
  }

  var spellings: [String] { translation.isEmpty ? [term] : [term, translation] }

  var isValid: Bool {
    guard
      spellings.allSatisfy({ word in
        word.utf16.count <= 80 && word.contains(where: \.isLetter)
          && word.first.map { $0.isLetter || $0.isNumber } == true
          && word.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || " .-’'&+#_".unicodeScalars.contains($0)
          }
          && TranslationRules.protectedFragments(in: word).keys.allSatisfy {
            translation.isEmpty && $0.allSatisfy(\.isNumber)
          }
      })
    else { return false }
    if translation.isEmpty { return true }
    return (Self.english(term) && Self.thai(translation))
      || (Self.thai(term) && Self.english(translation))
  }

  private static func english(_ word: String) -> Bool {
    word.allSatisfy { $0.isASCII && $0.isLetter || " -'’".contains($0) }
  }

  private static func thai(_ word: String) -> Bool {
    word.unicodeScalars.allSatisfy {
      (0x0E01...0x0E4E).contains($0.value) || " -".unicodeScalars.contains($0)
    }
  }

  func spelling(for target: TranslationLanguage) -> String {
    if translation.isEmpty { return term }
    return Self.english(term) == (target == .english) ? term : translation
  }
}

@MainActor @Observable final class PersonalGlossary {
  private static let key = "personalGlossary"
  static let shared = PersonalGlossary(defaults: .standard)
  static var count: Int { shared.entries.count }

  private let defaults: UserDefaults?
  private(set) var entries: [GlossaryEntry]

  init(defaults: UserDefaults? = nil) {
    self.defaults = defaults
    let saved = defaults?.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    entries = saved.map { GlossaryEntry($0.key, $0.value) }.sorted { $0.term < $1.term }
  }

  func overlaps(_ entry: GlossaryEntry) -> Bool {
    let words = Set(entry.spellings)
    return entries.contains { !words.isDisjoint(with: $0.spellings) }
  }

  func add(_ entry: GlossaryEntry) {
    guard entry.isValid, !overlaps(entry) else { return }
    entries.append(entry)
    save()
  }

  func remove(_ entry: GlossaryEntry) {
    entries.removeAll { $0 == entry }
    save()
  }

  private func save() {
    defaults?.set(
      Dictionary(
        entries.map { ($0.term, $0.translation) }, uniquingKeysWith: { first, _ in first }),
      forKey: Self.key)
  }

  static func translate(
    _ text: String, target: TranslationLanguage, screenshot: Bool = false,
    perform: @MainActor (String) async throws -> String
  ) async throws -> String {
    guard !shared.entries.isEmpty else { return try await perform(text) }
    return try await translate(
      text, target: target, entries: shared.entries, screenshot: screenshot, perform: perform)
  }

  static func keepsAllProse(in text: String) throws -> Bool {
    let names = shared.entries.filter { $0.translation.isEmpty }
    guard !names.isEmpty else { return false }
    let matches = ranges(in: text, words: try spellings(names, target: nil))
    guard !matches.isEmpty else { return false }
    let remainder = NSMutableString(string: text)
    for (range, _) in matches.reversed() {
      remainder.replaceCharacters(in: NSRange(range, in: text), with: " ")
    }
    return !TranslationRules.hasProse(remainder as String)
  }

  // The second pass may reorder a sentence, but must keep the spelling chosen in the first pass.
  static func validateRewrite(
    source: String, output: String, entries: [GlossaryEntry] = shared.entries
  ) throws {
    try validateJoined(source: source, output: output, target: nil, entries: entries)
  }

  // Context-window retries can divide a multi-word term between two otherwise valid passages.
  static func validateJoined(
    source: String, output: String, target: TranslationLanguage?,
    entries: [GlossaryEntry] = shared.entries, screenshot: Bool = false
  ) throws {
    let words = try spellings(entries, target: target)
    let matches = words.isEmpty ? [] : ranges(in: source, words: words)
    guard !matches.isEmpty else {
      if let target {
        try TranslationRules.validateTranslation(source: source, output: output, expected: target)
      }
      return
    }
    var identifiers = Set<Int>()
    if screenshot, let target {
      identifiers = try GlossaryProjection.identifierCells(
        source: source, output: output, target: target)
    }
    try validate(
      source: source, output: output, target: target, matches: matches, words: words,
      identifiers: identifiers)
  }

  private nonisolated static func validate(
    source: String, output: String, target: TranslationLanguage?,
    matches: [(Range<String.Index>, String)], words: [String: String], identifiers: Set<Int> = []
  ) throws {
    let original = GlossaryProjection(source, matches: matches)
    let kept =
      target != nil && source.contains(where: \.isNewline) ? original.standaloneTerms() : [:]
    let result = try GlossaryTermMatcher(text: output, words: words, allowNumbers: target != nil)
      .verifiedProjection(for: matches.map(\.1), keeping: kept)
    guard let target else { return }
    guard Command.acceptsReplacement(output),
      TranslationRules.protectedFragments(in: source)
        == TranslationRules.protectedFragments(in: output)
    else { throw TranslationFailure.invalidResult }
    let input = original.prose(excluding: identifiers)
    let answer = result.prose(excluding: identifiers)
    try TranslationRules.validateTranslation(source: input, output: answer, expected: target)
    try rejectUntranslatedProse(source: input, output: answer, target: target)
  }

  private nonisolated static func rejectUntranslatedProse(
    source: String, output: String, target: TranslationLanguage
  ) throws {
    guard TranslationRules.hasProse(source) else {
      if TranslationRules.hasProse(output) { throw TranslationFailure.invalidResult }
      return
    }
    guard
      let sourceLanguage = TranslationRules.sourceLanguage(for: source),
      let outputLanguage = TranslationRules.sourceLanguage(for: output),
      sourceLanguage == outputLanguage, outputLanguage != target
    else { return }
    if target == .thai || target == .english {
      let words = target == .thai ? /[\p{Thai}&&\p{L}]+/ : /\p{Latin}+/
      let previous = Set(source.lowercased().matches(of: words).map(\.output))
      if output.lowercased().matches(of: words).contains(where: { !previous.contains($0.output) }) {
        return
      }
    }
    throw TranslationFailure.invalidResult
  }

  private nonisolated static func spellings(
    _ entries: [GlossaryEntry], target: TranslationLanguage?
  )
    throws -> [String: String]
  {
    var words: [String: String] = [:]
    for entry in entries {
      guard entry.isValid else { throw CommandStatus.translationMismatch }
      for word in entry.spellings {
        let replacement = target.map(entry.spelling(for:)) ?? word
        guard words.updateValue(replacement, forKey: word) == nil
        else { throw CommandStatus.translationMismatch }
      }
    }
    return words
  }

  // Take one snapshot per passage. Tokenization and validation run off the UI actor.
  nonisolated static func translate(
    _ text: String, target: TranslationLanguage, entries: [GlossaryEntry], screenshot: Bool = false,
    perform: @MainActor (String) async throws -> String
  ) async throws -> String {
    try Task.checkCancellation()
    guard !entries.isEmpty else { return try await perform(text) }
    let words = try spellings(entries, target: target)
    let matches = ranges(in: text, words: words)
    guard !matches.isEmpty else { return try await perform(text) }
    // A user's own marker or an unmatched backtick must never be interpreted as a term.
    let prefix = "PGTERM"
    guard !letters(in: text).contains(prefix) else { throw CommandStatus.translationMismatch }
    var replacements: [String: String] = [:]
    var masked = ""
    var start = text.startIndex
    for (range, replacement) in matches {
      let marker = "`\(prefix)\(replacements.count)`"
      masked += text[start..<range.lowerBound] + marker
      replacements[marker] = replacement
      start = range.upperBound
    }
    masked += text[start...]
    guard Command.translation.acceptsSourceLength(masked) else {
      throw CommandStatus.modelInputTooLong
    }
    try Task.checkCancellation()
    let output = TranslationRules.hasProse(masked) ? try await perform(masked) : masked
    try Task.checkCancellation()
    guard Command.acceptsReplacement(output),
      TranslationRules.protectedFragments(in: masked)
        == TranslationRules.protectedFragments(in: output)
    else { throw CommandStatus.translationMismatch }
    let result = NSMutableString(string: output)
    for range in TranslationRules.protectedRanges(in: output).reversed() {
      if let spelling = replacements.removeValue(forKey: result.substring(with: range)) {
        result.replaceCharacters(in: range, with: spelling)
      }
    }
    let restored = result as String
    guard replacements.isEmpty, !letters(in: restored).contains(prefix),
      text.count(where: { $0 == "`" }) == restored.count(where: { $0 == "`" })
    else { throw CommandStatus.translationMismatch }
    do {
      let identifiers =
        screenshot
        ? try await GlossaryProjection.identifierCells(
          source: text, output: restored, target: target)
        : []
      try validate(
        source: text, output: restored, target: target, matches: matches, words: words,
        identifiers: identifiers)
    } catch TranslationFailure.invalidResult {
      throw CommandStatus.translationMismatch
    }
    try Task.checkCancellation()
    return restored
  }

  private nonisolated static func letters(in text: String) -> String {
    text.filter(\.isLetter).uppercased()
  }

  private nonisolated static func ranges(in text: String, words: [String: String])
    -> [(Range<String.Index>, String)]
  {
    let matcher = GlossaryTermMatcher(text: text, words: words)
    return matcher.greedyRanges().compactMap { match in
      words[match.1].map { (match.0, $0) }
    }
  }
}

private struct GlossaryProjection {
  private(set) var text = ""
  private var termsByLine = [Int: [String]]()

  init(_ input: String, matches: [(Range<String.Index>, String)]) {
    var cursor = input.startIndex
    var line = 0
    for (range, spelling) in matches {
      let prefix = input[cursor..<range.lowerBound]
      line += prefix.count(where: \.isNewline)
      termsByLine[line, default: []].append(spelling)
      text += prefix + "_"
      cursor = range.upperBound
    }
    text += input[cursor...]
  }

  private static func separator(_ character: Character) -> Bool {
    character == "\n" || character == "\t"
  }

  // Only whole cells kept in their original positions can be excluded from language detection.
  @MainActor static func identifierCells(
    source: String, output: String, target: TranslationLanguage
  ) throws -> Set<Int> {
    let layout = ScreenshotTranslation(source) != nil
    guard layout || (source.contains("\n") && !source.contains("\t") && !source.contains("```"))
    else { return [] }
    let inputs = source.split(omittingEmptySubsequences: false, whereSeparator: separator)
    var cells = Set<Int>()
    for (index, input) in inputs.enumerated() {
      var content = String(input)
      if !layout {
        guard let marker = AdaptiveAIRequest.listMarker(content) else { continue }
        content.removeFirst(marker.count)
      }
      if ScreenshotTranslation.isIdentifier(content, target: target) { cells.insert(index) }
    }
    guard layout || !cells.isEmpty else { return [] }
    guard source.filter(separator) == output.filter(separator) else {
      throw TranslationFailure.invalidResult
    }
    let results = output.split(omittingEmptySubsequences: false, whereSeparator: separator)
    for index in cells where inputs[index] != results[index] {
      throw TranslationFailure.invalidResult
    }
    return cells
  }

  func prose(excluding cells: Set<Int>) -> String {
    guard !cells.isEmpty else { return text }
    // An all-identifier layout still needs a nonempty answer for translation validation.
    var index = 0
    var result = cells.contains(index) ? "_" : ""
    for character in text {
      if Self.separator(character) {
        result.append(character)
        index += 1
        if cells.contains(index) { result.append("_") }
      } else if !cells.contains(index) {
        result.append(character)
      }
    }
    return result
  }

  func standaloneLines() -> Set<Int> {
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    return Set(termsByLine.keys.filter { !TranslationRules.hasProse(String(lines[$0])) })
  }

  func standaloneTerms() -> [String: Int] {
    var counts = [String: Int]()
    for line in standaloneLines() {
      for term in termsByLine[line, default: []] { counts[term, default: 0] += 1 }
    }
    return counts
  }

  // A kept-only line may move, but its terms cannot be absorbed into prose.
  func keeps(_ required: [String: Int]) -> Bool {
    guard !required.isEmpty else { return true }
    let received = standaloneTerms()
    return required.allSatisfy { received[$0.key, default: 0] >= $0.value }
  }
}

private struct GlossaryTermMatcher {
  let text: String
  let words: [String: String]
  let lengthsByInitial: [Character: [Int]]
  let blocked: IndexSet
  let boundaries: Set<String.Index>
  private var numberEnds = [String.Index: String.Index]()

  init(text: String, words: [String: String], allowNumbers: Bool = false) {
    self.text = text
    self.words = words
    var lengths: [Character: Set<Int>] = [:]
    for word in words.keys {
      if let first = word.first { lengths[first, default: []].insert(word.count) }
    }
    lengthsByInitial = lengths.mapValues { $0.sorted() }
    var blocked = IndexSet()
    let input = text as NSString
    for range in TranslationRules.protectedRanges(in: text) {
      // A name such as "Pim V4" can contain digits. Check their exact counts again after restoration.
      if !input.substring(with: range).allSatisfy(\.isNumber) {
        blocked.insert(integersIn: range.location..<NSMaxRange(range))
      } else if allowNumbers, let literal = Range(range, in: text) {
        numberEnds[literal.lowerBound] = literal.upperBound
      }
    }
    self.blocked = blocked
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = text
    tokenizer.setLanguage(.thai)
    let tokens = tokenizer.tokens(for: text.startIndex..<text.endIndex)
    boundaries = Set(tokens.flatMap { [$0.lowerBound, $0.upperBound] })
  }

  // NLTokenizer can omit an English name at the start of mixed Thai text.
  // Only rely on its word breaks inside continuous Thai prose.
  private func thai(_ character: Character) -> Bool {
    character.unicodeScalars.first.map { (0x0E01...0x0E4E).contains($0.value) } == true
  }

  private func boundary(_ index: String.Index) -> Bool {
    guard index > text.startIndex, index < text.endIndex else { return true }
    let left = text[text.index(before: index)]
    let right = text[index]
    if right == "_" { return false }
    if left == "_" { return !right.isLetter && !right.isNumber }
    guard (left.isNumber || left.isLetter) && (right.isNumber || right.isLetter) else {
      return true
    }
    return thai(left) != thai(right) || (thai(left) && boundaries.contains(index))
  }

  private func ends(at index: String.Index) -> Bool {
    guard index > text.startIndex, index < text.endIndex,
      text[text.index(before: index)] == "_"
    else { return boundary(index) }
    let right = text[index]
    if right == "_" || right.isNumber { return false }
    return !right.isLetter || thai(right)
  }

  func matches(at start: String.Index) -> [(Range<String.Index>, String)] {
    guard let lengths = lengthsByInitial[text[start]], boundary(start) else { return [] }
    var matches: [(Range<String.Index>, String)] = []
    // Probe once per distinct Character count, walking the text forward only once.
    var end = start
    var previous = 0
    for length in lengths {
      guard text.formIndex(&end, offsetBy: length - previous, limitedBy: text.endIndex) else {
        break
      }
      previous = length
      guard ends(at: end),
        let index = words.index(forKey: String(text[start..<end])),
        !blocked.intersects(integersIn: start.utf16Offset(in: text)..<end.utf16Offset(in: text))
      else { continue }
      matches.append((start..<end, words[index].key))
    }
    // Both greedy matching and the fallback need the longest valid spelling first.
    return matches.reversed()
  }

  func greedyRanges() -> [(Range<String.Index>, String)] {
    var matches: [(Range<String.Index>, String)] = []
    var cursor = text.startIndex
    for start in text.indices where start >= cursor {
      for match in self.matches(at: start) {
        matches.append(match)
        cursor = match.0.upperBound
        break
      }
    }
    return matches
  }

  private struct Choice {
    let range: Range<String.Index>
    let spelling: String?
    let longestEnd: String.Index
    let next: String.Index
  }

  func verifiedProjection(for expected: [String], keeping kept: [String: Int]) throws
    -> GlossaryProjection
  {
    let required = expected.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
    let direct = greedyRanges()
    let projection = GlossaryProjection(text, matches: direct)
    if direct.count == expected.count,
      direct.reduce(into: [String: Int](), { $0[$1.1, default: 0] += 1 }) == required,
      projection.keeps(kept)
    {
      return projection
    }

    var available = [String: Int]()
    var starts = [(range: Range<String.Index>, standalone: Bool)]()
    var candidates = [(Range<String.Index>, String)]()
    let standalone = kept.isEmpty ? [] : projection.standaloneLines()
    var line = 0
    for start in text.indices {
      if text[start].isNewline { line += 1 }
      let options = matches(at: start)
      guard let longest = options.first?.0 else { continue }
      starts.append((longest, standalone.contains(line)))
      for option in options.reversed() where required[option.1] != nil {
        available[option.1, default: 0] += 1
        candidates.append(option)
      }
    }

    guard required.allSatisfy({ available[$0.key, default: 0] >= $0.value }) else {
      throw CommandStatus.translationMismatch
    }

    var paths = [String.Index: [Choice]]()
    var nextRequired = text.endIndex
    let candidateCount = candidates.count
    for index in starts.indices.reversed() {
      let (longest, label) = starts[index]
      let start = longest.lowerBound
      // In "4 Sales", a protected 4 can lead to Sales without consuming a glossary spelling.
      if let end = numberEnds[start], index + 1 < starts.count {
        let next = starts[index + 1].range.lowerBound
        if end < next, next < longest.upperBound, paths[next] != nil {
          paths[start] = [
            Choice(range: start..<end, spelling: nil, longestEnd: longest.upperBound, next: next)
          ]
        }
      }
      while let (range, spelling) = candidates.last, range.lowerBound == start {
        candidates.removeLast()
        // If every occurrence of a spelling is needed, no other choice may cover it.
        let mandatory = available[spelling] == required[spelling]
        if range.upperBound > nextRequired {
          if mandatory { throw CommandStatus.translationMismatch }
          continue
        }
        // As in source matching, only starts inside the selected spelling are shadowed.
        var following = index + 1
        while following < starts.count && starts[following].range.lowerBound < range.upperBound {
          following += 1
        }
        let next = following == starts.count ? text.endIndex : starts[following].range.lowerBound
        guard next == text.endIndex || paths[next] != nil else { continue }
        let choice = Choice(
          range: range, spelling: spelling, longestEnd: longest.upperBound, next: next)
        if mandatory {
          paths[start] = [choice]
          nextRequired = start
        } else {
          paths[start, default: []].append(choice)
        }
      }
      // Prefer the likely line assignment, then verify the actual projection before accepting.
      if !kept.isEmpty {
        func preferred(_ choice: Choice) -> Bool {
          guard let spelling = choice.spelling else { return false }
          let minimum = kept[spelling, default: 0]
          return label ? minimum > 0 : minimum < required[spelling, default: 0]
        }
        paths[start]?.sort { preferred($0) && !preferred($1) }
      }
    }
    guard let first = starts.first else { throw CommandStatus.translationMismatch }
    return try select(
      paths, from: first.range.lowerBound, counts: required, keeping: kept,
      budget: candidateCount + 16_384)
  }

  // Leave whole numbers visible to both literal-count checks. A number cannot hide a saved start.
  private func coversCompound(_ choice: Choice, through limit: String.Index) -> Bool {
    var end = choice.range.upperBound
    while end < limit {
      guard text[end] == " " else { return false }
      let start = text.index(after: end)
      if start == choice.next { return true }
      guard let next = numberEnds[start], next <= choice.next, next <= limit else { return false }
      end = next
    }
    return true
  }

  private func select(
    _ paths: [String.Index: [Choice]], from start: String.Index, counts: [String: Int],
    keeping kept: [String: Int], budget: Int
  ) throws -> GlossaryProjection {
    var cursor = start
    var remaining = counts
    var attempts = 0
    var termsLeft = counts.values.reduce(0, +)
    var selected = [(choice: Choice, index: Int, through: String.Index)]()
    var index = 0
    var rejectedLines = false
    while true {
      if cursor == text.endIndex && termsLeft == 0 {
        let result = GlossaryProjection(
          text,
          matches: selected.compactMap { step in
            step.choice.spelling.map { (step.choice.range, $0) }
          })
        if result.keeps(kept) { return result }
        // Charge repeated whole-answer checks against the same bounded retry allowance.
        if rejectedLines { attempts += text.utf16.count }
        rejectedLines = true
      }
      guard let options = paths[cursor], index < options.count else {
        guard let last = selected.popLast() else {
          if rejectedLines { throw TranslationFailure.invalidResult }
          throw CommandStatus.translationMismatch
        }
        if let spelling = last.choice.spelling {
          remaining[spelling, default: 0] += 1
          termsLeft += 1
        }
        cursor = last.choice.range.lowerBound
        index = last.index + 1
        continue
      }
      guard attempts < budget else { throw CommandStatus.translationMismatch }
      attempts += 1
      let choice = options[index]
      if let spelling = choice.spelling, remaining[spelling, default: 0] == 0 {
        index += 1
        continue
      }
      let limit = selected.last?.through ?? cursor
      // Only a selected spelling can shadow another compound, never a literal prefix.
      let nested = cursor < limit && choice.spelling != nil && selected.last?.choice.spelling != nil
      let through = nested ? limit : max(limit, choice.longestEnd)
      if !coversCompound(choice, through: through) {
        index += 1
        continue
      }
      if let spelling = choice.spelling {
        remaining[spelling, default: 0] -= 1
        termsLeft -= 1
      }
      selected.append((choice, index, through))
      cursor = choice.next
      index = 0
    }
  }
}
