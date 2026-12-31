import Foundation
import NaturalLanguage
import Observation
import TypingAssistantCore

/// Ephemeral, per request. Only complete, validated pieces reach the preview.
@MainActor @Observable final class AIRequestProgress {
  @TaskLocal static var current: AIRequestProgress?
  let id = UUID()
  private(set) var percent: Int?
  private(set) var preview = ""
  private(set) var sourceLength = 0
  // Keep the direction of the full request even after the preview is discarded.
  @ObservationIgnored var translationTarget: TranslationLanguage?
  /// The mistakes behind the answer of Check. The text alone does not hold them: a second comparison
  /// can read a sentence in another way than the one that corrected it.
  @ObservationIgnored var mistakes: [GrammarCheck.Mistake] = []
  @ObservationIgnored var onFirstPassage: (() -> Void)?

  /// Once, because a window keeps this object longer than its answer.
  func takeMistakes() -> [GrammarCheck.Mistake] {
    defer { mistakes = [] }
    return mistakes
  }

  func publish(_ text: String, completed: Int, total: Int) {
    guard !Task.isCancelled, completed > 0, completed < total, Command.acceptsReplacement(text)
    else { return }
    let first = preview.isEmpty
    sourceLength = total
    preview = text
    percent = min(99, max(1, completed * 100 / total))
    if first {
      CommandTrace.current?.firstTranslationPreview()
      onFirstPassage?()
    }
  }

  func discard() {
    onFirstPassage = nil
    sourceLength = 0
    preview = ""
    percent = nil
  }

  func caption(for action: ShortcutAction) -> String {
    guard let percent else { return action.floatingLoadingTitle }
    return "\(action.floatingLoadingTitle) \(percent)%"
  }
}

/// A completed response, never a partial write to the source selection.
@MainActor enum AdaptiveAIRequest {
  static let maximumPassages = 128

  static func run(
    _ text: String, joiningUnspacedWith joiner: String = "",
    byPassage: Bool = false, earlyPreview: Bool = false, splitOnOverflow: Bool = true,
    translationTarget: TranslationLanguage? = nil, screenshot: Bool = false,
    validateJoined: (String) throws -> Void = { _ in },
    perform: (String) async throws -> String
  ) async throws -> String {
    // Compact models and long local drafts can require dozens of passages.
    // Whole-request providers retain their previous limit on overflow retries.
    let limit = byPassage ? maximumPassages - 1 : 7
    var splitsLeft = limit
    // List recovery does not consume provider retries, but shares the 128-passage request limit.
    var passagesLeft = maximumPassages - 1
    var didSplit = false
    let progress = byPassage ? AIRequestProgress.current : nil
    var completed = 0
    let total = text.utf16.count
    // Blank lines between speakers are paragraph separators, not extra list items.
    let lineCount =
      byPassage
      ? text.split(whereSeparator: \.isNewline).count { !$0.allSatisfy(\.isWhitespace) }
      : 0
    // Batch short list items, but keep blank-line gaps when the passages fit the budget.
    func shouldSplit(_ input: String, at boundary: Split) -> Bool {
      if lineCount <= 32 || input.utf16.count > 256 { return true }
      return lineCount <= limit + 1 && boundary.separator.filter(\.isNewline).count >= 2
    }
    var result = ""
    var pending: [(text: String, separator: String)] = [(text, "")]

    func divide(_ split: Split, then separator: String, recoveringList: Bool = false) throws {
      guard passagesLeft > 0 else { throw CommandStatus.modelInputTooLong }
      if !recoveringList {
        guard splitsLeft > 0 else { throw CommandStatus.modelInputTooLong }
        splitsLeft -= 1
      }
      passagesLeft -= 1
      didSplit = true
      // A stack keeps source order without retaining a copy of the full answer at every depth.
      pending.append((split.right, separator))
      pending.append((split.left, split.separator.isEmpty ? joiner : split.separator))
    }

    do {
      let layout = screenshot ? ScreenshotTranslation(text) : nil
      if screenshot, let translationTarget,
        layout != nil
          || (text.contains(where: { $0 == "\n" }) && shortListItems(text, screenshot: true) != nil)
      {
        try Task.checkCancellation()
        let cells = text.split { $0.isNewline || $0 == "\t" }
        if !cells.isEmpty,
          cells.allSatisfy({ cell in
            let value = contentWithoutListMarker(String(cell))
            return ScreenshotTranslation.isIdentifier(value, target: translationTarget)
              || !TranslationRules.hasProse(value)
          })
        {
          return text
        }
      }
      if let translationTarget, let layout {
        let answer = try await layout.translate(
          target: translationTarget, progress: progress, total: total,
          splitOnOverflow: splitOnOverflow, perform: perform)
        try Task.checkCancellation()
        try validateJoined(answer)
        return answer
      }
      while let part = pending.popLast() {
        try Task.checkCancellation()
        let input = part.text
        let output: String
        // A short list supplies context for technical fragments that a model may just echo
        // in isolation. Accept it only if every item also passes independently.
        let items = translationTarget == nil ? nil : shortListItems(input, screenshot: screenshot)
        let list = items != nil
        // Only LF lists bypass passage splitting. Other lists still need validation when grouped.
        let batch =
          items?.dropFirst().allSatisfy { listMarker($0) != nil } == true
          && input.contains(where: { $0 == "\n" })
        if screenshot, let translationTarget, input != text || listMarker(input) != nil,
          ScreenshotTranslation.isIdentifier(
            contentWithoutListMarker(input), target: translationTarget)
        {
          output = input
        } else if byPassage && !TranslationRules.hasProse(input) {
          // Standalone URLs, timestamps and fenced code remain exactly as supplied.
          output = input
        } else if byPassage && !batch,
          let boundary = passageBoundary(in: input, early: earlyPreview && completed == 0),
          shouldSplit(input, at: boundary)
        {
          try divide(boundary, then: part.separator)
          continue
        } else {
          do {
            let draft = try await perform(input)
            try Task.checkCancellation()
            if let translationTarget,
              list
                || ((byPassage || screenshot) && !input.contains(where: \.isNewline)
                  && listMarker(input) != nil)
            {
              output = try validatedList(
                input, output: draft, target: translationTarget, screenshot: screenshot)
            } else {
              output = draft
            }
          } catch CommandStatus.translationMismatch where list,
            TranslationFailure.invalidResult where screenshot && list
          {
            try Task.checkCancellation()
            guard let boundary = split(input, linesOnly: true) else {
              throw CommandStatus.translationMismatch
            }
            if screenshot { ScreenshotTranslation.recordRepair() }
            try divide(boundary, then: part.separator, recoveringList: screenshot)
            continue
          } catch CommandStatus.modelInputTooLong {
            try Task.checkCancellation()
            guard splitOnOverflow, let boundary = split(input) else {
              throw CommandStatus.modelInputTooLong
            }
            try divide(boundary, then: part.separator)
            continue
          }
        }
        try Task.checkCancellation()
        result += output
        completed += input.utf16.count
        if !pending.isEmpty {
          progress?.publish(result, completed: completed, total: total)
          result += part.separator
          completed += part.separator.utf16.count
        }
      }
      if didSplit { try validateJoined(result) }
      return result
    } catch {
      progress?.discard()
      throw error
    }
  }

