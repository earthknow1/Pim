import Foundation

/// A single range substitution. The unchanged gaps between marked words come from the
/// verified field snapshot, so a refusal cannot leave a partially corrected sentence.
public struct SentenceEdit: Sendable {
  public let id: UUID
  public let field: UUID
  public let epoch: Int
  public let revision: Int
  public let layout: KeyboardLayout
  public let destination: KeyboardLayout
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
    excluding: Set<Suggestion.Word>
  ) {
    let source = paragraph.before + paragraph.after
    let end = paragraph.before.utf16.count
    guard question.text.utf16.elementsEqual(source.utf16),
      (question.caret ?? source.utf16.count) == end, let layouts = question.layouts,
      layouts.count == source.utf16.count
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
        Suggestion.isTyped(correction, source as NSString, layouts),
        !excluding.contains(
          .init(
            typed: (source as NSString).substring(with: r),
            replacement: correction.replacement))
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
    guard let first = accepted.first, first.range.location >= earliest,
      layouts[first.range.location..<NSMaxRange(last.range)].allSatisfy({ $0 != nil }),
      accepted.allSatisfy({ Range($0.range, in: output as String) != nil }),
      let suggestion = Suggestion(
        question,
        LayoutAnswer(
          corrections: accepted,
          nextLayout: answer.nextLayout, sentence: sentence, activeSentence: sentence),
        except: excluding)
    else { return nil }
    id = UUID()
    self.field = field
    self.epoch = epoch
    self.revision = revision
    layout = question.activeLayout
    destination = question.mode == .auto ? answer.nextLayout ?? layout : layout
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
}
