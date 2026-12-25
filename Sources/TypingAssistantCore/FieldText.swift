/// Text that may be written into the field it was checked for.
///
/// At a terminal prompt a line break is the Return key: it runs the text before the user has read
/// it. The writers take this type instead of a `String`, so a new caller cannot skip the check.
public struct FieldText: Sendable {
  public let string: String

  /// Deletes the replaced range.
  public static let empty = FieldText(unchecked: "")

  /// Nil when the field would take a part of the text for a key.
  @MainActor public init?(_ text: String, for field: any TextAccess) {
    self.init(text, atPrompt: field.isTerminal)
  }

  /// For a paste into an app whose field cannot be read.
  public init?(_ text: String, atPrompt isTerminal: Bool) {
    guard !isTerminal || !text.unicodeScalars.contains(where: Self.isKey) else { return nil }
    self.init(unchecked: text)
  }

  private init(unchecked text: String) { string = text }

  private static func isKey(_ scalar: Unicode.Scalar) -> Bool {
    [.control, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
  }
}
