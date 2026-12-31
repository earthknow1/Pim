import AppKit
import TypingAssistantCore

/// What VoiceOver is asked to say. VoiceOver drops it while its cursor is in another app, so a
/// posted announcement is no proof that anyone heard it. Never pass text from a secure field here.
@MainActor enum Announcement {
  /// About fifteen seconds of speech. A longer answer is read in its panel instead.
  static let longestSpokenAnswer = 200

  private static let keyNames: [Character: String] = [
    "⌃": "Control", "⌥": "Option", "⇧": "Shift", "⌘": "Command", "⌫": "Delete", "↩": "Return",
    "⇥": "Tab", "␣": "Space", "⎋": "Escape", "⇪": "Caps Lock", "←": "Left Arrow",
    "→": "Right Arrow", "↑": "Up Arrow", "↓": "Down Arrow",
  ]

  /// Speech voices skip or misread key symbols, the check mark and the middle dot of a notice.
  static func spoken(_ notice: String) -> String {
    var text = ""
    var afterKey = false
    for character in notice where character != "✓" {
      let name = keyNames[character]
      if name != nil || afterKey, character != " ", let last = text.last, last != " " {
        text += " "
      }
      text += name ?? String(character)
      afterKey = name != nil
    }
    return text.replacing(" · ", with: ", ").trimmingCharacters(in: .whitespaces)
  }

  static func progress(_ action: ShortcutAction) -> String {
    switch action {
    case .translation: Localized("กำลังแปล", "Translating").s
    case .check: Localized("กำลังตรวจ", "Checking").s
    default: Localized("กำลังเรียบเรียงใหม่", "Rewriting").s
    }
  }

  static var reading: String {
    Localized("กำลังอ่านข้อความจากรูป", "Reading text from the image").s
  }

  /// The hint on the overlay is only drawn.
  static func capture(copying: Bool) -> String {
    copying
      ? Localized(
        "คัดลอกข้อความจากหน้าจอ กด Return เพื่ออ่านหน้าต่างที่ใช้อยู่ ลากเมาส์ครอบข้อความ หรือกด Escape เพื่อยกเลิก",
        "Capture text. Press Return to read the window in front, drag over the text with the pointer, or press Escape to cancel."
      ).s
      : Localized(
        "แปลจากหน้าจอ กด Return เพื่ออ่านหน้าต่างที่ใช้อยู่ ลากเมาส์ครอบข้อความ หรือกด Escape เพื่อยกเลิก",
        "Translate from the screen. Press Return to read the window in front, drag over the text with the pointer, or press Escape to cancel."
      ).s
  }

  /// Why Return read nothing. Drawn on the overlay, and said with VoiceOver.
  static func noCapture(isCovered: Bool) -> String {
    isCovered
      ? Localized(
        "มีอย่างอื่นบังหน้าต่างนี้อยู่ กด Escape แล้วย้ายหน้าต่างที่บังออก หรือลากกรอบเอง",
        "Something covers this window. Press Escape and move it away, or drag over the text yourself."
      ).s
      : Localized(
        "Pim ไม่แน่ใจว่าหน้าต่างไหนอยู่หน้าสุด กด Escape แล้วขยับหน้าต่างก่อนลองใหม่ หรือลากกรอบเอง",
        "Pim can’t tell which window is in front. Press Escape and move the window before you try again, or drag over the text yourself."
      ).s
  }

  /// The chooser leaves the keyboard in the other app, so its keys have to be said.
  static func chooser(_ action: ShortcutAction, needsTarget: Bool) -> String {
    if needsTarget {
      return Localized(
        "ยังแปลไม่ได้ กด Tab แล้วเลือกภาษาปลายทางในเมนู To",
        "Choose a language first. Press Tab, then open the To menu."
      ).s
    }
    return Localized(
      "คำสั่งด่วน เลือก%@อยู่ กดลูกศรซ้ายหรือขวาเพื่อเปลี่ยน กด Return เพื่อสั่ง กด Tab เพื่อเลือกน้ำเสียงและภาษา",
      "Quick Actions, %@. Left or Right Arrow to change, Return to run, Tab for tone and language."
    )(action.title)
  }

  /// How the keyboard gets into the panel that shows an answer.
  enum Entry {
    case result
    case quickActions(Shortcut)

    @MainActor var hint: String? {
      switch self {
      case .result:
        Localized(
          "กด Control F6 เพื่อเข้าไปในหน้าต่างผลลัพธ์", "Press Control F6 to go to the result"
        ).s
      case .quickActions(.unassigned): nil
      case .quickActions(let shortcut):
        spoken(
          Localized("กด %@ เพื่อกลับไปที่คำสั่งด่วน", "Press %@ to go back to Quick Actions")(
            shortcut.title))
      }
    }
  }

  static func ready(_ action: ShortcutAction) -> String {
    switch action {
    case .translation: Localized("คำแปลพร้อมแล้ว", "Translation ready").s
    case .check: Localized("ตรวจเสร็จแล้ว", "Check ready").s
    default: Localized("ข้อความที่เรียบเรียงใหม่พร้อมแล้ว", "Rewrite ready").s
    }
  }

  /// An answer waits in a panel the keyboard is not in, so say what can be done with it.
  static func answer(
    _ text: String, for action: ShortcutAction, use: CommandSession.ResultUse? = nil,
    shortcut: Shortcut = .unassigned, entry: Entry? = .result
  ) -> String {
    var parts = [ready(action)]
    if text.count <= longestSpokenAnswer { parts.append(text) }
    if let use, shortcut != .unassigned {
      let hint =
        use == .replace
        ? Localized("กด %@ อีกครั้งเพื่อแทนที่ข้อความเดิม", "Press %@ again to replace the text")
        : Localized("กด %@ อีกครั้งเพื่อคัดลอก", "Press %@ again to copy it")
      parts.append(spoken(hint(shortcut.title)))
    }
    if let hint = entry?.hint { parts.append(hint) }
    return sentences(parts)
  }

  private static func sentences(_ parts: [String]) -> String {
    parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .map { part in
        part.last.map { ".!?…ฯๆ".contains($0) } == true ? part : part + "."
      }.joined(separator: " ")
  }

  static func post(_ text: String, interrupts: Bool) {
    guard let app = NSApp, !text.isEmpty else { return }
    let priority: NSAccessibilityPriorityLevel = interrupts ? .high : .medium
    NSAccessibility.post(
      element: app.mainWindow ?? app, notification: .announcementRequested,
      userInfo: [.announcement: text, .priority: priority.rawValue])
  }
}
