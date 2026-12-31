import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

/// Run Vision in the same process, with one Quick Actions window and model store.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_SCREENSHOT_NATIVE"] == "1"))
@MainActor func screenshotNativeRegionGoesThroughVisionAndTheLocalModel() async throws {
  try #require(
    CGPreflightScreenCaptureAccess(), "Screen Recording is required for this opt-in test")
  launchTestApp()
  let environment = ProcessInfo.processInfo.environment
  let models = LocalModelStore(
    directory: URL(fileURLWithPath: try #require(environment["TA_LOCAL_MODEL_DIRECTORY"])),
    helperURL: URL(fileURLWithPath: try #require(environment["TA_LOCAL_MODEL_HELPER"])))
  defer { models.cancelAll() }
  try #require(models.runtimeAvailable, "Build the local model helper first")
  // Swift Testing's main bundle is the runner. Use both helpers from the candidate app.
  let ocr = models.helperURL.deletingLastPathComponent().appendingPathComponent("PimOCR")
  try #require(FileManager.default.isExecutableFile(atPath: ocr.path), "Missing PimOCR helper")
  for pack in [LocalModel.chinda4] {
    try #require(models.state(of: pack) == .installed, "Missing \(pack.title)")
  }
  let suite = TestSettings.suite("screenshot-smoke")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  models.setMode(.recommended, defaults: defaults)
  let service = AIService(
    localModels: models, automaticTranslation: { true },
    selectedModel: { models.selectedID(for: $0, defaults: defaults) },
    fmAvailable: { false }, fallbackTranslate: { _, _ in throw CommandStatus.modelUnavailable })
  let field = TestField("unchanged")
  field.selectText("unchanged")
  field.onContextRead = { Issue.record("A screenshot must not inspect the selection") }
  let commands = CommandController(
    field: field,
    generateResponse: { command, text, settings in
      try await service.perform(command, text: text, options: settings.ai)
    })
  let report = "Please send the report tomorrow."
  let train = "The train leaves at 08:45."
  let fixtures = [
    [report], [train],
    [
      report,
      "",
      "The new version 6.3 can render the entire scene on your",
      "CPU cores.",
      "> Check 384 objects in the webgl2 preview.",
      "> Save the results to a local file.",
      "",
      "For more details, visit example.org",
    ],
  ]
  var submitted = 0
  var previewed = false
  let scan: @Sendable (CGImage) async throws -> QuickInput.Scan = { image in
    try await QuickInput.recognize(
      image: image, reflow: true, recovery: { try await OCRRecovery.read($0, helper: ocr) })
  }
  let model = QuickInputModel(models: models, scanScreenshot: scan) { command, text, options in
    guard command == .translation, submitted < fixtures.count else { return .failure(.failed) }
    let rows = fixtures[submitted]
    submitted += 1
    let matches =
      rows.count == 1
      ? text == rows[0]
      : text.hasPrefix(report) && text.contains("384") && text.contains("example.org")
    guard matches else {
      Issue.record("Unexpected OCR content in synthetic region \(submitted)")
      return .failure(.failed)
    }
    if rows.count > 1, let progress = AIRequestProgress.current {
      let resize = progress.onFirstPassage
      progress.onFirstPassage = {
        previewed = true
        resize?()
      }
    }
    return await commands.generateAI(command, source: text, settings: Settings(ai: options))
  }
  let panel = makeTestPanel()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let window = QuickActionsWindow(model: model, panel: panel, pasteboard: { board })
  defer { window.hide() }
  window.copyResult = { value in
    board.prepareForNewContents(with: .currentHostOnly)
    return board.setString(value, forType: .string)
  }
  func control(_ id: String) -> SettingsAX? {
    SettingsAX.application.windows.first { $0.id == "ai.quick.window" }?.find(id)
  }
  let capture = ScreenshotCapture()
  defer { capture.cancel() }

  // Two short requests can finish while the first request's model prepares.
  var firstTraceID: UUID?
  var preloads: [DiagnosticEvent] = []
  for (index, rows) in fixtures.enumerated() {
    let clipboardRevision = NSPasteboard.general.changeCount
    defer { #expect(NSPasteboard.general.changeCount == clipboardRevision) }
    let revision = board.changeCount
    var events: [DiagnosticEvent] = []
    let trace = CommandTrace(.screenshot, stage: .region, origin: .screenshot) {
      events.append($0)
      if $0.stage == .preload { preloads.append($0) }
    }
    if index == 0 { firstTraceID = trace.event.traceID }
    capture.canCapture = { !window.hasDraft }
    capture.onImage = { image, anchor in
      #expect(
        anchor.selection == NSRect(x: 140, y: 190, width: 580, height: rows.count > 1 ? 280 : 120))
      window.translateScreenshot(image, anchor: anchor)
    }
    try await dragAcrossFixture(rows, using: capture, trace: trace) {
      models.prepareScreenshot(trace: trace, defaults: defaults)
    }
    try #require(window.isVisible, "Capture \(index + 1) did not open Quick Actions")
    let host = try #require(panel.contentView)
    try await waitForQuickInput(timeout: .seconds(420)) {
      model.phase == .ready || model.error != nil
    }
    let read = try #require(
      events.first { $0.stage == .ocr }, "Missing OCR event for region \(index + 1)")
    if let failure = read.ocrFallback {
      print("Region", index + 1, "OCR fallback", failure.category.rawValue, failure.code)
    }
    #expect(read.status == "recognized")
    let translated = try #require(
      model.answer, "Region \(index + 1), \(model.phase): \(model.error ?? "missing answer")")
    #expect(submitted == index + 1 && model.image != nil)
    let ready = await AppleTranslator.fastPairInstalled(from: .english, to: .thai)
    let fast = rows.count == 1 && ready
    #expect(translated.modelName == (fast ? "Apple Translation" : LocalModel.chinda4.title))
    #expect(
      events.first { $0.stage == .result }?.model
        == (fast ? AppleTranslator.fastModel : LocalModel.chinda4.id))
    if rows.count > 1 {
      #expect(previewed)
      #expect(translated.text.contains("6.3") && translated.text.contains("384"))
      #expect(translated.text.contains("example.org") && translated.text.contains("webgl2"))
      #expect(events.count { $0.stage == .preview } == 1)
    }
    if rows[0] == train {
      #expect(translated.text.contains("รถไฟ") && translated.text.contains("08:45"))
    } else {
      #expect(translated.text.contains("รายงาน") && translated.text.contains("พรุ่งนี้"))
    }
    try TranslationRules.validateTranslation(
      source: model.text, output: translated.text, expected: .thai)
    try await waitForQuickInput { control("ai.quick.copy") != nil }
    #expect(window.isVisible && panel.contentView === host && control("ai.quick.edit") != nil)
    let result = try #require(viewWithID("ai.result.text", in: host) as? NSTextView)
    #expect(result.string == model.display?.content.string)
    #expect(board.changeCount == revision)
    let close = index == 0
    let button = try #require(control(close ? "ai.quick.close" : "ai.quick.copy"))
    try #require(button.pressInEventLoop() == .success)
    try await waitForQuickInput { !window.isVisible }
    #expect(events.allSatisfy { $0.traceID == trace.event.traceID })
    #expect(events.last { $0.stage != .preload }?.stage == (close ? .result : .copy))
    #expect(
      field.rangeReadCount == 0 && !field.replacementStarted && field.view.string == "unchanged")
    #expect(!window.hasDraft && model.image == nil && model.text.isEmpty && model.answer == nil)
    if close {
      #expect(board.changeCount == revision)
    } else {
      #expect(board.string(forType: .string) == translated.text)
    }
  }
  let first = try #require(preloads.first { $0.traceID == firstTraceID })
  #expect(first.status == "prepared" && first.model == LocalModel.chinda4.id)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_SCREENSHOT_NATIVE"] == "1"))
