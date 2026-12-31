import Foundation
import NaturalLanguage

public enum TranslationFailure: Error {
  case undeterminedLanguage, unsupported, preparingLanguages, invalidResult, aiUnavailable,
    alreadyInTargetLanguage

  public var status: CommandStatus {
    switch self {
    case .undeterminedLanguage: .undeterminedLanguage
    case .unsupported: .translationUnsupported
    case .alreadyInTargetLanguage: .alreadyInTargetLanguage
    case .preparingLanguages: .preparingLanguages
    case .invalidResult: .failed
    case .aiUnavailable: .aiUnavailable
    }
  }
}

public enum TranslationRules {
  public struct Language: Hashable, Sendable {
    public static let thai = Language(identifier: "th")
    public static let english = Language(identifier: "en")
    public let identifier: String

    public init(identifier: String) {
      let locale = Locale.Language(identifier: identifier)
      let code = locale.languageCode?.identifier ?? identifier
      // Preserve the two Chinese writing systems even when the system reports a region.
      self.identifier =
        code == "zh" ? (locale.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans") : code
    }

    public var opposite: Language { self == .english ? .thai : .english }
  }

  public static func sourceLanguage(for text: String) -> Language? {
    let content = Content(text).prose
    return detect(in: content)
  }

  /// A directed bilingual request can translate just the other language in a mixed draft.
  package static func source(for text: String, translatingTo target: Language?) throws -> Language?
  {
    let content = Content(text).prose
    let language = detect(in: content)
    guard let target else { return language }
    let letters = content.unicodeScalars.filter(CharacterSet.letters.contains)
    guard !letters.isEmpty else { throw TranslationFailure.undeterminedLanguage }
    let hasThai = letters.contains { (0x0E00...0x0E7F).contains($0.value) }
    let hasLatin = letters.contains(where: \.isASCII)
    if hasThai && hasLatin && (language == nil || language == .thai || language == .english) {
      return target.opposite
    }
    if language == target,
      letters.allSatisfy({ target == .thai ? (0x0E00...0x0E7F).contains($0.value) : $0.isASCII })
    {
      throw TranslationFailure.alreadyInTargetLanguage
    }
    // Explicit targets also work when a short or mixed source cannot be identified.
    return language == target ? nil : language
  }

  private static func detect(in content: String) -> Language? {
    let letters = content.unicodeScalars.filter(CharacterSet.letters.contains)
    guard !letters.isEmpty else { return nil }
    if letters.allSatisfy({ (0x0E00...0x0E7F).contains($0.value) }) { return .thai }
    let ascii = letters.allSatisfy(\.isASCII)
    // Preserve the existing short English path when there isn't enough text for language ID.
    if ascii && letters.count < 5 { return .english }
    if let language = recognizedLanguage(of: content, confidence: 0.6) {
      return Language(identifier: language.rawValue)
    }
    return ascii ? .english : nil
  }

  public static func validate(source: String, output: String) throws {
    try validate(source: source, output: output, requiresSameLanguage: false)
  }

  package static func protectedFragments(
    in text: String, compactCodes: Bool = false
  ) -> [String: Int] {
    Content(text, matching: compactCodes ? compactCode : nil).counts
  }

  package static func translationProse(in text: String) -> String {
    Content(text, matching: reviewCode).prose
  }

  package static func hasProse(_ text: String) -> Bool {
    Content(text).prose.rangeOfCharacter(from: .letters) != nil
  }

  /// A web address, an e-mail address or a bare name such as my-bank.app, which the link detector
  /// of macOS does not know. A file name has the same shape and counts too.
  package static func hasLink(_ text: String) -> Bool {
    guard let linkShape, let linkDetector else { return true }
    let range = NSRange(location: 0, length: text.utf16.count)
    return [linkShape, linkDetector].contains { $0.firstMatch(in: text, range: range) != nil }
  }

  package static func isDetectedLink(_ text: String) -> Bool {
    let range = NSRange(location: 0, length: text.utf16.count)
    return linkDetector?.firstMatch(in: text, range: range)?.range == range
  }

  // Thai needs no space after a name, and a full stop between Thai words is not a link.
  private static let linkShape = try? NSRegularExpression(
    pattern: #"://\S|[\p{L}\p{M}\p{N}\p{So}]\.(?:xn--[a-zA-Z0-9-]+"#
      + #"|(?:ไทย|คอม)(?![\p{Thai}])|[\p{L}--[\p{Thai}]]{2})"#
      + #"|(?<![\d.])\d{1,3}(?:\.\d{1,3}){3}(?!\d|\.\d)"#)

  private static let linkDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue)

