import AppKit
import ApplicationServices
import Carbon

protocol ReadOnlyElement {
  var bundleIdentifier: String? { get }
  func ask(_ attribute: ReadOnlyAttribute) -> (status: AXError, value: CFTypeRef?)
  func ask(_ question: ReadOnlyQuestion, about argument: CFTypeRef) -> CFTypeRef?
  func element(_ attribute: ReadOnlyAttribute) -> (any ReadOnlyElement)?
  func isSame(as other: any ReadOnlyElement) -> Bool
}

enum ReadOnlyAttribute: String, CaseIterable {
  case focused = "AXFocusedUIElement"
  case role = "AXRole"
  case subrole = "AXSubrole"
  case protected = "AXContainsProtectedContent"
  /// Only text in a web page has one.
  case webName = "AXDOMIdentifier"
  case webClasses = "AXDOMClassList"
  case name = "AXIdentifier"
  case title = "AXTitle"
  case label = "AXDescription"
  case hint = "AXPlaceholderValue"
  case titleElement = "AXTitleUIElement"
  case value = "AXValue"
  case selection = "AXSelectedTextRange"
  case count = "AXNumberOfCharacters"
  case position = "AXPosition"
  case size = "AXSize"
  case parent = "AXParent"
  case window = "AXWindow"
}

enum ReadOnlyQuestion: String, CaseIterable {
  case text = "AXStringForRange"
  case bounds = "AXBoundsForRange"
  case line = "AXLineForIndex"
  case lineRange = "AXRangeForLine"
}

/// The suggestion line has a writer of its own on purpose. It works away from the main thread, only by
/// index, and reads the paragraph again instead of trusting the reply. `AccessibilityText.replace`
/// works on the main thread and may also select or press keys, for example behind the first
/// paragraph of a web page. Both hand the text in through `AccessibilityText.replaceRange`.
protocol RangeWriter: ReadOnlyElement {
  var canReplace: Bool { get }
  var hasKeyboard: Bool { get }
  func replace(_ range: NSRange, with text: String)
}

private struct AppElement: RangeWriter {
  var bundleIdentifier: String? {
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success else { return nil }
    return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
  }

  var hasKeyboard: Bool {
    var focused: CFTypeRef?
    guard !IsSecureEventInputEnabled(),
      AXUIElementCopyAttributeValue(
        AXUIElementCreateSystemWide(),
        kAXFocusedUIElementAttribute as CFString, &focused) == .success,
      let focused, CFEqual(focused, element)
    else { return false }
    var marked: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(element, "AXMarkedTextRange" as CFString, &marked)
    return status == .attributeUnsupported || status == .noValue
      || (status == .success && marked.flatMap(AccessibilityText.range)?.length == 0)
  }

  var canReplace: Bool {
    var names: CFArray?
    return AXUIElementCopyParameterizedAttributeNames(element, &names) == .success
      && (names as? [String])?.contains(AccessibilityText.rangeReplacement) == true
  }

  func replace(_ range: NSRange, with text: String) {
    _ = AccessibilityText.replaceRange(range, with: text, in: element)
  }

  let element: AXUIElement

  init(_ element: AXUIElement) {
    self.element = element
    // Counts for this reference only. The reader has a thread of its own, but a hung app must not
    // hold it for long.
    AXUIElementSetMessagingTimeout(element, 0.5)
  }

  func ask(_ attribute: ReadOnlyAttribute) -> (status: AXError, value: CFTypeRef?) {
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(element, attribute.rawValue as CFString, &value)
    return (status, status == .success ? value : nil)
  }

  func ask(_ question: ReadOnlyQuestion, about argument: CFTypeRef) -> CFTypeRef? {
    var value: CFTypeRef?
    let status = AXUIElementCopyParameterizedAttributeValue(
      element, question.rawValue as CFString, argument, &value)
    return status == .success ? value : nil
  }

