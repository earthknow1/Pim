import Foundation
import JavaScriptCore

/// Exceptions are whole tokens. A longer keyboard run such as "dfx6j," is still eligible.
public struct LayoutExceptions: Sendable {
  public static let standard: Set<String> = [
    "cat", "cd", "cp", "df", "du", "git", "go", "id", "iv", "ls", "mv", "npm",
    "od", "ps", "pwd", "rg", "rm", "sh", "ssh", "vi", "wc",
  ]

  public let words: Set<String>
  private let punctuatedWords: [String: [String]]
  private let compounds: Set<Compound>

  private struct Compound: Hashable {
    let separators: Int
    let startsWithSeparator: Bool
    let endsWithSeparator: Bool
  }

  // Display punctuation separates words. ASCII punctuation can be part of a physical key sequence.
  private static let keyboardPunctuation = CharacterSet.punctuationCharacters.intersection(
    CharacterSet(charactersIn: "\u{0}"..."\u{7F}"))

  package static func normalized(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  public init(words: Set<String> = Self.standard) {
    // Lowercase ASCII letters and digits need neither normalization nor separator indexes.
    if words.allSatisfy({ word in
      !word.isEmpty && word.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) }
    }) {
      self.words = words
      punctuatedWords = [:]
      compounds = []
      return
    }

