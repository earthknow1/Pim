import Foundation
import Testing
import os

@testable import TypingAssistant

@Test @MainActor func capsLockDelayObserverStartsAndStopsCleanly() async {
  CapsLockDelay.startObserving(setting: CapsLockSetting())
  CapsLockDelay.stopObserving()
}

@Test @MainActor func capsLockNoDelayDefaultsToEnabledForFreshDefaults() {
  let defaults = UserDefaults(suiteName: TestSettings.suite("CapsDelay"))!
  #expect(Preferences.capsLockNoDelay(defaults: defaults))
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

/// The Mac's own value, kept in memory. `hidutil` and the real keyboard are never touched.
private final class CapsLockMac: Sendable {
  private struct State {
    var value: Int?
    var session = UUID().uuidString
    var writes: [Int] = []
    var accepts = true
  }
  private let state: OSAllocatedUnfairLock<State>
  let name = TestSettings.suite("CapsLockMac")

  init(_ value: Int?) { state = .init(initialState: State(value: value)) }

  var value: Int? {
    get { state.withLock { $0.value } }
    set { state.withLock { $0.value = newValue } }
  }
  var accepts: Bool {
    get { state.withLock { $0.accepts } }
    set { state.withLock { $0.accepts = newValue } }
  }
  var writes: [Int] { state.withLock { $0.writes } }

  /// A new one stands for a new start of Pim. Only the stored settings connect them.
  func pim() -> (CapsLockOverride, UserDefaults) {
    let pim = CapsLockOverride(
      read: { [self] in value },
      write: { [self] new in
        state.withLock {
          guard $0.accepts else { return false }
          $0.writes.append(new)
          $0.value = new
          return true
        }
      }, macSession: state.withLock { $0.session })
    return (pim, UserDefaults(suiteName: name)!)
  }

  func open(ranBefore: Bool = true, enabled: Bool = true) {
    let (pim, defaults) = pim()
    pim.start(enabled: enabled, ranBefore: ranBefore, defaults: defaults)
    _ = pim.apply(enabled, defaults: defaults)
  }
  func wake() { switchTo(true) }
  func switchTo(_ enabled: Bool) {
    let (pim, defaults) = pim()
    _ = pim.apply(enabled, defaults: defaults)
  }
  func quit() {
    let (pim, defaults) = pim()
    _ = pim.giveBack(defaults: defaults)
  }
  /// Removes every override. Something else may set its own before Pim opens.
  func restart(_ value: Int?) {
    state.withLock {
      $0.session = UUID().uuidString
      $0.value = value
    }
  }
  func forget() { UserDefaults.standard.removePersistentDomain(forName: name) }
}

/// Nothing set before is written back as -1, which macOS takes as its own delay.
@Test(arguments: [(nil, -1), (-1, -1), (0, 0), (120, 120)] as [(Int?, Int)]) @MainActor
func quittingPutsTheCapsLockDelayBack(before: Int?, after: Int) {
  let mac = CapsLockMac(before)
  defer { mac.forget() }
  for _ in 0..<2 {
    mac.open(ranBefore: false)
    #expect(mac.value == 0)
    mac.wake()
    #expect(mac.value == 0)
    mac.quit()
    #expect(mac.value == after)
  }
}

@Test @MainActor func aCapsLockDelayChangedWhilePimRunsIsLeftAlone() {
  let mac = CapsLockMac(120)
  defer { mac.forget() }
  mac.open()
  mac.value = 300
  let writes = mac.writes
  // Waking up or connecting a keyboard must not take the person's own value away.
  mac.wake()
  #expect(mac.value == 300)
  mac.quit()
  #expect(mac.value == 300 && mac.writes == writes)
  // From now on this is the value from before Pim.
  mac.open()
  #expect(mac.value == 0)
  mac.quit()
  #expect(mac.value == 300)
}

@Test @MainActor func aNewStartKnowsTheCapsLockDelayFromBeforeACrash() {
  for before in [nil, 120] as [Int?] {
    let mac = CapsLockMac(before)
    defer { mac.forget() }
    mac.open()
    // Two crashes in a row: no quit, and 0 is what Pim left behind.
    mac.open()
    mac.open()
    mac.quit()
    #expect(mac.value == before ?? CapsLockOverride.none)
  }
}

@Test @MainActor func aCrashFollowedByARestartOfTheMacUsesTheNewValue() {
  // A login script can set the same value as Pim.
  for after in [nil, 250, 0] as [Int?] {
    let mac = CapsLockMac(120)
    defer { mac.forget() }
    mac.open()
    mac.restart(after)
    mac.open()
    #expect(mac.value == 0)
    mac.quit()
    #expect(mac.value == after ?? CapsLockOverride.none)
  }
}

@Test @MainActor func aValueChosenAfterACrashIsLeftAlone() {
  let mac = CapsLockMac(120)
  defer { mac.forget() }
  mac.open()
  mac.value = 250
  mac.open()
  #expect(mac.value == 0)
  mac.quit()
  #expect(mac.value == 250)
}

/// Connecting a keyboard again can lose the value that Pim wrote.
@Test @MainActor func aCapsLockDelayThatGotLostComesBackWhenPimQuits() {
  let mac = CapsLockMac(120)
  defer { mac.forget() }
  mac.open()
  mac.value = nil
  mac.quit()
  #expect(mac.value == 120)
}

@Test @MainActor func aCrashWithTheSwitchTurnedOffIsCleanedUpAtTheNextStart() {
  let mac = CapsLockMac(120)
  defer { mac.forget() }
  mac.open()
  mac.open(enabled: false)
  #expect(mac.value == 120)
}

@Test @MainActor func theSwitchPutsTheCapsLockDelayBackWithoutQuitting() {
  let mac = CapsLockMac(120)
  defer { mac.forget() }
  mac.open()
  mac.switchTo(false)
  #expect(mac.value == 120)
  // Another value is not a reason to refuse the switch.
  mac.value = 300
  mac.switchTo(true)
  #expect(mac.value == 0)
  mac.switchTo(false)
  #expect(mac.value == 300)
  mac.quit()
  #expect(mac.value == 300)
}

@Test @MainActor func aFailedCapsLockChangeCanBeTriedAgain() {
  let mac = CapsLockMac(120)
  defer { mac.forget() }
  mac.accepts = false
  let (pim, defaults) = mac.pim()
  #expect(!pim.apply(true, defaults: defaults))
  mac.accepts = true
  #expect(pim.apply(true, defaults: defaults))
  #expect(mac.value == 0)
  // A quit that could not restore leaves the work to the next start.
  mac.accepts = false
  #expect(!pim.giveBack(defaults: defaults))
  mac.accepts = true
  mac.open()
  mac.quit()
  #expect(mac.value == 120)
}

/// Pim up to 0.29 left 0 behind and stored nothing about it.
@Test @MainActor func aDelayLeftByAnOlderPimCountsAsPims() {
  let updated = CapsLockMac(0)
  defer { updated.forget() }
  updated.open(ranBefore: true)
  updated.quit()
  #expect(updated.value == CapsLockOverride.none)
  // Afterwards 0 is a choice of the person, as it is on a Mac that never had Pim.
  updated.value = 0
  updated.open(ranBefore: true)
  updated.quit()
  #expect(updated.value == 0)
  // With the switch off, the older Pim had put its value back. This 0 is not from Pim.
  let off = CapsLockMac(0)
  defer { off.forget() }
  off.open(ranBefore: true, enabled: false)
  off.quit()
  #expect(off.value == 0 && off.writes.isEmpty)
  let fresh = CapsLockMac(0)
  defer { fresh.forget() }
  fresh.open(ranBefore: false)
  fresh.quit()
  #expect(fresh.value == 0)
}
