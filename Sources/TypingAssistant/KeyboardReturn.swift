import Foundation

/// Lets the app in front get its keyboard back from a panel of Pim before anything reads or writes
/// its selection. An app needs a moment to report its focus again.
@MainActor final class KeyboardReturn {
  /// Whether the app in front answers for its text, and for the choice if there is one.
  var isBack: (CommandSession.QuickSelection?) -> Bool = { _ in true }
  var onFinish: () -> Void = {}
  var onHoldingChange: () -> Void = {}

  private static let interval = Duration.milliseconds(30)
  private static let attempts = 10
  private static let lateEvents = Duration.milliseconds(300)
  private var task: Task<Void, Never>?
  private var work: (() -> Void)?
  private var finished: ContinuousClock.Instant?

  /// A command that waits. Escape, a newer command or another app drops it.
  var isHoldingWork: Bool { work != nil }

  /// The app reports the focus it got back, which is not a move of the user.
  var expectsFocusEvents: Bool {
    task != nil || finished.map { $0.duration(to: .now) < Self.lateEvents } == true
  }

  func start(for choice: CommandSession.QuickSelection? = nil, then work: (() -> Void)? = nil) {
    task?.cancel()
    hold(work)
    task = Task { [weak self] in
      for _ in 0..<Self.attempts {
        // Wait first. An app can still answer from before the panel gave the keyboard up.
        try? await Task.sleep(for: Self.interval)
        guard let self, !Task.isCancelled else { return }
        if isBack(choice) { break }
      }
      self?.finish()
    }
  }

  func dropWork() { hold(nil) }

  /// A panel has the keyboard again.
  func stop() {
    task?.cancel()
    task = nil
    finished = nil
    hold(nil)
  }

  private func finish() {
    task = nil
    finished = .now
    // This can close the panel, which drops the work.
    onFinish()
    let work = work
    self.work = nil
    work?()
    onHoldingChange()
  }

  private func hold(_ next: (() -> Void)?) {
    let changes = (work == nil) != (next == nil)
    work = next
    if changes { onHoldingChange() }
  }
}
