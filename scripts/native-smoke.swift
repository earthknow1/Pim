// Run from a Mac with Pim enabled and .scratch/native-smoke.txt open in TextEdit.
// This opt-in check posts real global keys and replaces only the named test document.
import AppKit
import ApplicationServices
import Carbon

var cleanup: () -> Void = {}

func fail(_ message: String) -> Never {
  fputs("FAIL: " + message + "\n", stderr)
  cleanup()
  exit(1)
}

func pause(_ seconds: TimeInterval) {
  RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let mode = CommandLine.arguments.dropFirst().first ?? "layout"
let environment = ProcessInfo.processInfo.environment

func soleAssistant() -> NSRunningApplication {
  // Include unpackaged swift run processes, which need not be registered with Launch Services.
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
  process.arguments = ["-x", "TypingAssistant"]
  let output = Pipe()
  process.standardOutput = output
  do { try process.run() } catch { fail("Cannot list Pim processes: \(error)") }
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationReason == .exit,
    process.terminationStatus == 0 || process.terminationStatus == 1
  else {
    fail("Cannot list Pim processes (pgrep exited \(process.terminationStatus))")
  }
  let pids = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
  guard pids.count == 1, let pid = pid_t(pids[0]) else {
    fail("Expected exactly one Pim process, found \(pids.count)")
  }
  let apps = NSRunningApplication.runningApplications(
    withBundleIdentifier: "dev.earthknow.TypingAssistant")
  guard apps.count == 1, let app = apps.first, app.processIdentifier == pid else {
    fail("PID \(pid) must be the only running app with the Pim bundle ID")
  }
  return app
}

if mode == "--check-instance" {
  let app = soleAssistant()
  print("Pim PID \(app.processIdentifier): \(app.bundleURL?.path ?? "unknown path")")
  exit(0)
}

// Seconds between key down and key up; workflow/burst/matrix default to a burst, a human is ~0.06.
let keyDelay =
  environment["TA_SMOKE_KEY_DELAY"].flatMap(Double.init)
  ?? (["burst", "matrix", "workflow"].contains(mode) ? 0.005 : 0.07)
// Seconds a workflow step waits for its expected text; long Compatibility runs need more than 3.
let expectTimeout = environment["TA_SMOKE_EXPECT_TIMEOUT"].flatMap(Double.init) ?? 3
let document = root.appendingPathComponent(
  mode == "zed-drag" ? ".scratch/native-smoke-zed.txt" : ".scratch/native-smoke.txt")
guard
  [
    "layout", "thai", "burst", "thai-glue", "translation",
    "selection", "drag",
    "matrix",
    "codex-drag", "codex-selection", "session", "codex-session", "zed-drag", "workflow",
    "fixture", "chrome-fixture", "chrome-workflow", "chrome-observe", "chrome-secure",
    "notes-fixture", "notes-workflow", "codex-workflow", "observe-click", "codex-observe",
    "observe",
  ]
  .contains(mode)
else {
  fail("Unknown test mode")
}
let assistant = soleAssistant()
let bundleID =
  [
    "codex": "com.openai.codex", "chrome": "com.google.Chrome",
    "notes": "com.apple.Notes", "zed": "dev.zed.Zed",
  ][String(mode.split(separator: "-")[0])] ?? "com.apple.TextEdit"
guard
  let editor = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    .first
else {
  fail("Open the target app and its synthetic test text first")
}
guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
  fail("Test runner needs Accessibility")
}
editor.activate(options: .activateAllWindows)
pause(0.5)

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
    return nil
  }
  return value
}

func requiredElement(_ parent: AXUIElement, _ name: String, or message: String) -> AXUIElement {
  var value = attribute(parent, name)
  for _ in 0..<20 where value == nil {
    pause(0.01)
    value = attribute(parent, name)
  }
  guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { fail(message) }
  return unsafeDowncast(value, to: AXUIElement.self)
}