  /// A model can stop at the line break after a greeting. The shortest good rewrites that were
  /// measured kept two fifths of the letters, the broken ones less than a tenth. One line that
  /// repeats itself can rightly become much shorter.
  package static func losesMostText(source: String, output: String) -> Bool {
    guard source.split(whereSeparator: \.isNewline).count(where: { hasProse(String($0)) }) > 1
    else { return false }
    func letters(_ text: String) -> Int {
      Content(text).prose.unicodeScalars.filter(CharacterSet.letters.contains).count
    }
    let count = letters(source)
    return count >= 20 && letters(output) * 4 < count
  }

  package static func validateTranslation(
    source: String, output: String, expected: Language
  ) throws {
    try validate(source: source, output: output, requiresSameLanguage: false, expected: expected)
  }

  private static func hasShortTranslationConflict(
    source: String, output: String, target: Language
  ) -> Bool {
    guard target == .thai || target == .english else { return false }
    let letters = output.unicodeScalars.filter(CharacterSet.letters.contains)
    guard (1..<8).contains(letters.count) else { return false }
    if target == .thai && letters.allSatisfy(\.isASCII) { return true }
    if target == .english && letters.allSatisfy({ (0x0E00...0x0E7F).contains($0.value) }) {
      return true
    }
    let original = Set(source.split { !$0.isLetter })
    let changed = output.split { !$0.isLetter }.filter { !original.contains($0) }
    let script = target == .thai ? /\p{Thai}/ : /\p{Latin}/
    return !changed.isEmpty && !changed.contains { $0.contains(script) }
  }

  public static func validateRewrite(source: String, output: String) throws {
    try validate(source: source, output: output, requiresSameLanguage: true)
  }

  package static func validateRewrite(source: String, output: String, expected: Language?) throws {
    try validate(source: source, output: output, requiresSameLanguage: true, expected: expected)
  }

  package static func sameWording(_ first: String, _ second: String) -> Bool {
    if first == second { return true }
    let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
    return first.trimmingCharacters(in: separators) == second.trimmingCharacters(in: separators)
  }

  private static func validate(
    source: String, output: String, requiresSameLanguage: Bool, expected: Language? = nil
  ) throws {
    guard Command.acceptsReplacement(output),
      !output.unicodeScalars.contains(where: {
        CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" && $0 != "\r"
      })
    else { throw TranslationFailure.invalidResult }
    let translating = expected != nil && !requiresSameLanguage
    let code = translating ? compactCode : nil
    let original = Content(source, matching: code)
    let result = Content(output, matching: code)
    // A model can preserve a path exactly while dropping every instruction around it.
    if requiresSameLanguage || expected != nil,
      original.prose.rangeOfCharacter(from: .letters) != nil,
      result.prose.rangeOfCharacter(from: .letters) == nil
    {
      throw TranslationFailure.invalidResult
    }
    if requiresSameLanguage || expected != nil {
      guard original.counts == result.counts else { throw TranslationFailure.invalidResult }
    } else if !original.counts.allSatisfy({ result.counts[$0.key] == $0.value }) {
      throw TranslationFailure.invalidResult
    }
    if requiresSameLanguage, sameWording(source, output) { return }
    if let expected, !requiresSameLanguage {
      if hasShortTranslationConflict(source: original.prose, output: result.prose, target: expected)
      {
        throw TranslationFailure.invalidResult
      }
      if original.prose.trimmingCharacters(in: .whitespacesAndNewlines)
        == result.prose.trimmingCharacters(in: .whitespacesAndNewlines),
        let sourceLanguage = detect(in: original.prose), sourceLanguage != expected
      {
        throw TranslationFailure.invalidResult
      }
    }
    if requiresSameLanguage, let expected,
      hasRewriteScriptConflict(source: original.prose, output: result.prose, target: expected)
    {
      throw TranslationFailure.invalidResult
    }
    if let resultLanguage = clearLanguage(of: result.prose),
      let target = expected
        ?? clearLanguage(of: original.prose).map({
          let detected = Language(identifier: $0.rawValue)
          return requiresSameLanguage ? detected : detected.opposite
        }), Language(identifier: resultLanguage.rawValue) != target
    {
      throw TranslationFailure.invalidResult
    }
  }

  private static func hasRewriteScriptConflict(
    source: String, output: String, target: Language
  ) -> Bool {
    guard target == .thai || target == .english else { return false }
    let script = target == .thai ? /\p{Thai}/ : /\p{Latin}/
    let runs =
      target == .thai
      ? /[\p{Thai}--[ๆฯ]]+|[\p{L}--\p{Thai}]+/
      : /\p{Latin}+|[\p{L}--\p{Latin}]+/
    func words(_ text: String) -> [Substring] {
      text.lowercased().matches(of: runs).map(\.output)
    }
    let before = words(source)
    let after = words(output)
    if after.isEmpty { return !before.isEmpty }
    if !after.contains(where: { $0.contains(script) }) {
      return !before.contains(after)
    }
    let added = Set(after).subtracting(before)
    guard added.contains(where: { !$0.contains(script) }),
      Set(before).subtracting(after).contains(where: { $0.contains(script) })
    else { return false }
    return !added.contains { run in
      guard run.contains(script) else { return false }
      guard target == .thai else { return true }
      let closing = /(?:ด้วย)?(?:นะ)?(?:ครับ(?:ผม)?|ค่ะ|คะ|ค่า|จ้า|จ้ะ|จ๊ะ|ฮะ|นะ)$/
      let text = run.replacing(closing, with: "")
      return !text.isEmpty && !source.contains(text)
    }
  }