@MainActor func screenshotNativeRegionCopiesTextDirectlyAndRestoresTheMenuBar() async throws {
  try #require(CGPreflightScreenCaptureAccess())
  let app = launchTestApp()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let general = NSPasteboard.general.changeCount
  let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  defer { NSStatusBar.system.removeStatusItem(item) }
  let button = try #require(item.button)
  let copy = CaptureText(pasteboard: board)
  let capture = ScreenshotCapture()
  defer {
    capture.cancel()
    copy.cancel()
  }
  let restore = preserveDefaults(["appLanguage", "aiEnabled"])
  defer { restore() }
  Preferences.setLanguage(.english)
  Preferences.setAIEnabled(false)
  copy.canCopy = { true }
  copy.onChange = { [weak copy] in
    let icon = copy?.status.map(MenuBarIcon.captureText) ?? .field(.editable)
    icon.apply(to: button, dark: false)
  }
  capture.canCapture = { true }
  capture.onImage = { _, _ in Issue.record("Unexpected translation route") }
  capture.onTextImage = { copy.read($0, since: $1, trace: $2) }
  for rows in [
    ["Please send the report tomorrow.", "The train leaves at 08:45."], [""],
    ["กรุณาส่งไฟล์ฉบับแก้ไขภายในวันศุกร์"],
  ] {
    var events: [DiagnosticEvent] = []
    let trace = CommandTrace(.captureText, stage: .region, origin: .screenshot) {
      events.append($0)
    }
    let previous = board.changeCount
    let original = board.string(forType: .string)
    copy.cancel()
    try await dragAcrossFixture(
      rows, using: capture, trace: trace, destination: .clipboard(revision: previous))
    try await waitForQuickInput(timeout: .seconds(45)) { !copy.isReading }
    #expect(events.allSatisfy { $0.traceID == trace.event.traceID && $0.action == "captureText" })
    if rows == [""] {
      #expect(events.map(\.status) == ["selected", "captured", "noText"])
      #expect(board.changeCount == previous && board.string(forType: .string) == original)
      #expect(button.title == "No text found")
    } else {
      #expect(events.map(\.status) == ["selected", "captured", "recognized", "copied"])
      #expect(board.string(forType: .string) == rows.joined(separator: "\n"))
      #expect(button.title == "Copied")
    }
    #expect(button.imagePosition == .imageLeading)
    #expect(
      !app.windows.contains { $0.isVisible && $0.accessibilityIdentifier() == "ai.quick.window" })
    #expect(NSPasteboard.general.changeCount == general)
  }
  try await waitForQuickInput(timeout: .seconds(5)) { button.title.isEmpty }
  #expect(button.imagePosition == .imageOnly && button.accessibilityLabel() == "Pim")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_SCREENSHOT_NATIVE"] == "1"))
