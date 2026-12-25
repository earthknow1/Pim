import CoreGraphics
import Foundation

/// A typist. All keys are posted events, not a real keyboard.
struct Hands: @unchecked Sendable {
  enum Key: CGKeyCode {
    case z = 6
    case e = 14
    case t = 17
    case space = 49
    case enter = 36
    case delete = 51
    case escape = 53
    case down = 125
    case up = 126
  }

  private let source = CGEventSource(stateID: .hidSystemState)
  /// The U.S. positions. Every other letter is sent as text on a key.
  private static let codes: [Character: CGKeyCode] = {
    let rows: [(String, [CGKeyCode])] = [
      ("asdfhgzxcv", Array(0...9)), ("bqweryt", Array(11...17)),
      ("123465=97-80]ou[ip", Array(18...35)),
      ("lj'k;\\,/nm.", Array(37...47)), (" ", [49]),
    ]
    return Dictionary(uniqueKeysWithValues: rows.flatMap { zip($0.0, $0.1) })
  }()

  func press(_ key: Key, _ flags: CGEventFlags = []) { post(key.rawValue, flags) }

  private func post(_ code: CGKeyCode, _ flags: CGEventFlags, text: String? = nil) {
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
      else { continue }
      event.flags = flags
      if let text {
        let units = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      }
      event.post(tap: .cghidEventTap)
    }
  }

  func click(_ point: CGPoint) {
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
      let event = CGEvent(
        mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
      // Two clicks soon after each other are still two single ones.
      event?.setIntegerValueField(.mouseEventClickState, value: 1)
      event?.post(tap: .cghidEventTap)
    }
  }

  func type(_ letter: Unicode.Scalar) {
    if letter == "\n" { return press(.enter) }
    if let code = Self.codes[Character(letter)] { return post(code, []) }
    post(0, [], text: String(Character(letter)))
  }

  func type(_ text: String, every milliseconds: Double = 4) async {
    for letter in text.unicodeScalars {
      type(letter)
      await pause(milliseconds)
    }
  }
}
