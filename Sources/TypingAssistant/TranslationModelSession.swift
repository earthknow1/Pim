import Darwin
import Foundation
import Observation
import TypingAssistantCore

/// A verified request owns the helper through all its passages and literal repairs.
/// Retain only the process and pipes between requests, never a prompt or a reply.
@MainActor @Observable final class TranslationModelSession {
  enum Status { case unloaded, preparing, translating, ready }
  private(set) var status = Status.unloaded
  private let keepAlive: Duration
  private let startupTimeout: Duration
  private var child: Helper?
  private var expiry: Task<Void, Never>?
  private var pressure: DispatchSourceMemoryPressure?
  private var changes: DispatchSourceFileSystemObject?
  private var releaseAfterRequest = false
  private var active = false
  private var interrupted = false
  private var awaitingReply = false

  init(keepAlive: Duration = .seconds(300), startupTimeout: Duration = .seconds(120)) {
    self.keepAlive = keepAlive
    self.startupTimeout = startupTimeout
  }

  func withRequest(_ perform: @MainActor () async throws -> String) async throws -> String {
    guard !active else { throw CommandStatus.modelUnavailable }
    try Task.checkCancellation()
    active = true
    interrupted = false
    expiry?.cancel()
    expiry = nil
    if child?.process.isRunning == false {
      changes?.cancel()
      changes = nil
      child = nil
      status = .unloaded
    }
    defer {
      active = false
      if releaseAfterRequest || Task.isCancelled {
        releaseWhenIdle()
      } else if child != nil {
        status = .ready
        // A detached timer cannot retain task-local progress containing a preview.
        expiry = Task.detached { [weak self, keepAlive] in
          do { try await Task.sleep(for: keepAlive) } catch { return }
          await self?.expire()
        }
      }
    }
    let result = try await perform()
    try Task.checkCancellation()
    guard !interrupted else { throw CommandStatus.modelFailed }
    return result
  }

  private func expire() {
    if !Task.isCancelled, !active { releaseWhenIdle() }
  }

  func releaseWhenIdle() {
    releaseAfterRequest = active
    guard !active else { return }
    expiry?.cancel()
    expiry = nil
    pressure?.cancel()
    pressure = nil
    changes?.cancel()
    changes = nil
    child = nil
    status = .unloaded
  }

  func cancel() {
    interrupted = active
    child?.abort()
    child = nil
    status = .unloaded
    releaseWhenIdle()
  }

  func translate(_ text: String, pair: TranslationPair, model: URL, helper: URL) async throws
    -> String
  {
    let direction: String
    switch pair.route {
    case .thaiToEnglish: direction = "th-en"
    case .englishToThai: direction = "en-th"
    default: throw TranslationFailure.unsupported
    }

    return try await generate(
      Request(direction: direction, text: text), model: model, helper: helper)
  }

  func rewrite(_ text: String, operation: String, style: String?, model: URL, helper: URL)
    async throws -> String
  {
    return try await generate(
      Request(direction: operation, text: text, style: style), model: model, helper: helper)
  }

  private func generate(_ request: Request, model: URL, helper: URL) async throws -> String {
    let reply = try await exchange(request, model: model, helper: helper)
    switch reply.status {
    case .ok:
      if let output = reply.text, Command.acceptsReplacement(output) { return output }
    case .tooLong: throw CommandStatus.modelInputTooLong
    case .mismatch: throw CommandStatus.translationMismatch
    case .failed, .ready: break
    }
    cancel()
    throw CommandStatus.modelFailed
  }

  /// A control frame waits for the weights, without tokenizing or retaining user input.
  func prepare(model: URL, helper: URL) async throws {
    _ = try await withRequest {
      if child == nil {
        let reply = try await exchange(
          Request(direction: "prepare", text: ""), model: model, helper: helper)
        guard reply.status == .ready else {
          cancel()
          throw CommandStatus.modelFailed
        }
      }
      return ""
    }
  }

