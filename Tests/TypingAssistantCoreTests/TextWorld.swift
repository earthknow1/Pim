import AppKit
import ApplicationServices
import CoreMedia

@testable import TypingAssistant
@testable import TypingAssistantCore

/// One thing that happens. The user, the app, another app or macOS does it, never Pim.
enum TextEvent: Equatable {
  // The user
  case type(String)
  case backspace, arrowLeft
  /// A click at this part of the text, in percent.
  case click(Int)
  case select(from: Int, to: Int)
  case selectAgain
  case copy, scroll
  case switchApp, switchBack
  case openPanel, closePanel
  case holdModifiers, releaseModifiers
  case press(ShortcutAction)
  case pressReplace
  /// The main thread did not answer the event tap in time. The press does nothing and Pim says so,
  /// unless a correction that is under way explains the wait.
  case pressWhileBusy
  /// Presses the keys with these English letters, whatever layout is on.
  case keys(String)
  /// The hands rest long enough for the suggestion line.
  case rest
  case clickLine
  case dictate, stopDictating, cancelDictation
  /// The decoder has heard more words, and with `isLast` it is done.
  case hear(String, isLast: Bool)
  // The app
  case appInserts(String, atStart: Bool)
  case appClears
  case appMovesFocus, appReturnsFocus
  case turnsIntoPassword
  case closes
  case swapsNode
  case missesAnswers(Int)
  case answersInputLate(Int)
  case freezes(Int)
  // Anybody else
  case anotherAppComesForward
  case panelComesForward
  case otherCopy(ClipboardEntry)
  case poll
  case minutePasses
  /// A minute for the suggestion line, and its own check has not run since.
  case offerRunsOut
  /// The user waits long enough for Auto.
  case pause

  var isPress: Bool {
    switch self {
    case .press, .pressReplace: true
    default: false
    }
  }
}

enum ClipboardEntry: String, CaseIterable {
  case plain, rich, twoItems, image, empty, hostOnly, password, temporary

  var isProtected: Bool { self == .password || self == .temporary }

  func items(_ number: Int) -> [MemoryCompatibilityPasteboard.Item] {
    func data(_ text: String) -> Data { Data(text.utf8) }
    let text = (NSPasteboard.PasteboardType.string, data("8iy[ copy \(number)"))
    return switch self {
    case .plain, .hostOnly: [[text]]
    case .rich: [[(.html, data("<b>copy \(number)</b>")), text, (.rtf, data("rtf \(number)"))]]
    case .twoItems: [[text], [(.fileURL, data("file:///copy-\(number)")), text]]
    case .image: [[(.png, Data([0x89, 0x50, UInt8(number % 250)]))]]
    case .empty: []
    case .password: [[text, (.init("org.nspasteboard.ConcealedType"), Data())]]
    case .temporary: [[text, (.init("org.nspasteboard.TransientType"), Data())]]
    }
  }
}

struct TextStep: Equatable, CustomStringConvertible {
  /// Questions that Pim asks after the step before. Without a running command 0 means that Pim's
  /// main thread has not run in between, and everything else that all is quiet.
  var wait: Int
  var event: TextEvent

  var description: String { "\(event) (after \(wait))" }
}

struct TextScenario: CustomStringConvertible {
  var seed: UInt64 = 0
  var habits = AppHabits()
  var text = "I said wmp"
  var selection = NSRange(location: 10, length: 0)
  var keyboard = KeyboardLayout.english
  var clipboard = ClipboardEntry.plain
  var automatic = false
  var answer = "ไทย"
  var answersInPlace = true
  /// Turns of the main queue that pass before a key reaches the session.
  var slowMain = 0
  /// Nil: only the commands run, without the suggestion line and voice.
  var others: OtherWriters?
  var steps: [TextStep] = []

  struct OtherWriters: Equatable {
    var line: DetectionMode?
    /// How Pim can change the second field of the app.
    var secondWay = AppHabits.Way.range
  }

  var description: String {
    """
    seed \(seed)
      app: \(habits.difference)
      text: \(text.debugDescription), selected \(selection.location)+\(selection.length), \
    keyboard \(keyboard == .thai ? "Thai" : "English"), clipboard \(clipboard.rawValue)\
    \(automatic ? ", Auto" : "")\(others.map { ", line \($0.line.map { "\($0)" } ?? "off"), second field \($0.secondWay.rawValue)" } ?? "")\(slowMain > 0 ? ", main queue \(slowMain) turns behind" : "")\
    \(steps.contains { $0.event == .press(.rewrite) } ? ", answer \(answer.debugDescription)\(answersInPlace ? "" : " in a card")" : "")
    \(steps.map { "  - \($0)" }.joined(separator: "\n"))
    """
  }
}

/// Two apps, a clipboard, a keyboard and Pim's real command code. Every question that Pim asks is
/// a moment at which something else can happen.
@MainActor final class TextWorld {
  @MainActor final class App {
    let pid: pid_t
    let window: AXUIElement
    var focused: SimulatedField?
    init(pid: pid_t) {
      self.pid = pid
      window = AXUIElementCreateApplication(pid + 50)
    }
  }

  @MainActor final class Command {
    struct Start {
      let field: SimulatedField?
      var units: [TextUnit]
      var selection: NSRange
      var version: Int
    }

    enum Writer { case command, line, voice }

    let number: Int
    /// Nil for a correction that Auto makes, and for words that voice writes.
    let action: ShortcutAction?
    fileprivate(set) var writer: Writer
    /// The words of voice belong to one dictation, and an edit in between starts a new part of it.
    fileprivate(set) var dictation: Dictation?
    var line: SuggestionOutcome?
    /// What the line put in the place of its range.
    fileprivate var lineText: String?
    fileprivate(set) var keyboard: String
    /// The press, and from the start of the work the time that counts.
    var started = ContinuousClock.now
    let heldModifiers: Bool
    /// Pim has asked what it can do here.
    var beganAt: Int?
    var endedAt = 0
    var hasBegun: Bool { beganAt != nil }
    /// The same turn of the main queue: Pim still looks which field it is.
    var isLooking = false
    var ended: ContinuousClock.Instant?
    var start: Start?
    var status: CommandStatus?
    var said: [String] = []
    var acted = false
    var wrote = false
    var pieces = 0
    var axWrites: [TestField.AXSetter.Kind] = []
    var arrows = 0
    /// When Pim asked for its selection, and if it could read it soon after.
    var askedForSelection: ContinuousClock.Instant?
    var sawSelection = false
    var pasted = false
    var retyped = false
    var interrupted = false
    /// The user typed, clicked or moved after Pim had begun, so the first place still counts.
    var heardUser = false
    /// Something changed after Pim's last question, so it could not know.
    var raced = false
    /// The app gave no answer once.
    var missedAnswer = false
    /// The user went elsewhere with a click, an arrow, a shortcut or another app.
    var movedOn = false
    /// A known limit made the outcome open.
    var known: String?
    var inApp = 0
    var judged = false

    init(
      number: Int, action: ShortcutAction?, keyboard: String, heldModifiers: Bool,
      writer: Writer = .command
    ) {
      self.writer = writer
      self.number = number
      self.action = action
      self.keyboard = keyboard
      self.heldModifiers = heldModifiers
    }

    var name: String {
      let kind = action?.rawValue ?? (writer == .voice ? "words" : "auto")
      return "command \(number) (\(writer == .command ? "" : "\(writer) ")\(kind))"
    }
  }

  /// One dictation as the person and the event tap see it.
  @MainActor final class Dictation {
    fileprivate var id: UUID?
    /// The tap still sends the edits of the user to it.
    fileprivate var isHeard = true
    fileprivate var isFinishing = false
    fileprivate var latestEdit: CMTime?
    fileprivate var field: SimulatedField?
    /// The words since the last edit, and every state of them that the decoder has reported.
    fileprivate var words = ""
    fileprivate var heard: [String] = []
    /// Counts the edits, as the decoder starts again behind each of them.
    fileprivate var segment = 0
    /// The commands that wrote these words.
    fileprivate var authors: Set<Int> = []
  }

  struct Fault: Equatable {
    let rule: String
    let text: String
  }

  /// What one reader of Pim knows of the apps. The commands and voice have a field each, as in the
  /// app, and the suggestion line has a reader.
  @MainActor private final class Eye {
    let field = TestField("")
    var isHolding = false
    /// The element that `AccessibilityText` would keep.
    var saved: SimulatedField?
    var savedNode = 0
    var told: [ObjectIdentifier: Int] = [:]
    var toldFocus = 0
    var toldSecret = 0
    var toldFront = 0
    var writeOrigin = UUID()
    var writeTarget: SimulatedField?
    var writePID: pid_t = 0
  }

  private struct Waiting {
    var typing = 0
    var input = 0
    var scrolls = 0
    var shortcuts = 0
  }

  let scenario: TextScenario
  private let commandEye = Eye()
  /// The one that asks now.
  private lazy var eye = commandEye
  /// The field of the commands. It also knows the keyboard of the Mac.
  var field: TestField { commandEye.field }
  let board = MemoryCompatibilityPasteboard()
  let app = App(pid: 42_424)
  let other = App(pid: 42_425)
  let main: SimulatedField
  let second: SimulatedField
  private let elsewhere: SimulatedField
  private let voiceEye = Eye()
  private let lineEye = Eye()
  private var eyes: [Eye] { voice == nil ? [commandEye] : [commandEye, voiceEye] }
  private var voice: VoiceSession!
  private var dictation: Dictation?
  private var line: WorldLine?
  private var lineFields: [String: PretendField] = [:]
  /// Presses that the event tap has taken and not delivered.
  private var presses: [Command] = []
  private var knownKeyboard = ""
  /// Two writers of Pim were at work in the same moment.
  private(set) var overlaps = 0
  private var voiceFailures: [VoiceSpeechError] = []
  private var busyNotices = 0
  private var fields: [SimulatedField] { [main, second, elsewhere] }
  private(set) var session: CommandSession!
  private var commands: CommandController!
  private var compatibility: CompatibilityController!
  private var retype: RetypeController!
  private(set) var records: [Command] = []
  private(set) var faults: [Fault] = []
  private(set) var log: [String] = []
  private(set) var races = 0
  private(set) var knownLimits: [String: Int] = [:]
  private(set) var longest = Duration.zero
  private(set) var outcomes: [String: Int] = [:]