@MainActor func screenshotNativeRegionCopiesVisibleTextInsteadOfTheCoveredDocument() async throws {
  try #require(CGPreflightScreenCaptureAccess())
  launchTestApp()
  let visible = "Visible draft stays on top."
  let panel = NSPanel(
    contentRect: NSRect(x: 130, y: 180, width: 600, height: 140),
    styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
  panel.backgroundColor = .white
  panel.isOpaque = true
  panel.hidesOnDeactivate = false
  panel.level = .init(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
  let text = NSTextField(labelWithString: visible)
  text.font = .systemFont(ofSize: 22)
  text.textColor = .black
  text.frame = NSRect(x: 25, y: 50, width: 545, height: 32)
  panel.contentView?.addSubview(text)
  panel.orderFrontRegardless()
  defer { panel.orderOut(nil) }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let copy = CaptureText(pasteboard: board)
  let capture = ScreenshotCapture()
  defer {
    capture.cancel()
    copy.cancel()
  }
  copy.canCopy = { true }
  capture.canCapture = { panel.isVisible }
  capture.onTextImage = { copy.read($0, since: $1, trace: $2) }
  try await dragAcrossFixture(
    ["Underlying document."], using: capture, trace: CommandTrace(.captureText, stage: .region),
    destination: .clipboard(revision: board.changeCount))
  try await waitForQuickInput(timeout: .seconds(45)) { !copy.isReading }
  #expect(board.string(forType: .string) == visible)
  #expect(panel.isVisible && text.stringValue == visible)
}

@MainActor private func dragAcrossFixture(
  _ rows: [String], using capture: ScreenshotCapture, trace: CommandTrace,
  destination: ScreenshotCapture.Destination = .translation, didStart: () -> Void = {}
) async throws {
  let height = rows.count > 1 ? 300 : 140
  let main = try #require(NSScreen.screens.first)
  try #require(main.frame.width >= 760 && main.frame.height >= CGFloat(height + 260))
  let sample = Process()
  sample.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
  sample.arguments = [
    "-e",
    """
    import AppKit
    import QuartzCore
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let bounds = NSRect(x: 130, y: 180, width: 600, height: \(height))
    let panel = NSPanel(contentRect: bounds,
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    panel.backgroundColor = .white
    panel.isOpaque = true
    panel.hidesOnDeactivate = false
    panel.level = .popUpMenu
    for (index, line) in \(rows).enumerated() {
      let text = NSTextField(labelWithString: line)
      text.textColor = .black
      text.font = .systemFont(ofSize: 19)
      text.frame = NSRect(x: 22, y: \(height) - 58 - index * 30, width: 555, height: 30)
      panel.contentView?.addSubview(text)
    }
    panel.orderFrontRegardless()
    DispatchQueue.main.async {
      panel.display()
      CATransaction.flush()
      guard panel.isVisible, panel.frame == bounds, panel.screen == NSScreen.screens.first
      else { exit(1) }
      FileHandle.standardOutput.write(Data("ready".utf8))
    }
    Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { _ in exit(0) }
    app.run()
    """,
  ]
  let ready = Pipe()
  sample.standardOutput = ready
  try sample.run()
  defer { if sample.isRunning { sample.terminate() } }
  try #require(ready.fileHandleForReading.readData(ofLength: 5) == Data("ready".utf8))
  let allowed = capture.canCapture
  defer { capture.canCapture = allowed }
  capture.canCapture = { sample.isRunning && allowed() }
  capture.start(trace: trace, destination: destination)
  didStart()
  let identifier = destination.copiesText ? "captureText.overlay" : "ai.screenshot.overlay"
  let panel = try #require(
    NSApp.windows.first {
      $0.isVisible && $0.accessibilityIdentifier() == identifier && $0.screen == main
    })
  try #require(panel.frame == main.frame)
  for (type, point) in [
    (NSEvent.EventType.leftMouseDown, NSPoint(x: 720, y: height + 170)),
    (.leftMouseDragged, NSPoint(x: 144, y: 193)), (.leftMouseUp, NSPoint(x: 140, y: 190)),
  ] {
    let event = try #require(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    panel.sendEvent(event)
  }
  try await waitForQuickInput(timeout: .seconds(15)) { !capture.isActive }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_SCREENSHOT_NATIVE"] == "1"))
@MainActor func screenshotNativeRegionReturnsTheKeyboardWithoutReactivatingADraft() async throws {
  let app = launchTestApp()
  let model = QuickInputModel { _, _, _ in
    Issue.record("The draft must stay idle")
    return .failure(.failed)
  }
  let panel = makeTestPanel()
  let window = QuickActionsWindow(model: model, panel: panel)
  defer { window.hide() }
  window.show(preferred: .quickActions, selection: nil, anchor: nil)
  model.edit("An unsent draft")
  try await waitForQuickInput { panel.isKeyWindow }
  try await waitForQuickInput { panel.firstResponder is NSTextView }
  app.deactivate()
  try await waitForQuickInput { !app.isActive && !panel.isKeyWindow }
  let source = NSWorkspace.shared.frontmostApplication?.processIdentifier
  let capture = ScreenshotCapture()
  defer { capture.cancel() }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for _ in 0..<2 {
    capture.start(
      trace: CommandTrace(.captureText, stage: .region),
      destination: .clipboard(revision: board.changeCount))
    let selector = try #require(app.keyWindow)
    #expect(selector.accessibilityIdentifier() == "captureText.overlay")
    try await Task.sleep(for: .milliseconds(40))
    let info =
      CGWindowListCopyWindowInfo(
        .optionIncludingWindow, CGWindowID(selector.windowNumber)) as? [[String: Any]]
    let box = try #require(info?.first?[kCGWindowBounds as String] as? [String: Any])
    let frame = try #require(CGRect(dictionaryRepresentation: box as CFDictionary))
    #expect(frame.size == selector.screen?.frame.size)
    if #available(macOS 27, *) {
      try await waitForCaptureCrosshair {
        NSCursor.currentSystem?.hotSpot == NSCursor.crosshair.hotSpot
      }
      try await Task.sleep(for: .milliseconds(160))
      #expect(NSCursor.currentSystem?.hotSpot == NSCursor.crosshair.hotSpot)
    }
    capture.cancel()
    try await Task.sleep(for: .milliseconds(100))
    #expect(!app.isActive && !panel.isKeyWindow)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == source)
    #expect(window.hasDraft && model.text == "An unsent draft")
  }
}

// WindowServer can briefly report the crosshair before the first cursor update settles.
@MainActor private func waitForCaptureCrosshair(_ matches: () -> Bool) async throws {
  let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
  var previous = matches()
  var stable = false
  repeat {
    try await Task.sleep(for: .milliseconds(10))
    let current = matches()
    stable = previous && current
    previous = current
  } while !stable && ContinuousClock.now < deadline
  try #require(stable, "Expected the system crosshair in two consecutive samples")
}

@Test @MainActor func captureCrosshairWaitRequiresConsecutiveMatches() async throws {
  var samples = [true, false, true, true].makeIterator()
  try await waitForCaptureCrosshair { samples.next() == true }
  #expect(samples.next() == nil)
}
