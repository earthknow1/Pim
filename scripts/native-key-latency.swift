// Opt-in comparison on an unlocked Mac. Posts synthetic keys only to the exact TextEdit fixture.
// Measures event-to-AX-readback, not pixels or physical keyboard delay.
import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

func stop(_ message: String) -> Never {
  fputs("STOP: " + message + "\n", stderr)
  exit(2)
}

func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
    return nil
  }
  return value
}

func element(_ value: CFTypeRef?) -> AXUIElement? {
  guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
  return unsafeDowncast(value, to: AXUIElement.self)
}

func selection(_ field: AXUIElement) -> CFRange? {
  guard let value = attr(field, kAXSelectedTextRangeAttribute),
    CFGetTypeID(value) == AXValueGetTypeID()
  else { return nil }
  var range = CFRange()
  return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) ? range : nil
}

func inputSource() -> String? {
  let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
  guard let value = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) else {
    return nil
  }
  return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
}

let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent(".scratch/native-key-latency.txt")
  .standardizedFileURL
let seed = "TA_LATENCY_FIXTURE:"
let appID = "dev.earthknow.TypingAssistant"
let baseline = NSRunningApplication.runningApplications(withBundleIdentifier: appID)
guard CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--run-synthetic" else {
  stop("Explicit opt-in required. See docs/verification/typing-reliability.md.")
}
guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
  stop("Runner does not already have Accessibility and event posting access.")
}
guard baseline.count <= 1 else { stop("More than one Pim instance is visible.") }
guard inputSource() == "com.apple.keylayout.ABC" else { stop("Select ABC before measuring.") }
guard let app = NSWorkspace.shared.frontmostApplication,
  app.bundleIdentifier == "com.apple.TextEdit", !IsSecureEventInputEnabled()
else { stop("Unlock the Mac and focus the disposable TextEdit fixture; secure input must be off.") }
let target = AXUIElementCreateApplication(app.processIdentifier)
let timeout = AXUIElementSetMessagingTimeout(target, 0.1)
guard timeout == .success else { stop("Cannot bound Accessibility reads.") }

func verifiedField() -> AXUIElement? {
  guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
    !IsSecureEventInputEnabled(),
    let window = element(attr(target, kAXFocusedWindowAttribute)),
    let rawDoc = attr(window, kAXDocumentAttribute) as? String,
    URL(string: rawDoc)?.standardizedFileURL == fixture,
    let field = element(attr(target, kAXFocusedUIElementAttribute)),
    attr(field, kAXRoleAttribute) as? String == kAXTextAreaRole
  else { return nil }
  return field
}

guard let initial = verifiedField(), attr(initial, kAXValueAttribute) as? String == seed,
  let initialCaret = selection(initial),
  initialCaret.location == seed.utf16.count, initialCaret.length == 0
else { stop("Expected the exact fixture contents and a collapsed caret at its end.") }

let clock = ContinuousClock()
var samples: [Double] = []
var expected = seed
for _ in 0..<30 {
  guard inputSource() == "com.apple.keylayout.ABC",
    let field = verifiedField(), CFEqual(initial, field),
    attr(field, kAXValueAttribute) as? String == expected,
    let caret = selection(field), caret.location == expected.utf16.count, caret.length == 0,
    let down = CGEvent(keyboardEventSource: nil, virtualKey: 7, keyDown: true),
    let up = CGEvent(keyboardEventSource: nil, virtualKey: 7, keyDown: false)
  else { stop("Focus, fixture text, caret, or layout changed before posting; no next key sent.") }
  expected += "x"
  down.flags = []
  up.flags = []
  let start = clock.now
  down.post(tap: .cghidEventTap)
  up.post(tap: .cghidEventTap)
  var seen = false
  while clock.now < start.advanced(by: .milliseconds(800)) {
    guard let current = verifiedField(), CFEqual(initial, current),
      let actual = attr(current, kAXValueAttribute) as? String
    else { stop("Focus left the fixture; no further key sent.") }
    if actual == expected {
      let elapsed = start.duration(to: clock.now).components
      samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
      seen = true
      break
    }
    guard actual == String(expected.dropLast()) else {
      stop("Unexpected fixture edit; no further key sent.")
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.002))
  }
  guard seen else { stop("The synthetic key was not read back in 800 ms.") }
  RunLoop.current.run(until: Date().addingTimeInterval(0.035))
}

let steady = samples.dropFirst().sorted()
func percentile(_ values: [Double], _ q: Double) -> Double {
  values[min(values.count - 1, max(0, Int(ceil(Double(values.count) * q)) - 1))]
}
let running = baseline.first?.bundleURL.flatMap { Bundle(url: $0) }
let build = running?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "off"
let revision = running?.object(forInfoDictionaryKey: "TACommitHash") as? String ?? "unknown"
let mode = UserDefaults(suiteName: appID)?.string(forKey: "layoutMode") ?? "Manual"
print(
  String(
    format: "build=%@ revision=%@ mode=%@ n=%d first_ms=%.2f p50_ms=%.2f p95_ms=%.2f max_ms=%.2f",
    build, revision, mode, samples.count, samples[0], percentile(steady, 0.50),
    percentile(steady, 0.95), steady.last ?? 0))