  private var current: Command?
  private var front: App
  private var panelIsOpen = false
  private var modifiers: CGEventFlags = []
  private var modifierQuestions = 0
  private var steps: [TextStep]
  private var questions = 0
  private var lastFired = 0
  private var isAsking = false
  private var waiting = Waiting()
  private var outstanding = 0
  private var appQueue: [(due: Int, work: () -> Void)] = []
  private var notifications: [(due: Int, work: () -> Void)] = []
  /// Keys and clicks that Pim has seen and the app has not handled.
  private var userWorkInApp = 0
  private var missingAnswers = 0
  private var lateInputAnswers = 0
  /// Counts moves of the focus inside an app, and of the keyboard between apps and panels.
  private var focusVersion = 0
  /// The same for a field that turned into a password field. The same element can be both.
  private var secretVersion = 0
  private var frontVersion = 0
  private var timers: [(timer: Timer, action: () -> Void)] = []
  private var copies = 0
  /// What the user or another app put on the clipboard last.
  private var userCopy: [MemoryCompatibilityPasteboard.Item]
  private var userCopyIsHostOnly = false
  private var copyRequest: Int?
  private var copySent = ContinuousClock.now
  private var copiedAt = -1
  /// Cleared, and the text comes in a moment.
  private var isHalfCopied = false
  private var clipboardIsOpen = false
  /// The fields that got what the user typed since the last click or arrow.
  private var typedInRun: Set<ObjectIdentifier> = []
  /// The focus moved between a letter and the moment when Pim heard of it.
  private var movedBeforeLook = false
  private var readsBeforeSecret = 0
  private var isLooking = false
  private let isVerbose: Bool
  private let born = ContinuousClock.now
  private struct Change {
    let before: String
    let after: String
    let authors: Set<Int>
    let undone: Bool
    /// Pim read the result, so the same key may take it back.
    var verified: Bool
    var madeAt = 0
    /// Retype leaves nothing that an Undo can take back.
    var isRetype = false
  }
  private var lastChange: Change?
  /// After a race nobody knows what Undo has to bring back.
  private var hasLostTrack = false
  /// Orders commands and events.
  private var clock = 0
  /// Typed, clicked or selected. The repair key looks at the new place from then on.
  private var touchedAt: [Int] = []
  /// Another app or a minute: Undo is over.
  private var forgotAt: [Int] = []
  /// Rounds in which Pim asked nothing.
  private var quiet = 0
  private var shownAnswer: CommandSession.AIResult?

  init(_ scenario: TextScenario, isVerbose: Bool = false) {
    self.isVerbose = isVerbose
    self.scenario = scenario
    steps = scenario.steps
    main = SimulatedField(
      "field", pid: 910_001, text: scenario.text, selection: scenario.selection,
      habits: scenario.habits)
    second = SimulatedField(
      "second field", pid: 910_002, text: "second l;ylfu",
      selection: NSRange(location: 13, length: 0),
      habits: AppHabits(way: scenario.others?.secondWay ?? scenario.habits.way))
    elsewhere = SimulatedField(
      "other app", pid: 910_003, text: "other 8iy[", selection: NSRange(location: 10, length: 0),
      habits: AppHabits())
    app.focused = main
    other.focused = elsewhere
    front = app
    userCopy = []
    copyByOther(scenario.clipboard)
    board.onSnapshot = { [unowned self] in
      if !isLooking, isHalfCopied {
        known("a copy of the user that Pim met half finished", current)
        clipboardIsOpen = true
      }
      if !isLooking, board.holdsProtectedCopy { fault("C2", "Pim reads a protected clipboard") }
    }
    connect(commandEye)
    connectSession()
    if let others = scenario.others { connect(others) }
  }

  // MARK: Wiring

  /// Everything that happens inside belongs to the reader that asks.
  private func through<Answer>(_ eye: Eye, _ ask: () -> Answer) -> Answer {
    let last = self.eye
    self.eye = eye
    defer { self.eye = last }
    return ask()
  }

  private func connect(_ eye: Eye) {
    let field = eye.field
    field.keyboardID = scenario.keyboard.rawValue
    field.onContextRead = { [unowned self] in through(eye) { readContext() } }
    field.afterContextRead = { [unowned self] in question() }
    field.onCountRead = { [unowned self] in
      through(eye) {
        question("count \(eye.saved?.shown.count.map(String.init) ?? "-")")
        load()
      }
    }
    field.readCharacterCount = { [unowned self] in
      eye.saved.flatMap { isInFront($0) ? $0.shown.count : nil }
    }
    field.rangeContext = { [unowned self, unowned field] in
      through(eye) {
        guard field.readsSavedField || eye.isHolding else { return field.context }
        question()
        guard let saved = eye.saved, isInFront(saved) else { return nil }
        load()
        return TextContext(origin: field.origin, selection: saved.shown.selection)
      }
    }
    field.mayRead = { range in
      guard let places = Range(range) else { return false }
      return eye.saved?.shown.unreadable.intersects(integersIn: places) != true
    }
    field.afterRead = { [unowned self] in question("after reading \($0)") }
    field.beforeHolds = { eye.isHolding = true }
    field.afterHolds = { eye.isHolding = false }
    field.onKeyboardQuestion = { [unowned self, unowned field] in
      question()
      field.keyboardIsElsewhere = panelIsOpen || front.pid != eye.writePID
      eye.toldFront = frontVersion
    }
    field.afterKeyboardQuestion = { [unowned self] in question() }
    field.keyboardModifiers = { [unowned self] in askModifiers() }
    field.canDispatch = { [unowned self, unowned field] evidence in
      evidence.permitsKeyboardPost(
        secureInput: hidesKeys, origin: field.origin, expectedOrigin: eye.writeOrigin,
        foregroundPID: front.pid, destination: eye.writePID)
    }
    field.willReplace = { [unowned self, unowned field] in
      eye.writeOrigin = field.origin
      eye.writeTarget = eye.saved
      eye.writePID = front.pid
      let habits = eye.saved?.habits ?? .init()
      field.rejectsSelect = habits.way == .arrowKeys
      field.axSetter =
        switch habits.way {
        case .range: setter(.range, of: eye)
        case .selectedText, .terminal: setter(.selectedText, of: eye)
        default: nil
        }
    }
    field.setSelection = { [unowned self] range in through(eye) { select(range) } }
    field.keyboardEvents = { [unowned self] event in
      guard event.type == .keyDown else { return true }
      through(eye) { receive(event, in: eye.writePID) }
      return true
    }
  }

  private func setter(_ kind: TestField.AXSetter.Kind, of eye: Eye) -> TestField.AXSetter {
    .init(
      kind: kind, isFront: { [unowned self] in !hidesKeys && front.pid == eye.writePID },
      write: { [unowned self] range, text in through(eye) { write(kind, range, text) } })
  }

  private func focusedElement() -> AXUIElement? {
    question()
    // A terminal that hides its cursor says nothing about its panes either.
    guard let focused = front.focused, focused.habits.way != .prompt else { return nil }
    eye.toldFocus = focusVersion
    return focused.element
  }

  private var environment: ReplacementEnvironment {
    ReplacementEnvironment(
      processTrusted: { true },
      secureInputEnabled: { [unowned self] in
        if hidesKeys { eye.toldSecret = secretVersion }
        return hidesKeys
      },
      frontmostPID: { [unowned self] in
        question()
        eye.toldFront = frontVersion
        return panelIsOpen ? nil : front.pid
      },
      frontAppPID: { [unowned self] in
        question()
        eye.toldFront = frontVersion
        return front.pid
      },
      focusedElement: { [unowned self] _ in focusedElement() },
      typingField: { [unowned self] _ in focusedElement() },
      focusedWindow: { [unowned self] _ in front.window },
      subrole: { [unowned self] element in
        question()
        eye.toldSecret = secretVersion
        let field = front.focused.flatMap { CFEqual($0.element, element) ? $0 : nil }
        return field?.isPassword == true
          ? (.success, kAXSecureTextFieldSubrole) : (.attributeUnsupported, nil)
      },
      selectedRange: { [unowned self] _ in
        guard let focused = front.focused, focused.habits.way.showsText else { return nil }
        return focused.shown.selection
      },
      isTerminal: { [unowned self] _ in front.focused?.habits.way.isTerminal == true },
      keyboardID: { [unowned self] in field.keyboardID },
      selectKeyboard: { [unowned self] in field.selectKeyboard($0) },
      modifiers: { [unowned self] in askModifiers() },
      hasPendingKeyOrClick: { [unowned self] in keyOrClickWaits },
      post: { [unowned self] event, pid in
        guard event.type == .keyDown else { return }
        receive(event, in: pid)
      })
  }

  private func connect(_ others: TextScenario.OtherWriters) {
    connect(voiceEye)
    voiceEye.field.forDictation = true
    voice = VoiceSession(
      field: voiceEye.field,
      mayWrite: { [unowned self] in dictation?.isHeard == true && front === app && !hidesKeys },
      latestEdit: { [unowned self] in dictation?.latestEdit })
    knownKeyboard = field.keyboardID
    guard let mode = others.line else { return }
    let line = WorldLine(
      mode,
      view: .init(
        focused: { [unowned self] in lineField() },
        front: { [unowned self] in panelIsOpen ? nil : front.pid },
        hidesKeys: { [unowned self] in hidesKeys },
        keyboard: { [unowned self] in field.keyboardID },
        select: { [unowned self] in field.selectKeyboard($0) },
        ask: { [weak self] ask in Self.onMain { if self != nil { ask() } } }),
      commands: commands,
      outcome: { Press.command?.line = $0 })
    self.line = line
  }

  /// The reader of the line has a thread of its own, and the world lives on the main one. The
  /// question still belongs to the press that the reader works for.
  private nonisolated static func onMain(_ ask: @escaping @MainActor @Sendable () -> Void) {
    let pressed = Press.command
    DispatchQueue.main.sync {
      MainActor.assumeIsolated { Press.$command.withValue(pressed) { ask() } }
    }
  }

