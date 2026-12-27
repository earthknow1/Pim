import AppKit
import Testing
import os

@testable import TypingAssistant
@testable import TypingAssistantCore

/// The two layouts of a US keyboard, so that these tests do not depend on what is installed.
let testKeyTable: KeyTable = {
  let keys: [UInt16] = [
    50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24, 12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33,
    30, 42, 0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39, 6, 7, 8, 9, 11, 45, 46, 43, 47, 44, 49,
  ]
  let rows: [(KeyboardLayout, Bool, String)] = [
    (.english, false, "`1234567890-=qwertyuiop[]\\asdfghjkl;'zxcvbnm,./ "),
    (.english, true, "~!@#$%^&*()_+QWERTYUIOP{}|ASDFGHJKL:\"ZXCVBNM<>? "),
    (.thai, false, "-ๅ/_ภถุึคตจขชๆไำพะัีรนยบลฃฟหกดเ้่าสวงผปแอิืทมใฝ "),
    (.thai, true, "%+๑๒๓๔ู฿๕๖๗๘๙๐\"ฎฑธํ๊ณฯญฐ,ฅฤฆฏโฌ็๋ษศซ.()ฉฮฺ์?ฒฬฦ "),
  ]
  var units: [String: UInt16] = [:]
  for (layout, shift, row) in rows {
    for (key, unit) in zip(keys, row.utf16) { units["\(layout) \(key) \(shift)"] = unit }
  }
  return KeyTable { key, shift, _, layout in units["\(layout) \(key) \(shift)"] ?? 0 }
}()

/// An app with one text field, in memory. Letters are 8 points wide, rows 20 high and 50 letters
/// long. It answers like Accessibility, and it notes everything that it was asked.
final class PretendField: RangeWriter, Sendable {
  struct State: Sendable {
    var writes: [NSRange] = []
    var refuses = false
    var duringWrite: (@Sendable () -> Void)?
    var hasKeyboard = true
    var canReplace = true
    var text = ""
    var caret = 0
    var selected = 0
    var identity = 0
    var role: String? = "AXTextArea"
    var subrole: String?
    var isSilent = false
    var hidesSubrole = false
    var isProtected = false
    var isWeb = false
    var missingBounds = false
    var webNameIsMissing = false
    var names: [ReadOnlyAttribute: String] = [:]
    var scrolled: CGFloat = 0
    var asked: [String] = []
    var texts: [String] = []
    /// Called once, when the reader asks for the last name of the field.
    var beforeLastName: (@Sendable () -> Void)?
  }
  let state: OSAllocatedUnfairLock<State>
  private let identity: Int?

  /// Without an identity it is the app itself.
  init(_ state: OSAllocatedUnfairLock<State> = .init(initialState: State()), identity: Int? = nil) {
    self.state = state
    self.identity = identity
  }

  var hasKeyboard: Bool { state.withLock { $0.hasKeyboard } }
  var canReplace: Bool { state.withLock { $0.canReplace } }
  func replace(_ range: NSRange, with text: String) {
    let during = state.withLock { state in
      defer { state.duringWrite = nil }
      return state.duringWrite
    }
    during?()
    edit {
      $0.writes.append(range)
      guard !$0.refuses else { return }
      $0.text = ($0.text as NSString).replacingCharacters(in: range, with: text)
    }
  }

