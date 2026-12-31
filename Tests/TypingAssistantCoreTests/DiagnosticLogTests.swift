import AppKit
import Testing
import os

@testable import TypingAssistant
@testable import TypingAssistantCore

private func diagnosticRaster() throws -> CGImage {
  let context = try #require(
    CGContext(
      data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  return try #require(context.makeImage())
}

private func recognitionError() -> NSError {
  NSError(
    domain: "TextRecognition.CRImageReaderError", code: 1,
    userInfo: [
      NSLocalizedDescriptionKey: "private-error-description",
      NSUnderlyingErrorKey: NSError(
        domain: "E5RT", code: 13, userInfo: [NSFilePathErrorKey: "/private-image-path"]),
    ])
}

@Test @MainActor func diagnosticsKeepOCRRecoveryAndFailureCodesWithoutPrivateInput() async throws {
  var events: [DiagnosticEvent] = []
  let image = try diagnosticRaster()
  let input = QuickInputModel(
    scan: { _ in
      try await QuickInput.recognize(
        image: image, reflow: false, primary: { _ in throw recognitionError() },
        recovery: { _ in
          throw NSError(
            domain: "private-domain", code: 31,
            userInfo: [
              NSLocalizedDescriptionKey: "private-output", NSFilePathErrorKey: "/private-path",
            ])
        })
    },
    scanScreenshot: { raster in
      try await QuickInput.recognize(
        image: raster, reflow: true, primary: { _ in throw recognitionError() },
        recovery: { _ in [("private-ocr-text", .zero)] })
    },
    diagnose: { events.append($0) },
    generate: { _, _, _ in .success(("private-answer", "private-display-name")) })

  input.paste(.image(Data("private-image-bytes".utf8)))
  try await waitForQuickInput { input.phase == .editing }
  #expect(input.error == QuickInput.Failure.unreadable.rawValue)
  try #require(events.count == 1)
  #expect(events[0].stage == .ocr && events[0].status == "unreadable")
  #expect(events[0].origin == .pastedImage && events[0].action == "quickActions")
  #expect(events[0].error?.category == .other && events[0].error?.code == 31)
  #expect(events[0].ocrFallback?.category == .e5rt && events[0].ocrFallback?.code == 13)

  let capture = CommandTrace(.screenshot, stage: .capture, origin: .screenshot, app: "test.app") {
    events.append($0)
  }
  capture.end(.captured)
  CommandTrace.$current.withValue(capture) { input.translateScreenshot(image) }
  try await waitForQuickInput { input.phase == .ready }
  input.diagnostics.beginCopy(textOnly: false)?.end(.copied)
  input.reset()
  try #require(events.count == 5)
  #expect(events[1...].map(\.stage) == [.capture, .ocr, .result, .copy])
  #expect(events[1...].map(\.status) == ["captured", "recognized", "resultReady", "copied"])
  #expect(events[2].ocrFallback == events[0].ocrFallback && events[2].error == nil)
  #expect(events[3].ocrFallback == nil && events[3].action == "translation")
  #expect(events[0].traceID != events[1].traceID)
  #expect(
    events[1...].allSatisfy { $0.traceID == capture.event.traceID && $0.origin == .screenshot })
  #expect(events.allSatisfy { ($0.milliseconds ?? -1) >= 0 && $0.traceID != nil })

  input.paste(.text("private-clipboard-text"))
  input.diagnostics.paste(.changed)
  input.reset()
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let log = DiagnosticLog(directory: directory)
  let now = Date()
  for event in events { try await log.append(event, now: now) }
  let destination = directory.appendingPathComponent("export.jsonl")
  try await log.export(to: destination, now: now)
  let raw = directory.appendingPathComponent("events-\(now.ISO8601Format().prefix(10)).jsonl")
  let output = try String(contentsOf: destination, encoding: .utf8)
  #expect(try Data(contentsOf: raw) == Data(output.utf8))
  #expect(!output.contains("private-") && !output.contains("The clipboard changed"))
  #expect(
    !output.contains("Couldn’t read") && !output.contains("TextRecognition.CRImageReaderError"))
  let allowed: Set<String> = [
    "time", "version", "build", "commit", "traceID", "origin", "app", "method", "status",
    "stage", "action", "milliseconds", "error", "ocrFallback",
  ]
  let lines = output.split(separator: "\n")
  #expect(lines.count == events.count)
  for line in lines {
    let fields = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    #expect(Set(fields.keys).isSubset(of: allowed))
    for key in ["error", "ocrFallback"] where fields[key] != nil {
      let failure = try #require(fields[key] as? [String: Any])
      #expect(Set(failure.keys) == ["category", "code"])
    }
  }
}