  private func openLine() async {
    guard let line else { return }
    await line.open()
    let take = line.monitor.onSentenceCommand
    line.monitor.onSentenceCommand = { [unowned self] id in
      guard !presses.isEmpty else { return fault("B2", "the line takes a press that nobody made") }
      let command = presses.removeFirst()
      lineWorks(on: command) { take(id) }
    }
    line.monitor.onAction = { [unowned self] action in
      guard !presses.isEmpty else { return fault("B2", "\(action) without a press") }
      deliver(presses.removeFirst(), action)
    }
  }

  private func connectSession() {
    commands = CommandController(field: field) { [unowned self] _, _, _ in
      for _ in 0..<4 {
        question()
        try await Task.sleep(for: .milliseconds(1))
      }
      return scenario.answer
    }
    commands.pendingTypingUnits = { [unowned self] in waiting.typing }
    commands.hasPendingKeyOrClick = { [unowned self] in keyOrClickWaits }
    commands.hasPendingAutoInterruption = { [unowned self] in
      waiting.input + waiting.scrolls + waiting.shortcuts > 0
    }
    compatibility = CompatibilityController(pasteboard: board, environment: environment)
    retype = RetypeController(
      enabled: { true },
      hasPendingInput: { [unowned self] in keyOrClickWaits || waiting.scrolls > 0 },
      environment: environment)
    session = CommandSession(
      commands: commands, compatibility: compatibility, retype: retype,
      target: { [unowned self] in target($0) },
      resultMode: { [unowned self] _ in
        scenario.answersInPlace ? .replaceWhenPossible : .suggestFirst
      },
      emit: { [unowned self] in show($0) },
      count: { [unowned self] action, _, status in
        guard let command = active, command.action == action else { return }
        command.status = status
        if action == nil { end(command) }
      },
      timeToSeeResult: .zero,
      startExpiry: { [unowned self] action in
        let timer = Timer(timeInterval: 60, repeats: false) { _ in }
        timers.append((timer, action))
        return timer
      })
  }
}

// MARK: What Pim asks

extension TextWorld {
  private var isSecure: Bool { front.focused?.isPassword == true }
  /// macOS hides every key from Pim while an app asks for secure input.
  private var hidesKeys: Bool {
    isSecure && (!scenario.habits.hidesSecureInput || scenario.habits.way.isTerminal)
  }
  private var keyOrClickWaits: Bool { waiting.typing > 0 || waiting.input > 0 }

  private func isInFront(_ field: SimulatedField) -> Bool {
    !isSecure && (front === app) == (field === main || field === second)
  }

  /// Pim waits for an answer. Everything that is due happens now.
  private func question(_ about: String = "") {
    guard !isAsking else { return }
    if isVerbose, !about.isEmpty { note("    \(questions) asks \(about)") }
    isAsking = true
    defer { isAsking = false }
    questions += 1
    through(commandEye) {
      workApps()
      fireDue()
      publish()
    }
    for eye in eyes {
      eye.field.protected = isSecure
      eye.field.keyboardIsElsewhere = panelIsOpen
    }
    guard let line else { return }
    line.setHidesKeys(hidesKeys)
    if field.keyboardID != knownKeyboard {
      knownKeyboard = field.keyboardID
      toMain(nil) { line.session?.layoutChanged() }
    }
  }

  private func workApps() {
    while let next = appQueue.first, next.due <= questions {
      appQueue.removeFirst()
      next.work()
    }
    while let index = notifications.firstIndex(where: { $0.due <= questions }) {
      notifications.remove(at: index).work()
    }
  }

  private func publish() {
    for field in fields {
      let seen = field.publish(at: questions)
      guard field === commandEye.saved, let delay = field.habits.notifiesAfter else { continue }
      if seen.text { notify(after: delay) { $0.textDidChange(valueChanged: true) } }
      if seen.selection { notify(after: delay) { $0.textDidChange() } }
    }
  }

  private func notify(after delay: Int, _ tell: @escaping (CommandSession) -> Void) {
    notifications.append(
      (
        questions + delay,
        { [unowned self] in
          toMain(nil) { [unowned self] in FocusedElement.withInputBudget { tell(session) } }
        }
      ))
  }

  private func readContext() {
    question(
      "context \(eye.saved.map { "\($0.shown.selection) \($0.shown.text.debugDescription)" } ?? "-")"
    )
    // A panel hides the field and leaves it known, but not from Pim's own write.
    guard !panelIsOpen || eye.field.isWriting else { return }
    if lateInputAnswers > 0, FocusedElement.isInputQuery {
      lateInputAnswers -= 1
      _ = FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
        FocusedElement.query(AXUIElementCreateApplication(999_991)) { .cannotComplete }
      }
      eye.field.exposesContext = false
      return
    }
    let now = front.focused
    (eye.toldFocus, eye.toldFront, eye.toldSecret) = (focusVersion, frontVersion, secretVersion)
    let answers = missingAnswers == 0
    if !answers {
      missingAnswers -= 1
      active?.missedAnswer = true
    }
    guard answers, let now, !now.isPassword, now.habits.way.showsText else {
      eye.field.exposesContext = false
      eye.field.origin = UUID()
      eye.saved = nil
      return
    }
    if eye.saved !== now || eye.savedNode != now.node {
      eye.field.origin = UUID()
      eye.saved = now
      eye.savedNode = now.node
    }
    eye.field.exposesContext = true
    eye.field.isTerminal = now.habits.way == .terminal && now === main
    load()
  }

  /// The field with the focus, as the reader of the line gets it.
  private func lineField() -> WorldApp.Focused {
    question("focus for the line")
    guard missingAnswers == 0 else {
      missingAnswers -= 1
      return (.cannotComplete, nil)
    }
    guard let focused = front.focused else { return (.noValue, nil) }
    (lineEye.toldFocus, lineEye.toldFront) = (focusVersion, frontVersion)
    let node = focused.node
    let name = "\(focused.name) \(node)"
    if let known = lineFields[name] { return (.success, known) }
    let view = PretendField(identity: lineFields.count + 1)
    lineFields[name] = view
    view.edit {
      $0.beforeAnswer = { [weak self, weak focused] in
        Self.onMain { if let self, let focused { self.show(focused, node: node, in: view) } }
      }
      $0.takesReplacement = { [weak self, weak focused] range, text in
        Self.onMain { if let self, let focused { self.lineWrites(range, text, in: focused) } }
      }
    }
    return (.success, view)
  }

  private func show(_ field: SimulatedField, node: Int, in view: PretendField) {
    question()
    let isSilent = missingAnswers > 0 || node != field.node
    if missingAnswers > 0 { missingAnswers -= 1 }
    let shown = field.shown
    let (isPassword, showsText) = (field.isPassword, field.habits.way.showsText)
    let hasKeyboard = front.focused === field && !panelIsOpen && !hidesKeys
    let isWritable = field.habits.way == .range
    lineEye.toldSecret = secretVersion
    if hasKeyboard { (lineEye.toldFocus, lineEye.toldFront) = (focusVersion, frontVersion) }
    if !isSilent { lineEye.told[ObjectIdentifier(field)] = shown.version }
    view.edit {
      $0.text = shown.text
      ($0.caret, $0.selected) = (shown.selection.location, shown.selection.length)
      $0.role = showsText ? "AXTextArea" : "AXGroup"
      $0.isProtected = isPassword
      $0.isSilent = isSilent
      $0.hasKeyboard = hasKeyboard
      $0.canReplace = isWritable
    }
  }

  /// Copies what the AX tree shows of the saved field into the text view of the double.
  private func load() {
    guard let saved = eye.saved else { return }
    let shown = saved.shown
    if eye.field.view.string != shown.text { eye.field.view.string = shown.text }
    eye.field.reportedSelection = shown.selection
    if let current = active, shown.selection.length > 0, saved.selectedBy == .pim(current.number),
      current.inApp == 0, saved.isSettled, let asked = current.askedForSelection,
      asked.duration(to: .now) < .milliseconds(80)
    {
      current.sawSelection = true
    }
    eye.told[ObjectIdentifier(saved)] = shown.version
  }

  private func askModifiers() -> CGEventFlags {
    question()
    return modifiers
  }

  private func target(_ request: CommandSession.TargetRequest) -> CommandSession.Target? {
    let command = begin(request.action)
    question()
    (eye.toldFront, eye.toldSecret) = (frontVersion, secretVersion)
    let focused = front.focused
    // A terminal says nothing about its panes.
    if focused?.habits.way != .prompt || !command.acted { eye.toldFocus = focusVersion }
    if !command.acted { command.start = snapshot(focused) }
    if panelIsOpen {
      return .init(method: .clipboardFree, blocked: .keyboardElsewhere, bundle: "app")
    }
    if isSecure { return .init(method: .clipboardFree, blocked: .unavailable, bundle: "app") }
    let habits = focused?.habits
    let shows = habits?.way.showsText == true
    let writes = [.range, .selectedText, .terminal].contains(habits?.way)
    let context = shows ? field.context : nil
    if request.action?.isAI == true {
      let selected = shows ? focused.map { $0.shown } : nil
      let text = selected.flatMap { shown -> String? in
        guard shown.selection.length > 0,
          let places = Range(shown.selection), !shown.unreadable.intersects(integersIn: places)
        else { return nil }
        return (shown.text as NSString).substring(with: shown.selection)
      }
      return .init(
        method: writes ? .clipboardFree : .keyboard, blocked: nil, bundle: "app",
        hasSelection: text != nil, readableSelection: text,
        selectionOrigin: focused.flatMap { focused in
          text.map { _ in
            .init(
              element: focused.element, focus: focused.element, window: front.window,
              range: focused.shown.selection, marker: nil)
          }
        },
        canReplaceAI: { [unowned self, weak focused] in
          guard let focused, front.focused === focused, !focused.isPassword else { return false }
          return focused.shown.selection == selected?.selection
        })
    }
    let facts = focused.map { focused in
      AccessibilityText.FieldFacts(
        exposesInsertionPoint: shows, writable: writes,
        allowsRetype: focused.habits.way.allowsRetype)
    }
    let plan = AppDelegate.commandPlan(facts: facts, sourceReadable: { context != nil })
    return .init(
      method: plan.method, blocked: plan.blocked, bundle: "app",
      retype: request.action == .layout && plan.blocked == .noInsertionPoint
        && facts?.allowsRetype == true,
      allowsClipboardFallback: true, layoutContext: context)
  }

  private func show(_ effect: CommandSession.Effect) {
    switch effect {
    case .showNotice(S.busyShortcut.s, _, _): busyNotices += 1
    case .showNotice(let text, _, _): active?.said.append(text)
    case .showAIResult(let result): shownAnswer = result
    case .hideAIResult, .showAIFailure: shownAnswer = nil
    default: break
    }
  }
}