func field() -> AXUIElement {
  let app = requiredElement(
    AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute,
    or: "Stopped: the target app is not frontmost")
  var pid: pid_t = 0
  guard AXUIElementGetPid(app, &pid) == .success else { fail("Cannot read the frontmost PID") }
  guard pid == editor.processIdentifier else {
    let front = NSRunningApplication(processIdentifier: pid)
    fail(
      "Stopped: frontmost PID \(pid) (\(front?.bundleIdentifier ?? front?.localizedName ?? "unknown")), expected target PID \(editor.processIdentifier)"
    )
  }
  let window = requiredElement(
    app, kAXFocusedWindowAttribute, or: "Stopped: no focused test window")
  if mode.hasPrefix("notes-") {
    guard attribute(window, kAXTitleAttribute) as? String == "Typing Assistant native fixture"
    else {
      fail("Stopped: Notes is not the separate synthetic note window")
    }
  } else if mode.hasPrefix("chrome-") {
    guard
      attribute(window, kAXTitleAttribute) as? String
        == "Typing Assistant native fixture - Google Chrome"
    else { fail("Stopped: Chrome is not on the local synthetic fixture") }
  } else if !mode.hasPrefix("codex-") {
    guard let raw = attribute(window, kAXDocumentAttribute) as? String,
      URL(string: raw)?.standardizedFileURL == document.standardizedFileURL
    else {
      fail("Stopped: the focused document is not .scratch/native-smoke.txt")
    }
  }
  let target = requiredElement(
    app, kAXFocusedUIElementAttribute, or: "Stopped: no focused test field")
  if mode.hasPrefix("codex-"),
    !["Do anything", "Work with ChatGPT"].contains(
      attribute(target, kAXDescriptionAttribute) as? String ?? "")
  {
    fail("Stopped: the focused element is not the Codex composer")
  }
  return target
}

func text() -> String {
  guard let text = attribute(field(), kAXValueAttribute) as? String else {
    fail("Cannot read test field")
  }
  return text
}

func select(_ range: NSRange) {
  var range = CFRange(location: range.location, length: range.length)
  let value = AXValueCreate(.cfRange, &range)!
  guard
    AXUIElementSetAttributeValue(field(), kAXSelectedTextRangeAttribute as CFString, value)
      == .success
  else {
    fail("Cannot select test text")
  }
}

func selectedRange() -> NSRange? {
  guard let value = attribute(field(), kAXSelectedTextRangeAttribute),
    CFGetTypeID(value) == AXValueGetTypeID()
  else { return nil }
  var range = CFRange()
  guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) else {
    return nil
  }
  return NSRange(location: range.location, length: range.length)
}

func prepare(_ text: String, selection: NSRange? = nil) {
  // Start a new user interaction so a previous test's Undo cannot consume this command.
  key(53)
  guard
    AXUIElementSetAttributeValue(field(), kAXValueAttribute as CFString, text as CFString)
      == .success
  else {
    fail("Cannot set test text")
  }
  let intended = selection ?? NSRange(location: text.utf16.count, length: 0)
  select(intended)
  for _ in 0..<50 {
    if selectedRange() == intended { return }
    pause(0.01)
  }
  fail("Selection did not reach the intended range")
}

func key(_ code: CGKeyCode, flags: CGEventFlags = [], repeats: Int = 0) {
  _ = field()
  let capsLocked = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
  for down in [true, false] {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
    event.flags = flags
    if code == 57 && (down ? !capsLocked : capsLocked) { event.flags.insert(.maskAlphaShift) }
    event.post(tap: .cghidEventTap)
    pause(keyDelay)
    if down {
      for _ in 0..<repeats {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        event.post(tap: .cghidEventTap)
        pause(0.03)
      }
    }
  }
  if !flags.isEmpty {
    let release = CGEvent(keyboardEventSource: nil, virtualKey: 59, keyDown: false)!
    release.type = .flagsChanged
    release.flags = capsLocked ? .maskAlphaShift : []
    release.post(tap: .cghidEventTap)
    pause(0.02)
  }
}

