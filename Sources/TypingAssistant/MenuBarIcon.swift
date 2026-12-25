import AppKit
import TypingAssistantCore

extension CaptureText.Status {
  @MainActor var title: String {
    switch self {
    case .reading: Localized("กำลังอ่าน…", "Reading…").s
    case .copied: Localized("คัดลอกแล้ว", "Copied").s
    case .noText: Localized("ไม่พบข้อความ", "No text found").s
    case .permissionDenied: Localized("ต้องขอสิทธิ์", "Access needed").s
    case .readFailed: Localized("อ่านไม่ได้", "Couldn’t read").s
    case .windowChanged, .busy: Localized("ลองอีกครั้ง", "Try again").s
    case .changed: Localized("ไม่ได้คัดลอกจากจอ", "Text not copied").s
    case .copyFailed: Localized("คัดลอกไม่ได้", "Copy failed").s
    }
  }

  @MainActor var help: String {
    switch self {
    case .reading:
      Localized("กำลังอ่านข้อความ กด Esc เพื่อยกเลิก", "Reading text. Press Esc to cancel.").s
    case .copied:
      Localized("คัดลอกข้อความจากหน้าจอแล้ว", "Screen text copied to the clipboard.").s
    case .permissionDenied:
      Localized(
        "อนุญาตให้ Pim บันทึกหน้าจอในการตั้งค่าระบบ",
        "Allow Screen Recording for Pim in System Settings."
      ).s
    case .changed:
      Localized(
        "ไม่ได้คัดลอกข้อความจากหน้าจอ เพราะมีการคัดลอกอย่างอื่นระหว่างนั้น ลองอีกครั้ง",
        "The screen text wasn’t copied because something else was copied meanwhile. Try again."
      ).s
    // The title is all that fits beside the icon. These also stand alone in the P menu.
    case .noText:
      Localized(
        "ไม่พบข้อความในพื้นที่ที่เลือก ลองลากครอบข้อความอีกครั้ง",
        "No text found in that area. Drag over the text and try again."
      ).s
    case .readFailed:
      Localized(
        "อ่านข้อความจากหน้าจอไม่ได้ ลองเลือกพื้นที่ให้เล็กลง",
        "Couldn’t read text from the screen. Try a smaller area."
      ).s
    case .windowChanged: S.windowChanged.s
    case .busy: S.copiedTextBusy.s
    case .copyFailed:
      Localized(
        "คัดลอกข้อความจากหน้าจอไม่ได้ ลองอีกครั้ง", "Couldn’t copy the screen text. Try again."
      ).s
    }
  }
}

enum MenuBarIcon: Equatable {
  case field(MenuBarIndicator)
  /// The padlock, closed since a person used this app.
  case secure(since: String)
  case voice(VoiceStatus)
  case captureText(CaptureText.Status)

  static func duringCooldown(previous: Self?, secureInput: Bool) -> Self {
    if secureInput { return .field(.secure) }
    // Typing alone makes “no text before the cursor” false, and nobody can ask the app now.
    if case .field(let field) = previous, field.winks, field != .nothingBefore {
      return .field(field)
    }
    return .field(.noField)
  }

  /// Adds the app's name to the padlock, and asks for it only while the padlock shows.
  func naming(_ app: () -> String?) -> Self {
    guard self == .field(.secure), let app = app() else { return self }
    return .secure(since: app)
  }

  @MainActor func apply(to button: NSStatusBarButton, dark: Bool) {
    let label = tooltip
    button.image = image(dark: dark)
    button.toolTip = label
    if case .captureText(let status) = self {
      button.title = status.title
      button.imagePosition = .imageLeading
    } else {
      button.title = ""
      button.imagePosition = .imageOnly
    }
    switch self {
    case .voice, .captureText: button.setAccessibilityLabel(label)
    case .field, .secure: button.setAccessibilityLabel("Pim")
    }
    button.setAccessibilityHelp(label)
  }