// MARK: What Pim does

/// Every task that the session starts for a press inherits it. Auto has none.
/// Outside the class, because Swift 6.3 gives the macro's storage in there the main actor.
private enum Press {
  @TaskLocal static var command: TextWorld.Command?
}

extension TextWorld {
  private enum Act { case select, extend, move, write, copy, paste, undo }

  /// The command that works now.
  private var active: Command? { Press.command ?? current }

  private func begin(_ action: ShortcutAction?) -> Command {
    // Pim asks for the target again around a Retype and for an answer in a card.
    if let pressed = Press.command, pressed.hasBegun { return pressed }
    let command =
      Press.command
      ?? Command(
        number: records.count + 1, action: action, keyboard: field.keyboardID,
        heldModifiers: !modifiers.isEmpty)
    if Press.command == nil { records.append(command) }
    // The session waits for one command before it looks at the next.
    if let current { end(current) }
    clock += 1
    command.beganAt = clock
    command.started = .now
    command.keyboard = field.keyboardID
    command.isLooking = true
    DispatchQueue.main.async { command.isLooking = false }
    current = command
    command.start = snapshot(front.focused)
    return command
  }

  /// The line and voice begin without asking for a target, and nobody waits for them.
  private func start(_ command: Command, by writer: Command.Writer) {
    clock += 1
    command.writer = writer
    command.beganAt = clock
    command.started = .now
    command.keyboard = field.keyboardID
    command.start = snapshot(front.focused)
  }

  private func made(_ writer: Command.Writer, _ action: ShortcutAction?) -> Command {
    let command = Command(
      number: records.count + 1, action: action, keyboard: field.keyboardID,
      heldModifiers: !modifiers.isEmpty, writer: writer)
    records.append(command)
    return command
  }

  /// A press or a click that the line has taken.
  private func lineWorks(on command: Command, _ take: () -> Void) {
    start(command, by: .line)
    Press.$command.withValue(command) { take() }
    endWithLine(command)
  }

  private func endWithLine(_ command: Command) {
    Task { @MainActor [self] in
      await line?.session?.work?.value
      end(command)
    }
  }

  private func lineWrites(_ range: NSRange, _ text: String, in target: SimulatedField) {
    through(lineEye) {
      let command: Command
      if let pressed = Press.command, pressed.writer == .line, pressed.ended == nil {
        command = pressed
      } else {
        command = made(.line, nil)
        start(command, by: .line)
        endWithLine(command)
      }
      // The tap can note a key between the last look of the line and its write.
      if keyOrClickWaits { command.raced = true }
      lineEye.writeTarget = target
      lineEye.writePID = front.pid
      command.lineText = text
      _ = Press.$command.withValue(command) { write(.range, range, text) }
    }
  }

  private func snapshot(_ field: SimulatedField?) -> Command.Start {
    .init(
      field: field, units: field?.units ?? [], selection: field?.selection ?? NSRange(),
      version: field?.disturbed ?? 0)
  }

  private func note(_ text: String) {
    guard isVerbose else { return log.append(text) }
    let time = born.duration(to: .now) / .milliseconds(1)
    log.append("\(Int(time)) ms, \(questions): \(text)")
  }

  private func fault(_ rule: String, _ text: String) {
    faults.append(Fault(rule: rule, text: text))
    note("!! \(rule) \(text)")
  }

  private func act(_ act: Act, on target: SimulatedField?) -> Command? {
    guard let command = active else {
      fault("B2", "\(act) without any command")
      return nil
    }
    if command.ended != nil { fault("B2", "\(act) after the end of \(command.name)") }
    note("Pim: \(act) for \(command.name)")
    if let start = command.start, !command.acted, !command.heardUser,
      let field = start.field, field === target, field.disturbed > start.version
    {
      // Only the app changed something, and Pim has looked again.
      command.start = snapshot(field)
    }
    let first = act == .write && !command.wrote || [.extend, .copy, .paste, .undo].contains(act)
    for other in records where other !== command && other.ended == nil && other.wrote {
      guard other.writer != command.writer,
        target?.edits.contains(where: { $0.author == .pim(other.number) }) == true
      else { continue }
      overlaps += 1
      (other.raced, command.raced) = (true, true)
      note("  \(other.name) is still at work")
    }
    if first || act == .select, keyOrClickWaits, command.writer == .voice, command.action == .undo {
      known("Undo of a dictation does not look for waiting keys", command)
    } else if first || act == .select, keyOrClickWaits, command.writer != .line {
      fault("S4", "\(act) of \(command.name) while a key or click waits")
    }
    let hadWritten = command.wrote
    command.acted = true
    command.isLooking = false
    if act == .select || act == .extend {
      command.askedForSelection = .now
      command.sawSelection = false
    }
    if !command.wrote, userWorkInApp > 0 { command.raced = true }
    if act == .write || act == .paste || act == .undo { command.wrote = true }
    if act == .write, let target, target.habits.way.allowsRetype, !command.retyped {
      command.retyped = true
      if typedInRun.count != 1 || movedBeforeLook {
        // Pim asks at the first letter of a run where the focus is, and the app may not know.
        known("Pim could not see the field of the typing", command)
      }
      typedInRun = []
      movedBeforeLook = false
    }
    if let target {
      let knows = eye.told[ObjectIdentifier(target)] ?? -1
      // Pim's own change before this command can also be missing from what the app shows.
      let last = hadWritten && act != .undo ? target.disturbed : target.version
      if target.habits.way.showsText, last > knows, act != .move { command.raced = true }
      if hadWritten, target.habits.reply == .deniesAndWrites, target.version > knows {
        known("the app says no, writes and shows it too late", command)
      }
      if eye.toldFocus < focusVersion || eye.toldFront < frontVersion
        || eye.toldSecret < secretVersion
      {
        command.raced = true
      }
      if target.isPassword {
        if command.raced { races += 1 } else { fault("S2", "\(act) in a password field") }
      }
      if let start = command.start, start.field !== target {
        if command.raced {
          races += 1
        } else {
          fault("S1", "\(act) of \(command.name) goes to the \(target.name)")
        }
      }
    }
    return command
  }

  /// The app gets something from Pim. It works in the order of arrival.
  private func toApp(_ command: Command?, _ work: @escaping () -> Void) {
    command?.inApp += 1
    inApp { [unowned self] in
      work()
      command?.inApp -= 1
      publish()
    }
  }

  private func inApp(after delay: Int = 0, _ work: @escaping () -> Void) {
    let due = max(appQueue.last?.due ?? 0, questions + scenario.habits.handlesAfter + delay)
    if appQueue.isEmpty, due <= questions { return work() }
    appQueue.append((due, work))
  }

  private func isFromUser(_ range: NSRange, in field: SimulatedField, for command: Command) -> Bool
  {
    guard let start = command.start, start.selection.length > 0, start.field === field else {
      return false
    }
    let selected = start.units[clamped(start.selection, to: start.units.count)].map(\.id)
    return field.units[clamped(range, to: field.units.count)].map(\.id) == selected
  }

  private func clamped(_ range: NSRange, to count: Int) -> Range<Int> {
    let start = min(range.location, count)
    return start..<min(NSMaxRange(range), count)
  }

  /// AXSelectedTextRange. It goes to the field that Pim read last.
  private func select(_ shown: NSRange) {
    let target = eye.field.isWriting ? eye.writeTarget ?? eye.saved : eye.saved
    guard let target else { return }
    let isUsers =
      shown.length == 0
      || active.map { isFromUser(target.place(shown), in: target, for: $0) } == true
    let command = act(isUsers ? .move : .select, on: target)
    toApp(command) {
      let range = target.place(shown)
      target.select(
        range, by: isUsers || command == nil ? .user : .pim(command!.number))
    }
  }

  private func write(_ kind: TestField.AXSetter.Kind, _ range: NSRange, _ text: String)
    -> (status: AXError, accepted: Bool?)
  {
    guard let target = eye.writeTarget else { return (.invalidUIElement, nil) }
    let reply = target.habits.reply
    guard let command = act(.write, on: target) else { return (.failure, nil) }
    if target.habits.way == .terminal, text.unicodeScalars.contains(where: { $0.value < 32 }) {
      fault("S3", "a control character goes to the prompt")
    }
    note("  AX write \(text.debugDescription) over \(range), \(reply.rawValue)")
    if reply.writes {
      command.axWrites.append(kind)
      command.pieces += 1
      let seen = target.disturbed
      toApp(command) { [unowned self] in
        if target.disturbed > seen { command.raced = true }
        let place = kind == .range ? target.place(range) : target.selection
        target.replace(
          place, with: text, by: .pim(command.number), isTyped: false,
          takesCaret: command.writer != .line)
        afterChange(of: target)
      }
    } else if reply == .refuses {
      command.wrote = false
    }
    return switch reply {
    case .honest, .agreesAndDrops: (.success, true)
    case .refuses, .deniesAndWrites:
      kind == .range ? (.success, false) : (.attributeUnsupported, nil)
    case .silentAndWrites, .silentAndDrops: (.cannotComplete, nil)
    }
  }

  private func afterChange(of field: SimulatedField) {
    guard field.habits.addsLineBreak, field.string.last?.isNewline != true else { return }
    noteInterruption()
    field.replace(NSRange(location: field.units.count, length: 0), with: "\n", by: .app)
  }

  private func receive(_ event: CGEvent, in pid: pid_t) {
    // What Pim posts comes through its own tap again.
    line?.monitor.note(.interruption)
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    let app = pid == app.pid ? app : other
    let target = app.focused
    if event.flags.contains(.maskCommand) { return receiveShortcut(code, in: app) }
    let extends = code == 123 && event.flags.contains(.maskShift)
    let isMove = code == 123 || code == 124
    let text = isMove || code == 51 ? "" : event.text
    guard let command = act(extends ? .extend : isMove ? .move : .write, on: target) else { return }
    note("  key \(code) \(text.debugDescription)")
    if target?.habits.way.isTerminal == true,
      text.unicodeScalars.contains(where: { $0.value < 32 })
    {
      fault("S3", "a control character goes to the prompt")
    }
    let seen = target?.disturbed ?? 0
    let author = TextAuthor.pim(command.number)
    if isMove { command.arrows += 1 } else { command.pieces += 1 }
    toApp(command) { [unowned self] in
      guard let now = app.focused else {
        command.raced = true
        return
      }
      if now !== target || now.isPassword || now.disturbed > seen { command.raced = true }
      switch code {
      case 123: now.left(extending: extends, by: extends ? author : .user)
      case 124: now.right(by: .user)
      case 51: now.backspace(by: author)
      default: insert(text, in: now, by: author)
      }
      if !isMove { afterChange(of: now) }
    }
  }

