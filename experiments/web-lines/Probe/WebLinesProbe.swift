import AppKit
import ApplicationServices
import Carbon
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

// Drives real web pages through Pim's own command and dictation sessions. It posts keys and clicks
// to whatever is in front, so it runs only on a virtual Mac that nobody works on.
// `run.sh` copies this file into the tests of Pim, once for each version of the code.

private let environment = ProcessInfo.processInfo.environment

@Test(.enabled(if: environment["PIM_WEB_LINES"] != nil)) @MainActor
func webLines() async throws {
  guard Machine.isForTests else {
    print("This test types into the app in front. It runs only on a virtual Mac.")
    print("This one is \(Machine.model).")
    exit(2)
  }
  let job = try JSONDecoder().decode(
    Job.self, from: Data(contentsOf: URL(filePath: environment["PIM_WEB_LINES"]!)))
  let log = Log(job)
  Browser.stopsAfter(minutes: job.minutes, log)
  log.write(["kind": "start", "browser": job.browser, "trusted": AXIsProcessTrusted()])
  do {
    try await Run(job, log).all()
    log.write(["kind": "end", "browser": job.browser])
  } catch {
    log.write(["kind": "stopped", "browser": job.browser, "why": "\(error)"])
  }
  Browser.letGo()
}

struct Job: Decodable {
  let mac, code, browser, address, program, cases, log: String
  let arguments: [String]
  let minutes: Int
  /// The note file, for an app that shows a file and not the test page.
  let note: String?
}

struct Trouble: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

// MARK: The Mac

enum Machine {
  static var model: String {
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var bytes = [UInt8](repeating: 0, count: size)
    sysctlbyname("hw.model", &bytes, &size, nil, 0)
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
  }

  /// GitHub's Macs are virtual ones. A real Mac belongs to somebody.
  static var isForTests: Bool { model.hasPrefix("VirtualMac") }

  /// Milliseconds since the Mac started.
  static var tick: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
}

private func pause(_ milliseconds: Double) async {
  try? await Task.sleep(for: .microseconds(Int(milliseconds * 1000)))
}

/// Asks again until the answer is yes.
@MainActor private func wait(_ milliseconds: Double, for isTrue: () async -> Bool) async -> Bool {
  let end = Machine.tick + milliseconds
  while await !isTrue() {
    if Machine.tick > end { return false }
    await pause(50)
  }
  return true
}

/// Each line goes to the log of the job and to a file. The judge reads either.
final class Log: @unchecked Sendable {
  private let job: Job
  private let file: FileHandle?
  private let lock = NSLock()

  init(_ job: Job) {
    self.job = job
    if !FileManager.default.fileExists(atPath: job.log) {
      FileManager.default.createFile(atPath: job.log, contents: nil)
    }
    file = FileHandle(forWritingAtPath: job.log)
    _ = try? file?.seekToEnd()
  }

  func write(_ line: [String: Any]) {
    let all = line.merging(["mac": job.mac, "code": job.code]) { own, _ in own }
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: all, options: [.sortedKeys, .withoutEscapingSlashes])
    else { return print("A line could not be written: \(line)") }
    let text = "LINE " + String(decoding: data, as: UTF8.self) + "\n"
    lock.withLock {
      print(text, terminator: "")
      fflush(stdout)
      try? file?.write(contentsOf: Data(text.utf8))
    }
  }
}

/// A typist. All keys and clicks are posted events, not real ones.
@MainActor private struct Hands {
  enum Key: CGKeyCode {
    case enter = 36
    case left = 123
    case right = 124
    case down = 125
    case up = 126
  }

  private let source = CGEventSource(stateID: .hidSystemState)
  private static let codes: [Character: CGKeyCode] = {
    let rows: [(String, [CGKeyCode])] = [
      ("asdfhgzxcv", Array(0...9)), ("bqweryt", Array(11...17)), ("ou", [31, 32]),
      ("ip", [34, 35]),
      ("lj'k;\\,/nm.", Array(37...47)), (" ", [49]),
    ]
    return Dictionary(uniqueKeysWithValues: rows.flatMap { zip($0.0, $0.1) })
  }()

