import AppKit
import ApplicationServices

/// All that the suggestion line can ask of another app. There is no case that changes anything,
/// and the names are fixed here, so nobody can hand over one that does.
protocol ReadOnlyElement {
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

private struct AppElement: ReadOnlyElement {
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
  public enum Look: Equatable, Sendable {
    case open
    /// A password field, a web page, or something else that Pim does not read here.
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
  public func look(at pid: pid_t) -> Look {
    field = nil
    self.pid = pid
    let (status, _) = app(pid).ask(.focused)
    guard let found = app(pid).element(.focused) else {
      return status == .success || status == .noValue ? .closed : .silent
    }
    let look = Self.look(at: found)
    if look == .open { field = found }
    return look
  }

  static func look(at field: any ReadOnlyElement) -> Look {
    let role = field.ask(.role)
    guard role.status == .success else { return .silent }
    guard let name = role.value as? String,
      [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(name)
    else { return .closed }
    // Silence is no permission here. A field without one of these says so.
    func isAnswered(_ status: AXError) -> Bool {
      [.success, .noValue, .attributeUnsupported].contains(status)
    }
    let (secrets, web) = (secrets(of: field), field.ask(.webName))
    if secrets.found { return .closed }
    // A page can show a password as plain text, and nobody has measured the line in a browser.
    if web.status == .success || web.status == .noValue { return .closed }
    var names = [ReadOnlyAttribute.name, .title, .label, .hint].map { field.ask($0) }
    if let title = field.element(.titleElement) { names += [title.ask(.value), title.ask(.title)] }
    guard (secrets.statuses + [web.status] + names.map(\.status)).allSatisfy(isAnswered)
    else { return .silent }
    return names.contains { ($0.value as? String).map(isSecretName) ?? false } ? .closed : .open
  }

  private static func secrets(of field: any ReadOnlyElement) -> (found: Bool, statuses: [AXError]) {
    let (subrole, isProtected) = (field.ask(.subrole), field.ask(.protected))
    return (
      subrole.value as? String == kAXSecureTextFieldSubrole || isProtected.value as? Bool == true,
      [subrole.status, isProtected.status]
    )
  }

  /// An app can show a password as plain text and give the field an ordinary role. Its name is the
  /// only hint then. A programmer's name such as "pinField" has two words.
  static func isSecretName(_ name: String) -> Bool {
    var spaced = ""
    for letter in name {
      if letter.isUppercase, spaced.last?.isLowercase == true { spaced.append(" ") }
      spaced.append(letter)
    }
    let name = spaced.lowercased()
    let parts = [
      "password", "passcode", "passwd", "passphrase", "secret", "credential", "รหัส", "พาสเวิร์ด",
    ]
    if parts.contains(where: name.contains) { return true }
    let words = name.split { !$0.isLetter && !$0.isNumber }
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
  private func current() -> (any ReadOnlyElement)? {
    guard let field, let now = app(pid).element(.focused), now.isSame(as: field),
      Self.look(at: now) == .open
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

  // MARK: Reading

  /// Nil when the field is another one, has a selection, or does not answer.
  public func paragraph() -> Paragraph? {
    guard let field = current(), let selection = field.selection, selection.length == 0,
      let count = field.number(.count), count >= selection.location
    else { return nil }
    let caret = selection.location
    let start = max(0, caret - Self.farthest)
    let length = min(Self.nearest, count - caret)
    guard let head = field.text(NSRange(location: start, length: caret - start)),
      let tail = field.text(NSRange(location: caret, length: length))
    else { return nil }
    let units = Array(head.utf16)
    var first = 0
    if let end = units.lastIndex(where: Self.isLineEnd) {
      first = end + 1
    } else if start > 0 {
      // The text begins far away. Half a word at the cut would look wrong to the engine.
      first = units.firstIndex(of: 0x20).map { $0 + 1 } ?? 0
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
  public func place(_ target: Target, screens: [(whole: CGRect, usable: CGRect)]) -> Place? {
    guard let field = current(), isIn(field, target), let count = field.number(.count),
      let scene = Self.scene(field, target, count: count, screens: screens)
    else { return nil }
    let marks = field.rows(target.range)
    // Positions and text of two different moments would put the line in the wrong place.
    guard !marks.isEmpty, isIn(field, target), field.number(.count) == count else { return nil }
    return Place(scene: scene, marks: marks)
  }

  /// The same after more keys. They reach the app some milliseconds after Pim.
  public func follow(_ target: Target, screens: [(whole: CGRect, usable: CGRect)]) async -> Place? {
    let end = ContinuousClock.now.advanced(by: .milliseconds(60))
    while field?.selection != NSRange(location: target.caret, length: 0) {
      guard ContinuousClock.now < end, (try? await Task.sleep(for: .milliseconds(1))) != nil
      else { return nil }
    }
    return place(target, screens: screens)
  }

  /// Is the text still the one that the line speaks about, and still at the same place?
  public func change(of target: Target, mark: CGRect) -> Change {
    guard let field, let now = app(pid).element(.focused), now.isSame(as: field),
      !Self.secrets(of: now).found, isIn(field, target)
    else { return .other }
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
    guard let first = scene.active.first, let last = scene.active.last else { return nil }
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
