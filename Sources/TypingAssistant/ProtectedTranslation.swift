import Foundation
import TypingAssistantCore

/// A model can localize 16:30 as 4:30 PM, or skip a repeated number in OCR text.
/// Retry only damaged literals, keeping the original translation route and every occurrence.
enum ProtectedTranslation {
  // Keep regex and language analysis off the UI actor. The Apple backends need the main actor.
  static func run(
    _ source: String, target: TranslationLanguage, protectIdentifiers: Bool = false,
    spellingNumbers: (@MainActor () async throws -> String)? = nil,
    perform: @MainActor (String) async throws -> String
  ) async throws -> String {
    try Task.checkCancellation()
    // A numeric check alone accepts "เว็บกล 2" for "webgl2". Keep the full
    // identifier in a code span, without masking adjacent numbers or URLs.
    if protectIdentifiers {
      let ranges = technicalTerms(in: source)
      if !ranges.isEmpty {
        let prefix = source.contains("PIMID") ? "PIMID\(UUID().uuidString)_" : "PIMID"
        var identifiers = [String: String]()
        let wrapped = replacingFragments(in: source, ranges: ranges) { word in
          let marker = "`\(prefix)\(identifiers.count)`"
          identifiers[marker] = word
          return marker
        }
        guard Command.translation.acceptsSourceLength(wrapped) else {
          throw CommandStatus.modelInputTooLong
        }
        let translated = try await run(wrapped, target: target, perform: perform)
        let restored = replacingFragments(in: translated) { identifiers.removeValue(forKey: $0) }
        guard identifiers.isEmpty, !restored.contains(prefix) else {
          throw CommandStatus.translationMismatch
        }
        try TranslationRules.validateTranslation(source: source, output: restored, expected: target)
        return restored
      }
    }
    let draft = try await perform(source)
    try Task.checkCancellation()
    do {
      try TranslationRules.validateTranslation(source: source, output: draft, expected: target)
      try Task.checkCancellation()
      return draft
    } catch TranslationFailure.invalidResult {
      guard Command.acceptsReplacement(draft) else { throw TranslationFailure.invalidResult }
    }

    try Task.checkCancellation()
    let original = TranslationRules.protectedFragments(in: source, compactCodes: true)
    let received = TranslationRules.protectedFragments(in: draft, compactCodes: true)
    // Technical list items can be echoed wholesale, even when every digit survived.
    // Retry the prose around intact identifiers once, never a failed backend call.
    let terms: [NSRange]?
    if original == received {
      guard
        source.trimmingCharacters(in: .whitespacesAndNewlines)
          == draft.trimmingCharacters(in: .whitespacesAndNewlines)
      else { throw TranslationFailure.invalidResult }
      let ranges = technicalTerms(in: source)
      guard !ranges.isEmpty else { throw TranslationFailure.invalidResult }
      terms = ranges
    } else {
      terms = nil
    }

    // A worded time such as บ่ายสอง can turn into "2 PM". Ask for words once.
    // Do not accept an unexplained number, or use this path for new links or IDs.
    if terms == nil, let spellingNumbers, original.allSatisfy({ received[$0.key] == $0.value }),
      received.keys.filter({ original[$0] == nil }).allSatisfy({
        $0.allSatisfy { $0.isNumber || ":,.".contains($0) }
      })
    {
      let retry = try await spellingNumbers()
      try Task.checkCancellation()
      guard TranslationRules.protectedFragments(in: retry, compactCodes: true) == original else {
        throw CommandStatus.translationMismatch
      }
      try TranslationRules.validateTranslation(source: source, output: retry, expected: target)
      try Task.checkCancellation()
      return retry
    }

    // Code spans are already protected by the translation prompts.
    // Never interpret a marker that the user supplied as one of our own.
    let prefix = source.contains("REF") ? "REF\(UUID().uuidString)_" : "REF"
    var literals: [String: String] = [:]
    let masked = replacingFragments(in: source, ranges: terms) { fragment in
      guard terms != nil || original[fragment] != received[fragment] else { return nil }
      // Retain the clock shape so the model doesn't add a conflicting AM/PM or o'clock.
      let isTime = fragment.contains(":") && fragment.allSatisfy { $0.isNumber || $0 == ":" }
      let marker = "`\(prefix)\(literals.count)\(isTime ? ":" + fragment : "")`"
      literals[marker] = fragment
      return marker
    }
    guard !literals.isEmpty, Command.translation.acceptsSourceLength(masked) else {
      // An invented number alone has no corresponding source token to protect.
      throw CommandStatus.translationMismatch
    }

    try Task.checkCancellation()
    guard terms == nil || TranslationRules.hasProse(masked) else {
      throw TranslationFailure.invalidResult
    }
    let retry = try await perform(masked)
    try Task.checkCancellation()
    if terms != nil {
      try TranslationRules.validateTranslation(source: masked, output: retry, expected: target)
    }
    // Consume each marker once, allowing word order to change. Duplicate, missing or
    // malformed markers must never escape into the UI or be written to the original app.
    let restored = replacingFragments(in: retry) { literals.removeValue(forKey: $0) }
    guard literals.isEmpty, !restored.contains(prefix),
      TranslationRules.protectedFragments(in: restored, compactCodes: true) == original
    else { throw CommandStatus.translationMismatch }
    try TranslationRules.validateTranslation(source: source, output: restored, expected: target)
    try Task.checkCancellation()
    return restored
  }

  private static func technicalTerms(in text: String) -> [NSRange] {
    // Only match complete words. A number embedded in a URL, path, span or ID
    // cannot be used to mask a substring of that protected fragment.
    var blocked = IndexSet()
    let source = text as NSString
    for range in TranslationRules.protectedRanges(in: text)
    where !source.substring(with: range).allSatisfy(\.isNumber) {
      blocked.insert(integersIn: range.location..<NSMaxRange(range))
    }
    return text.matches(of: /\b(?:[A-Za-z]+[0-9][A-Za-z0-9]*|[0-9]+-[A-Za-z]+)\b/)
      .map { NSRange($0.range, in: text) }
      .filter { !blocked.intersects(integersIn: $0.location..<NSMaxRange($0)) }
  }

  private static func replacingFragments(
    in text: String, ranges: [NSRange]? = nil, with replace: (String) -> String?
  ) -> String {
    let input = text as NSString
    var result = ""
    var start = 0
    for range in ranges ?? TranslationRules.protectedRanges(in: text, compactCodes: true) {
      guard let replacement = replace(input.substring(with: range)) else { continue }
      result += input.substring(with: NSRange(location: start, length: range.location - start))
      result += replacement
      start = NSMaxRange(range)
    }
    return result + input.substring(from: start)
  }
}