  func press(_ key: Key, _ flags: CGEventFlags = []) { post(key.rawValue, flags) }

  private func post(_ code: CGKeyCode, _ flags: CGEventFlags, text: String? = nil) {
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
      else { continue }
      event.flags = flags
      if let text {
        let units = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      }
      event.post(tap: .cghidEventTap)
    }
  }

  /// The letter goes along with the key, so the result does not depend on the keyboard layout.
  func type(_ letter: Character) {
    if letter == "\n" { return press(.enter) }
    post(Self.codes[letter] ?? 0, [], text: String(letter))
  }

  func click(_ point: CGPoint, times: Int = 1) async {
    for count in 1...times {
      for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        let event = CGEvent(
          mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        event?.post(tap: .cghidEventTap)
        await pause(20)
      }
    }
  }
}

// MARK: The browser

/// The browser as a process, with a clean profile. No argument switches Accessibility on.
@MainActor final class Browser {
  private let job: Job
  private let process = Process()
  private(set) var pid: pid_t = 0
  /// A stopped process has to go on, whatever happens to the test.
  nonisolated(unsafe) private static var held: pid_t = 0

  init(_ job: Job) { self.job = job }

  var version: String {
    let app = job.program.components(separatedBy: "/Contents/MacOS/")[0]
    return Bundle(path: app)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
  }

  func start() async throws {
    process.executableURL = URL(filePath: job.program)
    process.arguments = job.arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    if job.browser == "safari" {
      process.executableURL = URL(filePath: "/usr/bin/open")
      process.arguments = ["-a", "Safari"] + job.arguments
    }
    try process.run()
    pid = process.processIdentifier
    guard job.browser == "safari" else { return }
    let isRunning = await wait(20_000) {
      let safari = NSRunningApplication.runningApplications(
        withBundleIdentifier: "com.apple.Safari")
      pid = safari.first?.processIdentifier ?? 0
      return pid > 0
    }
    guard isRunning else { throw Trouble("Safari did not start") }
  }

  var isInFront: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
  var front: String { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nothing" }

  /// What is on the screen while a browser does not come up. A question of macOS has an owner too.
  var scene: String {
    let windows =
      CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    let owners = Set(windows.compactMap { $0[kCGWindowOwnerName as String] as? String }).sorted()
    return "it runs: \(kill(pid, 0) == 0), in front: \(front), windows of \(owners)"
  }

  /// Pim switches Accessibility on only in browsers that it knows by name, and Edge Dev is not one
  /// of them. This asks in the way in which Pim asks Edge.
  func showTree() {
    guard job.browser == "edge-dev" else { return }
    AXUIElementSetAttributeValue(
      AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
  }

  /// Returns what helped. macOS can refuse a program that is not in front itself when it asks for
  /// another one, but a click always counts.
  func bringToFront() async throws -> String {
    if isInFront { return "it was there" }
    let ways: [(name: String, work: @MainActor () async -> Void)] = [
      (
        "activate",
        {
          NSRunningApplication(processIdentifier: self.pid)?.activate(options: .activateAllWindows)
        }
      ),
      (
        "Accessibility",
        {
          AXUIElementSetAttributeValue(
            AXUIElementCreateApplication(self.pid), kAXFrontmostAttribute as CFString,
            kCFBooleanTrue)
        }
      ),
      ("a click", { await self.click() }),
    ]
    for way in ways + ways {
      await way.work()
      if await wait(3_000, for: { isInFront }) { return way.name }
    }
    throw Trouble("\(job.browser) did not come to the front, \(front) is")
  }

  /// Into the lower part of the page.
  func click() async {
    guard let window else { return }
    await Hands().click(CGPoint(x: window.midX, y: window.minY + window.height * 0.7))
  }

  /// The frame of the front window, with the origin in the upper left corner.
  var window: CGRect? {
    let app = AXUIElementCreateApplication(pid)
    let window =
      [kAXFocusedWindowAttribute, kAXMainWindowAttribute].lazy
      .compactMap { app.attribute($0).value }.first { CFGetTypeID($0) == AXUIElementGetTypeID() }
      .map { $0 as! AXUIElement }
    return (window ?? (app.attribute(kAXWindowsAttribute).value as? [AXUIElement])?.first)?.frame
  }

  func quit() {
    Self.letGo()
    if job.browser == "safari" {
      NSRunningApplication(processIdentifier: pid)?.terminate()
    } else {
      process.terminate()
    }
  }

  /// Stops the main process of the browser, which answers the questions of Accessibility. The page
  /// itself runs in another one.
  func hold(milliseconds: Int) {
    let pid = pid
    Self.held = pid
    kill(pid, SIGSTOP)
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(milliseconds)) {
      kill(pid, SIGCONT)
      Self.held = 0
    }
  }

  nonisolated static func letGo() { if held > 0 { kill(held, SIGCONT) } }

  /// Ends the test although the main thread hangs. What was written until then stays.
  nonisolated static func stopsAfter(minutes: Int, _ log: Log) {
    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(minutes * 60)) {
      letGo()
      log.write(["kind": "stopped", "why": "the time is up"])
      exit(1)
    }
  }
}

