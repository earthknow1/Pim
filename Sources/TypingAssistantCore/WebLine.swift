import ApplicationServices
import Foundation

/// The text markers of a web field. They know the paragraph where an index does not.
@MainActor protocol TextMarkers {
  associatedtype Marker
  associatedtype Element: Equatable

  var selectedMarkers: (start: Marker, end: Marker)? { get }
  /// Whether the field shows the elements inside it. A plain text box has none to show.
  var hasElements: Bool? { get }
  func paragraphStart(at marker: Marker) -> Marker?
  func previousParagraphStart(before marker: Marker) -> Marker?
  func marker(before marker: Marker) -> Marker?
  func marker(after marker: Marker) -> Marker?
  /// Counts the text that the field shows, so a hidden break has no length.
  func length(from start: Marker, to end: Marker) -> Int?
  /// The field itself.
  var ownElement: Element { get }
  /// What the marker is set in: a piece of text, a line around it, or the field itself.
  func element(at marker: Marker) -> Element?
  func parent(of element: Element) -> Element?
  func firstChild(of element: Element) -> Element?
  /// The elements shown in this one. A piece of text has none.
  func children(of element: Element) -> (count: Int, last: Element?)?
  /// All of them, in their order on the page.
  func elements(in parent: Element) -> [Element]?
  func bounds(of element: Element) -> (start: Marker, end: Marker)?
  /// The bullet or the number of a list item.
  func isListMark(_ element: Element) -> Bool?
  func isTextRun(_ element: Element) -> Bool
}

/// Where Pim may write in a web field of Chromium.
///
/// Chromium leaves the break between two paragraphs out of its indexed text. The end of one
/// paragraph and the start of the next then share an index. A selection set by that index reaches
/// into the next paragraph, and typing over it joins the two lines.
///
/// The answer comes from lengths and positions only, never from text outside the change. Every
/// answer that Chromium does not give counts as a no.
@MainActor enum WebLine {
  enum Writer: Equatable {
    /// No break is hidden at the caret, so every way to write is safe.
    case any
    /// `AXReplaceRangeWithText` alone: a rich editor can lose a line break that comes as a key.
    case rangeOnly
    /// Keys over a selection: `AXReplaceRangeWithText` counts the hidden breaks above.
    case keysOnly
    /// The selection is inside one text element. Its visible breaks need no marker adjustment.
    case keysInText
    case refused(CommandStatus)

    var allowsDirect: Bool { self == .any || self == .rangeOnly }
    /// At zero a textless first child can precede the first letter at the very same index.
    var needsTextStart: Bool { self == .keysInText || self == .keysOnly }

    func pasteRefusal(over selection: NSRange) -> CommandStatus? {
      needsTextStart && selection.location == 0 && selection.length > 0 ? .lineUnclear : keyRefusal
    }

    var refusal: CommandStatus? { if case .refused(let reason) = self { reason } else { nil } }
    /// Why keys may not write, and no Paste either.
    var keyRefusal: CommandStatus? { self == .rangeOnly ? .singleLineOnly : refusal }
  }

  /// For all the questions of one decision. A question that waits longer ends by its own limit.
  static let timeLimit = Duration.milliseconds(150)
  /// Dictation asks again with every word, so it starts only where there is time to spare.
  static let startLimit = timeLimit / 2

  /// `target` is what the write replaces, `count` the character count of the field, which
  /// includes the hidden breaks. The caret stands behind the target, and the index where it stands
  /// has to be its own: a write selects up to there, and puts the caret back by index.
  static func writer<Field: TextMarkers>(
    for target: NSRange, with text: String, replacing source: String, selection: NSRange,
    count: Int?, in field: Field, within limit: Duration = timeLimit,
    now: @escaping () -> ContinuousClock.Instant = { .now }
  ) -> Writer {
    let field = Limited(field, until: now() + limit, now: now)
    var ownText = Int.max
    let writer = decide(
      for: target, with: text, replacing: source, selection: selection, count: count, in: field,
      ownText: &ownText)
    if field.ranOut { return .refused(.noFieldAnswer) }
    // One word is in one piece of text nearly always, and then nothing more is asked.
    let caret = NSMaxRange(selection)
    if writer.refusal == nil, target.length > 0, target.location < caret - ownText {
      let picture = hasPicture(inside: target, caret: caret, in: field)
      // No answer is not the same as no picture.
      guard let picture, !field.ranOut else { return .refused(.noFieldAnswer) }
      if picture { return .refused(.objectInTheWay) }
    }
    guard writer == .refused(.lineUnclear), hasTextBelow(field) else { return writer }
    return .refused(.lineBelow)
  }

