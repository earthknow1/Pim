import AppKit
import Carbon
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

/// A web field as Chrome 159 showed it to macOS Accessibility on 25 December 2026, with the same
/// harm where a write reached into the next paragraph.
@MainActor final class ChromePage: TextAccess, SelectableMarkers {
  /// The texts of the elements in one paragraph. A `<br>` is an element "\n", an empty paragraph
  /// holds nothing else, a line with only a picture has no text, and a text box is one paragraph with
  /// its breaks as characters. The mark of a list item is a paragraph where the item holds one too.
  typealias Paragraph = [String]
  struct Spot: Equatable {
    var paragraph = 0, element = 0, offset = 0
    /// The page set the caret between two lines of the field, not in a text.
    var isBetweenLines = false
  }

  private(set) var paragraphs: [Paragraph]
  private let isTextBox: Bool
  /// A plain text box has none to show. A `<pre>` with an editor in it has.
  var hasElements: Bool?
  /// Text of the page behind the field, which the markers walk into.
  private let textBehind: Int
  /// A label in the same line, so that the first paragraph starts in front of the field.
  var textInFront = 0
  private var start = Spot()
  private var end = Spot()
  /// A key that lands between a selection and the write.
  var afterSelection: () -> Void = {}
  /// Chromium takes the first child without text at any index, not only at zero:
  /// `AXPosition::AsLeafTextPosition`.
  var picksTextlessChild = false
  /// A chip that does not even name its place.
  var hidesTextlessBounds = false
  /// The page does not say what stands in a line.
  var hidesSiblings = false
  /// The last piece of each line is bold, so it has an element of its own around it.
  var wrapsLastPiece = false
  /// Whether Pim may trust the markers. Off, the page behaves like the version before this check.
  var checksLines = true
  var fixesEveryLine = false
  var reportsMarkerSetter = false
  var hidesMarkers = false
  var knowsElements = true
  var usesKeyboardEvents = false
  var isForDictation = false
  var hidesText = false
  private(set) var rangeCalls = 0
  var refusal: CommandStatus?
  /// How long the page takes for each question about its lines.
  var questionTime = Duration.zero
  /// How many times Pim still asks before the page has time again. Nil for as long as it is set.
  var slowChecks: Int? = 0
  private(set) var questions = 0
  enum Moment { case beforeWrite, inCheck, afterSelection, afterWrite }
  /// When the page falls silent in the next write, and for how long.
  var silence: (moment: Moment, length: Duration)?
  private(set) var silentUntil = ContinuousClock.now
  var isSilent: Bool { .now < silentUntil }
  enum MarkerSetter { case works, refuses, doesNothing, selectsPicture, startsLate, startsEarly }
  private(set) var indexedSelections: [NSRange] = []
  private(set) var markerSelections = 0
  var markerSetter = MarkerSetter.works
  /// What the page does when the caret has to go back. Nil for the same as with a word.
  var caretSetter: MarkerSetter?
  var refusesKeys = false
  /// The page moves the caret to the start of the next line after the first typed piece.
  var movesCaretToNextLine = false
  private var change: WebLine.Change<Spot>?

  var readObserver: TextReadObserver?
  let origin = UUID()
  var keyboardID = KeyboardLayout.english.rawValue

  init(_ paragraphs: [Paragraph], textBehind: Int = 0) {
    self.paragraphs = paragraphs
    self.textBehind = textBehind
    isTextBox = false
    hasElements = true
  }

  /// Typed lines can be elements of their own, with the break in front.
  init(textBox elements: String..., textBehind: Int = 0, hasElements: Bool? = false) {
    paragraphs = [elements]
    self.textBehind = textBehind
    self.hasElements = hasElements
    isTextBox = true
  }

  static func behindLabel(_ paragraphs: [Paragraph]) -> ChromePage {
    let page = ChromePage(paragraphs)
    page.textInFront = 6
    return page
  }

  var lines: [String] {
    paragraphs.flatMap { paragraph in
      paragraph == ["\n"] ? [""] : paragraph.joined().components(separatedBy: "\n")
    }
  }

  // MARK: The page

  private func isEmpty(_ paragraph: Int) -> Bool { paragraphs[paragraph] == ["\n"] }
  private func isListMark(_ paragraph: Int) -> Bool { paragraphs[paragraph] == ["• "] }
  private func length(_ paragraph: Int) -> Int { paragraphs[paragraph].joined().utf16.count }

  private var starts: [Int] {
    var next = 0
    return paragraphs.indices.map { paragraph in
      defer { next += length(paragraph) }
      return next
    }
  }
  private var text: String { paragraphs.joined().joined() }
  private var count: Int {
    text.utf16.count
      + paragraphs.indices.dropFirst().filter {
        !isEmpty($0) && !isEmpty($0 - 1) && !isListMark($0 - 1)
      }.count
  }

  private func index(_ spot: Spot) -> Int {
    starts[spot.paragraph]
      + paragraphs[spot.paragraph][..<spot.element].joined().utf16.count + spot.offset
  }

  private func spot(_ paragraph: Int, _ offset: Int, upstream: Bool = true) -> Spot {
    var left = offset
    for (element, text) in paragraphs[paragraph].enumerated() {
      let length = text.utf16.count
      let isLast = element == paragraphs[paragraph].count - 1
      if left < length || (left == length && (upstream || isLast)) {
        return Spot(paragraph: paragraph, element: element, offset: left)
      }
      left -= length
    }
    return Spot(paragraph: paragraph)
  }

  /// At index zero Chrome takes the first child, even when it has no text.
  /// At a shared index between paragraphs with text it takes the later one.
  private func spot(at index: Int, upstream: Bool = false) -> Spot {
    if index == 0, paragraphs.first?.first == "" { return Spot() }
    if picksTextlessChild, !upstream {
      var left = index
      for (paragraph, elements) in paragraphs.enumerated() {
        for (element, text) in elements.enumerated() {
          if left == 0, text.isEmpty { return Spot(paragraph: paragraph, element: element) }
          left -= text.utf16.count
        }
      }
    }
    let paragraph =
      starts.lastIndex { upstream && $0 > 0 ? $0 < index : $0 <= index } ?? 0
    return spot(paragraph, min(index - starts[paragraph], length(paragraph)), upstream: upstream)
  }

  /// The text of the caret's paragraph up to the caret.
  var textBeforeCaret: String {
    let text = paragraphs[end.paragraph].joined() as NSString
    return text.substring(to: index(end) - starts[end.paragraph])
  }

  func placeCaret(_ paragraph: Int, _ offset: Int? = nil) {
    start = spot(paragraph, offset ?? length(paragraph))
    end = start
  }

  func placeCaretBetweenLines(before paragraph: Int) {
    start = Spot(paragraph: paragraph, isBetweenLines: true)
    end = start
  }

  func select(_ paragraph: Int, _ from: Int = 0, to last: Int? = nil, _ offset: Int? = nil) {
    start = spot(paragraph, from, upstream: false)
    end = spot(last ?? paragraph, offset ?? length(last ?? paragraph))
  }

  func tripleClick(_ paragraph: Int) {
    start = Spot(paragraph: paragraph)
    end = Spot(paragraph: paragraph + 1)
  }

  func type(_ typed: String) {
    let first = paragraphs[start.paragraph]
    let last = paragraphs[end.paragraph]
    let before = first[..<start.element]
    let head = (first[start.element] as NSString).substring(to: start.offset) + typed
    let tail = (last[end.element] as NSString).substring(from: end.offset)
    let after = last[(end.element + 1)...]
    var joined = isEmpty(end.paragraph) && after.isEmpty ? [head] : before + [head + tail] + after
    // A replacement removes objects inside its selection. Leave unselected chips alone.
    if joined.count > 1, head.isEmpty, tail.isEmpty { joined.remove(at: before.count) }
    if joined.joined().isEmpty, !isTextBox { joined = ["\n"] }
    // Whatever the selection reaches joins the paragraph where it starts.
    paragraphs.replaceSubrange(start.paragraph...end.paragraph, with: [joined])
    let element = min(before.count, joined.count - 1)
    let offset = isEmpty(start.paragraph) ? 0 : head.utf16.count
    start = Spot(paragraph: start.paragraph, element: element, offset: offset)
    end = start
  }

  func replaceIndexed(_ range: NSRange, with value: String) {
    // This writer stops at the end of a paragraph, but it counts the hidden breaks above.
    let hidden = count - text.utf16.count
    let shift = NSMaxRange(range) <= length(0) ? 0 : min(hidden, range.location)
    end = spot(at: NSMaxRange(range) - shift, upstream: true)
    let start = range.length == 0 ? end : spot(at: range.location - shift)
    self.start = start
    type(value)
    // Chrome leaves the result selected.
    self.start = start
    _ = fallSilent(at: .afterWrite)
  }

  var mayWriteOverSelection: Bool {
    guard let context, context.selection.length > 0 else { return false }
    let source = (text as NSString).substring(with: context.selection)
    let snapshot = TextSnapshot(context: context, range: context.selection, text: source)
    return writer(for: snapshot, with: "x").refusal == nil
  }

  /// Whether an index that is set brings the caret back to where it stands.
  var indexIsItsOwn: Bool { spot(at: index(end)).paragraph == end.paragraph }

  // MARK: Text markers, as measured

  private(set) var selectionReads = 0
  private(set) var endpointReads = 0

  var selectedMarkers: (start: Spot, end: Spot)? {
    if start != end { selectionReads += 1 }
    return hidesMarkers ? nil : (start, end)
  }

  /// The start of each paragraph inside one paragraph of the page: a break is one of its own.
  private func breaks(in paragraph: Int) -> [Int] {
    var found = [0]
    for (offset, unit) in paragraphs[paragraph].joined().utf16.enumerated() where unit == 10 {
      found += [offset, offset + 1]
    }
    return Set(found.filter { $0 < max(1, length(paragraph)) }).sorted()
  }

  func paragraphStart(at marker: Spot) -> Spot? {
    // Bold text counts as a paragraph here, a list mark as another.
    guard isTextBox else { return Spot(paragraph: marker.paragraph, element: marker.element) }
    return spot(0, breaks(in: 0).last { $0 <= index(marker) } ?? 0, upstream: false)
  }

