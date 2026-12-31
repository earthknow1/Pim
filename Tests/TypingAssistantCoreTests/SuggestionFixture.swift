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
  struct Ancestor: Sendable {
    static let page = Self(role: "AXWebArea")
    static let scrollArea = Self(role: "AXScrollArea")
    static let window = Self(role: "AXWindow", subrole: "AXStandardWindow")
    var role: String?
    var subrole: String?
  }

  struct State: Sendable {
    var bundle: String?
    var errors: [ReadOnlyAttribute: AXError] = [:]
    var ancestors: [Ancestor] = [.window]
    var writes: [NSRange] = []
    var refuses = false
    var keepsCaret = false
    var beforeWriteCheck: (@Sendable () -> Void)?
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
    var isWeb: Bool {
      get { ancestors.contains { $0.role == Ancestor.page.role } }
      set { ancestors = newValue ? [.init(role: "AXGroup"), .page] : [.window] }
    }
    var missingBounds = false
    var webNameIsMissing = false
    var names: [ReadOnlyAttribute: String] = [:]
    var scrolled: CGFloat = 0
    var asked: [String] = []
    var texts: [String] = []
    /// Called once, when the reader asks for the last name of the field.
    var beforeLastName: (@Sendable () -> Void)?
    /// A `TextWorld` owns the text. It fills in this state before each answer and takes the writes.
    var beforeAnswer: (@Sendable () -> Void)?
    var takesReplacement: (@Sendable (NSRange, String) -> Void)?
  }
  let state: OSAllocatedUnfairLock<State>
  private let identity: Int?

  /// Without an identity it is the app itself.
  init(_ state: OSAllocatedUnfairLock<State> = .init(initialState: State()), identity: Int? = nil) {
    self.state = state
    self.identity = identity
  }

  var bundleIdentifier: String? { state.withLock { $0.bundle } }
  private func prepare() { state.withLock { $0.beforeAnswer }?() }
  var hasKeyboard: Bool {
    prepare()
    let check = state.withLock { state in
      defer { state.beforeWriteCheck = nil }
      return state.beforeWriteCheck
    }
    check?()
    return state.withLock { $0.hasKeyboard }
  }
  var canReplace: Bool { state.withLock { $0.canReplace } }
  func replace(_ range: NSRange, with text: String) {
    if let take = state.withLock({ $0.takesReplacement }) { return take(range, text) }
    let during = state.withLock { state in
      defer { state.duringWrite = nil }
      return state.duringWrite
    }
    during?()
    edit {
      $0.writes.append(range)
      guard !$0.refuses else { return }
      $0.text = ($0.text as NSString).replacingCharacters(in: range, with: text)
      guard !$0.keepsCaret, NSMaxRange(range) <= $0.caret else { return }
      $0.caret += text.utf16.count - range.length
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
    prepare()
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
    if let error = state.errors[attribute] { return (error, nil) }
    switch attribute {
    case .role: return answer(state.role as CFTypeRef?)
    case .subrole:
      return state.hidesSubrole ? (.cannotComplete, nil) : answer(state.subrole as CFTypeRef?)
    case .protected: return answer(state.isProtected as CFBoolean)
    case .webName:
      return state.webNameIsMissing
        ? (.noValue, nil) : answer(state.isWeb ? (state.names[.webName] ?? "") as CFString : nil)
    case .webClasses:
      return answer(state.names[attribute].map { [$0] as CFArray })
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
    prepare()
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
    case .parent where !isSilent:
      let ancestors = state.withLock { $0.ancestors }
      guard let next = ancestors.first else { return nil }
      let parent = PretendField(identity: -2)
      parent.edit {
        $0.role = next.role
        $0.subrole = next.subrole
        $0.ancestors = Array(ancestors.dropFirst())
      }
      return parent
    case .window where !isSilent: return PretendField(state, identity: -1)
    default: return nil
    }
  }

  func isSame(as other: any ReadOnlyElement) -> Bool {
    (other as? PretendField)?.identity == identity
  }
}

enum ObservedEditor {
  static let native: [Self] = [.textEdit, .oneMarkdown, .scriptEditor]

  case textEdit
  case oneMarkdown
  case scriptEditor
  case webTextArea
  case opaqueScrollArea, opaqueWindow

