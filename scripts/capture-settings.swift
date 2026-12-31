// Captures one pane of the installed Pim Settings window as a PNG.
// Needs Screen Recording and Accessibility for the terminal; it never requests either.
// Usage: swift scripts/capture-settings.swift --pane <id> --size <size> --out <png>
import AppKit
import ApplicationServices

let panes = [
  "general", "voice", "ai", "captureText", "localModels", "shortcuts", "permissions", "labs",
]
let bundleID = "dev.earthknow.TypingAssistant"
let appURL = URL(
  fileURLWithPath: ProcessInfo.processInfo.environment["TA_CAPTURE_APP"]
    ?? "/Applications/Pim.app")

func usage() -> Never {
  fputs(
    "Usage: swift scripts/capture-settings.swift --pane <\(panes.joined(separator: "|"))>"
      + " --size <default|min|keep> --out <png>\n",
    stderr)
  exit(64)
}

var options: [String: String] = [:]
var arguments = CommandLine.arguments.dropFirst()
while let name = arguments.popFirst() {
  guard ["--pane", "--size", "--out"].contains(name), options[name] == nil,
    let value = arguments.popFirst()
  else { usage() }
  options[name] = value
}
guard let pane = options["--pane"], panes.contains(pane), let size = options["--size"],
  ["default", "min", "keep"].contains(size), let out = options["--out"], !out.isEmpty
else { usage() }
let output = URL(fileURLWithPath: out)
let manual =
  "Manual capture: open Pim Settings, select the \(pane) pane"
  + ", press Cmd+Shift+4, then Space, click the Settings window, and save it to \(out)"

func fail(_ message: String, code: Int32 = 1) -> Never {
  fputs("FAIL: " + message + "\n" + manual + "\n", stderr)
  exit(code)
}

func pause(_ seconds: TimeInterval) {
  RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

guard CGPreflightScreenCaptureAccess() else {
  fail("This runner needs Screen Recording permission", code: 2)
}
guard AXIsProcessTrusted() else { fail("This runner needs Accessibility permission", code: 3) }

var requested: CGSize?
if size != "keep" {
  guard let evidence = ProcessInfo.processInfo.environment["EVID"], !evidence.isEmpty else {
    fail("Set EVID to the evidence folder that holds renders/sizes.txt")
  }
  let file = URL(fileURLWithPath: evidence).appendingPathComponent("renders/sizes.txt")
  guard let contents = try? String(contentsOf: file, encoding: .utf8) else {
    fail("Cannot read \(file.path)")
  }
  var sizes: [String: CGSize] = [:]
  for line in contents.split(whereSeparator: \.isNewline) {
    let pair = line.split(separator: "=", maxSplits: 1)
    let numbers = pair.last?.split(separator: "x").compactMap {
      Double($0.trimmingCharacters(in: .whitespaces))
    }
    if pair.count == 2, let numbers, numbers.count == 2, numbers.allSatisfy({ $0 > 0 }) {
      sizes[pair[0].trimmingCharacters(in: .whitespaces)] = CGSize(
        width: numbers[0], height: numbers[1])
    }
  }
  guard sizes["default"] != nil, sizes["min"] != nil else {
    fail("\(file.path) needs the lines default=<W>x<H> and min=<W>x<H>")
  }
  requested = sizes[size]
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
    return nil
  }
  return value
}

func identifier(_ element: AXUIElement) -> String? {
  attribute(element, kAXIdentifierAttribute) as? String
}

/// The first element within `depth` levels below `element`, itself included, that `matches`.
func find(_ element: AXUIElement, depth: Int, _ matches: (AXUIElement) -> Bool) -> AXUIElement? {
  if matches(element) { return element }
  guard depth > 0, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement]
  else { return nil }
  for child in children {
    if let found = find(child, depth: depth - 1, matches) { return found }
  }
  return nil
}

func axValue(_ element: AXUIElement, _ name: String) -> AXValue? {
  guard let raw = attribute(element, name), CFGetTypeID(raw) == AXValueGetTypeID() else {
    return nil
  }
  return unsafeDowncast(raw, to: AXValue.self)
}

func axSize(_ element: AXUIElement) -> CGSize? {
  var value = CGSize.zero
  guard let raw = axValue(element, kAXSizeAttribute), AXValueGetValue(raw, .cgSize, &value)
  else { return nil }
  return value
}

func axPosition(_ element: AXUIElement) -> CGPoint? {
  var value = CGPoint.zero
  guard let raw = axValue(element, kAXPositionAttribute), AXValueGetValue(raw, .cgPoint, &value)
  else { return nil }
  return value
}