  private static func decide<Field: TextMarkers>(
    for target: NSRange, with text: String, replacing source: String, selection: NSRange,
    count: Int?, in field: Field, ownText: inout Int
  ) -> Writer {
    let caret = NSMaxRange(selection)
    guard let count, let selected = field.selectedMarkers, caret <= count
    else { return .refused(.noFieldAnswer) }
    let end = selected.end
    let isAtEnd = caret == count
    // A plain text box shows its breaks as characters, so every index in it has one place.
    let hasElements = field.hasElements
    if hasElements == false, isAtEnd || step(after: end, in: field).map({ $0 > 0 }) == true {
      return .any
    }
    guard NSMaxRange(target) <= caret else { return .refused(.caretElsewhere) }
    guard caret > 0 else {
      return isFree(end, count: count, in: field) ? .any : .refused(.lineUnclear)
    }
    guard let ownStart = field.previousParagraphStart(before: end),
      let sinceStart = field.length(from: ownStart, to: end), sinceStart > 0
    else { return .refused(.noFieldAnswer) }
    // The paragraph of a field in a line of text can start in front of the field.
    let ownLength = min(sinceStart, caret)
    let isFirst = ownLength == caret
    let breaksLine = text.contains(where: \.isNewline)

    // A picture alone on a line above adds a break to the count but nothing to the index.
    let run = textAround(end, in: field)
    ownText = run?.before ?? 0
    let fromZero = target.location == 0 && target.length > 0
    if let run, run.before == caret, isAtEnd || run.after > 0,
      (!fromZero && run.after == count - caret) || isFirstElement(run.element, in: field)
    {
      // A new line in the only paragraph of a rich editor has a hidden break.
      return breaksLine && isFirst ? .rangeOnly : .any
    }

    // From here on the field is a rich editor, or it cannot be told from one.
    let position = caret - ownLength
    guard !breaksLine, !source.contains(where: \.isNewline), target.location >= position
    else { return .refused(NSMaxRange(target) == caret ? .singleLineOnly : .caretElsewhere) }
    if let run, run.before == caret {
      if run.after > 0 || isAtEnd { return .keysInText }
      // One zero-length paragraph above accounts for the one missing break. Require
      // independent evidence that no element follows this run, including an empty line.
      if count - caret == 1, target.length > 0, source.utf16.count == target.length,
        !text.isEmpty, field.isTextRun(run.element),
        let above = field.previousParagraphStart(before: ownStart),
        field.length(from: above, to: ownStart) == 0,
        let previous = field.element(at: above), previous != run.element,
        previous != field.ownElement, holds(previous, in: field),
        hasElementBelow(end, in: field) == false
      {
        return .keysInText
      }
    }
    guard let atStart = startsParagraph(end, in: field) else { return .refused(.noFieldAnswer) }
    if atStart {
      // The text is in the line above the caret, at the same index.
      guard target.length == 0 || selection.length > 0 else { return .refused(.caretElsewhere) }
      // A selection that ends here reaches into this line from the one above.
      guard selection.length == 0 else { return .refused(.lineBelow) }
      // Dictation into a new last line. An empty paragraph shows one break, and the first word can
      // add a hidden one above it. The whole walk has to work now, because it follows every word.
      // Behind a list mark it adds none, and the count then looks like that of a joined line.
      let rest = count - caret - 1
      guard rest < longestWalk, hasElementBelow(end, in: field) != true,
        field.marker(before: end).map({ isInListMark($0, in: field) }) != true,
        let hidden = hiddenBreaks(above: end, content: .empty, position: caret, in: field),
        hidden.lowerBound == rest
      else { return .refused(.lineUnclear) }
      return .keysOnly
    }
    if !isFirst, target.location == position {
      // The writers take the letter before a leading mark along, here from another paragraph.
      guard source.unicodeScalars.first?.properties.generalCategory != .nonspacingMark,
        // A selection can start behind the last letter of the paragraph above, at the same index.
        target != selection || startsParagraph(selected.start, in: field) == true
      else { return .refused(.singleLineOnly) }
    }
    let continuesHere = continues(end, sinceStart: sinceStart, in: field) { next, step in
      // A change of style can restart the reported paragraph at the next piece of text.
      func isPlain(_ value: String) -> Bool {
        !value.isEmpty && !value.unicodeScalars.contains { $0 == "\t" || $0 == "\u{FFFC}" }
      }
      guard hasElements == true, target.length > 0, NSMaxRange(target) == caret,
        selection.length == 0 || selection == target, source.utf16.count == target.length,
        isPlain(source), isPlain(text), let run, run.before >= target.length, run.after == 0,
        field.element(at: selected.start) == run.element,
        field.length(from: selected.start, to: end) == selection.length
      else { return false }
      return followsRun(run.element, at: next, step: step, in: field)
    }
    guard
      continuesHere
        || isLast(
          end, start: ownStart, position: position, rest: count - caret,
          replacingText: target.length > 0 && source.utf16.count == target.length && !text.isEmpty,
          in: field)
    else { return .refused(.lineUnclear) }
    // A chip before a later run can share its first index even in the first paragraph.
    // Use the checked selection path before writing at that boundary.
    if isFirst, let run, run.before < caret, target.length > 0,
      target.location == caret - run.before
    {
      return .keysInText
    }
    if isFirst,
      (!fromZero && isAtEnd) || isFirstElement(field.element(at: ownStart), in: field)
        || beginsWithText(end, caret: caret, in: field)
    {
      return .any
    }
    return .keysOnly
  }

