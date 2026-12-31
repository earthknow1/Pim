import Foundation

protocol VerifiedEdit: Sendable {
  var field: UUID { get }
  var range: NSRange { get }
  var replacement: String { get }
  var caret: Int { get }
  var spellingWindow: ClosedRange<Int>? { get }
  func matches(_ paragraph: SuggestionReader.Paragraph?, after: Bool) -> Bool
  /// The app shows the text or the caret already, but not yet both.
  func isUnderWay(in paragraph: SuggestionReader.Paragraph?) -> Bool
}

extension VerifiedEdit {
  var spellingWindow: ClosedRange<Int>? { nil }
  func isUnderWay(in paragraph: SuggestionReader.Paragraph?) -> Bool { false }
}

extension SentenceEdit: VerifiedEdit {}

package struct SpellingEdit: VerifiedEdit {
  package let field: UUID
  package let epoch: Int
  package let revision: Int
  package let language: SpellingLanguage
  package let range: NSRange
  package let replacement: String
  let before: SuggestionReader.Paragraph
  let after: SuggestionReader.Paragraph

  package var caret: Int { before.caret }
  // Keep the same left edge across a length change, even in a paragraph longer than the reader's limit.
  var spellingWindow: ClosedRange<Int>? { before.start...max(before.caret, after.caret) }

  package func reversed() -> Self {
    let typed = (before.before as NSString).substring(
      with: NSRange(location: range.location - before.start, length: range.length))
    return Self(
      field: field, epoch: epoch, revision: revision, language: language,
      range: NSRange(location: range.location, length: replacement.utf16.count),
      replacement: typed, before: after, after: before)
  }

  package func updating(
    _ question: LayoutQuestion, in paragraph: SuggestionReader.Paragraph
  ) -> LayoutQuestion? {
    guard before.isExactly(paragraph), question.mode == .suggest,
      var layouts = question.layouts, layouts.count == before.units.count
    else { return nil }
    let start = range.location - before.start
    layouts.replaceSubrange(
      start..<(start + range.length), with: repeatElement(nil, count: replacement.utf16.count))
    var result = question
    result.text = after.before + after.after
    result.caret = after.before.utf16.count
    result.layouts = layouts
    return result
  }

  func matches(_ paragraph: SuggestionReader.Paragraph?, after isDone: Bool) -> Bool {
    paragraph?.isExactly(isDone ? after : before) == true
  }

  func isUnderWay(in paragraph: SuggestionReader.Paragraph?) -> Bool {
    // A shortened field can publish its new count before the old caret moves inside it.
    guard let paragraph else { return before.caret != after.caret }
    guard paragraph.start == before.start,
      paragraph.caret == before.caret || paragraph.caret == after.caret
    else { return false }
    // The text behind the caret is cut at a distance from it, so a late caret shows less or more.
    let shown = paragraph.units
    return [before.units, after.units].contains {
      $0.starts(with: shown) || shown.starts(with: $0)
    }
  }
}

extension SuggestionReader.Paragraph {
  var units: [UInt16] { Array((before + after).utf16) }

  /// Strings that only look the same count as equal in Swift, and here they must not.
  func isExactly(_ other: Self) -> Bool {
    start == other.start && before.utf16.elementsEqual(other.before.utf16)
      && after.utf16.elementsEqual(other.after.utf16)
  }

  package func hasSameText(as other: Self) -> Bool { units == other.units }

  func replacing(_ range: NSRange, with text: String) -> Self {
    Self(
      before: (before as NSString).replacingCharacters(in: range, with: text), after: after,
      start: start)
  }
}

