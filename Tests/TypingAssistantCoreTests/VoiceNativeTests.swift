import AppKit
import ApplicationServices
import Testing
import TypingAssistantCore

@testable import TypingAssistant

// Opt in on a Mac with Accessibility permission. No microphone or user document is involved.
@Test(
  .enabled(if: ProcessInfo.processInfo.environment["TA_VOICE_NATIVE"] == "1"),
  arguments: ["", "ร่าง 👩🏽‍💻 ", "บรรทัดแรก\nบรรทัดที่สอง "])
@MainActor func voiceNativeFieldRevisesThaiDraft(prefix: String) async throws {
  try #require(AXIsProcessTrusted(), "The test runner needs Accessibility permission")
  let fixture = Process()
  let moveFocus = Pipe()
  fixture.standardInput = moveFocus
  fixture.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
  fixture.arguments = [
    "-e",
    """
    import AppKit
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 140), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.title = "Pim Voice test"
    let draft = NSTextView(frame: NSRect(x: 8, y: 76, width: 400, height: 55))
    draft.string = \(String(reflecting: prefix))
    window.contentView!.addSubview(draft)
    let other = NSTextView(frame: NSRect(x: 8, y: 8, width: 400, height: 55))
    other.string = "ข้อความอีกช่อง"
    window.contentView!.addSubview(other)
    FileHandle.standardInput.readabilityHandler = { handle in
      handle.readabilityHandler = nil
      DispatchQueue.main.async { window.makeFirstResponder(other) }
    }
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(draft)
    draft.setSelectedRange(NSRange(location: draft.string.utf16.count, length: 0))
    app.activate()
    Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { _ in exit(0) }
    app.run()
    """,
  ]
  try fixture.run()
  defer { if fixture.isRunning { fixture.terminate() } }
  let pid = fixture.processIdentifier

  func value(_ element: AXUIElement) -> String? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &result) == .success
    else { return nil }
    return result as? String
  }
  func fixtureFocused() -> Bool {
    fixture.isRunning && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  }
  func waitForField(_ expected: String, activate: Bool = false) async throws -> AXUIElement {
    var needsActivation = activate
    for _ in 0..<100 {
      if let element = FocusedElement.of(pid: pid), value(element) == expected {
        if fixtureFocused() { return element }
        if needsActivation {
          let app = AXUIElementCreateApplication(pid)
          let result = AXUIElementSetAttributeValue(
            app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
          try #require(result == .success)
          needsActivation = false
        }
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw CocoaError(.executableLoad)
  }

  let draft = try await waitForField(prefix, activate: true)
  let field = AccessibilityText(forDictation: true)
  let session = VoiceSession(field: field, mayWrite: fixtureFocused)
  let id = try #require(session.begin(engine: .apple))
  await session.receive(.partial("นัดคุยที่ Google มีต"), for: id)
  try #require(value(draft) == prefix + "นัดคุยที่ Google มีต")
  await session.receive(.partial("นัดคุยที่ Google Meet 10:30"), for: id)
  try #require(value(draft) == prefix + "นัดคุยที่ Google Meet 10:30")
  let preview = try #require(session.preview)
  let bounds = try #require(field.dictationWordBounds(preview))
  let underline = VoiceUnderline()
  defer { underline.orderOut(nil) }
  underline.update(bounds)
  #expect(underline.isVisible && underline.ignoresMouseEvents && !underline.isKeyWindow)
  #expect(abs(underline.frame.width - bounds.width) <= 1)
  #expect(fixtureFocused())
  session.cancel()
  underline.update(session.preview.flatMap(field.dictationWordBounds))
  #expect(!underline.isVisible)
  await session.receive(.final("late"), for: id)
  let retained = prefix + "นัดคุยที่ Google Meet 10:30"
  try #require(value(draft) == retained)

  try #require(fixtureFocused())
  let completed = try #require(session.begin(engine: .lomasub))
  await session.receive(.partial("น้ำเอ่อ"), for: completed)
  await session.receive(.final("น้ำเอ่อล้น 20 ซม."), for: completed)
  try #require(value(draft) == retained + "น้ำเอ่อล้น 20 ซม.")
  try #require(await session.undo())
  try #require(value(draft) == retained)

  try #require(fixtureFocused())
  let stale = try #require(session.begin(engine: .apple))
  await session.receive(.partial("ข้อความเดิม"), for: stale)
  try #require(value(draft) == retained + "ข้อความเดิม")
  try moveFocus.fileHandleForWriting.write(contentsOf: Data([1]))
  let other = try await waitForField("ข้อความอีกช่อง")
  await session.receive(.final("มาช้า"), for: stale)
  #expect(!session.isActive)
  #expect(value(other) == "ข้อความอีกช่อง")
  #expect(value(draft) == retained + "ข้อความเดิม")
}