  func element(_ attribute: ReadOnlyAttribute) -> (any ReadOnlyElement)? {
    guard let value = ask(attribute).value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return AppElement(unsafeDowncast(value, to: AXUIElement.self))
  }

  func isSame(as other: any ReadOnlyElement) -> Bool {
    (other as? AppElement).map { CFEqual($0.element, element) } ?? false
  }
}

/// Reads the field for the suggestion line, on a thread of its own, so that a slow app never holds
/// up a key. It keeps the element of the field that is open, and never any of its text.
public actor SuggestionReader {
  public enum Coverage: Equatable, Sendable { case native, extended, webOnly }

  public enum Look: Equatable, Sendable {
    case open
    /// A password field, an excluded editor, or something else that Pim does not read here.
    case closed
    /// The app did not answer, for example because it has just started.
    case silent
  }

  /// The paragraph around the caret.
  public struct Paragraph: Equatable, Sendable {
    public let before: String
    public let after: String
    /// Where `before` begins in the field.
    public let start: Int
    public var caret: Int { start + before.utf16.count }

    package init(before: String, after: String, start: Int) {
      self.before = before
      self.after = after
      self.start = start
    }
  }

  /// Where a word stands in the field, and the text that has to stand there.
  public struct Target: Equatable, Sendable {
    public let range: NSRange
    public let typed: String
    public let sentence: Int
    public let caret: Int

    public init(range: NSRange, typed: String, sentence: Int, caret: Int) {
      self.range = range
      self.typed = typed
      self.sentence = sentence
      self.caret = caret
    }

    /// The same word after more letters.
    public func moved(to caret: Int) -> Target {
      Target(range: range, typed: typed, sentence: sentence, caret: caret)
    }
  }

  public struct Place: Equatable, Sendable {
    public var scene: SuggestionScene
    /// The rows of the word itself, for the mark under it.
    public var marks: [CGRect]
    package var isAtFieldEnd = false

    public init(scene: SuggestionScene, marks: [CGRect]) {
      self.scene = scene
      self.marks = marks
    }
  }

  public enum Change: Equatable, Sendable { case none, moved, other }

  private static let farthest = 1000
  private static let nearest = 200

  private let queue = DispatchSerialQueue(
    label: "dev.earthknow.TypingAssistant.SuggestionReader", qos: .userInitiated)
  public nonisolated var unownedExecutor: UnownedSerialExecutor {
    queue.asUnownedSerialExecutor()
  }

  public typealias Changed = @MainActor @Sendable () -> Void
  private let app: @Sendable (pid_t) -> any ReadOnlyElement
  private let watch: @Sendable (pid_t, @escaping Changed) -> AnyObject?
  public private(set) var identity = UUID()
  private var uncertainField: (any ReadOnlyElement)?
  public var canReplace: Bool {
    guard let field = field as? any RangeWriter,
      uncertainField.map({ !field.isSame(as: $0) }) ?? true
    else { return false }
    return field.canReplace
  }
  private var coverage: Coverage = .native
  private var pid: pid_t = 0
  private var field: (any ReadOnlyElement)?
  private var observer: (pid: pid_t, observer: AnyObject)?

  init(
    app: @escaping @Sendable (pid_t) -> any ReadOnlyElement,
    watch: @escaping @Sendable (pid_t, @escaping Changed) -> AnyObject?
  ) {
    self.app = app
    self.watch = watch
  }

  public init() {
    self.init(
      app: { AppElement(AXUIElementCreateApplication($0)) },
      watch: { FocusObserver(pid: $0, changed: $1) })
  }

  // MARK: The field

  /// Is the field that has the keyboard an ordinary one? Remembers it if so.
  public func look(at pid: pid_t, coverage: Coverage = .native) -> Look {
    field = nil
    self.pid = pid
    self.coverage = coverage
    identity = UUID()
    let (status, _) = app(pid).ask(.focused)
    guard let found = app(pid).element(.focused) else {
      if coverage != .native { return .silent }
      return status == .success || status == .noValue ? .closed : .silent
    }
    let look = Self.look(at: found, coverage: coverage)
    if look == .open { field = found }
    return look
  }

  static func look(
    at field: any ReadOnlyElement, coverage: Coverage = .native, requiringProse: Bool = false
  ) -> Look {
    let role = field.ask(.role)
    guard role.status == .success else { return .silent }
    guard let name = role.value as? String,
      [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(name)
    else { return .closed }
    let subrole = field.ask(.subrole)
    let protected = field.ask(.protected)
    if subrole.value as? String == kAXSecureTextFieldSubrole || protected.value as? Bool == true {
      return .closed
    }
    let web = field.ask(.webName)
    let dom = web.status == .success || web.status == .noValue
    if coverage == .native && dom { return .closed }
    guard let inPage = hasWebAncestor(field) else { return .silent }
    if coverage == .native && inPage { return .closed }
    if (coverage == .webOnly || dom) && !inPage { return .closed }
    if inPage && name == kAXComboBoxRole { return .closed }

    let identifier = field.ask(.name)
    let label = field.ask(.label)
    var names = [field.ask(.title), field.ask(.hint), web]
    if let title = field.element(.titleElement) { names += [title.ask(.value), title.ask(.title)] }
    guard ([subrole.status, protected.status] + names.map(\.status)).allSatisfy(isAnswered)
    else { return .silent }
    if !isAnswered(identifier.status) || !isAnswered(label.status) {
      guard !inPage, !dom, name == kAXTextAreaRole, label.status == .failure,
        isKnownDocumentView(field, identifier: identifier)
      else { return .silent }
    }
    names += [identifier, label]
    var labels = names.compactMap { $0.value as? String }
    if coverage != .native {
      let classes = field.ask(.webClasses)
      guard isAnswered(classes.status) else { return .silent }
      if classes.status == .success {
        guard let values = classes.value as? [String] else { return .closed }
        labels += values
      }
    }
    if let subrole = subrole.value as? String { labels.append(subrole) }
    if coverage != .native || requiringProse, labels.contains(where: isExcludedEditor) {
      return .closed
    }
    if labels.contains(where: isSecretName) { return .closed }
    if inPage {
      guard let selection = field.selection, selection.length == 0,
        let count = field.number(.count), count >= selection.location
      else { return .silent }
    }
    return .open
  }

  /// Silence is no permission here. A field without one of the names says so.
  private static func isAnswered(_ status: AXError) -> Bool {
    [.success, .noValue, .attributeUnsupported].contains(status)
  }

  /// On macOS 27.2.1 these document views return failure for an absent description.
  /// One Markdown does the same for its identifier. Keep timeouts and other views closed.
  private static func isKnownDocumentView(
    _ field: any ReadOnlyElement, identifier: (status: AXError, value: CFTypeRef?)
  ) -> Bool {
    switch field.bundleIdentifier {
    case "com.apple.TextEdit":
      guard identifier.status == .success, identifier.value as? String == "First Text View"
      else { return false }
    case "com.coderforart.One-Markdown":
      guard identifier.status == .failure else { return false }
    default: return false
    }
    guard let scroll = field.element(.parent),
      scroll.ask(.role).value as? String == kAXScrollAreaRole,
      let window = scroll.element(.parent), window.ask(.role).value as? String == kAXWindowRole
    else { return false }
    return window.ask(.subrole).value as? String == kAXStandardWindowSubrole
  }

  private static func hasWebAncestor(_ field: any ReadOnlyElement) -> Bool? {
    var node = field
    for _ in 0..<24 {
      guard let parent = node.element(.parent),
        let role = parent.ask(.role).value as? String
      else { return nil }
      if role == "AXWebArea" { return true }
      if role == kAXWindowRole || role == kAXApplicationRole { return false }
      node = parent
    }
    return nil
  }

  private static func isExcludedEditor(_ label: String) -> Bool {
    let compact = label.lowercased().filter { $0.isLetter || $0.isNumber }
    return [
      "terminal", "xterm", "omnibox", "addressbar", "addressandsearch", "addressfield",
      "locationbar", "searchoraddress", "searchandaddress", "smartsearch",
      "urlbar", "urlfield", "searchorenter", "searchortype", "searchfield",
      "apikey", "accesstoken", "authtoken", "privatekey",
    ].contains(where: compact.contains) || compact == "url" || compact == "address"
  }

  /// An app can show a password as plain text and give the field an ordinary role. Its name is the
  /// only hint then. Programmer names such as "pinField", "PINField" and "PIN1" split on case and
  /// digit boundaries while keeping "2FA" intact.
  static func isSecretName(_ name: String) -> Bool {
    let parts = [
      "password", "passcode", "passwd", "passphrase", "secret", "credential", "token",
      "รหัส", "พาสเวิร์ด", "โทเคน",
    ]
    let lower = name.lowercased()
    if parts.contains(where: lower.contains) { return true }
    let chars = Array(name)
    var spaced = ""
    spaced.reserveCapacity(chars.count + 4)
    for i in chars.indices {
      let current = chars[i]
      if i > 0 {
        let previous = chars[i - 1]
        let next = i + 1 < chars.count ? chars[i + 1] : nil
        let isCamel = previous.isLowercase && current.isUppercase
        let isAcronymEnd =
          previous.isUppercase && current.isUppercase && next?.isLowercase == true
        let isLetterToDigit = previous.isLetter && current.isNumber
        let starts2FA = previous == "2" && (current == "F" || current == "f")
        let isDigitToLetter = previous.isNumber && current.isLetter && !starts2FA
        if isCamel || isAcronymEnd || isLetterToDigit || isDigitToLetter {
          spaced.append(" ")
        }
      }
      spaced.append(current)
    }
    let words = spaced.lowercased().split { !$0.isLetter && !$0.isNumber }
    return words.contains {
      ["pwd", "pin", "otp", "cvv", "cvc", "2fa"].contains($0) || $0.hasSuffix("code")
    }
  }

  public func forget() {
    field = nil
    observer = nil
    pid = 0
  }

  /// The field that was looked at, if it still has the keyboard and is still an ordinary one.
  private func current(requiringProse: Bool = false) -> (any ReadOnlyElement)? {
    guard let field, let now = app(pid).element(.focused), now.isSame(as: field),
      Self.look(at: now, coverage: coverage, requiringProse: requiringProse) == .open
    else { return nil }
    return field
  }

  /// `changed` is called on the main thread whenever the app in front moves its focus, also when no
  /// key or click did it. False when the app does not tell.
  public func watchFocus(of pid: pid_t, changed: @escaping Changed) -> Bool {
    if observer?.pid == pid { return true }
    observer = watch(pid, changed).map { (pid, $0) }
    return observer != nil
  }

  public enum Outcome: Sendable { case stale, verified, uncertain }

  public func apply(_ edit: SentenceEdit, currentInput: @Sendable () -> Bool) async -> Outcome {
    await write(edit, currentInput: currentInput)
  }

  package func apply(_ edit: SpellingEdit, currentInput: @Sendable () -> Bool) async -> Outcome {
    await write(edit, currentInput: currentInput)
  }

  private func write(
    _ edit: some VerifiedEdit, currentInput: @Sendable () -> Bool
  ) async -> Outcome {
    let window = edit.spellingWindow
    guard edit.field == identity,
      let writer = current(requiringProse: window != nil) as? any RangeWriter,
      canReplace, writer.hasKeyboard, currentInput(),
      edit.matches(read(window: window), after: false),
      current(requiringProse: window != nil) != nil, writer.hasKeyboard, currentInput(),
      // Checking the field can take long enough for a remote edit to arrive.
      // Read the paragraph again, including the gaps between corrected words.
      edit.matches(read(window: window), after: false),
      writer.selection == NSRange(location: edit.caret, length: 0),
      writer.hasKeyboard, currentInput()
    else { return .stale }
    writer.replace(edit.range, with: edit.replacement)
    // Chromium can acknowledge a replacement before updating its accessibility tree.
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(200))
    while writer.hasKeyboard, currentInput(), edit.field == identity {
      let snapshot = read(window: window)
      if edit.matches(snapshot, after: true) { return .verified }
      guard edit.matches(snapshot, after: false) || edit.isUnderWay(in: snapshot),
        ContinuousClock.now < deadline,
        (try? await Task.sleep(for: .milliseconds(15))) != nil
      else { break }
    }
    uncertainField = writer
    return .uncertain
  }

  // MARK: Reading

  /// Nil when the field is another one, has a selection, or does not answer.
  public func paragraph() -> Paragraph? { read() }

  package var holdsProse: Bool { current(requiringProse: true) != nil }

  package func prose() -> Paragraph? { read(requiringProse: true) }

  private func read(window: ClosedRange<Int>? = nil, requiringProse: Bool = false) -> Paragraph? {
    guard let field = current(requiringProse: requiringProse || window != nil),
      let selection = field.selection, selection.length == 0, selection.location >= 0,
      let count = field.number(.count), count >= selection.location,
      window?.contains(selection.location) ?? true
    else { return nil }
    let caret = selection.location
    let start = window?.lowerBound ?? max(0, caret - Self.farthest)
    let length = min(Self.nearest, count - caret)
    guard let head = field.text(NSRange(location: start, length: caret - start)),
      let tail = field.text(NSRange(location: caret, length: length))
    else { return nil }
    let units = Array(head.utf16)
    var first = 0
    if window == nil {
      if let end = units.lastIndex(where: Self.isLineEnd) {
        first = end + 1
      } else if start > 0 {
        // The text begins far away. Half a word at the cut would look wrong to the engine.
        first = units.firstIndex(of: 0x20).map { $0 + 1 } ?? 0
      }
    }
    return Paragraph(
      before: String(decoding: units[first...], as: UTF16.self),
      after: String(decoding: tail.utf16.prefix { !Self.isLineEnd($0) }, as: UTF16.self),
      start: start + first)
  }

  private static func isLineEnd(_ unit: UInt16) -> Bool {
    [0x0A, 0x0D, 0x2028, 0x2029].contains(unit)
  }

  /// Where the sentence is, if the word and the caret are still where they were.
  ///
  /// `screens` are the parts of each screen that windows can use, with the whole of it.
  public func place(
    _ target: Target, ranges: [NSRange] = [], screens: [(whole: CGRect, usable: CGRect)],
    requiringProse: Bool = false
  ) -> Place? {
    guard let field = current(requiringProse: requiringProse), isIn(field, target),
      let count = field.number(.count),
      var scene = Self.scene(field, target, count: count, screens: screens)
    else { return nil }
    var marks = field.rows(target.range)
    if marks.isEmpty || scene.active.isEmpty {
      guard coverage != .native, Self.hasWebAncestor(field) == true,
        scene.field.intersects(scene.window), scene.screen.intersects(scene.field)
      else { return nil }
      scene.active = [scene.field]
      scene.caret = nil
      marks = []
    }
    for range in ranges where !marks.isEmpty && range != target.range {
      let rows = field.rows(range)
      guard !rows.isEmpty else { return nil }
      marks += rows
    }
    // Positions and text of two different moments would put the line in the wrong place.
    guard current(requiringProse: requiringProse) != nil, isIn(field, target),
      field.number(.count) == count
    else { return nil }
    var place = Place(scene: scene, marks: marks)
    place.isAtFieldEnd = target.caret == count
    return place
  }

  /// The same after more keys. They reach the app some milliseconds after Pim.
  public func follow(_ target: Target, screens: [(whole: CGRect, usable: CGRect)]) async -> Place? {
    let end = ContinuousClock.now.advanced(by: .milliseconds(60))
    while let field = current() {
      if field.selection == NSRange(location: target.caret, length: 0) {
        return place(target, screens: screens)
      }
      guard ContinuousClock.now < end, (try? await Task.sleep(for: .milliseconds(1))) != nil
      else { return nil }
    }
    return nil
  }

  /// Is the text still the one that the line speaks about, and still at the same place?
  public func change(of target: Target, mark: CGRect?, anchor: CGRect? = nil) -> Change {
    guard let field = current(), isIn(field, target)
    else { return .other }
    guard let mark else {
      guard let frames = field.frames, frames.field == anchor else { return .moved }
      return field.rows(target.range).isEmpty ? .none : .moved
    }
    guard let now = field.rows(target.range).first else { return .moved }
    let isSame = abs(now.minX - mark.minX) <= 0.6 && abs(now.minY - mark.minY) <= 0.6
    return isSame ? .none : .moved
  }

  private func isIn(_ field: any ReadOnlyElement, _ target: Target) -> Bool {
    field.selection == NSRange(location: target.caret, length: 0)
      && field.text(target.range).map { KeyBatch.isSame(typed: target.typed, shown: $0) } == true
  }

  private static func scene(
    _ field: any ReadOnlyElement, _ target: Target, count: Int,
    screens: [(whole: CGRect, usable: CGRect)]
  ) -> SuggestionScene? {
    guard let (visible, window) = field.frames else { return nil }
    let (start, caret) = (target.sentence, target.caret)
    var scene = SuggestionScene()
    (scene.field, scene.window) = (visible, window)
    scene.isOneLine = field.ask(.role).value as? String != kAXTextAreaRole
    scene.active = field.rows(NSRange(location: start, length: caret - start))
    guard let first = scene.active.first, let last = scene.active.last else {
      guard let screen = screens.first(where: { $0.whole.intersects(visible) }) else { return nil }
      scene.screen = screen.usable
      return scene
    }
    let middle = CGPoint(x: first.midX, y: first.midY)
    guard let screen = screens.first(where: { $0.whole.contains(middle) }) ?? screens.first
    else { return nil }
    scene.screen = screen.usable
    if let bar = field.bounds(NSRange(location: caret, length: 0)), bar.height < 3 * last.height {
      scene.caret = bar
    } else {
      scene.caret = CGRect(x: last.maxX, y: last.minY, width: 1, height: last.height)
    }
    // A Space at the end of a row can leave the caret outside. It still belongs to that row.
    if let bar = scene.caret, bar.minX > visible.maxX { scene.caret?.origin.x = visible.maxX - 2 }
    scene.first = field.bounds(NSRange(location: 0, length: 1)) ?? first
    scene.last = last
    scene.column = scene.active.map(\.minX).min() ?? first.minX
    guard !scene.isOneLine else { return scene }
    if start > 0 {
      scene.before = field.rows(NSRange(location: max(0, start - 2), length: 1))
      if scene.column < first.minX - 1 {
        scene.before.append(
          CGRect(
            x: scene.column, y: first.minY, width: first.minX - scene.column, height: first.height))
      }
    }
    if count > caret {
      let behind = NSRange(location: caret, length: min(nearest, count - caret))
      let rest = (field.text(behind) ?? "").utf16.prefix { !isLineEnd($0) }
      scene.isMiddle = rest.contains { $0 != 0x20 && $0 != 0xA0 }
      scene.after = field.rows(behind, limit: 4).filter { $0.minY > last.minY + 1 }
      if scene.isMiddle {
        scene.active += field.rows(NSRange(location: caret, length: 1))
      }
    }
    return scene
  }
}

