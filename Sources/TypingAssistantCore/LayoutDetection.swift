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
    let result = Keyboard.convert(
      layout == .english ? typedQuotes(text) : text, from: layout,
      preservingSelectionLiterals: preservingLiterals && isSelection)
    let converted =
      layout == .english ? result.flatMap { keepingOptionLetters(of: text, in: $0) } : result
    if let converted {
      guard converted != text else { return nil }
      return (converted, layout)
    }
    return isSelection ? repairMixedSelection(text) : nil
  }

  /// Puts words like résumé back, also in a Selection. Nil when they leave no word to convert.
  private static func keepingOptionLetters(of text: String, in converted: String) -> String? {
    func keeps(_ word: Substring.UnicodeScalarView) -> Bool {
      word.contains(where: InsertionPointText.isOptionLetter)
    }
    // Match the hard markers in Rust's layout scanner on both sides of the conversion.
    func separates(_ scalar: Unicode.Scalar) -> Bool {
      scalar.properties.isWhitespace || scalar == "\u{200B}" || scalar == "\u{FFFC}"
        || scalar == "\u{FEFF}"
    }
    // A converted word can start with a Thai vowel or tone mark. As a Character it would be one
    // with the space before it.
    let source = text.unicodeScalars
    let words = source.split(whereSeparator: separates)
    guard words.contains(where: keeps) else { return converted }
    let results = converted.unicodeScalars.split(whereSeparator: separates)
    guard words.count == results.count,
      words.contains(where: { word in
        !keeps(word) && word.contains { InsertionPointText.script(of: $0) == .english }
      })
    else { return nil }
    var output = String.UnicodeScalarView()
    var end = source.startIndex
    for (word, result) in zip(words, results) {
      output += source[end..<word.startIndex]
      output += keeps(word) ? word : result
      end = word.endIndex
    }
    output += source[end...]
    return String(output)
  }

  /// macOS smart quotes replace the typed `'`, the key for ง, with a curly quote. Both are one
  /// UTF-16 unit, so ranges stay valid. Curly double quotes stay: `"` alone does not tell a
  /// real quotation from a mistyped key.
  static func typedQuotes(_ text: String) -> String {
    guard text.unicodeScalars.contains(where: { $0 == "‘" || $0 == "’" }) else { return text }
    return text.replacing("‘", with: "'").replacing("’", with: "'")
  }
}

extension KeyboardLayout {
  public static func inferred(for text: String, activeKeyboardID: String?) -> Self {
    let scalars = text.unicodeScalars
    if scalars.contains(where: { InsertionPointText.script(of: $0) == .thai }) { return .thai }
    if scalars.contains(where: { InsertionPointText.script(of: $0) == .english }) {
      return .english
    }
    return activeKeyboardID.flatMap(Self.init(sourceID:)) ?? .english
  }
}
