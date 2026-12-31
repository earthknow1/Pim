import Foundation

/// A single range substitution. The unchanged gaps between marked words come from the
/// verified field snapshot, so a refusal cannot leave a partially corrected sentence.
public struct SentenceEdit: Sendable {
  /// One suggestion at its UTF-16 position in the field, so skipping it leaves earlier repeats.
  public struct Occurrence: Hashable, Sendable {
    public let range: NSRange
    public let word: Suggestion.Word

    public init(range: NSRange, word: Suggestion.Word) {
      self.range = range
      self.word = word
    }
  }

  public let id: UUID
  public let field: UUID
  public let epoch: Int
  public let revision: Int
  public let layout: KeyboardLayout
  public let destination: KeyboardLayout
  // Right can accept a shorter, one-way suffix of a mixed offer.
  private let finalRun: (count: Int, typedIn: KeyboardLayout)
  @MainActor package var layoutAfterPress: KeyboardLayout {
    guard ranges.count <= finalRun.count else { return layout }
    let before = (original as NSString).substring(to: ranges[0].location - start)
    return finalRun.typedIn.afterFix(behind: before) ?? layout
  }
  public let start: Int
  public let caret: Int
  public let original: String
  public private(set) var result: String
  public private(set) var ranges: [NSRange]
  public let suggestion: Suggestion
  public var range: NSRange { NSUnionRange(ranges[0], ranges[ranges.count - 1]) }
  public var replacement: String {
    (result as NSString).substring(
      with: NSRange(location: range.location - start, length: range.length))
  }

  public init?(
    _ question: LayoutQuestion, _ answer: LayoutAnswer, paragraph: SuggestionReader.Paragraph,
    field: UUID, epoch: Int, revision: Int, exceptions: LayoutExceptions,
    excluding: Set<Suggestion.Word> = [],
    excludingOccurrences: Set<Occurrence> = []
  ) {
    let source = paragraph.before + paragraph.after
    let end = paragraph.before.utf16.count
    guard (question.caret ?? source.utf16.count) == end, let layouts = question.layouts,
      layouts.count == source.utf16.count,
      Self.matchesReplay(question.text, source: source, typedUpTo: end, layouts: layouts)
    else { return nil }
    let sentence = answer.sentence
    let protected = exceptions.protectedRanges(in: source)
    var accepted: [LayoutCorrection] = []
    for correction in answer.corrections {
      let r = correction.range
      guard r.location >= 0, r.length > 0, r.location <= end, r.length <= end - r.location,
        r.location >= sentence.location, NSMaxRange(r) <= NSMaxRange(sentence),
        r.location >= (accepted.last.map { NSMaxRange($0.range) } ?? 0),
        correction.replacement.utf16.count == r.length,
        Range(r, in: source) != nil,
        layouts[r.location..<NSMaxRange(r)].allSatisfy({ $0 == correction.typedIn }),
        !protected.intersects(integersIn: r.location..<NSMaxRange(r)),
        question.mode == .suggest
          || (correction.isCertain && correction.typedIn == question.activeLayout),
        Suggestion.isTyped(correction, source as NSString, layouts)
      else { continue }
      let word = Suggestion.Word(
        typed: (source as NSString).substring(with: r), replacement: correction.replacement)
      let absoluteRange = NSRange(location: paragraph.start + r.location, length: r.length)
      guard !excluding.contains(word),
        !excludingOccurrences.contains(.init(range: absoluteRange, word: word))
      else { continue }
      accepted.append(correction)
    }
    guard let last = accepted.last else { return nil }
    let earliest = NSMaxRange(last.range) - 256
    if question.mode == .suggest {
      accepted.removeAll { $0.range.location < earliest }
    }
    let output = NSMutableString(string: source)
    for correction in accepted {
      output.replaceCharacters(in: correction.range, with: correction.replacement)
    }
    var shownQuestion = question
    shownQuestion.text = source
    guard let first = accepted.first, first.range.location >= earliest,
      layouts[first.range.location..<NSMaxRange(last.range)].allSatisfy({ $0 != nil }),
      accepted.allSatisfy({ Range($0.range, in: output as String) != nil }),
      let suggestion = Suggestion(
        shownQuestion,
        LayoutAnswer(
          corrections: accepted,
          nextLayout: answer.nextLayout, sentence: sentence, activeSentence: sentence),
        except: [])
    else { return nil }
    id = UUID()
    self.field = field
    self.epoch = epoch
    self.revision = revision
    layout = question.activeLayout
    destination = question.mode == .auto ? answer.nextLayout ?? layout : layout
    let rest = (paragraph.before as NSString).substring(from: NSMaxRange(last.range))
    let isLastWord = rest.rangeOfCharacter(from: .alphanumerics) == nil
    let run = accepted.reversed().prefix { $0.typedIn == last.typedIn }
    finalRun = (isLastWord ? run.count : 0, last.typedIn)
    start = paragraph.start
    caret = paragraph.caret
    original = source
    result = output as String
    ranges = accepted.map {
      NSRange(location: paragraph.start + $0.range.location, length: $0.range.length)
    }
    self.suggestion = suggestion
  }