extension ReadOnlyElement {
  func number(_ attribute: ReadOnlyAttribute) -> Int? {
    guard let value = ask(attribute).value, CFGetTypeID(value) == CFNumberGetTypeID(),
      let number = value as? Int, (0...Int(Int32.max)).contains(number)
    else { return nil }
    return number
  }

  var selection: NSRange? { ask(.selection).value.flatMap(AccessibilityText.range) }

  /// Nil unless the answer has the asked length, because every position after it would be wrong.
  func text(_ range: NSRange) -> String? {
    guard range.length > 0 else { return range.length == 0 ? "" : nil }
    guard let argument = AccessibilityText.rangeValue(range),
      let text = ask(.text, about: argument) as? String, text.utf16.count == range.length
    else { return nil }
    return text
  }

  func bounds(_ range: NSRange) -> CGRect? {
    guard let argument = AccessibilityText.rangeValue(range),
      let box = AccessibilityText.decodeValue(
        ask(.bounds, about: argument), as: .cgRect, into: CGRect.zero), box.height > 0
    else { return nil }
    return box
  }

  /// One rectangle for each visible row that the range touches, without spaces at its end.
  func rows(_ range: NSRange, limit: Int = 24) -> [CGRect] {
    var rows: [CGRect] = []
    var start = range.location
    let end = NSMaxRange(range)
    while start < end, rows.count < limit {
      guard let line = ask(.line, about: start as CFNumber),
        let span = ask(.lineRange, about: line).flatMap(AccessibilityText.range),
        NSMaxRange(span) > start
      else { return rows.isEmpty ? bounds(range).map { [$0] } ?? [] : rows }
      var stop = min(end, NSMaxRange(span))
      if let text = text(NSRange(location: start, length: stop - start)) {
        stop -= text.utf16.reversed().prefix { $0 == 0x20 || $0 == 0x0A }.count
      }
      if stop > start, let box = bounds(NSRange(location: start, length: stop - start)) {
        rows.append(box)
      }
      start = NSMaxRange(span)
    }
    return rows
  }

