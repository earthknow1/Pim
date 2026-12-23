import Foundation
import NaturalLanguage
import TypingAssistantCore

/// A small, editable label list or a rectangular grid from screenshot OCR.
/// Keep separators and literal cells out of the model's output space.
struct ScreenshotTranslation {
  private let rows: [[String]]
  private let table: Bool

  init?(_ text: String) {
    guard text.contains("\n") || text.contains("\t"), !text.contains("```") else { return nil }
    let lines = text.components(separatedBy: "\n")
    let values = lines.filter { !$0.isEmpty }
    table = text.contains("\t")
    if table {
      let cells = lines.map { $0.components(separatedBy: "\t") }
      guard cells.allSatisfy({ $0.count == cells[0].count }), cells[0].count > 1 else {
        return nil
      }
      rows = cells
    } else {
      // Leave prose, marked lists and longer documents to the normal passage splitter.
      guard (2...32).contains(values.count), text.utf16.count <= 512,
        values.allSatisfy({
          $0.utf16.count <= 60 && $0.split(separator: " ").count <= 7
            && !$0.starts(with: /[>›•*-]\s/)
        }),
        values.contains(where: {
          $0.wholeMatch(of: /[\p{L}\p{N}_-]+(?: \d+(?:\.\d+)?)*/) != nil
            || Self.isVersionedLabel($0)
        })
      else { return nil }
      rows = [lines]
    }
  }

  private static func isVersionedLabel(_ text: String) -> Bool {
    let parts = text.split(separator: " ")
    guard (2...5).contains(parts.count),
      parts[0].wholeMatch(of: /[A-Z][A-Za-z0-9_.-]*/) != nil
    else { return false }

    func carriesVersion(_ part: Substring) -> Bool {
      part.contains(/[0-9]/) && part.wholeMatch(of: /[A-Z0-9][A-Za-z0-9_.-]*/) != nil
    }
    guard parts.contains(where: carriesVersion) else { return false }
    var suffix = parts.dropFirst()
    if carriesVersion(parts[0]) {
      if let dash = parts[0].firstIndex(of: "-"), parts[0][..<dash].allSatisfy(\.isLetter),
        !isName(String(parts[0][..<dash]))
      {
        return suffix.allSatisfy(carriesVersion)
      }
    } else if parts[1].wholeMatch(of: /[A-Z]{2,6}/) != nil {
      suffix = suffix.dropFirst()
    }
    let edition = suffix.filter { !carriesVersion($0) }
    return edition.count <= 2 && edition.allSatisfy(isEdition)
  }