// Reopening the running app makes it show Settings through applicationShouldHandleReopen; a
// cold launch gets no reopen event, so it is opened a second time.
func openApp() {
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = true
  let opened = DispatchSemaphore(value: 0)
  nonisolated(unsafe) var openError: String?
  NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
    openError = error?.localizedDescription
    opened.signal()
  }
  let openDeadline = Date().addingTimeInterval(10)
  while opened.wait(timeout: .now()) == .timedOut {
    guard Date() < openDeadline else { fail("Pim did not open within 10 seconds") }
    pause(0.05)
  }
  if let openError { fail("Cannot open \(appURL.path): \(openError)") }
}
let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
openApp()
if !wasRunning {
  pause(1.5)
  openApp()
}

var running: [NSRunningApplication] = []
var settings: AXUIElement?
let windowDeadline = Date().addingTimeInterval(5)
repeat {
  running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
  if running.count == 1 {
    let app = AXUIElementCreateApplication(running[0].processIdentifier)
    let titled = (attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
      !(attribute($0, kAXTitleAttribute) as? String ?? "").isEmpty
    }
    settings =
      titled.first { attribute($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole }
      ?? titled.first
  }
  if settings == nil { pause(0.1) }
} while settings == nil && Date() < windowDeadline
guard running.count == 1 else { fail("Expected one running \(bundleID), found \(running.count)") }
guard let window = settings else { fail("No titled Settings window appeared within 5 seconds") }
let pid = running[0].processIdentifier

guard let sidebar = find(window, depth: 10, { identifier($0) == "sidebar" }) else {
  fail("Cannot find the sidebar list")
}
let rowID = "sidebar.row.\(pane)"
guard let rows = attribute(sidebar, kAXRowsAttribute) as? [AXUIElement],
  let row = rows.first(where: { find($0, depth: 4, { identifier($0) == rowID }) != nil })
else {
  if pane == "localModels" {
    fail("Local Models requires Voice or Translate & Rewrite to be enabled in the test profile.")
  }
  fail("Cannot find the sidebar row \(rowID)")
}
if AXUIElementSetAttributeValue(sidebar, kAXSelectedRowsAttribute as CFString, [row] as CFArray)
  != .success
{
  guard
    AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue)
      == .success
  else { fail("Cannot select the sidebar row \(rowID)") }
}
let pageID = "settings.page.\(pane)"
let selectionDeadline = Date().addingTimeInterval(2)
while true {
  let selected = attribute(sidebar, kAXSelectedRowsAttribute) as? [AXUIElement] ?? []
  if selected.count == 1, CFEqual(selected[0], row),
    find(window, depth: 10, { identifier($0) == pageID }) != nil
  {
    break
  }
  guard Date() < selectionDeadline else { fail("The sidebar did not reveal \(pageID)", code: 4) }
  pause(0.05)
}

if var target = requested {
  guard let value = AXValueCreate(.cgSize, &target),
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) == .success
  else { fail("Cannot resize the Settings window") }
  pause(0.5)
}
guard let actual = axSize(window) else {
  fail("Cannot read the Settings window size")
}
let origin = axPosition(window)
print(
  "pane=\(pane) requested=\(size)"
    + " actual=\(Int(actual.width.rounded()))x\(Int(actual.height.rounded()))")
fflush(stdout)

let windows =
  CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
  as? [[String: Any]] ?? []
let match = windows.first { info in
  guard info[kCGWindowOwnerPID as String] as? Int == Int(pid),
    info[kCGWindowLayer as String] as? Int == 0,
    let raw = info[kCGWindowBounds as String] as? NSDictionary,
    let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary)
  else { return false }
  return abs(bounds.width - actual.width) <= 1 && abs(bounds.height - actual.height) <= 1
    && (origin.map { abs(bounds.minX - $0.x) <= 1 && abs(bounds.minY - $0.y) <= 1 } ?? true)
}
guard let windowNumber = match?[kCGWindowNumber as String] as? Int else {
  fail("No on-screen window of PID \(pid) matches the Settings window frame")
}

do {
  try FileManager.default.createDirectory(
    at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
} catch {
  fail("Cannot create \(output.deletingLastPathComponent().path): \(error.localizedDescription)")
}
let capture = Process()
capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
capture.arguments = ["-x", "-o", "-l", String(windowNumber), output.path]
do {
  try capture.run()
} catch {
  fail("Cannot run screencapture: \(error.localizedDescription)")
}
capture.waitUntilExit()
guard capture.terminationStatus == 0 else {
  fail("screencapture exited with status \(capture.terminationStatus)")
}
let written = try? FileManager.default.attributesOfItem(atPath: output.path)
guard written?[.size] as? Int ?? 0 > 0 else { fail("screencapture wrote no image to \(out)") }