  private func watchFile(_ model: URL, for helper: Helper) throws {
    let fd = open(model.path, O_EVTONLY | O_NOFOLLOW)
    guard fd >= 0 else { throw CommandStatus.modelUnavailable }
    let events = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.delete, .rename, .write, .revoke], queue: .main)
    events.setEventHandler { [weak self, weak helper] in
      MainActor.assumeIsolated {
        guard let self, let helper, self.child === helper else { return }
        self.cancel()
      }
    }
    events.setCancelHandler { close(fd) }
    events.activate()
    changes = events
  }

  private func exchange(_ request: Request, model: URL, helper: URL) async throws -> Reply {
    try Task.checkCancellation()
    guard active, !interrupted, !awaitingReply else { throw CommandStatus.modelUnavailable }
    awaitingReply = true
    defer { awaitingReply = false }
    let timeout: Duration
    if child == nil {
      let next = try Helper(model: model, executable: helper)
      try watchFile(model, for: next)
      child = next
      status = .preparing
      timeout = startupTimeout
      if pressure == nil {
        let events = DispatchSource.makeMemoryPressureSource(
          eventMask: [.warning, .critical], queue: .main)
        events.setEventHandler { [weak self] in
          MainActor.assumeIsolated { self?.releaseWhenIdle() }
        }
        events.activate()
        pressure = events
      }
    } else {
      status = .translating
      timeout = .seconds(60)
    }
    guard let child, child.model == model, child.process.executableURL == helper else {
      throw CommandStatus.modelUnavailable
    }

    let watchdog = Task { [weak self] in
      try await Task.sleep(for: timeout)
      try Task.checkCancellation()
      self?.cancel()
    }
    defer { watchdog.cancel() }
    let reply: Reply
    do {
      reply = try await withTaskCancellationHandler {
        try await Task.detached(priority: .userInitiated) {
          try child.exchange(request)
        }.value
      } onCancel: {
        child.abort()
      }
      try Task.checkCancellation()
      guard self.child === child, reply.id == request.id,
        (reply.status == .ok) == (reply.text != nil)
      else { throw CommandStatus.modelFailed }
    } catch {
      cancel()
      try Task.checkCancellation()
      throw CommandStatus.modelFailed
    }
    return reply
  }

  private struct Request: Encodable, Sendable {
    let id = UUID().uuidString
    let direction: String
    let text: String
    var style: String? = nil
  }

  private struct Reply: Decodable, Sendable {
    enum Status: String, Decodable { case ready, ok, tooLong, mismatch, failed }
    let id: String
    let status: Status
    let text: String?
  }

  private final class Helper: Sendable {
    let model: URL
    let process = Process()
    let writer: FileHandle
    let reader: FileHandle

    init(model: URL, executable: URL) throws {
      self.model = model
      let input = Pipe()
      let output = Pipe()
      writer = input.fileHandleForWriting
      reader = output.fileHandleForReading
      process.executableURL = executable
      process.arguments = [model.path, "session", LocalModel.Profile.chinda4.rawValue]
      process.standardInput = input
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
        throw CommandStatus.modelFailed
      }
      do { try BundledHelper.localModel.run(process) } catch {
        throw CommandStatus.modelUnavailable
      }
    }

    deinit {
      // The native session exits on EOF.
      try? writer.close()
      try? reader.close()
    }

    func abort() {
      // An interrupted load or decode cannot read EOF and Pim ignores SIGTERM.
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    func exchange(_ request: Request) throws -> Reply {
      var line = try JSONEncoder().encode(request)
      line.append(0x0A)
      try writer.write(contentsOf: line)

      var reply = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while reply.count <= 65_536 {
        let count = read(reader.fileDescriptor, &buffer, buffer.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { break }
        let chunk = buffer.prefix(count)
        reply.append(contentsOf: chunk)
        if let end = chunk.firstIndex(of: 0x0A) {
          guard end == count - 1, reply.count <= 65_536 else { break }
          return try JSONDecoder().decode(Reply.self, from: reply)
        }
      }
      throw CommandStatus.modelFailed
    }
  }
}