@Test @MainActor func diagnosticsSeparatePasteFailuresValidationAndRetries() async throws {
  var events: [DiagnosticEvent] = []
  var attempt = 0
  let input = QuickInputModel(
    scan: { _ in throw QuickInput.Failure.noText }, diagnose: { events.append($0) },
    generate: { _, _, _ in
      attempt += 1
      return attempt == 1 ? .failure(.translationMismatch) : .success(("answer", nil))
    })
  input.edit("draft")
  input.edit("edited draft")
  #expect(events.isEmpty)
  input.paste(.text("explicit paste"))
  input.paste(.image(Data()))
  try await waitForQuickInput { input.phase == .editing }
  #expect(attempt == 0)
  input.run(.translation)
  try await waitForQuickInput { input.phase == .failed }
  input.run(.translation)
  try await waitForQuickInput { input.phase == .ready }
  try #require(events.count == 4)
  #expect(events.map(\.stage) == [.paste, .ocr, .validation, .result])
  #expect(events.map(\.status) == ["pasted", "noText", "translationMismatch", "resultReady"])
  #expect(events[1].origin == .pastedImage && events[1].error == nil)
  #expect(events[2].origin == .pastedText && events[2].traceID == events[0].traceID)
  #expect(events[3].origin == .pastedText && events[3].traceID != events[2].traceID)
}

@Test @MainActor func diagnosticsEndCancelledOCRAndGenerationExactlyOnce() async throws {
  var events: [DiagnosticEvent] = []
  var reply: CheckedContinuation<Void, Never>?
  let input = QuickInputModel(
    scan: { _ in throw QuickInput.Failure.unreadable }, diagnose: { events.append($0) },
    generate: { _, text, _ in
      if text == "draft" { await withCheckedContinuation { reply = $0 } }
      return .success(("answer", nil))
    })
  input.paste(.image(Data()))
  input.reset()
  input.edit("draft")
  input.run(.rewrite)
  try await waitForQuickInput { reply != nil }
  input.reset()
  reply?.resume()
  input.edit("next draft")
  input.run(.translation)
  try await waitForQuickInput { input.phase == .ready }
  #expect(events.map(\.stage) == [.ocr, .generation, .result])
  #expect(events.map(\.status) == ["cancelled", "cancelled", "resultReady"])
  #expect(events.map(\.origin) == [.pastedImage, .quickInput, .quickInput])
}

@Test @MainActor func diagnosticsSeparateSelectionOutcomesFromUsageCounts() async throws {
  let field = TestField("private-selection")
  let clipboard = CompatibilityHarness()
  var events: [DiagnosticEvent] = []
  var usage: [CommandStatus] = []
  var reply: CheckedContinuation<String, Never>?
  let session = CommandSession(
    commands: CommandController(field: field) { command, _, _ in
      if command == .translation { return await withCheckedContinuation { reply = $0 } }
      return "private-revision"
    },
    compatibility: clipboard.controller(),
    target: { _ in .init(method: .clipboardFree, bundle: "test.app") },
    resultMode: { _ in .suggestFirst }, copyResult: { _ in false }, emit: { _ in },
    diagnose: { events.append($0) }, count: { _, _, status in usage.append(status) })
  defer { session.invalidate() }

  await session.handle(.quickActions, settings: .init()).value
  field.selectText("private-selection")
  let work = session.handle(.translation, settings: .init())
  try await waitForQuickInput { reply != nil }
  session.dismissAIResult()
  reply?.resume(returning: "late response")
  await work.value
  await session.handle(.rewrite, settings: .init()).value
  session.copyAIResult()
  await session.replaceAIResult()
  try #require(events.count == 5)
  #expect(events.map(\.stage) == [.selection, .generation, .result, .copy, .replacement])
  #expect(
    events.map(\.status) == ["editorOpened", "cancelled", "resultReady", "copyFailed", "replaced"])
  #expect(events[2...].allSatisfy { $0.traceID == events[2].traceID && $0.origin == .selection })
  #expect(usage == [.resultReady, .replaced])
  #expect(field.view.string == "private-revision")
}