  func previousParagraphStart(before marker: Spot) -> Spot? {
    guard marker.paragraph < paragraphs.count else {
      return textBehind > 0 ? Spot(paragraph: paragraphs.count) : nil
    }
    let offset = index(marker) - starts[marker.paragraph]
    if let start = breaks(in: marker.paragraph).last(where: { $0 < offset }) {
      if marker.paragraph + start == 0, textInFront > 0 { return Spot(paragraph: -1) }
      return spot(marker.paragraph, start, upstream: false)
    }
    guard marker.paragraph > 0 else { return nil }
    let above = marker.paragraph - 1
    return spot(above, breaks(in: above).last ?? 0, upstream: false)
  }

  func marker(before marker: Spot) -> Spot? {
    let offset = index(marker) - starts[marker.paragraph]
    if offset > 0 { return spot(marker.paragraph, offset - 1, upstream: false) }
    // No marker stops at a picture.
    guard let above = paragraphs.indices.last(where: { $0 < marker.paragraph && length($0) > 0 })
    else { return nil }
    var found = spot(above, length(above) - (isEmpty(marker.paragraph) ? 1 : 0))
    found.isBetweenLines = marker.isBetweenLines
    return found
  }

  func marker(after marker: Spot) -> Spot? {
    let offset = index(marker) - starts[marker.paragraph]
    if offset < length(marker.paragraph) {
      var found = spot(marker.paragraph, offset + 1)
      found.isBetweenLines = marker.isBetweenLines
      return found
    }
    guard let below = paragraphs.indices.first(where: { $0 > marker.paragraph && length($0) > 0 })
    else { return Spot(paragraph: paragraphs.count, offset: textBehind > 0 ? 1 : 0) }
    return spot(below, isEmpty(below) ? 1 : 0)
  }

  /// The field, a line in it, and a piece of text or a picture in that line. A plain text box shows
  /// none of these.
  typealias Element = [Int]

  var ownElement: Element { [] }

  func element(at marker: Spot) -> Element? {
    if start != end { endpointReads += 1 }
    guard knowsElements, paragraphs.indices.contains(marker.paragraph) else { return nil }
    return marker.isBetweenLines ? ownElement : [marker.paragraph, marker.element]
  }

  /// The element around a bold piece has the name of the piece and one number more.
  private func isWrapped(_ element: Element) -> Bool {
    wrapsLastPiece && element.count == 2 && element[1] == paragraphs[element[0]].count - 1
  }

  func parent(of element: Element) -> Element? {
    if element.count == 3 { return [element[0]] }
    if isWrapped(element) { return element + [0] }
    return element.isEmpty ? nil : element.dropLast()
  }

  func firstChild(of element: Element) -> Element? { elements(in: element, asked: true)?.first }

  func children(of element: Element) -> (count: Int, last: Element?)? {
    elements(in: element, asked: true).map { ($0.count, $0.last) }
  }

  func elements(in parent: Element) -> [Element]? { elements(in: parent, asked: !hidesSiblings) }

  private func elements(in parent: Element, asked: Bool) -> [Element]? {
    guard asked else { return nil }
    if parent.count == 3 { return [parent.dropLast()] }
    guard hasElements != false, parent.count < 2 else { return [] }
    let count = parent.first.map { paragraphs[$0].count } ?? paragraphs.count
    return (0..<count).map { parent + [$0] }.map { isWrapped($0) ? $0 + [0] : $0 }
  }

  func isListMark(_ element: Element) -> Bool? { element.first.map(isListMark) }

  func isTextRun(_ element: Element) -> Bool {
    guard element.count == 2, !isListMark(element[0]) else { return false }
    let text = paragraphs[element[0]][element[1]]
    return !text.isEmpty && text != "\n" && text != "\u{FFFC}"
  }

  func bounds(of element: Element) -> (start: Spot, end: Spot)? {
    guard element.count == 2 else { return nil }
    if hidesTextlessBounds, paragraphs[element[0]][element[1]].isEmpty { return nil }
    let start = Spot(paragraph: element[0], element: element[1])
    var end = start
    end.offset = paragraphs[start.paragraph][start.element].utf16.count
    return (start, end)
  }

  func length(from start: Spot, to end: Spot) -> Int? {
    func position(_ spot: Spot) -> Int {
      if spot.paragraph < 0 { return -textInFront }
      return spot.paragraph < paragraphs.count ? index(spot) : text.utf16.count + spot.offset
    }
    return abs(position(end) - position(start))
  }

  func select(from start: Spot, to end: Spot) -> Bool {
    markerSelections += 1
    let markerSetter = start == end ? caretSetter ?? markerSetter : markerSetter
    guard markerSetter != .refuses else { return false }
    if markerSetter == .works { (self.start, self.end) = (start, end) }
    if markerSetter == .selectsPicture { (self.start, self.end) = (Spot(), end) }
    if [.startsLate, .startsEarly].contains(markerSetter) {
      // One letter off, and only for a word. A caret comes back to its place.
      let moved = markerSetter == .startsLate ? marker(after: start) : marker(before: start)
      (self.start, self.end) = (start == end ? start : moved ?? start, end)
    }
    if self.start != self.end { afterSelection() }
    return true
  }

  // MARK: Text access, with the writers that the app has

  var context: TextContext? {
    guard !isSilent else { return nil }
    return TextContext(origin: origin, selection: selection)
  }

  private var selection: NSRange {
    let (from, to) = (index(start), index(end))
    return NSRange(location: from, length: to - from)
  }

  func characterCount(in origin: UUID) -> Int? { count }

  func read(_ range: NSRange, in origin: UUID, checking: (TextContext?) -> Bool) -> String? {
    let text = text as NSString
    guard checking(context), !hidesText, range.location >= 0, NSMaxRange(range) <= text.length
    else {
      return nil
    }
    let found = text.substring(with: range)
    readObserver?.observe(origin, .text(range, found))
    return found
  }

  func paragraphStart(in origin: UUID) -> Int? {
    guard start == end, index(end) > 0,
      let length = previousParagraphStart(before: end).flatMap({ length(from: $0, to: end) })
    else { return nil }
    return AXParagraph.offset(caret: index(end), paragraphLength: length)
  }

  func select(
    _ range: NSRange, from expected: TextContext, maySelect: @MainActor () -> Bool,
    onMismatch: @MainActor (TextContext?) -> Void
  ) -> Bool {
    guard matchesContext(expected, onMismatch: onMismatch), maySelect() else { return false }
    if let change, let wordStart = change.wordStart {
      if range == change.range { return self.select(from: wordStart, to: change.end) }
      if range == change.selection {
        return self.select(from: change.selected.start, to: change.selected.end)
      }
      return false
    }
    indexedSelections.append(range)
    start = spot(at: range.location)
    end = spot(at: NSMaxRange(range))
    if let change, range == change.selection {
      _ = select(from: change.selected.start, to: change.selected.end)
    }
    if range.length > 0 { afterSelection() }
    _ = fallSilent(at: .afterSelection)
    return true
  }

  func selectKeyboard(_ id: String) -> Bool {
    keyboardID = id
    return true
  }

  func fallSilent(for length: Duration) { silentUntil = .now + length }

  private func fallSilent(at moment: Moment) -> Bool {
    guard let silence, silence.moment == moment else { return false }
    self.silence = nil
    fallSilent(for: silence.length)
    return true
  }

  private func writer(
    for snapshot: TextSnapshot, with text: String, within limit: Duration = WebLine.timeLimit
  ) -> WebLine.Writer {
    if let refusal { return .refused(refusal) }
    if fallSilent(at: .inCheck) { return .refused(.noFieldAnswer) }
    guard checksLines else { return .any }
    let start = ContinuousClock.now
    questions = 0
    let isSlow = slowChecks != 0
    slowChecks = slowChecks.map { max(0, $0 - 1) }
    let questionTime = isSlow ? WebLine.timeLimit : questionTime
    return WebLine.writer(
      for: snapshot.range, with: text, replacing: snapshot.text,
      selection: snapshot.context.selection, count: count, in: self,
      within: limit,
      now: {
        self.questions += 1
        return start + questionTime * self.questions
      })
  }

  /// The same choice as in `AccessibilityText.plan`.
  private func plan(
    for snapshot: TextSnapshot, with text: String, within limit: Duration = WebLine.timeLimit
  ) -> (writer: WebLine.Writer, change: WebLine.Change<Spot>?) {
    let writer = writer(for: snapshot, with: text, within: limit)
    if !fixesEveryLine,
      let word = WebLine.wordChange(
        snapshot, with: text, instead: writer, in: self,
        canSelectMarkers: reportsMarkerSetter)
    {
      return (.keysOnly, word)
    }
    guard fixesEveryLine,
      let change = WebLine.change(
        to: snapshot.range, with: text, replacing: snapshot.text,
        selection: snapshot.context.selection, instead: writer, in: self)
    else { return (writer, nil) }
    return (.keysOnly, change)
  }

  func mayWrite(over length: Int) -> Bool {
    guard let context else { return false }
    let range = NSRange(location: context.selection.location - length, length: length)
    return refusal(toReplace: TextSnapshot(context: context, range: range, text: "x")) == nil
  }

  func refusal(toReplace snapshot: TextSnapshot) -> CommandStatus? {
    refusal(toReplace: snapshot, with: "")
  }

  func refusal(toReplace snapshot: TextSnapshot, with text: String) -> CommandStatus? {
    plan(for: snapshot, with: text, within: WebLine.startLimit).writer.refusal
  }

  func refusal(toPasteOver context: TextContext) -> CommandStatus? {
    let selected = TextSnapshot(context: context, range: context.selection, text: "")
    return writer(for: selected, with: "").pasteRefusal(over: context.selection)
  }

  func keepsLine(_ context: TextContext) async -> Bool {
    guard let change else { return true }
    return await WebLine.keep(context.selection, of: change, in: self) { self.context == context }
  }