  private static func clearLanguage(of content: String) -> NLLanguage? {
    guard content.unicodeScalars.filter(CharacterSet.letters.contains).count >= 8 else {
      return nil
    }
    return recognizedLanguage(of: content, confidence: 0.9)
  }

  private static func recognizedLanguage(of content: String, confidence: Double) -> NLLanguage? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(content)
    // A confident third language is a mismatch, not an inconclusive result.
    return recognizer.languageHypotheses(withMaximum: 2)
      .first { $0.key != .undetermined && $0.value >= confidence }?.key
  }

  /// Count whole fragments, allowing translation to move them but never to lose a duplicate
  /// or satisfy "10" with "100". Only the surrounding prose participates in language detection.
  private struct Content {
    var prose = ""
    var counts: [String: Int] = [:]

    init(_ text: String, matching code: NSRegularExpression? = nil) {
      let contents = text as NSString
      var offset = 0
      for range in protectedRanges(in: text, matching: code) {
        counts[contents.substring(with: range), default: 0] += 1
        prose += contents.substring(
          with: NSRange(location: offset, length: range.location - offset))
        prose += " "
        offset = NSMaxRange(range)
      }
      prose += contents.substring(from: offset)
    }
  }

  // Explicit paths, plus relative names like Sources/TypingAssistant and src/main.swift.
  // A bare word pair such as "and/or" or "yes/no." is still prose.
  private static let pathStart =
    #"(?:[A-Za-z]:[\\/]|~?/|\.{1,2}/|[A-Za-z0-9_.-]+/(?=[A-Z]|[\w-]+[./]\w))"#

  private static let matchers: [NSRegularExpression] = [
    linkDetector,
    try? NSRegularExpression(pattern: #"(?s)```.*?```|`[^`\n]+`"#),
    // Quoted paths can include whitespace. Leave sentence punctuation outside bare paths.
    try? NSRegularExpression(pattern: #"(?<=["'])\#(pathStart)[^"'\r\n]+(?=["'])"#),
    try? NSRegularExpression(
      pattern: #"(?<![\w.-])\#(pathStart)[\w./\\~+@%=-]*[\w/~+-]"#),
    // Ticket IDs, dates, timestamps and formatted numbers, including Thai digits.
    try? NSRegularExpression(
      pattern: #"(?<![A-Za-z0-9_-])(?=[A-Za-z0-9_-]*\d)[A-Za-z][A-Za-z0-9]*(?:[-_][A-Za-z0-9]+)+"#),
    try? NSRegularExpression(
      pattern:
        #"[+\-−]?(?:(?<![\w.])\.)?\d+(?:[.,:/+-]\d+)*(?:T\d+(?:[:.]\d+)*(?:Z|[+-]\d+:\d+)?)?%?"#),
  ].compactMap { $0 }

  private static let compactCode = try? NSRegularExpression(
    pattern: #"(?<![A-Za-z0-9])[A-Z]+[0-9][A-Z0-9]*(?![A-Za-z0-9])"#)
  private static let reviewCode = try? NSRegularExpression(
    pattern: #"(?i)\bno\.\h+(?=\d)|(?<![a-z\d_./:#(-])[a-z_./:#(-]*\d[a-z\d_/#-]*"#)

  package static func protectedRanges(in text: String, compactCodes: Bool = false) -> [NSRange] {
    protectedRanges(in: text, matching: compactCodes ? compactCode : nil)
  }

  private static func protectedRanges(in text: String, matching code: NSRegularExpression?)
    -> [NSRange]
  {
    let range = NSRange(location: 0, length: text.utf16.count)
    var patterns = matchers
    if let code { patterns.append(code) }
    let matches = patterns.flatMap {
      $0.matches(in: text, range: range).map(\.range)
    }.sorted { $0.location < $1.location }
    // A URL or code span may itself contain paths and numbers. Count the enclosing token once.
    var ranges: [NSRange] = []
    for match in matches {
      if let last = ranges.last, match.location < NSMaxRange(last) {
        ranges[ranges.count - 1] = NSUnionRange(last, match)
      } else {
        ranges.append(match)
      }
    }
    return ranges
  }
}
