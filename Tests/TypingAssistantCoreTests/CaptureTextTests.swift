import AppKit
import Testing

@testable import TypingAssistant

private func captureFixture() throws -> CGImage {
  let context = try #require(
    CGContext(
      data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  return try #require(context.makeImage())
}

@Test @MainActor func captureTextCopiesOnlySourceAndTracesTheWrite() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let generalRevision = NSPasteboard.general.changeCount
  board.clearContents()
  board.setString("previous", forType: .string)
  let image = try captureFixture()
  let first = "Please keep every visible line break"
  let second = "even in the middle of this sentence."
  let last = "ทดสอบ API v3.2"
  let capture = CaptureText(pasteboard: board) { image in
    try await QuickInput.readText(
      image: image, reflow: false,
      primary: { _ in
        [
          (first, CGRect(x: 0, y: 0.8, width: 0.8, height: 0.1)),
          (second, CGRect(x: 0, y: 0.7, width: 0.8, height: 0.1)),
          (last, CGRect(x: 0, y: 0.6, width: 0.4, height: 0.1)),
        ]
      })
  }
  capture.canCopy = { true }
  var events: [DiagnosticEvent] = []
  let trace = CommandTrace(.captureText, stage: .capture, origin: .screenshot) { events.append($0) }
  trace.end(.captured)
  capture.read(image, since: board.changeCount, trace: trace)
  #expect(capture.status == .reading)
  try await waitForQuickInput { capture.status == .copied }
  #expect(board.string(forType: .string) == [first, second, last].joined(separator: "\n"))
  #expect(board.pasteboardItems?.count == 1)
  #expect(board.pasteboardItems?.first?.types == [.string])
  #expect(NSPasteboard.general.changeCount == generalRevision)
  #expect(events.map(\.stage) == [.capture, .ocr, .copyText])
  #expect(events.map(\.status) == ["captured", "recognized", "copied"])
  #expect(events.allSatisfy { $0.action == "captureText" && $0.traceID == trace.event.traceID })
  #expect(events.allSatisfy { $0.origin == .screenshot && $0.model == nil })
  let log = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
  for value in [first, second, last, "previous"] {
    #expect(!log.contains(value))
  }
  try await waitForQuickInput(timeout: .seconds(5)) { capture.status == nil }
  #expect(events.count == 3)
}

@Test @MainActor func captureTextLeavesTheClipboardAloneWhenRecognitionFails() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let image = try captureFixture()
  board.clearContents()
  let previous = Data([0, 1, 2, 3])
  board.setData(previous, forType: .png)
  let revision = board.changeCount
  for failure in [QuickInput.Failure.noText, .unreadable] {
    var events: [DiagnosticEvent] = []
    let trace = CommandTrace(.captureText, stage: .capture, origin: .screenshot) {
      events.append($0)
    }
    let capture = CaptureText(pasteboard: board) { image in
      try await QuickInput.readText(
        image: image, reflow: false,
        primary: { _ in
          if failure == .unreadable {
            throw NSError(domain: "Never log private OCR details", code: 55)
          }
          return [(" \t\n", .zero)]
        },
        recovery: { _ in throw QuickInput.Failure.unreadable })
    }
    capture.canCopy = { true }
    capture.read(image, since: revision, trace: trace)
    try await waitForQuickInput { !capture.isReading }
    #expect(capture.status == (failure == .noText ? .noText : .readFailed))
    #expect(events.map(\.stage) == [.ocr])
    #expect(events.first?.status == (failure == .noText ? "noText" : "unreadable"))
    #expect(events.first?.ocrFallback?.code == (failure == .noText ? nil : 55))
    let encoded = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
    #expect(!encoded.contains("private OCR details"))
    #expect(board.changeCount == revision)
    #expect(board.data(forType: .png) == previous)
    capture.cancel()
  }
}

@Test @MainActor func captureTextRechecksPermissionAndPreservesNewerOrBusyClipboard() async throws {
  let image = try captureFixture()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for outcome in ["blocked", "busy", "changed"] {
    var events: [DiagnosticEvent] = []
    let trace = CommandTrace(.captureText) { events.append($0) }
    let capture = CaptureText(pasteboard: board) { _ in "uncommitted text" }
    var permitted = true
    var busy = false
    capture.canCopy = { permitted }
    capture.clipboardBusy = { busy }
    board.clearContents()
    board.setString("before", forType: .string)
    capture.read(image, since: board.changeCount, trace: trace)
    permitted = outcome != "blocked"
    busy = outcome == "busy"
    if outcome == "changed" {
      board.clearContents()
      board.setString("newer", forType: .string)
    }
    let revision = board.changeCount
    try await waitForQuickInput { !capture.isReading }
    #expect(events.map(\.status) == ["recognized", outcome])
    #expect(board.changeCount == revision)
    #expect(board.string(forType: .string) == (outcome == "changed" ? "newer" : "before"))
    #expect(capture.status != .copied)
    capture.cancel()
  }
}

