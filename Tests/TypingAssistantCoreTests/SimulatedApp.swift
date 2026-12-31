import AppKit

@testable import TypingAssistant
@testable import TypingAssistantCore

/// The same seed always gives the same numbers.
struct SeededRandom: RandomNumberGenerator {
  private var state: UInt64
  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var mixed = state
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }

  mutating func pick<Value>(_ values: [Value]) -> Value {
    values[Int.random(in: 0..<values.count, using: &self)]
  }

  /// The number behind each value says how often it comes.
  mutating func pick<Value>(weighted values: [(Value, Int)]) -> Value {
    var left = Int.random(in: 0..<values.reduce(0) { $0 + $1.1 }, using: &self)
    for (value, weight) in values {
      if left < weight { return value }
      left -= weight
    }
    return values[0].0
  }

  mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
}

/// Who put a piece of text into a field.
enum TextAuthor: Equatable {
  case start, user, app
  case pim(Int)

  var command: Int? { if case .pim(let number) = self { number } else { nil } }
}

struct TextUnit {
  let id: Int
  let value: UInt16
  let author: TextAuthor
}

extension Collection where Element == TextUnit {
  var string: String { String(decoding: map(\.value), as: UTF16.self) }
}

/// How an app answers. Everything here was seen in a real app or is one step away from it.
struct AppHabits: Equatable {
  /// How Pim can change the text.
  enum Way: String, CaseIterable {
    /// AXReplaceRangeWithText, as in Chromium and WebKit.
    case range
    /// AXSelectedText, as in AppKit.
    case selectedText
    /// Readable, and only keys change it.
    case keys
    /// As `keys`, and it refuses a new selection over AX.
    case arrowKeys
    /// The insertion point is hidden. Copy and Paste work.
    case hidden
    /// As `hidden`, in an ordinary text field, so typed text can be repaired with Backspace.
    case blind
    /// A terminal that hides its cursor. Only typed text can be repaired.
    case prompt
    /// Terminal and iTerm2 show their cursor.
    case terminal

    var showsText: Bool { self != .hidden && self != .blind && self != .prompt }
    var allowsRetype: Bool { self == .blind || self == .prompt }
    var isTerminal: Bool { self == .prompt || self == .terminal }
  }

  enum Reply: String, CaseIterable {
    case honest
    /// Refuses the AX write and changes nothing. Pim may type instead.
    case refuses
    /// Says no and has changed the text.
    case deniesAndWrites
    /// Says yes and changes nothing.
    case agreesAndDrops
    /// Never says anything, with and without a change.
    case silentAndWrites
    case silentAndDrops

    var writes: Bool { self == .honest || self == .deniesAndWrites || self == .silentAndWrites }
  }

  /// What counts as one position.
  enum Units: String, CaseIterable { case utf16, emojiAsOne, lineBreakAsOne, clusterAsOne }

  enum Count: String, CaseIterable { case exact, missing, clusters, onePast, lagging }

  var way = Way.selectedText
  var reply = Reply.honest
  var units = Units.utf16
  var count = Count.exact
  /// Questions that Pim asks before the change shows in the AX tree.
  var publishesAfter = 0
  /// Questions before the app handles a key or a write.
  var handlesAfter = 0
  /// Questions before a notification leaves the app. Nil: it sends none.
  var notifiesAfter: Int? = 0
  var keepsResultSelected = false
  /// A web editor shows a space at the end of a line as a no-break space.
  var usesNoBreakSpace = false
  /// A line break appears behind the text after the first change.
  var addsLineBreak = false
  /// ⇧← goes over one scalar instead of one letter with its marks.
  var arrowsSplitClusters = false
  /// Clears the clipboard first and publishes the text later.
  var copiesInTwoSteps = false
  /// A password field that does not ask macOS for secure input.
  var hidesSecureInput = false
  /// ⌘C with nothing selected copies the line, as in a code editor.
  var copiesLine = false

  var difference: String {
    let plain = Self()
    var parts = [way.rawValue]
    if reply != plain.reply { parts.append("reply \(reply.rawValue)") }
    if units != plain.units { parts.append("units \(units.rawValue)") }
    if count != plain.count { parts.append("count \(count.rawValue)") }
    if publishesAfter != 0 { parts.append("shows a change after \(publishesAfter) questions") }
    if handlesAfter != 0 { parts.append("handles input after \(handlesAfter) questions") }
    if let notifiesAfter {
      if notifiesAfter != 0 { parts.append("notifies after \(notifiesAfter) questions") }
    } else {
      parts.append("sends no notifications")
    }
    if keepsResultSelected { parts.append("keeps the result selected") }
    if usesNoBreakSpace { parts.append("no-break space at the end") }
    if addsLineBreak { parts.append("adds a line break") }
    if arrowsSplitClusters { parts.append("arrows split clusters") }
    if copiesInTwoSteps { parts.append("copies in two steps") }
    if copiesLine { parts.append("copies the line without a selection") }
    if hidesSecureInput { parts.append("password fields without secure input") }
    return parts.joined(separator: ", ")
  }
}

