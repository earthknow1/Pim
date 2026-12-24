import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

// None of these tests opens a window or speaks. They check what Pim asks VoiceOver to say.

@Test @MainActor func onlyAProblemInterruptsWhatVoiceOverIsReading() {
  var said: [(text: String, interrupts: Bool)] = []
  let log = MessageLog(announce: { said.append(($0, $1)) })
  log.post("✓ แทนที่แล้ว · กด ⇧⌫ เพื่อคืนข้อความ", .undoable)
  log.post("✓ Restored · ⌃⌥⌘6 to redo", .done)
  log.post("Nothing to undo", .problem)
  #expect(said.map(\.interrupts) == [false, false, true])
  #expect(
    said.map(\.text) == [
      "แทนที่แล้ว, กด Shift Delete เพื่อคืนข้อความ",
      "Restored, Control Option Command 6 to redo", "Nothing to undo",
    ])
  #expect(log.latest?.text == "Nothing to undo")
}

@Test @MainActor func anAnswerIsReadWithTheKeysThatUseIt() {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  let shortcut = ShortcutAction.translation.defaultShortcut
  Preferences.setLanguage(.english)
  #expect(
    Announcement.answer("Send the report", for: .translation, use: .replace, shortcut: shortcut)
      == "Translation ready. Send the report. Press Control Option Command 8 again to replace the "
      + "text. Press Control F6 to go to the result.")
  Preferences.setLanguage(.thai)
  #expect(
    Announcement.answer("Send the report.", for: .rewrite, use: .copy, shortcut: shortcut)
      == "ข้อความที่เรียบเรียงใหม่พร้อมแล้ว. Send the report. กด Control Option Command 8 อีกครั้งเพื่อคัดลอก. "
      + "กด Control F6 เพื่อเข้าไปในหน้าต่างผลลัพธ์.")
  // A long answer is read in its panel. A shortcut that is off is not offered.
  let long = String(repeating: "ยาว", count: 100)
  #expect(
    Announcement.answer(long, for: .translation, use: .replace, entry: nil) == "คำแปลพร้อมแล้ว.")
  // Control-F6 leads to the result only. Quick Actions has its own shortcut.
  Preferences.setLanguage(.english)
  #expect(
    Announcement.answer("Done!", for: .rewrite, entry: .quickActions(shortcut))
      == "Rewrite ready. Done! Press Control Option Command 8 to go back to Quick Actions.")
  #expect(
    Announcement.answer("Done!", for: .rewrite, entry: .quickActions(.unassigned))
      == "Rewrite ready. Done!")
}

@Test @MainActor func theChooserNamesItsKeysAndAMissingLanguage() {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    let chooser = Announcement.chooser(.rewrite, needsTarget: false)
    #expect(chooser.contains(ShortcutAction.rewrite.title))
    #expect(chooser.contains("Return") && chooser.contains("Tab"))
    let blocked = Announcement.chooser(.translation, needsTarget: true)
    #expect(blocked.contains("Tab") && !blocked.contains("Return"))
  }
}