/// Notes which other program is in front during an act, and since when.
@MainActor private final class Watch {
  private(set) var away: [[String: Any]] = []
  private var timer: Timer?

  init(_ browser: Browser) {
    let started = Machine.tick
    timer = .scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !browser.isInFront else { return }
        guard self.away.last?["front"] as? String != browser.front else { return }
        self.away.append(["front": browser.front, "at": Int(Machine.tick - started)])
      }
    }
  }

  func end() { timer?.invalidate() }
}

extension AXUIElement {
  @MainActor var frame: CGRect? {
    guard let value = attribute("AXFrame").value, CFGetTypeID(value) == AXValueGetTypeID()
    else { return nil }
    var frame = CGRect.zero
    return AXValueGetValue(value as! AXValue, .cgRect, &frame) ? frame : nil
  }
}

/// What the test sees of the text: the page through its server, or the note as a file. Never through
/// Accessibility, because that is what Pim uses.
@MainActor private struct Text {
  let job: Job

  @discardableResult func run(_ code: String) async throws -> Any {
    var request = URLRequest(url: URL(string: job.address + "run")!, timeoutInterval: 30)
    request.httpMethod = "POST"
    request.httpBody = Data(code.utf8)
    let (data, _) = try await URLSession.shared.data(for: request)
    let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    if let error = answer["error"] { throw Trouble("\(code.prefix(60)): \(error)") }
    return answer["value"] ?? NSNull()
  }

  func state(isInFront: Bool) async throws -> [String: Any] {
    guard let note = job.note else {
      return try await run("state()") as? [String: Any] ?? [:]
    }
    let text = try String(contentsOfFile: note, encoding: .utf8)
    return [
      "html": NSNull(), "text": text, "selection": NSNull(), "page": isInFront, "focus": isInFront,
    ]
  }

  /// Waits until nothing has changed for a while. An app that saves a file does so after 2 seconds.
  func settled(_ browser: Browser) async throws -> [String: Any] {
    await pause(job.note == nil ? 250 : 2_600)
    var last = try await state(isInFront: browser.isInFront)
    for _ in 0..<20 {
      await pause(120)
      let next = try await state(isInFront: browser.isInFront)
      if NSDictionary(dictionary: next).isEqual(to: last) { return next }
      last = next
    }
    return last
  }
}

// MARK: Pim

/// The sessions of the app with their real fields, wired like in `AppDelegate`. Not here: the event
/// tap, the panels and the shortcut itself. The test calls what a shortcut calls.
@MainActor private final class Pim {
  struct Notice {
    let text: String
    let at: Double
    var gone: Double?
  }

  let field: AccessibilityText
  private let commands: CommandController
  private(set) var session: CommandSession!
  let voice: VoiceSession
  private(set) var notices: [Notice] = []
  /// How each command ended, and what the field reported meanwhile. Only for the record.
  private(set) var ended: [[String: Any]] = []
  private(set) var reports: [(name: String, at: Double)] = []
  /// An answer that Pim shows and does not write.
  private(set) var card: String?
  private let answers = Answers()
  private var timer: Timer?

  final class Answers { var next = "" }