func waitFor(_ expected: String) {
  for _ in 0..<60 {
    if text() == expected { return }
    pause(0.05)
  }
  fail("Expected test text \(expected.debugDescription), got \(text().debugDescription)")
}

func waitUntil(timeout: TimeInterval = 3, interval: TimeInterval = 0.05, _ ready: () -> Bool) {
  let deadline = Date().addingTimeInterval(timeout)
  while !ready(), Date() < deadline { pause(interval) }
}

func convertLayout() { key(51, flags: .maskShift) }
func undo() { key(22, flags: [.maskControl, .maskAlternate, .maskCommand]) }

func verifyLayoutRoundTrip(
  from original: String, to expected: String, sourceKeyboard: String? = nil,
  targetKeyboard: String? = nil
) {
  convertLayout()
  waitFor(expected)
  if let targetKeyboard { waitForKeyboard(targetKeyboard) }
  undo()
  waitFor(original)
  if let sourceKeyboard { waitForKeyboard(sourceKeyboard) }
}

func observeConversion(to expected: String, alreadyConverted: Bool = false) -> (
  actual: String, started: Date, elapsed: TimeInterval
) {
  let started = Date()
  if !alreadyConverted { convertLayout() }
  waitUntil { text() == expected }
  let actual = text()
  return (actual, started, Date().timeIntervalSince(started))
}

func observeUndo(to original: String) -> String {
  undo()
  waitUntil { text() == original }
  return text()
}

/// Text of Pim's untitled notice panels, polled until one shows or `within` elapses.
func noticeTexts(within: TimeInterval) -> [String] {
  let app = AXUIElementCreateApplication(assistant.processIdentifier)
  func statics(_ element: AXUIElement, depth: Int) -> [String] {
    if attribute(element, kAXRoleAttribute) as? String == kAXStaticTextRole {
      return [attribute(element, kAXValueAttribute) as? String ?? ""]
    }
    guard depth < 6, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement]
    else { return [] }
    return children.flatMap { statics($0, depth: depth + 1) }
  }
  let deadline = Date().addingTimeInterval(within)
  repeat {
    let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    let texts = windows.filter { (attribute($0, kAXTitleAttribute) as? String ?? "").isEmpty }
      .flatMap { statics($0, depth: 0) }.filter { !$0.isEmpty }
    if !texts.isEmpty { return texts }
    pause(0.05)
  } while Date() < deadline
  return []
}

func keyboardID(_ source: TISInputSource) -> String {
  let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)!
  return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
}

func currentKeyboardID() -> String {
  keyboardID(TISCopyCurrentKeyboardInputSource().takeRetainedValue())
}

let abcKeyboard = "com.apple.keylayout.ABC"
let thaiKeyboard = "com.apple.keylayout.Thai"

func availableKeyboards() -> [TISInputSource] {
  TISCreateInputSourceList(nil, false).takeRetainedValue() as! [TISInputSource]
}

func testKeyboard(_ id: String, in sources: [TISInputSource], or message: String) -> TISInputSource
{
  guard let source = sources.first(where: { keyboardID($0) == id }) else { fail(message) }
  return source
}

func selectKeyboard(_ id: String, in sources: [TISInputSource], or message: String) {
  guard TISSelectInputSource(testKeyboard(id, in: sources, or: message)) == noErr else {
    fail(message)
  }
}

func waitForKeyboard(_ expected: String) {
  for _ in 0..<60 {
    if currentKeyboardID() == expected { return }
    pause(0.05)
  }
  fail("Keyboard did not switch to \(expected)")
}

func captureNoticeIfRequested() {
  guard let output = environment["TA_SMOKE_NOTICE_OUT"] else { return }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
  process.arguments = [root.appendingPathComponent("scripts/measure-notice.swift").path]
  FileManager.default.createFile(atPath: output, contents: nil)
  guard let file = FileHandle(forWritingAtPath: output) else { fail("Cannot save Notice geometry") }
  defer { try? file.close() }
  process.standardOutput = file
  do { try process.run() } catch { fail("Cannot measure Notice: \(error)") }
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { fail("Notice measurement failed") }
}