  var state: PretendField.State {
    var state = PretendField.State()
    switch self {
    case .textEdit:
      state.bundle = "com.apple.TextEdit"
      state.names[.name] = "First Text View"
      state.errors = [.label: .failure]
      state.ancestors = [.scrollArea, .window]
    case .oneMarkdown:
      state.bundle = "com.coderforart.One-Markdown"
      state.errors = [.name: .failure, .label: .failure]
      state.ancestors = [.scrollArea, .window]
    case .scriptEditor:
      state.bundle = "com.apple.ScriptEditor2"
      state.names[.name] = "_NS:336"
      let split = PretendField.Ancestor(role: "AXSplitGroup")
      state.ancestors = [.scrollArea, split, split, .window]
    case .webTextArea:
      state.isWeb = true
    case .opaqueScrollArea, .opaqueWindow:
      state.role = self == .opaqueScrollArea ? "AXScrollArea" : "AXWindow"
      state.canReplace = false
      state.errors[.selection] = .attributeUnsupported
    }
    return state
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

@MainActor final class PretendSpellingDisplay: SpellingDisplay {
  static let box = CGRect(x: 105, y: 40, width: 200, height: 50)
  var onAction: (SpellingRow.ID, SpellingAction) -> Void = { _, _ in }
  var hasRoom = true
  private(set) var rows: [SpellingRow] = []
  private(set) var scene: SuggestionScene?
  private(set) var avoiding: CGRect?
  private(set) var writable = false
  func show(
    _ rows: [SpellingRow], in scene: SuggestionScene, avoiding: CGRect?, writable: Bool
  ) -> CGRect? {
    guard hasRoom else { return nil }
    (self.rows, self.scene, self.avoiding, self.writable) = (rows, scene, avoiding, writable)
    return Self.box
  }
  func hide() { (rows, scene, avoiding) = ([], nil, nil) }
  var words: [String] { rows.map(\.typed) }
}

/// A person at a keyboard, with everything real between the event tap and the display.
@MainActor final class PretendDesk {
  let field = PretendField()
  let display = PretendDisplay()
  let spelling = PretendSpellingDisplay()
  let record: LabsRecord
  let folder: URL
  let defaults: UserDefaults
  let monitor: InputMonitor
  let secure = OSAllocatedUnfairLock(initialState: false)
  let nextPause = OSAllocatedUnfairLock<(@Sendable (Duration) -> Void)?>(initialState: nil)
  /// What the app tells when its focus moves.
  let focusMoved = OSAllocatedUnfairLock<SuggestionReader.Changed?>(initialState: nil)
  let tellsFocus = OSAllocatedUnfairLock(initialState: true)
  let engine: LayoutEngine?
  /// Stand in for the centers of macOS, where every app would hear of a lock.
  let (system, workspace) = (NotificationCenter(), NotificationCenter())
  var handlesLinks = false
  var isLeftOut = false
  private(set) var labs: LabsSuggestions!
  private(set) var made: [String] = []
  private(set) var warnings = 0
  private(set) var acceptances: [DiagnosticEvent] = []
  private(set) var layout = KeyboardLayout.english
  var now = ContinuousClock.now
  /// No process has this number, so no test asks a real app for anything.
  var front: (pid: pid_t, name: String)? = (1_000_000, "Notepad")
  private let suite = TestSettings.suite("PretendDesk")

  init(loads: Bool = true, keyTable: KeyTable? = testKeyTable, command: SessionHarness? = nil) {
    defaults = UserDefaults(suiteName: suite)!
    folder = FileManager.default.temporaryDirectory.appending(
      path: "PretendDesk-\(UUID())", directoryHint: .isDirectory)
    record = LabsRecord(defaults: defaults, folder: folder)
    let engine = loads ? LayoutEngine.shipped() : nil
    self.engine = engine
    let (secure, field) = (secure, field)
    let (focusMoved, tellsFocus) = (focusMoved, tellsFocus)
    monitor = InputMonitor(
      secureInputEnabled: { secure.withLock { $0 } }, isOwnAppFrontmost: { false },
      readCapsLock: { false },
      keyboardID: { command?.field.keyboardID ?? KeyboardLayout.english.rawValue })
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
    parts.makeSpellingDisplay = { [weak self] in
      self?.made.append("spelling")
      return self?.spelling ?? PretendSpellingDisplay()
    }
    parts.uncertain = { [weak self] in self?.warnings += 1 }
    parts.commands = command?.commands
    parts.beginAcceptance = { [weak self] in
      CommandTrace.line(app: nil) { self?.acceptances.append($0) }
    }
    parts.keyTable = { [weak self] in
      self?.made.append("table")
      return keyTable
    }
    parts.bundle = { _ in "test.notepad" }
    parts.select = { [weak self] in
      self?.layout = $0
      command?.field.keyboardID = $0.rawValue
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
    parts.pause = { [nextPause] time in
      let pending = nextPause.withLock { job in
        defer { job = nil }
        return job
      }
      pending?(time)
      await Task.yield()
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
    #expect(await wait { self.record.status == .listening })
  }

  func turnOnSpelling() async {
    record.setSpelling(.thai, enabled: true)
    labs.update()
    #expect(await wait { self.record.status == .listening })
  }

  /// True when it holds and the session has nothing left to do. In the middle of a job the old row is
  /// still on the screen, and a test would take it for the new one.
  func wait(_ isTrue: () -> Bool) async -> Bool {
    await eventually { isTrue() && isIdle }
  }
  /// For a test that stops a job halfway and looks at what is there by then.
  func waitDuringJob(_ isTrue: () -> Bool) async -> Bool { await eventually { isTrue() } }

  /// Watched from outside, so that a job without an end fails one test and does not stop them all.
  private var isIdle: Bool {
    let job = labs.session?.work
    if job != watched {
      (watched, isOver) = (job, job == nil)
      Task {
        await job?.value
        if watched == job { isOver = true }
      }
    }
    return isOver
  }
  private var watched: Task<Void, Never>?
  private var isOver = true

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

  /// Return comes on the thread of the event tap, as on a Mac. What stands in the field when the tap
  /// lets the key go is what a chat would send.
  func pressReturn(_ flags: CGEventFlags = []) async -> (sent: String, waited: Duration) {
    now += .milliseconds(200)
    let (monitor, state, now) = (monitor, field.state, now)
    return await withCheckedContinuation { reply in
      Thread.detachNewThread {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)!
        event.flags = flags
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let start = ContinuousClock.now
        let passes = monitor.handle(.keyDown, event, now: now) != nil
        let waited = start.duration(to: .now)
        reply.resume(returning: (passes ? state.withLock { $0.text } : "Return is lost", waited))
      }
    }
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
    event.location = CGPoint(x: 600, y: 600)
    _ = monitor.handle(.scrollWheel, event, now: now)
  }

  var letters: Int { monitor.keyHistory.withLock { $0?.count ?? -1 } }

  /// The engine offers "meeting" for the second word.
  func typeWrongWord() async {
    type("พรุ่งนี้มี ", .thai)
    type("ทำำะรืเ ")
    rest()
    #expect(await wait { self.display.word != nil })
  }
}