  init(everyLine: Bool) {
    let field = Rule.field(forDictation: false, everyLine: everyLine)
    let known = answers
    self.field = field
    voice = VoiceSession(field: Rule.field(forDictation: true, everyLine: everyLine))
    commands = CommandController(field: field) { _, _, _ in known.next }
    session = CommandSession(
      commands: commands, compatibility: CompatibilityController(),
      prepareTarget: { await field.warmFocusAsync() },
      clearWarmedFocus: { field.clearWarmedFocus() },
      target: { Self.target($0, in: field) }, resultMode: { _ in .replaceWhenPossible },
      emit: { [weak self] in self?.show($0) },
      diagnose: { [weak self] event in
        self?.ended.append([
          "status": event.status ?? "-", "method": event.method ?? "-",
          "ms": event.milliseconds ?? -1,
        ])
      })
    field.onFocusChange = { [weak self] in
      self?.report("focus")
      FocusedElement.withInputBudget {
        self?.session.focusChanged()
        _ = self?.field.context
        self?.session.textDidChange(checkingUndo: true)
      }
    }
    field.onTextChange = { [weak self] in
      self?.report("selection")
      FocusedElement.withInputBudget { self?.session.textDidChange() }
    }
    field.onValueChange = { [weak self] in
      self?.report("value")
      FocusedElement.withInputBudget { self?.session.textDidChange(valueChanged: true) }
    }
    timer = .scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.check() }
    }
  }

  func end() {
    timer?.invalidate()
    voice.interrupt()
    session.invalidate()
  }

  private func check() {
    if voice.isActive { FocusedElement.withInputBudget { voice.validateContext() } }
    guard session.needsContextValidation else { return }
    FocusedElement.withInputBudget { if !KeyboardFocus.isElsewhere { session.validateContext() } }
  }

  /// The same decisions as `AppDelegate.commandTarget`.
  private static func target(
    _ request: CommandSession.TargetRequest, in field: AccessibilityText
  ) -> CommandSession.Target? {
    let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    if KeyboardFocus.isElsewhere {
      return .init(method: .clipboardFree, blocked: .keyboardElsewhere, bundle: bundle)
    }
    let isAI = request.action?.isAI == true
    let found = field.inspectForCommand(
      selectionOnly: isAI, captureContext: request.action == .layout)
    guard !found.secure else { return nil }
    if isAI {
      let selection = field.aiSelection(includeText: true, matching: request.drag)
      let method: ReplacementMethod = found.facts?.writable == true ? .clipboardFree : .keyboard
      field.commandUsesKeyboardEvents = method == .keyboard
      return .init(
        method: method, blocked: nil, bundle: bundle, hasSelection: selection.hasSelection,
        readableSelection: selection.text, selectionOrigin: selection.origin,
        canReplaceAI: selection.destination ?? { false }, sourceSelection: selection.dragSelection)
    }
    let plan = AppDelegate.commandPlan(
      facts: found.facts, sourceReadable: { found.sourceReadable })
    field.commandUsesKeyboardEvents = plan.method == .keyboard
    return .init(
      method: plan.method, blocked: plan.blocked, bundle: bundle,
      allowsClipboardFallback: true, layoutContext: found.facts?.context)
  }

  private func show(_ effect: CommandSession.Effect) {
    switch effect {
    case .showNotice(let text, _, _):
      hideNotice()
      notices.append(Notice(text: text, at: Machine.tick))
    case .hideNotice: hideNotice()
    case .showAIResult(let result): card = result.text
    case .showAIFailure(let failure): card = "failed: \(failure.status)"
    default: break
    }
  }

  private func report(_ name: String) {
    if reports.count < 60 { reports.append((name, Machine.tick)) }
  }

  private func hideNotice() {
    guard let last = notices.indices.last, notices[last].gone == nil else { return }
    notices[last].gone = Machine.tick
  }

  var isShowingNotice: Bool { notices.last.map { $0.gone == nil } ?? false }
  func forgetNotices() {
    (notices, card, ended, reports) = (notices.filter { $0.gone == nil }, nil, [], [])
  }

  func fix() async { await session.handle(.layout, invocation: .shortcut).value }
  func undo() async { await session.handle(.undo, invocation: .shortcut).value }
  func rewrite(as answer: String) async {
    answers.next = answer
    await session.handle(.rewrite, settings: .init(), invocation: .shortcut).value
  }

  /// Speech comes in while the last words are still on their way into the field.
  func dictate(_ heard: [Any], hold: @escaping @MainActor (Int) -> Void) async {
    guard session.prepareForVoice() else { return session.showNotice("busy") }
    guard let id = voice.begin(engine: .apple) else {
      // The second one is what `AppDelegate` says.
      session.showNotice(
        voice.failure?.message.s
          ?? "Place the cursor in an editable field without selecting text.")
      return
    }
    var work: [Task<Void, Never>] = []
    let words = heard.compactMap { $0 as? String }
    var next = 0
    var stop: [String: Int]?
    for part in heard {
      if let milliseconds = part as? Int {
        hold(milliseconds)
        continue
      }
      if let part = part as? [String: Int] {
        // The words so far have to be in, or the next ones only wait behind them.
        _ = await wait(2_000) { voice.preview?.text == words[max(0, next - 1)] }
        stop = part
        continue
      }
      let event: VoiceSpeechEvent =
        next == words.count - 1 ? .final(words[next]) : .partial(words[next])
      next += 1
      work.append(Task { await voice.receive(event, for: id) })
      if let at = stop {
        stop = nil
        // It runs when Pim waits for the first time, which is for the selection of the old word.
        work.append(
          Task {
            if let after = at["after"], after > 0 { await pause(Double(after)) }
            hold(at["hold"] ?? 0)
          })
      }
      await pause(170)
    }
    for task in work { await task.value }
    _ = await wait(8_000) { !voice.isActive }
    if let failure = voice.failure { session.showNotice(failure.message.s) }
  }

  func undoDictation() async {
    guard voice.canUndo else { return session.showNotice("no Undo of the dictation") }
    let isUndone = await voice.undo()
    session.finishVoiceUndo(isUndone, canRetry: voice.canUndo, bundle: nil)
  }

  /// The event tap hears of a key before the page does.
  func typed(_ letter: Character, mode: String) {
    guard letter != "\n" else { return session.contextChanged() }
    FocusedElement.withInputBudget {
      session.typed(String(letter), layout: .english, mode: mode, asynchronous: true)
    }
  }
}

