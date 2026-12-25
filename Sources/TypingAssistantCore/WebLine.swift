import ApplicationServices
import Foundation

/// The text markers of a web field. They know the paragraph where an index does not.
@MainActor protocol TextMarkers {
  associatedtype Marker
  associatedtype Element: Equatable

  var selectedMarkers: (start: Marker, end: Marker)? { get }
  /// Whether the field shows the elements inside it. A plain text box has none to show.
  var hasElements: Bool? { get }
  /// The position inside the text of one element, which starts again at 0 in the next element.
  func index(of marker: Marker) -> Int?
  func paragraphStart(at marker: Marker) -> Marker?
  func previousParagraphStart(before marker: Marker) -> Marker?
  func marker(before marker: Marker) -> Marker?
  func marker(after marker: Marker) -> Marker?
  /// Counts the text that the field shows, so a hidden break has no length.
  func length(from start: Marker, to end: Marker) -> Int?
  /// The elements around the marker in this field, the inner one first. Nil outside the field.
  func elements(around marker: Marker) -> [Element]?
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
    case refused(CommandStatus)

    var allowsDirect: Bool { self == .any || self == .rangeOnly }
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
    let writer = decide(
      for: target, with: text, replacing: source, selection: selection, count: count, in: field)
    return field.ranOut ? .refused(.noFieldAnswer) : writer
  }

  private static func decide<Field: TextMarkers>(
    for target: NSRange, with text: String, replacing source: String, selection: NSRange,
    count: Int?, in field: Field
  ) -> Writer {
    let caret = NSMaxRange(selection)
    guard let count, let selected = field.selectedMarkers, caret <= count
    else { return .refused(.noFieldAnswer) }
    let end = selected.end
    let isAtEnd = caret == count
    // A plain text box shows its breaks as characters, so every index in it has one place.
    if field.hasElements == false, isAtEnd || step(after: end, in: field).map({ $0 > 0 }) == true {
      return .any
    }
    guard NSMaxRange(target) <= caret else { return .refused(.caretElsewhere) }
    guard caret > 0 else {
      return isFree(end, count: count, in: field) ? .any : .refused(.lineBelow)
    }
    guard let ownStart = field.previousParagraphStart(before: end),
      let sinceStart = field.length(from: ownStart, to: end), sinceStart > 0
    else { return .refused(.noFieldAnswer) }
    // The paragraph of a field in a line of text can start in front of the field.
    let ownLength = min(sinceStart, caret)
    let isFirst = ownLength == caret
    let breaksLine = text.contains(where: \.isNewline)

    // Text that goes on in one element shows its breaks as characters too.
    if isText(before: end, at: caret, in: field),
      isAtEnd ? !hasMore(behind: end, in: field) : isText(after: end, at: caret, in: field)
    {
      // A new line in the only paragraph of a rich editor has a hidden break.
      return breaksLine && isFirst ? .rangeOnly : .any
    }

    // From here on the field is a rich editor, or it cannot be told from one.
    let position = caret - ownLength
    guard !breaksLine, !source.contains(where: \.isNewline), target.location >= position
    else { return .refused(NSMaxRange(target) == caret ? .singleLineOnly : .caretElsewhere) }
    guard let atStart = startsParagraph(end, in: field) else { return .refused(.noFieldAnswer) }
    if atStart {
      // The text is in the line above the caret, at the same index.
      guard target.length == 0 || selection.length > 0 else { return .refused(.caretElsewhere) }
      // Dictation into a new last line. An empty paragraph shows one break, and the first word can
      // add a hidden one above it. The whole walk has to work now, because it follows every word.
      let rest = count - caret - 1
      guard target.length == 0, selection.length == 0,
        let below = field.marker(after: end), !hasMore(behind: below, in: field),
        rest < longestWalk,
        let hidden = hiddenBreaks(above: end, hasText: false, position: caret, in: field),
        hidden.lowerBound == rest
      else { return .refused(.lineBelow) }
      return .keysOnly
    }
    if !isFirst, target.location == position {
      // The writers take the letter before a leading mark along, here from another paragraph.
      guard source.unicodeScalars.first?.properties.generalCategory != .nonspacingMark,
        // A selection can start behind the last letter of the paragraph above, at the same index.
        target != selection || startsParagraph(selected.start, in: field) == true
      else { return .refused(.singleLineOnly) }
    }
    guard
      continues(end, sinceStart: sinceStart, in: field)
        || isLast(end, start: ownStart, position: position, rest: count - caret, in: field)
    else { return .refused(.lineBelow) }
    return isFirst ? .any : .keysOnly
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
    func index(of marker: Marker) -> Int? { ask { $0.index(of: marker) } }
    func paragraphStart(at marker: Marker) -> Marker? { ask { $0.paragraphStart(at: marker) } }
    func previousParagraphStart(before marker: Marker) -> Marker? {
      ask { $0.previousParagraphStart(before: marker) }
    }
    func marker(before marker: Marker) -> Marker? { ask { $0.marker(before: marker) } }
    func marker(after marker: Marker) -> Marker? { ask { $0.marker(after: marker) } }
    func length(from start: Marker, to end: Marker) -> Int? {
      ask { $0.length(from: start, to: end) }
    }
    func elements(around marker: Marker) -> [Element]? { ask { $0.elements(around: marker) } }
  }

  /// Whether text may go in at the very start of the field.
  private static func isFree<Field: TextMarkers>(
    _ start: Field.Marker, count: Int, in field: Field
  ) -> Bool {
    let next = field.marker(after: start)
    let first = next.flatMap { field.length(from: start, to: $0) } ?? 0
    // An empty rich editor can show one break.
    guard count > max(1, first) else {
      return !hasMore(behind: start, in: field)
        && next.map { !hasMore(behind: $0, in: field) } != false
    }
    // An empty first line shows one break too, and text typed there would end at the index of the
    // next line. So the text has to go on for two steps.
    guard let next else { return false }
    return isText(after: start, at: 0, in: field) && isText(after: next, at: first, in: field)
  }

  /// The last paragraph has nothing below it to join: the rest of the count are the hidden breaks
  /// above.
  private static func isLast<Field: TextMarkers>(
    _ end: Field.Marker, start: Field.Marker, position: Int, rest: Int, in field: Field
  ) -> Bool {
    if rest > 0 {
      guard rest <= longestWalk,
        let hidden = hiddenBreaks(above: start, hasText: true, position: position, in: field),
        hidden.contains(rest),
        // One line of one letter above can leave one break in doubt. Below, only an empty line adds
        // no more than that, and it is one step away.
        rest == hidden.lowerBound
          || (rest == hidden.lowerBound + 1 && step(after: end, in: field) == 0)
      else { return false }
    }
    return !hasMore(behind: end, in: field)
  }

  /// Whether the next marker is in another element of the field. A line that holds only a picture
  /// adds nothing to the count. Chromium has not been asked about one yet, so no answer says no.
  private static func hasMore<Field: TextMarkers>(
    behind end: Field.Marker, in field: Field
  ) -> Bool {
    guard let next = field.marker(after: end),
      let element = field.elements(around: next)?.first
    else { return false }
    return field.elements(around: end)?.contains(element) != true
  }

  private static func startsParagraph<Field: TextMarkers>(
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
    _ end: Field.Marker, sinceStart: Int, in field: Field
  ) -> Bool {
    guard let next = field.marker(after: end), let step = field.length(from: end, to: next),
      step > 0, let start = field.previousParagraphStart(before: next),
      field.length(from: start, to: next) == sinceStart + step,
      let elementStart = field.paragraphStart(at: next),
      let shown = field.length(from: elementStart, to: next)
    else { return false }
    return shown > step
  }

  /// Paragraphs above the caret that Pim looks at. Each one takes a few questions to the browser.
  private static let longestWalk = 128

  /// The least and the most breaks above that can be hidden. An empty paragraph shows as one
  /// character and hides none, and one letter looks the same. `hasText` is about the paragraph at
  /// `start`.
  private static func hiddenBreaks<Field: TextMarkers>(
    above start: Field.Marker, hasText: Bool, position: Int, in field: Field
  ) -> ClosedRange<Int>? {
    var (marker, position) = (start, position)
    // Nil is a paragraph of one character.
    var hasText: Bool? = hasText
    var (least, most) = (0, 0)
    for _ in 0..<longestWalk {
      guard position > 0 else { return least...most }
      guard let previous = field.previousParagraphStart(before: marker),
        let length = field.length(from: previous, to: marker), (1...position).contains(length),
        let before = field.marker(before: marker), let gap = field.length(from: before, to: marker)
      else { return nil }
      let above: Bool? = length > 1 ? true : nil
      if gap == 0, hasText != false {
        most += 1
        if hasText == true, above == true { least += 1 }
      }
      (marker, hasText, position) = (previous, above, position - length)
    }
    return position == 0 ? least...most : nil
  }

  /// Whether the element of `marker` holds all the text before it: its own index is then the index
  /// in the field, and the character before is in the same text.
  private static func isText<Field: TextMarkers>(
    before marker: Field.Marker, at index: Int, in field: Field
  ) -> Bool {
    guard field.index(of: marker) == index, let before = field.marker(before: marker),
      let length = field.length(from: before, to: marker), length > 0
    else { return false }
    return field.index(of: before) == index - length
  }

  private static func isText<Field: TextMarkers>(
    after marker: Field.Marker, at index: Int, in field: Field
  ) -> Bool {
    guard field.index(of: marker) == index, let after = field.marker(after: marker),
      let length = field.length(from: marker, to: after), length > 0
    else { return false }
    return field.index(of: after) == index + length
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

  var hasElements: Bool? {
    var count: CFIndex = 0
    let status = FocusedElement.query(self) {
      AXUIElementGetAttributeValueCount(self, kAXChildrenAttribute as CFString, &count)
    }
    return switch status {
    case .success: count > 0
    case .noValue: false
    default: nil
    }
  }

  func index(of marker: AXTextMarker) -> Int? {
    (parameterizedAttribute("AXIndexForTextMarker", marker).value as? NSNumber)?.intValue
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

  func elements(around marker: AXTextMarker) -> [AXUIElement]? {
    func element(_ value: CFTypeRef?) -> AXUIElement? {
      guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
      return unsafeDowncast(value, to: AXUIElement.self)
    }
    var found: [AXUIElement] = []
    var next = element(parameterizedAttribute("AXUIElementForTextMarker", marker).value)
    while let inner = next, found.count < 64 {
      if CFEqual(inner, self) { return found }
      found.append(inner)
      next = element(inner.attribute(kAXParentAttribute).value)
    }
    return nil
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

  private func range(from start: AXTextMarker, to end: AXTextMarker) -> AXTextMarkerRange? {
    let range = parameterizedAttribute(Self.markerRange, [start, end] as CFArray).value
    guard let range, CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() else { return nil }
    return (range as! AXTextMarkerRange)
  }
}
