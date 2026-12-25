import AppKit
import ApplicationServices
import Carbon

/// The text view of a TextEdit document. It does not check which app this is, that is up to whoever
/// makes it. No other app was tested.
@MainActor public final class TextEditField: WordField {
  public let element: AXUIElement
  private let pid: pid_t
  private let counted: () -> InputCount?
  private let question: (AXUIElement, pid_t) -> KeyboardAnswer

  public init(
    _ element: AXUIElement, of pid: pid_t, counted: @escaping () -> InputCount?,
    question: @escaping (AXUIElement, pid_t) -> KeyboardAnswer = {
      KeyboardQuestion().ask(for: $0, of: $1)
    }
  ) {
    self.element = element
    self.pid = pid
    self.counted = counted
    self.question = question
  }

  private struct Identity: Hashable {
    let element: AXUIElement
    static func == (first: Self, second: Self) -> Bool { CFEqual(first.element, second.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
  }

  public var document: AnyHashable { Identity(element: element) }
  public var inputs: InputCount? { counted() }

  public func keyboard() -> KeyboardAnswer {
    guard AXIsProcessTrusted() else { return .noAnswer }
    guard !IsSecureEventInputEnabled(), Self.typesPlainLetters else { return .no }
    return question(element, pid)
  }

  /// An input method keeps letters of its own until they are finished.
  private static var typesPlainLetters: Bool {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
      let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceType)
    else { return false }
    return CFEqual(
      Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue(), kTISTypeKeyboardLayout)
  }

  public func look() -> WordLook? {
    // First the kind of field, then its text.
    guard
      let kind = values([kAXRoleAttribute, kAXSubroleAttribute, kAXNumberOfCharactersAttribute]),
      kind[0] as? String == kAXTextAreaRole, Self.isAbsent(kind[1]),
      let count = kind[2] as? Int, count <= WordEdit.longestLook,
      let content = values([
        kAXSelectedTextRangeAttribute, kAXValueAttribute, "AXTextInputMarkedRange",
      ]), let selection = Self.range(content[0]), let text = content[1] as? String,
      text.utf16.count <= WordEdit.longestLook,
      // Another error than "there is none" says nothing about unfinished letters.
      let marked = Self.range(content[2])?.length ?? (Self.isAbsent(content[2]) ? 0 : nil)
    else { return nil }
    return WordLook(text: text, selection: selection, composing: marked > 0)
  }

  /// All values out of one answer of the app.
  private func values(_ names: [String]) -> [AnyObject]? {
    AXUIElementSetMessagingTimeout(element, 0.25)
    var raw: CFArray?
    guard
      AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &raw) == .success,
      let values = raw as? [AnyObject], values.count == names.count
    else { return nil }
    return values
  }

  private static func isAbsent(_ raw: AnyObject) -> Bool {
    if CFGetTypeID(raw) == CFNullGetTypeID() { return true }
    var error = AXError.failure
    guard CFGetTypeID(raw) == AXValueGetTypeID(),
      AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .axError, &error)
    else { return false }
    return error == .noValue || error == .attributeUnsupported
  }

  private static func range(_ raw: AnyObject) -> NSRange? {
    var range = CFRange()
    guard CFGetTypeID(raw) == AXValueGetTypeID(),
      AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cfRange, &range),
      range.location >= 0, range.length >= 0
    else { return nil }
    return NSRange(location: range.location, length: range.length)
  }

  public func replace(_ range: NSRange, with text: String) -> WordReply {
    var place = CFRange(location: range.location, length: range.length)
    guard let place = AXValueCreate(.cfRange, &place) else { return .no }
    AXUIElementSetMessagingTimeout(element, 1)
    var value: CFTypeRef?
    let status = AXUIElementCopyParameterizedAttributeValue(
      element, "AXReplaceRangeWithText" as CFString,
      ["AXReplacementRange": place, "AXReplacementText": text] as CFDictionary, &value)
    return Self.reply(status, value as? Bool)
  }

  static func reply(_ status: AXError, _ value: Bool?) -> WordReply {
    switch status {
    case .success: value.map { $0 ? .yes : .no } ?? .lost
    // The app may have got the call.
    case .cannotComplete, .failure, .noValue: .lost
    default: .no
    }
  }
}