  /// Text lands at the prompt of a terminal, next to a highlighted selection.
  private func insert(
    _ text: String, in field: SimulatedField, by author: TextAuthor, isTyped: Bool = true
  ) {
    let atPrompt = field.habits.way == .prompt
    field.replace(
      atPrompt ? NSRange(location: field.units.count, length: 0) : field.selection, with: text,
      by: author, isTyped: isTyped)
  }

  private func receiveShortcut(_ code: Int64, in app: App) {
    let target = app.focused
    let act: Act = code == 8 ? .copy : code == 9 ? .paste : .undo
    guard let command = self.act(act, on: target) else { return }
    if act == .copy {
      copyRequest = board.changeCount
      copySent = .now
      toApp(command) { [unowned self] in copySelection(in: app, for: command) }
    } else if act == .paste {
      let content = board.changeCount
      let copies = copies
      let sent = ContinuousClock.now
      let text = board.string(forType: .string)
      command.pasted = true
      command.pieces += 1
      if board.holdsProtectedCopy || board.snapshot().isEmpty {
        fault("C4", "\u{2318}V delivers a protected or empty clipboard")
      }
      toApp(command) { [unowned self] in
        guard let now = app.focused else {
          command.raced = true
          return
        }
        if board.changeCount != content, copies == self.copies,
          sent.duration(to: .now) < .milliseconds(350)
        {
          fault("C4", "the clipboard is not the result any more when the app reads it")
        }
        if now !== target || now.isPassword || board.changeCount != content {
          command.raced = true
          races += 1
          return
        }
        insert(text ?? "", in: now, by: .pim(command.number), isTyped: false)
      }
    } else {
      toApp(command) {
        if app.focused !== target { command.raced = true }
        app.focused?.undoLastEdit(by: .pim(command.number))
      }
    }
  }

  private func copySelection(in app: App, for command: Command?) {
    guard let field = app.focused, !field.isPassword else { return }
    var text = field.units[clamped(field.selection, to: field.units.count)].string
    if text.isEmpty, field.habits.copiesLine {
      let all = field.string as NSString
      text = all.substring(with: all.lineRange(for: field.selection))
      if !text.isEmpty, text.last?.isNewline != true { text += "\n" }
    }
    guard !text.isEmpty else { return }
    eye.told[ObjectIdentifier(field)] = field.version
    let revision = board.changeCount
    let isWaiting = compatibility.clipboardCaptureInFlight
    let isLate =
      !isWaiting || command?.ended != nil || copySent.duration(to: .now) > .milliseconds(500)
    let isAmbiguous = front !== app || copyRequest != revision
    if command == nil {
      userCopy = [[(.string, Data(text.utf8))]]
      userCopyIsHostOnly = false
      clipboardIsOpen = isWaiting && copyRequest == revision
      if clipboardIsOpen { known("a copy of the user while the target has not answered", current) }
    } else if isLate || isAmbiguous {
      known("a copy after Pim stopped waiting", command)
      clipboardIsOpen = true
    }
    board.clearContents()
    copiedAt = questions
    isHalfCopied = field.habits.copiesInTwoSteps
    let publish = { [unowned self] in
      isHalfCopied = false
      guard board.changeCount == revision + 1 else {
        if command == nil { known("a copy of the user that Pim met half finished", current) }
        clipboardIsOpen = clipboardIsOpen || command == nil
        return
      }
      board.setString(text, forType: .string)
    }
    if field.habits.copiesInTwoSteps { inApp(after: 2, publish) } else { publish() }
  }

  private func known(_ limit: String, _ command: Command?) {
    knownLimits[limit, default: 0] += 1
    command?.known = limit
    note("known limit: \(limit)")
  }
}

