import Foundation
import ServiceManagement
import Testing

@testable import TypingAssistant

@Test @MainActor func appRulesFindTheFirstAdditionEvenWhenOtherAppsAreRemoved() {
  let old = ["a", "c", "e"]
  #expect(AppRulesSheet.firstAddedApp(from: old, to: ["c", "e"]) == nil)
  #expect(AppRulesSheet.firstAddedApp(from: old, to: ["a", "c", "e", "f"]) == "f")
  #expect(AppRulesSheet.firstAddedApp(from: old, to: ["c", "d", "f"]) == "d")
  #expect(AppRulesSheet.firstAddedApp(from: ["café"], to: ["cafe\u{301}", "ก"]) == "ก")
}

@Test @MainActor func settingsSearchPrefersAnExactTitleOverAnEarlierKeyword() {
  for language in [AppLanguage.english, .thai] {
    let restore = overrideSettingsAppearance(language, mode: .apple)
    defer { restore() }
    let model = SettingsModel()
    model.query = language == .english ? "  APPLE services " : "บริการของ Apple"
    model.submitSearch()
    #expect(model.pane == .localModels && model.reveal == .appleModelInfo)
    model.goBack()
    #expect(model.pane == .general && model.query.isEmpty)
    model.goForward()
    #expect(model.pane == .localModels)
  }
}

@Test @MainActor func settingsLoginReflectsApprovalAndRecoversAfterFailure() {
  let model = SettingsModel()
  var status = SMAppService.Status.notRegistered
  model.readLoginStatus = { status }
  model.updateLogin = { enabled in status = enabled ? .requiresApproval : .notRegistered }
  func detail() -> String? {
    model.groups(for: .general).flatMap(\.items).first { $0.id == .login }?.detail
  }

  model.setLogin(true)
  #expect(!model.login && detail() == S.loginApproval.s)
  status = .enabled
  model.refreshLogin()
  #expect(model.login && detail() == nil)
  model.updateLogin = { _ in throw CocoaError(.fileWriteNoPermission) }
  model.setLogin(false)
  #expect(model.login && detail() == S.loginFailed.s)
  model.updateLogin = { _ in status = .notRegistered }
  model.setLogin(false)
  #expect(!model.login && detail() == nil)
}

@Test @MainActor func settingsCapsAppliesRapidChangesInOrder() async {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  Preferences.setCapsLockNoDelay(true)
  let model = SettingsModel()
  var requests: [Bool] = []
  model.capsSetting.apply = { [weak model] enabled in
    requests.append(enabled)
    if !enabled { model?.setCaps(true) }
    return true
  }
  model.setCaps(false)
  await model.capsSetting.pending?.value
  #expect(requests == [false, true])
  #expect(model.caps && Preferences.capsLockNoDelay)
}

@Test @MainActor func settingsCapsRollsBackFailureAcrossLanguageRebuild() async {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  Preferences.setCapsLockNoDelay(true)
  let rebuilt = SettingsModel()
  do {
    let previous = SettingsModel()
    previous.capsSetting.apply = { _ in false }
    previous.setCaps(false)
    rebuilt.restoreNavigation(from: previous)
  }
  await rebuilt.capsSetting.pending?.value
  func capsDetail() -> String? {
    rebuilt.groups(for: .general).flatMap(\.items).first { $0.id == .caps }?.detail
  }
  #expect(rebuilt.caps && Preferences.capsLockNoDelay)
  #expect(capsDetail() == S.capsLockFailed.s)

  rebuilt.capsSetting.apply = { _ in true }
  rebuilt.setCaps(false)
  await rebuilt.capsSetting.pending?.value
  #expect(!rebuilt.caps && !Preferences.capsLockNoDelay)
  #expect(capsDetail() == S.capsLockSummary.s)
}

@MainActor private final class HeldCapsWrite {
  private var held: CheckedContinuation<Bool, Never>?

  func suspend() async -> Bool {
    guard !Task.isCancelled else { return false }
    return await withCheckedContinuation { held = $0 }
  }

