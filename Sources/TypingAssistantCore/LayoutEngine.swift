import CTypingAssistantRust
import Foundation

/// What the Auto and Suggest engine is asked. Positions count UTF-16 units, as `NSRange` does.
public struct LayoutQuestion: Equatable, Sendable {
  public var text: String
  /// The layout each UTF-16 unit of `text` was typed in, nil for a unit that was not typed.
  /// Without the list the engine judges by the script of each letter.
  public var layouts: [KeyboardLayout?]?
  /// The layout that is active now.
  public var activeLayout: KeyboardLayout
  /// Nil is the end of the text.
  public var caret: Int?
  public var mode: DetectionMode
  /// Names that tell apps and fields apart, at most 4,096 bytes each. A change starts a new history
  /// by itself. In a field named `password`, `passcode` or `secure` the engine's network does not
  /// take part, so the answers can differ.
  public var app: String
  public var field: String

  public init(
    text: String, layouts: [KeyboardLayout?]? = nil, activeLayout: KeyboardLayout,
    caret: Int? = nil, mode: DetectionMode, app: String = "", field: String = ""
  ) {
    self.text = text
    self.layouts = layouts
    self.activeLayout = activeLayout
    self.caret = caret
    self.mode = mode
    self.app = app
    self.field = field
  }
}

public struct LayoutCorrection: Equatable, Sendable {
  public let range: NSRange
  /// Has as many UTF-16 units as `range`.
  public let replacement: String
  /// The layout the text was typed in. The replacement is in the opposite one.
  public let typedIn: KeyboardLayout
  /// 0 to 1.
  public let confidence: Double
  public let isCertain: Bool
  /// For logs and tests, not for display.
  public let reason: String
  /// The sentence in which it was found.
  public let sentence: NSRange
}

public struct LayoutAnswer: Equatable, Sendable {
  /// In ascending order, never overlapping.
  public let corrections: [LayoutCorrection]
  /// The layout to switch to after the corrections, Auto only.
  public let nextLayout: KeyboardLayout?
  /// The sentence at the caret.
  public let sentence: NSRange
  /// The sentence whose corrections are current, Suggest only.
  public let activeSentence: NSRange?
}

/// The Auto and Suggest engine used by the active typing session.
///
/// Each instance holds the whole model, and one is enough: another app or field in the question
/// starts a new history by itself. It remembers earlier questions, so ask in the order of typing.
public actor LayoutEngine {
  /// Names the frozen engine that the data came from.
  public nonisolated let version: String
  private let handle: Handle

  /// Nil when the data is missing, damaged or made for another engine. Then there is no engine,
  /// and everything else works as it does without one.
  public init?(data: Data) {
    guard let handle = Handle(data: data) else { return nil }
    self.handle = handle
    version = handle.version
  }

  /// The engine with the data that Pim ships. Loading takes some milliseconds, off the main thread.
  public static func shipped() -> LayoutEngine? { shipped(in: LayoutDetection.resourceBundle) }

  static func shipped(in bundle: Bundle) -> LayoutEngine? {
    guard
      let url = bundle.url(
        forResource: "engine", withExtension: "bin", subdirectory: "LayoutEngine"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return LayoutEngine(data: data)
  }

  /// Something of the last questions is still in its memory.
  public private(set) var knowsText = false

  /// Starts a new session.
  public func reset() {
    ta_layout_engine_reset(handle.pointer)
    knowsText = false
  }

  /// Nil when the question contradicts itself, for example with `layouts` of another length, when
  /// the text is over 4 MiB, or when the engine failed. The next question works again.
  public func analyze(_ question: LayoutQuestion, wholeWords: Bool = false) -> LayoutAnswer? {
    ask(question, wholeWords: wholeWords, ta_layout_engine_analyze)
  }

  /// What Auto would change if Return ended the last word now. Ask it as often as you like: it
  /// leaves no trace in the engine's memory.
  public func answerAtReturn(_ question: LayoutQuestion) -> LayoutAnswer? {
    ask(question, wholeWords: false, ta_layout_engine_at_return)
  }

  private func ask(
    _ question: LayoutQuestion, wholeWords: Bool,
    _ call: (OpaquePointer?, TALayoutQuestion) -> UnsafeMutablePointer<TALayoutAnswer>?
  ) -> LayoutAnswer? {
    let layouts = question.layouts?.map { UInt8($0?.rustID ?? 0) }
    guard question.caret ?? 0 >= 0 else { return nil }
    knowsText = true
    let answer = RustText.withView(question.text) { text in
      RustText.withView(question.app) { app in
        RustText.withView(question.field) { field in
          (layouts ?? []).withUnsafeBufferPointer { units in
            call(
              handle.pointer,
              TALayoutQuestion(
                text: text, layouts: TAView(data: units.baseAddress, length: units.count),
                app: app, field: field, caret: question.caret ?? 0,
                has_caret: question.caret == nil ? 0 : 1, has_layouts: layouts == nil ? 0 : 1,
                mode: question.mode == .auto ? 1 : 2,
                source_layout: question.activeLayout.rustID))
          }
        }
      }
    }
    guard let answer else { return nil }
    defer { ta_layout_answer_free(answer) }
    return LayoutAnswer(copying: answer.pointee, wholeWords: wholeWords)
  }

  /// Owns the Rust engine. The actor asks it one question at a time.
  private final class Handle: @unchecked Sendable {
    let pointer: OpaquePointer

    init?(data: Data) {
      let created = data.withUnsafeBytes { bytes in
        ta_layout_engine_new(
          TAView(data: bytes.bindMemory(to: UInt8.self).baseAddress, length: bytes.count))
      }
      guard let created else { return nil }
      pointer = created
    }

    var version: String { String(copying: ta_layout_engine_version(pointer)) }

    deinit { ta_layout_engine_free(pointer) }
  }
}

extension LayoutAnswer {
  fileprivate init(copying answer: TALayoutAnswer, wholeWords: Bool) {
    let unfinished = wholeWords && answer.flags & 2 != 0
    let records = UnsafeBufferPointer(start: answer.corrections, count: answer.count)
    corrections = records.dropLast(unfinished ? 1 : 0).compactMap {
      guard let typedIn = KeyboardLayout(rustID: $0.from_layout) else { return nil }
      return LayoutCorrection(
        range: NSRange(location: $0.location, length: $0.length),
        replacement: String(copying: $0.replacement), typedIn: typedIn,
        confidence: $0.confidence, isCertain: $0.certain != 0, reason: String(copying: $0.reason),
        sentence: NSRange(location: $0.sentence_location, length: $0.sentence_length))
    }
    nextLayout = unfinished ? nil : KeyboardLayout(rustID: answer.next_layout)
    sentence = NSRange(location: answer.sentence_location, length: answer.sentence_length)
    activeSentence =
      answer.flags & 1 != 0
      ? NSRange(location: answer.active_location, length: answer.active_length) : nil
  }
}

extension String {
  fileprivate init(copying view: TAView) {
    self.init(
      decoding: UnsafeBufferPointer(start: view.data, count: view.length), as: UTF8.self)
  }
}