  public var words: [Suggestion.Word] {
    ranges.map { range in
      let relative = NSRange(location: range.location - start, length: range.length)
      return .init(
        typed: (original as NSString).substring(with: relative),
        replacement: (result as NSString).substring(with: relative))
    }
  }

  /// Right accepts the visible suffix. The keyboard shortcut still accepts every mark.
  public func visibleSuffix(_ count: Int) -> Self? {
    guard count > 0, count <= ranges.count else { return nil }
    if count == ranges.count { return self }
    var edit = self
    edit.ranges = Array(ranges.suffix(count))
    let relative = NSRange(location: edit.range.location - start, length: edit.range.length)
    edit.result = (original as NSString).replacingCharacters(in: relative, with: edit.replacement)
    return edit
  }

  /// Predict the ordinary command only for a complete, short draft at its end.
  @MainActor package func matchesCommand(visible count: Int) -> Bool {
    guard start == 0, caret == original.utf16.count, caret <= InsertionPointText.readLimit,
      !original.contains("\u{FFFC}"), let visible = visibleSuffix(count),
      let span = LayoutDetection.conversionSpan(
        before: original, truncated: false, activeLayout: layout),
      let converted = LayoutDetection.manualConversion(
        (original as NSString).substring(with: span.range), activeKeyboardID: layout.rawValue,
        preservingLiterals: true, isSelection: false)
    else { return false }
    let planned = (original as NSString).replacingCharacters(in: span.range, with: converted.text)
    return planned.utf16.elementsEqual(visible.result.utf16)
  }

  public func reversed(revision: Int, layout: KeyboardLayout) -> Self {
    Self(reversing: self, revision: revision, layout: layout)
  }

  private init(reversing edit: Self, revision: Int, layout: KeyboardLayout) {
    id = edit.id
    field = edit.field
    epoch = edit.epoch
    self.revision = revision
    self.layout = layout
    destination = edit.layout
    finalRun = (0, edit.layout)
    start = edit.start
    caret = edit.caret
    original = edit.result
    result = edit.original
    ranges = edit.ranges
    suggestion = edit.suggestion
  }

  func matches(_ paragraph: SuggestionReader.Paragraph?, after: Bool) -> Bool {
    guard let paragraph, paragraph.start == start, paragraph.caret == caret else { return false }
    return (paragraph.before + paragraph.after).utf16.elementsEqual(
      (after ? result : original).utf16)
  }

  /// Accepts only the field normalizations that `KeyBatch.replay` permits for typed characters
  /// before the caret (straight quotes turned curly and Space turned no-break space).
  private static func matchesReplay(
    _ typed: String, source: String, typedUpTo end: Int, layouts: [KeyboardLayout?]
  ) -> Bool {
    let typedUnits = typed.utf16
    let sourceUnits = source.utf16
    guard typedUnits.count == sourceUnits.count else { return false }
    var index = 0
    for (typedUnit, sourceUnit) in zip(typedUnits, sourceUnits) {
      if typedUnit != sourceUnit {
        guard index < end, layouts[index] != nil, KeyBatch.isSame(typedUnit, sourceUnit)
        else { return false }
      }
      index += 1
    }
    return true
  }
}