  static func listMarker(_ line: String) -> Substring? {
    guard let first = line.first, ">›•*-".contains(first), line.dropFirst().first == " "
    else { return nil }
    return line.prefix(2)
  }

  private static func contentWithoutListMarker(_ line: String) -> String {
    guard let marker = listMarker(line) else { return line }
    return String(line.dropFirst(marker.count))
  }

  private static func listLines(_ text: String) -> [Substring] {
    text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
  }

  private static func shortListItems(_ text: String, screenshot: Bool) -> [String]? {
    guard text.utf16.count <= 512, text.contains(where: \.isNewline) else { return nil }
    // Vision can leave a blank line between widely spaced bullets.
    let items = listLines(text).filter { !screenshot || !$0.isEmpty }.map(String.init)
    guard items.count > 1 else { return nil }
    // Keep checking each marked row even when OCR includes headings or captions.
    if screenshot { return items.contains { listMarker($0) != nil } ? items : nil }
    return items.allSatisfy { listMarker($0) != nil } ? items : nil
  }

  /// A provider may drop a bullet while translating its text. Restore only
  /// the source marker when each line still has a validated counterpart.
  private static func validatedList(
    _ input: String, output: String, target: TranslationLanguage, screenshot: Bool
  ) throws -> String {
    let sources = listLines(input)
    let results = listLines(output).map(String.init)
    guard sources.count == results.count else { throw CommandStatus.translationMismatch }
    return try zip(sources, results).map { row, result in
      let separator = String(input[row.endIndex...].prefix(1))
      let source = String(row)
      if source.isEmpty && result.isEmpty { return separator }
      guard !source.isEmpty else { throw CommandStatus.translationMismatch }
      let marker = listMarker(source) ?? ""
      let content = result.dropFirst(listMarker(result)?.count ?? 0)
      let line = String(marker) + content
      let sourceContent = source.dropFirst(marker.count)
      if screenshot, ScreenshotTranslation.isIdentifier(String(sourceContent), target: target) {
        guard content == sourceContent else { throw CommandStatus.translationMismatch }
        return line + separator
      }
      do {
        try PersonalGlossary.validateJoined(source: source, output: line, target: target)
      } catch { throw CommandStatus.translationMismatch }
      return line + separator
    }.joined()
  }

