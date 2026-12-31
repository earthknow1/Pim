import AppKit
import Testing

@testable import TypingAssistant

@Test @MainActor func voiceEngineLabelIsOptInAcrossLaunches() throws {
  let domain = TestSettings.suite("VoiceModelLabel")
  let defaults = try #require(UserDefaults(suiteName: domain))
  defer { defaults.removePersistentDomain(forName: domain) }
  let apple = VoiceStatus(engine: .apple, phase: .listening)
  #expect(apple.modelLabel(defaults: defaults) == nil)
  let previous = VoicePreferences(enabled: true, engine: .lomasub)
  Preferences.setVoice(previous, defaults: defaults)
  defaults.set(true, forKey: Preferences.showModelNameKey)
  Preferences.migrateDefaults(defaults: defaults)
  for choice in [nil, true, false] as [Bool?] {
    if let choice { defaults.set(choice, forKey: Preferences.voiceModelNameKey) }
    for _ in 0..<2 {
      let opened = try #require(UserDefaults(suiteName: domain))
      Preferences.migrateDefaults(defaults: opened)
      let voice = Preferences.voice(defaults: opened)
      #expect(voice == previous && Preferences.showsModelName(defaults: opened))
      let status = VoiceStatus(engine: voice.engine, phase: .listening)
      if choice == true {
        #expect(status.modelLabel(defaults: opened)?.contains("Lomasub") == true)
        #expect(apple.modelLabel(defaults: opened)?.contains("Apple Speech") == true)
      } else {
        #expect(status.modelLabel(defaults: opened) == nil)
      }
    }
  }
}

@Test @MainActor func voiceSettingsPersistAndStayIndependentOfAI() throws {
  let domain = TestSettings.suite("VoiceSettings")
  let defaults = try #require(UserDefaults(suiteName: domain))
  defer { defaults.removePersistentDomain(forName: domain) }

  let initial = Preferences.voice(defaults: defaults)
  #expect(!initial.enabled)
  #expect(initial.engine == .apple)
  #expect(initial.language == .system)
  #expect(initial.microphoneID == nil)
  #expect(initial.shortcuts.hold == Shortcut(key: 63, flags: []))
  #expect(initial.shortcuts.twice == Shortcut(key: 63, flags: []))
  #expect(initial.shortcuts.single == .unassigned)

  Preferences.setAIEnabled(false, defaults: defaults)
  Preferences.migrateDefaults(defaults: defaults)
  #expect(Preferences.voice(defaults: defaults) == initial)
  var chosen = initial
  chosen.enabled = true
  chosen.engine = .lomasub
  chosen.language = .thai
  chosen.microphoneID = "test-microphone"
  Preferences.setVoice(chosen, defaults: defaults)
  let reopened = try #require(UserDefaults(suiteName: domain))
  Preferences.migrateDefaults(defaults: reopened)
  #expect(Preferences.voice(defaults: reopened) == chosen)
  #expect(!Preferences.aiEnabled(defaults: reopened))
}

@Test @MainActor func voiceShortcutChangesRejectAmbiguityAndRespectOtherCommands() {
  let keys = ["voice"] + ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(keys)
  defer { restore() }
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }

  let rightOption = Shortcut(key: 61, flags: [])
  let rightControl = Shortcut(key: 62, flags: [])
  let custom = Shortcut(key: 2, flags: [.maskControl, .maskShift])
  #expect(Preferences.saveVoiceShortcut(rightOption, for: .hold))
  #expect(Preferences.voice().shortcuts.twice == rightOption)
  #expect(!Preferences.saveVoiceShortcut(rightOption, for: .single))
  #expect(Preferences.saveVoiceShortcut(rightControl, for: .twice))
  #expect(Preferences.saveVoiceShortcut(custom, for: .single))
  #expect(Preferences.saveVoiceShortcut(.unassigned, for: .hold))
  #expect(Preferences.voice().shortcuts.twice == rightControl)
  #expect(!Preferences.save(custom, for: .rewrite))
  #expect(!Preferences.saveVoiceShortcut(Preferences.shortcut(.layout), for: .single))
  #expect(!Preferences.saveVoiceShortcut(Shortcut(key: 8, flags: []), for: .single))
  #expect(!Preferences.saveVoiceShortcut(Shortcut(key: 36, flags: .maskCommand), for: .single))
  #expect(Preferences.voice().shortcuts.single == custom)
  #expect(Preferences.saveVoiceShortcut(.unassigned, for: .single))
  #expect(Preferences.save(custom, for: .rewrite))
  #expect(!Preferences.saveVoiceShortcut(custom, for: .twice))
}

