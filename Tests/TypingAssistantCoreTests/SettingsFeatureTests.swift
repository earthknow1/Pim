import Foundation
import Testing

@testable import TypingAssistant

/// A model that never reads the downloads or the permissions of this Mac.
@MainActor private func isolatedSettings(_ root: URL) -> SettingsModel {
  let model = SettingsModel(
    models: LocalModelStore(directory: root.appending(path: "text")),
    voiceAssets: VoiceAssets(directory: root.appending(path: "voice")))
  model.readScreenAccess = { false }
  model.readVoiceAccess = { _ in .notDetermined }
  model.requestScreenAccess = { Issue.record("A switch must not ask for Screen Recording") }
  return model
}

@Test(arguments: [false, true], [false, true])
@MainActor func settingsShowOnlyWhatTheFeaturesThatAreOnUse(ai: Bool, copies: Bool) throws {
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  Preferences.setAIEnabled(ai)
  Preferences.setCaptureTextEnabled(copies)
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }

  for (language, voice) in [
    (AppLanguage.thai, false), (.thai, true), (.english, false), (.english, true),
  ] {
    Preferences.setVoice(VoicePreferences(enabled: voice))
    let restoreAppearance = overrideSettingsAppearance(language, mode: .apple)
    defer { restoreAppearance() }
    let model = isolatedSettings(root)
    func ids(_ pane: SettingsPane) -> [SettingsItem.ID] {
      model.groups(for: pane).flatMap(\.items).map(\.id)
    }

    for (pane, item, isOn) in [
      (SettingsPane.voice, SettingsItem.ID.voiceEnabled, voice), (.ai, .ai, ai),
      (.captureText, .captureText, copies),
    ] {
      #expect(model.panes.contains(pane))
      #expect(ids(pane).contains(item) && (ids(pane) == [item]) != isOn, "\(pane)")
      if !isOn {
        let row = try #require(model.groups(for: pane).first?.items.first)
        #expect(!row.title.isEmpty && row.detail?.isEmpty == false, "\(pane)")
      }
    }

    #expect(model.panes.contains(.localModels) == (voice || ai))
    #expect(model.addOns().contains { $0.id == .lomasubModel } == voice)
    #expect(model.addOns().contains { $0.id != .lomasubModel } == ai)

    let shortcuts = ids(.shortcuts)
    for action in ShortcutAction.allCases {
      #expect(model.enabled(action) == Preferences.commandEnabled(action), "\(action)")
      #expect(shortcuts.contains(.shortcut(action)) == model.enabled(action), "\(action)")
    }
    #expect(shortcuts.contains(.voiceShortcut(.hold)) == voice)
    #expect(shortcuts.contains(.reset))
    #expect(model.groups(for: .shortcuts).allSatisfy { !$0.items.isEmpty })

    let permissions = ids(.permissions)
    #expect(permissions.first == .permission)
    #expect(permissions.contains(.screenPermission) == (ai || copies))
    #expect(permissions.contains(.voicePermission(.microphone)) == voice)
    let general = ids(.general)
    #expect(Set(general).isSuperset(of: [.auto, .spelling, .shortcuts, .exceptions, .apps]))
  }
}