  func replace(
    _ snapshot: TextSnapshot, with text: FieldText, caret: CaretTarget,
    evidence: ReplacementEvidence, mayBegin: @MainActor (NSRange) -> Bool
  ) async -> WriteResult {
    let text = text.string
    _ = fallSilent(at: .beforeWrite)
    guard evidence.confirm(matches(snapshot)) else { return .notStarted }
    // The same order as in `AccessibilityText.replace`.
    let (writer, change) = plan(for: snapshot, with: text)
    self.change = change
    defer { self.change = nil }
    func keyboardWrite() async -> WriteResult {
      if let refusal = writer.keyRefusal { return .refused(refusal) }
      return await KeyboardReplacement.replace(
        snapshot, with: text, caret: caret, field: self, evidence: evidence,
        forDictation: isForDictation, textStart: writer.needsTextStart ? self : nil,
        markerOnly: change?.wordStart != nil, modifiers: { [] },
        eventSource: {
          CGEventSource(stateID: .privateState) ?? CGEventSource(stateID: .combinedSessionState)
        }, mayBegin: mayBegin,
        post: { event in
          guard !self.refusesKeys else { return false }
          if event.type == .keyDown, let typed = NSEvent(cgEvent: event)?.characters {
            self.type(event.getIntegerValueField(.keyboardEventKeycode) == 51 ? "" : typed)
            if self.movesCaretToNextLine {
              (self.start, self.end) = (
                self.spot(at: self.index(self.end)), self.spot(at: self.index(self.end))
              )
            }
          }
          return true
        })
    }
    if !writer.allowsDirect || usesKeyboardEvents {
      return await keyboardWrite()
    }
    func finish(_ direct: WriteResult) async -> WriteResult {
      if isForDictation || evidence.isHeldBack { return direct }
      return await AccessibilityText.replaceWithKeyboardFallback(
        direct, canFallback: { evidence.mayPrepare && self.matches(snapshot) },
        keyboardWrite: keyboardWrite)
    }
    if let paragraph = paragraphStart(in: origin), paragraph > 0,
      snapshot.range.location >= paragraph
    {
      return await keyboardWrite()
    }
    guard var length = evidence.measure(count, replacing: snapshot, with: text) else {
      return .sourceChanged
    }
    let placeholder =
      isForDictation
      ? DictationPlaceholder(field: self, source: snapshot, text: text, count: length.original)
      : nil
    let direct = await AccessibilityText.replaceRange(
      snapshot, with: text, caret: caret, window: textBeforeInsertionPoint,
      matches: { mayBegin(snapshot.context.selection) && evidence.confirm(self.matches($0)) },
      matchesCount: { length.stillMatches(self.count) },
      write: { range, text in
        self.rangeCalls += 1
        self.replaceIndexed(range, with: text)
        return (.success, true)
      },
      readback: { range, text, caret in
        await self.verifiedReplacement(
          origin: self.origin, range: range, text: text, caret: caret,
          expectedCharacterCount: length.expected, source: snapshot, placeholder: placeholder)?
          .snapshot
      })
    return await finish(direct)
  }
}

private let raw = "l;ylfu"
private let fixed = "สวัสดี"

struct LineCase: CustomTestStringConvertible, Sendable {
  enum Place: Sendable {
    case caret(Int, Int? = nil)
    case selected(Int, Int = 0, to: Int? = nil, Int? = nil)
    case triple(Int)
  }
  let name: String
  let page: @MainActor @Sendable () -> ChromePage
  let place: Place
  /// What Pim says where it refuses.
  let reason: CommandStatus
  var testDescription: String { name }

  init(
    _ name: String, _ page: @escaping @MainActor @Sendable () -> ChromePage, _ place: Place,
    reason: CommandStatus = .lineBelow
  ) {
    (self.name, self.page, self.place, self.reason) = (name, page, place, reason)
  }

  init(
    _ name: String, _ paragraphs: [ChromePage.Paragraph], _ place: Place, textBehind: Int = 0,
    reason: CommandStatus = .lineBelow
  ) {
    self.init(name, { ChromePage(paragraphs, textBehind: textBehind) }, place, reason: reason)
  }

  @MainActor func open() -> ChromePage {
    let page = page()
    switch place {
    case .caret(let paragraph, let offset): page.placeCaret(paragraph, offset)
    case .selected(let first, let from, let last, let to): page.select(first, from, to: last, to)
    case .triple(let paragraph): page.tripleClick(paragraph)
    }
    return page
  }

  static let boldBehind = LineCase(
    "middle line, bold behind", [["first"], [raw, " more"], ["last"]], .caret(1, 6))

  /// The word is in the only, the first or the last line, or in a plain text box, or more text of
  /// its line follows.
  static let written = [
    LineCase("only line", [[raw]], .caret(0)),
    LineCase("only line, page goes on", [[raw]], .caret(0), textBehind: 9),
    LineCase("only line, text behind the caret", [[raw + " and more"]], .caret(0, 6)),
    LineCase("last word below a picture", [[""], [raw]], .caret(1)),
    LineCase("word below a picture", [[""], [raw + " more"]], .caret(1, 6)),
    LineCase("emoji below a picture", [[""], ["🙂 " + raw + " more"]], .caret(1, 9)),
    LineCase(
      "selection next to an attachment below a picture", [[""], ["\u{FFFC}" + raw + " more"]],
      .selected(1, 1, to: 1, 7)),
    LineCase("bold word below a picture", [[""], ["x ", raw + " more"]], .caret(1, 8)),
    LineCase(
      "selection after a surrogate pair below a picture", [[""], ["🙂" + raw + " more"]],
      .selected(1, 2, to: 1, 8)),
    LineCase(
      "selection after a line break below a picture", [[""], ["🙂\n" + raw + " more"]],
      .selected(1, 3, to: 1, 9)),
    LineCase(
      "selection after CRLF below a picture", [[""], ["🙂\r\n" + raw + " more"]],
      .selected(1, 4, to: 1, 10)),
    LineCase("only line, bold", [["see ", raw]], .caret(0)),
    LineCase("only line, selected", [[raw]], .selected(0)),
    LineCase("only line behind a label", { .behindLabel([[raw]]) }, .caret(0)),
    LineCase("last line behind a label", { .behindLabel([["first"], [raw]]) }, .caret(1)),
    LineCase("last line", [["first"], ["second"], [raw]], .caret(2)),
    LineCase("last line, page goes on", [["first"], ["second"], [raw]], .caret(2), textBehind: 5),
    LineCase("one letter above, page goes on", [["x"], [raw]], .caret(1), textBehind: 1),
    LineCase("Thai letter above, page goes on", [["ก"], [raw]], .caret(1), textBehind: 1),
    LineCase("two short lines above", [["a"], ["x"], [raw]], .caret(2), textBehind: 1),
    LineCase("empty line above, page goes on", [["\n"], [raw]], .caret(1), textBehind: 1),
    LineCase("last line, bold above", [["fi", "rst"], ["see ", raw]], .caret(1)),
    LineCase("last line below an empty one", [["first"], ["\n"], [raw]], .caret(2)),
    LineCase("last line, list", [["• ", "first"], ["• ", raw]], .caret(1)),
    LineCase("last line, selected", [["first"], [raw]], .selected(1)),
    LineCase("last line, text behind", [["first"], [raw + " more"]], .caret(1, 6), textBehind: 7),
    LineCase("first line, text behind the caret", [[raw + " more"], ["two"]], .caret(0, 6)),
    LineCase(
      "middle line, text behind the caret", [["first"], [raw + " more"], ["last"]], .caret(1, 6)),
    boldBehind,
    LineCase("middle line, one letter behind", [["first"], [raw + "."], ["last"]], .caret(1, 6)),
    LineCase(
      "middle line, part of it selected", [["first"], ["see \(raw) now"], ["\n"]],
      .selected(1, 4, to: 1, 10)),
    LineCase("last line after a soft break", [["first", "\n", raw]], .caret(0)),
    LineCase("only item of a list", item(raw), .caret(1)),
    LineCase("last item of a list", item("first") + item("two") + item(raw), .caret(5)),
    LineCase("line below a list", item("first") + item("two") + [[raw]], .caret(4)),
    LineCase("text box, middle", { ChromePage(textBox: "first\n\(raw)\nlast") }, .caret(0, 12)),
    LineCase("text box, first", { ChromePage(textBox: "\(raw)\nlast") }, .caret(0, 6)),
    LineCase(
      "text box, typed lines", { ChromePage(textBox: "first", "\n" + raw, "\n", "\nlast") },
      .caret(0, 12)),
    LineCase(
      "one element with breaks",
      { ChromePage(textBox: "first\n\(raw)\nlast", hasElements: true) }, .caret(0, 12)),
    LineCase(
      "text box, last", { ChromePage(textBox: "first\n\(raw)", textBehind: 5) }, .caret(0)),
    LineCase(
      "text box, selected", { ChromePage(textBox: "first\n\(raw)\nlast") },
      .selected(0, 6, to: 0, 12)),
  ]

  /// The mark of a list item and its text, where the item holds a paragraph. Chrome shows a break
  /// between the two and leaves it out of the character count.
  private static func item(_ text: String) -> [ChromePage.Paragraph] { [["• "], [text]] }

  /// Pim cannot prove that the lines around the word stay apart.
  static let refused = [
    // The breaks behind the marks are as many as the characters below.
    LineCase("list item above an empty line", item(raw) + [["\n"]], .caret(1)),
    LineCase(
      "last list item above a line",
      ["one", "two", "three", "four", raw].flatMap(item) + [["ครับ"]], .caret(9)),
    LineCase(
      "list item above another one",
      ["one", "two", "three", "four", "five", "six", "seven", raw, "hello"].flatMap(item),
      .caret(15)),
    LineCase("first line behind a label", { .behindLabel([[raw], ["two"]]) }, .caret(0)),
    LineCase("first line", [[raw], ["two"], ["last"]], .caret(0)),
    LineCase("first line of three breaks", [["see " + raw], ["\n"], ["last"]], .caret(0)),
    LineCase("first line, selected", [[raw], ["two"]], .selected(0)),
    LineCase("first line, triple click", [[raw], ["two"]], .triple(0)),
    LineCase(
      "middle line, hidden break before more", [["first"], [raw], [" more"], ["last"]], .caret(1)),
    LineCase("middle line", [["first"], [raw], ["last"]], .caret(1)),
    LineCase("middle line, page goes on", [["first"], [raw], ["last"]], .caret(1), textBehind: 9),
    LineCase(
      "last line of text above a picture", [["first"], [raw], [""]], .caret(1),
      reason: .lineUnclear),
    LineCase("only line of text above a picture", [[raw], [""]], .caret(0), reason: .lineUnclear),
    LineCase(
      "an empty line above, a picture below", [["\n"], [raw], [""]], .caret(1),
      reason: .lineUnclear),
    LineCase("middle line above one letter", [["first"], [raw], ["Q"]], .caret(1)),
    LineCase("one letter above and below", [["x"], [raw], ["Q"]], .caret(1), textBehind: 1),
    LineCase("one letter above a trailing break", [["x"], [raw], ["\n"]], .caret(1)),
    LineCase(
      "one letter below, empty and short lines above",
      [["first"], ["\n"], ["a"], ["second"], [raw], ["Q"]], .caret(4)),
    LineCase("middle line above an empty one", [["first"], [raw], ["\n"]], .caret(1)),
    LineCase(
      "middle line between empty ones", [["first"], ["\n"], [raw], ["\n"], ["last"]], .caret(2)),
    LineCase("middle line, bold", [["first"], ["see ", raw], ["last"]], .caret(1)),
    LineCase("middle line, list", [["• ", "first"], ["• ", raw], ["• ", "last"]], .caret(1)),
    LineCase("middle line, selected", [["first"], [raw], ["last"]], .selected(1)),
    LineCase("middle line, triple click", [["first"], [raw], ["last"]], .triple(1)),
    LineCase(
      "middle line behind a label", { .behindLabel([["first"], [raw], ["last"]]) }, .caret(1)),
    LineCase(
      "two lines", [["first"], [raw], [raw], ["last"]], .selected(1, to: 2),
      reason: .singleLineOnly),
    LineCase(
      "first two lines", [[raw], [raw], ["last"]], .selected(0, to: 1),
      reason: .singleLineOnly),
    LineCase(
      "last line, selected from the line above", [["first"], [raw]], .selected(0, 5, to: 1),
      reason: .singleLineOnly),
    LineCase(
      "caret at the start of the next line", [["first"], [raw], ["last"]], .caret(2, 0),
      reason: .caretElsewhere),
  ]
}

