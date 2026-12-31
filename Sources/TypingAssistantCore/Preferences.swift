import Foundation

package struct KeyboardPreferences: Sendable {
  package static let domain = "dev.earthknow.TypingAssistant"
  package static let suggestKey = "labsSuggestions"
  package static let thaiKey = "labsThaiSpelling"
  package static let englishKey = "labsEnglishSpelling"

  package let enabled: Bool
  package let mode: DetectionMode?
  package let spelling: Set<SpellingLanguage>
  package let exceptions: LayoutExceptions
  package let shortcuts: TypingShortcuts

  @MainActor private static let shared = UserDefaults(suiteName: domain)

  @MainActor package static func current(for bundle: String?) -> Self? {
    shared.map { Self(bundle: bundle, defaults: $0) }
  }

  package init(bundle: String?, defaults: UserDefaults) {
    let app = bundle ?? ""
    enabled = defaults.dictionary(forKey: "appOverrides")?[app] as? Bool != false
    let override = defaults.dictionary(forKey: "appModes")?[app] as? String
    exceptions = Self.exceptions(defaults)
    shortcuts = TypingShortcuts(defaults: defaults)
    guard enabled, override != "Manual" else {
      mode = nil
      spelling = []
      return
    }
    if override == "Auto" || defaults.string(forKey: "layoutMode") == "Auto" {
      mode = .auto
    } else {
      mode = defaults.object(forKey: Self.suggestKey) as? Bool == false ? nil : .suggest
    }
    var languages = Set<SpellingLanguage>()
    if defaults.bool(forKey: Self.thaiKey) { languages.insert(.thai) }
    if defaults.bool(forKey: Self.englishKey) { languages.insert(.english) }
    spelling = languages
  }

  package static func exceptions(_ defaults: UserDefaults) -> LayoutExceptions {
    let record = defaults.dictionary(forKey: "layoutExceptions")
    var words = LayoutExceptions.standard
    if let changes = record as? [String: [String]] {
      words.subtract(changes["removed"] ?? [])
      words.formUnion(changes["added"] ?? [])
    } else if let added = record?["added"] as? [String] {
      let normalized = added.map(LayoutExceptions.normalized)
      if normalized.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }) {
        words.formUnion(normalized)
      }
    }
    return LayoutExceptions(words: words)
  }
}

extension ShortcutID {
  package func saved(in defaults: UserDefaults) -> KeyboardShortcut? {
    guard let data = defaults.data(forKey: "shortcut.\(rawValue)") else { return nil }
    return try? JSONDecoder().decode(KeyboardShortcut.self, from: data)
  }
}

package struct ShortcutBindings {
  private let saved: [ShortcutID: KeyboardShortcut]
  private let voice: Voice.Keys?

  private struct Voice: Decodable {
    struct Keys: Decodable {
      let hold, twice, single: KeyboardShortcut
    }
    let shortcuts: Keys
  }

  package init(_ defaults: UserDefaults) {
    saved = Dictionary(
      uniqueKeysWithValues: ShortcutID.allCases.compactMap { action in
        action.saved(in: defaults).map { (action, $0) }
      })
    voice = defaults.data(forKey: "voice").flatMap {
      try? JSONDecoder().decode(Voice.self, from: $0).shortcuts
    }
  }

  package func shortcut(_ action: ShortcutID) -> KeyboardShortcut {
    saved[action] ?? availableDefault(action)
  }

  private func availableDefault(_ action: ShortcutID) -> KeyboardShortcut {
    let key = action.defaultShortcut
    if saved.values.contains(key) || voice?.hold == key || voice?.twice == key
      || voice?.single == key
    {
      return .unassigned
    }
    return key
  }

  // Modifier-only presses do not produce an IMK keyDown. The language toggle stays reserved.
  func keyboardShortcut(_ action: ShortcutID) -> KeyboardShortcut {
    let key = shortcut(action)
    if (54...63).contains(key.key) || key == TypingShortcuts.switchLanguage {
      return availableDefault(action)
    }
    return key
  }
}

package struct TypingShortcuts: Equatable, Sendable {
  package static let switchLanguage = KeyboardShortcut(
    key: 49, flags: [.maskAlternate, .maskShift])
  package let correct: KeyboardShortcut
  package let undo: KeyboardShortcut

  package init(defaults: UserDefaults? = nil) {
    let bindings = defaults.map(ShortcutBindings.init)
    correct = bindings?.keyboardShortcut(.layout) ?? ShortcutID.layout.defaultShortcut
    undo = bindings?.keyboardShortcut(.undo) ?? ShortcutID.undo.defaultShortcut
  }
}