/// A text field of a simulated app: its true text, and what the AX tree shows of it for now.
@MainActor final class SimulatedField {
  struct Edit {
    let author: TextAuthor
    let place: Int
    let removed: [TextUnit]
    let inserted: [TextUnit]
    let selection: NSRange
  }

  /// The text as the AX tree shows it, with the true position behind every shown one.
  struct Shown {
    var text = ""
    var selection = NSRange()
    var places = [0]
    var unreadable = IndexSet()
    var count: Int?
    var version = 0

    /// The same position can belong to two true ones. The first is the start of a unit.
    func shown(_ place: Int) -> Int { places.firstIndex { $0 >= place } ?? places.count - 1 }

    func place(_ shown: Int) -> Int { places[min(max(0, shown), places.count - 1)] }

    func place(_ range: NSRange) -> NSRange {
      let start = place(range.location)
      return NSRange(location: start, length: place(NSMaxRange(range)) - start)
    }
  }

  let name: String
  private(set) var element: AXUIElement
  private let pid: pid_t
  let habits: AppHabits
  private(set) var units: [TextUnit]
  private(set) var selection: NSRange
  /// Pim, when the text that is selected now is not what the user selected.
  private(set) var selectedBy = TextAuthor.user
  var isPassword = false
  /// A web editor can put a new element in the place of the old one.
  private(set) var node = 0
  private(set) var edits: [Edit] = []
  /// Counts every change. `disturbed` is the last one that Pim did not make.
  private(set) var version = 0
  private(set) var disturbed = 0
  private(set) var shown = Shown()
  private var waiting: [(due: Int, shown: Shown)] = []
  private var lastID: Int
  /// Shows nothing new until this question.
  var frozenUntil = 0

  init(_ name: String, pid: pid_t, text: String, selection: NSRange, habits: AppHabits) {
    self.name = name
    self.pid = pid
    self.habits = habits
    element = AXUIElementCreateApplication(pid)
    units = text.utf16.enumerated().map { TextUnit(id: $0, value: $1, author: .start) }
    lastID = units.count
    self.selection = Self.whole(selection, in: text)
    shown = show()
  }

  var string: String { units.string }

  /// The text as it was after this edit.
  func units(afterEdit index: Int) -> [TextUnit] {
    var units = units
    for edit in edits[(index + 1)...].reversed() {
      units.replaceSubrange(edit.place..<edit.place + edit.inserted.count, with: edit.removed)
    }
    return units
  }

  // MARK: The true text

  /// A range that is replaced away from the caret leaves the caret in its text. Whoever types or
  /// replaces the selection takes it along.
  func replace(
    _ range: NSRange, with text: String, by author: TextAuthor, isTyped: Bool = true,
    takesCaret: Bool = true
  ) {
    let start = min(range.location, units.count)
    let bounds = start..<min(NSMaxRange(range), units.count)
    let inserted = text.utf16.map { value in
      lastID += 1
      return TextUnit(id: lastID, value: value, author: author)
    }
    edits.append(
      Edit(
        author: author, place: start, removed: Array(units[bounds]), inserted: inserted,
        selection: selection))
    units.replaceSubrange(bounds, with: inserted)
    let end = start + inserted.count
    if author == .app || !takesCaret {
      selection = moved(selection, over: bounds, by: inserted.count - bounds.count)
    } else if habits.way != .prompt || selection.length == 0 {
      // A terminal keeps its highlighted output while a person types.
      selection = NSRange(location: end, length: 0)
      if habits.keepsResultSelected, !isTyped, author.command != nil, !inserted.isEmpty {
        selection = NSRange(location: start, length: inserted.count)
        selectedBy = .app
      } else {
        selectedBy = author
      }
    }
    if habits.usesNoBreakSpace, let last = units.last, last.value == 0x20 {
      units[units.count - 1] = TextUnit(id: last.id, value: 0xA0, author: last.author)
    }
    changed(by: author)
  }

  private func moved(_ range: NSRange, over edited: Range<Int>, by growth: Int) -> NSRange {
    if range.location >= edited.upperBound {
      return NSRange(location: range.location + growth, length: range.length)
    }
    if NSMaxRange(range) <= edited.lowerBound { return range }
    return NSRange(location: min(range.location, edited.lowerBound), length: 0)
  }

  /// The ⌘Z of the app: exactly the last change, whoever made it.
  func undoLastEdit(by author: TextAuthor) {
    guard let last = edits.last, last.author != .app else { return }
    let bounds = last.place..<last.place + last.inserted.count
    let removed = Array(units[bounds])
    units.replaceSubrange(bounds, with: last.removed)
    edits.append(
      Edit(
        author: author, place: last.place, removed: removed, inserted: last.removed,
        selection: selection))
    selection = last.selection
    selectedBy = .user
    changed(by: author)
  }

  func select(_ range: NSRange, by author: TextAuthor) {
    let length = units.count
    let start = min(range.location, length)
    selection = Self.whole(
      NSRange(location: start, length: min(range.length, length - start)), in: string)
    selectedBy = author
    changed(by: author)
  }