  private static func isEdition(_ part: Substring) -> Bool {
    if part.wholeMatch(of: /[A-Z][a-z][A-Za-z]*/) != nil { return true }
    guard part.wholeMatch(of: /[A-Z]{2,6}/) != nil else { return false }
    // An uppercased English command can follow a version too. Check its lowercase
    // lemma before treating an unfamiliar abbreviation as part of the label.
    let word = part.lowercased()
    let tagger = NLTagger(tagSchemes: [.lemma])
    tagger.string = word
    tagger.setLanguage(.english, range: word.startIndex..<word.endIndex)
    return tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma).0 == nil
  }

  /// A single identifier can legitimately have no translation. Do not turn
  /// entire sentences containing a product name into protected text.
  @MainActor static func isIdentifier(_ text: String, target: TranslationLanguage) -> Bool {
    guard target == .thai || target == .english, text.utf16.count <= 60,
      !PersonalGlossary.shared.entries.contains(where: {
        !$0.translation.isEmpty && $0.spellings.contains(where: text.contains)
      })
    else { return false }
    if text.wholeMatch(of: /[A-Za-z]+[0-9][A-Za-z0-9]*|[0-9]+-[A-Za-z]+/) != nil { return true }
    guard let first = text.first, first.isASCII, first.isUppercase else { return false }
    let parts = text.split(separator: " ")
    guard parts.count == 1 || isVersionedLabel(text) else { return false }
    return isName(String(parts[0]))
  }

  private static func isName(_ word: String) -> Bool {
    if word.wholeMatch(of: /[A-Z][A-Za-z0-9_-]*[a-z][A-Z][A-Za-z0-9_-]*/) != nil
      || word.wholeMatch(of: /[A-Z]{3,}[a-z][A-Za-z0-9_-]*/) != nil
      || word.wholeMatch(of: /[A-Z]{2,}-[A-Za-z0-9_-]+/) != nil
      || word.wholeMatch(of: /[A-Z]{1,6}\d+(?:\.\d+)*(?:-[A-Za-z0-9-]+)?/) != nil
      || word.wholeMatch(of: /[B-DF-HJ-NP-TV-Z]{2,6}/) != nil
    {
      return true
    }
    guard word.wholeMatch(of: /[A-Z][a-zA-Z]+/) != nil else { return false }
    let tagger = NLTagger(tagSchemes: [.nameType])
    tagger.string = word
    tagger.setLanguage(.english, range: word.startIndex..<word.endIndex)
    let tag = tagger.tag(at: word.startIndex, unit: .word, scheme: .nameType).0
    return tag == .organizationName || tag == .personalName || tag == .placeName
  }

  @MainActor func translate(
    target: TranslationLanguage, progress: AIRequestProgress?, total: Int,
    splitOnOverflow: Bool, perform: (String) async throws -> String
  ) async throws -> String {
    // A table needs one passage per translatable cell. Count before starting
    // the provider so a known oversize grid never produces a partial answer.
    var remaining = AdaptiveAIRequest.maximumPassages
    let columns = try rows.map { row in
      try Task.checkCancellation()
      let indices = row.indices.filter {
        TranslationRules.hasProse(row[$0]) && !Self.isIdentifier(row[$0], target: target)
      }
      remaining -= indices.count
      guard remaining >= 0 else { throw CommandStatus.modelInputTooLong }
      return indices
    }
    var result = [String]()
    var completed = 0
    for (index, row) in rows.enumerated() {
      try Task.checkCancellation()
      var output = row
      let indices = columns[index]
      // Never ask the model to associate a number with a row or column.
      // Unmarked short labels benefit from context; check each before using any.
      var drafts = [String]()
      var repairReason = CommandStatus.translationMismatch
      if !table && indices.count > 1 {
        do {
          let batch = indices.map { row[$0] }.joined(separator: "\n")
          drafts = try await perform(batch).components(separatedBy: "\n")
        } catch CommandStatus.modelInputTooLong where splitOnOverflow {
          repairReason = .modelInputTooLong
        } catch CommandStatus.translationMismatch, TranslationFailure.invalidResult {
          drafts = []
        }
      }
      for (position, column) in indices.enumerated() {
        try Task.checkCancellation()
        let source = row[column]
        if drafts.count == indices.count,
          valid(source, drafts[position], target: target)
        {
          output[column] = drafts[position]
          continue
        }
        if !table && indices.count > 1 {
          Self.recordRepair(repairReason)
        }
        output[column] = try await translateCell(source, target: target, perform: perform)
      }
      let separator = table ? "\t" : "\n"
      result.append(output.joined(separator: separator))
      completed += row.joined(separator: separator).utf16.count + 1
      if index + 1 < rows.count && !indices.isEmpty {
        progress?.publish(result.joined(separator: "\n"), completed: completed, total: total)
      }
    }
    return result.joined(separator: "\n")
  }

  @MainActor private func translateCell(
    _ source: String, target: TranslationLanguage,
    perform: (String) async throws -> String
  ) async throws -> String {
    do {
      let translated = try await perform(source)
      try Task.checkCancellation()
      if valid(source, translated, target: target) { return translated }
    } catch CommandStatus.translationMismatch {
      // A model may echo a label ending in a version. Retry just its words below.
    } catch TranslationFailure.invalidResult {
      // Apple providers report the same validation failure directly.
    }
    try Task.checkCancellation()
    guard let match = source.wholeMatch(of: /([\p{L} -]+)( \d+(?:\.\d+)*)/) else {
      throw CommandStatus.translationMismatch
    }
    Self.recordRepair()
    let words = String(match.1)
    let translated = try await perform(words)
    try Task.checkCancellation()
    let restored = translated + match.2
    guard valid(words, translated, target: target), valid(source, restored, target: target)
    else { throw CommandStatus.translationMismatch }
    return restored
  }

  @MainActor static func recordRepair(_ reason: CommandStatus = .translationMismatch) {
    if let trace = CommandTrace.current, trace.event.fallbackFromError == nil {
      trace.event.fallbackFromError = reason.rawValue
    }
  }

  @MainActor private func valid(_ source: String, _ output: String, target: TranslationLanguage)
    -> Bool
  {
    guard !output.contains(where: { $0.isNewline || $0 == "\t" }) else { return false }
    do {
      try PersonalGlossary.validateJoined(source: source, output: output, target: target)
      return true
    } catch { return false }
  }
}