@Test(arguments: [AppLanguage.thai, .english])
@MainActor func searchFindsTheSwitchesOfDisabledFeaturesAndNothingElse(language: AppLanguage)
  throws
{
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  Preferences.setVoice(VoicePreferences())
  Preferences.setAIEnabled(false)
  Preferences.setCaptureTextEnabled(false)
  let restoreAppearance = overrideSettingsAppearance(language, mode: .custom)
  defer { restoreAppearance() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = isolatedSettings(root)

  let options = [
    "Lomasub", "ChindaMT", "Push to talk", "Screen Capture", "Microphone permission",
    "Local Models", "Apple Translation",
  ]
  for term in options {
    model.query = term
    #expect(model.matchingPanes.isEmpty, "\(term)")
  }
  for (term, pane, item) in [
    ("Dictation", SettingsPane.voice, SettingsItem.ID.voiceEnabled), ("AI Mode", .ai, .ai),
    ("OCR", .captureText, .captureText), (S.captureTextEnabled.en, .captureText, .captureText),
    (S.spelling.th, .general, .spelling), (S.spelling.en, .general, .spelling),
  ] {
    model.query = term
    model.submitSearch()
    #expect(model.pane == pane && model.reveal == item, "\(term)")
  }

  model.setAI(true)
  model.setVoiceEnabled(true)
  for term in options {
    model.query = term
    #expect(!model.matchingPanes.isEmpty, "\(term)")
  }
}

@Test @MainActor func turningFeaturesOffAndOnKeepsEveryChoice() throws {
  let shortcutKey = "shortcut.\(ShortcutAction.captureText.rawValue)"
  let restore = preserveDefaults(featureKeys + modelPreferenceKeys + [shortcutKey])
  defer { restore() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let voice = VoicePreferences(enabled: true, engine: .lomasub)
  let shortcut = Shortcut(key: 17, flags: [.maskControl, .maskAlternate, .maskCommand])
  Preferences.setVoice(voice)
  turnOn(.ai, .captureText, .check)
  #expect(Preferences.save(shortcut, for: .captureText))
  let model = isolatedSettings(root)
  model.setModelMode(.custom)
  model.setTaskModel(LocalModel.appleID, for: .rewrite)
  let chosen = ModelRoute.allCases.map(model.modelID)
  var changes = 0
  model.onChange = { changes += 1 }

  model.setVoiceEnabled(false)
  model.setAI(false)
  model.setCaptureText(false)
  #expect(changes == 3)
  #expect(OptionalFeature.allCases.allSatisfy { !model.isOn($0) })
  #expect(OptionalFeature.allCases.allSatisfy { !Preferences.featureEnabled($0) })

  let reopened = isolatedSettings(root)
  reopened.setVoiceEnabled(true)
  reopened.setAI(true)
  reopened.setCaptureText(true)
  #expect(Preferences.voice() == voice)
  #expect(Preferences.shortcut(.captureText) == shortcut)
  #expect(reopened.modelMode == .custom && ModelRoute.allCases.map(reopened.modelID) == chosen)
  #expect(OptionalFeature.allCases.allSatisfy { Preferences.featureEnabled($0) })
}

@Test @MainActor func aPageThatLosesItsFeatureLeavesTheHistory() throws {
  let restore = preserveDefaults(featureKeys + modelPreferenceKeys)
  defer { restore() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  Preferences.setVoice(VoicePreferences())
  turnOn(.ai)
  let model = isolatedSettings(root)
  model.setModelMode(.custom)
  model.select(.ai)
  model.navigate(to: .languages)
  model.select(.localModels)

  model.setAI(false)
  #expect(model.pane == .general)
  model.select(.localModels)
  model.navigate(to: .languages)
  model.restore(.localModels)
  #expect(model.pane == .general)
  model.goBack()
  #expect(model.destination == .root(.ai))
  model.goBack()
  #expect(model.pane == .general && !model.canGoBack)

  model.setVoiceEnabled(true)
  model.select(.localModels)
  model.setAI(true)
  model.setAI(false)
  #expect(model.pane == .localModels)
  model.setVoiceEnabled(false)
  #expect(model.pane == .general)
}

@Test @MainActor func permissionPollingFollowsOnlyEnabledFeatures() throws {
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  Preferences.setVoice(VoicePreferences())
  Preferences.setAIEnabled(false)
  Preferences.setCaptureTextEnabled(false)
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = isolatedSettings(root)
  model.readAccess = { .allApps }
  model.readMissingKeyboard = { nil }
  var screenReads = 0
  var voiceReads = 0
  model.readScreenAccess = {
    screenReads += 1
    return false
  }
  model.readVoiceAccess = { _ in
    voiceReads += 1
    return .notDetermined
  }
  model.select(.permissions)
  model.recheck()
  #expect(screenReads == 0 && voiceReads == 0)
  model.setCaptureText(true)
  model.recheck()
  #expect(screenReads > 0 && voiceReads == 0)
  model.setCaptureText(false)
  let afterCapture = screenReads
  model.setVoiceEnabled(true)
  model.recheck()
  #expect(screenReads == afterCapture && voiceReads > 0)
  model.setVoiceEnabled(false)
  let afterVoice = voiceReads
  model.recheck()
  #expect(voiceReads == afterVoice && model.voiceAccess.isEmpty)
  #expect(screenReads == afterCapture)
}

@Test @MainActor func screenRecordingNamesOnlyWhatIsOn() throws {
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  for (ai, copies, text) in [
    (true, false, S.screenPermissionTranslate), (false, true, S.screenPermissionCopy),
    (true, true, S.screenPermissionDetail),
  ] {
    Preferences.setAIEnabled(ai)
    Preferences.setCaptureTextEnabled(copies)
    let model = isolatedSettings(root)
    let row = model.groups(for: .permissions).flatMap(\.items).first { $0.id == .screenPermission }
    #expect(row?.detail == text.s)
  }
}

@Test @MainActor func aDisabledFeatureSaysThatItKeepsItsShortcut() throws {
  let shortcuts = ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(featureKeys + shortcuts)
  defer { restore() }
  for key in shortcuts { UserDefaults.standard.removeObject(forKey: key) }
  Preferences.setVoice(VoicePreferences())
  Preferences.setAIEnabled(false)
  Preferences.setCaptureTextEnabled(false)
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = isolatedSettings(root)
  let taken = Preferences.shortcut(.captureText)
  let before = Preferences.shortcut(.layout)

  model.assign(taken, to: .shortcut(.layout))
  let kept = try #require(model.shortcutError?.message)
  #expect(Preferences.shortcut(.layout) == before)

  model.setCaptureText(true)
  let title = try #require(
    model.groups(for: .shortcuts).flatMap(\.items).first { $0.id == .shortcut(.captureText) }?.title
  )
  model.assign(taken, to: .shortcut(.layout))
  #expect(kept == S.shortcutKept(title))
  #expect(model.shortcutError?.message == S.shortcutTaken(title))
}