/// What the lines around the word look like after a fix, a refusal and an Undo.
@MainActor private func fix(_ page: ChromePage) async
  -> (
    status: CommandStatus, lines: [String], beforeCaret: String, undo: CommandStatus,
    undone: [String]
  )
{
  let commands = CommandController(field: page)
  let status = await commands.perform(.layout, settings: .init())
  let (lines, beforeCaret) = (page.lines, page.textBeforeCaret)
  let undo = await commands.undo()
  return (status, lines, beforeCaret, undo, page.lines)
}

@Test(arguments: LineCase.written, [false, true]) @MainActor
func aWordIsFixedWhereTheLinesStayApart(test: LineCase, usesKeys: Bool) async {
  let page = test.open()
  page.usesKeyboardEvents = usesKeys
  let before = page.lines
  let expected = before.map { $0.replacingOccurrences(of: raw, with: fixed) }
  let found = await fix(page)
  #expect(found.status == .replaced)
  #expect(found.lines == expected)
  #expect(found.beforeCaret.hasSuffix(fixed))
  #expect(found.undo == .undone)
  #expect(found.undone == before)
  #expect(page.textBeforeCaret.hasSuffix(raw))
}

/// The first index belongs to the chip even when the caret is in another text run, and even when
/// the chip does not name its place.
@Test(arguments: ["", "chip", "nameless chip"], [false, true]) @MainActor
func aChipBeforeASplitWordStays(chip: String, usesKeys: Bool) async {
  let hasChip = !chip.isEmpty
  let parts = hasChip ? ["see ", "", "l;y", "lfu"] : ["see ", "l;y", "lfu"]
  let page = ChromePage([parts])
  page.picksTextlessChild = true
  page.hidesTextlessBounds = chip == "nameless chip"
  page.usesKeyboardEvents = usesKeys
  page.placeCaret(0)
  let found = await fix(page)
  #expect(found.status == (hasChip ? .objectInTheWay : .replaced))
  #expect(found.lines == ["see " + (hasChip ? raw : fixed)])
  #expect(found.undo == (hasChip ? .noUndo : .undone))
  if hasChip { #expect(page.paragraphs == [parts]) }
}

/// The page answers the paragraph check, then runs out of time during the sibling check.
@Test(arguments: [false, true]) @MainActor
func aPictureIsProtectedWhenTheWalkTimesOut(everyLine: Bool) async {
  let words = [raw + " ", "", "8iy["]
  let page = ChromePage([words])
  page.fixesEveryLine = everyLine
  page.questionTime = .milliseconds(6)
  page.placeCaret(0)
  let found = await fix(page)
  #expect(found.status == .noFieldAnswer)
  #expect(page.paragraphs == [words])
}

@Test @MainActor func markerFallbackCannotOverrideAPicture() async {
  let words = [raw + " ", "", "8iy["]
  let page = ChromePage([words])
  page.fixesEveryLine = true
  page.placeCaret(0)
  #expect(await fix(page).status == .objectInTheWay)
  #expect(page.paragraphs == [words])
}

/// A picture has no index, so two wrong words around it read like neighbours. Typing over both
/// would take it along, and Undo could not bring it back.
@Test(arguments: [false, true], [false, true]) @MainActor
func aPictureBetweenTwoWordsStays(isFirstLine: Bool, usesKeys: Bool) async {
  let above: [ChromePage.Paragraph] = isFirstLine ? [] : [["first"]]
  for hasPicture in [true, false] {
    let words = hasPicture ? [raw + " ", "", "8iy["] : [raw + " ", "8iy["]
    let page = ChromePage(above + [words])
    page.usesKeyboardEvents = usesKeys
    page.placeCaret(above.count)
    let found = await fix(page)
    #expect(found.status == (hasPicture ? .objectInTheWay : .replaced))
    #expect(found.lines.last == (hasPicture ? raw + " 8iy[" : fixed + " ครับ"))
    #expect(found.undo == (hasPicture ? .noUndo : .undone))
    #expect(!hasPicture || page.paragraphs == above + [words])
  }
}

/// A person can select the picture too, or the page does not say what stands between the words.
/// Neither Pim nor a Paste may then write over it, because Undo has only the letters.
@Test(
  arguments: ["selection", "bold selection", "bold word", "silent page"], [false, true]) @MainActor
func aPictureIsNotTakenAlong(way: String, usesKeys: Bool) async throws {
  for hasPicture in [true, false] {
    let words = hasPicture ? ["wm", "", "p"] : ["wm", "p"]
    let page = ChromePage([words])
    page.usesKeyboardEvents = usesKeys
    page.wrapsLastPiece = way.hasPrefix("bold")
    page.hidesSiblings = way == "silent page"
    if way.hasSuffix("selection") { page.select(0) } else { page.placeCaret(0) }
    let selected = try #require(page.context)
    let found = await fix(page)
    if way == "silent page" {
      #expect(found.status == .noFieldAnswer && page.paragraphs == [words])
    } else if hasPicture {
      #expect(found.status == .objectInTheWay && page.paragraphs == [words])
      #expect(found.undo == .noUndo)
    } else {
      #expect(found.status == .replaced && found.lines == ["ไทย"] && found.undo == .undone)
    }
    if way.hasSuffix("selection"), hasPicture {
      #expect(page.refusal(toPasteOver: selected) == .objectInTheWay)
    }
  }
}

/// Expire on the final question of the picture walk, after the preliminary writer was allowed.
@Test @MainActor func aLateAnswerAboutAPictureCannotApproveTheWriter() throws {
  let page = ChromePage([[raw + " ", "", "8iy["]])
  page.placeCaret(0)
  let selection = try #require(page.context?.selection)
  let start = ContinuousClock.now
  var queries = 0
  @MainActor func plan(expireAt: Int) -> WebLine.Writer {
    WebLine.writer(
      for: NSRange(location: 0, length: selection.location), with: fixed + " ครับ",
      replacing: raw + " 8iy[", selection: selection, count: selection.location, in: page,
      now: {
        queries += 1
        return queries >= expireAt ? start.advanced(by: WebLine.timeLimit) : start
      })
  }
  let control = plan(expireAt: .max)
  try #require(control == .refused(.lineUnclear) || control == .refused(.objectInTheWay))
  let finalQuery = queries
  queries = 0
  let late = plan(expireAt: finalQuery)
  #expect(late == .refused(.noFieldAnswer))
}

@Test(arguments: LineCase.refused) @MainActor
func aWordStaysAsItIsWhereTwoLinesCouldJoin(test: LineCase) async {
  for usesKeys in [false, true] {
    let page = test.open()
    page.usesKeyboardEvents = usesKeys
    let before = page.lines
    let found = await fix(page)
    #expect(found.status == test.reason)
    #expect(found.lines == before)
    #expect(found.undo == .noUndo)
  }
}

@Test @MainActor func aWordBetweenTwoStylesKeepsBothNeighbours() async {
  let page = ChromePage([["first"], ["see ", raw, " more"], ["last"]])
  page.placeCaret(1, 4 + raw.utf16.count)
  let before = page.lines
  let result = await fix(page)
  #expect(result.status == .replaced)
  #expect(result.lines == ["first", "see " + fixed + " more", "last"])
  #expect(result.beforeCaret == "see " + fixed)
  #expect(result.undo == .undone && result.undone == before)
  #expect(page.textBeforeCaret == "see " + raw)

  // The marker skips an empty object, but the two visible pieces are not adjacent.
  let gap = ChromePage([["first"], [raw, "", " more"], ["last"]])
  gap.placeCaret(1, raw.utf16.count)
  let original = gap.paragraphs
  #expect(await fix(gap).status == .lineUnclear)
  #expect(gap.paragraphs == original)
}

@Test @MainActor func anUnclearTextBoundaryDoesNotAllowTypingOrPaste() async throws {
  let short = ChromePage([["first"], [raw, "."], ["last"]])
  short.placeCaret(1, raw.utf16.count)
  let root = LineCase.boldBehind.open()
  var marker = try #require(root.selectedMarkers?.end)
  marker.isBetweenLines = true
  try #require(root.select(from: marker, to: marker))
  let unknown = LineCase.boldBehind.open()
  unknown.knowsElements = false
  let hidden = LineCase.boldBehind.open()
  hidden.hidesText = true
  let unsent = LineCase.boldBehind.open()
  unsent.refusesKeys = true
  let object = ChromePage([["\u{FFFC}"], [raw]], textBehind: 1)
  object.placeCaret(1, raw.utf16.count)
  let missing = ChromePage([["x"], [raw]], textBehind: 1)
  missing.knowsElements = false
  missing.placeCaret(1, raw.utf16.count)

  for (name, page) in [
    ("one letter", short), ("field marker", root), ("unknown elements", unknown),
    ("hidden source", hidden), ("refused keys", unsent),
    ("embedded object above", object), ("missing text elements", missing),
  ] {
    let before = page.lines
    let found = await fix(page)
    #expect(found.status == .lineUnclear, "\(name)")
    #expect(found.lines == before, "\(name)")
    #expect(found.undo == .noUndo, "\(name)")
  }
}

/// The stand-in does the harm that Chrome does, so the tests above can fail.
@Test(arguments: LineCase.refused) @MainActor
func theOldWriterHarmsTheLines(test: LineCase) async {
  let page = test.open()
  page.checksLines = false
  let before = page.lines
  let expected = before.map { $0.replacingOccurrences(of: raw, with: fixed) }
  let found = await fix(page)
  // With the caret in the next line, the next key lands there.
  #expect(
    found.lines != expected || !found.beforeCaret.hasSuffix(fixed) || found.undone != before)
}

