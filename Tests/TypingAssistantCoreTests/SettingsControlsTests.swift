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

@MainActor private func reapplyWakeWhileChangeHeld(
  deferChoice: Bool
) async -> (CapsLockSetting, [Bool], Bool) {
  let setting = CapsLockSetting()
  var writes: [Bool] = []
  var applied = false
  var held: CheckedContinuation<Bool, Never>?
  setting.apply = { enabled in
    writes.append(enabled)
    if writes.count == 1 {
      return await withCheckedContinuation { held = $0 }
    }
    applied = enabled
    return true
  }
  setting.set(true)
  while held == nil { await Task.yield() }
  var debounced = false
  let wake = Task {
    await CapsLockDelay.reapply(
      setting: setting, keyboardPresent: { true }, wait: { _ in debounced = true })
  }
  while !debounced { await Task.yield() }
  if deferChoice { setting.set(false) }
  let pending = setting.pending
  held?.resume(returning: false)
  held = nil
  await pending?.value
  await wake.value
  return (setting, writes, applied)
}

@Test @MainActor func settingsCapsWakeReapplyDefersToPendingChoice() async {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  Preferences.setCapsLockNoDelay(false)
  let (setting, writes, applied) = await reapplyWakeWhileChangeHeld(deferChoice: true)
  #expect(writes == [true])
  #expect(!setting.enabled && !Preferences.capsLockNoDelay)
  #expect(!setting.failed && !applied)
}

@Test @MainActor func settingsCapsWakeReapplyDoesNotOverrideFailedChange() async {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  Preferences.setCapsLockNoDelay(false)
  let (setting, writes, applied) = await reapplyWakeWhileChangeHeld(deferChoice: false)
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
func settingsCapsReconnectDuringDisable(reenable: Bool, cancelled: Bool) async {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  Preferences.setCapsLockNoDelay(true)
  let setting = CapsLockSetting()
  var writes: [Bool] = []
  var held: CheckedContinuation<Bool, Never>?
  setting.apply = { enabled in
    writes.append(enabled)
    if !enabled { return await withCheckedContinuation { held = $0 } }
    return true
  }
  setting.set(false)
  while held == nil { await Task.yield() }
  if reenable { setting.set(true) }
  var debounced = false
  let wake = Task {
    await CapsLockDelay.reapply(
      setting: setting, keyboardPresent: { true }, wait: { _ in debounced = true })
  }
  while !debounced { await Task.yield() }
  let pending = setting.pending
  if cancelled { wake.cancel() }
  held?.resume(returning: false)
  await pending?.value
  await wake.value
  #expect(writes == (cancelled ? [false] : [false, true]))
  #expect(setting.enabled && Preferences.capsLockNoDelay)
  #expect(setting.failed == !reenable)
}