@Test @MainActor func diagnosticsPreserveProviderCodeBeforeCommandStatusConversion() async throws {
  let field = TestField("")
  let service = AIService(
    fmAvailable: { true },
    fmRewrite: { _, _, _ in
      throw NSError(
        domain: "private-provider", code: 44, userInfo: [NSFilePathErrorKey: "/private"])
    })
  let commands = CommandController(
    field: field,
    generateResponse: { command, text, settings in
      try await service.perform(command, text: text, options: settings.ai)
    })
  var events: [DiagnosticEvent] = []
  let input = QuickInputModel(
    diagnose: { events.append($0) },
    generate: { command, text, options in
      await commands.generateAI(command, source: text, settings: Settings(ai: options))
    })
  input.edit("Please rewrite this private message.")
  input.run(.rewrite)
  try await waitForQuickInput { input.phase == .failed }
  try #require(events.count == 1)
  #expect(events[0].stage == .generation && events[0].status == "failed")
  #expect(events[0].error?.category == .other && events[0].error?.code == 44)
  let encoded = try JSONEncoder().encode(events)
  #expect(!String(decoding: encoded, as: UTF8.self).contains("private"))
}

@Test @MainActor func diagnosticLogExportsMetadataWithoutAIContent() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let log = DiagnosticLog(directory: directory)
  let trace = CommandTrace(.translation, origin: .selection, app: "test.app")
  let service = AIService(
    fmAvailable: { true },
    fmTranslate: { _, _ in
      throw CommandStatus.modelFailed
    }, fallbackTranslate: { _, _ in "secret-output" })
  let source = "This is a private message that should never appear in any diagnostic file."
  _ = try await CommandTrace.$current.withValue(trace) {
    try await service.response(.translation, text: source)
  }
  trace.finish(.resultReady, method: .keyboard)
  let event = trace.event
  #expect(event.model == "Apple Translation")
  #expect(event.fallbackFromError == "modelFailed")
  #expect(event.source == "en" && event.target == "th")
  let now = Date()
  try await log.append(event, now: now)
  let destination = directory.appendingPathComponent("export.jsonl")
  try await log.export(to: destination, now: now)
  let output = try String(contentsOf: destination, encoding: .utf8)
  #expect(output.contains("test.app") && output.contains("resultReady"))
  #expect(!output.contains("private message") && !output.contains("secret-output"))
  let files = try FileManager.default.contentsOfDirectory(
    at: directory, includingPropertiesForKeys: nil)
  let raw = try #require(files.first { $0.lastPathComponent.hasPrefix("events-") })
  #expect(try Data(contentsOf: raw) == Data(output.utf8))
}

@Test func diagnosticLogBoundsDailyFilesAndExportsOnlyRetainedEvents() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: folder) }
  let log = DiagnosticLog(directory: folder, dailyLimit: 512)
  let now = Date()
  let destination = folder.appendingPathComponent("other.jsonl")
  try await #require(throws: DiagnosticLog.ExportError.self) {
    try await log.export(to: destination, now: now)
  }
  try Data("unrelated".utf8).write(to: destination)
  for age in [30, 29, 0] {
    let date = now.addingTimeInterval(Double(-age * 86400))
    for _ in 0..<10 {
      try await log.append(
        DiagnosticEvent(time: date, stage: .command, app: "age-\(age)"), now: date)
    }
  }
  let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
  #expect(files.count == 3)
  for file in files { #expect(try Data(contentsOf: file).count <= 512) }
  let export = folder.appendingPathComponent("diagnostics.jsonl")
  try await log.export(to: export, now: now)
  let output = try String(contentsOf: export, encoding: .utf8)
  #expect(output.contains("age-29") && output.contains("age-0"))
  #expect(!output.contains("age-30") && !output.contains("unrelated"))
  #expect(try String(contentsOf: destination, encoding: .utf8) == "unrelated")
}

@Test @MainActor func diagnosticLogKeepsHelperExitCodeWithoutReadingStderr() async throws {
  let script = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: script) }
  try Data("cat >/dev/null\necho private-error >&2\nexit 17\n".utf8).write(to: script)
  let trace = CommandTrace()
  do {
    _ = try await CommandTrace.$current.withValue(trace) {
      try await LocalModelRunner.process(
        .rewrite, text: "Please rewrite this message.", model: script,
        helper: URL(fileURLWithPath: "/bin/sh"))
    }
    Issue.record("Expected the helper to fail")
  } catch {
    #expect(error as? CommandStatus == .modelFailed)
    #expect(trace.event.helperExitCode == 17)
  }
}

@Test @MainActor func screenshotDiagnosticsSeparatePermissionAndAbortedRegion() {
  var events: [DiagnosticEvent] = []
  let denied = CommandTrace(.screenshot, stage: .permission, origin: .screenshot) {
    events.append($0)
  }
  denied.end(.permissionDenied)
  let granted = CommandTrace(.screenshot, stage: .permission, origin: .screenshot) {
    events.append($0)
  }
  granted.end(.permissionGranted)
  let region = granted.next(.region)
  region.end(.cancelled)
  region.end(.selected)
  #expect(events.map(\.status) == ["permissionDenied", "permissionGranted", "cancelled"])
  #expect(events.map(\.stage) == [.permission, .permission, .region])
  #expect(events[0].traceID != events[1].traceID && events[1].traceID == events[2].traceID)
}