private actor HeldRecognition {
  private var continuation: CheckedContinuation<String, Never>?
  var started: Bool { continuation != nil }

  func read() async -> String {
    await withCheckedContinuation { continuation = $0 }
  }

  func finish() {
    continuation?.resume(returning: "stale text")
    continuation = nil
  }
}

@Test @MainActor func captureTextDropsCancelledOCRAndRestartsImmediately() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  board.setString("before", forType: .string)
  let original = board.changeCount
  let first = try captureFixture()
  let second = try captureFixture()
  let held = HeldRecognition()
  var events: [DiagnosticEvent] = []
  let record: CommandTrace.Recorder = { events.append($0) }
  let capture = CaptureText(pasteboard: board) { image in
    image === first ? await held.read() : "fresh text"
  }
  capture.canCopy = { true }
  let abandoned = CommandTrace(.captureText, record: record)
  capture.read(first, since: original, trace: abandoned)
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while !(await held.started), .now < deadline { await Task.yield() }
  try #require(await held.started)
  capture.cancel()
  #expect(board.changeCount == original)
  #expect(capture.status == nil)
  let next = CommandTrace(.captureText, record: record)
  capture.read(second, since: original, trace: next)
  try await waitForQuickInput { capture.status == .copied }
  let copied = board.changeCount
  await held.finish()
  await Task.yield()
  #expect(board.changeCount == copied && board.string(forType: .string) == "fresh text")
  #expect(events.map(\.status) == ["cancelled", "recognized", "copied"])
  #expect(
    events.map(\.traceID) == [abandoned.event.traceID, next.event.traceID, next.event.traceID])
  #expect(capture.status == .copied)
  capture.cancel()
}

@Test @MainActor func captureTextAllowsLongSourceWithoutTheTranslationLimit() async throws {
  let image = try captureFixture()
  let source = String(repeating: "สวัสดี 123\n", count: 2_000)
  let read = try await QuickInput.readText(
    image: image, reflow: false, primary: { _ in [(source, .zero)] })
  #expect(read == source)
  await #expect(throws: QuickInput.Failure.tooLong) {
    try await QuickInput.recognize(
      image: image, reflow: false, primary: { _ in [(source, .zero)] })
  }
}

@Test @MainActor func captureTextPanConsumesOnlySelectionSpaceAndItsRelease() throws {
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true))
  event.flags = []
  #expect(monitor.handle(.keyDown, event) != nil)
  #expect(monitor.handle(.keyUp, event) != nil)
  monitor.selectingScreenText = true
  #expect(monitor.handle(.keyDown, event) == nil)
  #expect(monitor.panningScreenText)
  monitor.selectingScreenText = false
  #expect(!monitor.panningScreenText)
  #expect(monitor.handle(.keyUp, event) == nil)
  #expect(monitor.handle(.keyDown, event) != nil)
}

@Test @MainActor func escapeBeforeClipboardCommitNeverDismissesAnExistingDraft() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  board.setString("untouched", forType: .string)
  let revision = board.changeCount
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  monitor.quickMode = .editor
  monitor.dismissesAIOnEscape = true
  monitor.onDismissAI = { Issue.record("An old Escape reached the draft") }
  let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
  escape.flags = []
  var events: [DiagnosticEvent] = []
  let trace = CommandTrace(.captureText) { events.append($0) }
  let capture = CaptureText(pasteboard: board) { _ in "late" }
  capture.onChange = { [weak capture] in
    monitor.trackScreenCapture(capture?.activeID, copiesText: true)
  }
  capture.canCopy = {
    #expect(monitor.screenCaptureID == trace.event.traceID)
    #expect(monitor.handle(.keyDown, escape) == nil)
    #expect(monitor.handle(.keyUp, escape) == nil)
    return true
  }
  capture.allowsCommit = monitor.allowsScreenCopy
  capture.read(try captureFixture(), since: revision, trace: trace)
  try await waitForQuickInput { !capture.isReading }
  #expect(capture.status == nil)
  #expect(board.changeCount == revision && board.string(forType: .string) == "untouched")
  #expect(monitor.quickMode == .editor)
  #expect(events.map(\.status) == ["recognized", "cancelled"])
}

@Test @MainActor func captureTextReportsARefusedWriteWithoutReportingSuccess() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  board.setString("untouched", forType: .string)
  let revision = board.changeCount
  var events: [DiagnosticEvent] = []
  let trace = CommandTrace(.captureText) { events.append($0) }
  let capture = CaptureText(
    pasteboard: board, recognize: { _ in "source" },
    publish: { _, item in
      #expect(item.types == [.string])
      #expect(item.string(forType: .string) == "source")
      return false
    })
  capture.canCopy = { true }
  capture.read(try captureFixture(), since: revision, trace: trace)
  try await waitForQuickInput { capture.status == .copyFailed }
  #expect(events.map(\.status) == ["recognized", "copyFailed"])
  #expect(board.changeCount == revision && board.string(forType: .string) == "untouched")
  capture.cancel()
}