  /// Whether a picture or a chip without text stands between two pieces of the text to replace. It
  /// has no index, so the text reads as if the words were side by side, and typing over them takes
  /// it along. Undo knows only the text. The caller checks the deadline after the walk.
  ///
  /// A piece right in front of the text that does not say how long it is counts as one too.
  /// Nil when the field does not answer one of the questions.
  private static func hasPicture<Field: TextMarkers>(
    inside target: NSRange, caret: Int, in field: Limited<Field>
  ) -> Bool? {
    guard var edge = field.selectedMarkers?.end else { return nil }
    var position = caret
    var next: Field.Element?
    while position > target.location {
      guard let inside = field.marker(before: edge), let piece = field.element(at: inside),
        let start = field.bounds(of: piece)?.start,
        let length = field.length(from: start, to: edge)
      else { return nil }
      guard length > 0 else { return true }
      // At the first index a leaf without text is selected before the first letter.
      if position - length == target.location {
        switch leaf(before: piece, in: field) {
        case .none: break
        case .unknown: return nil
        case .leaf(let prior):
          guard let place = field.bounds(of: prior),
            let shown = field.length(from: place.start, to: place.end), shown > 0
          else { return true }
        }
      }
      if let next, position < NSMaxRange(target) {
        guard let parent = field.parent(of: piece), let nextParent = field.parent(of: next)
        else { return nil }
        if nextParent == parent {
          guard let all = field.elements(in: parent), let first = all.firstIndex(of: piece),
            let last = all.lastIndex(of: next), first < last
          else { return nil }
          if all[(first + 1)..<last].contains(where: { !field.isTextRun($0) }) { return true }
        } else {
          // One of the two is bold or in a link, so they are no neighbours in one list.
          guard case .leaf(let prior) = leaf(before: next, in: field) else { return nil }
          if prior != piece, !field.isTextRun(prior) { return true }
        }
      }
      (edge, position, next) = (start, position - length, piece)
    }
    return false
  }