// MARK: The run

@MainActor private struct Run {
  private let job: Job
  private let log: Log
  private let browser: Browser
  private let text: Text
  private let hands = Hands()
  private static let clipboard = "pim clipboard test"

  init(_ job: Job, _ log: Log) {
    (self.job, self.log) = (job, log)
    browser = Browser(job)
    text = Text(job: job)
  }

  func all() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), FocusedElement.messagingTimeout)
    guard AXIsProcessTrusted() else { throw Trouble("no permission for Accessibility") }
    guard
      let ways = try JSONSerialization.jsonObject(
        with: Data(contentsOf: URL(filePath: job.cases))) as? [[String: Any]]
    else { throw Trouble("no cases") }
    // macOS lets the timers of a program without a window come late.
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .latencyCritical], reason: "Keys at exact times")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    try await browser.start()
    defer { browser.quit() }
    try await open()
    var failures = 0
    for way in ways {
      let started = Machine.tick
      do {
        try await run(way)
        failures = 0
      } catch {
        failures += 1
        log.write([
          "kind": "void", "browser": job.browser, "case": way["id"] ?? "-", "why": "\(error)",
        ])
        // A page that is gone stays gone. The rest is "not answered".
        guard failures < 6 else { throw Trouble("six cases in a row did not run") }
      }
      log.write([
        "kind": "time", "browser": job.browser, "case": way["id"] ?? "-",
        "ms": Int(Machine.tick - started),
      ])
    }
  }

  /// The first field takes a while: the browser builds its tree only when somebody asks.
  private func open() async throws {
    let started = Machine.tick
    var reached: [String] = []
    func note(_ step: String) { reached.append("\(step) \(Int(Machine.tick - started))") }
    if job.note == nil {
      let answers = await wait(90_000) { (try? await text.run("1")) != nil }
      guard answers else { throw Trouble("the page did not answer, \(browser.scene)") }
    } else {
      await pause(8_000)
    }
    note("page")
    browser.showTree()
    let front = try await browser.bringToFront()
    note("front")
    await pause(500)
    // The keys go to the address bar until somebody clicks into the page.
    await browser.click()
    await pause(300)
    let keyboard = try await takeKeyboard()
    note("keyboard")
    if job.note == nil { try await text.run("put('<p>warm</p>');caret([0],'end')") }
    let field = AccessibilityText()
    let isThere = await wait(30_000) {
      await field.warmFocusAsync()
      return field.context != nil
    }
    note("field")
    let agent = job.note == nil ? try await text.run("navigator.userAgent") : "-"
    log.write([
      "kind": "browser", "browser": job.browser, "version": browser.version, "agent": agent,
      "macOS": ProcessInfo.processInfo.operatingSystemVersionString, "field": isThere,
      "layouts": [KeyboardLayout.english, .thai].map { Keyboard.sourceID(for: $0) },
      "cameToFrontBy": front, "keyboardBy": keyboard, "reached": reached,
    ])
    guard isThere else { throw Trouble("Accessibility shows no field, \(browser.scene)") }
  }

  /// Returns what helped. The front alone does not say that the page gets the keys. The page knows.
  @discardableResult private func takeKeyboard() async throws -> String {
    let front = try await browser.bringToFront()
    guard job.note == nil else { return front }
    func hasKeyboard() async -> Bool {
      (try? await text.run("document.hasFocus()")) as? Bool == true
    }
    if await wait(1_000, for: hasKeyboard) { return front }
    await browser.click()
    if await wait(3_000, for: hasKeyboard) { return "a click into the page" }
    throw Trouble("\(browser.front) is in front, and the page does not get the keyboard")
  }

  private func run(_ way: [String: Any]) async throws {
    let id = way["id"] as? String ?? "-"
    guard let page = way["page"] as? String, let acts = way["acts"] as? [[Any]],
      let setup = way["setup"] as? [[Any]]
    else { throw Trouble("the case cannot be read") }
    try await takeKeyboard()
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(Self.clipboard, forType: .string)
    // A fix switches the keyboard to Thai.
    _ = Keyboard.select(KeyboardLayout.english.rawValue)
    let pim = Pim(everyLine: way["every"] as? Bool == true)
    defer { pim.end() }
    try await open(page)
    for step in setup { try await prepare(step) }
    // The tree follows the page after a moment, and an app looks at its field once in a second.
    await pause(300)
    await pim.field.warmFocusAsync()
    _ = pim.field.context
    _ = try await text.settled(browser)
    for act in acts {
      let what = act[0] as? String ?? "-"
      let rule = await Rule.ask(about: what, pid: browser.pid)
      let tree = tree()
      // Read again right before the act. A text that has changed since the last one is Pim's too.
      let before = try await text.state(isInFront: browser.isInFront)
      guard before["focus"] as? Bool == true else {
        throw Trouble("the page has no keyboard, \(browser.front) is in front")
      }
      var line: [String: Any] = [
        "kind": "act", "browser": job.browser, "version": browser.version, "case": id, "do": what,
        "keys": act.count > 1 ? act[1] : NSNull(), "before": before,
        "rule": rule, "tree": tree,
        "elsewhere": KeyboardFocus.isElsewhere,
      ]
      let clipboard = board.string(forType: .string) ?? ""
      pim.forgetNotices()
      let watch = Watch(browser)
      defer { watch.end() }
      let started = Machine.tick
      let took = try await perform(what, act.count > 1 ? act[1] : NSNull(), pim)
      let after = try await text.settled(browser)
      line["away"] = watch.away
      line["after"] = after
      line["ms"] = Int(took)
      line["clipboard"] = [clipboard, board.string(forType: .string) ?? ""]
      line["card"] = pim.card ?? NSNull()
      line["keyboard"] = Keyboard.currentID ?? "-"
      line["ended"] = pim.ended
      line["reports"] = pim.reports.map { "\($0.name) \(Int($0.at - started))" }
      line["notices"] = pim.notices.map {
        [
          "text": $0.text, "at": Int($0.at - started),
          "gone": $0.gone.map { Int($0 - started) as Any } ?? NSNull(),
        ]
      }
      log.write(line)
    }
  }

  private func open(_ page: String) async throws {
    guard let note = job.note else {
      try await text.run(page)
      return
    }
    try page.write(toFile: note, atomically: false, encoding: .utf8)
    await pause(1_500)
    hands.press(.up, .maskCommand)
    await pause(200)
  }

  private func prepare(_ step: [Any]) async throws {
    let what = step[1] as? String ?? ""
    switch step[0] as? String {
    case "js": try await text.run(what)
    case "click", "double", "triple":
      let path = String(
        decoding: try JSONSerialization.data(withJSONObject: step[1]), as: UTF8.self)
      guard let spot = try await text.run("spot(\(path))") as? [Double],
        let frame = FocusedElement.of(pid: browser.pid)?.frame
      else { throw Trouble("no place to click") }
      let times = ["click": 1, "double": 2, "triple": 3][step[0] as! String]!
      await hands.click(
        CGPoint(x: frame.minX + spot[0], y: frame.minY + spot[1]), times: times)
    case "key":
      switch what {
      case "down": hands.press(.down)
      case "line end": hands.press(.right, .maskCommand)
      case "line start": hands.press(.left, .maskCommand)
      case "select to line start": hands.press(.left, [.maskCommand, .maskShift])
      case "select down": hands.press(.down, .maskShift)
      default: throw Trouble("unknown key \(what)")
      }
      await pause(120)
    default: throw Trouble("unknown setup \(step)")
    }
  }

  /// Returns how long Pim took, in milliseconds.
  private func perform(_ what: String, _ argument: Any, _ pim: Pim) async throws -> Double {
    let started = Machine.tick
    var isHeld = false
    func hold(_ milliseconds: Int) {
      browser.hold(milliseconds: milliseconds)
      isHeld = true
    }
    switch what {
    case "fix": await pim.fix()
    case "undo": await pim.undo()
    case "rewrite": await pim.rewrite(as: argument as? String ?? "")
    case "dictate": await pim.dictate(argument as? [Any] ?? [], hold: hold)
    case "undo dictation": await pim.undoDictation()
    case "held fix":
      hold(argument as? Int ?? 0)
      await pim.fix()
    case "type":
      for letter in argument as? String ?? "" {
        pim.typed(letter, mode: "Manual")
        hands.type(letter)
        await pause(30)
      }
    case "auto":
      let pieces = argument as? [String] ?? []
      for (number, piece) in pieces.enumerated() {
        // The next word comes while the notice about the last one is still there.
        if number > 0 { await pause(700) }
        for letter in piece {
          pim.typed(letter, mode: "Auto")
          hands.type(letter)
          await pause(60)
        }
      }
      await pause(1_200)
      _ = await wait(9_000) { !pim.isShowingNotice }
    case "js":
      try await text.run(argument as? String ?? "")
      pim.session.contextChanged()
    case "line start":
      pim.session.contextChanged()
      hands.press(.left, .maskCommand)
    default: throw Trouble("unknown act \(what)")
    }
    let took = Machine.tick - started
    // The page can only be read again when the browser goes on, and Pim asks nothing for 2 seconds
    // after a question that hung.
    if isHeld { await pause(max(0, 6_000 - took)) }
    return took
  }

  /// What Accessibility says about the field. Only for the record.
  private func tree() -> [String: Any] {
    guard let element = FocusedElement.of(pid: browser.pid) else { return [:] }
    var out: [String: Any] = ["role": element.attribute(kAXRoleAttribute).value as? String ?? "-"]
    out["count"] = (element.attribute(kAXNumberOfCharactersAttribute).value as? NSNumber)?.intValue
    var range = CFRange()
    if let value = element.attribute(kAXSelectedTextRangeAttribute).value,
      AXValueGetValue(value as! AXValue, .cfRange, &range)
    {
      out["range"] = [range.location, range.length]
    }
    return out
  }
}
