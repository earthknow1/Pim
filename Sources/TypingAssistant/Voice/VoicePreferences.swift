import Foundation
import TypingAssistantCore

enum VoiceEngine: String, Codable, CaseIterable, Sendable { case apple, lomasub }

enum VoiceLanguage: String, Codable, CaseIterable, Sendable { case system, thai, english }

enum VoiceGesture: String, CaseIterable, Sendable { case hold, twice, single }

extension Shortcut {
  static let fn = Shortcut(key: 63, flags: [])
  static let rightOption = Shortcut(key: 61, flags: [])
  static let rightControl = Shortcut(key: 62, flags: [])

  var isVoiceBinding: Bool {
    if [.fn, .rightOption, .rightControl, .unassigned].contains(self) { return true }
    return modifiers != 0 && !(54...63).contains(key) && ![36, 53, 76].contains(key)
  }
}

struct VoiceShortcuts: Codable, Equatable, Sendable {
  var hold = Shortcut.fn
  var twice = Shortcut.fn
  var single = Shortcut.unassigned
  var followsHold = true

  subscript(_ gesture: VoiceGesture) -> Shortcut {
    switch gesture {
    case .hold: hold
    case .twice: twice
    case .single: single
    }
  }

  func contains(_ key: Shortcut) -> Bool {
    key != .unassigned && VoiceGesture.allCases.contains { self[$0] == key }
  }
}

struct VoicePreferences: Codable, Equatable, Sendable {
  var enabled = false
  var engine = VoiceEngine.apple
  var language = VoiceLanguage.system
  var microphoneID: String?
  var shortcuts = VoiceShortcuts()
}

extension Preferences {
  static let voiceModelNameKey = "showVoiceModelName"

  static func showsVoiceModelName(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: voiceModelNameKey)
  }

  static func voice(defaults: UserDefaults = .standard) -> VoicePreferences {
    guard let data = defaults.data(forKey: "voice"),
      let value = try? JSONDecoder().decode(VoicePreferences.self, from: data)
    else { return VoicePreferences() }
    return value
  }

  static func setVoice(_ value: VoicePreferences, defaults: UserDefaults = .standard) {
    defaults.set(try? JSONEncoder().encode(value), forKey: "voice")
  }

  static func saveVoiceShortcut(_ key: Shortcut, for gesture: VoiceGesture) -> Bool {
    guard key.isVoiceBinding,
      key == .unassigned || !ShortcutAction.allCases.contains(where: { shortcut($0) == key })
    else { return false }
    var value = voice()
    switch gesture {
    case .hold:
      value.shortcuts.hold = key
      if key == .unassigned { value.shortcuts.followsHold = false }
      if value.shortcuts.followsHold { value.shortcuts.twice = key }
    case .twice:
      value.shortcuts.twice = key
      value.shortcuts.followsHold = key != .unassigned && key == value.shortcuts.hold
    case .single:
      value.shortcuts.single = key
    }
    guard value.shortcuts.single == .unassigned || value.shortcuts.single != value.shortcuts.twice
    else { return false }
    setVoice(value)
    return true
  }
}
