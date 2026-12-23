import AppKit
import SwiftUI
// Each installed session or translationTask is scoped to a single command.
@preconcurrency import Translation
import TypingAssistantCore

@MainActor final class AppleTranslator {
  private var preparing = false
  typealias Translate = @MainActor (String) async throws -> String
  static let deadlineFailure = CommandStatus.failed
  nonisolated static let fastModel = "Apple Translation · lowLatency"

  static func fastPairInstalled(from: TranslationLanguage, to: TranslationLanguage) async -> Bool {
    #if compiler(>=6.3)
      if #available(macOS 26.4, *) {
        let languages = LanguageAvailability(preferredStrategy: .lowLatency)
        return await languages.status(
          from: Locale.Language(identifier: from.identifier),
          to: Locale.Language(identifier: to.identifier)) == .installed
      }
    #endif
    return false
  }

  @available(macOS 15, *)
  static func prepare(from: TranslationLanguage, to: TranslationLanguage, fast: Bool) async throws {
    let request = TranslationOperation(
      source: Locale.Language(identifier: from.identifier),
      target: Locale.Language(identifier: to.identifier), text: nil, fast: fast)
    _ = try await request.run()
  }

  /// This probe never offers a language download or opens a panel.
  static func lowLatency(_ pair: TranslationPair) async -> Translate? {
    #if compiler(>=6.3)
      if #available(macOS 26.4, *), let source = pair.source {
        let from = Locale.Language(identifier: source.identifier)
        let to = Locale.Language(identifier: pair.target.identifier)
        guard await fastPairInstalled(from: source, to: pair.target), !Task.isCancelled
        else { return nil }
        let session = TranslationSession(
          installedSource: from, target: to, preferredStrategy: .lowLatency)
        return { text in try await session.translate(text).targetText }
      }
    #endif
    return nil
  }

  func translate(_ text: String, pair selected: TranslationPair? = nil) async throws -> String {
    let pair = try selected ?? TranslationPair(text: text)
    guard #available(macOS 15, *) else { throw TranslationFailure.unsupported }
    let sourceLanguage = pair.source.map { Locale.Language(identifier: $0.identifier) }
    let targetLanguage = Locale.Language(identifier: pair.target.identifier)
    let languages = LanguageAvailability()
    let availability: LanguageAvailability.Status
    if let sourceLanguage {
      availability = await languages.status(from: sourceLanguage, to: targetLanguage)
    } else {
      availability = try await languages.status(for: text, to: targetLanguage)
    }
    try Task.checkCancellation()
    switch availability {
    case .installed:
      return try await ProtectedTranslation.run(text, target: pair.target) { input in
        let operation = TranslationOperation(
          source: sourceLanguage, target: targetLanguage, text: input)
        return try await operation.run()
      }
    case .supported:
      if !preparing {
        preparing = true
        let operation = TranslationOperation(
          source: sourceLanguage, target: targetLanguage, text: nil)
        Task { @MainActor [weak self] in
          _ = try? await operation.run()
          self?.preparing = false
        }
      }
      throw TranslationFailure.preparingLanguages
    case .unsupported:
      throw TranslationFailure.unsupported
    @unknown default:
      throw TranslationFailure.unsupported
    }
  }
}

@available(macOS 15, *)
@MainActor private final class TranslationOperation: NSObject, NSWindowDelegate {
  private let configuration: TranslationSession.Configuration
  private let text: String?
  private let panel: NSPanel
  private var continuation: CheckedContinuation<String, Error>?
  private var deadline: Task<Void, Never>?

  init(source: Locale.Language?, target: Locale.Language, text: String?, fast: Bool = false) {
    var request = TranslationSession.Configuration(source: source, target: target)
    #if compiler(>=6.3)
      if #available(macOS 26.4, *), fast { request.preferredStrategy = .lowLatency }
    #endif
    configuration = request
    self.text = text
    panel = NSPanel(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 1, height: 1),
      styleMask: text == nil
        ? [.titled, .closable, .nonactivatingPanel] : [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    super.init()
    panel.delegate = self
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    if text == nil {
      panel.setContentSize(NSSize(width: 460, height: 120))
      panel.title = S.prepareTranslationTitle.s
      panel.center()
      panel.level = .floating
    } else {
      panel.alphaValue = 0
      panel.ignoresMouseEvents = true
    }
  }

  func run() async throws -> String {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        guard !Task.isCancelled else {
          finish(.failure(CancellationError()))
          return
        }
        panel.contentView = NSHostingView(
          rootView: TranslationHostView(configuration: configuration, text: text) {
            [weak self] result in
            DispatchQueue.main.async { self?.finish(result) }
          })
        if text != nil {
          deadline = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(180))
            guard !Task.isCancelled else { return }
            self?.finish(.failure(AppleTranslator.deadlineFailure))
          }
        }
        panel.orderFrontRegardless()
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
    }
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    finish(.failure(CancellationError()))
    return false
  }

  private func finish(_ result: Result<String, Error>) {
    guard let continuation else { return }
    self.continuation = nil
    deadline?.cancel()
    deadline = nil
    panel.orderOut(nil)
    panel.contentView = nil
    continuation.resume(with: result)
  }
}

@available(macOS 15, *)
private struct TranslationHostView: View {
  let configuration: TranslationSession.Configuration
  let text: String?
  let complete: @MainActor (Result<String, Error>) -> Void

  var body: some View {
    Group {
      if text == nil {
        Text(S.prepareTranslationDetail.s)
          .fixedSize(horizontal: false, vertical: true)
          .padding(20)
      } else {
        Color.clear.frame(width: 1, height: 1)
      }
    }
    .translationTask(configuration) { session in
      do {
        if let text {
          complete(.success(try await session.translate(text).targetText))
        } else {
          try await session.prepareTranslation()
          complete(.success(""))
        }
      } catch {
        complete(.failure(error))
      }
    }
  }
}
