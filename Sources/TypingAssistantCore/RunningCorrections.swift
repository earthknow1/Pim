/// The corrections of every writer that were asked for and have not ended.
@MainActor package final class RunningCorrections {
  private var count = 0
  private var lastChange = ContinuousClock.now

  /// Counts from now, also while the correction waits for its turn. The result ends it.
  package func begin() -> @MainActor () -> Void {
    change(by: 1)
    return { self.change(by: -1) }
  }

  private func change(by step: Int) {
    count += step
    lastChange = .now
  }

  /// Whether a press that came too early belongs to a correction that ran at that time. A correction
  /// that hangs explains it for five seconds only, and then the user has to hear that Pim is busy.
  package func explain(_ press: ContinuousClock.Instant) -> Bool {
    press <= lastChange || (count > 0 && lastChange.duration(to: press) < .seconds(5))
  }
}