@Test func diagnosticLogFiltersPrivateMetadataOnWriteAndExport() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: folder) }
  let log = DiagnosticLog(directory: folder)
  let now = Date()
  let event = DiagnosticEvent(
    time: now, version: "private-version", build: "private-build", commit: "private-commit",
    stage: .generation, action: "private-action", app: "/private/application",
    method: "private-method", status: "private error", source: "private-source",
    target: "private-target", model: "private-model", fallbackFromError: "private-failure",
    traceID: UUID())
  try await log.append(event, now: now)
  let file = folder.appendingPathComponent("events-\(now.ISO8601Format().prefix(10)).jsonl")
  let raw = try String(contentsOf: file, encoding: .utf8)
  #expect(!raw.contains("private"))
  let encoder = JSONEncoder()
  encoder.dateEncodingStrategy = .iso8601
  try encoder.encode(event).write(to: file)
  let valid = DiagnosticEvent(
    time: now, version: "0.13.0", build: "14", commit: "bed0123-dirty.4567abc",
    stage: .result, action: "translation", app: "test.app", method: "clipboardFree",
    status: "resultReady", source: "zh-Hant", target: "th", model: LocalModel.chinda4.id,
    fallbackFromError: "modelFailed")
  try await log.append(valid, now: now)
  let destination = folder.appendingPathComponent("export.jsonl")
  try await log.export(to: destination, now: now)
  let exported = try String(contentsOf: destination, encoding: .utf8)
  #expect(!exported.contains("private"))
  let id = try #require(event.traceID)
  #expect(exported.contains(id.uuidString))
  encoder.outputFormatting = [.sortedKeys]
  let expected = try encoder.encode(valid)
  #expect(exported.contains(String(decoding: expected, as: UTF8.self)))
}

@Test func diagnosticLogRevalidatesWholeFieldsOnConsecutiveEvents() async throws {
  let folder = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: folder) }
  let log = DiagnosticLog(directory: folder)
  let now = try Date("2026-03-01T00:00:00Z", strategy: .iso8601)
  let valid = DiagnosticEvent(
    time: now, version: "1.2.3", build: "12", commit: String(repeating: "a", count: 40),
    stage: .command, app: String(repeating: "b", count: 255), source: "th", target: "zh-Hans")
  let invalid = DiagnosticEvent(
    time: now, version: "1.2.3\n", build: "１２", commit: String(repeating: "a", count: 41),
    stage: .command, app: String(repeating: "b", count: 256), source: "th\u{200B}",
    target: "zh-Hansx")
  let stripped = DiagnosticEvent(time: now, version: nil, build: nil, commit: nil, stage: .command)
  let encoder = JSONEncoder()
  encoder.dateEncodingStrategy = .iso8601
  encoder.outputFormatting = [.sortedKeys]
  func lines(_ events: [DiagnosticEvent]) throws -> Data {
    try events.reduce(into: Data()) { data, event in
      data.append(try encoder.encode(event))
      data.append(10)
    }
  }
  let file = folder.appendingPathComponent("events-2026-03-01.jsonl")
  let events = [valid, invalid, valid]
  let expected = try lines([valid, stripped, valid])
  for event in events { try await log.append(event, now: now) }
  #expect(try Data(contentsOf: file) == expected)
  try lines(events).write(to: file)
  let destination = folder.appendingPathComponent("export.jsonl")
  try await log.export(to: destination, now: now)
  #expect(try Data(contentsOf: destination) == expected)
}

