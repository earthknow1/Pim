import Foundation
import ServiceManagement
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@Test @MainActor func appRulesFindTheFirstAdditionEvenWhenOtherAppsAreRemoved() {
  let old = ["a", "c", "e"]
  #expect(AppRulesSheet.firstAddedApp(from: old, to: ["c", "e"]) == nil)
  #expect(AppRulesSheet.firstAddedApp(from: old, to: ["a", "c", "e", "f"]) == "f")
  #expect(AppRulesSheet.firstAddedApp(from: old, to: ["c", "d", "f"]) == "d")
  #expect(AppRulesSheet.firstAddedApp(from: ["café"], to: ["cafe\u{301}", "ก"]) == "ก")
}

@Test @MainActor func settingsSearchPrefersAnExactTitleOverAnEarlierKeyword() {
  let restoreFeatures = preserveDefaults(featureKeys)
  defer { restoreFeatures() }
  turnOn(.ai)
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

@Test @MainActor func pickingTheSameTypingModeKeepsItOnAndDoesNotChangeSpelling() throws {
  let restore = preserveDefaults([
    "layoutMode", LabsRecord.switchKey, LabsRecord.spellingKey, LabsRecord.englishSpellingKey,
  ])
  defer { restore() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  Preferences.selectMode("Manual")
  let labs = LabsRecord(defaults: .standard, folder: root)
  labs.setOn(false)
  labs.setSpelling(.thai, enabled: true)
  labs.setSpelling(.english, enabled: false)
  let model = SettingsModel(labs: labs)
  var changes = 0
  model.onModeChange = { changes += 1 }

  #expect(model.typingMode == .off)
  for (index, mode) in [SettingsModel.TypingMode.suggest, .auto, .off].enumerated() {
    model.setTypingMode(mode)
    model.setTypingMode(mode)
    #expect(changes == index + 1)
    #expect(
      model.typingMode == mode && labs.spellingLanguages == [.thai] && labs.spellingEnabled)
    #expect(labs.isOn == (mode == .suggest))
    #expect(Preferences.mode == (mode == .auto ? "Auto" : "Manual"))
    let reopened = SettingsModel(labs: LabsRecord(defaults: .standard, folder: root))
    #expect(reopened.typingMode == mode && reopened.spellingLanguages == [.thai])
  }
  #expect(labs.detection(in: nil) == nil)
  #expect(Preferences.commandEnabled(.layout) && Preferences.commandEnabled(.undo))

  for mode in [SettingsModel.TypingMode.suggest, .auto] {
    model.toggleTypingMode(mode)
    #expect(model.typingMode == mode)
    model.toggleTypingMode(mode)
    #expect(model.typingMode == .off)
  }
}

@Test(arguments: [AppLanguage.english, .thai])
@MainActor func typingModeExplainsOnlyTheAvailableShortcut(language: AppLanguage) throws {
  let restore = preserveDefaults([
    "layoutMode", LabsRecord.switchKey, "shortcut.layout", "appLanguage",
  ])
  defer { restore() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  Preferences.setLanguage(language)
  let model = SettingsModel(labs: LabsRecord(defaults: .standard, folder: root))
  func detail() throws -> String {
    try #require(model.groups(for: .general).flatMap(\.items).first { $0.id == .auto }?.detail)
  }
  let key = Shortcut(key: 40, flags: [.maskControl, .maskShift])
  model.assign(key, to: .shortcut(.layout))
  model.setTypingMode(.suggest)
  let suggest = try detail()
  #expect(suggest.contains(key.title) && !suggest.contains("Right"))
  model.setTypingMode(.auto)
  let automatic = try detail()
  #expect(!automatic.contains(key.title) && !automatic.contains("Right"))
  model.setTypingMode(.off)
  let off = try detail()
  #expect(off.contains(key.title) && !off.contains("Right"))
  model.assign(.unassigned, to: .shortcut(.layout))
  for mode in [SettingsModel.TypingMode.suggest, .off] {
    model.setTypingMode(mode)
    let text = try detail()
    #expect(!text.contains(key.title) && !text.contains("⇧⌫") && !text.contains("—"))
  }
}

@Test @MainActor func spellingLanguagesPersistAllCombinationsIndependentlyOfTypingMode() throws {
  let restore = preserveDefaults([
    "layoutMode", LabsRecord.switchKey, LabsRecord.spellingKey, LabsRecord.englishSpellingKey,
  ])
  defer { restore() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  for key in [LabsRecord.switchKey, LabsRecord.spellingKey, LabsRecord.englishSpellingKey] {
    UserDefaults.standard.removeObject(forKey: key)
  }
  Preferences.selectMode("Manual")
  let labs = LabsRecord(defaults: .standard, folder: root)
  let model = SettingsModel(labs: labs)
  var modeChanges = 0
  model.onModeChange = { modeChanges += 1 }

  let steps: [(language: SpellingLanguage, enabled: Bool, expected: Set<SpellingLanguage>)] = [
    (.thai, true, [.thai]),
    (.english, true, [.thai, .english]),
    (.thai, false, [.english]),
    (.english, false, []),
  ]
  #expect(model.spellingLanguages.isEmpty && !labs.spellingEnabled)
  model.setSpelling(.thai, enabled: false)
  model.setSpelling(.english, enabled: false)
  #expect(modeChanges == 0)

  for (index, step) in steps.enumerated() {
    model.setSpelling(step.language, enabled: step.enabled)
    model.setSpelling(step.language, enabled: step.enabled)
    #expect(modeChanges == index + 1)
    #expect(model.spellingLanguages == step.expected)
    #expect(model.isSpellingEnabled(.thai) == step.expected.contains(.thai))
    #expect(model.isSpellingEnabled(.english) == step.expected.contains(.english))
    #expect(labs.spellingEnabled == !step.expected.isEmpty)
    #expect(model.typingMode == .off && !labs.isOn && Preferences.mode == "Manual")
    let reopened = SettingsModel(labs: LabsRecord(defaults: .standard, folder: root))
    #expect(reopened.spellingLanguages == step.expected)
    #expect(reopened.typingMode == .off)
  }

  for mode in SettingsModel.TypingMode.allCases {
    model.setTypingMode(mode)
    let before = modeChanges
    model.setSpelling(.english, enabled: true)
    #expect(modeChanges == before + 1)
    #expect(model.typingMode == mode && model.spellingLanguages == [.english])
    model.setSpelling(.english, enabled: false)
    #expect(modeChanges == before + 2)
    #expect(model.typingMode == mode && model.spellingLanguages.isEmpty)
  }
}

@Test(arguments: [AppLanguage.english, .thai])
@MainActor func spellingSummaryAndDetailReflectActiveLanguages(language: AppLanguage) throws {
  let restore = preserveDefaults([
    "appLanguage", LabsRecord.spellingKey, LabsRecord.englishSpellingKey,
  ])
  defer { restore() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  for key in [LabsRecord.spellingKey, LabsRecord.englishSpellingKey] {
    UserDefaults.standard.removeObject(forKey: key)
  }
  Preferences.setLanguage(language)
  let labs = LabsRecord(defaults: .standard, folder: root)
  let model = SettingsModel(labs: labs)

  let thaiWord = language == .thai ? "ภาษาไทย" : "Thai"
  let englishWord = language == .thai ? "ภาษาอังกฤษ" : "English"
  #expect(SpellingLanguage.thai.title == (language == .thai ? "ไทย" : "Thai"))
  #expect(SpellingLanguage.english.title == (language == .thai ? "อังกฤษ" : "English"))

  func spellingItem() throws -> SettingsItem {
    try #require(model.groups(for: .general).flatMap(\.items).first { $0.id == .spelling })
  }

  let combinations: [(thai: Bool, english: Bool, summary: String)] = [
    (false, false, language == .thai ? "เปิด 0 จาก 2" : "0 of 2 on"),
    (true, false, language == .thai ? "เปิด 1 จาก 2" : "1 of 2 on"),
    (false, true, language == .thai ? "เปิด 1 จาก 2" : "1 of 2 on"),
    (true, true, language == .thai ? "เปิด 2 จาก 2" : "2 of 2 on"),
  ]
  for state in combinations {
    model.setSpelling(.thai, enabled: state.thai)
    model.setSpelling(.english, enabled: state.english)
    #expect(model.spellingSummary == state.summary)
    let item = try spellingItem()
    #expect(item.title == S.spelling.s)
    let detail = try #require(item.detail)
    switch (state.thai, state.english) {
    case (false, false):
      #expect(detail == S.spellingDetail.s)
    case (true, false):
      #expect(detail.contains(thaiWord) && !detail.contains(englishWord))
    case (false, true):
      #expect(detail.contains(englishWord) && !detail.contains(thaiWord))
    case (true, true):
      #expect(detail.contains(thaiWord) && detail.contains(englishWord))
    }
  }
}