/// Positions count UTF-16 units from the start of the paragraph.
package struct SpellingReview: Sendable {
  package struct Item: Equatable, Identifiable, Sendable {
    package let id: UUID
    package let language: SpellingLanguage
    package let range: NSRange
    package let typed: String
    package let replacement: String
  }

  package let field: UUID
  package var revision: Int
  package private(set) var paragraph: SuggestionReader.Paragraph
  package private(set) var items: [Item] = []
  private var confirmed: [SpellingLanguage: IndexSet] = [:]
  private var dismissed: [NSRange] = []

  package init(field: UUID, paragraph: SuggestionReader.Paragraph, revision: Int) {
    self.field = field
    self.paragraph = paragraph
    self.revision = revision
  }

  // MARK: The text changes

  package mutating func follow(
    _ next: SuggestionReader.Paragraph, layouts: [KeyboardLayout?] = []
  ) {
    move(Shift(from: paragraph, to: next, typed: !layouts.isEmpty), to: next)
    for (index, layout) in layouts.prefix(next.before.utf16.count).enumerated() {
      guard let layout else { continue }
      confirmed[layout == .thai ? .thai : .english, default: []].insert(index)
    }
  }

  package mutating func commit(_ edit: SpellingEdit) {
    follow(edit.before)
    replace(
      NSRange(location: edit.range.location - paragraph.start, length: edit.range.length),
      with: edit.replacement)
  }

  package mutating func commit(_ edit: SentenceEdit) {
    let units = Array(edit.original.utf16)
    let caret = edit.caret - edit.start
    follow(
      .init(
        before: String(decoding: units[..<caret], as: UTF16.self),
        after: String(decoding: units[caret...], as: UTF16.self), start: edit.start))
    for range in edit.ranges {
      let range = NSRange(location: range.location - edit.start, length: range.length)
      replace(range, with: (edit.result as NSString).substring(with: range))
    }
  }

  private mutating func replace(_ range: NSRange, with text: String) {
    let end = NSMaxRange(range)
    move(
      Shift(
        head: 0..<range.location, headMove: 0, tail: end..<max(end, paragraph.units.count),
        tailMove: text.utf16.count - range.length),
      to: paragraph.replacing(range, with: text))
    for (index, unit) in text.utf16.enumerated() {
      switch unit {
      case 0x0E01...0x0E5B: confirmed[.thai, default: []].insert(range.location + index)
      case 0x41...0x5A, 0x61...0x7A:
        confirmed[.english, default: []].insert(range.location + index)
      default: continue
      }
    }
  }

  private mutating func move(_ shift: Shift, to next: SuggestionReader.Paragraph) {
    paragraph = next
    confirmed = confirmed.mapValues(shift.moved)
    dismissed = dismissed.compactMap(shift.moved)
    items = items.compactMap { item in
      shift.moved(item.range).map {
        Item(
          id: item.id, language: item.language, range: $0, typed: item.typed,
          replacement: item.replacement)
      }
    }
  }

  // MARK: The words

  /// `blocked` are places in the field where a layout correction waits, which goes first.
  package func misspellings(
    in languages: Set<SpellingLanguage>, outside blocked: [NSRange], exceptions: LayoutExceptions
  ) -> [SpellingMatch] {
    var eligible = confirmed.filter { languages.contains($0.key) }
    for range in blocked {
      let start = max(0, range.location - paragraph.start)
      let places = start..<max(start, NSMaxRange(range) - paragraph.start)
      eligible = eligible.mapValues { $0.subtracting(IndexSet(integersIn: places)) }
    }
    return SpellingMatch.all(
      in: paragraph.before + paragraph.after, caret: paragraph.before.utf16.count,
      eligible: eligible, exceptions: exceptions)
  }

  package func isUnfinished(_ match: SpellingMatch) -> Bool {
    match.language == .english && NSMaxRange(match.range) == paragraph.before.utf16.count
  }

  package mutating func show(_ matches: [SpellingMatch]) {
    let known = items
    items = matches.compactMap { match in
      guard !dismissed.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
      else { return nil }
      let same = known.first {
        $0.range == match.range && $0.typed == match.typed && $0.replacement == match.replacement
      }
      return same
        ?? Item(
          id: UUID(), language: match.language, range: match.range, typed: match.typed,
          replacement: match.replacement)
    }
  }

  package mutating func dismiss(_ id: Item.ID) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    dismissed.append(items.remove(at: index).range)
  }

  package func edit(for id: Item.ID, epoch: Int) -> SpellingEdit? {
    guard let item = items.first(where: { $0.id == id }),
      NSMaxRange(item.range) <= paragraph.before.utf16.count,
      (paragraph.before as NSString).substring(with: item.range).utf16
        .elementsEqual(item.typed.utf16)
    else { return nil }
    return SpellingEdit(
      field: field, epoch: epoch, revision: revision, language: item.language,
      range: NSRange(
        location: paragraph.start + item.range.location, length: item.range.length),
      replacement: item.replacement, before: paragraph,
      after: paragraph.replacing(item.range, with: item.replacement))
  }

  package var target: SuggestionReader.Target? {
    guard let first = items.first, let last = items.last else { return nil }
    let head = Array(paragraph.before.utf16.prefix(first.range.location))
    let ends: Set<UInt16> = [0x21, 0x2E, 0x3F, 0x2026, 0x3002, 0xFF01, 0xFF1F, 0x0E5A, 0x0E5B]
    var start = head.lastIndex(where: ends.contains).map { $0 + 1 } ?? 0
    while start < head.count, head[start] == 0x20 || head[start] == 0xA0 { start += 1 }
    return .init(
      range: NSRange(location: paragraph.start + last.range.location, length: last.range.length),
      typed: last.typed, sentence: paragraph.start + start, caret: paragraph.caret)
  }
}