  private enum Neighbour<Element> {
    case none, unknown
    case leaf(Element)
  }

  /// The last leaf of the field in front of this element.
  private static func leaf<Field: TextMarkers>(
    before piece: Field.Element, in field: Field
  ) -> Neighbour<Field.Element> {
    var element = piece
    var leaf: Field.Element?
    for _ in 0..<deepestElement where leaf == nil {
      guard element != field.ownElement else { return .none }
      guard let parent = field.parent(of: element), let first = field.firstChild(of: parent)
      else { return .unknown }
      if first != element {
        guard let all = field.elements(in: parent), let place = all.firstIndex(of: element),
          place > 0
        else { return .unknown }
        leaf = all[place - 1]
      }
      element = parent
    }
    for _ in 0..<deepestElement {
      guard let last = leaf, let children = field.children(of: last) else { return .unknown }
      guard children.count > 0 else { return .leaf(last) }
      leaf = children.last
    }
    return .unknown
  }

  /// Answers nothing once the time is over, so that a long note cannot hold the main thread.
  private final class Limited<Field: TextMarkers>: TextMarkers {
    typealias Marker = Field.Marker
    typealias Element = Field.Element

    private let field: Field
    private let deadline: ContinuousClock.Instant
    private let now: () -> ContinuousClock.Instant
    private(set) var ranOut = false

    init(
      _ field: Field, until deadline: ContinuousClock.Instant,
      now: @escaping () -> ContinuousClock.Instant
    ) {
      (self.field, self.deadline, self.now) = (field, deadline, now)
    }

    private func ask<Answer>(_ question: (Field) -> Answer?) -> Answer? {
      ranOut = ranOut || now() >= deadline
      return ranOut ? nil : question(field)
    }

    var selectedMarkers: (start: Marker, end: Marker)? { ask { $0.selectedMarkers } }
    var hasElements: Bool? { ask { $0.hasElements } }
    func paragraphStart(at marker: Marker) -> Marker? { ask { $0.paragraphStart(at: marker) } }
    func previousParagraphStart(before marker: Marker) -> Marker? {
      ask { $0.previousParagraphStart(before: marker) }
    }
    func marker(before marker: Marker) -> Marker? { ask { $0.marker(before: marker) } }
    func marker(after marker: Marker) -> Marker? { ask { $0.marker(after: marker) } }
    func length(from start: Marker, to end: Marker) -> Int? {
      ask { $0.length(from: start, to: end) }
    }
    var ownElement: Element { field.ownElement }
    func element(at marker: Marker) -> Element? { ask { $0.element(at: marker) } }
    func parent(of element: Element) -> Element? { ask { $0.parent(of: element) } }
    func firstChild(of element: Element) -> Element? { ask { $0.firstChild(of: element) } }
    func children(of element: Element) -> (count: Int, last: Element?)? {
      ask { $0.children(of: element) }
    }
    func elements(in parent: Element) -> [Element]? { ask { $0.elements(in: parent) } }
    func bounds(of element: Element) -> (start: Marker, end: Marker)? {
      ask { $0.bounds(of: element) }
    }
    func isListMark(_ element: Element) -> Bool? { ask { $0.isListMark(element) } }
    func isTextRun(_ element: Element) -> Bool { ask { $0.isTextRun(element) } == true }
  }

  /// Whether text may go in at the very start of the field.
  private static func isFree<Field: TextMarkers>(
    _ start: Field.Marker, count: Int, in field: Field
  ) -> Bool {
    let first = field.marker(after: start).flatMap { field.length(from: start, to: $0) } ?? 0
    // An empty rich editor can show one break. An empty first line shows one too, and text typed
    // there would end at the index of the next line, so the text has to go on for two steps.
    return count > max(1, first)
      ? textAround(start, in: field).map { $0.after > max(1, first) } == true
      : isAlone(start, in: field) != false
  }