@Test func diagnosticLogExportsOnlyOwnedFilesAndRetainedUTCDates() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: folder) }
  let log = DiagnosticLog(directory: folder)
  let now = try Date("2026-03-01T00:00:00Z", strategy: .iso8601)
  let destination = folder.appendingPathComponent("export.jsonl")
  try await log.append(.init(time: now, stage: .command, app: "today"), now: now)
  let source = folder.appendingPathComponent("other.jsonl")
  let line = #"{"time":"2026-02-28T00:00:00Z","stage":"command","app":"other"}"#
  try Data(line.utf8).write(to: source)
  try fm.linkItem(at: source, to: folder.appendingPathComponent("events-2026-02-28.jsonl"))
  try fm.createSymbolicLink(
    at: folder.appendingPathComponent("events-2026-02-27.jsonl"), withDestinationURL: source)
  try Data(line.utf8).write(to: folder.appendingPathComponent("events-2026-02-30.jsonl"))
  let invalidDate = folder.appendingPathComponent("events-2025-02-29.jsonl")
  try Data(line.utf8).write(to: invalidDate)
  var oversized = Data((line + "\n").utf8)
  oversized.append(Data(repeating: 32, count: 1_048_576))
  try oversized.write(to: folder.appendingPathComponent("events-2026-02-26.jsonl"))
  let mixed = """
    broken
    {"time":"2026-01-30T23:59:59Z","stage":"command","app":"old"}
    {"time":"2026-01-31T00:00:00Z","stage":"command","app":"first"}
    {"time":"2026-03-02T00:00:00Z","stage":"command","app":"future"}
    """
  try Data(mixed.utf8).write(to: folder.appendingPathComponent("events-2026-01-31.jsonl"))
  try await log.export(to: destination, now: now)
  let output = try String(contentsOf: destination, encoding: .utf8)
  #expect(output.split(separator: "\n").count == 2)
  #expect(output.contains("first") && output.contains("today"))
  #expect(!output.contains("other"))
  #expect(!output.contains("old") && !output.contains("future"))
  #expect(try String(contentsOf: source, encoding: .utf8) == line)
  #expect(fm.fileExists(atPath: invalidDate.path))
}

@Test func diagnosticLogDoesNotManageASymlinkedDirectory() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: folder) }
  let target = folder.appendingPathComponent("unrelated")
  try fm.createDirectory(at: target, withIntermediateDirectories: true)
  let link = folder.appendingPathComponent("logs")
  try fm.createSymbolicLink(at: link, withDestinationURL: target)
  let unrelated = target.appendingPathComponent("events-2020-01-01.jsonl")
  try Data("unrelated".utf8).write(to: unrelated)
  let log = DiagnosticLog(directory: link)
  let now = Date()
  await #expect(throws: (any Error).self) {
    try await log.append(.init(time: now, stage: .command), now: now)
  }
  #expect(try fm.contentsOfDirectory(atPath: target.path) == [unrelated.lastPathComponent])
}

@Test func diagnosticLogCapsConcurrentWritesAndRecoversAfterExportFailure() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: folder) }
  let log = DiagnosticLog(directory: folder)
  let now = try Date("2026-03-01T23:59:59Z", strategy: .iso8601)
  let event = DiagnosticEvent(time: now, stage: .generation, status: "failed")
  try await withThrowingTaskGroup(of: Void.self) { group in
    for _ in 0..<16 {
      group.addTask {
        for _ in 0..<1024 { try await log.append(event, now: now) }
      }
    }
    try await group.waitForAll()
  }
  let file = folder.appendingPathComponent("events-2026-03-01.jsonl")
  let bytes = try Data(contentsOf: file)
  let size = try #require(bytes.firstIndex(of: 10)) + 1
  #expect(bytes.count == 1_048_576 / size * size)
  let midnight = now.addingTimeInterval(1)
  try await log.append(.init(time: midnight, stage: .command), now: midnight)
  let next = folder.appendingPathComponent("events-2026-03-02.jsonl")
  let destination = folder.appendingPathComponent("export.jsonl")
  await #expect(throws: (any Error).self) {
    try await log.export(to: folder, now: midnight)
  }
  try await log.export(to: destination, now: midnight)
  let expected = try bytes + Data(contentsOf: next)
  #expect(try Data(contentsOf: destination) == expected)
}

@Test func diagnosticLogPreservesSubmissionOrderOnImmediateExport() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: folder) }
  let log = DiagnosticLog(directory: folder)
  let id = UUID()
  for index in 0..<256 {
    let event = DiagnosticEvent(
      stage: .generation, status: "cancelled", milliseconds: index, traceID: id)
    event.record(to: log)
  }
  let destination = folder.appendingPathComponent("export.jsonl")
  try await log.export(to: destination)
  let data = try Data(contentsOf: destination)
  let decoder = JSONDecoder()
  decoder.dateDecodingStrategy = .iso8601
  let sequence = try data.split(separator: 10).compactMap {
    try decoder.decode(DiagnosticEvent.self, from: Data($0)).milliseconds
  }
  #expect(sequence == Array(0..<256))
}