/// Auto replaces the space behind the word too, so it meets the hidden break at the end of a line.
@Test(arguments: [
  ("one ", "", false), ("two ", "", false), ("two ", " more", true), ("three ", "", true),
])
@MainActor func autoKeepsTheLinesApart(line: String, behind: String, isFixed: Bool) async throws {
  let page = ChromePage(["one ", "two ", "three "].map { [$0 + ($0 == line ? behind : "")] })
  let commands = CommandController(field: page)
  let index = try #require(["one ", "two ", "three "].firstIndex(of: line))
  page.placeCaret(index, line.utf16.count)
  for key in raw + " " {
    commands.typed(String(key), layout: .english)
    page.type(String(key))
  }
  let before = page.lines
  #expect(before[index] == line + raw + " " + behind)
  #expect(commands.detect(.auto) != nil)
  #expect(await commands.acceptDetection() == (isFixed ? .replaced : .lineBelow))
  #expect(
    page.lines == (isFixed ? before.map { $0.replacingOccurrences(of: raw, with: fixed) } : before))
  #expect(await commands.undo() == (isFixed ? .undone : .noUndo))
  #expect(page.lines == before)
}

@Test(arguments: [
  ChromePage.MarkerSetter.works, .refuses, .doesNothing, .startsLate, .startsEarly,
]) @MainActor
func aMiddleWordNeedsTheMarkerSelectionToTakeEffect(setter: ChromePage.MarkerSetter) async {
  let page = ChromePage([["first"], ["I said " + raw], ["last"]])
  page.placeCaret(1)
  page.reportsMarkerSetter = true
  page.markerSetter = setter
  let before = page.lines
  let found = await fix(page)
  if setter == .works {
    #expect(found.status == .replaced && found.lines == ["first", "I said " + fixed, "last"])
    #expect(found.beforeCaret == "I said " + fixed)
    #expect(found.undo == .undone)
  } else {
    #expect(found.status == .lineBelow && found.undo == .noUndo)
  }
  #expect(page.lines == before && page.textBeforeCaret == "I said " + raw)
  #expect(page.selectedMarkers?.end.paragraph == 1 && page.context?.selection.length == 0)
}

/// One letter off, and then the caret does not come back. The next letter would replace the rest of
/// the word, so the answer has to be the warning and not only a refusal.
@Test(arguments: [ChromePage.MarkerSetter.works, .refuses, .doesNothing]) @MainActor
func lettersThatStaySelectedAreNamed(caretSetter: ChromePage.MarkerSetter) async {
  let page = ChromePage([["first"], ["I said " + raw], ["last"]])
  page.placeCaret(1)
  page.reportsMarkerSetter = true
  page.markerSetter = .startsLate
  page.caretSetter = caretSetter
  let found = await fix(page)
  let isBack = caretSetter == .works
  #expect(found.status == (isBack ? .lineBelow : .selectionLeft) && found.undo == .noUndo)
  #expect(page.context?.selection.length == (isBack ? 0 : raw.count - 1))
  #expect(page.lines == ["first", "I said " + raw, "last"])
}

@Test @MainActor func aSharedIndexInTheNextParagraphIsNotASuccessfulFix() async {
  let page = ChromePage([["first"], [raw], ["last"]])
  page.placeCaret(1)
  page.reportsMarkerSetter = true
  page.movesCaretToNextLine = true
  let result = await fix(page)
  #expect(result.status == .unverified && result.undo == .noUndo)
  #expect(page.lines == ["first", fixed, "last"])
}

/// The same word in the lines around it must stay, and so must the other pieces of its own line.
@Test(arguments: [
  LineCase("first line", [[raw], ["two"]], .caret(0)),
  LineCase("same word above and below", [[raw], [raw], [raw]], .caret(1)),
  LineCase("bold", [["first"], ["see ", raw], [raw]], .caret(1)),
  LineCase("empty line above", [["\n"], [raw], ["last"]], .caret(1)),
  LineCase("list", [["• ", "first"], ["• ", raw], ["• ", "last"]], .caret(1)),
  LineCase("emoji before", [["first"], ["🙂 " + raw], ["last"]], .caret(1)),
  LineCase("mention before", [["first"], ["@Nan", " " + raw], ["last"]], .caret(1)),
]) @MainActor
func aWordAtTheEndOfAMiddleLineKeepsTheWordsAround(test: LineCase) async throws {
  let page = test.open()
  page.reportsMarkerSetter = true
  let before = page.paragraphs
  let line = try #require(page.selectedMarkers?.end.paragraph)
  var expected = before
  let word = try #require(expected[line].last)
  expected[line].removeLast()
  expected[line].append(String(word.dropLast(raw.count)) + fixed)
  let commands = CommandController(field: page)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(page.paragraphs == expected && page.textBeforeCaret == expected[line].joined())
  #expect(page.indexedSelections.isEmpty)
  #expect(await commands.undo() == .undone)
  #expect(page.paragraphs == before && page.textBeforeCaret == before[line].joined())
}

/// Half of the word is bold, two words are wrong, or an empty line or a picture follows.
/// These stay as they were.
@Test(arguments: [
  LineCase("half bold", [["first"], ["l;y", "lfu"], ["last"]], .caret(1)),
  LineCase("two wrong words", [[raw], [raw + " " + raw], [raw]], .caret(1)),
  LineCase("empty line below", [["first"], [raw], ["\n"]], .caret(1)),
  LineCase("picture below", [["first"], [raw], [""]], .caret(1), reason: .lineUnclear),
]) @MainActor
func aWordWithoutAnOwnPieceOfTextAtTheLineEndStays(test: LineCase) async {
  let page = test.open()
  page.reportsMarkerSetter = true
  let before = page.paragraphs
  let status = await CommandController(field: page).perform(.layout, settings: .init())
  #expect(status == test.reason && page.paragraphs == before)
  #expect(page.markerSelections == 0 && page.indexedSelections.isEmpty)
}

// MARK: Every line, off until a browser has shown it

extension LineCase {
  /// More than one line, or the word of another one.
  static let stillRefused = ["two lines", "first two lines", "caret at the start of the next line"]
}

@Test @MainActor func everyLineIsOff() throws {
  let defaults = try #require(UserDefaults(suiteName: TestSettings.suite("everyLineIsOff")))
  #expect(!Preferences.fixesEveryWebLine(defaults: defaults))
}

/// What the person types next has to land behind the word, also where the line used to be refused.
@Test(arguments: LineCase.written + LineCase.refused) @MainActor
func aWordIsFixedInEveryLine(test: LineCase) async {
  let page = test.open()
  page.fixesEveryLine = true
  let before = page.lines
  let isFixed = !LineCase.stillRefused.contains(test.name)
  let commands = CommandController(field: page)
  #expect(
    await commands.perform(.layout, settings: .init()) == (isFixed ? .replaced : test.reason))
  #expect(
    page.lines == (isFixed ? before.map { $0.replacingOccurrences(of: raw, with: fixed) } : before))
  #expect(!isFixed || page.textBeforeCaret.hasSuffix(fixed))
  #expect(await commands.undo() == (isFixed ? .undone : .noUndo))
  #expect(page.lines == before)
  #expect(!isFixed || page.textBeforeCaret.hasSuffix(raw))
}

/// Pim types only when the field shows the selection in its own line. Then the caret goes back.
@Test(arguments: [ChromePage.MarkerSetter.refuses, .doesNothing]) @MainActor
func aSelectionThatStaysInTheNextLineIsNotTypedOver(setter: ChromePage.MarkerSetter) async {
  for name in ["middle line", "middle line, triple click", "middle line above an empty one"] {
    let page = LineCase.refused.first { $0.name == name }!.open()
    page.fixesEveryLine = true
    page.markerSetter = setter
    let (before, selection) = (page.lines, page.context?.selection)
    #expect(await fix(page).status == .lineBelow)
    #expect(page.lines == before)
    #expect(page.context?.selection == selection)
  }
}

@Test @MainActor func anUnsentKeyDoesNotBecomeAPaste() async {
  for test in LineCase.refused {
    let page = test.open()
    page.fixesEveryLine = true
    page.refusesKeys = true
    let before = page.lines
    // Pim has moved this selection into the last line, where a Paste is safe as well.
    let isNowSafe = test.name == "last line, selected from the line above"
    #expect(
      await fix(page).status == (isNowSafe ? .failed : test.reason), "\(test.name)")
    #expect(page.lines == before)
    if isNowSafe {
      page.type(fixed)
      #expect(page.lines == ["first", fixed])
    }
  }
}

/// A result takes several keys. The rest must not land in the next line.
@Test(arguments: [false, true]) @MainActor
func aCaretThatLeavesTheLineEndsTheWrite(movesCaret: Bool) async throws {
  let source = "we need it soon"
  let answer = "We will need the whole report soon."
  let page = ChromePage([["first"], [source], ["last"]])
  page.fixesEveryLine = true
  page.movesCaretToNextLine = movesCaret
  page.select(1)
  let commands = CommandController(field: page)
  let selection = try commands.selectedTextForAI().get()
  let status = await commands.replaceAI(selection, with: answer)
  #expect(status == (movesCaret ? .unverified : .replaced))
  #expect(page.lines.first == "first" && page.lines.last == "last" && page.lines.count == 3)
  guard !movesCaret else { return }
  #expect(page.lines[1] == answer)
  #expect(await commands.undo() == .undone)
  #expect(page.lines == ["first", source, "last"])
}

@Test @MainActor func aMiddleLineTakesPlainTextOnly() async throws {
  for (source, answer) in [
    ("see \u{FFFC} now", "See it now"), ("see it", "See it.\nNow."), ("see it", "See\tit"),
    ("see\tit", "See it"),
  ] {
    let page = ChromePage([["first"], [source], ["last"]])
    page.fixesEveryLine = true
    page.select(1)
    let commands = CommandController(field: page)
    let selection = try commands.selectedTextForAI().get()
    let reason = answer.contains("\n") ? CommandStatus.singleLineOnly : .lineBelow
    #expect(await commands.replaceAI(selection, with: answer) == reason)
    #expect(page.lines == ["first", source, "last"])
  }
}