  private typealias Split = (left: String, separator: String, right: String)

  private static func passageBoundary(in text: String, early: Bool) -> Split? {
    if text.contains(where: \.isNewline), let gap = split(text, linesOnly: true) {
      return gap
    }
    // A long continuous paragraph can stream at sentence boundaries. Never break a URL,
    // code span or an abbreviation merely because it contains a period or a question mark.
    guard text.utf16.count > (early ? 80 : 512) else { return nil }
    let tokenizer = NLTokenizer(unit: .sentence)
    tokenizer.string = text
    let protected = TranslationRules.protectedRanges(in: text)
    var best: Range<String.Index>?
    var distance = Int.max
    let count = text.utf16.count
    tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
      var lower = range.upperBound
      var upper = lower
      while lower > text.startIndex && text[text.index(before: lower)].isWhitespace {
        text.formIndex(before: &lower)
      }
      while upper < text.endIndex && text[upper].isWhitespace { text.formIndex(after: &upper) }
      guard lower > text.startIndex, lower < upper, upper < text.endIndex else { return true }
      let offset = lower.utf16Offset(in: text)
      let end = upper.utf16Offset(in: text)
      guard !protected.contains(where: { $0.location < end && NSMaxRange($0) > offset })
      else { return true }
      let candidate = early ? offset : abs(count - offset - end)
      if candidate < distance {
        distance = candidate
        best = lower..<upper
      }
      return true
    }
    guard let best else { return nil }
    return (String(text[..<best.lowerBound]), String(text[best]), String(text[best.upperBound...]))
  }

  private static func split(_ text: String, linesOnly: Bool = false)
    -> Split?
  {
    let count = text.utf16.count
    guard count >= 2 else { return nil }
    var protectedBoundaries = IndexSet()
    for range in TranslationRules.protectedRanges(in: text) {
      // Splits immediately before and after a fragment are safe.
      protectedBoundaries.insert(integersIn: (range.location + 1)..<NSMaxRange(range))
    }
    var candidates: [(range: Range<String.Index>, priority: Int, distance: Int)] = []
    func add(_ range: Range<String.Index>, priority: Int) {
      let lower = range.lowerBound.utf16Offset(in: text)
      let upper = range.upperBound.utf16Offset(in: text)
      // Avoid extremely uneven retries; never cut or discard protected content.
      guard lower > 0, upper < count,
        linesOnly || (lower >= count / 4 && upper <= 3 * count / 4),
        !protectedBoundaries.intersects(integersIn: lower..<(upper + 1))
      else { return }
      candidates.append((range, priority, abs(lower + upper - count)))
    }

    var index = text.startIndex
    while index < text.endIndex {
      guard text[index].isWhitespace else {
        text.formIndex(after: &index)
        continue
      }
      let start = index
      while index < text.endIndex, text[index].isWhitespace { text.formIndex(after: &index) }
      guard start > text.startIndex else { continue }
      let gap = text[start..<index]
      if linesOnly && !gap.contains(where: \.isNewline) { continue }
      let priority =
        gap.filter(\.isNewline).count >= 2
        ? 0
        : gap.contains(where: \.isNewline) || ".!?。！？".contains(text[text.index(before: start)])
          ? 1 : 2
      add(start..<index, priority: priority)
    }
    if candidates.isEmpty && !linesOnly {
      // Thai prose can run without spaces. Tokenizers also find "words" inside identifiers
      // and paths, where giving either half to the model independently is unsafe.
      let boundaries = Set(text.indices)
      let tokenizer = NLTokenizer(unit: .word)
      tokenizer.string = text
      tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
        let boundary = range.upperBound
        if boundaries.contains(boundary), isThaiLetter(text[boundary]),
          isThaiLetter(text[text.index(before: boundary)])
        {
          add(boundary..<boundary, priority: 3)
        }
        return true
      }
    }
    guard
      let choice = candidates.min(by: {
        ($0.priority, $0.distance) < ($1.priority, $1.distance)
      })
    else { return nil }
    return (
      String(text[..<choice.range.lowerBound]), String(text[choice.range]),
      String(text[choice.range.upperBound...])
    )
  }

  private static func isThaiLetter(_ character: Character) -> Bool {
    character.isLetter
      && character.unicodeScalars.first.map { (0x0E00...0x0E7F).contains($0.value) } == true
  }
}