  /// The last paragraph has nothing below it to join: no element follows, and the rest of the count
  /// are the hidden breaks above. Neither alone is enough. A field can hide an element, and text
  /// below can be as long as a wrong sum.
  private static func isLast<Field: TextMarkers>(
    _ end: Field.Marker, start: Field.Marker, position: Int, rest: Int, replacingText: Bool,
    in field: Field
  ) -> Bool {
    guard rest > 0 else { return true }
    guard rest <= longestWalk, hasElementBelow(end, in: field) == false,
      let hidden = hiddenBreaks(above: start, content: .text, position: position, in: field),
      hidden.contains(rest)
    else { return false }
    if rest == hidden.lowerBound { return true }
    // An empty line below adds one to the count and is one step away.
    if rest == hidden.lowerBound + 1, step(after: end, in: field) == 0 { return true }
    // The next step can also lead out of the field. For a known replacement, check whether
    // the short lines above account for the entire difference within the same time limit.
    guard replacingText else { return false }
    return hiddenBreaks(
      above: start, content: .text, position: position, verifyShortLines: true, in: field
    )?.lowerBound == rest
  }

  /// Whether another line with text, or an empty one, follows in the field. Only for the notice.
  private static func hasTextBelow<Field: TextMarkers>(_ field: Field) -> Bool {
    guard var end = field.selectedMarkers?.end, let atStart = startsParagraph(end, in: field)
    else { return false }
    // The caret of an empty line stands in front of its break.
    if atStart {
      guard let behind = field.marker(after: end) else { return false }
      end = behind
    }
    guard let start = field.previousParagraphStart(before: end),
      let ownLength = field.length(from: start, to: end),
      let next = field.marker(after: end), holds(field.element(at: next), in: field),
      let step = field.length(from: end, to: next),
      let nextStart = field.previousParagraphStart(before: next)
    else { return false }
    return step == 0 || field.length(from: nextStart, to: next) != ownLength + step
  }

  private static func holds<Field: TextMarkers>(_ element: Field.Element?, in field: Field) -> Bool
  {
    var element = element
    for _ in 0..<deepestElement {
      guard let inner = element, inner != field.ownElement else { return element != nil }
      element = field.parent(of: inner)
    }
    return false
  }

  private static func isFirstElement<Field: TextMarkers>(
    _ element: Field.Element?, in field: Field
  ) -> Bool {
    guard var element, element != field.ownElement else { return false }
    for _ in 0..<deepestElement {
      guard let parent = field.parent(of: element), field.firstChild(of: parent) == element
      else { return false }
      if parent == field.ownElement { return true }
      element = parent
    }
    return false
  }

  /// Whether the first thing in the field is the text that index zero counts from. The reported
  /// start of the paragraph can lie in front of the field, as under a title in Obsidian.
  private static func beginsWithText<Field: TextMarkers>(
    _ end: Field.Marker, caret: Int, in field: Field
  ) -> Bool {
    var element = field.ownElement
    for _ in 0..<deepestElement {
      guard let first = field.firstChild(of: element) else { return false }
      if field.isTextRun(first) {
        guard let start = field.bounds(of: first)?.start else { return false }
        return field.length(from: start, to: end) == caret
      }
      element = first
    }
    return false
  }

  /// Whether an element follows the line of the marker. A picture or a rule has no text, so no
  /// marker stops there, and its break counts only while the line above has text. A line below with
  /// text always counts. Nil where the field does not answer.
  private static func hasElementBelow<Field: TextMarkers>(
    _ marker: Field.Marker, in field: Field
  ) -> Bool? {
    guard var element = field.element(at: marker), element != field.ownElement else { return nil }
    for _ in 0..<deepestElement {
      guard let parent = field.parent(of: element), let children = field.children(of: parent)
      else { return nil }
      if let last = children.last, last != element { return true }
      guard parent != field.ownElement else { return false }
      element = parent
    }
    return nil
  }

