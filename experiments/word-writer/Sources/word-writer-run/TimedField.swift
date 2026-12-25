import Foundation
import WordWriter

/// The real field, with a clock. `beforeCall` runs behind the writer's last check.
@MainActor final class TimedField: WordField {
  let inner: TextEditField
  /// Asks for the keyboard behind the last look instead of in front of it.
  var asksLate = false
  var beforeCall: () -> Void = {}
  /// Runs behind the answer to the last look, before the count of keys is compared.
  var afterLook: () -> Void = {}
  private(set) var lookStart = 0.0
  private(set) var lookEnd = 0.0
  private(set) var callStart = 0.0
  private(set) var callEnd = 0.0
  private(set) var calls = 0
  private(set) var question = 0.0
  private var lateAnswer: KeyboardAnswer?
  private var isLastCheck = false

  init(_ inner: TextEditField) { self.inner = inner }

  /// To be called before each command.
  func begin() {
    calls = 0
    (lookStart, lookEnd) = (0, 0)
    isLastCheck = true
    lateAnswer = nil
  }

  var document: AnyHashable { inner.document }

  func keyboard() -> KeyboardAnswer { asksLate ? .yes : ask() }

  private func ask() -> KeyboardAnswer {
    let start = Machine.tick
    let answer = inner.keyboard()
    question = Machine.tick - start
    return answer
  }

  var inputs: InputCount? {
    if asksLate, isLastCheck, calls == 0, ask() != .yes { return nil }
    return inner.inputs
  }

  func look() -> WordLook? {
    guard calls == 0 else { return inner.look() }
    lookStart = Machine.tick
    let look = inner.look()
    lookEnd = Machine.tick
    if isLastCheck { afterLook() }
    return look
  }

  func replace(_ range: NSRange, with text: String) -> WordReply {
    calls += 1
    beforeCall()
    callStart = Machine.tick
    defer { callEnd = Machine.tick }
    return inner.replace(range, with: text)
  }

  /// False for a writer that calls without a look. Then there is no gap to measure.
  var hasLooked: Bool { lookEnd > 0 }
  /// The app answered the look after `lookStart` and ran the call before `callEnd`.
  var gapAtMost: Double { callEnd - lookStart }
  var gapAtLeast: Double { callStart - lookEnd }
}

extension WordOutcome {
  /// One word for the log.
  var description: String {
    switch self {
    case .done(let undo): undo == nil ? "done, no undo" : "done"
    case .unchanged(let refusal): "unchanged: \(refusal)"
    case .unsure(let doubt): "unsure: \(doubt)"
    }
  }
}
