import AppKit
import TypingAssistantCore

/// Last resort for explicit layout fixes when the field hides its insertion point.
/// Backspace cannot be verified and never creates an Undo record.
@MainActor final class RetypeController {
  private let enabled: @MainActor () -> Bool
  private let hasPendingInput: @MainActor () -> Bool
  private let environment: ReplacementEnvironment
  private let convert: @MainActor (String, KeyboardLayout) -> String?
  private var run = TypingRun()
  private(set) var runPID: pid_t?
  /// The field that had the focus at the first letter of the run, if the app says so.
  private var runField: AXUIElement?

  init(
    enabled: @escaping @MainActor () -> Bool,
    hasPendingInput: @escaping @MainActor () -> Bool,
    environment: ReplacementEnvironment = .init(),
    convert: @escaping @MainActor (String, KeyboardLayout) -> String? = {
      Keyboard.convert($0, from: $1)
    }
  ) {
    self.enabled = enabled
    self.hasPendingInput = hasPendingInput
    self.environment = environment
    self.convert = convert
  }

  var hasRun: Bool { !run.text.isEmpty }
  /// What was typed up to the Insertion point, or nothing if that is only space.
  var typedText: String { run.text.allSatisfy(\.isWhitespace) ? "" : run.text }

  /// Runs off the tap callback via async dispatch, so it asks the target app only once in a run.
  func typed(_ text: String, layout: KeyboardLayout) {
    guard enabled(), let pid = environment.externalPID() else {
      invalidate()
      return
    }
    if runPID != pid { run.clear() }
    if run.text.isEmpty { runField = environment.typingField(pid) }
    runPID = pid
    run.append(text, layout: layout)
  }

  func invalidate() {
    run.clear()
    runPID = nil
    runField = nil
  }

  func perform(
    _ command: Command, switchKeyboard: Bool = true, mayBegin: () -> Bool = { true }
  ) async -> CommandStatus {
    guard command == .layout else { return .noInsertionPoint }
    let source = run.text
    guard let layout = run.layout, !source.isEmpty,
      let converted = convert(source, layout), converted != source
    else { return .nothingToConvert }
    guard let pid = runPID, pid == environment.frontmostPID(), enabled(),
      !environment.secureInputEnabled()
    else {
      invalidate()
      return .stale
    }
    guard Command.countableInTerminal(source) else { return .noInsertionPoint }
    guard let result = FieldText(converted, atPrompt: environment.isTerminal(pid)) else {
      return .failed
    }
    // Shift is the default trigger and our private-state events carry no modifiers.
    let held: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while !environment.modifiers().intersection(held).isEmpty {
      guard !Task.isCancelled else { return .cancelled }
      // A held shortcut gets a notice instead of silence.
      guard ContinuousClock.now < deadline else { return .failed }
      do { try await Task.sleep(for: .milliseconds(10)) } catch { return .cancelled }
    }
    guard let eventSource = CGEventSource(stateID: .privateState) else { return .failed }
    // A tap event may be waiting for main while mayBegin checks focus and Copy.
    guard mayBegin(), run.text == source, runPID == pid,
      environment.frontmostPID() == pid, isInField(of: pid), canContinue(in: pid)
    else { return .stale }
    invalidate()
    for _ in 0..<source.count {
      guard await key(51, pid: pid, source: eventSource) else { return .unverified }
    }
    for character in result.string {
      guard await key(0, text: String(character), pid: pid, source: eventSource) else {
        return .unverified
      }
    }
    // The whole run was fixed. What the prompt shows in front of it stays unread.
    if switchKeyboard, let next = layout.afterFix(behind: nil) {
      _ = environment.selectKeyboard(Keyboard.sourceID(for: next))
    }
    return .replaced
  }

  func isCurrentApp(_ pid: pid_t) -> Bool {
    // After the first Backspace a floating panel alone must not split this PID-directed edit.
    enabled() && environment.frontAppPID() == pid && !environment.secureInputEnabled()
  }

  /// An app can move the focus by itself, and Backspace would delete in the other field.
  private func isInField(of pid: pid_t) -> Bool {
    guard let runField else { return true }
    return environment.typingField(pid).map { CFEqual($0, runField) } ?? false
  }

  private func canContinue(in pid: pid_t) -> Bool {
    isCurrentApp(pid) && !Task.isCancelled && !hasPendingInput()
  }

  /// WezTerm was seen handling keys posted back to back out of order, so each event gets a gap.
  private func key(_ code: CGKeyCode, text: String? = nil, pid: pid_t, source: CGEventSource) async
    -> Bool
  {
    for down in [true, false] {
      guard
        let event = KeyboardReplacement.makeEvent(code, keyDown: down, source: source, text: text)
      else { return false }
      environment.post(event, pid)
      // Not `Task.sleep`: a cancelled command must keep its gaps too.
      let gap = down ? 0.0015 : 0.0035
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) { done.resume() }
      }
    }
    // Check for interruption only after sending the matching key-up.
    return canContinue(in: pid)
  }
}
