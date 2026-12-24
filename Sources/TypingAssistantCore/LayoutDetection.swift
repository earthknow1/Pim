import Foundation

public enum DetectionMode: Sendable {
  case auto, suggest
}

/// A trailing span of the inspected text that Automatic detection would convert.
public struct LayoutCandidate: Equatable, Sendable {
  /// UTF-16 range inside the inspected text; it always ends at the Insertion point.
  public let range: NSRange
  public let source: String
  public let converted: String
  public let layout: KeyboardLayout
}

/// The primary key's span without a Selection.
public struct ConversionSpan: Equatable, Sendable {
  /// UTF-16 range inside the inspected text; it always ends at the Insertion point.
  public let range: NSRange
  /// The span covers more than the last Word span, so the result is announced with an Undo hint.
  public let extended: Bool
}

/// Character language-model evidence only. No typed text is sent to AI or persisted.
@MainActor public enum LayoutDetection {
  static var autoMargin = 3.0
  static var suggestMargin = 2.0
  static var cutPenalty = 1.0

  public static func manualConversion(
    _ text: String, activeKeyboardID: String?, preservingLiterals: Bool, isSelection: Bool
  ) -> (text: String, sourceLayout: KeyboardLayout?)? {
    if isSelection && text.unicodeScalars.contains(where: { $0.value == 0xFFFC }) { return nil }
    let layout = KeyboardLayout.inferred(for: text, activeKeyboardID: activeKeyboardID)
    if let converted = Keyboard.convert(
      layout == .english ? typedQuotes(text) : text, from: layout,
      preservingSelectionLiterals: preservingLiterals && isSelection)
    {
      guard converted != text else { return nil }
      return (converted, layout)
    }
    return isSelection ? repairMixedSelection(text) : nil
  }

  /// macOS smart quotes replace the typed `'`, the key for ง, with a curly quote. Both are one
  /// UTF-16 unit, so ranges stay valid. Curly double quotes stay: `"` alone does not tell a
  /// real quotation from a mistyped key.
  static func typedQuotes(_ text: String) -> String {
    text.replacing("‘", with: "'").replacing("’", with: "'")
  }
}

extension KeyboardLayout {
  public static func inferred(for text: String, activeKeyboardID: String?) -> Self {
    let scalars = text.unicodeScalars
    if scalars.contains(where: { InsertionPointText.script(of: $0) == .thai }) { return .thai }
    if scalars.contains(where: { InsertionPointText.script(of: $0) == .english }) {
      return .english
    }
    return activeKeyboardID.flatMap(Self.init(rawValue:)) ?? .english
  }
}
