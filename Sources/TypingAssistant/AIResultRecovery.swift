import AppKit
import TypingAssistantCore

/// Routes result recovery into the single Quick Actions editor without discarding a draft there.
@MainActor final class AIResultRecovery {
  private let quickActions: QuickActionsWindow
  private let session: CommandSession
  private let models: LocalModelStore
  private let canUseAI: () -> Bool

  init(
    quickActions: QuickActionsWindow, session: CommandSession, models: LocalModelStore,
    canUseAI: @escaping () -> Bool
  ) {
    self.quickActions = quickActions
    self.session = session
    self.models = models
    self.canUseAI = canUseAI
  }

  func install(on resultWindow: AIResultWindow) {
    resultWindow.onEditInput = { [weak self] id in self?.editInput(id: id) }
  }

  func editInput(id: UUID) {
    guard canUseAI(), let input = session.originalInput(for: id), let original = input.original
    else { return }
    guard availableForRecovery(anchor: input.anchor) else { return }
    session.dismissAIResult()
    quickActions.openInput(
      original, for: input.action, options: input.options, anchor: input.anchor,
      bundle: input.sourceBundle)
  }

  func show(_ failure: CommandSession.AIFailure, in resultWindow: AIResultWindow) {
    resultWindow.showFailure(
      failure.status.panelMessage(for: failure.action), action: failure.action,
      anchor: failure.anchor, retry: { [weak self] in self?.retry(failure) },
      edit: { [weak self] in self?.edit(failure) })
  }

  private func edit(_ failure: CommandSession.AIFailure) {
    guard canUseAI(), session.failure?.id == failure.id else { return }
    guard availableForRecovery(anchor: failure.anchor) else { return }
    session.dismissAIResult()
    quickActions.openInput(
      failure.source, for: failure.action, options: failure.options, anchor: failure.anchor,
      bundle: failure.sourceBundle)
  }

  /// Stay in the same card, so an answer can still use the original selection.
  private func retry(_ failure: CommandSession.AIFailure) {
    guard canUseAI() else { return }
    Task { await session.retryFailedAI(failure.id) }
  }

  func translationRetry(for result: CommandSession.AIResult) -> TranslationRetry? {
    guard result.action == .translation, let source = result.original else { return nil }
    return TranslationRetry(models: models, source: source, options: result.options) {
      [weak self] options in
      guard let self, canUseAI(), session.isShowingResult(result.id) else { return }
      guard availableForRecovery(anchor: result.anchor) else { return }
      session.dismissAIResult()
      quickActions.openInput(
        source, for: .translation, options: options, anchor: result.anchor,
        bundle: result.sourceBundle, runImmediately: true)
    }
  }

  private func availableForRecovery(anchor: AIResultAnchor?) -> Bool {
    guard !quickActions.hasDraft else {
      session.showNotice(S.quickActionsDraftOpen.s, anchor: anchor)
      return false
    }
    return true
  }
}