@Test func diagnosticLogRejectsManagedExportDestinations() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  let folder = root.appendingPathComponent("logs")
  let log = DiagnosticLog(directory: folder)
  let now = try Date("2026-03-01T00:00:00Z", strategy: .iso8601)
  let yesterday = now.addingTimeInterval(-1)
  try await log.append(.init(time: yesterday, stage: .command), now: yesterday)
  try await log.append(.init(time: now, stage: .result), now: now)
  let today = folder.appendingPathComponent("events-2026-03-01.jsonl")
  let original = try Data(contentsOf: today)
  let expected =
    try Data(contentsOf: folder.appendingPathComponent("events-2026-02-28.jsonl"))
    + original
  let alias = root.appendingPathComponent("alias")
  try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
  let unused = alias.appendingPathComponent("events-2026-01-31.jsonl")
  for destination in [unused, today, folder.appendingPathComponent("EVENTS-2026-03-01.JSONL")] {
    await #expect(throws: CocoaError.self) {
      try await log.export(to: destination, now: now)
    }
  }
  #expect(!fm.fileExists(atPath: unused.path))
  #expect(try Data(contentsOf: today) == original)
  for destination in [
    folder.appendingPathComponent("export.jsonl"),
    root.appendingPathComponent(today.lastPathComponent),
  ] {
    try await log.export(to: destination, now: now)
    #expect(try Data(contentsOf: destination) == expected)
  }
}

@Test func diagnosticLogKeepsDelayedWritesAcrossUTCMidnight() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: folder) }
  let log = DiagnosticLog(directory: folder)
  let midnight = try Date("2026-03-02T00:00:00Z", strategy: .iso8601)
  let event = DiagnosticEvent(time: midnight.addingTimeInterval(-0.02), stage: .result)
  let requested = midnight.addingTimeInterval(-0.01)
  let written = midnight.addingTimeInterval(0.01)
  let destination = folder.appendingPathComponent("export.jsonl")
  // The queued append runs after midnight, before the waiting export reads the files.
  try await log.append(event, now: written)
  try await log.export(to: destination, now: requested)
  let bytes = try Data(contentsOf: destination)
  #expect(try bytes == Data(contentsOf: folder.appendingPathComponent("events-2026-03-01.jsonl")))
  try await log.append(.init(time: written, stage: .command), now: written)
  try await log.export(to: destination, now: written)
  let nextDay = try Data(contentsOf: folder.appendingPathComponent("events-2026-03-02.jsonl"))
  #expect(try Data(contentsOf: destination) == bytes + nextDay)

  let expired = midnight.addingTimeInterval(-30 * 86400)
  try await log.append(.init(time: expired, stage: .command), now: written)
  #expect(!fm.fileExists(atPath: folder.appendingPathComponent("events-2026-01-31.jsonl").path))
  #expect(try Data(contentsOf: folder.appendingPathComponent("events-2026-03-02.jsonl")) == nextDay)
}

@Test func diagnosticLogRecoversAfterDirectoryMove() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  let folder = root.appendingPathComponent("logs")
  let log = DiagnosticLog(directory: folder)
  let now = try Date("2026-03-01T00:00:00Z", strategy: .iso8601)
  try await log.append(.init(time: now, stage: .command), now: now)
  let archived = root.appendingPathComponent("archive")
  try fm.moveItem(at: folder, to: archived)
  let name = "events-2026-03-01.jsonl"
  let original = try Data(contentsOf: archived.appendingPathComponent(name))
  try await log.append(.init(time: now, stage: .result), now: now)
  let output = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
  #expect(output.contains("result") && output.split(separator: "\n").count == 1)
  #expect(try Data(contentsOf: archived.appendingPathComponent(name)) == original)
}

@Test func diagnosticLogRefusesRedirectedWritesAfterDirectoryMove() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  let folder = root.appendingPathComponent("logs")
  let log = DiagnosticLog(directory: folder)
  let now = try Date("2026-03-01T00:00:00Z", strategy: .iso8601)
  try await log.append(.init(time: now, stage: .command), now: now)
  let archived = root.appendingPathComponent("archive")
  try fm.moveItem(at: folder, to: archived)
  try fm.createSymbolicLink(at: folder, withDestinationURL: archived)
  let original = archived.appendingPathComponent("events-2026-03-01.jsonl")
  let bytes = try Data(contentsOf: original)
  await #expect(throws: CocoaError.self) {
    try await log.append(.init(time: now, stage: .result), now: now)
  }
  #expect(try Data(contentsOf: original) == bytes)
}

@Test func aLogThatIsOffWritesNothingFromThatMoment() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: folder) }
  let enabled = OSAllocatedUnfairLock(initialState: true)
  let log = DiagnosticLog(directory: folder, enabled: { enabled.withLock { $0 } })
  func record(_ app: String) { DiagnosticEvent(stage: .command, app: app).record(to: log) }
  func contents() throws -> String {
    try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      .map { try String(contentsOf: $0, encoding: .utf8) }.joined()
  }

  record("test.before")
  await log.settle()
  let atSwitch = try contents()
  enabled.withLock { $0 = false }
  for _ in 0..<20 { record("test.off") }
  await log.settle()
  await log.maintain()
  #expect(atSwitch.contains("test.before"))
  #expect(try contents() == atSwitch)

  // Nothing comes back, not even the empty folder, and the export says so.
  try await log.removeAll()
  try fm.removeItem(at: folder)
  record("test.off")
  await log.settle()
  await log.maintain()
  let export = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  await #expect(throws: DiagnosticLog.ExportError.empty) { try await log.export(to: export) }
  #expect(!fm.fileExists(atPath: folder.path))

  enabled.withLock { $0 = true }
  record("test.again")
  await log.settle()
  #expect(try contents().contains("test.again"))
}

