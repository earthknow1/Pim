import Foundation
import Testing

@testable import TypingAssistant

@Test @MainActor func capsLockDelayObserverStartsAndStopsCleanly() async {
  CapsLockDelay.startObserving(setting: CapsLockSetting())
  CapsLockDelay.stopObserving()
}

@Test @MainActor func capsLockNoDelayDefaultsToEnabledForFreshDefaults() {
  #expect(Preferences.capsLockNoDelay(defaults: UserDefaults(suiteName: "CapsDelay.\(UUID())")!))
}

@Test @MainActor func capsLockReapplyWaitsForKeyboardAndRetriesFailedApply() async {
  var delays: [Duration] = []
  var attempts = 0
  await CapsLockDelay.reapply(
    isEnabled: { true }, keyboardPresent: { delays.count > 1 },
    apply: {
      attempts += 1
      return attempts == 2
    },
    wait: { delays.append($0) })
  #expect(delays == [.milliseconds(300), .seconds(1), .seconds(3)])
  #expect(attempts == 2)
}
