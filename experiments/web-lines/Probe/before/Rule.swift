import AppKit

@testable import TypingAssistantCore

/// The same name for code that has no rule about lines yet, or one without the question about list
/// marks.
@MainActor enum Rule {
  static func field(forDictation: Bool, everyLine _: Bool) -> AccessibilityText {
    AccessibilityText(forDictation: forDictation)
  }

  static func ask(about _: String, pid _: pid_t) async -> Any { NSNull() }
}