@Test @MainActor func captureTextEscapeWorksWhileTheNonactivatingSelectorIsKey() async throws {
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { true })
  let id = UUID()
  monitor.trackScreenCapture(id, copiesText: true)
  monitor.selectingScreenText = true
  monitor.dismissesAIOnEscape = true
  var cancellations = 0
  monitor.onDismissAI = { cancellations += 1 }
  let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
  escape.flags = []
  #expect(monitor.handle(.keyDown, escape) == nil)
  #expect(!monitor.allowsScreenCopy(id))
  monitor.selectingScreenText = false
  #expect(monitor.handle(.keyUp, escape) == nil)
  await withCheckedContinuation { continuation in
    DispatchQueue.main.async { continuation.resume() }
  }
  #expect(cancellations == 1)
  monitor.trackScreenCapture(nil, copiesText: true)
  #expect(monitor.handle(.keyDown, escape) != nil)
}

@Test(arguments: [ShortcutAction.captureText, .screenshot]) @MainActor
func captureTextRejectedBeforeSelectionDoesNotDismissADraftOnFastEscape(
  action: ShortcutAction
) async throws {
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  turnOn(.ai, .captureText)
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  monitor.quickMode = .editor
  monitor.onDismissAI = {
    Issue.record("Fast Escape dismissed a draft instead of a rejected capture")
  }
  let shortcut = try #require(
    CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(action.defaultShortcut.key), keyDown: true))
  shortcut.flags = [.maskControl, .maskAlternate, .maskCommand]
  let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
  escape.flags = []
  #expect(monitor.handle(.keyDown, shortcut) == nil)
  #expect(monitor.handle(.keyDown, escape) == nil)
  await withCheckedContinuation { continuation in
    DispatchQueue.main.async { continuation.resume() }
  }
  #expect(monitor.quickMode == .editor)
}

@Test @MainActor func captureTextDoesNotRecordTypingAndAllowsEscapeWithDragModifiers() async throws
{
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  monitor.trackScreenCapture(UUID(), copiesText: true)
  monitor.selectingScreenText = true
  monitor.dismissesAIOnEscape = true
  monitor.onTyping = { _, _, _ in Issue.record("The selector recorded typing") }
  let letter = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  letter.flags = []
  _ = monitor.handle(.keyDown, letter)
  #expect(monitor.pendingTypingUnits == 0)
  var count = 0
  monitor.onDismissAI = { count += 1 }
  for modifiers: CGEventFlags in [.maskAlternate, .maskShift, [.maskAlternate, .maskShift]] {
    let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
    escape.flags = modifiers
    #expect(monitor.handle(.keyDown, escape) == nil)
    #expect(monitor.handle(.keyUp, escape) == nil)
  }
  await withCheckedContinuation { continuation in
    DispatchQueue.main.async { continuation.resume() }
  }
  #expect(count == 3)
}

@Test(arguments: [ShortcutAction.captureText, .screenshot, .quickActions, .translation, .rewrite])
@MainActor func captureTextFastEscapeTargetsTheRestartInsteadOfTheOldRead(
  action: ShortcutAction
) async throws {
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  turnOn(.ai, .captureText)
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  let old = UUID()
  monitor.trackScreenCapture(old, copiesText: true)
  monitor.dismissesAIOnEscape = true
  var cancellations: [UUID?] = []
  monitor.onActionAtPoint = { [weak monitor] action, _, id in
    monitor?.trackScreenCapture(id, copiesText: action == .captureText)
  }
  monitor.onDismissAI = { [weak monitor] in cancellations.append(monitor?.screenCaptureID) }
  let shortcut = try #require(
    CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(action.defaultShortcut.key), keyDown: true))
  shortcut.flags = [.maskControl, .maskAlternate, .maskCommand]
  let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
  escape.flags = []
  #expect(monitor.handle(.keyDown, shortcut) == nil)
  #expect(!monitor.allowsScreenCopy(old))
  #expect(monitor.handle(.keyDown, escape) == nil)
  await withCheckedContinuation { continuation in
    DispatchQueue.main.async { continuation.resume() }
  }
  #expect(cancellations == [monitor.screenCaptureID])
  #expect(monitor.screenCaptureID != old)
  if action.isScreenCapture { #expect(monitor.screenCaptureID != nil) }
}

