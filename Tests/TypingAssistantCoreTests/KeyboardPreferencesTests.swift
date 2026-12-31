import Foundation
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@MainActor @Test func keyboardReadsPimCorrectionOptions() throws {
  let name = TestSettings.suite("PimKeyboardTests")
  let store = try #require(UserDefaults(suiteName: name))
  defer { store.removePersistentDomain(forName: name) }
  let app = "test.editor"
  func options() -> KeyboardPreferences { .init(bundle: app, defaults: store) }
  #expect(options().mode == .suggest)
  #expect(options().spelling.isEmpty)

  store.set(false, forKey: LabsRecord.switchKey)
  #expect(options().mode == nil)
  store.set(true, forKey: LabsRecord.englishSpellingKey)
  #expect(options().spelling == [.english])
  store.set(true, forKey: LabsRecord.spellingKey)
  #expect(options().spelling == [.thai, .english])
  Preferences.setAutoMode(true, defaults: store)
  #expect(options().mode == .auto)
  let words = LayoutExceptions.standard.subtracting(["df"]).union(["example"])
  Preferences.setExceptionWords(words, defaults: store)
  #expect(options().exceptions.words == words)

  Preferences.setAppMode(.manual, for: app, defaults: store)
  #expect(options().mode == nil)
  #expect(options().spelling.isEmpty)
  Preferences.setAppMode(.auto, for: app, defaults: store)
  Preferences.setAutoMode(false, defaults: store)
  #expect(options().mode == .auto)
  Preferences.setAssistantEnabled(false, for: app, defaults: store)
  #expect(!options().enabled)
  #expect(options().mode == nil)
  #expect(options().spelling.isEmpty)
}

@MainActor @Test func keyboardRespectsPersonalShortcutsAndExistingOwners() throws {
  let name = TestSettings.suite("PimKeyboardTests")
  let store = try #require(UserDefaults(suiteName: name))
  defer { store.removePersistentDomain(forName: name) }
  func shortcuts() -> TypingShortcuts {
    KeyboardPreferences(bundle: nil, defaults: store).shortcuts
  }
  #expect(shortcuts().correct == Preferences.shortcut(.layout, defaults: store))
  #expect(shortcuts().undo == Preferences.shortcut(.undo, defaults: store))
  let custom = Shortcut(key: 40, flags: [.maskAlternate, .maskControl])
  try #require(Preferences.save(custom, for: .layout, defaults: store))
  #expect(shortcuts().correct == custom)
  try #require(Preferences.save(.unassigned, for: .layout, defaults: store))
  #expect(shortcuts().correct == .unassigned)
  try #require(
    Preferences.save(Shortcut(key: 57, flags: .maskShift), for: .layout, defaults: store))
  #expect(shortcuts().correct == ShortcutAction.layout.defaultShortcut)
  var voice = VoicePreferences()
  voice.shortcuts.hold = ShortcutAction.layout.defaultShortcut
  Preferences.setVoice(voice, defaults: store)
  #expect(shortcuts().correct == .unassigned)
  store.set(
    try JSONEncoder().encode(ShortcutAction.undo.defaultShortcut), forKey: "shortcut.rewrite")
  #expect(shortcuts().undo == .unassigned)
  #expect(shortcuts().undo == Preferences.shortcut(.undo, defaults: store))
}