@Test func anEventThatStillWaitsWhenTheLogIsTurnedOffIsDropped() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  // On when the event is handed over, off when its turn comes.
  let questions = OSAllocatedUnfairLock(initialState: 0)
  let log = DiagnosticLog(
    directory: folder,
    enabled: {
      questions.withLock {
        $0 += 1
        return $0 == 1
      }
    })
  DiagnosticEvent(stage: .command, app: "test.waiting").record(to: log)
  await log.settle()
  #expect(questions.withLock { $0 } == 2)
  #expect(!FileManager.default.fileExists(atPath: folder.path))
}

@Test func removingTheLogLeavesOtherFilesAlone() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let outside = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer {
    try? fm.removeItem(at: folder)
    try? fm.removeItem(at: outside)
  }
  let log = DiagnosticLog(directory: folder)
  #expect(await !log.hasFiles())
  #expect(!fm.fileExists(atPath: folder.path))
  let now = Date()
  for age in [1, 0] {
    let date = now.addingTimeInterval(Double(-age * 86400))
    try await log.append(DiagnosticEvent(time: date, stage: .command, app: "test.app"), now: now)
  }
  // Older than Pim keeps, but still Pim's own file.
  try Data("old".utf8).write(to: folder.appendingPathComponent("events-2020-01-01.jsonl"))
  try Data("mine".utf8).write(to: folder.appendingPathComponent("notes.txt"))
  try Data("outside".utf8).write(to: outside)
  try fm.createSymbolicLink(
    at: folder.appendingPathComponent("events-2020-01-02.jsonl"), withDestinationURL: outside)
  #expect(await log.hasFiles())
  try await log.removeAll()
  #expect(await !log.hasFiles())
  let left = try fm.contentsOfDirectory(atPath: folder.path).sorted()
  #expect(left == ["events-2020-01-02.jsonl", "notes.txt"])
  #expect(try String(contentsOf: outside, encoding: .utf8) == "outside")
}

@Test @MainActor func theLogSwitchAsksBeforeItDeletesFiles() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let suite = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer {
    try? fm.removeItem(at: folder)
    defaults.removePersistentDomain(forName: suite)
  }
  let log = DiagnosticLog(
    directory: folder,
    enabled: { Preferences.writesDiagnosticLog(defaults: UserDefaults(suiteName: suite)!) })
  func files() -> Int { (try? fm.contentsOfDirectory(atPath: folder.path).count) ?? 0 }
  func setting() -> DiagnosticLogSetting { DiagnosticLogSetting(log: log, defaults: defaults) }

  // On until the person says otherwise, and nothing to offer without files.
  #expect(setting().enabled)
  let empty = setting()
  await empty.set(false)
  #expect(!empty.enabled && !empty.offersRemoval)
  await empty.set(true)
  DiagnosticEvent(stage: .command, app: "test.app").record(to: log)
  await log.settle()
  #expect(files() == 1)

  let kept = setting()
  await kept.set(false)
  #expect(kept.offersRemoval && files() == 1)
  kept.keepFiles()
  #expect(!kept.offersRemoval && files() == 1)
  #expect(!setting().enabled)

  let removed = setting()
  await removed.set(true)
  #expect(!removed.offersRemoval)
  await removed.set(false)
  await removed.removeFiles()
  #expect(!removed.offersRemoval && !removed.failed && files() == 0)
  DiagnosticEvent(stage: .command, app: "test.app").record(to: log)
  await log.settle()
  #expect(files() == 0)
}

