import Foundation
import TypingAssistantCore
import os

enum LocalModelRunner {
  private struct HelperExit: Error { let code: Int32 }

  static func process(
    _ command: Command, text: String, model: URL, helper: URL,
    source: TranslationRules.Language? = nil, profile: LocalModel.Profile? = nil,
    tone: RewriteTone = .standard, pair selected: TranslationPair? = nil,
    session: TranslationModelSession? = nil, screenshot: Bool = false,
    beforeLaunch: @escaping @MainActor @Sendable () async throws -> Void = {}
  ) async throws -> String {
    let operation: String
    let pair = command == .translation ? try selected ?? TranslationPair(text: text) : nil
    let language =
      source ?? (command == .rewrite ? TranslationRules.sourceLanguage(for: text) : nil)
    let instruction = command == .rewrite ? tone.instructions(for: language) : nil
    switch command {
    case .layout, .check: throw CommandStatus.modelFailed
    case .rewrite:
      if instruction != nil && profile != .chinda4 {
        operation = "custom-rewrite"
      } else if profile != nil, let language, language == .thai || language == .english {
        operation = "rewrite-\(language.identifier)"
      } else {
        operation = "rewrite"
      }
    case .translation:
      guard profile != .gemmaANE else { throw TranslationFailure.unsupported }
      guard let pair else { throw TranslationFailure.undeterminedLanguage }
      guard pair.route != .otherTranslation else { throw TranslationFailure.unsupported }
      operation = pair.target == .english ? "translate-en" : "translate-th"
    }
    @Sendable func runOnce(_ text: String) async throws -> String {
      try Task.checkCancellation()
      try await beforeLaunch()
      try Task.checkCancellation()
      let job = Job()
      let work = Task.detached(priority: .userInitiated) {
        try job.run(
          input: Data(text.utf8), model: model, helper: helper,
          operation: operation,
          profile: profile,
          instruction: instruction
        )
      }
      return try await withTaskCancellationHandler {
        do {
          return try await work.value
        } catch let exit as HelperExit {
          await MainActor.run { CommandTrace.current?.event.helperExitCode = exit.code }
          throw exit.code == 2 ? CommandStatus.modelInputTooLong : CommandStatus.modelFailed
        }
      } onCancel: {
        work.cancel()
        job.cancel()
      }
    }
    @Sendable func generate(_ text: String) async throws -> String {
      let result: String
      if profile == .chinda4 {
        guard let session else { throw CommandStatus.modelUnavailable }
        if let pair {
          result = try await session.translate(text, pair: pair, model: model, helper: helper)
        } else {
          var style = tone.style
          // Professional Thai rewrites can shift deadlines even for short requests.
          if language == .thai, tone == .professional, let instruction = style {
            style = "คงคำบอกวันเวลาไว้ตามต้นฉบับทุกคำ " + instruction
          }
          result = try await session.rewrite(
            text, operation: operation, style: style, model: model, helper: helper)
        }
      } else {
        result = try await runOnce(text)
      }
      try Task.checkCancellation()
      let unwrapped = AppleFoundationAI.unwrapInputTags(from: result, source: text)
      return removingAddedBackticks(from: unwrapped, source: text)
    }

    let clean: String
    do {
      if let pair {
        clean = try await ProtectedTranslation.run(
          text, target: pair.target, protectIdentifiers: profile == .chinda4,
          perform: { try await generate($0) })
      } else {
        clean = try await generate(text)
        try TranslationRules.validateRewrite(source: text, output: clean, expected: source)
      }
    } catch TranslationFailure.invalidResult {
      if screenshot && pair != nil { throw CommandStatus.translationMismatch }
      await MainActor.run { CommandTrace.current?.event.stage = .validation }
      throw CommandStatus.modelFailed
    }
    return clean.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Models sometimes turn a bare path into inline Markdown. Only undo an exact wrapper
  /// around an original protected token. Normal validation still checks every occurrence.
  static func removingAddedBackticks(from output: String, source: String) -> String {
    guard output.contains("`") else { return output }
    let original = source as NSString
    let literals = Set(TranslationRules.protectedRanges(in: source).map(original.substring(with:)))
    let edited = NSMutableString(string: output)
    for range in TranslationRules.protectedRanges(in: output).reversed() {
      let token = edited.substring(with: range)
      guard token.first == "`", token.last == "`", !literals.contains(token) else { continue }
      let bare = String(token.dropFirst().dropLast())
      if literals.contains(bare) { edited.replaceCharacters(in: range, with: bare) }
    }
    return edited as String
  }

  private final class Job: Sendable {
    private let state = OSAllocatedUnfairLock(
      initialState: (cancelled: false, process: Optional<Process>.none))

    func cancel() {
      state.withLock {
        $0.cancelled = true
        // Helpers can inherit Pim's ignored SIGTERM during a long model load.
        if let process = $0.process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
    }

    func run(
      input: Data, model: URL, helper: URL, operation: String, profile: LocalModel.Profile?,
      instruction: String?
    )
      throws -> String
    {
      let process = Process()
      let inputPipe = Pipe()
      let outputPipe = Pipe()
      process.executableURL = helper
      process.arguments = [model.path, operation]
      if let profile { process.arguments?.append(profile.rawValue) }
      // Only app-authored instructions are arguments. User input stays on stdin.
      if let instruction { process.arguments?.append(instruction) }
      process.standardInput = inputPipe
      process.standardOutput = outputPipe
      process.standardError = FileHandle.nullDevice
      let writer = inputPipe.fileHandleForWriting
      let reader = outputPipe.fileHandleForReading
      defer {
        try? writer.close()
        try? reader.close()
      }
      guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
        throw CommandStatus.modelFailed
      }
      try state.withLock {
        if $0.cancelled { throw CancellationError() }
        do { try BundledHelper.localModel.run(process) } catch {
          throw CommandStatus.modelUnavailable
        }
        $0.process = process
      }
      defer {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        state.withLock { $0.process = nil }
      }
      do {
        try writer.write(contentsOf: input)
        try writer.close()
        let output = try reader.readToEnd() ?? Data()
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
          throw HelperExit(code: process.terminationStatus)
        }
        guard output.count <= 65_536,
          let text = String(data: output, encoding: .utf8)
        else { throw CommandStatus.modelFailed }
        return text
      } catch {
        try Task.checkCancellation()
        throw error
      }
    }
  }
}