@Test @MainActor func usageCountsCaptureTextOnlyAtTheTerminalOutcome() async throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let image = try captureFixture()
  var events: [DiagnosticEvent] = []
  for outcome in ["cancelled", "copied", "copyFailed", "noText", "changed", "busy", "blocked"] {
    let trace = CommandTrace(.captureText, origin: .screenshot, app: "test.editor") {
      events.append($0)
      UsageCount.recordScreenOutcome($0, defaults: defaults)
    }
    let capture = CaptureText(
      pasteboard: board,
      recognize: { _ in
        if outcome == "cancelled" { throw CancellationError() }
        if outcome == "noText" { throw QuickInput.Failure.noText }
        return "private source"
      },
      publish: { board, item in
        guard outcome == "copied" else { return false }
        board.clearContents()
        return board.writeObjects([item])
      })
    capture.canCopy = { outcome != "blocked" }
    capture.clipboardBusy = { outcome == "busy" }
    let raster = trace.next(.capture)
    raster.end(.captured)
    let revision = board.changeCount
    if outcome == "changed" { board.clearContents() }
    capture.read(image, since: revision, trace: raster)
    try await waitForQuickInput { !capture.isReading }
    #expect(events.last?.status == outcome)
    if outcome == "cancelled" { #expect(UsageCount.summary(defaults: defaults).since == nil) }
    if outcome == "noText" {
      let result = UsageCount.summary(defaults: defaults)
      #expect(result.commands == [.other: 3])
      #expect(result.apps == ["test.editor": 3])
      #expect(result.failures == 2)
    }
    capture.cancel()
  }
  let result = UsageCount.summary(defaults: try #require(UserDefaults(suiteName: name)))
  #expect(result.commands == [.other: 6])
  #expect(result.apps == ["test.editor": 6])
  #expect(result.failures == 5)
  #expect(
    defaults.dictionary(forKey: UsageCount.countsKey) as? [String: Int] == [
      "captureText|standard|test.editor|resultReady": 1,
      "captureText|standard|test.editor|failed": 5,
    ])
}

@Test @MainActor func usageCountsScreenshotOCRFailureAndRecoveryOnce() async throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let image = try captureFixture()
  var events: [DiagnosticEvent] = []
  for outcome in ["cancelled", "unreadable", "resultReady"] {
    let trace = CommandTrace(.screenshot, origin: .screenshot, app: "test.editor") {
      events.append($0)
      UsageCount.recordScreenOutcome($0, defaults: defaults)
    }
    let model = QuickInputModel(
      scanScreenshot: { image in
        try await QuickInput.recognize(
          image: image, reflow: true,
          primary: { _ in
            if outcome == "cancelled" { throw CancellationError() }
            throw QuickInput.Failure.unreadable
          },
          recovery: { _ in
            guard outcome == "resultReady" else { throw QuickInput.Failure.unreadable }
            return [("private text", .zero)]
          })
      },
      count: { action, status in
        UsageCount.record(
          action: action, method: .clipboardFree, bundle: Preferences.ownBundle, status: status,
          defaults: defaults)
      },
      generate: { _, _, _ in .success(("private answer", "Local")) })
    let raster = trace.next(.capture)
    raster.end(.captured)
    CommandTrace.$current.withValue(raster) { model.translateScreenshot(image) }
    try await waitForQuickInput { model.phase == .ready || model.error != nil }
    #expect(events.last?.status == outcome)
    if outcome == "cancelled" { #expect(UsageCount.summary(defaults: defaults).since == nil) }
    model.diagnostics.beginCopy(textOnly: true)?.end(.copied)
  }
  let result = UsageCount.summary(defaults: try #require(UserDefaults(suiteName: name)))
  #expect(result.commands == [.translation: 2])
  #expect(result.apps == [Preferences.ownBundle: 2])
  #expect(result.failures == 1)
}

@Test @MainActor func usageCountsCaptureTextAndTranslationFailuresBeforeOCR() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  var events: [DiagnosticEvent] = []
  for action in [ShortcutAction.captureText, .screenshot] {
    for outcome in [
      CommandTrace.Outcome.cancelled, .permissionDenied, .captureFailed, .changed,
    ] {
      let trace = CommandTrace(action, origin: .screenshot, app: "test.editor") {
        events.append($0)
        UsageCount.recordScreenOutcome($0, defaults: defaults)
      }
      trace.event.stage = .permission
      if outcome == .permissionDenied {
        trace.end(.permissionDenied)
        continue
      }
      trace.end(.permissionGranted)
      let region = trace.next(.region)
      region.end(.selected)
      let capture = region.next(.capture)
      capture.end(outcome)
      capture.end(.captureFailed)
    }
  }
  #expect(events.filter { $0.status == "captureFailed" }.count == 2)
  let result = UsageCount.summary(defaults: defaults)
  #expect(result.commands == [.other: 3, .translation: 3])
  #expect(result.apps == ["test.editor": 3, Preferences.ownBundle: 3])
  #expect(result.failures == 6)
}
