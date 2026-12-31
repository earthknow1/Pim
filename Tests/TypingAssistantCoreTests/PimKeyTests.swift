import AppKit
import Carbon
import Testing
import TypingAssistantCore

@testable import PimKeyboard

private func key(
  _ code: Int, _ flags: NSEvent.ModifierFlags = [], in layout: KeyboardLayout = .english
) -> PimKey {
  PimKey(code: UInt16(code), flags: flags, layout: layout, table: testKeyTable)
}

@Test func keyboardMapsPhysicalKeysInBothDirections() {
  let keys = [37, 41, 16, 37, 3, 32, 28, 34, 16, 33]
  let thai = "สวัสดีครับ".unicodeScalars.map { PimKey.type(String($0)) }
  let english = "l;ylfu8iy[".map { PimKey.type(String($0)) }
  #expect(keys.map { key($0, in: .thai) } == thai)
  #expect(keys.map { key($0) } == english)
  #expect(key(kVK_ANSI_Period, in: .thai) == .type("ใ"))
  #expect(key(kVK_ANSI_A, .shift) == .type("A"))
  #expect(key(kVK_ANSI_2, .shift) == .type("@"))
  #expect(PimKey(code: 0, flags: [], layout: .thai, table: nil) == .pass)
}

@Test func keyboardForwardsHostCommandsWithoutSynthesizingReturn() {
  for code in [
    kVK_Tab, kVK_Escape, kVK_ForwardDelete, kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow,
    kVK_RightArrow,
  ] {
    #expect(key(code) == .pass)
    #expect(key(code, .shift) == .pass)
  }
  // The word may change first, and then the app gets the key as it is.
  for code in [kVK_Return, kVK_ANSI_KeypadEnter] {
    #expect(key(code) == .enter && key(code, .shift) == .enter)
    #expect(key(code, .numericPad) == .enter)
    #expect(key(code, .command) == .pass && key(code, .option) == .pass)
  }
  #expect(key(kVK_ANSI_V, .command) == .pass)
  #expect(key(kVK_ANSI_Z, .command) == .pass)
  #expect(key(kVK_Space, .control) == .pass)
  #expect(key(kVK_ANSI_E, .option) == .pass)
  #expect(key(kVK_Delete, .option) == .pass)
  #expect(key(kVK_Space) == .space)
  #expect(key(kVK_Space, [.option, .shift]) == .toggleLanguage)
  #expect(key(kVK_Delete) == .backspace)
  #expect(key(kVK_Delete, .shift) == .correct)
  #expect(key(kVK_ANSI_6, [.control, .command, .option]) == .undo)
}

@Test func keyboardUsesReboundAndDisabledShortcuts() throws {
  let suite = TestSettings.suite("PimKeyTests")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let custom = KeyboardShortcut(key: Int64(kVK_ANSI_K), flags: [.maskControl, .maskAlternate])
  defaults.set(try JSONEncoder().encode(custom), forKey: "shortcut.layout")
  defaults.set(try JSONEncoder().encode(KeyboardShortcut.unassigned), forKey: "shortcut.undo")
  func press(_ code: Int, _ flags: NSEvent.ModifierFlags) -> PimKey {
    PimKey(
      code: UInt16(code), flags: flags, layout: .english, table: testKeyTable,
      shortcuts: TypingShortcuts(defaults: defaults))
  }
  #expect(press(kVK_ANSI_K, [.control, .option]) == .correct)
  #expect(press(kVK_ANSI_K, [.capsLock, .control, .option]) == .correct)
  #expect(press(kVK_ANSI_K, [.control, .option, .shift]) == .pass)
  #expect(press(kVK_ANSI_6, [.control, .command, .option]) == .pass)
  #expect(press(kVK_Delete, .shift) == .pass)
  defaults.set(try JSONEncoder().encode(KeyboardShortcut.unassigned), forKey: "shortcut.layout")
  defaults.set(try JSONEncoder().encode(custom), forKey: "shortcut.undo")
  #expect(press(kVK_ANSI_K, [.control, .option]) == .undo)
  #expect(press(kVK_Delete, .shift) == .pass)
  defaults.set(try JSONEncoder().encode(TypingShortcuts.switchLanguage), forKey: "shortcut.layout")
  #expect(press(kVK_Space, [.shift, .option]) == .toggleLanguage)
  #expect(press(kVK_Delete, .shift) == .correct)
}