func newOutputPath(argument: Int, ifExists message: String) -> URL {
  let output = URL(fileURLWithPath: CommandLine.arguments[argument])
  guard !FileManager.default.fileExists(atPath: output.path) else { fail(message) }
  return output
}

func readFixture<T: Decodable>(_ type: T.Type) throws -> T {
  let url = URL(fileURLWithPath: CommandLine.arguments[2])
  return try JSONDecoder().decode(type, from: Data(contentsOf: url))
}

func saveResults(_ observations: [[String: Any]], to output: URL) throws {
  let data = try JSONSerialization.data(
    withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
  try data.write(to: output, options: .atomic)
}

let shortcut: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
let originalKeyboard = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
cleanup = { TISSelectInputSource(originalKeyboard) }
defer { cleanup() }

if mode == "observe-click" {
  _ = field()
  let count = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  count.initialize(to: 0)
  defer { count.deallocate() }
  guard
    let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
      eventsOfInterest: 1 << CGEventType.leftMouseDown.rawValue,
      callback: { _, _, event, pointer in
        pointer?.assumingMemoryBound(to: Int.self).pointee += 1
        return Unmanaged.passUnretained(event)
      }, userInfo: count)
  else { fail("Cannot observe global mouse events") }
  let source = CFMachPortCreateRunLoopSource(nil, tap, 0)!
  CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
  print("READY: observing global leftMouseDown for 10 seconds")
  fflush(stdout)
  pause(10)
  CFMachPortInvalidate(tap)
  CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
  print("OBSERVED: global leftMouseDown count=\(count.pointee)")
} else if mode == "chrome-secure" {
  guard attribute(field(), kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole else {
    fail("Focus the synthetic password field on the local fixture")
  }
  convertLayout()
  print("OBSERVED: native shortcut in secure field; runner did not request its text")
} else if mode == "codex-observe" {
  guard CommandLine.arguments.count == 4 else {
    fail("Provide the fixture and a new observation path")
  }
  let fixture = try readFixture([String: String].self)
  let actual = text()
  guard let expected = fixture["expected"],
    actual == expected || actual == fixture["source"]
      || actual == expected.replacingOccurrences(of: "\n\n", with: "\n")
  else { fail("Codex draft does not match the synthetic observation fixture") }
  let output = newOutputPath(argument: 3, ifExists: "Observation already exists")
  try JSONSerialization.data(
    withJSONObject: ["actual": actual, "expected": expected],
    options: [.prettyPrinted, .sortedKeys]
  ).write(to: output)
} else if mode == "chrome-observe" || mode == "observe" {
  guard CommandLine.arguments.count == 3 else { fail("Provide a new observation path") }
  let output = newOutputPath(argument: 2, ifExists: "Observation already exists")
  try JSONSerialization.data(
    withJSONObject: [
      "actual": text(), "selection": String(describing: selectedRange()),
      "location": selectedRange()?.location ?? -1, "length": selectedRange()?.length ?? -1,
      "time": ISO8601DateFormatter().string(from: Date()),
    ], options: [.prettyPrinted, .sortedKeys]
  ).write(to: output)
} else if mode == "workflow" || mode == "chrome-workflow" || mode == "notes-workflow"
  || mode == "codex-workflow"
{
  if mode == "codex-workflow", !["", "\nDo anything", "Do anything"].contains(text()) {
    fail("Codex workflow requires an empty composer; preserve any existing draft")
  }
  let pasteboard = NSPasteboard.general
  let savedClipboard = (pasteboard.pasteboardItems ?? []).map { item in
    item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
  }
  var clipboardCount = pasteboard.changeCount
  cleanup = {
    TISSelectInputSource(originalKeyboard)
    guard pasteboard.changeCount == clipboardCount else { return }
    let items = savedClipboard.map { entries in
      let item = NSPasteboardItem()
      for (type, data) in entries { item.setData(data, forType: type) }
      return item
    }
    pasteboard.clearContents()
    if !items.isEmpty { pasteboard.writeObjects(items) }
  }
  struct Step: Decodable {
    let keys: [CGKeyCode]?
    let flags: UInt64?
    let keyboard: String?
    let waitSeconds: Double?
    let expected: String?
    let expectedFromStep: Int?
    let expectedKeyboard: String?
    let expectedCaret: Int?
    let repeats: Int?
    /// Accessibility selection `[location, length]`, standing in for a mouse drag.
    let selectRange: [Int]?
    /// Record the notice panel text the user would see after this step.
    let readNotice: Bool?
  }
  struct Scenario: Decodable {
    let id: String
    let initial: String
    let steps: [Step]
  }
  guard CommandLine.arguments.count == 4 else {
    fail("workflow requires fixture and results paths")
  }
  // TA_SMOKE_SKIP_IDS / TA_SMOKE_ONLY_IDS: comma-separated scenario ids, for partial reruns.
  let skipped = Set((environment["TA_SMOKE_SKIP_IDS"] ?? "").split(separator: ",").map(String.init))
  let only = Set((environment["TA_SMOKE_ONLY_IDS"] ?? "").split(separator: ",").map(String.init))
  let scenarios = try readFixture([Scenario].self).filter {
    !skipped.contains($0.id) && (only.isEmpty || only.contains($0.id))
  }
  let output = newOutputPath(
    argument: 3, ifExists: "Results already exist; preserve the first attempt")
  let sources = availableKeyboards()
  var observations: [[String: Any]] = []
  var failures = 0
  for scenario in scenarios {
    prepare(scenario.initial)
    var passed = true
    var steps: [[String: Any]] = []
    for (index, step) in scenario.steps.enumerated() {
      let started = Date()
      let clipboardBefore = pasteboard.changeCount
      let expected: String?
      if let previous = step.expectedFromStep {
        guard previous > 0, previous <= steps.count else {
          fail("Expected text must reference a completed step")
        }
        expected = steps[previous - 1]["actual"] as? String
      } else {
        expected = step.expected
      }
      if let id = step.keyboard {
        selectKeyboard(id, in: sources, or: "Missing test keyboard")
        waitForKeyboard(id)
        // The target app applies a new input source a moment after TIS reports it.
        pause(0.25)
      }
      guard (0...20).contains(step.repeats ?? 0) else { fail("Invalid key repeat count") }
      if let range = step.selectRange {
        guard range.count == 2 else { fail("selectRange needs [location, length]") }
        select(NSRange(location: range[0], length: range[1]))
        pause(0.15)
      }
      for code in step.keys ?? [] {
        key(code, flags: CGEventFlags(rawValue: step.flags ?? 0), repeats: step.repeats ?? 0)
      }
      if let seconds = step.waitSeconds {
        guard (0...90).contains(seconds) else { fail("Invalid wait") }
        pause(seconds)
      }
      if let expected {
        waitUntil(timeout: expectTimeout, interval: 0.01) { text() == expected }
      }
      let notice = step.readNotice == true ? noticeTexts(within: 1.5) : nil
      let actual = text()
      clipboardCount = pasteboard.changeCount
      var keyboard = currentKeyboardID()
      if let wanted = step.expectedKeyboard {
        // This process learns about an input source selected by the app a moment later.
        let deadline = Date().addingTimeInterval(expectTimeout)
        while keyboard != wanted && Date() < deadline {
          pause(0.01)
          keyboard = currentKeyboardID()
        }
      }
      let caret = selectedRange()
      let matches =
        (expected == nil || actual == expected)
        && (step.expectedKeyboard == nil || keyboard == step.expectedKeyboard)
        && (step.expectedCaret == nil || caret == NSRange(location: step.expectedCaret!, length: 0))
      var record: [String: Any] = [
        "step": index + 1, "actual": actual, "keyboard": keyboard,
        "selection": ["location": caret?.location ?? -1, "length": caret?.length ?? -1],
        "passed": matches, "elapsedSeconds": Date().timeIntervalSince(started),
        "clipboardChanges": pasteboard.changeCount - clipboardBefore,
      ]
      if let expected { record["expected"] = expected }
      if let notice { record["notice"] = notice }
      steps.append(record)
      if !matches {
        passed = false
        break
      }
    }
    observations.append([
      "id": scenario.id, "time": ISO8601DateFormatter().string(from: Date()),
      "passed": passed, "steps": steps,
    ])
    try saveResults(observations, to: output)
    print("\(passed ? "PASS" : "FAIL"): \(scenario.id)")
    fflush(stdout)
    if !passed { failures += 1 }
  }
  if failures > 0 {
    fail("\(failures) workflows failed; see \(output.path)")
  }
} else if mode == "session" || mode == "codex-session" {
  guard CommandLine.arguments.count == 3 else { fail("session requires a new results JSON path") }
  let output = newOutputPath(
    argument: 2, ifExists: "Results already exist; choose a new path to preserve the first attempt")
  let english = testKeyboard(abcKeyboard, in: availableKeyboards(), or: "Enable ABC")
  TISSelectInputSource(english)
  let initial = "prefix "
  if mode == "codex-session" {
    guard text() == initial,
      selectedRange() == NSRange(location: initial.utf16.count, length: 0)
    else { fail("Prepare the synthetic Codex draft with its caret at the end") }
  } else {
    prepare(initial)
  }
  var expected = "prefix "
  var observations: [[String: Any]] = []
  let started = Date()
  for iteration in 1...30 {
    TISSelectInputSource(english)
    pause(0.1)
    for code: CGKeyCode in [37, 41, 16, 37, 3, 32] { key(code) }
    waitFor(expected + "l;ylfu")
    let convertedText = expected + "สวัสดี"
    let (actual, commandStarted, elapsed) = observeConversion(to: convertedText)
    let converted = actual == convertedText
    observations.append([
      "iteration": iteration, "elapsedSeconds": elapsed,
      "undoAndRedo": iteration.isMultiple(of: 3),
      "time": ISO8601DateFormatter().string(from: commandStarted), "converted": converted,
      "actual": actual,
    ])
    try saveResults(observations, to: output)
    guard converted else { fail("Session iteration \(iteration) did not convert") }
    if iteration.isMultiple(of: 3) {
      let undoText = expected + "l;ylfu"
      let undoPassed = observeUndo(to: undoText) == undoText
      observations[observations.count - 1]["undoPassed"] = undoPassed
      try saveResults(observations, to: output)
      guard undoPassed else { fail("Session iteration \(iteration) did not Undo") }
      // The primary key reads the restored word from the field and converts it again.
      convertLayout()
      waitFor(convertedText)
    }
    key(49)
    expected += "สวัสดี "
    waitFor(expected)
    print("PASS: session iteration \(iteration) elapsed=\(elapsed)")
    fflush(stdout)
    let next = started.addingTimeInterval(Double(iteration) * 20)
    if next > Date() { pause(next.timeIntervalSinceNow) }
  }
} else if mode == "matrix" {
  struct Case: Decodable {
    let id: String
    let source: String
    let expected: String
    let keys: [CGKeyCode]?
    let waitBeforeCommandSeconds: Double?
    let keyboardBeforeCommand: String?
  }
  guard CommandLine.arguments.count == 4 else {
    fail("matrix requires a fixture JSON path and a new results JSON path")
  }
  let cases = try readFixture([Case].self)
  let output = newOutputPath(
    argument: 3, ifExists: "Results already exist; choose a new path to preserve the first attempt")
  let sources = availableKeyboards()
  let english = testKeyboard(abcKeyboard, in: sources, or: "Enable ABC")
  var observations: [[String: Any]] = []
  var failures = 0
  for test in cases {
    TISSelectInputSource(english)
    pause(0.1)
    prepare(test.keys == nil ? test.source : "")
    if let keys = test.keys {
      for code in keys { key(code) }
      pause(0.1)
    } else {
      key(0, flags: .maskCommand)
      pause(0.1)
      guard attribute(field(), kAXSelectedTextAttribute) as? String == test.source else {
        fail("Select All did not select the fixture")
      }
    }
    if let delay = test.waitBeforeCommandSeconds {
      guard (0...90).contains(delay) else { fail("Invalid test delay") }
      pause(delay)
    }
    if let id = test.keyboardBeforeCommand {
      selectKeyboard(id, in: sources, or: "Missing test input source")
      pause(0.1)
    }
    let before = text()
    let beforeKeyboard = currentKeyboardID()
    let alreadyConverted = test.keys != nil && before == test.expected
    let (actual, started, elapsed) = observeConversion(
      to: test.expected, alreadyConverted: alreadyConverted)
    let converted = actual == test.expected
    let afterKeyboard = currentKeyboardID()
    var restored: String?
    var undoKeyboard: String?
    let undoAttempted = converted && !alreadyConverted
    if undoAttempted {
      restored = observeUndo(to: before)
      undoKeyboard = currentKeyboardID()
    }
    let undoPassed = restored == before
    let passed = converted && (!undoAttempted || undoPassed)
    if !passed { failures += 1 }
    var observation: [String: Any] = [
      "id": test.id, "time": ISO8601DateFormatter().string(from: started),
      "input": test.keys == nil ? "Command+A" : "physical-key replay",
      "source": test.source, "expected": test.expected, "beforeHotkey": before,
      "actual": actual, "converted": converted, "undoAttempted": undoAttempted,
      "trigger": alreadyConverted ? "Auto before hotkey" : "Shift+Backspace",
      "elapsedSeconds": elapsed, "beforeKeyboard": beforeKeyboard,
      "afterKeyboard": afterKeyboard,
    ]
    observation["undoPassed"] = undoAttempted ? undoPassed : NSNull()
    observation["afterUndo"] = restored
    observation["undoKeyboard"] = undoKeyboard
    observations.append(observation)
    try saveResults(observations, to: output)
    let verdict = alreadyConverted ? "OBSERVED_AUTO" : (passed ? "PASS" : "FAIL")
    print(
      "\(verdict): \(test.id) conversion=\(converted) undoAttempted=\(undoAttempted) undo=\(undoPassed) source=\(test.source.utf16.count) actual=\(actual.utf16.count)"
    )
    fflush(stdout)
  }
  if failures > 0 {
    fail("\(failures) of \(cases.count) cases failed; see \(output.path)")
  }
} else if mode == "zed-drag" {
  _ = field()
  convertLayout()
  pause(0.5)
  print("OBSERVE: Shift+Backspace sent to the selected synthetic Zed text")
} else if mode == "selection" || mode == "drag" || mode.hasSuffix("fixture")
  || mode.hasPrefix("codex-")
{
  var fixture = [
    "source": "prefix l;ylfu suffix", "expected": "prefix สวัสดี suffix", "selection": "l;ylfu",
  ]
  if mode == "codex-selection" || mode.hasSuffix("fixture") {
    guard CommandLine.arguments.count == 3 else { fail("Provide the synthetic fixture JSON path") }
    fixture = try readFixture([String: String].self)
  }
  guard let original = fixture["source"], let expected = fixture["expected"],
    let selection = fixture["selection"]
  else { fail("Invalid Selection fixture") }
  if mode == "selection" {
    prepare(original, selection: NSRange(location: 7, length: 6))
  } else {
    let selected = (attribute(field(), kAXSelectedTextAttribute) as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let intended = selection.trimmingCharacters(in: .whitespacesAndNewlines)
    // Codex AXSelectedText omits line breaks even when Select All visibly includes both lines.
    let matchesSelection =
      (selection.isEmpty && selectedRange()?.length == 0) || selected == intended
      || (mode == "codex-selection"
        && selected == intended.replacingOccurrences(of: "\n", with: ""))
    guard text() == original, matchesSelection else {
      fail("Select the specified synthetic fixture before running this case")
    }
  }
  verifyLayoutRoundTrip(from: original, to: expected)
  print("PASS: Shift+Backspace Selection, surrounding text, and dedicated Undo")
} else if mode == "thai-glue" {
  // `user` typed on the Thai layout is `ีหำพ`. Manual: after `อีก ` the primary key converts
  // only the mistyped word and keeps the space; glued to `อีก` it converts only the tail.
  // Auto: the trailing space converts the tail alone.
  selectKeyboard(thaiKeyboard, in: availableKeyboards(), or: "Enable Thai")
  let manual: [([CGKeyCode], String, String)] = [
    ([9, 32, 2, 49, 32, 1, 14, 15, 49], "prefix อีก ีหำพ ", "prefix อีก user "),
    ([9, 32, 2, 32, 1, 14, 15], "prefix อีกีหำพ", "prefix อีกuser"),
  ]
  for (keys, mistyped, expected) in manual {
    prepare("prefix ")
    for code in keys { key(code) }
    waitFor(mistyped)
    verifyLayoutRoundTrip(from: mistyped, to: expected, sourceKeyboard: thaiKeyboard)
  }
  prepare("prefix ")
  key(57, flags: .maskControl)
  for code: CGKeyCode in [9, 32, 2, 32, 1, 14, 15, 49] { key(code) }
  waitFor("prefix อีกuser ")
  undo()
  waitFor("prefix อีกีหำพ ")
  for _ in 0..<2 { key(57, flags: .maskControl) }
  print("PASS: thai-glue, spaced and glued mistyped word, Auto tail, and dedicated Undo")
} else if mode == "translation" {
  let sources = [
    "Please send the meeting notes by Friday.",
    "โปรดส่งรายงานการประชุมให้ฉันภายในวันศุกร์",
  ]
  for source in sources {
    let original = "ก่อน 👩🏽‍💻 \(source) หลัง"
    let selection = (original as NSString).range(of: source)
    prepare(original, selection: selection)
    key(28, flags: shortcut)
    // Allow the first request to prepare the Neural Engine model on a cold Mac.
    waitUntil(timeout: 360) { text() != original }
    let result = text()
    guard result != original, result.hasPrefix("ก่อน 👩🏽‍💻 "), result.hasSuffix(" หลัง") else {
      fail("Translation did not replace only the test Selection: \(result.debugDescription)")
    }
    undo()
    waitFor(original)
  }
  print("PASS: Thai and English Translation, Selection boundaries, Unicode, and Undo")
} else {
  let sourceID = mode == "thai" ? thaiKeyboard : abcKeyboard
  let targetID = mode == "thai" ? abcKeyboard : thaiKeyboard
  selectKeyboard(sourceID, in: availableKeyboards(), or: "Enable both ABC and Thai input sources")
  prepare("prefix ")
  var expected = "prefix "
  let characters =
    mode == "thai" ? ["ส", "ว", "ั", "ส", "ด", "ี", " "] : ["l", ";", "y", "l", "f", "u", " "]
  for (code, character) in zip([37, 41, 16, 37, 3, 32, 49] as [CGKeyCode], characters) {
    key(code)
    expected += character
    if mode != "burst" { waitFor(expected) }
  }
  waitFor(expected)
  verifyLayoutRoundTrip(
    from: expected, to: mode == "thai" ? "prefix l;ylfu " : "prefix สวัสดี ",
    sourceKeyboard: sourceID, targetKeyboard: targetID)
  key(36)
  waitFor(expected + "\n")
  convertLayout()
  pause(0.25)
  guard text() == expected + "\n" else { fail("Layout conversion crossed Enter") }
  print(
    "PASS: \(mode), text before the Insertion point, trailing Space, keyboard switch, Undo, and Enter boundary"
  )
}
