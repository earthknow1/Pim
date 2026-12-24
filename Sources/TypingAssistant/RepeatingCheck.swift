import Foundation

/// Repeats only while there is something to check, so that it does not wake an idle Mac.
/// The owner calls `update` when the need can start; a check that is no longer needed ends itself.
@MainActor final class RepeatingCheck {
  private let interval: TimeInterval
  private let isNeeded: () -> Bool
  private let check: () -> Void
  private var timer: Timer?
  var isRunning: Bool { timer != nil }

  init(
    every interval: TimeInterval, while isNeeded: @escaping () -> Bool,
    check: @escaping () -> Void
  ) {
    self.interval = interval
    self.isNeeded = isNeeded
    self.check = check
  }

  func update() {
    guard isNeeded() else {
      stop()
      return
    }
    guard timer == nil else { return }
    timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.check()
        self?.update()
      }
    }
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }
}