  /// A text view never puts an end of the selection between a letter and its marks.
  static func whole(_ range: NSRange, in text: String) -> NSRange {
    let text = text as NSString
    func start(_ place: Int) -> Int {
      place > 0 && place < text.length
        ? text.rangeOfComposedCharacterSequence(at: place).location : place
    }
    let first = start(range.location)
    guard range.length > 0 else { return NSRange(location: first, length: 0) }
    let last = NSMaxRange(range)
    let end =
      last > 0 && last < text.length && start(last) != last
      ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: last)) : last
    return NSRange(location: first, length: end - first)
  }

  // MARK: Keys

  func left(extending: Bool, by author: TextAuthor) {
    if !extending, selection.length > 0 {
      return select(NSRange(location: selection.location, length: 0), by: author)
    }
    guard selection.location > 0 else { return }
    let text = string as NSString
    let step =
      habits.arrowsSplitClusters
      ? NSRange(location: selection.location - 1, length: 1)
      : text.rangeOfComposedCharacterSequence(at: selection.location - 1)
    let range = NSRange(
      location: step.location, length: extending ? NSMaxRange(selection) - step.location : 0)
    if habits.arrowsSplitClusters {
      selection = range
      selectedBy = author
      changed(by: author)
    } else {
      select(range, by: author)
    }
  }

  func right(by author: TextAuthor) {
    if selection.length > 0 {
      return select(NSRange(location: NSMaxRange(selection), length: 0), by: author)
    }
    guard selection.location < units.count else { return }
    let step = (string as NSString).rangeOfComposedCharacterSequence(at: selection.location)
    select(NSRange(location: NSMaxRange(step), length: 0), by: author)
  }

  func backspace(by author: TextAuthor) {
    let atPrompt = habits.way == .prompt
    if selection.length > 0, !atPrompt { return replace(selection, with: "", by: author) }
    let end = atPrompt ? units.count : selection.location
    guard end > 0 else { return }
    let length = end > 1 && UTF16.isTrailSurrogate(units[end - 1].value) ? 2 : 1
    replace(NSRange(location: end - length, length: length), with: "", by: author)
  }

  // MARK: The AX tree

  private func changed(by author: TextAuthor) {
    // A terminal keeps its selection while the text behind it goes away.
    let start = min(selection.location, units.count)
    selection = NSRange(
      location: start, length: min(selection.length, units.count - start))
    version += 1
    if author.command == nil { disturbed = version }
  }

  func swapNode() {
    node += 1
    element = AXUIElementCreateApplication(pid + pid_t(node) * 1_000)
    selection = NSRange(location: NSMaxRange(selection), length: 0)
    selectedBy = .app
    changed(by: .app)
  }

  private func show() -> Shown {
    let text = string as NSString
    var shown = Shown()
    var output: [UInt16] = []
    var places: [Int] = []
    var place = 0
    while place < units.count {
      let value = units[place].value
      let cluster = text.rangeOfComposedCharacterSequence(at: place)
      var length = 1
      var kept = value
      switch habits.units {
      case .emojiAsOne where UTF16.isLeadSurrogate(value):
        length = 2
        kept = 0xFFFC
      case .lineBreakAsOne where value == 13 && place + 1 < units.count:
        if units[place + 1].value == 10 { (length, kept) = (2, 10) }
      case .clusterAsOne where cluster.length > 1 && cluster.location == place:
        length = cluster.length
        kept = 0xFFFC
      default: break
      }
      if kept == 0xFFFC { shown.unreadable.insert(output.count) }
      places.append(place)
      output.append(kept)
      place += length
    }
    places.append(units.count)
    shown.text = String(decoding: output, as: UTF16.self)
    shown.places = places
    let start = shown.shown(selection.location)
    shown.selection = NSRange(
      location: start, length: shown.shown(NSMaxRange(selection)) - start)
    shown.version = version
    shown.count =
      switch habits.count {
      case .missing: nil
      case .clusters: string.count
      case .onePast: output.count + 1
      case .lagging: self.shown.version == version ? self.shown.count : self.shown.text.utf16.count
      case .exact: output.count
      }
    return shown
  }

  /// The position in the true text of now. An app reads the numbers of a request when it handles it.
  func place(_ range: NSRange) -> NSRange { show().place(range) }

  /// Puts what is due into the AX tree. Says what an observer would hear about.
  func publish(at question: Int) -> (text: Bool, selection: Bool) {
    if waiting.last.map(\.shown.version) ?? shown.version != version {
      waiting.append((question + habits.publishesAfter, show()))
    }
    guard question >= frozenUntil else { return (false, false) }
    let before = shown
    while let next = waiting.first, next.due <= question {
      shown = next.shown
      waiting.removeFirst()
    }
    if habits.count == .lagging, waiting.isEmpty, shown.version == before.version {
      shown.count = shown.text.utf16.count
    }
    return (before.text != shown.text, before.selection != shown.selection)
  }

  var isSettled: Bool { waiting.isEmpty && shown.version == version }
}
