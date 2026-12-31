import Foundation
import OSLog
import ScreenCaptureKit
import TypingAssistantCore
import Vision
import os

/// Only structured metadata crosses the logging boundary. Never pass an error description,
/// selection, prompt, helper output, window title or clipboard contents to the writer.
struct DiagnosticEvent: Codable, Sendable {
  var time = Date()
  var version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
  var build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
  var commit = Bundle.main.object(forInfoDictionaryKey: "TACommitHash") as? String
  var stage: Stage
  var action: String?
  var app: String?
  var method: String?
  var status: String?
  var milliseconds: Int?
  var source: String?
  var target: String?
  var model: String?
  var fallbackFromError: String?
  var helperExitCode: Int32?
  var accessibility: Bool?
  var eventTap: Bool?
  var traceID: UUID?
  var origin: Origin?
  var error: Failure?
  var ocrFallback: Failure?

  enum Stage: String, Codable {
    case lifecycle, command, selection, permission, region, capture, paste, ocr
    case language, model, preload, preview, generation, validation, result, replacement, copy,
      copyText
  }

  enum Origin: String, Codable {
    case selection, quickInput, pastedText, pastedImage, screenshot
  }

  // Error domains can be arbitrary strings. Keep only known categories and integer codes,
  // including an underlying recognition failure when Vision wraps it.
  struct Failure: Codable, Sendable, Equatable {
    enum Category: String, Codable {
      case vision, textRecognition, e5rt, coreML, screenCapture, cocoa, posix, other
    }
    let category: Category
    let code: Int

    init(_ error: Error) {
      var current = error as NSError
      var category = Category.other
      var code = current.code
      for _ in 0..<5 {
        let known: Category? =
          switch current.domain {
          case VNErrorDomain: .vision
          case "TextRecognition", "com.apple.TextRecognition", "TextRecognition.CRImageReaderError":
            .textRecognition
          case "E5RT", "E5RTErrorDomain", "com.apple.E5RT": .e5rt
          case "com.apple.CoreML": .coreML
          case SCStreamErrorDomain: .screenCapture
          case NSCocoaErrorDomain: .cocoa
          case NSPOSIXErrorDomain: .posix
          default: nil
          }
        if let known {
          category = known
          code = current.code
        }
        guard category != .e5rt, let cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        else { break }
        current = cause
      }
      self.category = category
      self.code = code
    }
  }

  func record(to log: DiagnosticLog = .shared) {
    log.enqueue(self)
  }

  private static let models = Set(
    (LocalModel.allModels + LocalModel.retired).map(\.id) + VoiceEngine.allCases.map(\.rawValue)
      + ["Apple Translation", AppleTranslator.fastModel, "Apple Foundation Models"])

  fileprivate struct Patterns {
    let version = /[0-9]+\.[0-9]+\.[0-9]+/
    let build = /[0-9]+/
    let commit = /[a-f0-9]{7,40}(-dirty\.[a-f0-9]{7})?/
    let app = /[A-Za-z0-9.-]{1,255}/
    let language = /[a-z]{2,3}|zh-Hans|zh-Hant/
  }

  // Decoding a daily file strips unknown keys, but its string values still need validation.
  fileprivate func sanitized(using patterns: Patterns) -> Self {
    var copy = self
    if let version, version.wholeMatch(of: patterns.version) == nil { copy.version = nil }
    if let build, build.wholeMatch(of: patterns.build) == nil { copy.build = nil }
    if let commit, commit.wholeMatch(of: patterns.commit) == nil { copy.commit = nil }
    if let app, app.wholeMatch(of: patterns.app) == nil { copy.app = nil }
    if let action, action != "auto", action != "voice", ShortcutAction(rawValue: action) == nil {
      copy.action = nil
    }
    if let method, ReplacementMethod(rawValue: method) == nil { copy.method = nil }
    if let status, status != "validated", CommandStatus(rawValue: status) == nil,
      CommandTrace.Outcome(rawValue: status) == nil, SuggestionOutcome(rawValue: status) == nil,
      VoiceSpeechError(rawValue: status) == nil
    {
      copy.status = nil
    }
    if let fallbackFromError, CommandStatus(rawValue: fallbackFromError) == nil {
      copy.fallbackFromError = nil
    }
    if let model, !Self.models.contains(model) { copy.model = nil }
    for key in [\Self.source, \Self.target] {
      if let code = self[keyPath: key], code.wholeMatch(of: patterns.language) == nil {
        copy[keyPath: key] = nil
      }
    }
    return copy
  }
}

@MainActor final class CommandTrace {
  @TaskLocal static var current: CommandTrace?
  typealias Recorder = @MainActor (DiagnosticEvent) -> Void
  private let record: Recorder
  private let start = ContinuousClock.now
  var event: DiagnosticEvent