@Test @MainActor func dictationAndWritingHaveIndependentSearchableSettings() throws {
  let restore = preserveDefaults(["appLanguage"] + featureKeys)
  defer { restore() }
  Preferences.setVoice(VoicePreferences())
  Preferences.setAIEnabled(false)
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    let settings = SettingsModel()
    #expect(
      SettingsPane.allCases.map(\.rawValue) == [
        "general", "voice", "ai", "captureText", "localModels", "shortcuts", "permissions", "labs",
      ])
    #expect(!settings.panes.contains(.localModels))
    for name in ["Lomasub", "Push to talk", "Microphone permission"] {
      settings.query = name
      #expect(settings.matchingPanes.isEmpty, "\(language) \(name)")
    }
    settings.query = "Dictation"
    settings.submitSearch()
    #expect(settings.pane == .voice && settings.reveal == .voiceEnabled)
    #expect(settings.groups(for: .voice).flatMap(\.items).map(\.id) == [.voiceEnabled])
    settings.setVoiceEnabled(true)
    defer { settings.setVoiceEnabled(false) }
    #expect(settings.panes.contains(.localModels))
    #expect(!settings.groups(for: .general).flatMap(\.items).contains { $0.id == .ai })
    #expect(settings.groups(for: .ai).flatMap(\.items).contains { $0.id == .ai })
    settings.query = "Lomasub"
    settings.submitSearch()
    #expect(settings.pane.rawValue == "voice")
    #expect(settings.reveal?.rowID == "row.voice.engine")
    settings.query = "AI Mode"
    settings.submitSearch()
    #expect(settings.pane == .ai && settings.reveal == .ai)
    settings.query = "Fn"
    settings.submitSearch()
    #expect(settings.pane == .shortcuts)
    #expect(settings.reveal?.rowID == "row.voice.hold")
  }
}

@MainActor func voiceChoicesStayIndependentOfWriting() throws {
  let restore = preserveDefaults([
    "voice", "appLanguage", "aiEnabled", Preferences.voiceModelNameKey,
  ])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: Preferences.voiceModelNameKey)
  Preferences.setVoice(VoicePreferences())
  Preferences.setLanguage(.english)
  Preferences.setAIEnabled(false)
  let fixture = SettingsFixture()
  defer { fixture.window.close() }

  try fixture.select(.voice)
  fixture.settings.model.appleDictationUsesDoubleFn = true
  fixture.settle()
  #expect(try fixture.tree().find("voice.doubleFnWarning") == nil)
  #expect(try fixture.tree().find("voice.engine") == nil)
  try fixture.press("voice.enabled")
  #expect(Preferences.voice().enabled && !Preferences.aiEnabled())
  let page = try fixture.tree()
  #expect(page.find("voice.engine")?.value == "Apple Speech")
  #expect(page.find("voice.modelName")?.value == "0")
  try fixture.press("voice.modelName")
  #expect(Preferences.showsVoiceModelName() && !Preferences.aiEnabled())
  try fixture.press("voice.modelName")
  #expect(!Preferences.showsVoiceModelName())
  #expect(page.find("voice.doubleFnWarning") != nil)
  fixture.settings.model.appleDictationUsesDoubleFn = false
  fixture.settle()
  #expect(try fixture.tree().find("voice.doubleFnWarning") == nil)
  #expect(page.find("voice.microphone")?.value == "System default")
  #expect(page.find("voice.assets.download") == nil)
  try fixture.chooseMenu("Thai", in: "voice.language")
  #expect(Preferences.voice().language == .thai)
  try fixture.chooseMenu("Lomasub MLX INT8", in: "voice.engine")
  #expect(Preferences.voice().engine == .lomasub)
  let lomasub = try fixture.tree()
  #expect(lomasub.find("voice.language") == nil)
  #expect(lomasub.find("row.voice.assets") != nil)
  #expect(lomasub.find("voice.assets.cancel") == nil)
  try fixture.chooseMenu("Apple Speech", in: "voice.engine")
  #expect(try fixture.tree().find("voice.language")?.value == "Thai")
  #expect(Preferences.voice().engine == .apple)
  try fixture.press("voice.shortcuts")
  #expect(fixture.settings.model.pane == .shortcuts)
}