  static let row = 50
  func edit(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
  func type(_ unit: UInt16?) {
    edit { state in
      var units = Array(state.text.utf16)
      if let unit {
        units.insert(unit, at: state.caret)
        state.caret += 1
      } else if state.caret > 0 {
        units.remove(at: state.caret - 1)
        state.caret -= 1
      }
      state.text = String(decoding: units, as: UTF16.self)
    }
  }

  private static func box(_ row: Int, _ from: Int, _ to: Int, _ state: State) -> CGRect {
    CGRect(
      x: 105 + CGFloat(from) * 8, y: 105 + CGFloat(row) * 20 - state.scrolled,
      width: CGFloat(to - from) * 8, height: 20)
  }
  private static func value(_ box: CGRect) -> CFTypeRef {
    var box = box
    return AXValueCreate(.cgRect, &box)!
  }

  func ask(_ attribute: ReadOnlyAttribute) -> (status: AXError, value: CFTypeRef?) {
    let (state, job) = state.withLock { state in
      state.asked.append(attribute.rawValue)
      let job = attribute == .hint ? state.beforeLastName : nil
      if job != nil { state.beforeLastName = nil }
      return (state, job)
    }
    job?()
    if state.isSilent { return (.cannotComplete, nil) }
    func answer(_ value: CFTypeRef?) -> (AXError, CFTypeRef?) {
      (value == nil ? .attributeUnsupported : .success, value)
    }
    guard let identity else {
      return attribute == .focused ? answer("element" as CFString) : (.attributeUnsupported, nil)
    }
    // The window.
    if identity == -1 {
      var (origin, size) = (CGPoint(x: 100, y: 70), CGSize(width: 440, height: 500))
      switch attribute {
      case .position: return answer(AXValueCreate(.cgPoint, &origin))
      case .size: return answer(AXValueCreate(.cgSize, &size))
      default: return (.attributeUnsupported, nil)
      }
    }
    switch attribute {
    case .role: return answer(state.role as CFTypeRef?)
    case .subrole:
      return state.hidesSubrole ? (.cannotComplete, nil) : answer(state.subrole as CFTypeRef?)
    case .protected: return answer(state.isProtected as CFBoolean)
    case .webName:
      return state.webNameIsMissing ? (.noValue, nil) : answer(state.isWeb ? "" as CFString : nil)
    case .selection:
      var range = CFRange(location: state.caret, length: state.selected)
      return answer(AXValueCreate(.cfRange, &range))
    case .count: return answer(state.text.utf16.count as CFNumber)
    case .position:
      var origin = CGPoint(x: 100, y: 100)
      return answer(AXValueCreate(.cgPoint, &origin))
    case .size:
      var size = CGSize(width: 440, height: 460)
      return answer(AXValueCreate(.cgSize, &size))
    default: return answer(state.names[attribute] as CFTypeRef?)
    }
  }

  func ask(_ question: ReadOnlyQuestion, about argument: CFTypeRef) -> CFTypeRef? {
    let state = state.withLock { state in
      state.asked.append(question.rawValue)
      return state
    }
    guard !state.isSilent else { return nil }
    let units = Array(state.text.utf16)
    switch question {
    case .text:
      guard let range = AccessibilityText.range(argument), NSMaxRange(range) <= units.count
      else { return nil }
      let text = String(decoding: units[range.location..<NSMaxRange(range)], as: UTF16.self)
      self.state.withLock { $0.texts.append(text) }
      return text as CFString
    case .bounds:
      if state.missingBounds { return Self.value(.zero) }
      guard let range = AccessibilityText.range(argument) else { return nil }
      let (row, from) = range.location.quotientAndRemainder(dividingBy: Self.row)
      let to = min(from + range.length, Self.row)
      return Self.value(Self.box(row, from, to, state))
    case .line: return ((argument as! Int) / Self.row) as CFNumber
    case .lineRange:
      let start = (argument as! Int) * Self.row
      var range = CFRange(location: start, length: min(Self.row, units.count - start))
      return range.length > 0 ? AXValueCreate(.cfRange, &range) : nil
    }
  }

  func element(_ attribute: ReadOnlyAttribute) -> (any ReadOnlyElement)? {
    let (identity, isSilent) = state.withLock { ($0.identity, $0.isSilent) }
    switch attribute {
    case .focused where !isSilent: return PretendField(state, identity: identity)
    case .parent where !isSilent && identity >= 0:
      let web = state.withLock { $0.isWeb }
      let parent = PretendField(identity: -2)
      parent.edit { $0.role = web ? "AXWebArea" : "AXWindow" }
      return parent
    case .window where !isSilent: return PretendField(state, identity: -1)
    default: return nil
    }
  }

  func isSame(as other: any ReadOnlyElement) -> Bool {
    (other as? PretendField)?.identity == identity
  }
}

/// Remembers what the line would show, and opens no window.
@MainActor final class PretendDisplay: SuggestionDisplay {
  var onPress: (Int) -> Void = { _ in }
  private(set) var content: SuggestionLineContent?
  private(set) var spot: SuggestionPlacement.Spot?
  private(set) var marks: [CGRect] = []
  private(set) var shows = 0
  func show(
    _ content: SuggestionLineContent, at spot: SuggestionPlacement.Spot, marks: [CGRect]
  ) {
    (self.content, self.spot, self.marks) = (content, spot, marks)
    shows += 1
  }
  func hide() { (content, spot, marks) = (nil, nil, []) }
  /// The words that are new on the line.
  var word: String? { content?.pieces.last { $0.isNew }?.text }
}

/// A person at a keyboard, with everything real between the event tap and the display.
@MainActor final class PretendDesk {
  let field = PretendField()
  let display = PretendDisplay()
  let record: LabsRecord
  let folder: URL
  let defaults: UserDefaults
  let monitor: InputMonitor
  let secure = OSAllocatedUnfairLock(initialState: false)
  /// How long a double click takes, and what the app tells when its focus moves.
  let doubleClick = OSAllocatedUnfairLock(initialState: Duration.zero)
  let focusMoved = OSAllocatedUnfairLock<SuggestionReader.Changed?>(initialState: nil)
  let tellsFocus = OSAllocatedUnfairLock(initialState: true)
  let engine: LayoutEngine?
  /// Stand in for the centers of macOS, where every app would hear of a lock.
  let (system, workspace) = (NotificationCenter(), NotificationCenter())
  var handlesLinks = false
  var isLeftOut = false
  private(set) var labs: LabsSuggestions!
  private(set) var made: [String] = []
  private(set) var layout = KeyboardLayout.english
  var now = ContinuousClock.now
  /// No process has this number, so no test asks a real app for anything.
  var front: (pid: pid_t, name: String)? = (1_000_000, "Notepad")
  private let suite = "PretendDesk.\(UUID())"