  // These are diagnostic codes, never user-facing messages or QuickInput.Failure.rawValue.
  enum Outcome: String {
    case blocked, draftOpen, permissionDenied, permissionGranted, busy, noDisplay, invalidRegion
    case selected, prepared
    case captured, captureFailed, cancelled, editorOpened, chooserOpened
    case pasted, recognized, copied, copyFailed, unavailable, changed, tooLong, tooLarge, noText
    case unreadable, inserted, ready

    init(_ failure: QuickInput.Failure) {
      self =
        switch failure {
        case .unavailable: .unavailable
        case .changed: .changed
        case .tooLong: .tooLong
        case .tooLarge: .tooLarge
        case .noText: .noText
        case .unreadable: .unreadable
        case .busy: .busy
        case .copyFailed: .copyFailed
        }
    }
  }

  init(
    _ action: ShortcutAction? = nil, stage: DiagnosticEvent.Stage = .command,
    origin: DiagnosticEvent.Origin? = nil, app: String? = nil, record: @escaping Recorder = { _ in }
  ) {
    self.record = record
    event = DiagnosticEvent(
      stage: stage, action: action?.rawValue ?? "auto", app: app, traceID: UUID(), origin: origin)
  }

  static func line(app: String?, record: @escaping Recorder)
    -> @MainActor (SuggestionOutcome) -> Void
  {
    let trace = CommandTrace(.layout, app: app, record: record)
    trace.event.method = ReplacementMethod.clipboardFree.rawValue
    return { trace.write($0.rawValue) }
  }

  /// Time each operation independently. Do not carry a prior failure or model into a new stage.
  func next(_ stage: DiagnosticEvent.Stage, action: ShortcutAction? = nil) -> CommandTrace {
    let trace = CommandTrace(
      action, stage: stage, origin: event.origin, app: event.app, record: record)
    trace.event.traceID = event.traceID
    trace.event.action = action?.rawValue ?? event.action
    return trace
  }

  func ocrFallback(after error: Error) {
    guard event.ocrFallback == nil else { return }
    event.ocrFallback = .init(error)
  }

  func end(_ outcome: Outcome, error: Error? = nil) {
    if let error, !(error is QuickInput.Failure), !(error is CancellationError) {
      event.error = .init(error)
    }
    write(outcome.rawValue)
  }

  func finish(_ status: CommandStatus, method: ReplacementMethod? = nil) {
    switch status {
    case .resultReady: event.stage = .result
    case .translationMismatch: event.stage = .validation
    case .undeterminedLanguage, .alreadyInTargetLanguage: event.stage = .language
    default: break
    }
    if let method { event.method = method.rawValue }
    write(status.rawValue)
  }

  /// Milestones share the original start time so insertion latency includes model preparation.
  func milestone(_ stage: DiagnosticEvent.Stage, _ outcome: Outcome) {
    guard event.status == nil else { return }
    var entry = event
    entry.time = Date()
    entry.stage = stage
    entry.status = outcome.rawValue
    entry.milliseconds = elapsedMilliseconds
    record(entry)
  }

  func endVoice(_ error: VoiceSpeechError) {
    event.stage =
      error == .microphonePermission || error == .speechPermission ? .permission : .capture
    write(error.rawValue)
  }

  private var previewRecorded = false

  func firstTranslationPreview() {
    guard !previewRecorded, event.status == nil,
      event.action == ShortcutAction.translation.rawValue
    else { return }
    previewRecorded = true
    var preview = event
    preview.time = Date()
    preview.stage = .preview
    preview.milliseconds = elapsedMilliseconds
    preview.status = "validated"
    record(preview)
  }

  private var elapsedMilliseconds: Int {
    let elapsed = start.duration(to: .now).components
    return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
  }

  private func write(_ status: String) {
    // A cancellation can be followed by a late result from a non-cooperative system API.
    guard event.status == nil else { return }
    event.time = Date()
    event.milliseconds = elapsedMilliseconds
    event.status = status
    record(event)
  }
}

/// A draft may survive a failed paste or a cancelled request. Change its origin only after a
/// successful read. Idle time spent editing the draft is excluded from generation and copy.
@MainActor final class QuickInputDiagnostics {
  private let record: CommandTrace.Recorder
  private var draft: CommandTrace?
  private var pending: CommandTrace?
  private var translation: CommandTrace?

  init(record: @escaping CommandTrace.Recorder) {
    self.record = record
  }

  func cancel(reset: Bool = false) {
    pending?.end(.cancelled)
    pending = nil
    if reset {
      draft = nil
      translation = nil
    }
  }