@Test(arguments: [("note ", true), ("", false)]) @MainActor
func dictationCorrectsItselfInAMiddleLine(line: String, starts: Bool) async throws {
  let page = ChromePage([["first"], [line.isEmpty ? "\n" : line], ["last"]])
  page.fixesEveryLine = true
  page.isForDictation = true
  page.placeCaret(1, line.isEmpty ? 0 : nil)
  let voice = VoiceSession(field: page)
  let id = voice.begin(engine: .apple)
  #expect((id != nil) == starts)
  guard let id else { return }
  for heard in ["ล", "ลอง", "ลองดู", "ลองทำ"] { await voice.receive(.partial(heard), for: id) }
  await voice.receive(.final("ลองทำ"), for: id)
  #expect(page.lines == ["first", line + "ลองทำ", "last"])
  #expect(await voice.undo())
  #expect(page.lines == ["first", line, "last"])
}

/// Pim counts the breaks above the last line, and stops in a very long text.
@Test(arguments: [(100, true), (200, false)]) @MainActor
func theLastLineOfALongTextIsFixed(linesAbove: Int, isFixed: Bool) async {
  let page = ChromePage((0..<linesAbove).map { ["line \($0)"] } + [[raw]])
  page.placeCaret(linesAbove)
  let found = await fix(page)
  #expect(found.status == (isFixed ? .replaced : .lineUnclear))
  #expect(found.lines.last == (isFixed ? fixed : raw) && found.lines.count == linesAbove + 1)
}

/// The questions of one check share one time limit, and out of time counts as a no.
@Test @MainActor func aSlowNoteDoesNotHoldTheMainThread() async {
  for (time, status) in [
    (Duration.microseconds(50), CommandStatus.replaced), (.milliseconds(5), .noFieldAnswer),
  ] {
    let page = ChromePage((0..<100).map { ["line \($0)"] } + [[raw]])
    page.placeCaret(100)
    page.questionTime = time
    #expect(await fix(page).status == status)
    #expect(page.questionTime * page.questions <= WebLine.timeLimit + time * 2)
  }
  // Dictation in a slow note does not start, or it goes on.
  for time in [50, 100, 150, 200, 250, 300, 500] {
    let page = ChromePage((0..<100).map { ["line \($0)"] } + [["\n"]])
    page.placeCaret(100, 0)
    page.questionTime = .microseconds(time)
    let starts = page.mayWrite(over: 0)
    page.type(raw)
    #expect(await fix(page).status == .replaced || !starts, "\(time)")
    if time == 50 { #expect(starts) }
  }
}

/// Every answer that is missing counts as a no, in a field that is known to be one of Chromium.
@Test @MainActor func aSilentWebFieldIsLeftAlone() async {
  for name in ["only line", "middle line", LineCase.boldBehind.name] {
    let page = (LineCase.written + LineCase.refused).first { $0.name == name }!.open()
    page.hidesMarkers = true
    let before = page.lines
    #expect(await fix(page).status == .noFieldAnswer)
    #expect(page.lines == before)
  }
  // Two answers tell a plain text box. Without both, its breaks could be hidden ones.
  let box = LineCase.written.first { $0.name == "text box, middle" }!.open()
  (box.hasElements, box.knowsElements) = (nil, false)
  let before = box.lines
  #expect(await fix(box).status != .replaced)
  #expect(box.lines == before)
  // A rich editor that shows no elements still has no step behind the end of a line.
  let editor = LineCase.refused.first { $0.name == "middle line" }!.open()
  editor.hasElements = false
  #expect(await fix(editor).status == .lineBelow)
}

/// The stand-in has its own copy of the calls. These three ask the app itself, about a process that
/// is not there: it could be a page of Chromium that does not answer.
@Test @MainActor func theAppAsksBeforeItWrites() {
  let (snapshot, element) = silentField(in: .init())
  for field in [AccessibilityText(), AccessibilityText(forDictation: true)] {
    let writer = field.writer(for: snapshot, with: fixed, in: element)
    #expect(writer == .refused(.noFieldAnswer))
  }
}

/// The answer is no use unless the writers obey it. Nothing may begin, by any of them.
@Test(arguments: [false, true]) @MainActor func theAppObeysTheAnswer(forDictation: Bool) async {
  let (snapshot, element) = silentField(in: .init())
  var hasBegun = false
  let result = await AccessibilityText(forDictation: forDictation).replace(
    snapshot, with: fixed, caret: .endOfResult, in: element, evidence: .init(),
    mayBegin: { _ in
      hasBegun = true
      return false
    })
  #expect(!hasBegun)
  guard case .refused(.noFieldAnswer) = result else {
    Issue.record("\(result)")
    return
  }
}

/// Pim asks only about the app in front, so this one needs an app there and no password field.
@Test(
  .enabled(if: NSWorkspace.shared.frontmostApplication != nil && !IsSecureEventInputEnabled()))
@MainActor func theAppAsksBeforeDictationAndPaste() throws {
  let field = AccessibilityText()
  let target = AccessibilityText.Field(
    element: silentField(in: .init()).element,
    app: try #require(NSWorkspace.shared.frontmostApplication), role: kAXTextAreaRole,
    secure: false, enabled: true, selection: silentSelection)
  let context = try #require(
    FocusedElement.withInputBudget { field.context(after: .editable(target, silentSelection)) })
  let snapshot = silentField(in: context.origin).snapshot
  #expect(field.refusal(toReplace: snapshot) == .noFieldAnswer)
  #expect(field.refusal(toPasteOver: context) == .noFieldAnswer)
}

private let silentSelection = NSRange(location: 6, length: 0)

private func silentField(in origin: UUID) -> (snapshot: TextSnapshot, element: AXUIElement) {
  (
    TextSnapshot(
      context: TextContext(origin: origin, selection: silentSelection),
      range: NSRange(location: 0, length: 6), text: raw), AXUIElementCreateApplication(999_979)
  )
}

/// Pim offers Copy and Paste where it cannot read, and a Paste types over the selection too.
@Test @MainActor func aPasteMeetsTheSameLines() async {
  for test in LineCase.refused + LineCase.written.filter({ $0.name.hasPrefix("text box") }) {
    let page = test.open()
    page.hidesText = true
    let isSafe = test.name.hasPrefix("text box")
    // Without the text there is no word to name.
    let reason = test.reason == .caretElsewhere ? .lineUnclear : test.reason
    #expect(await fix(page).status == (isSafe ? .unavailable : reason), "\(test.name)")
  }
}

/// The lines, the line of the caret, and what Pim says there.
private let undoPlaces: [([String], Int, CommandStatus)] = [
  (["first", raw], 0, .caretElsewhere), (["first", raw + " x", "last"], 1, .lineBelow),
  (["first", raw + " x", ""], 2, .caretElsewhere),
]

/// Undo selects up to the caret, so it says no while the caret is in another line or at the end of
/// one with a line below. It stays ready for a caret that comes back.
@Test(arguments: undoPlaces) @MainActor
func undoWaitsForTheCaret(lines: [String], caretLine: Int, reason: CommandStatus) async {
  let page = ChromePage(lines.map { [$0.isEmpty ? "\n" : $0] })
  page.placeCaret(1, raw.utf16.count)
  let commands = CommandController(field: page)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  let corrected = page.lines
  page.placeCaret(caretLine, lines[caretLine].isEmpty ? 0 : nil)
  #expect(await commands.undo() == reason)
  #expect(page.lines == corrected)
  page.placeCaret(1, fixed.utf16.count)
  #expect(await commands.undo() == .undone)
  #expect(page.lines == lines)
}

/// Every index of a plain text box has one place, so there the caret may be anywhere.
@Test(arguments: [0, 3, 8]) @MainActor
func undoInATextBoxWorksFromAnyPlace(caret: Int) async {
  for lines in [[raw], [raw, "last"]] {
    let page = ChromePage(textBox: lines.joined(separator: "\n"))
    page.placeCaret(0, raw.utf16.count)
    let commands = CommandController(field: page)
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    page.placeCaret(0, min(caret, page.lines.joined(separator: "\n").utf16.count))
    #expect(await commands.undo() == .undone)
    #expect(page.lines == lines)
  }
}

@Test @MainActor func aWordInsideALabelledFirstLineKeepsItsRangeWriter() async {
  let page = ChromePage.behindLabel([["I ", "said wmp now"]])
  page.placeCaret(0, 10)
  page.refusesKeys = true
  page.afterSelection = { [weak page] in page?.type("x") }
  let commands = CommandController(field: page)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(page.lines == ["I said ไทย now"] && page.rangeCalls == 1)
}

/// Obsidian gives a bracket a piece of its own, and its first paragraph starts at the title.
@Test @MainActor func wordsInTwoPiecesAtTheStartOfANoteAreFixed() async {
  let page = ChromePage.behindLabel([["l;ylfu 8iy", "["]])
  page.placeCaret(0)
  let commands = CommandController(field: page)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(page.lines == ["สวัสดี ครับ"])
  #expect(await commands.undo() == .undone)
  #expect(page.lines == ["l;ylfu 8iy["])
}

/// A chip there has no index either, and typing over index zero would take it along.
@Test @MainActor func aPictureAtTheStartOfANoteStays() async {
  let page = ChromePage.behindLabel([["", "l;ylfu 8iy", "["]])
  page.placeCaret(0)
  let status = await CommandController(field: page).perform(.layout, settings: .init())
  #expect(status != .replaced && page.paragraphs.first?.first == "")
  #expect(page.lines == ["l;ylfu 8iy["])
}

@Test @MainActor func undoKeepsWhatWasTypedAfterTheWord() async {
  let page = ChromePage([["first"], [raw]])
  page.placeCaret(1)
  let commands = CommandController(field: page)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  commands.typed(" ต่อ", layout: .thai)
  page.type(" ต่อ")
  #expect(await commands.undo() == .undone)
  #expect(page.lines == ["first", raw + " ต่อ"])
}