@Test(arguments: [false, true]) @MainActor
func switchingOffWaitsForTheCurrentLogWriteAndDropsWaitingEvents(reopen: Bool) async throws {
  let folder = try makeTemporaryDirectory()
  let suite = TestSettings.suite("Log")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer {
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: folder)
  }
  let reads = OSAllocatedUnfairLock(initialState: 0)
  let resume = DispatchSemaphore(value: 0)
  defer { resume.signal() }
  let log = DiagnosticLog(
    directory: folder,
    enabled: {
      let allowed = Preferences.writesDiagnosticLog(defaults: UserDefaults(suiteName: suite)!)
      let index = reads.withLock {
        $0 += 1
        return $0
      }
      if index == 2 { #expect(resume.wait(timeout: .now() + 5) == .success) }
      return allowed
    })
  let setting = DiagnosticLogSetting(log: log, defaults: defaults)
  DiagnosticEvent(stage: .command, app: "test.active").record(to: log)
  try await waitForQuickInput { reads.withLock { $0 } == 2 }
  DiagnosticEvent(stage: .command, app: "test.queued").record(to: log)
  let off = Task { await setting.set(false) }
  try await waitForQuickInput { !Preferences.writesDiagnosticLog(defaults: defaults) }
  #expect(setting.enabled)
  if reopen { await setting.set(true) }
  resume.signal()
  await off.value
  #expect(setting.enabled == reopen)
  await setting.set(true)
  await log.settle()
  let files = try FileManager.default.contentsOfDirectory(
    at: folder, includingPropertiesForKeys: nil)
  let contents = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
  #expect(!contents.contains("test.queued"))
}

@Test(arguments: [false, true]) @MainActor
func deletingTheLogRefusesAChangedFolder(link: Bool) async throws {
  let fm = FileManager.default
  let root = try makeTemporaryDirectory()
  let suite = TestSettings.suite("Log")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer {
    defaults.removePersistentDomain(forName: suite)
    try? fm.removeItem(at: root)
  }
  let folder = root.appending(path: "Pim")
  let old = root.appending(path: "old")
  let archive = root.appending(path: "archive")
  let name = "events-2026-12-01.jsonl"
  for dir in [folder, archive] {
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: dir.appending(path: name))
  }
  let setting = DiagnosticLogSetting(log: DiagnosticLog(directory: folder), defaults: defaults)
  await setting.set(false)
  try #require(setting.offersRemoval)
  try fm.moveItem(at: folder, to: old)
  if link {
    try fm.createSymbolicLink(at: folder, withDestinationURL: archive)
  } else {
    try fm.moveItem(at: archive, to: folder)
  }
  await setting.removeFiles()
  #expect(setting.failed && setting.offersRemoval)
  for dir in [old, folder] {
    #expect(fm.fileExists(atPath: dir.appending(path: name).path))
  }
}

@Test @MainActor func retryingLogDeletionClearsTheFailureAfterTheFolderReturns() async throws {
  let fm = FileManager.default
  let root = try makeTemporaryDirectory()
  let suite = TestSettings.suite("Log")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer {
    defaults.removePersistentDomain(forName: suite)
    try? fm.removeItem(at: root)
  }
  let folder = root.appending(path: "Pim")
  let moved = root.appending(path: "moved")
  let name = "events-2026-12-01.jsonl"
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  try Data("event".utf8).write(to: folder.appending(path: name))
  try Data("keep".utf8).write(to: folder.appending(path: "notes.txt"))
  let setting = DiagnosticLogSetting(log: DiagnosticLog(directory: folder), defaults: defaults)
  await setting.set(false)
  try #require(setting.offersRemoval)

  try fm.moveItem(at: folder, to: moved)
  await setting.removeFiles()
  #expect(setting.failed && setting.offersRemoval)
  #expect(fm.fileExists(atPath: moved.appending(path: name).path))

  try fm.moveItem(at: moved, to: folder)
  await setting.removeFiles()
  #expect(!setting.failed && !setting.offersRemoval && !setting.enabled)
  #expect(try fm.contentsOfDirectory(atPath: folder.path) == ["notes.txt"])
}

@Test(arguments: [false, true]) @MainActor
func aLinkedLogFolderReportsWhyTheFilesStay(parent: Bool) async throws {
  let fm = FileManager.default
  let root = try makeTemporaryDirectory()
  defer { try? fm.removeItem(at: root) }
  let suite = TestSettings.suite("Log")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let real = root.appending(path: "archive/Pim")
  try fm.createDirectory(at: real, withIntermediateDirectories: true)
  let file = real.appending(path: "events-2026-12-24.jsonl")
  try Data("keep".utf8).write(to: file)
  let link = root.appending(path: "linked")
  try fm.createSymbolicLink(
    at: link, withDestinationURL: parent ? real.deletingLastPathComponent() : real)
  let folder = parent ? link.appending(path: "Pim") : link
  let setting = DiagnosticLogSetting(log: DiagnosticLog(directory: folder), defaults: defaults)
  await setting.set(false)
  #expect(!setting.enabled && !setting.offersRemoval && setting.failed)
  await setting.removeFiles()
  #expect(try Data(contentsOf: file) == Data("keep".utf8))
  await setting.set(true)
  #expect(!setting.failed)
}
