import CoreGraphics
import Foundation

package enum ShortcutID: String, CaseIterable, Sendable {
  case layout, undo, quickActions, rewrite, translation, check, screenshot, captureText

  package var defaultShortcut: KeyboardShortcut {
    switch self {
    case .layout: KeyboardShortcut(key: 51, flags: .maskShift)
    case .undo: .controlOptionCommand(22)
    case .screenshot: .controlOptionCommand(23)
    case .captureText: .controlOptionCommand(26)
    case .translation: .controlOptionCommand(28)
    case .rewrite: .controlOptionCommand(25)
    case .quickActions: .controlOptionCommand(29)
    // An option that is off at first must not take a key from another app.
    case .check: .unassigned
    }
  }
}

package struct KeyboardShortcut: Codable, Equatable, Sendable {
  package static let unassigned = KeyboardShortcut(key: -1, flags: [])
  package static func controlOptionCommand(_ key: Int64) -> KeyboardShortcut {
    KeyboardShortcut(key: key, flags: [.maskControl, .maskAlternate, .maskCommand])
  }

  package let key: Int64
  package let modifiers: UInt64
  package static let modifierMask: CGEventFlags = [
    .maskControl, .maskAlternate, .maskCommand, .maskShift,
  ]

  package init(key: Int64, flags: CGEventFlags) {
    self.key = key
    modifiers = flags.intersection(Self.modifierMask).rawValue
  }

  package func label(thai: Bool) -> String {
    if self == .unassigned { return "—" }
    let flags = CGEventFlags(rawValue: modifiers)
    let prefix = [
      (CGEventFlags.maskControl, "⌃"), (.maskAlternate, "⌥"),
      (.maskShift, "⇧"), (.maskCommand, "⌘"),
    ]
    .filter { flags.contains($0.0) }.map(\.1).joined()
    return prefix + (keyName ?? (thai ? "ปุ่ม \(key)" : "Key \(key)"))
  }

  package var keyName: String? {
    let names: [Int64: String] = [
      0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
      11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3",
      21: "4",
      22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O",
      32: "U",
      33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
      42: "\\",
      43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "␣", 50: "`", 51: "⌫",
      53: "⎋", 57: "⇪", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
    return names[key]
  }
}