  /// The filled dot, the ring and “!” need no color. With Differentiate Without Color on, the red
  /// dot becomes a cross.
  func image(
    dark: Bool,
    shapes: Bool = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
  ) -> NSImage {
    let ink = dark ? "#FFFFFF" : "#242226"
    let waiting = """
      <g fill="\(ink)">
        <circle cx="19.05" cy="9" r="1"/>
        <circle cx="22" cy="9" r="1"/>
        <circle cx="24.95" cy="9" r="1"/>
      </g>
      """
    let alert = """
      <path d="M22 4v6m0 3v.1" stroke="\(dark ? "#FFB659" : "#AE4400")"
        fill="none" stroke-width="2" stroke-linecap="round"/>
      """
    let winks: Bool
    let badge: String
    var letter = ink
    switch self {
    case .secure: return Self.field(.secure).image(dark: dark)
    case .field(let state):
      winks = state.winks
      func dot(_ color: String) -> String {
        "<circle cx=\"22\" cy=\"9\" r=\"3.25\" fill=\"\(color)\"/>"
      }
      badge =
        switch state {
        // Not green. Pim cannot know here that a fix will be right.
        case .editable: dot(ink)
        case .unconfirmed: alert
        case .nothingBefore, .noField, .unsupported, .disabledInApp:
          "<circle cx=\"22\" cy=\"9\" r=\"2.6\" stroke=\"\(ink)\" fill=\"none\" stroke-width=\"1.3\"/>"
        case .needsAccessibility, .someAppsOnly, .stopped:
          shapes
            ? """
            <path d="M19.6 6.6l4.8 4.8m0-4.8l-4.8 4.8" stroke="#F5234B" fill="none"
              stroke-width="2" stroke-linecap="round"/>
            """ : dot("#F5234B")
        // Pim works here but will not read. A lock says so without relying on red and green.
        case .secure:
          """
          <path d="M20 8V6.2a2 2 0 0 1 4 0V8" stroke="#F5234B" fill="none" stroke-width="1.5"/>
          <rect x="18.8" y="7.6" width="6.4" height="5.4" rx="1.3" fill="#F5234B"/>
          """
        case .paused: "<path fill=\"\(ink)\" d=\"M19 5h2v8h-2zM23 5h2v8h-2z\"/>"
        }
    case .captureText(let status):
      winks = true
      switch status {
      case .reading: badge = waiting
      case .copied:
        badge = """
          <path d="M17.5 9.5l2.5 2.6L25 6" stroke="\(dark ? "#61E39F" : "#087544")"
            fill="none" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>
          """
      default: badge = alert
      }
    case .voice(let status):
      winks = true
      switch status.phase {
      case .preparing: badge = waiting
      case .listening:
        letter = dark ? "#FFE3EB" : "#9B1647"
        let mic = dark ? "#FFB659" : "#CB4700"
        badge = """
          <rect x="20" y="2.2" width="4" height="7.2" rx="2" fill="\(mic)"/>
          <path fill="none" stroke="\(mic)" stroke-width="1.5" stroke-linecap="round"
            d="M18.8 7.8a3.2 3.2 0 0 0 6.4 0M22 11.2V14.6"/>
          """
      case .finishing:
        badge = """
          <path stroke="\(ink)" stroke-width="1.8" stroke-linecap="round"
            d="M19 4.8h6M19 9h6M19 13.2h3.6"/>
          """
      }
    }
    return Self.mark(winks: winks, letter: letter, badge: badge)
  }

  @MainActor static let selectionMark = mark(winks: true, letter: "#000000", badge: "")

  private static func mark(winks: Bool, letter: String, badge: String) -> NSImage {
    let width = badge.isEmpty ? 16 : 26
    let eye =
      winks
      ? "M8.7 5.2L11.4 3.4L12.3 4.7L10.5 5.8L12.5 6.5L12 8L8.8 6.9Z"
      : "M9.2 5L9.5 7A1.05 1.05 0 0 0 11.6 6.7L11.3 4.7A1.05 1.05 0 0 0 9.2 5Z"
    let svg = """
      <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="18" viewBox="0 0 \(width) 18">
        <path id="pim-wink-small" fill="\(letter)" fill-rule="evenodd"
          transform="translate(0 1) translate(8.166666666666666 8) rotate(4) scale(1.04) translate(-8 -8)"
          d="M2 13.5L1 7Q.3 1 7.3 .5Q14.2 .1 14.9 5.7Q15.7 11.9 6.3 12.1L6.5 13A2.26 2.26 0 0 1 2 13.5ZM4.7 5.4L5 7.4A1.05 1.05 0 0 0 7.1 7.1L6.8 5.1A1.05 1.05 0 0 0 4.7 5.4Z\(eye)"/>
        \(badge)
      </svg>
      """
    let icon = NSImage(data: Data(svg.utf8))!
    icon.isTemplate = false
    icon.accessibilityDescription = "Pim"
    return icon
  }

  @MainActor var tooltip: String {
    switch self {
    case .captureText(let status): return status.help
    case .voice(let status):
      let label = status.modelLabel() ?? status.activity
      guard status.phase == .listening else { return label }
      return Localized(
        "\(label) กด Esc เพื่อหยุดและเก็บข้อความที่แสดงไว้",
        "\(label). Press Esc to stop and keep the text shown."
      ).s
    case .secure(let app): return S.fieldSecureSince(app)
    case .field(let state):
      return switch state {
      case .editable: S.fieldEditable.s
      case .nothingBefore: S.fieldNothingBefore.s
      case .unconfirmed: S.fieldUnconfirmed.s
      case .noField: S.fieldNone.s
      case .unsupported: S.fieldUnsupported.s
      case .secure: S.fieldSecure.s
      case .paused: S.paused.s
      case .disabledInApp: S.disabledInApp.s
      case .needsAccessibility: S.needsAccessibility.s
      case .someAppsOnly: S.someAppsOnly.s
      case .stopped: S.stopped.s
      }
    }
  }
}