/// An answer with a new line gets a hidden break of its own. Only the field may place it, and only
/// where no other hidden break is counted.
@Test @MainActor func anAnswerOfTwoLinesIsNotTypedIntoAParagraph() async throws {
  let keys = ChromePage([["we need it"]])
  keys.usesKeyboardEvents = true
  for (page, place, isWritten) in [
    (ChromePage([["first"], ["we need it"]]), (1, 0), false),
    (ChromePage([["we need it"], ["last"]]), (0, 0), false),
    (ChromePage([["we need it"]]), (0, 0), true),
    (keys, (0, 0), false),
    (ChromePage(textBox: "first\nwe need it"), (0, 6), true),
  ] {
    page.select(place.0, place.1)
    let before = page.lines
    let commands = CommandController(field: page)
    let selection = try commands.selectedTextForAI().get()
    let status = await commands.replaceAI(selection, with: "We need it.\nToday.")
    #expect(status == (isWritten ? .replaced : .singleLineOnly))
    #expect(
      page.lines
        == (isWritten
          ? before.flatMap { $0 == "we need it" ? ["We need it.", "Today."] : [$0] } : before))
  }
}

@Test(arguments: ["\n", "\r\n", "\u{2028}", "\u{2029}"]) @MainActor
func aMultilineAnswerBelowAPictureLeavesTheLineAlone(lineBreak: String) async throws {
  let page = ChromePage([[""], ["x hello now"]])
  page.select(1, 2, to: 1, 7)
  let commands = CommandController(field: page)
  let selection = try commands.selectedTextForAI().get()
  #expect(
    await commands.replaceAI(selection, with: "Hello" + lineBreak + "world") == .singleLineOnly)
  #expect(page.paragraphs == [[""], ["x hello now"]])
  #expect(await commands.undo() == .noUndo)
}

@Test @MainActor func aFormattedParagraphKeepsUndoForALongCluster() async throws {
  let cluster = "a" + String(repeating: "\u{0301}", count: 16)
  let page = ChromePage([[cluster + " more", " bold"]])
  page.select(0, 0, to: 0, cluster.utf16.count)
  let commands = CommandController(field: page)
  let selection = try commands.selectedTextForAI().get()
  #expect(await commands.replaceAI(selection, with: "Hello") == .replaced)
  #expect(page.lines == ["Hello more bold"])
  #expect(await commands.undo() == .undone)
  #expect(page.lines == [cluster + " more bold"])
}

/// Every place of the caret in every text of up to three of these lines.
@Test(arguments: [false, true]) @MainActor func noCaretOfAShortTextIsMissed(everyLine: Bool) {
  typealias Page = [ChromePage.Paragraph]
  let kinds: [Page] = [
    [["\n"]], [["a"]], [["abc"]], [["ab", "cd"]], [["• ", "x"]], [["a", "\n", "b"]], [[""]],
    [["• "], ["x"]], [["• "], ["\n"]],
  ]
  var texts: [Page] = []
  var longest: [Page] = [[]]
  for _ in 1...3 {
    longest = longest.flatMap { text in kinds.map { text + $0 } }
    texts += longest
  }
  for text in texts {
    for (line, elements) in text.enumerated() where elements != [""] {
      for offset in 0...(elements == ["\n"] ? 0 : elements.joined().utf16.count) {
        let page = ChromePage(text)
        page.fixesEveryLine = everyLine
        page.placeCaret(line, offset)
        let place = "\(text), line \(line), \(offset)"
        if offset > 0, page.mayWrite(over: 1) {
          #expect(page.indexIsItsOwn || everyLine, "\(place)")
        }
        if offset == 0, line > 0 {
          page.placeCaretBetweenLines(before: line)
          if page.mayWrite(over: 1) {
            #expect(page.indexIsItsOwn || everyLine, "between lines, \(place)")
          }
          page.placeCaret(line, offset)
        }
        // Dictation that starts can replace its first word, whatever its length.
        guard page.mayWrite(over: 0) else { continue }
        for word in ["l", "word"] {
          let page = ChromePage(text)
          page.fixesEveryLine = everyLine
          page.placeCaret(line, offset)
          page.type(word)
          #expect(page.mayWrite(over: word.utf16.count), "\(place), \(word)")
          #expect(page.indexIsItsOwn || everyLine, "\(place), \(word)")
        }
      }
    }
  }
}

/// The lines, the line of the caret, and whether dictation starts there.
private let dictationPlaces: [([String], Int, Bool)] = [
  (["first"], 0, true), (["first", "note "], 1, true), (["first", "note ", "last"], 0, false),
  (["first", "note ", "last"], 1, false), (["first", "note ", "last"], 2, true),
  (["first", "", "last"], 1, false), (["first", "second", ""], 2, true),
  (["first", "", ""], 2, true), (["first", "", ""], 1, false),
  // Above a signature. The empty line shows a break that is not the end of the text.
  (["", "last"], 0, false), (["", "", "last"], 0, false), (["", ""], 0, false), ([""], 0, true),
  // In a list. The first word in a new item takes the only break away.
  (["• ", "note "], 1, true), (["• ", "first", "• ", "note "], 3, true),
  (["• ", "note ", ""], 1, false), (["• ", ""], 1, false), (["• ", "first", "• ", ""], 3, false),
  (["• ", "first", ""], 2, true),
  // A line of one letter looks like an empty one.
  (["a", ""], 1, true), (["first", "", "a", ""], 3, true), (["first", "a", ""], 2, false),
]

/// A preview is replaced with every word that is heard, so dictation says no before the first one.
@Test(arguments: dictationPlaces) @MainActor
func dictationStartsOnlyWhereItCanCorrectItself(before: [String], line: Int, starts: Bool)
  async throws
{
  let page = ChromePage(before.map { [$0.isEmpty ? "\n" : $0] })
  page.isForDictation = true
  page.placeCaret(line, before[line].isEmpty ? 0 : nil)
  guard starts else {
    var failures: [VoiceSpeechError] = []
    let controller = VoiceController(
      field: page, speech: VoiceSpeechSession(), mayWrite: { true }, record: { _ in },
      statusChanged: { _ in }, failure: { failures.append($0) })
    controller.start(VoicePreferences(enabled: true, engine: .apple))
    #expect(
      !controller.isActive && failures == [line < before.count - 1 ? .lineBelow : .lineUnclear])
    // The app adds general advice only where the field gave no reason.
    #expect(controller.startFailure == failures.last)
    #expect(page.lines == before)
    return
  }
  let voice = VoiceSession(field: page)
  let id = try #require(voice.begin(engine: .apple))
  // The first word can begin with one letter, which looks like an empty line.
  for heard in ["ล", "ลอง", "ลองดู", "ลองทำ"] { await voice.receive(.partial(heard), for: id) }
  await voice.receive(.final("ลองทำ"), for: id)
  var expected = before
  expected[line] += "ลองทำ"
  #expect(page.lines == expected)
  #expect(await voice.undo())
  #expect(page.lines == before)
}

/// A page that is busy for a moment, while a preview or the last text is on its way.
@Test(arguments: [1, 3], [false, true]) @MainActor
func aSlowPageDoesNotEndDictation(slowChecks: Int, isLast: Bool) async throws {
  for page in [ChromePage(textBox: "note "), ChromePage([["first"], ["note "]])] {
    page.isForDictation = true
    page.placeCaret(page.lines.count - 1)
    let before = page.lines
    let voice = VoiceSession(field: page)
    let id = try #require(voice.begin(engine: .apple))
    await voice.receive(.partial("ลอง"), for: id)
    if !isLast { page.slowChecks = slowChecks }
    await voice.receive(.partial("ลองดู"), for: id)
    #expect(voice.isActive && voice.failure == nil)
    if isLast { page.slowChecks = slowChecks }
    await voice.receive(.final("ลองดูนะ"), for: id)
    #expect(page.lines == before.dropLast() + ["note ลองดูนะ"])
    #expect(!voice.isActive && voice.failure == nil)
    #expect(await voice.undo())
    #expect(page.lines == before)
  }
}

/// Whatever stops the dictation after the first word, the words stay and can be undone.
@Test(arguments: [false, true]) @MainActor
func aDictationThatHasToStopKeepsItsUndo(isSlow: Bool) async throws {
  let page = ChromePage(textBox: "note ")
  page.isForDictation = true
  page.placeCaret(0)
  let voice = VoiceSession(field: page, patience: .milliseconds(150))
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.partial("ลอง"), for: id)
  if isSlow { page.slowChecks = nil } else { page.refusal = .lineBelow }
  await voice.receive(.final("ลองดู"), for: id)
  #expect(page.lines == ["note ลอง"] && !voice.isActive)
  let failure = try #require(voice.failure)
  // The other notice says that nothing has changed.
  #expect(failure == (isSlow ? .fieldStoppedAnswering : .lineBelow))
  (page.slowChecks, page.refusal) = (0, nil)
  #expect(await voice.undo())
  #expect(page.lines == ["note "])
}

/// After a question that hangs, Pim asks the whole app nothing for two seconds, so it cannot read
/// the field either.
@Test(arguments: [ChromePage.Moment.beforeWrite, .inCheck], [false, true]) @MainActor
func aPageThatFallsSilentDoesNotEndDictation(moment: ChromePage.Moment, isLast: Bool) async throws {
  for page in [ChromePage(textBox: "note "), ChromePage([["first"], ["note "]])] {
    page.isForDictation = true
    page.placeCaret(page.lines.count - 1)
    let before = page.lines
    let voice = VoiceSession(field: page)
    let id = try #require(voice.begin(engine: .apple))
    await voice.receive(.partial("ลอง"), for: id)
    if !isLast { page.silence = (moment, .milliseconds(250)) }
    await voice.receive(.partial("ลองดู"), for: id)
    #expect(voice.isActive && voice.failure == nil)
    if isLast { page.silence = (moment, .milliseconds(250)) }
    await voice.receive(.final("ลองดูนะ"), for: id)
    #expect(page.lines == before.dropLast() + ["note ลองดูนะ"])
    #expect(!voice.isActive && voice.failure == nil)
    #expect(await voice.undo())
    #expect(page.lines == before)
  }
}

@Test(arguments: [ChromePage.Moment.beforeWrite, .inCheck]) @MainActor
func aPageThatStaysSilentKeepsTheUndo(moment: ChromePage.Moment) async throws {
  let page = ChromePage(textBox: "note ")
  page.isForDictation = true
  page.placeCaret(0)
  let voice = VoiceSession(field: page, patience: .milliseconds(150))
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.partial("ลอง"), for: id)
  page.silence = (moment, .milliseconds(600))
  await voice.receive(.final("ลองดู"), for: id)
  #expect(!voice.isActive && voice.failure == .fieldStoppedAnswering)
  // Nothing says that the text has changed, so an Undo that comes too early is not the last one.
  #expect(voice.canUndo)
  #expect(await !voice.undo())
  try await Task.sleep(until: page.silentUntil, clock: .continuous)
  #expect(page.lines == ["note ลอง"])
  #expect(await voice.undo())
  #expect(page.lines == ["note "])
}