  var frame: CGRect? {
    guard
      let origin = AccessibilityText.decodeValue(
        ask(.position).value, as: .cgPoint, into: CGPoint.zero),
      let size = AccessibilityText.decodeValue(ask(.size).value, as: .cgSize, into: CGSize.zero)
    else { return nil }
    return CGRect(origin: origin, size: size)
  }

  /// What can be seen of the field, and its window.
  var frames: (field: CGRect, window: CGRect)? {
    guard var field = frame, let window = element(.window)?.frame else { return nil }
    if let parent = element(.parent), parent.ask(.role).value as? String == kAXScrollAreaRole,
      let visible = parent.frame
    {
      field = field.intersection(visible)
    }
    return field.isNull ? nil : (field, window)
  }
}

/// Hears when an app moves its focus. macOS stops telling as soon as this is gone.
private final class FocusObserver {
  private final class Listener: Sendable {
    let changed: @MainActor @Sendable () -> Void
    init(_ changed: @escaping @MainActor @Sendable () -> Void) { self.changed = changed }
  }

  let pid: pid_t
  private let source: CFRunLoopSource
  private let observer: AXObserver
  /// macOS keeps only its address.
  private let listener: Listener

  init?(pid: pid_t, changed: @escaping @MainActor @Sendable () -> Void) {
    let hear: AXObserverCallback = { _, _, _, context in
      guard let context else { return }
      let listener = Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue()
      MainActor.assumeIsolated { listener.changed() }
    }
    var created: AXObserver?
    guard AXObserverCreate(pid, hear, &created) == .success, let created else { return nil }
    let listener = Listener(changed)
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    let status = AXObserverAddNotification(
      created, app, kAXFocusedUIElementChangedNotification as CFString,
      Unmanaged.passUnretained(listener).toOpaque())
    guard status == .success else { return nil }
    (self.pid, observer, self.listener) = (pid, created, listener)
    source = AXObserverGetRunLoopSource(created)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
  }

  deinit {
    CFRunLoopSourceInvalidate(source)
    // The main thread may be about to call the listener, so it goes there to end.
    let listener = listener
    DispatchQueue.main.async { withExtendedLifetime(listener) {} }
  }
}
