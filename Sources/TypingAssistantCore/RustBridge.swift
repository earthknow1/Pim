import CTypingAssistantRust
import Foundation

/// The only owner of Rust-allocated text; every buffer is copied and freed in the same call.
enum RustText {
  static func withView<Result>(_ text: String, _ body: (TAView) -> Result) -> Result {
    var text = text
    return text.withUTF8 { bytes in
      body(TAView(data: bytes.baseAddress, length: bytes.count))
    }
  }

  static func read<Result>(_ result: TAResult, using body: (TAResult) -> Result) -> Result {
    defer { ta_bytes_free(result.text) }
    return body(result)
  }

  static func string(_ bytes: TAOwnedBytes) -> String {
    guard let pointer = bytes.data else { return "" }
    return String(
      decoding: UnsafeBufferPointer(start: pointer, count: bytes.length), as: UTF8.self)
  }

  static func range(_ result: TAResult) -> NSRange? {
    guard result.flags & 1 != 0 else { return nil }
    return NSRange(location: result.location, length: result.length)
  }

  static func convert(_ text: String, mapping: [TAKeyMapping], preservingLiterals: Bool) -> String?
  {
    withView(text) { input in
      read(ta_convert(input, mapping, mapping.count, preservingLiterals ? 1 : 0)) {
        $0.flags & 1 != 0 ? string($0.text) : nil
      }
    }
  }

  static func append(
    _ existing: String, currentLayout: KeyboardLayout?, input: String, layout: KeyboardLayout
  ) -> (text: String, layout: KeyboardLayout?) {
    // Foundation follows the OS Unicode version, including newly added format controls.
    let normalized = String(
      String.UnicodeScalarView(
        input.unicodeScalars.map { scalar in
          scalar != " " && scalar != "\u{00A0}"
            && (CharacterSet.whitespacesAndNewlines.contains(scalar)
              || CharacterSet.controlCharacters.contains(scalar))
            ? "\n" : scalar
        }))
    return withView(existing) { before in
      withView(normalized) { input in
        read(ta_run_append(before, currentLayout?.rustID ?? 0, input, layout.rustID)) {
          (string($0.text), KeyboardLayout(rustID: $0.layout))
        }
      }
    }
  }

  static func insertionRange(_ text: String, truncated: Bool) -> NSRange? {
    withView(text) { input in
      read(ta_insertion_range(input, truncated ? 1 : 0), using: range)
    }
  }
}

extension KeyboardLayout {
  var rustID: UInt32 { self == .english ? 1 : 2 }

  init?(rustID: UInt32) {
    switch rustID {
    case 1: self = .english
    case 2: self = .thai
    default: return nil
    }
  }
}

/// Immutable engine data can be read concurrently; the handle owns it until deinit.
private final class RustEngineHandle: @unchecked Sendable {
  let pointer: OpaquePointer?

  init(english: Data, thai: Data, words: Data) {
    pointer = english.withUnsafeBytes { english in
      thai.withUnsafeBytes { thai in
        words.withUnsafeBytes { words in
          ta_engine_new(
            TAView(data: english.bindMemory(to: UInt8.self).baseAddress, length: english.count),
            TAView(data: thai.bindMemory(to: UInt8.self).baseAddress, length: thai.count),
            TAView(data: words.bindMemory(to: UInt8.self).baseAddress, length: words.count))
        }
      }
    }
  }

  deinit { ta_engine_free(pointer) }
}

extension LayoutDetection {
  nonisolated static let resourceBundle =
    Bundle.main.url(forResource: "TypingAssistant_TypingAssistantCore", withExtension: "bundle")
    .flatMap(Bundle.init(url:)) ?? Bundle.module

  private static let handle = RustEngineHandle(
    english: resource("layout-english", extension: "lm"),
    thai: resource("layout-thai", extension: "lm"),
    words: resource("en_words", extension: "txt"))

  static var isAvailable: Bool { ta_engine_available(handle.pointer) != 0 }

  private static func resource(_ name: String, extension suffix: String) -> Data {
    guard let url = resourceBundle.url(forResource: name, withExtension: suffix) else {
      return Data()
    }
    return (try? Data(contentsOf: url, options: .alwaysMapped)) ?? Data()
  }

  private static func options(
    mode: DetectionMode = .auto, truncated: Bool = false, onSpace: Bool = true,
    activeLayout: KeyboardLayout? = nil
  ) -> TAOptions {
    TAOptions(
      suggest: mode == .suggest ? 1 : 0, truncated: truncated ? 1 : 0,
      on_space: onSpace ? 1 : 0, active_layout: activeLayout?.rustID ?? 0,
      auto_margin: autoMargin, suggest_margin: suggestMargin, cut_penalty: cutPenalty)
  }

  private typealias LayoutOperation = (
    OpaquePointer?, TAView,
    UnsafePointer<TAKeyMapping>?, Int, UnsafePointer<TAKeyMapping>?, Int, TAOptions
  ) -> TAResult

  private static func query<Result>(
    _ operation: LayoutOperation, text: String, options: TAOptions, read: (TAResult) -> Result
  ) -> Result {
    let english = Keyboard.rustMapping(from: .english) ?? []
    let thai = Keyboard.rustMapping(from: .thai) ?? []
    return RustText.withView(text) { input in
      RustText.read(
        operation(handle.pointer, input, english, english.count, thai, thai.count, options),
        using: read)
    }
  }

  public static func detect(
    before text: String, mode: DetectionMode, truncated: Bool = false,
    autoConvertsOnSpace: Bool = true
  ) -> LayoutCandidate? {
    let units = text.utf16
    guard let last = units.last, units.count <= InsertionPointText.readLimit else { return nil }
    let completed = last == 0x20 || last == 0xA0
    if completed, let preceding = units.dropLast().last, preceding == 0x20 || preceding == 0xA0 {
      return nil
    }
    guard completed || (mode == .auto && !autoConvertsOnSpace) else { return nil }
    return query(
      ta_detect, text: text,
      options: options(mode: mode, truncated: truncated, onSpace: autoConvertsOnSpace)
    ) { result in
      guard let range = RustText.range(result), let layout = KeyboardLayout(rustID: result.layout)
      else { return nil }
      return LayoutCandidate(
        range: range, source: (text as NSString).substring(with: range),
        converted: RustText.string(result.text), layout: layout)
    }
  }

  public static func conversionSpan(
    before text: String, truncated: Bool, activeLayout: KeyboardLayout? = nil
  ) -> ConversionSpan? {
    query(
      ta_conversion_span, text: typedQuotes(text),
      options: options(truncated: truncated, activeLayout: activeLayout)
    ) { result in
      RustText.range(result).map { ConversionSpan(range: $0, extended: result.flags & 2 != 0) }
    }
  }

  /// Repairs wrong-layout tokens in an explicit mixed-script Selection.
  public static func repairMixedSelection(_ text: String)
    -> (text: String, sourceLayout: KeyboardLayout?)?
  {
    guard text.unicodeScalars.contains(where: { InsertionPointText.script(of: $0) == .thai }),
      text.unicodeScalars.contains(where: { InsertionPointText.script(of: $0) == .english })
    else { return nil }
    return query(ta_repair_mixed, text: text, options: options()) { result in
      guard result.flags & 1 != 0 else { return nil }
      return (RustText.string(result.text), KeyboardLayout(rustID: result.layout))
    }
  }
}