/// Pim has selected a word that the speech corrects, and the page falls silent before Pim sees it.
/// The caret is not where Pim left it then, so the words cannot follow.
@Test(arguments: ["partial", "final", "partial, then final"]) @MainActor
func aCorrectionThatHangsIsNotDroppedInSilence(last: String) async throws {
  for page in [ChromePage(textBox: "note "), ChromePage([["first"], ["note "]])] {
    page.isForDictation = true
    page.usesKeyboardEvents = true
    page.placeCaret(page.lines.count - 1)
    let before = page.lines
    let voice = VoiceSession(field: page)
    let id = try #require(voice.begin(engine: .apple))
    await voice.receive(.partial("meet at too"), for: id)
    // The last one goes on while Pim sleeps between two tries, so another text than the one that
    // waited is the first to meet the new selection.
    let isShort = last == "partial, then final"
    page.silence = (.afterSelection, .milliseconds(isShort ? 90 : 250))
    let corrected = "meet at two tomorrow"
    if isShort {
      let write = Task { await voice.receive(.partial("meet at two"), for: id) }
      while !page.isSilent { await Task.yield() }
      await voice.receive(.final(corrected), for: id)
      await write.value
    } else {
      await voice.receive(last == "final" ? .final(corrected) : .partial(corrected), for: id)
    }
    #expect(page.lines == before.dropLast() + ["note meet at too"])
    #expect(!voice.isActive && voice.failure == .fieldStoppedAnswering)
    page.placeCaret(page.lines.count - 1)
    #expect(await voice.undo())
    #expect(page.lines == before)
  }
}

/// No answer says nothing about the focus. A field with a new identity would end the dictation.
@Test(
  .enabled(if: NSWorkspace.shared.frontmostApplication != nil && !IsSecureEventInputEnabled()))
@MainActor func theAppKeepsAFieldThatFallsSilent() throws {
  let app = try #require(NSWorkspace.shared.frontmostApplication)
  let pid = app.processIdentifier
  defer { FocusedElement.clearCache(for: pid) }
  let target = AccessibilityText.Field(
    element: silentField(in: .init()).element, app: app, role: kAXTextAreaRole, secure: false,
    enabled: true, selection: silentSelection)
  let access = ControlAccessCheck(
    trusted: { true }, trustedForAllApps: { true }, mayPostEvents: { true })
  try ControlAccess.$check.withValue(access) {
    let field = AccessibilityText()
    @MainActor func context() -> TextContext? {
      FocusedElement.withInputBudget { field.context(after: .editable(target, silentSelection)) }
    }
    let before = try #require(context())
    #expect(!field.isSilent)
    _ = FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
      FocusedElement.query(AXUIElementCreateApplication(pid)) { .cannotComplete }
    }
    #expect(field.isSilent)
    #expect(field.context(after: .none) == nil)
    #expect(field.isSilent)
    FocusedElement.clearCache(for: pid)
    #expect(!field.isSilent)
    #expect(context() == before)
  }
}

/// The words went out, and the page falls silent before Pim sees them.
@Test @MainActor func aPageThatFallsSilentAfterAWriteIsNamed() async throws {
  let page = ChromePage(textBox: "note ")
  page.isForDictation = true
  page.placeCaret(0)
  let voice = VoiceSession(field: page)
  let id = try #require(voice.begin(engine: .apple))
  page.silence = (.afterWrite, .seconds(1))
  await voice.receive(.partial("ลอง"), for: id)
  #expect(!voice.isActive && voice.failure == .fieldStoppedAnswering)
  #expect(page.lines == ["note ลอง"])
}

@Test @MainActor func speechAfterAnEditWaitsForASilentPage() async throws {
  let page = ChromePage(textBox: "note ")
  page.isForDictation = true
  page.placeCaret(0)
  let voice = VoiceSession(field: page)
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.partial("ลอง"), for: id)
  page.type("!")
  page.fallSilent(for: .milliseconds(250))
  voice.followCaret()
  #expect(voice.isActive)
  await voice.receive(.final("ดู"), for: id)
  #expect(page.lines == ["note ลอง!ดู"] && voice.failure == nil)
}

/// Keys that cannot go out end the dictation, not its Undo.
@Test @MainActor func aWriteThatDoesNotStartKeepsTheUndo() async throws {
  let page = ChromePage([["first"], ["note "]])
  page.isForDictation = true
  page.placeCaret(1)
  let voice = VoiceSession(field: page)
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.partial("ลอง"), for: id)
  page.refusesKeys = true
  await voice.receive(.final("ลองดู"), for: id)
  #expect(!voice.isActive && voice.failure == nil)
  #expect(page.lines == ["first", "note ลอง"])
  page.refusesKeys = false
  #expect(await voice.undo())
  #expect(page.lines == ["first", "note "])
}

@Test @MainActor func onlyChromiumIsAsked() {
  let web = ["AXStringForRange", AXUIElement.markerRange]
  let chrome = ["AXRole", "ChromeAXNodeId"]
  #expect(WebLine.isChromium(attributes: chrome, parameterized: web))
  #expect(!WebLine.isChromium(attributes: ["AXRole"], parameterized: web))
  #expect(!WebLine.isChromium(attributes: nil, parameterized: ["AXStringForRange"]))
  // A field that does not answer can be one of Chromium.
  #expect(WebLine.isChromium(attributes: nil, parameterized: web))
  #expect(WebLine.isChromium(attributes: chrome, parameterized: nil))
}

/// Every selection in every text of two or three of these lines. Typing over one that reaches into
/// another line joins the two. A picture inside the selection is a part of it.
@Test @MainActor func noSelectionOfTwoLinesIsTypedOver() {
  let kinds: [ChromePage.Paragraph] = [["\n"], ["a"], ["ab", "cd"], [""]]
  let pairs = kinds.flatMap { a in kinds.map { [a, $0] } }
  for text in pairs + pairs.flatMap({ pair in kinds.map { pair + [$0] } }) {
    func offsets(_ line: Int) -> ClosedRange<Int> {
      0...(text[line] == ["\n"] ? 0 : text[line].joined().utf16.count)
    }
    for first in text.indices {
      for last in first..<text.count where !text[first...last].contains([""]) {
        for (from, to) in offsets(first).flatMap({ from in offsets(last).map { (from, $0) } }) {
          let page = ChromePage(text)
          page.select(first, from, to: last, to)
          guard page.mayWriteOverSelection else { continue }
          #expect(first == last && page.indexIsItsOwn, "\(text), \(first):\(from) to \(last):\(to)")
        }
      }
    }
  }
}

/// The indexed selection echoes the right range and text even as it includes the picture.
@Test @MainActor func indexZeroSelectsThePicture() throws {
  let page = ChromePage([[""], [raw + " more"]])
  page.placeCaret(1, 6)
  let range = NSRange(location: 0, length: 6)
  let context = try #require(page.context)
  try #require(page.select(range, from: context))
  #expect(page.context?.selection == range && page.read(range, in: page.origin) == raw)
  #expect(page.selectedMarkers?.start.paragraph == 0)
  let selected = try #require(page.context)
  #expect(page.refusal(toPasteOver: selected) == .lineUnclear)
  page.type(fixed)
  #expect(page.paragraphs == [[fixed + " more"]])
}

@Test(arguments: [false, true], [false, true]) @MainActor
func aPictureIsNeverSelectedByIndexDuringLayoutOrUndo(selected: Bool, everyLine: Bool) async {
  for runs in [[raw + " more"], [raw, " more"], [raw]] {
    let page = ChromePage([[""], runs])
    page.fixesEveryLine = everyLine
    if selected { page.select(1, 0, to: 1, 6) } else { page.placeCaret(1, 6) }
    let commands = CommandController(field: page)
    #expect(await commands.perform(.layout, settings: .init()) == .replaced)
    #expect(page.paragraphs == [[""], runs.map { $0.replacingOccurrences(of: raw, with: fixed) }])
    #expect(page.textBeforeCaret == fixed && page.context?.selection.length == 0)
    #expect(await commands.undo() == .undone)
    #expect(page.paragraphs == [[""], runs])
    #expect(page.textBeforeCaret == raw && page.context?.selection.length == 0)
    #expect(!page.indexedSelections.contains { $0.location == 0 })
    #expect(page.markerSelections >= (selected ? 1 : 2))
  }
}

@Test @MainActor func aProvenTextStartNeedsOnlyOnePairOfEndpointReads() async {
  let page = ChromePage([[""], [raw + " more"]])
  page.placeCaret(1, 6)
  let commands = CommandController(field: page)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(page.paragraphs == [[""], [fixed + " more"]])
  #expect(page.selectionReads == 1 && page.endpointReads == 2)
  #expect(await commands.undo() == .undone)
  #expect(page.paragraphs == [[""], [raw + " more"]])
  #expect(page.selectionReads == 2 && page.endpointReads == 4)
}

@Test(arguments: [ChromePage.MarkerSetter.refuses, .doesNothing, .selectsPicture], [false, true])
@MainActor func aMissingOrWrongTextMarkerCannotCostAPicture(
  setter: ChromePage.MarkerSetter, undo: Bool
) async throws {
  let page = ChromePage([[""], [raw + " more"]])
  page.placeCaret(1, 6)
  let commands = CommandController(field: page)
  if undo { try #require(await commands.perform(.layout, settings: .init()) == .replaced) }
  let before = page.paragraphs
  page.markerSetter = setter
  let result = undo ? await commands.undo() : await commands.perform(.layout, settings: .init())
  #expect(result == .lineUnclear)
  #expect(page.paragraphs == before)
  #expect(!page.indexedSelections.contains { $0.location == 0 })
  #expect(page.context?.selection == NSRange(location: 6, length: 0))
  #expect(commands.hasUndo == undo)
}

@Test(arguments: ["next", "\n", ""]) @MainActor
func aBreakBelowTheLastWordUnderAPictureMustStillBeProved(_ below: String) async {
  let page = ChromePage([[""], [raw], [below]])
  page.placeCaret(1, 6)
  let before = page.paragraphs
  let result = await fix(page)
  #expect(result.status == (below.isEmpty ? .lineUnclear : .lineBelow))
  #expect(page.paragraphs == before && page.indexedSelections.isEmpty && page.markerSelections == 0)
  #expect(result.undo == .noUndo)
}