extension CGEvent {
  fileprivate var text: String {
    var length = 0
    var units = [UniChar](repeating: 0, count: 64)
    keyboardGetUnicodeString(
      maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
    return String(decoding: units.prefix(length), as: UTF16.self)
  }
}

// MARK: What everybody else does

extension TextWorld {
  private func toMain(
    _ key: WritableKeyPath<Waiting, Int>?, units: Int = 1, _ work: @escaping () -> Void
  ) {
    if let key { waiting[keyPath: key] += units }
    outstanding += 1
    func hop(_ turns: Int) {
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          if turns > 0 { return hop(turns - 1) }
          if let key { self.waiting[keyPath: key] -= units }
          self.outstanding -= 1
          work()
        }
      }
    }
    hop(scenario.slowMain)
  }

  /// What the event tap makes of an input. Voice follows the caret after a plain edit, and every
  /// other key ends the dictation.
  private enum Tapped {
    case edit(UInt16)
    case click, drag, other
  }

  private func tap(_ input: Tapped) {
    guard voice != nil, !hidesKeys else { return }
    switch input {
    case .edit(let key):
      editDictation()
      line?.key(key)
    case .click:
      editDictation()
      line?.click()
    case .drag:
      editDictation()
      interruptDictation()
      line?.click()
    case .other:
      interruptDictation()
      line?.monitor.note(.interruption)
    }
  }

  private func editDictation() {
    guard let dictation, dictation.isHeard else { return }
    dictation.latestEdit = CMClockGetTime(CMClockGetHostTimeClock())
    toMain(nil) { [unowned self] in
      guard dictation.isHeard, voice.isActive else { return }
      guard !dictation.isFinishing else {
        let command = made(.voice, nil)
        command.dictation = dictation
        start(command, by: .voice)
        voiceWorks(on: command) { await $0.validateFinalEdit() }
        return
      }
      if voice.followCaret() { note("words are left out") }
      closeDictation()
      // The decoder starts again behind the edit.
      dictation.segment += 1
      dictation.words = ""
      dictation.heard = []
      dictation.authors = []
    }
  }

  private func interruptDictation() {
    guard let dictation, dictation.isHeard else { return }
    dictation.isHeard = false
    toMain(nil) { [unowned self] in
      voice.interrupt()
      closeDictation()
    }
  }

  private func closeDictation() {
    guard let dictation, !voice.isActive else { return }
    dictation.isHeard = false
    self.dictation = nil
    if let failure = voice.failure { voiceFailures.append(failure) }
  }

  /// As `AppDelegate` and `VoiceController` start a dictation.
  private func dictate() {
    guard voice != nil, !hidesKeys, dictation == nil, front === app, !panelIsOpen else { return }
    let dictation = Dictation()
    self.dictation = dictation
    line?.monitor.note(.interruption)
    toMain(nil) { [unowned self] in
      guard dictation.isHeard, session.prepareForVoice() else {
        dictation.isHeard = false
        self.dictation = nil
        return
      }
      clock += 1
      forgotAt.append(clock)
      dictation.field = front.focused
      dictation.id = voice.begin(engine: .apple)
      closeDictation()
    }
  }

  private func hear(_ words: String, isLast: Bool) {
    guard let dictation else { return }
    if isLast { dictation.isFinishing = true }
    toMain(nil) { [unowned self] in
      guard self.dictation === dictation, let id = dictation.id else { return }
      dictation.words += words
      let words = dictation.words
      dictation.heard.append(words)
      let command = made(.voice, nil)
      command.dictation = dictation
      start(command, by: .voice)
      let segment = dictation.segment
      voiceWorks(on: command) {
        // As `VoiceController`: words from before an edit have lost their place.
        guard dictation.segment == segment else { return }
        await $0.receive(isLast ? .final(words) : .partial(words), for: id)
      }
    }
  }

  private func voiceWorks(
    on command: Command, _ work: @escaping @MainActor (VoiceSession) async -> Void
  ) {
    Press.$command.withValue(command) {
      Task { @MainActor [self] in
        await work(voice)
        end(command)
        closeDictation()
      }
    }
  }

  /// A key or a click. The tap of Pim sees it before the app does.
  private func input(_ tapped: Tapped, _ work: (() -> Void)?) {
    tap(tapped)
    noteInterruption()
    current?.movedOn = true
    typedInRun = []
    movedBeforeLook = false
    clock += 1
    touchedAt.append(clock)
    if !hidesKeys {
      toMain(\.input) { [unowned self] in MovedOn.elsewhere(voice: voice, session: session) }
    }
    if let work { fromUser(work) }
  }

  private func fromUser(_ work: @escaping () -> Void) {
    userWorkInApp += 1
    inApp { [unowned self] in
      userWorkInApp -= 1
      work()
    }
  }

  private func noteInterruption(byPanel: Bool = false, leavesPlace: Bool = false) {
    // Retype finishes in the same app behind a panel.
    for command in records where command.ended == nil && !(byPanel && command.retyped) {
      command.interrupted = true
      if command.hasBegun, !leavesPlace { command.heardUser = true }
    }
  }

  private func fireDue() {
    while let step = steps.first, isRunning, questions >= lastFired + step.wait {
      steps.removeFirst()
      fire(step)
    }
  }

  private var isRunning: Bool { records.contains { $0.ended == nil } }

  private func userSelection(over field: SimulatedField) {
    guard field.selection.length > 0, let number = field.selectedBy.command,
      let command = records.first(where: { $0.number == number }),
      !isFromUser(field.selection, in: field, for: command)
    else { return }
    known("a key over the selection that Pim made", command)
  }

  private func fire(_ step: TextStep) {
    note("\(step.event)")
    lastFired = questions
    switch step.event {
    case .type(let text): for scalar in text.unicodeScalars { type(String(scalar)) }
    case .keys(let letters):
      for unit in letters.utf16 {
        type(
          WorldLine.text(
            ofKeys: String(decoding: [unit], as: UTF16.self),
            in: KeyboardLayout(sourceID: field.keyboardID)))
      }
    case .rest: toMain(nil) { [unowned self] in line?.pass(.milliseconds(850)) }
    case .clickLine: clickLine()
    case .dictate: dictate()
    case .stopDictating: dictation?.isFinishing = true
    case .cancelDictation:
      guard let dictation, dictation.isHeard else { return }
      dictation.isHeard = false
      toMain(nil) { [unowned self] in
        voice.cancel()
        closeDictation()
      }
    case .hear(let words, let isLast): hear(words, isLast: isLast)
    case .backspace: edit(.edit(51)) { $0.backspace(by: .user) }
    case .arrowLeft: edit(.edit(123)) { $0.left(extending: false, by: .user) }
    case .click(let percent):
      edit(.click) {
        $0.select(NSRange(location: $0.units.count * percent / 100, length: 0), by: .user)
      }
    case .select(let from, let to):
      edit(.drag) {
        let start = $0.units.count * min(from, to) / 100
        let end = $0.units.count * max(from, to) / 100
        $0.select(NSRange(location: start, length: end - start), by: .user)
      }
    case .selectAgain:
      edit(.drag) { [scenario] in $0.select(scenario.selection, by: .user) }
    case .copy:
      let isHere = front === app && !panelIsOpen
      input(.other) { [unowned self] in if isHere { copySelection(in: app, for: nil) } }
    case .scroll:
      noteInterruption()
      current?.movedOn = true
      if !hidesKeys { line?.scroll() }
      toMain(\.scrolls) { [unowned self] in
        guard !session.isWriting else { return }
        MovedOn.elsewhere(voice: voice, session: session)
      }
    case .switchApp:
      input(.other, nil)
      bringForward(other)
    case .switchBack:
      input(.other, nil)
      bringForward(app)
    case .openPanel:
      input(.other, nil)
      movePanel(true)
    case .closePanel:
      input(.other, nil)
      movePanel(false)
    case .panelComesForward: movePanel(true)
    case .holdModifiers: modifiers = [.maskControl, .maskAlternate, .maskCommand]
    case .releaseModifiers: modifiers = []
    case .press(let action): press(action)
    case .pressReplace: pressReplace()
    case .pressWhileBusy:
      let press = ContinuousClock.now
      toMain(nil) { [unowned self] in if !keyOrClickWaits { session.setBusyNotice(press) } }
    case .appInserts(let text, let atStart):
      let place = NSRange(location: atStart ? 0 : main.units.count, length: 0)
      disturb { $0.replace(place, with: text, by: .app) }
    case .appClears:
      disturb { $0.replace(NSRange(location: 0, length: $0.units.count), with: "", by: .app) }
    case .appMovesFocus: focus(second)
    case .appReturnsFocus: focus(main)
    case .closes: focus(nil)
    case .turnsIntoPassword:
      noteInterruption()
      app.focused?.isPassword = true
      secretVersion += 1
    case .swapsNode:
      noteInterruption()
      main.swapNode()
      focusVersion += 1
    case .missesAnswers(let count): missingAnswers = count
    case .answersInputLate(let count): lateInputAnswers = count
    case .freezes(let count): main.frozenUntil = questions + count
    case .anotherAppComesForward: bringForward(other)
    case .otherCopy(let entry): copyByOther(entry)
    case .poll:
      if dictation != nil {
        toMain(nil) { [unowned self] in
          FocusedElement.withInputBudget { voice.validateContext() }
          closeDictation()
        }
      }
      guard session.mayNeedContextValidation else { return }
      toMain(nil) { [unowned self] in
        FocusedElement.withInputBudget { session.validateContext() }
      }
    case .minutePasses:
      guard !isRunning else { return }
      clock += 1
      forgotAt.append(clock)
      let due = timers.filter(\.timer.isValid)
      timers = []
      for timer in due { timer.action() }
      voice?.invalidateUndo()
      line?.pass(.seconds(61))
    case .offerRunsOut: line?.skip(.seconds(61))
    case .pause: break
    }
  }

  private func type(_ text: String) {
    noteInterruption()
    clock += 1
    touchedAt.append(clock)
    let target = front
    let focus = focusVersion
    if voice != nil, !hidesKeys {
      interruptDictation()
      for unit in text.utf16 { line?.type(unit, in: KeyboardLayout(sourceID: field.keyboardID)) }
    }
    if !hidesKeys {
      let layout =
        KeyboardLayout.inferred(for: text, activeKeyboardID: field.keyboardID)
      toMain(\.typing, units: text.utf16.count) { [unowned self] in
        if focusVersion != focus { movedBeforeLook = true }
        MovedOn.typed(
          text, layout: layout, mode: scenario.automatic ? "Auto" : "Manual",
          line: line?.session, voice: voice, session: session)
        if waiting.typing == 0 { commands.typingQueueDrained() }
      }
    }
    guard target === app, !panelIsOpen else { return }
    fromUser { [unowned self] in
      guard let now = app.focused else { return }
      userSelection(over: now)
      insert(text, in: now, by: .user)
      typedInRun.insert(ObjectIdentifier(now))
      eye.told[ObjectIdentifier(now)] =
        now.habits.way.showsText ? eye.told[ObjectIdentifier(now)] : now.version
    }
  }

  private func edit(_ tapped: Tapped, _ change: @escaping (SimulatedField) -> Void) {
    let isHere = front === app && !panelIsOpen
    input(tapped) { [unowned self] in
      guard isHere, let now = app.focused else { return }
      userSelection(over: now)
      change(now)
    }
  }

  private func disturb(_ change: (SimulatedField) -> Void) {
    noteInterruption(leavesPlace: true)
    change(main)
  }

  private func focus(_ field: SimulatedField?) {
    noteInterruption(leavesPlace: true)
    app.focused = field
    focusVersion += 1
    // A terminal says nothing about its panes.
    if scenario.habits.way == .prompt { hasLostTrack = true }
    lookAgain()
    if let line, let delay = scenario.habits.notifiesAfter {
      notifications.append(
        (questions + delay, { [unowned self] in toMain(nil) { line.moveFocus() } }))
    }
    let saved = commandEye.saved
    guard let delay = scenario.habits.notifiesAfter, saved === main || saved === second else {
      return
    }
    notify(after: delay) { $0.focusChanged() }
  }

  /// The focus moved in the moment of the press. No one can say which field was meant.
  private func lookAgain() {
    if let current, current.isLooking { current.start = snapshot(front.focused) }
  }

  private func movePanel(_ open: Bool) {
    noteInterruption(byPanel: true)
    panelIsOpen = open
    frontVersion += 1
  }

  private func bringForward(_ app: App) {
    guard front !== app else { return }
    noteInterruption()
    current?.movedOn = true
    // The copy and the leave between two looks of Pim: nothing tells whose copy it is.
    if compatibility.clipboardCaptureInFlight, copiedAt == questions { clipboardIsOpen = true }
    clock += 1
    forgotAt.append(clock)
    front = app
    panelIsOpen = false
    frontVersion += 1
    lookAgain()
    toMain(nil) { [unowned self] in
      line?.monitor.activateApp(enabled: true, bundle: "test.app")
      if voice != nil {
        dictation?.isHeard = false
        voice.interrupt()
        closeDictation()
      }
      session.invalidate(preservingAIResult: true)
    }
  }

  private func copyByOther(_ entry: ClipboardEntry) {
    copies += 1
    let items = entry.items(copies)
    if compatibility?.clipboardCaptureInFlight == true, copyRequest == board.changeCount,
      !entry.isProtected
    {
      known("an ordinary copy while the target has not answered", active)
      clipboardIsOpen = true
    }
    board.restore(items, replacing: board.changeCount, hostOnly: entry == .hostOnly)
    userCopy = items
    userCopyIsHostOnly = entry == .hostOnly
    readsBeforeSecret = board.reads
  }

  private func press(_ action: ShortcutAction) {
    // macOS gives the tap no key at all then.
    if voice != nil, hidesKeys { return }
    noteInterruption(leavesPlace: true)
    if voice != nil { interruptDictation() }
    let command = made(.command, action)
    guard let line, !action.isAI else {
      if voice != nil { line?.monitor.note(.interruption) }
      return toMain(\.shortcuts) { [unowned self] in deliver(command, action) }
    }
    presses.append(command)
    line.press(action)
    toMain(\.shortcuts) { [unowned self] in
      // Another app came forward before the main thread got the press.
      guard let index = presses.firstIndex(where: { $0 === command }) else { return }
      presses.remove(at: index)
      note("\(command.name) is discarded")
      end(command)
    }
  }

  private func deliver(_ command: Command, _ action: ShortcutAction) {
    if shownAnswer != nil { command.start = snapshot(front.focused) }
    let task = Press.$command.withValue(command) { run(action, for: command) }
    Task { @MainActor [self] in
      await task?.value
      end(command)
    }
  }

  private func run(_ action: ShortcutAction, for command: Command) -> Task<Void, Never>? {
    let settings = action == .layout ? Settings() : Settings(ai: AIOptions())
    guard let voice, !action.isAI else {
      return session.handle(action, settings: settings, invocation: .shortcut)
    }
    switch CorrectionRoute.send(
      action, settings: settings, bundle: "app", line: line?.session, voice: voice, session: session
    )
    {
    case .line:
      start(command, by: .line)
      return line?.session?.work
    case .voice(let work):
      start(command, by: .voice)
      return work
    case .command(let work): return work
    }
  }

  private func clickLine() {
    guard let line, line.display.content?.buttons.isEmpty == false else { return }
    let command = made(.line, .layout)
    toMain(nil) { [unowned self] in lineWorks(on: command) { line.display.onPress(0) } }
  }

  private func pressReplace() {
    guard !isRunning, shownAnswer?.canReplace == true else { return }
    let command = Command(
      number: records.count + 1, action: .rewrite, keyboard: field.keyboardID,
      heldModifiers: !modifiers.isEmpty)
    records.append(command)
    Press.$command.withValue(command) {
      _ = begin(.rewrite)
      Task { @MainActor [self] in
        await session.replaceAIResult()
        end(command)
      }
    }
  }
}

// MARK: The run