  /// Whether the field shows nothing but the line of the marker. Nil where it does not answer.
  private static func isAlone<Field: TextMarkers>(
    _ marker: Field.Marker, in field: Field
  ) -> Bool? {
    guard var element = field.element(at: marker) else { return nil }
    for _ in 0..<deepestElement {
      guard let children = field.children(of: element) else { return nil }
      guard children.count <= 1 else { return false }
      guard element != field.ownElement else { return true }
      guard let parent = field.parent(of: element) else { return nil }
      element = parent
    }
    return nil
  }

  private static let deepestElement = 64

  static func startsParagraph<Field: TextMarkers>(
    _ marker: Field.Marker, in field: Field
  ) -> Bool? {
    field.paragraphStart(at: marker).flatMap { field.length(from: $0, to: marker) }.map { $0 == 0 }
  }

  /// The text between `marker` and the next one. A hidden break has none.
  private static func step<Field: TextMarkers>(after marker: Field.Marker, in field: Field) -> Int?
  {
    field.marker(after: marker).flatMap { field.length(from: marker, to: $0) }
  }

  /// Whether the paragraph has more text behind `end`. The next marker must be in it too: behind
  /// the last letter it is in the next paragraph, or behind an empty one.
  private static func continues<Field: TextMarkers>(
    _ end: Field.Marker, sinceStart: Int, in field: Field,
    acrossRuns: (_ next: Field.Marker, _ step: Int) -> Bool
  ) -> Bool {
    guard let next = field.marker(after: end), let step = field.length(from: end, to: next),
      step > 0, let start = field.previousParagraphStart(before: next),
      field.length(from: start, to: next) == sinceStart + step,
      let elementStart = field.paragraphStart(at: next),
      let shown = field.length(from: elementStart, to: next)
    else { return false }
    return shown > step || (shown == step && acrossRuns(next, step))
  }

  /// A marker can skip a picture. Prove that these two text runs are adjacent siblings.
  private static func followsRun<Field: TextMarkers>(
    _ current: Field.Element, at next: Field.Marker, step: Int, in field: Field
  ) -> Bool {
    guard let run = textAround(next, in: field), run.before == step, run.after > 0,
      current != run.element, field.isTextRun(current), field.isTextRun(run.element),
      let parent = field.parent(of: current), parent != field.ownElement,
      field.parent(of: run.element) == parent
    else { return false }
    guard let children = field.children(of: parent), children.last == run.element else {
      return false
    }
    if children.count == 3 {
      // A styled word can sit between a plain prefix and suffix.
      guard let first = field.firstChild(of: parent), first != current, first != run.element,
        field.isTextRun(first)
      else { return false }
    } else if children.count != 2 {
      return false
    }
    return holds(parent, in: field)
  }

  /// Paragraphs above the caret that Pim looks at. Each one takes a few questions to the browser.
  private static let longestWalk = 128

  /// "• " or "128. ". A longer one only means that Pim leaves the line alone.
  private static let longestListMark = 8

  private enum ParagraphContent { case text, empty, unknown }

  /// The least and the most breaks above that can be hidden. An empty paragraph shows as one
  /// character and hides none, and one letter looks the same. Where a list item holds a paragraph,
  /// its mark is one too, but the count leaves the break between them out.
  private static func hiddenBreaks<Field: TextMarkers>(
    above start: Field.Marker, content: ParagraphContent, position: Int,
    verifyShortLines: Bool = false,
    in field: Field
  ) -> ClosedRange<Int>? {
    var (marker, position, below) = (start, position, content)
    var (least, most) = (0, 0)
    for _ in 0..<longestWalk {
      guard position > 0 else { return least...most }
      guard let previous = field.previousParagraphStart(before: marker),
        let length = field.length(from: previous, to: marker), (1...position).contains(length),
        let before = field.marker(before: marker), let gap = field.length(from: before, to: marker)
      else { return nil }
      var above: ParagraphContent = length > 1 ? .text : .unknown
      let isBehindMark =
        gap == 0 && length <= longestListMark && isInListMark(before, in: field)
      if gap == 0, below != .empty, !isBehindMark {
        if verifyShortLines, length == 1,
          isSingleLetter(from: previous, to: before, above: marker, in: field)
        {
          above = .text
        }
        most += 1
        if below == .text, above == .text { least += 1 }
      }
      (marker, below, position) = (previous, above, position - length)
    }
    return position == 0 ? least...most : nil
  }