  init(loads: Bool = true, keyTable: KeyTable? = testKeyTable) {
    defaults = UserDefaults(suiteName: suite)!
    folder = FileManager.default.temporaryDirectory.appending(
      path: "PretendDesk-\(UUID())", directoryHint: .isDirectory)
    record = LabsRecord(defaults: defaults, folder: folder)
    let engine = loads ? LayoutEngine.shipped() : nil
    self.engine = engine
    let (secure, field, doubleClick) = (secure, field, doubleClick)
    let (focusMoved, tellsFocus) = (focusMoved, tellsFocus)
    monitor = InputMonitor(
      secureInputEnabled: { secure.withLock { $0 } }, isOwnAppFrontmost: { false },
      readCapsLock: { false }, keyboardID: { nil })
    var parts = SuggestionSession.Parts()
    parts.loadEngine = { engine }
    parts.makeReader = { [weak self] in
      self?.made.append("reader")
      return SuggestionReader(
        app: { _ in field },
        watch: { _, changed in
          guard tellsFocus.withLock({ $0 }) else { return nil }
          focusMoved.withLock { $0 = changed }
          return field
        })
    }
    parts.makeDisplay = { [weak self] in
      self?.made.append("display")
      return self?.display ?? PretendDisplay()
    }
    parts.keyTable = { [weak self] in
      self?.made.append("table")
      return keyTable
    }
    parts.bundle = { _ in "test.notepad" }
    parts.select = { [weak self] in
      self?.layout = $0
      return true
    }
    parts.layout = { [weak self] in self?.layout }
    parts.secureInput = { secure.withLock { $0 } }
    parts.front = { [weak self] in self?.front }
    parts.prepareFocus = { _ in }
    parts.coverage = { [weak self] _, enabled in
      guard let self, !isLeftOut else { return nil }
      if handlesLinks { return enabled ? .webOnly : nil }
      return enabled ? .extended : .native
    }
    (parts.system, parts.workspace) = (system, workspace)
    parts.screens = {
      [
        .init(
          whole: CGRect(x: 0, y: 0, width: 1280, height: 800),
          usable: CGRect(x: 0, y: 25, width: 1280, height: 775))
      ]
    }
    parts.now = { [weak self] in self?.now ?? .now }
    let interval = Duration.seconds(NSEvent.doubleClickInterval)
    parts.pause = { time in
      let double = doubleClick.withLock { $0 }
      guard time == interval, double > .zero else { return await Task.yield() }
      try? await Task.sleep(for: double)
    }
    labs = LabsSuggestions(input: monitor, record: record, parts: parts)
  }

  /// Leaves nothing of the test on the disk.
  func clear() {
    labs.stop()
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: folder)
  }

  func turnOn() async {
    record.setOn(true)
    labs.update()
    await wait { self.record.status == .listening }
  }

  /// True as soon as it holds, false after two seconds.
  @discardableResult func wait(_ isTrue: () -> Bool) async -> Bool {
    let end = ContinuousClock.now.advanced(by: .seconds(2))
    while !isTrue() {
      guard ContinuousClock.now < end else { return false }
      try? await Task.sleep(for: .milliseconds(2))
    }
    return true
  }
  /// Time for everything that is under way, and for two rounds of the check.
  func settle() async { try? await Task.sleep(for: .milliseconds(250)) }

  func event(_ key: UInt16, _ flags: CGEventFlags = []) -> CGEvent {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true)!
    event.flags = flags
    // As a real key has it.
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    return event
  }

  func press(_ key: UInt16, _ flags: CGEventFlags = []) {
    now += .milliseconds(90)
    _ = monitor.handle(.keyDown, event(key, flags), now: now)
  }

  /// A Mac hands no keys to a tap while Secure Input is on, but the letters still reach the field.
  func type(_ text: String, _ layout: KeyboardLayout? = nil) {
    if let layout, layout != self.layout {
      self.layout = layout
      labs.session?.layoutChanged()
    }
    for unit in text.utf16 {
      let key = (0..<UInt16(128)).lazy.flatMap { [($0, false), ($0, true)] }
        .first { testKeyTable.unit($0.0, shift: $0.1, layout: self.layout) == unit }
      guard let key else {
        Issue.record("no key types \(unit)")
        continue
      }
      press(key.0, key.1 ? .maskShift : [])
      field.type(unit)
    }
  }
  func delete(_ times: Int = 1) {
    for _ in 0..<times {
      press(51)
      field.type(nil)
    }
  }
  /// The hands rest long enough.
  func rest() { now += .milliseconds(850) }

  func mouse(_ type: CGEventType, at point: CGPoint) {
    let event = CGEvent(
      mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
    _ = monitor.handle(type, event, now: now)
  }
  func scroll() {
    let event = CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0)!
    _ = monitor.handle(.scrollWheel, event, now: now)
  }

  var letters: Int { monitor.keyHistory.withLock { $0?.count ?? -1 } }

  /// The engine offers "meeting" for the second word.
  func typeWrongWord() async {
    type("พรุ่งนี้มี ", .thai)
    type("ทำำะรืเ ")
    rest()
    await wait { self.display.word != nil }
  }
}