@MainActor func voiceKeysCanBeRecordedWithoutChangingOrdinaryShortcuts() throws {
  let saved = preserveDefaults(
    ["voice", "appLanguage", "aiEnabled"]
      + ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" })
  defer { saved() }
  Preferences.setLanguage(.english)
  Preferences.setAIEnabled(false)
  for action in ShortcutAction.allCases {
    UserDefaults.standard.removeObject(forKey: "shortcut.\(action.rawValue)")
  }
  Preferences.setVoice(VoicePreferences(enabled: true, engine: .lomasub))
  let fixture = SettingsFixture()
  defer { fixture.window.close() }
  fixture.settings.model.appleDictationUsesDoubleFn = true
  try fixture.select(.voice)
  #expect(
    try fixture.tree().find("voice.doubleFnWarning")?.name.contains("Apple Dictation") == true)
  try fixture.select(.shortcuts)
  #expect(try fixture.tree().find("voice.doubleFnWarning")?.name.contains("Fn") == true)
  #expect(try fixture.tree().find("voice.keyboardSettings") != nil)
  try fixture.chooseMenu("Record Shortcut…", in: "voice.shortcut.single")
  #expect(Preferences.isRecording)
  fixture.key(51, modifiers: .shift)
  #expect(Preferences.isRecording)
  #expect(try fixture.tree().find("shortcut.error") != nil)
  fixture.key(2, modifiers: [.control, .shift])
  #expect(!Preferences.isRecording)
  #expect(
    Preferences.voice().shortcuts.single == Shortcut(key: 2, flags: [.maskControl, .maskShift]))
  #expect(try fixture.tree().find("voice.shortcut.single")?.value == "⌃⇧D")
  try fixture.chooseMenu("Record Shortcut…", in: "voice.shortcut.hold")
  fixture.key(53)
  #expect(!Preferences.isRecording && Preferences.voice().shortcuts.hold == .fn)
  try fixture.chooseMenu("Right Option", in: "voice.shortcut.hold")
  #expect(Preferences.voice().shortcuts.twice == .rightOption)
  #expect(try fixture.tree().find("voice.doubleFnWarning") == nil)
  try fixture.chooseMenu("Right Control", in: "voice.shortcut.twice")
  #expect(Preferences.voice().shortcuts.twice == .rightControl)
  // Returning from a native menu can refresh the host's Dictation preference.
  fixture.settings.model.appleDictationUsesDoubleFn = true
  fixture.settings.model.resetShortcuts()
  #expect(Preferences.voice().shortcuts == VoiceShortcuts())
  _ = try fixture.waitForControl("voice.doubleFnWarning")
  #expect(Preferences.voice().enabled && Preferences.voice().engine == .lomasub)
  #expect(Preferences.shortcut(.layout) == Shortcut(key: 51, flags: .maskShift))
}