    self.words = Set(words.map(Self.normalized).filter { !$0.isEmpty })
    var punctuated: [String: [String]] = [:]
    var compounds = Set<Compound>()
    for word in self.words {
      let parts = Self.wordParts(in: word)
      if parts.count > 1 {
        compounds.insert(
          Compound(
            separators: parts.count - 1, startsWithSeparator: parts[0].isEmpty,
            endsWithSeparator: parts[parts.count - 1].isEmpty))
      }
      let core = word.trimmingCharacters(in: Self.keyboardPunctuation)
      if core != word { punctuated[core, default: []].append(word) }
    }
    punctuatedWords = punctuated
    self.compounds = compounds
  }

  private static let openingPunctuation: [Character: Character] = [
    "(": ")", "[": "]", "{": "}", "“": "”", "‘": "’", "«": "»", "‹": "›",
    "「": "」", "『": "』", "【": "】", "《": "》", "〈": "〉", "（": "）", "［": "］", "｛": "｝",
    "\"": "\"", "'": "'",
  ]
  private static let terminalPunctuation: Set<Character> = [".", ",", "!", "?", ":", ";", "…"]
  private static let pathPrefixes = [
    "-", "/", "./", "../", "~/", "\"/", "'/", "\"./", "\"../", "\"~/", "'./", "'../", "'~/",
  ]

  private static func matchesLiteral(_ token: String, _ word: String, canClose: Bool) -> Bool {
    // Match Set<String> equality without using normalized offsets in the original text.
    let token = token.decomposedStringWithCanonicalMapping
    let word = word.decomposedStringWithCanonicalMapping
    var search = token.startIndex
    while search < token.endIndex,
      let range = token.range(of: word, options: .literal, range: search..<token.endIndex)
    {
      if outerPunctuation(
        token[..<range.lowerBound], token[range.upperBound...], word: word, canClose: canClose)
      {
        return true
      }
      // A leading Thai mark can share the opening wrapper's grapheme.
      search = token.unicodeScalars.index(after: range.lowerBound)
    }
    return false
  }

  private static func outerPunctuation(
    _ prefix: Substring, _ suffix: Substring, word: String, canClose: Bool
  ) -> Bool {
    // A wrapper can span several words. For punctuation alone, keep requiring a complete pair.
    let canSpanWords = word.unicodeScalars.contains { !keyboardPunctuation.contains($0) }
    var closing: [Character] = []
    for character in prefix {
      guard let expected = openingPunctuation[character] else { return false }
      closing.append(expected)
    }
    for character in suffix {
      if character == closing.last {
        closing.removeLast()
      } else if !terminalPunctuation.contains(character) {
        guard canSpanWords, canClose, closing.isEmpty, openingPunctuation.values.contains(character)
        else {
          return false
        }
      }
    }
    return canSpanWords || closing.isEmpty
  }

  private func matches(_ token: String, canClose: Bool) -> Bool {
    if words.contains(token) { return true }
    let core = token.trimmingCharacters(in: Self.keyboardPunctuation)
    if words.contains(core), let range = token.range(of: core, options: .literal),
      !token[..<range.lowerBound].contains(where: { ")]}".contains($0) }),
      !token[range.upperBound...].contains(where: { "([{".contains($0) })
    {
      return true
    }
    return punctuatedWords[core]?.contains { Self.matchesLiteral(token, $0, canClose: canClose) }
      == true
  }

  private static let editorBoundaries = CharacterSet(charactersIn: "\u{200B}\u{FFFC}\u{FEFF}")
  private static let tokens = try! NSRegularExpression(pattern: #"\S+"#)
  // A path can join quoted components and escaped spaces. An unfinished quote ends at the line.
  private static let pathArgument = try! NSRegularExpression(
    pattern:
      #"(?:--?[\w-]+=)?(?=["']?(?:\.\./|\./|/|~/))(?:"(?:\\[^\v]|[^"\\\v])*"|'[^'\v]*'|\\[^\v]|[^\s"'\\]|["'](?=\S)[^\v]*)+"#
  )
  // Only the fixed phrase admits Thai letters and marks next to its Latin spelling.
  private static let literals = try! NSRegularExpression(
    pattern:
      #"(?i)\x60{3}[\s\S]*?\x60{3}|\x60[^\x60\n]*\x60|(?<!\S)(?:[+-]?\d[\d.,:/+-]*%?[.,!?:;]?|[a-z]+[-_]\d+[a-z0-9_-]*|[$@#][a-z_][\w-]*|https?://\S+)(?=\s|$)|(?:\b|(?<=[\u0E01-\u0E4E]))_*kung[\p{Zs}\t]+fu_*(?:\b|(?=[\u0E01-\u0E4E]))"#
  )
  private static let keyPress = try! NSRegularExpression(
    pattern:
      #"(?i)df[\p{Zs}\t]+(?:enter|return|space|tab|escape|esc|shift|ctrl|cmd|delete|backspace|ปุ่ม)"#
  )

  private static func isEmoji(_ character: Character) -> Bool {
    character.unicodeScalars.contains {
      (!$0.isASCII && $0.properties.isEmoji) || $0.value == 0xFE0F
    }
  }

  private static func isDisplayPunctuation(_ character: Character) -> Bool {
    guard let first = character.unicodeScalars.first else { return false }
    return !first.isASCII && CharacterSet.punctuationCharacters.contains(first)
  }

  private static func isWordSeparator(_ character: Character) -> Bool {
    isEmoji(character) || isDisplayPunctuation(character)
      || character.unicodeScalars.contains(where: editorBoundaries.contains)
  }

  private static func wordParts(in token: String) -> [Substring] {
    var parts: [Substring] = []
    var start = token.startIndex
    for index in token.indices where isWordSeparator(token[index]) {
      parts.append(token[start..<index])
      let end = token.index(after: index)
      // A Thai key can share the separator's grapheme. Keep emoji sequences intact up to that key.
      start =
        token.unicodeScalars[index..<end].dropFirst().firstIndex {
          (0x0E00...0x0E7F).contains($0.value)
        } ?? end
    }
    parts.append(token[start...])
    return parts
  }

  private static func hasKeyBoundary(in text: String, after range: NSRange) -> Bool {
    guard let end = Range(range, in: text)?.upperBound else { return false }
    for next in text[end...] {
      if next.isWhitespace || isWordSeparator(next) { return true }
      if !terminalPunctuation.contains(next) && !openingPunctuation.values.contains(next) {
        return false
      }
    }
    return true
  }

  // Only pair ASCII delimiters at word edges. An unpaired ] or ' can be a Thai key.
  private static let wrapperEdges = try! NSRegularExpression(
    pattern: #"(?<!\S)([({\["'])(?=\S)|([)}\]"'])[.,!?:;]*(?!\S)|\v"#)
  private typealias Wrapper = (open: Int, close: Int)

  private static func wrappers(in source: String, range: NSRange) -> [Int: Wrapper] {
    let string = source as NSString
    var pending: [Character: Int] = [:]
    var pairs: [Int: Wrapper] = [:]
    for edge in wrapperEdges.matches(in: source, range: range) {
      if edge.range(at: 1).location != NSNotFound {
        let open = string.substring(with: edge.range(at: 1))
        if let close = openingPunctuation[Character(open)] { pending[close] = edge.range.location }
      } else if edge.range(at: 2).location != NSNotFound {
        let close = string.substring(with: edge.range(at: 2))
        if let open = pending.removeValue(forKey: Character(close)) {
          pairs[NSMaxRange(edge.range)] = (open, edge.range.location)
        }
      } else {
        pending.removeAll()
      }
    }
    return pairs
  }

  struct Protection {
    // Editor boundaries become line breaks without shifting UTF-16 offsets.
    let tokenText: String
    var ranges: IndexSet
    var punctuation = IndexSet()

    // Both detectors can include a quote in a longer physical-key reading.
    func preservingPunctuation(_ converted: String, original: String, range: NSRange) -> String? {
      let units = range.location..<NSMaxRange(range)
      guard punctuation.intersects(integersIn: units) else { return converted }
      guard converted.utf16.count == range.length else { return nil }
      let result = NSMutableString(string: converted)
      for position in punctuation.intersection(IndexSet(integersIn: units)) {
        let local = NSRange(location: position - range.location, length: 1)
        result.replaceCharacters(in: local, with: (original as NSString).substring(with: local))
      }
      return result as String
    }
  }

  // Saved separators may touch the next word. Match only the shapes present in the user's list.
  private func protectedSpellings(in source: String, range: NSRange, wrappers: [Int: Wrapper])
    -> IndexSet
  {
    var protected = IndexSet()
    guard !compounds.isEmpty else { return protected }
    let string = source as NSString
    for match in Self.tokens.matches(in: source, range: range) {
      let token = string.substring(with: match.range)
      let parts = Self.wordParts(in: token)
      for compound in compounds where compound.separators < parts.count {
        for (first, last) in zip(parts, parts.dropFirst(compound.separators)) {
          let start = compound.startsWithSeparator ? first.endIndex : first.startIndex
          let end = compound.endsWithSeparator ? last.startIndex : last.endIndex
          let canClose = end == token.endIndex && wrappers[NSMaxRange(match.range)] != nil
          guard matches(token[start..<end].lowercased(), canClose: canClose) else { continue }
          let span = NSRange(start..<end, in: token)
          let offset = match.range.location + span.location
          protected.insert(integersIn: offset..<(offset + span.length))
        }
      }
    }
    return protected
  }

  func protectedRanges(in source: String) -> IndexSet {
    protection(in: source).ranges
  }

  func protection(in source: String) -> Protection {
    let all = NSRange(location: 0, length: source.utf16.count)
    let text = source.components(separatedBy: Self.editorBoundaries).joined(separator: "\n")
    let string = text as NSString
    let wrappers = Self.wrappers(in: source, range: all)
    var protected = protectedSpellings(in: source, range: all, wrappers: wrappers)
    var wrappedSpellings = protected
    var punctuation = IndexSet()
    for match in Self.literals.matches(in: text, range: all) {
      protected.insert(integersIn: match.range.location..<NSMaxRange(match.range))
    }

    // Bridge the selection to Foundation only once for key names, and only if we encounter df.
    lazy var keyPressStarts: Set<Int> = {
      var starts = Set<Int>()
      Self.keyPress.enumerateMatches(in: text, range: all) { match, _, _ in
        if let match, Self.hasKeyBoundary(in: text, after: match.range) {
          starts.insert(match.range.location)
        }
      }
      return starts
    }()

    func protectWord(_ word: String, in range: NSRange) -> Bool {
      guard matches(word, canClose: wrappers[NSMaxRange(range)] != nil) else { return false }
      if word.hasSuffix("df"), word.dropLast(2).allSatisfy({ Self.openingPunctuation[$0] != nil }),
        word == "df" || !words.contains(word)
      {
        let start = NSMaxRange(range) - 2
        if keyPressStarts.contains(start) {
          punctuation.insert(integersIn: range.location..<start)
          return false
        }
      }
      let span = range.location..<NSMaxRange(range)
      protected.insert(integersIn: span)
      // A plain exception like df does not prove that a distant quote is punctuation.
      // Only extend wrapper protection when matching a saved spelling needed its punctuation.
      if !wrappers.isEmpty, !words.contains(word),
        !words.contains(word.trimmingCharacters(in: Self.keyboardPunctuation))
      {
        wrappedSpellings.insert(integersIn: span)
      }
      return true
    }

    var command = false
    var end = 0
    for match in Self.tokens.matches(in: text, range: all) {
      let range = match.range
      if range.location < end {
        if NSMaxRange(range) > end {
          protected.insert(integersIn: end..<NSMaxRange(range))
          end = NSMaxRange(range)
        }
        continue
      }
      let token = string.substring(with: range)
      if command, Self.pathPrefixes.contains(where: token.hasPrefix),
        string.rangeOfCharacter(
          from: .newlines, range: NSRange(location: end, length: range.location - end)
        ).location == NSNotFound
      {
        let following = NSRange(location: range.location, length: string.length - range.location)
        let path = Self.pathArgument.firstMatch(in: text, options: .anchored, range: following)
        end = max(NSMaxRange(range), NSMaxRange(path?.range ?? range))
        protected.insert(integersIn: range.location..<end)
        continue
      }

      end = NSMaxRange(range)
      command = protectWord(token.lowercased(), in: range)
      guard !command, !token.utf8.allSatisfy({ $0 < 128 }) else { continue }
      let parts = Self.wordParts(in: token)
      guard parts.count > 1 else { continue }
      for word in parts where !word.isEmpty {
        var span = NSRange(word.startIndex..<word.endIndex, in: token)
        span.location += range.location
        command = protectWord(word.lowercased(), in: span)
      }
    }
    for pair in wrappers.values
    where wrappedSpellings.contains(pair.open) || wrappedSpellings.contains(pair.close) {
      punctuation.insert(pair.open)
      punctuation.insert(pair.close)
    }
    return Protection(tokenText: text, ranges: protected, punctuation: punctuation)
  }
}

/// The offline classifier only nominates UTF-16 ranges. The Mac's installed keymap
/// and the existing verified write path retain control of the actual replacement.
private actor SmartFixModel {
  struct Span: Sendable {
    let range: NSRange
    let original: String
    let candidate: String
    let layout: KeyboardLayout
  }

  static let wrapperPairs: [(UInt16, UInt16)] = [
    // [ ] ( ) { } " " ' ' “ ” ‘ ’
    (0x5B, 0x5D), (0x28, 0x29), (0x7B, 0x7D), (0x22, 0x22), (0x27, 0x27),
    (0x201C, 0x201D), (0x2018, 0x2019),
  ]

  /// A key sequence is a Thai repair only when its mapped text is entirely Thai script.
  /// Non-Thai outer wrappers and trailing sentence punctuation are excluded before checking.
  private static func keyRange(
    in original: String, candidate: String, offset: Int, punctuation: IndexSet
  ) -> NSRange? {
    guard original.utf16.count == candidate.utf16.count else {
      return ThaiText.isThai(candidate)
        ? NSRange(location: 0, length: original.utf16.count) : nil
    }
    let keys = Array(original.utf16)
    let mapped = Array(candidate.utf16)
    var lower = 0
    var upper = keys.count
    // An exception can identify a wrapper whose other edge lies outside this nomination.
    while lower < upper, punctuation.contains(offset + lower) { lower += 1 }
    while lower < upper, punctuation.contains(offset + upper - 1) { upper -= 1 }
    while lower < upper {
      let core = String(decoding: mapped[lower..<upper], as: UTF16.self)
      if ThaiText.isThai(core) { return NSRange(location: lower, length: upper - lower) }
      // ! maps to + on the installed Thai layout.
      if keys[upper - 1] == 0x21, mapped[upper - 1] == 0x2B {
        upper -= 1
        continue
      }
      guard upper - lower >= 2 else { return nil }
      guard Self.wrapperPairs.contains(where: { $0.0 == keys[lower] && $0.1 == keys[upper - 1] })
      else { return nil }
      lower += 1
      upper -= 1
    }
    return nil
  }

  static let shared = SmartFixModel()
  private lazy var score: JSValue? = {
    guard
      let url = LayoutDetection.resourceBundle.url(
        forResource: "langslip", withExtension: "js", subdirectory: "Langslip"),
      let script = try? String(contentsOf: url, encoding: .utf8), let context = JSContext()
    else { return nil }
    context.evaluateScript(script)
    return context.objectForKeyedSubscript("layoutSpans")
  }()

  func spans(in text: String, preserving punctuation: IndexSet) -> [Span] {
    guard !Task.isCancelled, let score else { return [] }
    defer { score.context.exception = nil }
    guard let result = score.call(withArguments: [text])?.toArray() as? [[String: Any]]
    else { return [] }
    var start = 0
    let source = text as NSString
    var spans: [Span] = []
    for item in result {
      guard let from = item["from"] as? Int, let to = item["to"] as? Int,
        from >= start, from < to, to <= source.length,
        var original = item["original"] as? String, var candidate = item["fixed"] as? String,
        let direction = item["dir"] as? String, direction == "en-th" || direction == "th-en"
      else { return [] }
      var range = NSRange(location: from, length: to - from)
      guard source.substring(with: range).utf16.elementsEqual(original.utf16) else { return [] }
      start = to
      if direction == "en-th" {
        guard
          let core = Self.keyRange(
            in: original, candidate: candidate, offset: from, punctuation: punctuation)
        else { continue }
        if core.length != range.length {
          // The unnormalized key map has one UTF-16 unit per ASCII key, including Thai marks.
          original = (original as NSString).substring(with: core)
          candidate = (candidate as NSString).substring(with: core)
          range = NSRange(location: from + core.location, length: core.length)
        }
      }
      spans.append(
        Span(
          range: range, original: original, candidate: candidate,
          layout: direction == "en-th" ? .english : .thai))
    }
    return spans
  }
}

private enum ThaiText {
  static func isThai(_ text: String) -> Bool {
    !text.isEmpty
      && text.unicodeScalars.allSatisfy { InsertionPointText.script(of: $0) == .thai }
  }
}

extension LayoutDetection {
  // One quantity can cross several nominations, including the unit after a bracketed value.
  private static let quantity: NSRegularExpression = {
    let value = #"[+$-]?\.?\d+(?:[.,:/+-]\d+)*"#
    let unit = #"(?:%|p[xt]|em|ft|in|dpi|[mck]?m|[mk]?[gl]|m?s|[kmgt]?b|[kmg]?hz)"#
    // A separated unit must end its own token. In "8 l;ylfu", l starts สวัสดี.
    let unitEnd = #"(?=[.,!?:;\p{Pe}"'_*~]*+(?:[^!-~]|$|\p{Ps}|x\h*[+$.-]?\d))"#
    let suffix = #"(?:\#(unit)|\h+\#(unit)\#(unitEnd))?"#
    let measure = #"\#(value)\#(suffix)"#
    let product = #"\#(measure)(?:\h*[x×]\h*\#(measure))*"#
    let wrapped = SmartFixModel.wrapperPairs.map { left, right in
      let open = NSRegularExpression.escapedPattern(for: String(decoding: [left], as: UTF16.self))
      let close = NSRegularExpression.escapedPattern(for: String(decoding: [right], as: UTF16.self))
      return #"\#(open)\h*\#(product)[.,!?:;]*+\h*\#(close)"#
    }.joined(separator: "|")
    // The unit can sit outside the emphasized value, as in **[8×2]** px.
    let emphasis = #"(?:\*{1,3}|_{1,3}|~~)"#
    let marked = #"\#(emphasis)(?:\#(wrapped)|\#(product))\#(emphasis)"#
    let group = #"(?:\#(wrapped)|\#(marked))\#(suffix)"#
    // An attached x before whitespace completes a multiplier. The next value stands alone.
    let separator = #"(?:\h+[x×]\h*|×\h*|x)"#
    return try! NSRegularExpression(
      pattern: #"""
        (?ix)
        (?: \#(group) | (?<![a-z0-9]) \#(measure) )
        (?: \#(separator) (?: \#(group) | \#(measure) ) )*
        (?: [x×] | \h+[x×]\#(unitEnd) )? (?:(?![a-z0-9])|(?<=[\p{Pe}\p{Pf}"']))
        """#)
  }()

  private static func excludingQuantities(
    _ spans: [SmartFixModel.Span], in text: String
  ) -> [SmartFixModel.Span] {
    let all = NSRange(location: 0, length: text.utf16.count)
    var matches = quantity.matches(in: text, range: all)[...]
    return spans.filter { span in
      guard span.layout == .english else { return true }
      let range = span.range
      while let first = matches.first, NSMaxRange(first.range) <= range.location {
        matches.removeFirst()
      }
      let overlaps = matches.prefix { $0.range.location < NSMaxRange(range) }
      var quantityLetters = 0
      var needsConfirmation = false
      for match in overlaps {
        // A measurement that extends beyond the proposed edit must stay intact.
        let amount = match.range
        guard amount.location >= range.location, NSMaxRange(amount) <= NSMaxRange(range),
          amount.length < range.length
        else { return false }
        let number = (text as NSString).substring(with: amount)
        // Bare digits and the vowel key b also form readings like ,6, (มุม) and 8b; (คิว).
        if number.wholeMatch(of: /[0-9]+/) != nil { continue }
        // A label before a measurement must itself read as Thai. It can lie outside the span.
        if amount.location == overlaps.first?.range.location,
          let label = span.original.prefix(amount.location - range.location)
            .wholeMatch(of: /([A-Za-z]*):/),
          detect(before: "\(label.1) ", mode: .auto)?.layout != .english
        {
          return false
        }
        if number.wholeMatch(of: /[0-9]b/) != nil { continue }
        quantityLetters += number.filter(\.isLetter).count
        needsConfirmation = true
      }
      guard needsConfirmation else { return true }
      // A word must extend beyond the quantities. A list like 8o,8km can fool both detectors.
      guard span.original.filter(\.isLetter).count > quantityLetters,
        span.original.wholeMatch(of: /(?:[0-9]+[A-Za-z]+\p{P})+[0-9]+[A-Za-z]+/) == nil
      else { return false }
      return detect(before: span.original + " ", mode: .auto)?.converted == span.candidate + " "
    }
  }

  // Non-ASCII punctuation can separate a label from its path. Keep ASCII Thai keys intact.
  private static let pathToken = try! NSRegularExpression(
    pattern:
      #"(?:(?<!\S)|(?<=[\p{P}&&[^\x00-\x7F]]))(?:[\p{Ps}\p{Pi}"'_*]|~~)*((?:~|\.{1,2})/\S*|/\S+)"#)

  private static func isSlashReading(_ token: String) -> Bool {
    let parts = token.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    for (index, part) in parts.enumerated() {
      guard !part.isEmpty, detect(before: "/\(part) ", mode: .auto)?.layout == .english else {
        return false
      }
      // A later component that reads as a word without ฝ can be a filename.
      if index > 0, let word = detect(before: "\(part) ", mode: .auto),
        word.converted.unicodeScalars.first?.properties.generalCategory != .nonspacingMark
      {
        return false
      }
    }
    return true
  }

  private static func sentenceTrimmed(_ token: String) -> String {
    var result = token[...]
    while let last = result.last,
      let converted = Keyboard.convert(String(last), from: .english),
      !converted.unicodeScalars.contains(where: { InsertionPointText.script(of: $0) == .thai })
    {
      result = result.dropLast()
    }
    return String(result)
  }

  private static func isProtectedPath(_ token: String) -> Bool {
    if token.hasPrefix("~/") || token.hasPrefix("../") || token.hasPrefix("./") { return true }
    let trimmed = sentenceTrimmed(token)
    guard trimmed.hasPrefix("/") else { return true }
    let parts = trimmed.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    guard let first = parts.first, !first.isEmpty else { return true }
    if parts.count > 1 { return !isSlashReading(trimmed) }
    if detect(before: "\(trimmed) ", mode: .auto)?.layout == .english { return false }
    if let dot = trimmed.firstIndex(of: ".") {
      let prefix = trimmed[..<dot]
      if prefix.count > 1, detect(before: "\(prefix) ", mode: .auto)?.layout == .english {
        return false
      }
    }
    if !trimmed.unicodeScalars.contains(where: { InsertionPointText.script(of: $0) == .english }) {
      guard let mapped = Keyboard.convert(trimmed, from: .english) else { return true }
      return !ThaiText.isThai(mapped)
    }
    return true
  }

  static func smartConversion(_ text: String, exceptions: LayoutExceptions = .init()) async
    -> (text: String, sourceLayout: KeyboardLayout?)?
  {
    guard !text.unicodeScalars.contains("\u{fffc}") else { return nil }
    let protection = exceptions.protection(in: text)
    let nominations = await SmartFixModel.shared.spans(in: text, preserving: protection.punctuation)
    guard !Task.isCancelled, !nominations.isEmpty else { return nil }
    let spans = excludingQuantities(nominations, in: text)
    guard !spans.isEmpty else { return nil }
    // Short readings such as "fu" and "sk" are ambiguous in isolation. The
    // unselected manual shortcut remains available for a literal key swap.
    if spans.count == 1, let span = spans.first, span.original.unicodeScalars.count <= 2 {
      let rest = (text as NSString).replacingCharacters(in: span.range, with: "")
      if rest.rangeOfCharacter(from: .letters) == nil { return nil }
    }
    var directions = Set<KeyboardLayout>()
    var protected = protection.ranges
    // A path can span several classifier runs. The slash key also types ฝ.
    let source = protection.tokenText as NSString
    for path in pathToken.matches(
      in: protection.tokenText, range: NSRange(location: 0, length: source.length))
    {
      let token = source.substring(with: path.range(at: 1))
      if isProtectedPath(token) {
        protected.insert(integersIn: path.range.location..<NSMaxRange(path.range))
      }
    }
    let output = NSMutableString(string: text)
    for span in spans.reversed() {
      if protected.intersects(integersIn: span.range.location..<NSMaxRange(span.range)) {
        continue
      }
      guard let converted = Keyboard.convert(span.original, from: span.layout),
        converted.utf16.elementsEqual(span.candidate.utf16),
        let result = protection.preservingPunctuation(
          converted, original: span.original, range: span.range), result != span.original
      else { continue }
      output.replaceCharacters(in: span.range, with: result)
      directions.insert(span.layout)
    }
    guard !directions.isEmpty else { return nil }
    return (output as String, directions.count == 1 ? directions.first : nil)
  }
}