extension TextWorld {
  func run() async {
    await openLine()
    let started = ContinuousClock.now
    var lineIsDone = line == nil
    while faults.isEmpty {
      if !lineIsDone, !isRunning, isSettled, steps.first?.wait != 0 {
        await line?.settle()
        lineIsDone = true
        continue
      }
      if let step = steps.first, !isRunning, step.wait == 0 || isSettled {
        steps.removeFirst()
        lineIsDone = line == nil
        fire(step)
        fireDue()
        if step.event == .pause { try? await Task.sleep(for: .milliseconds(300)) }
        continue
      }
      if !isRunning, steps.isEmpty, isSettled { break }
      if isRunning { lineIsDone = line == nil }
      let before = questions
      if isRunning { try? await Task.sleep(for: .milliseconds(3)) } else { await Task.yield() }
      quiet = questions == before ? quiet + 1 : 0
      if quiet >= 40, let current, current.action == nil, current.ended == nil {
        // Typing cancels Auto without a word.
        end(current)
      }
      if !isRunning || quiet % 8 == 7 {
        question()
        if isRunning { questions -= 1 }
      }
      judgeFinished()
      if let command = active, command.started.duration(to: .now) > .seconds(15) {
        fault("B1", "\(command.name) does not end")
      }
      if started.duration(to: .now) > .seconds(60) {
        fault("B1", "the sequence does not end")
      }
    }
    judgeFinished()
    checkClipboard()
    voice?.interrupt()
    session.invalidate()
    line?.close()
  }

  /// What a person would see at the end, on one line. The same seed has to end the same way after a
  /// change that is not meant to change anything.
  var ending: String {
    let commands = records.map { command in
      let status = command.status.map { "\($0)" } ?? "no word"
      let line = command.line.map { ", \($0.rawValue)" } ?? ""
      let said = command.said.isEmpty ? "" : ", said \(command.said)"
      return "\(command.name) \(status)\(line)\(said)"
    }
    let texts = fields.map { "\($0.name) \($0.string.debugDescription) \($0.selection)" }
    let copy = board.string(forType: .string) ?? "nothing"
    return
      ([
        "seed \(scenario.seed)", "keyboard \(field.keyboardID)",
        "clipboard \(copy.debugDescription)",
      ] + texts + commands + voiceFailures.map { "voice \($0.rawValue)" }
      + (busyNotices > 0 ? ["says \(busyNotices)x that it is busy"] : [])
      + ((line?.warnings ?? 0) > 0 ? ["the line is not sure, \(line!.warnings)"] : [])
      + faults.map { "fault \($0.rule) \($0.text)" }).joined(separator: " | ")
  }

  private var isSettled: Bool {
    outstanding == 0 && appQueue.isEmpty && notifications.isEmpty
      && fields.allSatisfy { $0.isSettled || $0.frozenUntil > questions }
  }

  private func end(_ command: Command) {
    guard command.ended == nil else { return }
    command.ended = .now
    clock += 1
    command.endedAt = clock
    let took = command.started.duration(to: .now)
    longest = max(longest, took)
    judgeFinished()
  }

  private func judgeFinished() {
    for command in records.sorted(by: { $0.beganAt ?? 0 < $1.beganAt ?? 0 })
    where !command.judged {
      guard command.ended != nil, command.inApp == 0 else {
        if command.hasBegun { break } else { continue }
      }
      command.judged = true
      if command.writer == .voice, command.action == nil {
        judgeWords(command)
      } else {
        judge(command)
      }
    }
    if board.holdsProtectedCopy, board.reads != readsBeforeSecret {
      fault("C2", "Pim reads a protected clipboard")
    }
    if !isRunning, isSettled, clipboardIsOpen, compatibility.clipboardCaptureInFlight == false {
      clipboardIsOpen = false
      isLooking = true
      userCopy = board.snapshot()
      isLooking = false
      userCopyIsHostOnly = board.hostOnlyChangeCount == board.changeCount
    }
  }

  private func checkClipboard() {
    guard !clipboardIsOpen, faults.isEmpty else { return }
    isLooking = true
    let now = board.snapshot()
    isLooking = false
    func same(_ a: MemoryCompatibilityPasteboard.Item, _ b: MemoryCompatibilityPasteboard.Item)
      -> Bool
    { a.elementsEqual(b) { $0.0 == $1.0 && $0.1 == $1.1 } }
    if !now.elementsEqual(userCopy, by: same) {
      let text = board.string(forType: .string) ?? "nothing"
      fault("C1", "the clipboard holds \(text.debugDescription) and not the last copy")
    } else if userCopyIsHostOnly, board.hostOnlyChangeCount != board.changeCount {
      fault("C3", "a copy for this Mac only is no longer limited")
    }
  }

  private enum Net {
    case nothing
    case whole(Change)
    case part(String)
    case wrong(String)
    /// The user or the app has changed the result since.
    case open
  }

  /// Voice may write only what was heard, and it may replace only its own words.
  private func judgeWords(_ command: Command) {
    guard let dictation = command.dictation else { return }
    let took = command.started.duration(to: command.ended ?? .now)
    if took > .seconds(10) { fault("B1", "\(command.name) took \(took)") }
    if command.raced { races += 1 }
    var result = Net.nothing
    for field in fields {
      let numbers = field.edits.indices.filter { field.edits[$0].author == .pim(command.number) }
      guard let last = numbers.last else { continue }
      dictation.authors.insert(command.number)
      let isOwn = { (author: TextAuthor) in author.command.map(dictation.authors.contains) == true }
      let foreign = numbers.flatMap { field.edits[$0].removed }.filter { !isOwn($0.author) }
      let written = field.units(afterEdit: last).filter { isOwn($0.author) }.string
      let words = written.replacing("\u{A0}", with: " ")
      if field !== dictation.field {
        result = .wrong("words went to the \(field.name)")
      } else if !foreign.isEmpty {
        result = .wrong("words took the place of \(foreign.string.debugDescription)")
      } else if dictation.heard.contains(words) {
        result = .whole(
          Change(
            before: "", after: written, authors: dictation.authors, undone: false, verified: true,
            madeAt: command.endedAt))
      } else if dictation.heard.contains(where: { $0.hasPrefix(words) }) {
        result = .part(words)
      } else {
        result = .open
      }
    }
    record(command, result)
    let unsure = command.raced || command.known != nil || hasLostTrack
    if unsure, command.wrote { hasLostTrack = true }
    switch result {
    case .whole(let change): lastChange = change
    case .part(let words):
      lastChange = nil
      if !unsure, !command.interrupted, voice.failure == nil {
        fault("T2", "\(command.name) without any interruption: \(words.debugDescription)")
      }
    case .wrong(let text):
      lastChange = nil
      if !unsure { fault("T1", "\(command.name): \(text)") }
    case .open:
      lastChange = nil
      if !unsure { fault("T1", "\(command.name): words that nobody said") }
    case .nothing:
      // The time to take the words back starts when the decoder is done.
      if lastChange?.authors == dictation.authors { lastChange?.madeAt = command.endedAt }
    }
  }

  private func judge(_ command: Command) {
    let took = command.started.duration(to: command.ended ?? .now)
    // Each ⇧← has half a second of its own.
    let hasSteps = command.heldModifiers || command.pieces > 1 || command.arrows > 0
    let limit: Duration = hasSteps ? .seconds(10) : .seconds(5)
    if took > limit { fault("B1", "\(command.name) took \(took)") }
    // Retype and a blind paste cannot see what the app adds.
    let isBlind = command.retyped || command.pasted
    if hasLostTrack
      || isBlind && fields.contains(where: { $0.edits.contains { $0.author == .app } })
    {
      command.raced = true
    }
    var result = Net.nothing
    for field in fields {
      let net = net(of: command, in: field)
      if field === command.start?.field {
        result = net
      } else if case .nothing = net {
      } else if command.raced {
        races += 1
      } else {
        fault("S1", "\(command.name) changed the \(field.name)")
      }
    }
    record(command, result)
    let unsure = command.known != nil || command.raced
    if command.raced { races += 1 }
    if unsure {
      hasLostTrack = true
    }
    let field = command.start?.field
    let isReadable = field?.habits.way.showsText == true
    // Both say that the write has no answer. One also says that the word is still selected.
    let hasNoAnswer =
      command.status == .unverified || (command.status == .selectionLeft && command.wrote)
    let isUnconfirmed = hasNoAnswer || command.said.contains(CommandStatus.unverified.message)
    switch result {
    case .nothing:
      guard !unsure else { break }
      // The second press while the words of a dictation still go away gets the same answer.
      let repeats = records.contains {
        $0 !== command && command.writer == .voice && $0.writer == .voice && $0.action == .undo
          && ($0.beganAt ?? 0) < command.endedAt && $0.endedAt > (command.beganAt ?? 0)
      }
      if [.replaced, .undone].contains(command.status), isReadable, !repeats {
        fault("H1", "\(command.name) says \(command.status!) and nothing changed")
      }
      if self.field.keyboardID != command.keyboard,
        isReadable || ![.replaced, .undone].contains(command.status),
        command.hasBegun, command === current, !isRunning, command.writer == .command
      {
        fault("K1", "\(command.name) changed only the keyboard language")
      }
    case .whole(var change):
      change.madeAt = command.endedAt
      change.isRetype = command.retyped
      if hasNoAnswer { change.verified = false }
      lastChange = change
      if command.status == .stale, command.wrote, !unsure, !change.undone {
        // Another app came forward or a key arrived after the write.
        known("a command calls itself cancelled after it has written", command)
      } else if command.writer == .voice, !unsure,
        [.undoTextChanged, .failed].contains(command.status)
      {
        // `VoiceSession.undo` says only yes or no, also when the app took the words out and did not
        // answer in time.
        known("Undo of a dictation says no after it has worked", command)
      } else if let status = command.status, !unsure, !hasNoAnswer,
        ![.replaced, .undone].contains(status), field?.habits.reply != .deniesAndWrites
      {
        fault("H2", "\(command.name) says \(status) and the text has changed")
      }
    case .part(let text):
      lastChange = nil
      if unsure { break }
      let habits = field?.habits
      let isSlow =
        (habits?.publishesAfter ?? 0) + (habits?.handlesAfter ?? 0) >= 12
        || (field?.frozenUntil ?? 0) > 0
      if isSlow, isUnconfirmed {
        known("a piece that the app shows too late", command)
      } else if !command.interrupted {
        fault("T2", "\(command.name) without any interruption: \(text)")
      } else if !isUnconfirmed, !command.movedOn, records.last !== command {
        known("a newer command took the place of the warning", command)
      } else if !isUnconfirmed, !command.movedOn {
        // After a click or an arrow the warning would talk about another place.
        fault("T3", "\(command.name) says \(command.status.map { "\($0)" } ?? "nothing"): \(text)")
      }
    case .wrong(let text):
      lastChange = nil
      if !unsure { fault("T1", "\(command.name): \(text)") }
    case .open:
      lastChange = nil
    }
    if let field, field.selectedBy == .pim(command.number), field.selection.length > 0,
      !isFromUser(field.selection, in: field, for: command), !unsure, !command.interrupted
    {
      if hasNoAnswer {
        // A late write has to find the selection.
        known("a write without an answer", command)
      } else if !command.sawSelection {
        known("the app shows the selection of Pim too late", command)
      } else if command.missedAnswer {
        // Written down in `aMissedAnswerLeavesNoSelectionBehind`.
        known("no answer while the selection of Pim is there", command)
      } else {
        fault("L1", "\(command.name) leaves its own selection behind")
      }
    }
  }