  private static func isSingleLetter<Field: TextMarkers>(
    from start: Field.Marker, to end: Field.Marker, above next: Field.Marker, in field: Field
  ) -> Bool {
    guard let first = textAround(start, in: field), first.before == 0, first.after == 1,
      field.isTextRun(first.element), field.isListMark(first.element) == false,
      let last = textAround(end, in: field), last.element == first.element,
      last.before == 1, last.after == 0,
      let parent = field.parent(of: first.element), parent != field.ownElement,
      let below = field.element(at: next), field.isTextRun(below),
      let other = field.parent(of: below), other != parent, other != field.ownElement
    else { return false }
    return holds(parent, in: field) && holds(other, in: field)
  }

  private static func isInListMark<Field: TextMarkers>(
    _ marker: Field.Marker, in field: Field
  ) -> Bool {
    field.element(at: marker).flatMap(field.isListMark) == true
  }

  /// The text in front of the marker and behind it in the same piece of text. Nil where the marker is
  /// set in a line or in the field, which can hold several lines.
  private static func textAround<Field: TextMarkers>(
    _ marker: Field.Marker, in field: Field
  ) -> (element: Field.Element, before: Int, after: Int)? {
    guard let element = field.element(at: marker), field.children(of: element)?.count == 0,
      let bounds = field.bounds(of: element),
      let before = field.length(from: bounds.start, to: marker),
      let after = field.length(from: marker, to: bounds.end)
    else { return nil }
    return (element, before, after)
  }

  /// Selecting by index can include a picture even when the text and NSRange read back exactly.
  /// The first letter and the caret must belong to the same text run.
  static func selectFromTextStart<Field: SelectableMarkers>(
    _ range: NSRange, in field: Field, isCurrent: () -> Bool
  ) -> Bool {
    guard let end = field.selectedMarkers?.end, let element = field.element(at: end),
      field.isTextRun(element), holds(element, in: field),
      let start = field.bounds(of: element)?.start,
      field.element(at: start) == element, field.length(from: start, to: end) == range.length,
      isCurrent()
    else { return false }
    return field.select(from: start, to: end)
  }

  static func startsInText<Field: TextMarkers>(_ range: NSRange, in field: Field) -> Bool {
    guard let selected = field.selectedMarkers, let element = field.element(at: selected.end),
      field.element(at: selected.start) == element, field.isTextRun(element),
      holds(element, in: field), let start = field.bounds(of: element)?.start,
      field.length(from: start, to: selected.start) == 0
    else { return false }
    return field.length(from: selected.start, to: selected.end) == range.length
  }

  /// An index goes to the first child without text that stands there, so a selection that Pim sets
  /// can begin at a picture or a chip in front of the word. Text and range read back as asked.
  static func startsWithoutText<Field: TextMarkers>(in field: Field) -> Bool {
    guard let selected = field.selectedMarkers, let first = field.element(at: selected.start),
      first != field.ownElement, first != field.element(at: selected.end),
      let bounds = field.bounds(of: first)
    else { return false }
    return field.length(from: bounds.start, to: bounds.end) == 0
  }

  /// Whether the field is one of Chromium. Every Chromium since 2018 names its own node number.
  /// A field that names no markers is not a web field. One that answers neither question can be.
  static func isChromium(attributes: [String]?, parameterized: [String]?) -> Bool {
    if let parameterized, !parameterized.contains(AXUIElement.markerRange) { return false }
    return attributes?.contains("ChromeAXNodeId") ?? true
  }
}

@MainActor extension AXUIElement: TextMarkers {
  static let markerRange = "AXTextMarkerRangeForUnorderedTextMarkers"

  var selectedMarkers: (start: AXTextMarker, end: AXTextMarker)? {
    guard let selected = Self.markers(of: attribute("AXSelectedTextMarkerRange").value)
    else { return nil }
    guard !CFEqual(selected.start, selected.end) else { return selected }
    // A backward drag reports its anchor first.
    return Self.markers(of: range(from: selected.start, to: selected.end))
  }