  private func release() {
    let continuation = held
    held = nil
    continuation?.resume(returning: false)
  }

  func reapply(
    _ setting: CapsLockSetting, beforeWake: () -> Void = {},
    afterDebounce: (Task<Void, Never>) -> Void
  ) async throws {
    let pending = setting.pending
    var wake: Task<Void, Never>?
    do {
      try await waitForQuickInput { self.held != nil }
      beforeWake()
      var debounced = false
      let task = Task {
        await CapsLockDelay.reapply(
          setting: setting, keyboardPresent: { true }, wait: { _ in debounced = true })
      }
      wake = task
      try await waitForQuickInput { debounced }
      afterDebounce(task)
    } catch {
      // Drain both tasks before the test restores preferences.
      wake?.cancel()
      pending?.cancel()
      release()
      await pending?.value
      await wake?.value
      throw error
    }
    release()
    await pending?.value
    await wake?.value
  }
}

@MainActor private func reapplyWakeWhileChangeHeld(
  deferChoice: Bool
) async throws -> (CapsLockSetting, [Bool], Bool) {
  let setting = CapsLockSetting()
  var writes: [Bool] = []
  var applied = false
  let write = HeldCapsWrite()
  setting.apply = { enabled in
    writes.append(enabled)
    if writes.count == 1 { return await write.suspend() }
    applied = enabled
    return true
  }
  setting.set(true)
  try await write.reapply(setting) { _ in
    if deferChoice { setting.set(false) }
  }
  return (setting, writes, applied)
}

@Test @MainActor func settingsCapsWakeReapplyDefersToPendingChoice() async throws {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  Preferences.setCapsLockNoDelay(false)
  let (setting, writes, applied) = try await reapplyWakeWhileChangeHeld(deferChoice: true)
  #expect(writes == [true])
  #expect(!setting.enabled && !Preferences.capsLockNoDelay)
  #expect(!setting.failed && !applied)
}

@Test @MainActor func settingsCapsWakeReapplyDoesNotOverrideFailedChange() async throws {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  Preferences.setCapsLockNoDelay(false)
  let (setting, writes, applied) = try await reapplyWakeWhileChangeHeld(deferChoice: false)
  #expect(writes == [true])
  #expect(!setting.enabled && !Preferences.capsLockNoDelay)
  #expect(setting.failed && !applied)
}

@Test @MainActor func settingsCapsWakeReapplyAppliesWhenIdle() async {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  Preferences.setCapsLockNoDelay(true)
  let setting = CapsLockSetting()
  var writes: [Bool] = []
  setting.apply = { enabled in
    writes.append(enabled)
    return true
  }
  await CapsLockDelay.reapply(setting: setting, keyboardPresent: { true }, wait: { _ in })
  #expect(writes == [true])
  #expect(setting.enabled && Preferences.capsLockNoDelay)
}

@Test @MainActor func settingsMenuWaitHonorsSlowExposureUntilDeadline() {
  var fired = false
  let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
    MainActor.assumeIsolated { fired = true }
  }
  RunLoop.main.add(timer, forMode: .common)
  SettingsAX.waitForMenu(timer, until: Date().addingTimeInterval(2))
  #expect(fired)
  #expect(!timer.isValid)
}

@Test(arguments: [false, true], [false, true]) @MainActor
func settingsCapsReconnectDuringDisable(reenable: Bool, cancelled: Bool) async throws {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  Preferences.setCapsLockNoDelay(true)
  let setting = CapsLockSetting()
  var writes: [Bool] = []
  let write = HeldCapsWrite()
  setting.apply = { enabled in
    writes.append(enabled)
    if !enabled { return await write.suspend() }
    return true
  }
  setting.set(false)
  try await write.reapply(
    setting,
    beforeWake: { if reenable { setting.set(true) } },
    afterDebounce: { wake in if cancelled { wake.cancel() } })
  #expect(writes == (cancelled ? [false] : [false, true]))
  #expect(setting.enabled && Preferences.capsLockNoDelay)
  #expect(setting.failed == !reenable)
}