  func paste(_ failure: QuickInput.Failure? = nil) {
    let trace = CommandTrace(
      .quickActions, stage: .paste, origin: failure == nil ? .pastedText : .quickInput,
      app: Preferences.ownBundle, record: record)
    if let failure {
      trace.end(.init(failure))
    } else {
      trace.end(.pasted)
      draft = trace
    }
  }

  func readImage(screenshot: Bool) -> CommandTrace {
    let trace =
      if screenshot, let capture = CommandTrace.current {
        capture.next(.ocr)
      } else {
        CommandTrace(
          screenshot ? .screenshot : .quickActions, stage: .ocr,
          origin: screenshot ? .screenshot : .pastedImage, app: Preferences.ownBundle,
          record: record)
      }
    pending = trace
    return trace
  }

  func didReadImage(error: Error? = nil) {
    if let error {
      let failure = error as? QuickInput.Failure ?? .unreadable
      pending?.end(error is CancellationError ? .cancelled : .init(failure), error: error)
    } else {
      pending?.end(.recognized)
      draft = pending
    }
    pending = nil
  }

  func generate(_ action: ShortcutAction, followingTranslation: Bool = false) -> CommandTrace {
    let trace: CommandTrace
    if followingTranslation, let draft {
      translation = draft
      trace = draft.next(.generation, action: .rewrite)
    } else if let draft, draft.event.stage == .ocr || draft.event.stage == .paste {
      trace = draft.next(.generation, action: action)
    } else {
      // Each deliberate retry starts a new request, even when using the same input.
      trace = CommandTrace(
        action, stage: .generation, origin: draft?.event.origin ?? .quickInput,
        app: draft?.event.app ?? Preferences.ownBundle, record: record)
    }
    trace.event.method = ReplacementMethod.clipboardFree.rawValue
    pending = trace
    draft = trace
    if !followingTranslation { translation = nil }
    return trace
  }

  func backToTranslation() {
    if let translation { draft = translation }
    translation = nil
  }

  func didGenerate(_ status: CommandStatus) {
    pending?.finish(status)
    pending = nil
  }

  func beginCopy(textOnly: Bool) -> CommandTrace? {
    draft?.next(textOnly ? .copyText : .copy)
  }
}