  var hasElements: Bool? { childCount.map { $0 > 0 } }

  private var childCount: Int? {
    var count: CFIndex = 0
    let status = FocusedElement.query(self) {
      AXUIElementGetAttributeValueCount(self, kAXChildrenAttribute as CFString, &count)
    }
    return switch status {
    case .success: count
    case .noValue: 0
    default: nil
    }
  }

  func paragraphStart(at marker: AXTextMarker) -> AXTextMarker? {
    let paragraph = parameterizedAttribute("AXParagraphTextMarkerRangeForTextMarker", marker)
    return Self.markers(of: paragraph.value)?.start
  }

  func previousParagraphStart(before marker: AXTextMarker) -> AXTextMarker? {
    self.marker("AXPreviousParagraphStartTextMarkerForTextMarker", for: marker)
  }

  func marker(before marker: AXTextMarker) -> AXTextMarker? {
    self.marker("AXPreviousTextMarkerForTextMarker", for: marker)
  }

  func marker(after marker: AXTextMarker) -> AXTextMarker? {
    self.marker("AXNextTextMarkerForTextMarker", for: marker)
  }

  func length(from start: AXTextMarker, to end: AXTextMarker) -> Int? {
    guard let range = range(from: start, to: end) else { return nil }
    return (parameterizedAttribute("AXLengthForTextMarkerRange", range).value as? NSNumber)?
      .intValue
  }

  var ownElement: AXUIElement { self }

  func element(at marker: AXTextMarker) -> AXUIElement? {
    Self.element(parameterizedAttribute("AXUIElementForTextMarker", marker).value)
  }

  func parent(of element: AXUIElement) -> AXUIElement? {
    Self.element(element.attribute(kAXParentAttribute).value)
  }

  func firstChild(of element: AXUIElement) -> AXUIElement? {
    Self.element(element.value(kAXChildrenAttribute, at: 0))
  }

  func children(of element: AXUIElement) -> (count: Int, last: AXUIElement?)? {
    guard let count = element.childCount else { return nil }
    guard count > 0 else { return (0, nil) }
    guard let last = Self.element(element.value(kAXChildrenAttribute, at: count - 1))
    else { return nil }
    return (count, last)
  }

  func elements(in parent: AXUIElement) -> [AXUIElement]? {
    parent.attribute(kAXChildrenAttribute).value as? [AXUIElement]
  }

  func bounds(of element: AXUIElement) -> (start: AXTextMarker, end: AXTextMarker)? {
    Self.markers(of: parameterizedAttribute("AXTextMarkerRangeForUIElement", element).value)
  }

  func isListMark(_ element: AXUIElement) -> Bool? {
    (element.attribute(kAXRoleAttribute).value as? String).map { $0 == "AXListMarker" }
  }

  func isTextRun(_ element: AXUIElement) -> Bool {
    element.attribute(kAXRoleAttribute).value as? String == kAXStaticTextRole
  }

  private static func element(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
  }

  private static func markers(of value: CFTypeRef?) -> (start: AXTextMarker, end: AXTextMarker)? {
    guard let value, CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return nil }
    let range = value as! AXTextMarkerRange
    return (AXTextMarkerRangeCopyStartMarker(range), AXTextMarkerRangeCopyEndMarker(range))
  }

  private func marker(_ name: String, for marker: AXTextMarker) -> AXTextMarker? {
    guard let found = parameterizedAttribute(name, marker).value,
      CFGetTypeID(found) == AXTextMarkerGetTypeID()
    else { return nil }
    return (found as! AXTextMarker)
  }

  func range(from start: AXTextMarker, to end: AXTextMarker) -> AXTextMarkerRange? {
    let range = parameterizedAttribute(Self.markerRange, [start, end] as CFArray).value
    guard let range, CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() else { return nil }
    return (range as! AXTextMarkerRange)
  }
}
