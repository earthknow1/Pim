import AppKit
import Carbon
import TypingAssistantCore

enum PimKey: Equatable {
  case type(String)
  case backspace, space, enter, correct, undo, toggleLanguage, pass

  init(
    code: UInt16, flags: NSEvent.ModifierFlags, layout: KeyboardLayout, table: KeyTable?,
    shortcuts: TypingShortcuts = TypingShortcuts()
  ) {
    let modifiers = flags.intersection([.shift, .control, .option, .command, .function])
    if !modifiers.isEmpty, !modifiers.contains(.function) {
      let pressed = KeyboardShortcut(
        key: Int64(code), flags: CGEventFlags(rawValue: UInt64(modifiers.rawValue)))
      switch pressed {
      case TypingShortcuts.switchLanguage:
        self = .toggleLanguage
        return
      case shortcuts.correct:
        self = .correct
        return
      case shortcuts.undo:
        self = .undo
        return
      default: break
      }
    }
    switch (Int(code), modifiers) {
    case (kVK_Delete, []): self = .backspace
    case (kVK_Space, []): self = .space
    case (kVK_Return, []), (kVK_Return, .shift), (kVK_ANSI_KeypadEnter, []),
      (kVK_ANSI_KeypadEnter, .shift):
      self = .enter
    default:
      guard modifiers.isSubset(of: .shift), !flags.contains(.numericPad),
        let value = table?.unit(
          code, shift: flags.contains(.shift), capsLock: flags.contains(.capsLock), layout: layout),
        value != 0, let scalar = Unicode.Scalar(value)
      else {
        self = .pass
        return
      }
      self = scalar == " " ? .space : .type(String(scalar))
    }
  }
}