private struct Shift {
  let head: Range<Int>
  let headMove: Int
  let tail: Range<Int>
  let tailMove: Int
}

extension Shift {
  init(from old: SuggestionReader.Paragraph, to new: SuggestionReader.Paragraph, typed: Bool) {
    let (from, to) = (old.units, new.units)
    let whole = Self(from, to, slid: 0, typed: typed)
    guard old.start != new.start else {
      self = whole
      return
    }
    // In a long paragraph the beginning of the reading goes along with the caret.
    let slid = Self(from, to, slid: new.start - old.start, typed: typed)
    self = slid.kept > whole.kept ? slid : whole
  }

  private var kept: Int { head.count + tail.count }

  private init(_ from: [UInt16], _ to: [UInt16], slid: Int, typed: Bool) {
    let (old, new) = (max(slid, 0), max(-slid, 0))
    let room = max(0, min(from.count - old, to.count - new))
    var same = 0
    while same < room, from[old + same] == to[new + same] { same += 1 }
    // With no observed keys, a repeated prefix can be the inserted copy. Keep only positions
    // shared by both the leftmost and rightmost possible alignments.
    let unobserved = !typed && from.count - old != to.count - new
    let limit = unobserved ? room : room - same
    var behind = 0
    while behind < limit, from[from.count - 1 - behind] == to[to.count - 1 - behind] {
      behind += 1
    }
    if same + behind > room {
      // A shared Thai tone mark alone is not a repeated word boundary.
      let left = String(decoding: from, as: UTF16.self)
      let right = String(decoding: to, as: UTF16.self)
      func beginsCharacter(in text: String) -> Bool {
        text.utf16.index(text.utf16.endIndex, offsetBy: -behind).samePosition(in: text) != nil
      }
      while behind > 0, !beginsCharacter(in: left) || !beginsCharacter(in: right) {
        behind -= 1
      }
    }
    let overlap = max(0, same + behind - room)
    same -= overlap
    behind -= overlap
    self.init(
      head: old..<(old + same), headMove: new - old, tail: (from.count - behind)..<from.count,
      tailMove: to.count - from.count)
  }

  func moved(_ range: NSRange) -> NSRange? {
    let (start, end) = (range.location, NSMaxRange(range))
    if start >= head.lowerBound, end <= head.upperBound {
      return NSRange(location: start + headMove, length: range.length)
    }
    guard start >= tail.lowerBound, end <= tail.upperBound else { return nil }
    return NSRange(location: start + tailMove, length: range.length)
  }

  func moved(_ set: IndexSet) -> IndexSet {
    var result = IndexSet()
    for (part, move) in [(head, headMove), (tail, tailMove)] {
      for range in set.rangeView(of: part) {
        result.insert(integersIn: (range.lowerBound + move)..<(range.upperBound + move))
      }
    }
    return result
  }
}

extension SpellingEdit: CustomReflectable, CustomStringConvertible {
  package var description: String { "SpellingEdit" }
  package var customMirror: Mirror { Mirror(self, children: []) }
}
extension SpellingReview: CustomReflectable, CustomStringConvertible {
  package var description: String { "SpellingReview" }
  package var customMirror: Mirror { Mirror(self, children: []) }
}
extension SpellingReview.Item: CustomReflectable, CustomStringConvertible {
  package var description: String { "SpellingReview.Item" }
  package var customMirror: Mirror { Mirror(self, children: []) }
}