actor DiagnosticLog {
  static let shared = DiagnosticLog(
    directory: URL.libraryDirectory
      .appending(path: "Logs/Pim", directoryHint: .isDirectory),
    enabled: { Preferences.writesDiagnosticLog() })
  private let directory: URL
  private let dailyLimit: UInt64
  private nonisolated let enabled: @Sendable () -> Bool
  private nonisolated let pending = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
  private nonisolated let generation = OSAllocatedUnfairLock(initialState: 0)
  private var cleanedDay: String?
  // Regex is not Sendable. Compile once per log and reuse only on this actor.
  private lazy var patterns = DiagnosticEvent.Patterns()
  private let logger = Logger(subsystem: "dev.earthknow.TypingAssistant", category: "diagnostics")
  private let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }()

  init(
    directory: URL, dailyLimit: UInt64 = 1_048_576,
    enabled: @escaping @Sendable () -> Bool = { true }
  ) {
    self.directory = directory
    self.dailyLimit = dailyLimit
    self.enabled = enabled
  }

  /// Everything handed over so far has been written or dropped.
  func settle() async { await pending.withLock { $0 }?.value }

  func hasFiles() -> Bool { ((try? managedFiles()) ?? []).isEmpty == false }

  func removalFolder() throws -> ModelFileStamp.DirectoryID? {
    guard ModelFileStamp(directory) != nil else { return nil }
    guard let folder = ModelFileStamp.DirectoryID(directory) else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    guard hasFiles() else { return nil }
    guard ModelFileStamp.DirectoryID(directory) == folder else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    return folder
  }

  /// The confirmation belongs to this directory, even if the path is reused later.
  func removeAll(in offered: ModelFileStamp.DirectoryID? = nil) async throws {
    await settle()
    guard let folder = ModelFileStamp.DirectoryID(directory), offered == nil || offered == folder
    else { throw CocoaError(.fileWriteInvalidFileName) }
    for (file, _) in try managedFiles() {
      guard ModelFileStamp.DirectoryID(directory) == folder else {
        throw CocoaError(.fileWriteInvalidFileName)
      }
      try FileManager.default.removeItem(at: file)
    }
  }

  private func day(_ date: Date) -> String { String(date.ISO8601Format().prefix(10)) }

  private func retainedDays(_ now: Date) -> ClosedRange<String> {
    day(now.addingTimeInterval(-29 * 86400))...day(now)
  }

  private func managedDay(_ name: String) -> String? {
    guard name.wholeMatch(of: /events-[0-9]{4}-[0-9]{2}-[0-9]{2}\.jsonl/) != nil else { return nil }
    let date = String(name.dropFirst(7).prefix(10))
    guard let parsed = try? Date(date + "T00:00:00Z", strategy: .iso8601), day(parsed) == date
    else { return nil }
    return date
  }

  // Only manage our own daily files. Never follow links or include arbitrary files in exports.
  private func managedFiles() throws -> [(file: URL, day: String)] {
    try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
    ).compactMap { file in
      guard let day = managedDay(file.lastPathComponent) else { return nil }
      let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
      return (file, day)
    }
  }

  private func retained(_ now: Date) throws -> [URL] {
    let fm = FileManager.default
    try fm.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let days = retainedDays(now)
    var files: [URL] = []
    for (file, date) in try managedFiles() {
      if date < days.lowerBound {
        try fm.removeItem(at: file)
      } else if days.contains(date) {
        files.append(file)
      }
    }
    cleanedDay = days.upperBound
    return files.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// Old files still go after 30 days when the log is off, but the folder does not come back.
  func maintain() {
    guard enabled() || FileManager.default.fileExists(atPath: directory.path) else { return }
    do { _ = try retained(Date()) } catch { logger.error("Diagnostic cleanup failed") }
  }

  // Invalidate queued events even when logging is turned right back on.
  nonisolated func invalidatePendingEvents() {
    generation.withLock { $0 &+= 1 }
  }

  // Separate unstructured tasks can reach the actor out of order, even for one trace.
  nonisolated func enqueue(_ event: DiagnosticEvent) {
    let session = generation.withLock { $0 }
    guard enabled() else { return }
    pending.withLock { previous in
      previous = Task(priority: .utility) { [previous] in
        await previous?.value
        await record(event, session: session)
      }
    }
  }

  private func record(_ event: DiagnosticEvent, session: Int) {
    guard enabled(), generation.withLock({ $0 == session }) else { return }
    do { try append(event, now: Date()) } catch { logger.error("Diagnostic append failed") }
  }

  func append(_ event: DiagnosticEvent, now: Date) throws {
    let today = day(now)
    if cleanedDay != today { _ = try retained(now) }
    // A queued write may run after the UTC day of its event and export request.
    let eventDay = day(event.time)
    guard eventDay == today || retainedDays(now).contains(eventDay) else { return }
    let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW
    var parent = open(directory.path, flags)
    if parent < 0 && errno == ENOENT {
      _ = try retained(now)
      parent = open(directory.path, flags)
    }
    guard parent >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { close(parent) }
    let name = "events-\(eventDay).jsonl"
    var line = try encoder.encode(event.sanitized(using: patterns))
    line.append(10)
    let fd = openat(parent, name, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
      UInt64(info.st_size) < dailyLimit
    else { return }
    // A missing final newline must not make the next complete record unreadable.
    if info.st_size > 0 {
      var last: UInt8 = 0
      guard pread(fd, &last, 1, info.st_size - 1) == 1 else { throw CocoaError(.fileReadUnknown) }
      if last != 10 { line.insert(10, at: 0) }
    }
    guard UInt64(info.st_size) + UInt64(line.count) <= dailyLimit else { return }
    try handle.write(contentsOf: line)
  }

  func export(to destination: URL, now: Date = Date()) async throws {
    await settle()
    // When the log is off, looking for files must not create the folder again.
    guard enabled() || hasFiles() else { throw ExportError.empty }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let days = retainedDays(now)
    var output = Data()
    for file in try retained(now) {
      let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
      guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? handle.close() }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
        info.st_size > 0, UInt64(info.st_size) <= dailyLimit,
        let data = try handle.read(upToCount: Int(info.st_size))
      else { continue }
      for line in data.split(separator: 10) {
        guard let event = try? decoder.decode(DiagnosticEvent.self, from: Data(line)),
          days.contains(day(event.time))
        else { continue }
        output.append(try encoder.encode(event.sanitized(using: patterns)))
        output.append(10)
      }
    }
    guard !output.isEmpty else { throw ExportError.empty }
    if managedDay(destination.lastPathComponent.lowercased()) != nil {
      var logs = stat()
      var parent = stat()
      guard stat(directory.path, &logs) == 0,
        stat(destination.deletingLastPathComponent().path, &parent) == 0,
        parent.st_dev != logs.st_dev || parent.st_ino != logs.st_ino
      else { throw CocoaError(.fileWriteInvalidFileName) }
    }
    try output.write(to: destination, options: .atomic)
  }

  enum ExportError: Error { case empty }
}