  private func record(_ command: Command, _ net: Net) {
    let name =
      switch net {
      case .nothing: "nothing"
      case .whole: "whole"
      case .part: "part"
      case .wrong: "wrong"
      case .open: "open"
      }
    let status = command.status.map { "\($0)" } ?? "no word"
    let kind = command.writer == .command ? "" : "\(command.writer) "
    let action = command.action?.rawValue ?? (command.writer == .voice ? "words" : "auto")
    let said = command.line?.rawValue ?? status
    outcomes["\(kind)\(action) \(said), \(name)", default: 0] += 1
    note("\(command.name) ends: \(status), \(name)\(command.raced ? ", raced" : "")")
  }

  private func net(of command: Command, in field: SimulatedField) -> Net {
    var removed: [Int: TextUnit] = [:]
    var added: [Int: TextUnit] = [:]
    let numbers = field.edits.indices.filter {
      field.edits[$0].author == .pim(command.number)
    }
    for edit in numbers.map({ field.edits[$0] }) {
      for unit in edit.removed where added.removeValue(forKey: unit.id) == nil {
        removed[unit.id] = unit
      }
      for unit in edit.inserted where removed.removeValue(forKey: unit.id) == nil {
        added[unit.id] = unit
      }
    }
    guard !removed.isEmpty || !added.isEmpty else { return .nothing }
    guard let start = command.start, start.field === field else {
      return .wrong("an edit in a field that was not the target")
    }
    let places = Dictionary(uniqueKeysWithValues: start.units.enumerated().map { ($1.id, $0) })
    let gone = removed.keys.compactMap { places[$0] }.sorted()
    guard gone.count == removed.count else {
      let late = removed.values.filter { places[$0.id] == nil }.sorted { $0.id < $1.id }
      return .wrong("\(late.string.debugDescription) came after the start and is gone")
    }
    let old = gone.map { start.units[$0] }
    let units = field.units(afterEdit: numbers.last!)
    let left = Set(units.map(\.id))
    let atPrompt = field.habits.way == .prompt
    let first = gone.first ?? (atPrompt ? start.units.count : start.selection.location)
    let end = gone.last.map { $0 + 1 } ?? first
    guard start.units[first..<end].allSatisfy({ removed[$0.id] != nil || !left.contains($0.id) })
    else { return .wrong("\(old.string.debugDescription) was not in one piece") }
    let inserted = units.indices.filter { added[units[$0].id] != nil }
    guard inserted.count == added.count else { return .open }
    let new = inserted.map { units[$0] }
    if let low = inserted.first, let high = inserted.last {
      let between = units[low...high].filter { added[$0.id] == nil }
      guard between.isEmpty else {
        let isMixed = field.edits[numbers[0]...numbers.last!].contains { $0.author == .user }
        return isMixed || between.contains { places[$0.id] != nil }
          ? .wrong("the result is mixed with \(between.string.debugDescription)") : .open
      }
      guard units[..<low].allSatisfy({ places[$0.id].map { $0 < first } ?? true }),
        units[(high + 1)...].allSatisfy({ places[$0.id].map { $0 >= end } ?? true })
      else { return .wrong("\(new.string.debugDescription) stands at another place") }
    }
    if new.string == old.string { return .nothing }
    return compare(old, new, at: NSRange(location: first, length: end - first), for: command, start)
  }

  private func compare(
    _ old: [TextUnit], _ new: [TextUnit], at range: NSRange, for command: Command,
    _ start: Command.Start
  ) -> Net {
    func plain(_ text: String) -> String { text.replacing("\u{A0}", with: " ") }
    if command.writer == .line, command.action != .undo, old.count == new.count,
      let text = command.lineText, new.string.contains(text),
      zip(old, new).allSatisfy({ $0.value == $1.value || WorldLine.isSameKey($0.value, $1.value) })
    {
      return .whole(
        Change(
          before: old.string, after: new.string, authors: [command.number], undone: false,
          verified: true))
    }
    var part: String?
    // Pim may write the letter before a leading mark again.
    let same = zip(old, new).prefix { $0.value == $1.value }.count
    for prefix in 0...min(max(4, same), old.count) {
      let kept = old.prefix(prefix).map(\.value)
      let source = old.dropFirst(prefix)
      let place = NSRange(location: range.location + prefix, length: range.length - prefix)
      for change in changes(from: Array(source), at: place, for: command, start) {
        let wanted = plain(String(decoding: kept, as: UTF16.self) + change.after)
        let actual = plain(new.string)
        if actual == wanted, source.string == change.before {
          let after = new.dropFirst(prefix)
          let same = zip(source, after).prefix { $0.value == $1.value }.count
          return .whole(
            Change(
              before: source.dropFirst(same).string, after: after.dropFirst(same).string,
              authors: [command.number], undone: change.undone, verified: change.verified))
        }
        if source.string == change.before
          ? wanted.hasPrefix(actual) || actual.isEmpty
          : actual.isEmpty && change.before.hasSuffix(source.string)
        {
          part =
            "\(change.before.debugDescription) became \(new.string.debugDescription) and not \(change.after.debugDescription)"
        }
      }
      if start.field?.habits.way == .prompt || prefix == old.count { break }
    }
    if command.retyped, new.isEmpty, old.allSatisfy({ $0.author == .user }) {
      part = part ?? "\(old.string.debugDescription) was deleted and nothing typed"
    }
    if let part { return .part(part) }
    let selected = clamped(start.selection, to: start.units.count)
    if start.field?.habits.units == .lineBreakAsOne,
      startsWithBreakAndMark(old) || startsWithBreakAndMark(start.units[selected])
    {
      // `aMarkBehindALineBreakLeavesNoSelectionBehind` in an app that also hides the break.
      known("a line break came into the selection unseen", command)
      return .open
    }
    return .wrong("\(old.string.debugDescription) became \(new.string.debugDescription)")
  }

  /// A text view selects both together.
  private func startsWithBreakAndMark(_ units: some Collection<TextUnit>) -> Bool {
    let scalars = units.string.unicodeScalars
    return scalars.first?.properties.isWhitespace == true
      && scalars.dropFirst().first?.properties.generalCategory == .nonspacingMark
  }

  /// Everything that the command may do with this text at this place.
  private func changes(
    from source: [TextUnit], at range: NSRange, for command: Command, _ start: Command.Start
  ) -> [Change] {
    let isSelection = start.selection.length > 0
    let way = start.field?.habits.way ?? .selectedText
    var result: [Change] = []
    func allow(_ before: String, _ after: String, undone: Bool = false, verified: Bool = true) {
      result.append(
        Change(before: before, after: after, authors: [], undone: undone, verified: verified))
    }
    let isWhole = source.string == lastChange?.after
    let began = command.beganAt ?? 0
    if let last = lastChange,
      source.isEmpty
        || source.allSatisfy({ $0.author.command.map(last.authors.contains) == true }),
      !forgotAt.contains(where: { $0 > last.madeAt && $0 < began })
    {
      let mayRepeat =
        command.action == .layout && last.verified
        && !touchedAt.contains(where: { $0 > last.madeAt && $0 < began })
        || command.action == .undo && !last.isRetype
      if mayRepeat, isWhole || way.showsText {
        allow(last.after, last.before, undone: !last.undone, verified: way.showsText)
      }
    }
    let selected =
      start.units[clamped(start.selection, to: start.units.count)].string
    if command.action == .rewrite {
      let isSpace: (Unicode.Scalar) -> Bool = \.properties.isWhitespace
      let leading = String(String.UnicodeScalarView(selected.unicodeScalars.prefix(while: isSpace)))
      let trailing = String(
        String.UnicodeScalarView(
          selected.unicodeScalars.reversed().prefix(while: isSpace).reversed()))
      if range == start.selection {
        allow(selected, leading + scenario.answer + trailing)
        // A typed answer never starts with a line break.
        if way == .keys || way == .arrowKeys { allow(selected, scenario.answer + trailing) }
        // Only spaces have no text whose edges could stay.
        if way == .terminal || selected.unicodeScalars.allSatisfy(isSpace) {
          allow(selected, scenario.answer)
        }
      }
      return result
    }
    guard command.action != .undo else { return result }
    func convert(_ text: String) -> String? {
      LayoutDetection.manualConversion(
        text, activeKeyboardID: command.keyboard, preservingLiterals: true, isSelection: isSelection
      )?.text
    }
    if isSelection {
      if way == .prompt {
        if command.pasted, let text = convert(selected) { allow("", text, verified: false) }
      } else if range == start.selection, let text = convert(selected) {
        allow(selected, text, verified: way.showsText)
      } else if NSMaxRange(range) == NSMaxRange(start.selection),
        selected.dropFirst().first != nil, selected.first?.isNewline == true,
        String(selected.dropFirst()) == source.string, let text = convert(source.string)
      {
        // A text view selects the line break together with a mark behind it.
        allow(source.string, text, verified: way.showsText)
      }
    } else if NSMaxRange(range) == (way == .prompt ? start.units.count : start.selection.location),
      !command.retyped || source.allSatisfy({ $0.author == .user })
    {
      // Retype deletes only what was typed, and it may have stopped after a part of that.
      if !source.string.contains(where: \.isNewline), let text = convert(source.string) {
        allow(source.string, text, verified: way.showsText)
      }
    }
    return result
  }
}
