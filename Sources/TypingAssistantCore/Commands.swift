import Foundation

public enum Command: String, CaseIterable, Sendable {
  case layout, translation, rewrite, check

  public var isLayout: Bool { self == .layout }

  package func acceptsSourceLength(_ text: String) -> Bool {
    text.utf16.count <= (isLayout ? 32_768 : 16_384)
  }

  package static func acceptsReplacement(_ text: String) -> Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf16.count <= 32_768
  }

  /// Terminals disagree on what one Backspace removes from a base letter with marks.
  package static func countableInTerminal(_ text: String) -> Bool {
    // Include a base outside the text so a leading mark cannot hide a deletion of that base.
    !text.isEmpty && ("ก" + text).count == text.unicodeScalars.count + 1
  }
}

package enum RewriteTone: String, CaseIterable, Sendable {
  case standard = "default"
  case professional, friendly, concise, formal
}

package struct AIOptions: Sendable, Equatable {
  package var tone: RewriteTone
  package var rewriteAfterTranslation = false
  package var rewriteLanguage: TranslationRules.Language?
  package var isScreenshot = false
  package var translationModelID: String?
  /// A one-request override. The saved preference is only used for other source languages.
  package var target: TranslationRules.Language?
  package var preferredTarget: TranslationRules.Language
  package init(
    tone: RewriteTone = .standard, target: TranslationRules.Language? = nil,
    preferredTarget: TranslationRules.Language = .thai
  ) {
    self.tone = tone
    self.target = target
    self.preferredTarget = preferredTarget
  }
}

public struct Settings: Sendable {
  package var ai = AIOptions()
  /// Keeps standalone numbers and list markers when converting a Selection or Insertion point text.
  public var preservesLiterals: Bool
  public var switchesKeyboardForManual: Bool
  public var smartFix: Bool
  public var exceptions: LayoutExceptions

  public init(
    preservesLiterals: Bool = true, switchesKeyboardForManual: Bool = true, smartFix: Bool = false,
    exceptions: LayoutExceptions = .init()
  ) {
    self.preservesLiterals = preservesLiterals
    self.switchesKeyboardForManual = switchesKeyboardForManual
    self.smartFix = smartFix
    self.exceptions = exceptions
  }

  package init(ai: AIOptions) {
    self.init()
    self.ai = ai
  }
}

/// Translatable keys. User-facing text lives in the app target.
public enum CommandStatus: String, Error, Sendable {
  case replaced, undone, resultReady, unavailable, noSelection, nothingToConvert,
    unconvertibleSelection, noUndo,
    stale, cancelled, failed
  case undeterminedLanguage, translationUnsupported, translationMismatch, alreadyInTargetLanguage,
    preparingLanguages, aiUnavailable,
    modelUnavailable, modelFailed, modelInputTooLong
  /// The Replacement was edited afterwards, so restoring its original would damage the new text.
  case undoTextChanged
  /// The focused text field hides its Insertion point and Selection, so no write method can work.
  case noInsertionPoint
  /// A panel of another app, such as Spotlight, has the keyboard in front of the text.
  case keyboardElsewhere
  /// A terminal does not remove a Thai letter with marks the way Pim counts it.
  case terminalMarks
  /// A web editor hides where its lines end. A write there could join two of them, or put the
  /// Insertion point in the next one.
  case lineBelow
  /// The same field, and nothing was found below. A picture in the line can look like this.
  case lineUnclear
  /// The same field, but the text or the result has several lines.
  case singleLineOnly
  /// The same field, and the Insertion point is not behind the text.
  case caretElsewhere
  /// The same field, with a picture or a mention between the text and the Insertion point.
  case objectInTheWay
  /// The same field, and it did not answer in time.
  case noFieldAnswer
  /// The word that Pim selected can still be selected. The next key could replace it.
  case selectionLeft
  /// The write was sent but the field never showed the result within the readback deadline.
  case unverified
  case noSmartFix
  /// Copy and Paste would expose a password or a passing entry that is on the clipboard.
  case clipboardProtected
}

public struct TextContext: Equatable, Sendable {
  public let origin: UUID
  public let selection: NSRange
  public init(origin: UUID, selection: NSRange) {
    self.origin = origin
    self.selection = selection
  }
}

public struct TextSnapshot: Sendable {
  public let context: TextContext
  public let range: NSRange
  public let text: String
  var restoreSelection: RestoreSelection?
  /// The marker observed during an insertion-point read, even if only a suffix was readable.
  var nativeParagraphStart: Int?

  struct AutoWindow: Sendable {
    let text: String
    let sourceStart: Int
    let requiredParagraphStart: Int?
  }

  var autoWindow: AutoWindow?
  var layoutWrite: LayoutWrite?
  var isAutoCorrection: Bool { autoWindow != nil }
  /// Undo and Redo bring back a text that was there. It is no answer of a model.
  var bringsBackText = false

  func allowsParagraphStart(_ current: @autoclosure () -> Int?) -> Bool {
    guard let autoWindow else { return true }
    if let required = autoWindow.requiredParagraphStart { return current() == required }
    // A newly available marker may bound the phrase, but must never split it.
    guard let start = current() else { return true }
    return start <= autoWindow.sourceStart
  }

  func allowsAlignment(
    _ window: (snapshot: TextSnapshot, truncated: Bool, boundary: TextSnapshot?)?
  ) -> Bool {
    guard let autoWindow else { return true }
    guard let window, window.snapshot.context == context,
      allowsParagraphStart(window.snapshot.nativeParagraphStart)
    else { return false }
    // A shorter read still proves a conflict in the shared suffix, including a line break.
    let observed = (window.boundary?.text ?? "") + window.snapshot.text
    let count = min(observed.utf16.count, autoWindow.text.utf16.count)
    return observed.utf16.suffix(count).elementsEqual(autoWindow.text.utf16.suffix(count))
  }

  public init(context: TextContext, range: NSRange, text: String) {
    self.context = context
    self.range = range
    self.text = text
  }

  fileprivate func conflicts(with read: TextReadObserver.Read) -> Bool {
    switch read {
    case .count(let count): return count < NSMaxRange(range)
    case .text(let observed, let value): return conflicts(with: value, in: observed)
    }
  }

  private func conflicts(with value: String, in observed: NSRange) -> Bool {
    let overlap = NSIntersectionRange(range, observed)
    guard overlap.length > 0 else { return false }
    let actual = value.utf16.dropFirst(overlap.location - observed.location)
    let expected = text.utf16.dropFirst(overlap.location - range.location)
    return !actual.prefix(overlap.length).elementsEqual(expected.prefix(overlap.length))
  }
}

/// A replacement or restore owns its selection requests from the modifier wait through readback.
@MainActor final class RestoreSelection {
  enum Step {
    case select(NSRange, mayExpand: Bool = false)
    case walk(from: NSRange, to: Int)
    case extend(from: NSRange, to: NSRange)
    case prepareIndexed(NSRange)
    case write(NSRange, shifted: NSRange? = nil)
    case settled
  }

  enum Change { case unchanged, requested, external }

  private var current: TextContext
  var step: Step?
  var wholeFieldSource: NSRange?
  private var pendingExpansion: TextContext?
  private var interrupted = false
  var moved: Bool { interrupted || pendingExpansion != nil }

  /// The field selected more than Pim asked for. Nothing may be written over that, but the caret
  /// still has to go back.
  private var grown: TextContext?
  var mayRestore: Bool { !moved || grown == current }

  var unverifiedSelection: NSRange? { pendingExpansion == nil ? nil : current.selection }

  init(_ context: TextContext) { current = context }

  func verifiedSource(_ context: TextContext) {
    // The temporary selection can still be visible when the write notification arrives.
    guard pendingExpansion == nil || pendingExpansion == context else { return }
    pendingExpansion = nil
    current = context
    step = .settled
  }

  /// The notice of the place where the caret stands now can come after this request.
  func requestCaret(_ selection: NSRange, from context: TextContext) {
    if !moved { current = context }
    step = .select(selection)
  }

  var began = false

  func beginWrite(_ result: NSRange, caret: CaretTarget) {
    began = true
    guard case .prepareIndexed(let range) = step else {
      step = .write(result)
      return
    }
    // An indexed edit can shift a later selection directly, before an explicit caret request.
    if case .bestEffort(let target) = caret, target.location >= NSMaxRange(range),
      target != current.selection
    {
      step = .write(range, shifted: target)
    } else {
      step = .write(range)
    }
  }

  func observe(_ context: TextContext) -> Change {
    // AX can deliver Selection and value callbacks for the same arrow step.
    if context == current {
      return switch step {
      case .settled: .requested
      case .extend(let from, _) where context.selection != from: .requested
      default: .unchanged
      }
    }
    defer { current = context }
    if context.origin == current.origin, case .select(let target, true) = step,
      context.selection.location < target.location,
      NSMaxRange(context.selection) == NSMaxRange(target)
    {
      // Only the keyboard writer can validate the grapheme prefix. Block content until it does.
      pendingExpansion = context
      step = .settled
      return .requested
    }
    guard context.origin == current.origin, accepts(context.selection) else {
      let isGrown = context.origin == current.origin && grows(context.selection)
      grown = isGrown ? context : nil
      step = nil
      pendingExpansion = nil
      interrupted = true
      return isGrown ? .requested : .external
    }
    if case .write(let result, _) = step, context.selection == result {
      // A field can select the written result before collapsing to its end.
      step = .select(result.endCaret)
    } else if case .extend(_, let target) = step, context.selection != target {
      // The notice of one arrow can come after the next one went out.
    } else {
      step = .settled
    }
    return .requested
  }

  private func grows(_ selection: NSRange) -> Bool {
    switch step {
    case .select(let target, _):
      target.length > 0 && selection.location == target.location
        && selection.length > target.length
    case .extend(_, let target):
      NSMaxRange(selection) == NSMaxRange(target) && selection.location < target.location
    default: false
    }
  }

  private func accepts(_ selection: NSRange) -> Bool {
    switch step {
    case nil, .settled, .prepareIndexed: return false
    case .select(let target, _):
      return selection == target
    case .walk(let from, let end):
      guard selection.length == 0 else { return false }
      if from.length > 0 { return selection.location == from.location }
      return (min(from.location, end)...max(from.location, end)).contains(selection.location)
    case .extend(let from, let target):
      return NSMaxRange(selection) == NSMaxRange(target)
        && selection.location >= target.location && selection.location <= from.location
    case .write(let range, let shifted):
      return selection == range || selection == range.endCaret || selection == shifted
    }
  }
}

package struct AISelection {
  let snapshot: TextSnapshot
  let valueRevision: UUID
  let characterCount: Int?
  let canReplace: () -> Bool
  package var text: String { snapshot.text }
}

/// Where the Selection goes after a write.
public enum CaretTarget: Equatable, Sendable {
  /// A Replacement: the Insertion point after the result, verified with the text.
  case endOfResult
  /// Undo: only the text is verified; this Selection is restored when the field allows it.
  case bestEffort(NSRange)
}

/// What a write did. Only `unverified` means text may have reached the field.
public enum WriteResult {
  case written(TextSnapshot)
  /// The write was sent, but the field never showed the result within the readback deadline.
  case unverified
  /// Nothing was sent: the source moved, or the field refused before any text went out.
  case notStarted
  /// No text went out, but contradictory source evidence rules out any fallback.
  case sourceChanged
  /// Nothing was sent, because a write here could join two lines. No other method may try.
  case refused(CommandStatus)

  init(readback: TextSnapshot?) { self = readback.map(Self.written) ?? .unverified }
}

/// A field read may be the only evidence of an edit, even if its caller is cancelled.
public struct TextReadObserver {
  enum Read {
    case text(NSRange, String)
    case count(Int)
  }

  let observe: @MainActor (UUID, Read) -> Void
}

/// The operating-system text boundary. Implementations must compare before writing.
@MainActor public protocol TextAccess: AnyObject, Sendable {
  /// Report existing field reads synchronously, before reducing a value to a match or a window.
  var readObserver: TextReadObserver? { get set }
  var context: TextContext? { get }
  /// Whether written text lands at a terminal prompt instead of over the Selection.
  var isTerminal: Bool { get }
  /// Whether a panel of another app hides the field for now.
  var keyboardIsElsewhere: Bool { get }
  /// Whether Pim asks nothing for a moment, because the app of the field did not answer. A read
  /// that fails now says nothing about the text.
  var isSilent: Bool { get }
  var keyboardID: String { get }
  /// Let an active write validate the context already queried by the adapter.
  func read(_ range: NSRange, in origin: UUID, checking: (TextContext?) -> Bool) -> String?
  func holds(_ snapshot: TextSnapshot) -> Bool
  /// Why no write can keep the lines around this text apart, or nil. Reads no text.
  func refusal(toReplace snapshot: TextSnapshot) -> CommandStatus?
  /// The same where the new text is known. It can prove more, so it refuses less.
  func refusal(toReplace snapshot: TextSnapshot, with text: String) -> CommandStatus?
  /// The same for a Paste over what is selected now.
  func refusal(toPasteOver context: TextContext) -> CommandStatus?
  /// Whether this selection or Insertion point is in its own line, where an index cannot tell.
  /// Moves the ends of a selection there first.
  func keepsLine(_ context: TextContext) async -> Bool
  func matches(_ snapshot: TextSnapshot) -> Bool
  func characterCount(in origin: UUID) -> Int?
  func characterCount(ifMatching expected: TextContext) -> Int?
  func textBeforeInsertionPoint(checking: (TextContext?) -> Bool)
    -> (snapshot: TextSnapshot, truncated: Bool, boundary: TextSnapshot?)?
  /// Optional native boundary when indexed range reads omit paragraph separators.
  func paragraphStart(in origin: UUID) -> Int?
  /// Recheck before the first content write, including after an async wait.
  /// Pass the original selection during preparation and indexed writes, or the exact range
  /// verified by the writer before replacing a temporary selection.
  func replace(
    _ snapshot: TextSnapshot, with text: FieldText, caret: CaretTarget,
    evidence: ReplacementEvidence, mayBegin: @MainActor (NSRange) -> Bool
  ) async -> WriteResult
  func replacementReadback(
    origin: UUID, range: NSRange, text: String, caret: CaretTarget, expectedCharacterCount: Int?,
    source: TextSnapshot?
  ) async -> TextSnapshot?
  /// Only change the Selection while the field and previous range still match.
  func select(
    _ range: NSRange, from expected: TextContext, maySelect: @MainActor () -> Bool,
    onMismatch: @MainActor (TextContext?) -> Void
  ) -> Bool
  func selectKeyboard(_ id: String) -> Bool
}

/// Source checks require the exact UTF-16 sequence, unlike Swift's canonical String equality.
func matchesSourceText(_ actual: String, expected: String) -> Bool {
  // Contiguous UTF-8 preserves the exact scalar sequence. Transcoding a foreign NSString
  // could repair unpaired surrogates, so keep comparing its original UTF-16 units.
  let match = actual.utf8.withContiguousStorageIfAvailable { lhs in
    expected.utf8.withContiguousStorageIfAvailable { rhs in
      guard lhs.count == rhs.count else { return false }
      guard let a = lhs.baseAddress, let b = rhs.baseAddress else { return lhs.isEmpty }
      return memcmp(a, b, lhs.count) == 0
    }
  }
  return match.flatMap { $0 } ?? actual.utf16.elementsEqual(expected.utf16)
}

// Editors may publish an ASCII space as NBSP. Keep the actual read text for Undo.
func matchesReplacementText(_ actual: String, expected: String) -> Bool {
  // Each permitted space-to-NBSP substitution adds one UTF-8 byte.
  if actual.isContiguousUTF8, expected.isContiguousUTF8, actual.utf8.count <= expected.utf8.count {
    return matchesSourceText(actual, expected: expected)
  }
  return actual.utf16.count == expected.utf16.count
    && zip(actual.utf16, expected.utf16).allSatisfy {
      $0 == $1 || ($0 == 0x00A0 && $1 == 0x0020)
    }
}

struct ReadbackDelay {
  private var milliseconds = 3

  mutating func wait(until deadline: ContinuousClock.Instant) async throws {
    try await Task.sleep(until: min(deadline, .now.advanced(by: .milliseconds(milliseconds))))
    milliseconds = milliseconds == 3 ? 5 : 10
  }
}

/// One layout command, from the first content submission until its bounded readback.
@MainActor final class LayoutWrite {
  private let origin: UUID
  private let resultEnd: Int
  private let pendingUnits: () -> Int
  private var previous: NSRange?
  private var sent: NSRange?
  private var suffix = Hasher()
  private(set) var typedUnits = 0
  private(set) var interrupted = false

  init(origin: UUID, resultEnd: Int, pendingUnits: @escaping () -> Int) {
    self.origin = origin
    self.resultEnd = resultEnd
    self.pendingUnits = pendingUnits
  }

  var submitted: Bool { sent != nil }
  var canContinue: Bool { !interrupted && typedUnits == 0 && pendingUnits() == 0 }

  func submit(_ range: NSRange, replacing selection: NSRange) {
    previous = selection
    sent = range
  }

  func interrupt() {
    if submitted { interrupted = true }
  }

  private static func append(_ text: String, to hash: inout Hasher) {
    for unit in text.utf16 { hash.combine(unit == 0x00A0 ? 0x20 : unit) }
  }

  func typed(_ text: String) {
    guard submitted else { return }
    typedUnits += text.utf16.count
    guard typedUnits <= InsertionPointText.readLimit else {
      interrupt()
      return
    }
    Self.append(text, to: &suffix)
  }

  /// The previous selection can remain visible until AX publishes the submitted chunk.
  func observe(_ context: TextContext?) {
    guard let sent, !interrupted else { return }
    guard let context, context.origin == origin else {
      interrupt()
      return
    }
    if NSMaxRange(sent) < resultEnd, !canContinue {
      interrupt()
      return
    }
    let selection = context.selection
    if selection == sent.endCaret {
      previous = nil
      return
    }
    if selection == previous || selection == sent { return }
    let offset = selection.location - resultEnd
    if NSMaxRange(sent) == resultEnd, selection.length == 0,
      offset > 0, offset <= typedUnits + pendingUnits()
    {
      return
    }
    interrupt()
  }

  /// Bound the new run while AX still shows the writer's selection. Detection must still
  /// observe the actual collapsed caret and committed text after the writer finishes.
  func typingContext(_ context: TextContext?) -> TextContext? {
    observe(context)
    guard !interrupted, let sent, let context,
      context.selection == previous || context.selection == sent
    else { return context }
    return TextContext(origin: origin, selection: sent.endCaret)
  }

  /// Verify a later insertion point only against the keys received during this write.
  func matchesSuffix(_ selection: NSRange, read: (NSRange) -> String?) -> Bool {
    guard !interrupted, typedUnits > 0, selection.length == 0,
      selection.location == resultEnd + typedUnits,
      let text = read(NSRange(location: resultEnd, length: typedUnits)),
      text.utf16.count == typedUnits
    else { return false }
    var observed = Hasher()
    Self.append(text, to: &observed)
    return observed.finalize() == suffix.finalize()
  }
}

enum ReplacementReadback {
  case settled(TextSnapshot)
  case restoringCaret(TextSnapshot)
  case collapsingSelection(TextContext)
  case waiting, interrupted

  @MainActor static func poll(
    context: @escaping @MainActor () -> TextContext?, _ probe: @MainActor () -> Self
  ) async -> TextSnapshot? {
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(750))
    var delay = ReadbackDelay()
    var verifiedText: TextSnapshot?
    var pendingCaret: TextContext?
    while !Task.isCancelled, ContinuousClock.now < deadline {
      switch probe() {
      case .settled(let snapshot): return Task.isCancelled ? nil : snapshot
      case .interrupted: return nil
      case .restoringCaret(let snapshot):
        pendingCaret = snapshot.context
        verifiedText = snapshot
      case .collapsingSelection(let before):
        pendingCaret = before
        verifiedText = nil
      case .waiting: verifiedText = nil
      }
      do { try await delay.wait(until: deadline) } catch { break }
    }
    // Cancellation cannot retract an accepted setter. Observe only, under the same deadline.
    if Task.isCancelled, let pendingCaret {
      _ = await TemporarySelection.observe(from: pendingCaret, until: deadline, context: context)
    }
    return Task.isCancelled ? nil : verifiedText
  }
}

extension TextAccess {
  public var keyboardIsElsewhere: Bool { false }
  public var isSilent: Bool { false }
  public func refusal(toReplace snapshot: TextSnapshot) -> CommandStatus? { nil }
  public func refusal(toReplace snapshot: TextSnapshot, with text: String) -> CommandStatus? { nil }
  public func refusal(toPasteOver context: TextContext) -> CommandStatus? { nil }
  public func keepsLine(_ context: TextContext) async -> Bool { true }

  public func replace(
    _ snapshot: TextSnapshot, with text: FieldText, caret: CaretTarget,
    mayBegin: @MainActor () -> Bool = { true }
  ) async -> WriteResult {
    await replace(
      snapshot, with: text, caret: caret, evidence: .init(), mayBegin: { _ in mayBegin() })
  }

  public func read(_ range: NSRange, in origin: UUID) -> String? {
    read(range, in: origin, checking: { _ in true })
  }

  func matchesContext(
    _ expected: TextContext, onMismatch: @MainActor (TextContext?) -> Void
  ) -> Bool {
    let current = context
    guard current == expected else {
      onMismatch(current)
      return false
    }
    return true
  }

  public func select(
    _ range: NSRange, from expected: TextContext,
    onMismatch: @MainActor (TextContext?) -> Void = { _ in }
  ) -> Bool {
    select(range, from: expected, maySelect: { true }, onMismatch: onMismatch)
  }

  public var isTerminal: Bool { false }

  public func characterCount(in origin: UUID) -> Int? { nil }

  public func characterCount(ifMatching expected: TextContext) -> Int? {
    let count = characterCount(in: expected.origin)
    return context == expected ? count : nil
  }

  public func paragraphStart(in origin: UUID) -> Int? { nil }

  public func replacementReadback(
    origin: UUID, range: NSRange, text: String, caret: CaretTarget = .endOfResult,
    expectedCharacterCount: Int? = nil
  ) async -> TextSnapshot? {
    await replacementReadback(
      origin: origin, range: range, text: text, caret: caret,
      expectedCharacterCount: expectedCharacterCount, source: nil)
  }

  public func replacementReadback(
    origin: UUID, range: NSRange, text: String, caret: CaretTarget, expectedCharacterCount: Int?,
    source: TextSnapshot?
  ) async -> TextSnapshot? {
    await waitForReplacement(
      origin: origin, range: range, text: text, caret: caret,
      expectedCharacterCount: expectedCharacterCount, observing: source?.restoreSelection,
      layout: source?.layoutWrite,
      read: { read(range, in: origin) }, confirm: { context == $0 })
  }

  func verifiedReplacement(
    origin: UUID, range: NSRange, text: String, caret: CaretTarget,
    expectedCharacterCount: Int?, source: TextSnapshot, placeholder: DictationPlaceholder?
  ) async -> (snapshot: TextSnapshot, count: Int?)? {
    guard let placeholder, let expectedCharacterCount else {
      guard
        let result = await replacementReadback(
          origin: origin, range: range, text: text, caret: caret,
          expectedCharacterCount: expectedCharacterCount, source: source)
      else { return nil }
      return (result, expectedCharacterCount)
    }
    var verifiedCount = expectedCharacterCount
    let end = NSMaxRange(range)
    guard
      let result = await waitForReplacement(
        origin: origin, range: range, text: text, caret: caret,
        expectedCharacterCount: expectedCharacterCount,
        checkCount: { expected in
          guard let count = self.characterCount(in: origin) else { return false }
          if count != expected {
            switch placeholder {
            case .inserting:
              guard count == end, expected - count == 1 else { return false }
            case .deleting:
              guard expected == end, count - expected == 1,
                self.read(NSRange(location: end, length: 1), in: origin) == "\n"
              else { return false }
            }
          }
          verifiedCount = count
          return true
        },
        read: { self.read(range, in: origin) }, confirm: { self.context == $0 })
    else { return nil }
    return (result, verifiedCount)
  }

  func waitForReplacement(
    origin: UUID, range: NSRange, text: String, caret: CaretTarget,
    expectedCharacterCount: Int? = nil,
    observing restore: RestoreSelection? = nil, layout: LayoutWrite? = nil,
    checkCount: ((Int) -> Bool)? = nil, read: @MainActor () -> String?,
    confirm: @MainActor (TextContext) -> Bool
  ) async -> TextSnapshot? {
    // AX can acknowledge a write before publishing the new text and caret.
    let end = NSRange(location: NSMaxRange(range), length: 0)
    var collapsed = false
    var restoringFrom: NSRange?
    @MainActor func currentContext() -> TextContext? { context }
    return await ReplacementReadback.poll(context: currentContext) {
      guard let after = context, after.origin == origin else { return .interrupted }
      layout?.observe(after)
      guard layout?.interrupted != true else { return .interrupted }
      let followsTyping =
        layout?.matchesSuffix(after.selection) { self.read($0, in: origin) } == true
      let needsCollapse = caret == .endOfResult && after.selection != end && !followsTyping
      guard !needsCollapse || (!collapsed && after.selection == range),
        let actual = read(), matchesReplacementText(actual, expected: text)
      else { return .waiting }
      if let expectedCharacterCount {
        let extra = followsTyping ? (layout?.typedUnits ?? 0) : 0
        let (expected, overflow) = expectedCharacterCount.addingReportingOverflow(extra)
        guard !overflow, checkCount?(expected) ?? (characterCount(in: origin) == expected)
        else { return .waiting }
      }
      guard let confirmed = context, confirmed.origin == origin, !Task.isCancelled else {
        return .interrupted
      }
      // A typed suffix or the editor's own collapse can arrive during the range read.
      layout?.observe(confirmed)
      guard layout?.interrupted != true else { return .interrupted }
      guard confirmed == after else { return .waiting }
      guard confirm(confirmed), !Task.isCancelled else { return .waiting }
      if needsCollapse {
        // Chromium can leave the result selected. Collapse it once, then verify again.
        guard layout?.canContinue != false else { return .waiting }
        collapsed = true
        restore?.step = .select(end)
        return select(end, from: after) ? .collapsingSelection(after) : .waiting
      }
      let verified = TextSnapshot(context: after, range: range, text: actual)
      if let restoringFrom {
        return after.selection == restoringFrom ? .restoringCaret(verified) : .settled(verified)
      }
      if case .bestEffort(let selection) = caret, after.selection != selection,
        after.selection == end || after.selection == range
      {
        restore?.requestCaret(selection, from: after)
        if select(selection, from: after) {
          restoringFrom = after.selection
          return .restoringCaret(verified)
        }
      }
      return .settled(verified)
    }
  }

  public func matches(_ snapshot: TextSnapshot) -> Bool {
    guard context == snapshot.context,
      read(snapshot.range, in: snapshot.context.origin).map({
        matchesSourceText($0, expected: snapshot.text)
      }) == true
    else { return false }
    return matchesNativeParagraph(snapshot)
  }

  func matchesNativeParagraph(_ snapshot: TextSnapshot) -> Bool {
    snapshot.allowsParagraphStart(paragraphStart(in: snapshot.context.origin))
  }

  /// Whether a word that Pim selected can still be selected after a write that did not happen. It
  /// asks the app once more, and only when the app missed the answer before.
  func mayKeepSelection(of snapshot: TextSnapshot, evidence: ReplacementEvidence) -> Bool {
    guard evidence.missedSelection, snapshot.context.selection.length == 0 else { return false }
    // A missed answer can give the same field a new origin.
    guard let selection = context?.selection else { return true }
    return selection.length > 0 && NSMaxRange(selection) == NSMaxRange(snapshot.range)
  }

  /// Whether the word is still seen selected after a submission without a result. Pim only looks.
  /// A slow page can take the key later, while its browser answers with the old text. Without the
  /// selection that key would put the fix beside the word.
  func stillSelects(_ snapshot: TextSnapshot) -> Bool {
    guard snapshot.context.selection.length == 0, let current = context,
      current.origin == snapshot.context.origin
    else { return false }
    return current.selection.length > 0
      && NSMaxRange(current.selection) == NSMaxRange(snapshot.range)
  }

  /// An Undo record outlives Selection changes: the same Text origin still holds the result.
  public func holds(_ snapshot: TextSnapshot) -> Bool {
    read(snapshot.range, in: snapshot.context.origin)
      .map { matchesSourceText($0, expected: snapshot.text) } == true
  }
}

@MainActor public final class CommandController {
  package typealias AIResponse = (text: String, modelName: String?)

  private struct TypingCapture {
    let origin: UUID
    /// Older input may land after this run's first callback.
    let interruptedEnd: Int
    let latestStart: Int
    let observedCaret: Int
    /// Possible carets after all captured keys commit.
    var ends: ClosedRange<Int>
    var caret: Int
    var sawValueChange = false
    var run = TypingRun()
    var fingerprint = Hasher()

    func following(
      _ context: TextContext, adding units: Int = 0, ahead: Int, asynchronous: Bool = false
    ) -> Self? {
      let loc = context.selection.location
      let end = ends.upperBound + units
      let latestCaret = (asynchronous ? end : ends.upperBound) + ahead
      guard context.origin == origin, context.selection.length == 0,
        loc >= caret, loc <= latestCaret
      else { return nil }
      var next = self
      next.ends = max(ends.lowerBound + units, loc - ahead)...end
      next.caret = loc
      return next
    }

    private static func normalized(_ unit: UInt16) -> Int {
      unit == 0x00A0 ? 0x20 : Int(unit)
    }

    mutating func record(_ text: String, layout: KeyboardLayout) {
      run.append(text, layout: layout)
      // Keep no earlier words. Only an uncertain start can require comparing the entire burst.
      guard ends.lowerBound < ends.upperBound,
        ends.upperBound - latestStart <= InsertionPointText.readLimit
      else { return }
      for unit in text.utf16 { fingerprint.combine(Self.normalized(unit)) }
    }

    func allowsAuto(in window: TextSnapshot) -> Bool {
      let end = window.context.selection.location
      guard end >= caret, end > interruptedEnd else { return false }
      if end == ends.upperBound { return true }
      let progress = end - observedCaret
      guard progress > 0 || sawValueChange else { return false }

      // No proper prefix of a single Typing run can end in Space.
      let count = ends.upperBound - latestStart
      let beforeRun = count - run.text.utf16.count
      if let last = run.text.utf16.last, Self.normalized(last) == 0x20,
        beforeRun == 0 || end - latestStart > beforeRun
      {
        return true
      }

      // A value change can belong to an earlier Space. Check the bounded read against all
      // captured keys, then refuse if a shorter delivered prefix could explain the same suffix.
      guard progress <= count, window.text.utf16.count >= count else { return false }
      let units = window.text.utf16.suffix(count).map(Self.normalized)
      var observed = Hasher()
      for unit in units { observed.combine(unit) }
      guard observed.finalize() == fingerprint.finalize() else { return false }
      return !(max(1, progress)..<count).contains { length in
        units.prefix(length).elementsEqual(units.suffix(length))
      }
    }
  }

  private let field: any TextAccess
  private let generate: @MainActor (Command, String, Settings) async throws -> AIResponse
  private var capture: TypingCapture?
  private var interruptedTyping: (origin: UUID, caret: Int, end: Int)?
  private var discardingQueuedTyping = false
  private var queuedObservation: (context: TextContext, valueChanged: Bool)?
  private var generation = UUID()
  package private(set) var valueRevision = UUID()
  private var smartFixTarget: (id: UUID, context: TextContext)?
  package let corrections = RunningCorrections()
  private var layoutWrite: LayoutWrite?
  package var hasSubmittedLayout: Bool { layoutWrite?.submitted == true }
  /// Layout, AI or Undo text has reached the field, or is about to in this same step.
  package var hasSubmittedWrite: Bool { hasSubmittedLayout || restoreSelection?.began == true }
  package var typedDuringLayout: Bool { (layoutWrite?.typedUnits ?? 0) > 0 }
  private var pending: TextSnapshot?
  private var candidate: (snapshot: TextSnapshot, window: TextSnapshot, result: LayoutCandidate)?
  private enum RepeatAction { case undo, redo }

  // Keep only a process-local fingerprint of delivered keys for this Undo lifetime.
  private struct TypedSuffix {
    var units = 0
    var fingerprint = Hasher()

    mutating func append(_ text: String) {
      units += text.utf16.count
      for unit in text.utf16 { fingerprint.combine(UInt64(unit == 0x00A0 ? 0x0020 : unit)) }
    }

    func matches(_ text: String) -> Bool {
      var actual = Self()
      actual.append(text)
      return units == actual.units && fingerprint.finalize() == actual.fingerprint.finalize()
    }
  }

  private struct UndoRecord {
    var suggestion: UUID?
    let before: String
    let after: TextSnapshot
    let keyboard: String?
    let characterCount: Int?
    let recordedAt = ContinuousClock.now
    var repeatAction: RepeatAction?
    var countWhenSelected: Int?
    var lastSelection: NSRange
    var restoring = false
    var typed = TypedSuffix()
    let verifiedLength: Int
    var typingStart: Int
    var observedGrowth = 0
  }

  private var undo: UndoRecord? {
    didSet { if undo == nil { field.readObserver = nil } }
  }
  private var undoLifetime = UUID()
  private var restoreSelection: RestoreSelection?
  package private(set) var undoSelectionRevision = UUID()
  /// A submitted edit supersedes the previous result and its reason for losing Undo.
  private var undoLostToEdit: (origin: UUID, lifetime: UUID)?
  /// UTF-16 units from typing keystrokes already released by the background event tap and queued
  /// for `@MainActor`, so `validateContext()` and async `typed()` tolerate post-commit carets
  /// without letting uncommitted keys or moved carets authorize Auto detection.
  public var pendingTypingUnits: @MainActor () -> Int = { 0 }
  package var hasPendingAutoInterruption: @MainActor () -> Bool = { false }
  /// A letter, arrow, shortcut or click that the app may already have and main has not handled.
  /// Handled, each one would end a command that has not written yet.
  package var hasPendingKeyOrClick: @MainActor () -> Bool = { false }
  public var onUndoInvalidated: () -> Void = {}
  /// A Replacement was sent to the field before verification; superseded history must retire.
  public var onWriteSubmitted: () -> Void = {}
  /// A Replacement was verified and its original is now held; the owner starts its lifetime here.
  public var onUndoRecorded: () -> Void = {}
  /// The latest primary-key Replacement covered more than the last Word span, so it is announced.
  public private(set) var replacedBeyondLastWordSpan = false
  package private(set) var requiresVerifiedLayout = false
  package var hasSmartFixTarget: Bool { smartFixTarget != nil }

  public init(
    field: any TextAccess,
    generate: @escaping @MainActor (Command, String, Settings) async throws -> String = { _, _, _ in
      throw CancellationError()
    }
  ) {
    self.field = field
    self.generate = { command, text, settings in
      (try await generate(command, text, settings), nil)
    }
  }

  package init(
    field: any TextAccess,
    generateResponse: @escaping @MainActor (Command, String, Settings) async throws -> AIResponse
  ) {
    self.field = field
    self.generate = generateResponse
  }

  /// Called before or asynchronously after a physical key is delivered to the target field. Only
  /// Automatic detection captures typing; the Typing run signals typing here without reading text.
  public func typed(_ text: String, layout: KeyboardLayout, asynchronous: Bool = false) {
    if hasSubmittedLayout {
      layoutWrite?.typed(text)
    } else {
      invalidatePendingInput()
    }
    if asynchronous && discardingQueuedTyping {
      interruptedTyping?.end += text.utf16.count
      discardingQueuedTyping = pendingTypingUnits() > 0
      queuedObservation = nil
      return
    }
    guard let context = typingContext(), context.selection.length == 0 else {
      if missedLayoutRead { endCapture() } else { contextChanged() }
      return
    }
    if context.origin == undo?.after.context.origin { noteUndoTyping(text) }
    let units = text.utf16.count
    let ahead = asynchronous ? max(0, pendingTypingUnits()) : 0
    var next =
      capture?.following(context, adding: units, ahead: ahead, asynchronous: asynchronous)
      ?? startCapture(in: context, units: units, queued: asynchronous ? units + ahead : 0)
    interruptedTyping = nil
    next.record(text, layout: layout)
    queuedObservation = nil
    capture = next
  }

  package func noteUndoTyping(_ text: String) {
    // What is typed in a panel, such as Spotlight, never reaches the field of the record.
    guard let undo, !field.keyboardIsElsewhere else { return }
    guard text.utf16.count <= InsertionPointText.readLimit - undo.typed.units else {
      expireUndo()
      return
    }
    self.undo?.typed.append(text)
  }

  private func typingContext() -> TextContext? {
    let context = field.context
    guard let layoutWrite, layoutWrite.submitted, context != nil || !missedLayoutRead
    else { return context }
    return layoutWrite.typingContext(context)
  }

  /// An exhausted input budget cannot prove that focus moved. Readback still decides.
  private var missedLayoutRead: Bool {
    hasSubmittedLayout && FocusedElement.isInputQuery && FocusedElement.timedOutInCurrentBudget
  }

  private func startCapture(in context: TextContext, units: Int, queued: Int) -> TypingCapture {
    let loc = context.selection.location
    let observed = queued > 0 ? queuedCaret(in: context, within: queued) : nil
    var earliest = max(0, loc - queued)
    var interruptedEnd = 0
    if queued > 0, let prior = interruptedTyping, prior.origin == context.origin,
      loc >= prior.caret, loc <= prior.end + queued
    {
      earliest = max(earliest, prior.caret)
      interruptedEnd = prior.end
    }
    let latest = max(loc, interruptedEnd)
    return TypingCapture(
      origin: context.origin, interruptedEnd: interruptedEnd, latestStart: latest,
      observedCaret: max(observed ?? loc, interruptedEnd),
      ends: (earliest + units)...(latest + units), caret: loc,
      sawValueChange: observed != nil && queuedObservation?.valueChanged == true)
  }

  package func typingQueueDrained() {
    discardingQueuedTyping = false
    queuedObservation = nil
  }

  private func queuedCaret(in context: TextContext, within units: Int) -> Int? {
    guard let queued = queuedObservation?.context, queued.origin == context.origin,
      queued.selection.length == 0, context.selection.length == 0,
      (0...units).contains(context.selection.location - queued.selection.location)
    else { return nil }
    return queued.selection.location
  }

  package func manualInput(_ text: String) {
    layoutWrite?.typed(text)
    endLayoutRepeat()
    noteUndoTyping(text)
  }

  // Input ends the same-key gesture. Explicit Undo can still restore an untouched result.
  package func endLayoutRepeat() {
    // The transport may select the result itself while preparing a Redo.
    if undo?.repeatAction == .redo, undo?.restoring == false {
      expireUndo()
    } else {
      undo?.repeatAction = nil
    }
  }

  private func invalidatePendingInput() {
    endLayoutRepeat()
    generation = UUID()
    pending = nil
    candidate = nil
  }

  /// Full reset: pending work, the Typing run and the Undo record.
  public func invalidate() {
    undo = nil
    undoLostToEdit = nil
    contextChanged()
    interruptedTyping = nil
  }

  /// Input, focus and mode changes end pending work and the Typing run. The Undo record stays:
  /// it is valid while its Text origin still holds the result.
  public func contextChanged() {
    layoutWrite?.interrupt()
    invalidatePendingInput()
    endCapture()
  }

  private func endCapture() {
    // Draining callbacks says nothing about which keys the editor has inserted. Keep only
    // the positions an interrupted prefix could still explain, even across a second queue.
    if let capture {
      interruptedTyping = (capture.origin, capture.caret, capture.ends.upperBound)
    }
    discardingQueuedTyping = (capture != nil || discardingQueuedTyping) && pendingTypingUnits() > 0
    capture = nil
    queuedObservation = nil
  }

  package func expireTypingRun() {
    capture = nil
    candidate = nil
  }

  /// `checkingUndo` reads the field for the Undo record; callers poll it only while that is shown.
  public func validateContext(checkingUndo: Bool = true) {
    if let smartFixTarget, field.context != smartFixTarget.context { self.smartFixTarget = nil }
    if hasSubmittedLayout, capture == nil { _ = typingContext() }
    if let pending, !field.matches(pending) { contextChanged() }
    if checkingUndo { dropUndoUnlessHeld() }
    if let candidate, !field.matches(candidate.window) { self.candidate = nil }
    let ahead = max(0, pendingTypingUnits())
    if queuedObservation != nil,
      ahead == 0 || field.context.flatMap({ queuedCaret(in: $0, within: ahead) }) == nil
    {
      queuedObservation = nil
    }
    guard let origin = capture?.origin else { return }
    guard let context = typingContext(), context.origin == origin,
      let next = capture?.following(context, ahead: ahead)
    else {
      if !hasSubmittedLayout, let restoreSelection, restoreSelection.began,
        !restoreSelection.moved, field.context?.origin == origin
      {
        // Pim's own write moves the caret away from the Typing run. That ends the run and not the
        // command, or Undo would leave the keyboard language behind.
        endCapture()
        candidate = nil
      } else if !missedLayoutRead {
        contextChanged()
      }
      return
    }
    capture = next
  }

  /// Notices a field that is another one now. Reads no text.
  package func rereadField() { _ = field.context }

  /// `valueChanged` is true when the field reports new text rather than a moved Selection.
  public func textDidChange(valueChanged: Bool = false, checkingUndo: Bool = true) {
    if capture == nil, pendingTypingUnits() > 0 {
      if queuedObservation == nil, let context = field.context {
        queuedObservation = (context, valueChanged)
      } else if valueChanged {
        queuedObservation?.valueChanged = true
      }
    }
    if pending != nil { contextChanged() }
    let current = undo == nil && restoreSelection == nil ? nil : field.context
    let movement = current.map(undoSelectionChange)
    // Some editors report a value change for our own selection. A partial match can hide
    // a shifted duplicate, so only a measured whole-field selection can explain that event.
    if valueChanged,
      movement != .requested || current?.selection != restoreSelection?.wholeFieldSource
    {
      valueRevision = UUID()
    }
    var delayedCaret = false
    if valueChanged, movement != .requested, let undo, let current,
      NSMaxRange(current.selection) <= undo.after.range.location
    {
      // An edit before the result moves it. The same text can sit at the old offsets by chance,
      // so the record ends here instead of trusting a readback. Some web views report a value
      // change for a moved Insertion point, so "edited" is claimed only when the text differs.
      let held = field.holds(undo.after)
      // Chromium can briefly report a collapsed caret at zero after publishing the result.
      let mayBeDelayedAtStart =
        undo.after.range.location == 0 && current.selection == NSRange(location: 0, length: 0)
        && held && field.context?.origin == undo.after.context.origin
        && undo.recordedAt.duration(to: .now) <= .milliseconds(800)
      // A deletion at zero can move identical text into the old range. Check the field length
      // before accepting a value notification as the editor's delayed caret update.
      let countMatches: Bool? =
        mayBeDelayedAtStart
        ? undo.characterCount.flatMap { count in
          guard let actual = field.characterCount(in: current.origin),
            actual >= NSMaxRange(undo.after.range)
          else { return nil }
          return actual == count
        } : nil
      let inconclusive = FocusedElement.isInputQuery && FocusedElement.timedOutInCurrentBudget
      delayedCaret = countMatches == true && restoreSelection == nil
      if countMatches != true, !inconclusive {
        expireUndo(editedIn: held && countMatches != false ? nil : undo.after.context.origin)
      }
    }
    if movement == .external, !delayedCaret, let current {
      recordSelectionMove(current.selection)
    }
    validateContext(checkingUndo: valueChanged || checkingUndo)
    if valueChanged { capture?.sawValueChange = true }
    if let current {
      observeUndoSelection(
        current, checkedResult: valueChanged || checkingUndo, valueChanged: valueChanged)
    }
  }

  private func recordSelectionMove(_ selection: NSRange) {
    undoSelectionRevision = UUID()
    undo?.lastSelection = selection
    endLayoutRepeat()
  }

  private func undoSelectionChange(_ current: TextContext) -> RestoreSelection.Change {
    if let restoreSelection { return restoreSelection.observe(current) }
    guard let undo else { return .unchanged }
    return current.origin == undo.after.context.origin && current.selection == undo.lastSelection
      ? .unchanged : .external
  }

  // A dedicated Undo may start anywhere in the field, even without a prior AX notification.
  package func prepareDedicatedUndo() {
    guard hasUndo, let current = FocusedElement.withInputBudget({ field.context }),
      current.origin == undo?.after.context.origin
    else { return }
    undo?.lastSelection = current.selection
    if current != undo?.after.context { endLayoutRepeat() }
  }

  // AX counts can lag the Selection or text returned by the same check.
  private func fieldCount(in context: TextContext, including range: NSRange? = nil) -> Int? {
    let observer = field.readObserver
    let minimum = max(NSMaxRange(context.selection), range.map(NSMaxRange) ?? 0)
    guard let count = field.characterCount(in: context.origin), count >= minimum else { return nil }
    observer?.observe(context.origin, .count(count))
    return count
  }

  // Only an uninterrupted selection check can clear an earlier overlap.
  private func confirmRead(_ context: TextContext, token: UUID, revision: UUID, count: Int?)
    -> Bool
  {
    guard field.context == context, isCurrent(token), revision == valueRevision else {
      return false
    }
    if let count { observeUndoSelection(context, observedCount: count) }
    return true
  }

  private func observeUndoSelection(
    _ current: TextContext, observedCount: Int? = nil, checkedResult: Bool = false,
    valueChanged: Bool = false
  ) {
    guard let undo, current.origin == undo.after.context.origin else { return }
    // Even a lagging or unavailable field count cannot explain a selection beyond the draft.
    if exceedsUndoLength(NSMaxRange(current.selection), undo) {
      expireUndo()
      return
    }
    let overlaps = NSIntersectionRange(current.selection, undo.after.range).length > 0
    // Freeze the insertion point before the first delivered key. The original field length
    // includes trailing text and is only a size check, not the start of that key sequence.
    let end = NSMaxRange(current.selection)
    if undo.typed.units == 0, !valueChanged, pendingTypingUnits() == 0,
      current.selection.location >= NSMaxRange(undo.after.range), end <= undo.verifiedLength,
      current.selection.length == 0 || observedCount == undo.verifiedLength
    {
      self.undo?.typingStart = end
    }
    let selectsContinuation =
      undo.typed.units > 0 && current.selection.length > 0
      && current.selection.location >= undo.typingStart
    guard
      valueChanged || overlaps || undo.countWhenSelected != nil || selectsContinuation,
      let count = observedCount
        ?? fieldCount(in: current, including: checkedResult ? undo.after.range : nil)
    else { return }
    self.undo?.countWhenSelected = overlaps ? count : nil
  }

  // Pending keys may delay a decision while the tap drains, but cannot authorize a restore.
  private func exceedsUndoLength(_ count: Int, _ record: UndoRecord) -> Bool {
    let growth = count - record.verifiedLength
    return growth > record.typed.units && growth - record.typed.units > max(0, pendingTypingUnits())
  }

  private func verifiedUndoCount(_ record: UndoRecord, at selection: NSRange) -> Int? {
    let origin = record.after.context.origin
    guard let count = field.characterCount(in: origin),
      count >= max(NSMaxRange(record.after.range), NSMaxRange(selection))
    else { return nil }
    guard record.typed.units > 0 else { return count == record.verifiedLength ? count : nil }
    guard count - record.verifiedLength == record.typed.units, pendingTypingUnits() == 0 else {
      return nil
    }
    // Read only on explicit Undo. A matching prefix or the right number of keys is insufficient.
    let range = NSRange(location: record.typingStart, length: record.typed.units)
    guard let suffix = field.read(range, in: origin), record.typed.matches(suffix) else {
      return nil
    }
    return count
  }

  /// Ends the Undo record after its lifetime; typing never extends it.
  public func expireUndo() {
    expireUndo(editedIn: nil)
  }

  private func expireUndo(editedIn origin: UUID?) {
    let lifetime = undoLifetime
    undoLifetime = UUID()
    guard let undo else { return }
    self.undo = nil
    undoLostToEdit = origin.map { ($0, lifetime) }
    // A restore's own write can notify observers before its readback finishes.
    guard !undo.restoring else { return }
    onUndoInvalidated()
  }

  private func dropUndoUnlessHeld() {
    guard let undo, !field.holds(undo.after), self.undo != nil else { return }
    // A background 80 ms input-budget timeout cannot prove the result changed or left its origin.
    if FocusedElement.isInputQuery && FocusedElement.timedOutInCurrentBudget { return }
    let origin = undo.after.context.origin
    expireUndo(editedIn: field.context?.origin == origin ? origin : nil)
  }

  private var canAutoCorrect: Bool {
    pendingTypingUnits() == 0 && !hasPendingAutoInterruption()
      && KeyboardLayout(sourceID: field.keyboardID) != nil
  }

  /// Automatic detection over the text before the Insertion point, read from the field now.
  /// Load exceptions only when the detector finds a candidate to check.
  /// `acceptDetection()` performs the Replacement.
  public func detect(
    _ mode: DetectionMode, autoConvertsOnSpace: Bool = true,
    exceptions: @autoclosure () -> LayoutExceptions = .init()
  ) -> LayoutCandidate? {
    candidate = nil
    guard let capture, let layout = capture.run.layout, canAutoCorrect,
      let context = field.context, context.origin == capture.origin,
      context.selection.length == 0, capture.ends.contains(context.selection.location),
      let window = field.textBeforeInsertionPoint(), window.snapshot.context == context,
      InsertionPointText.endsWithTypingRun(window.snapshot.text, run: capture.run.text),
      capture.allowsAuto(in: window.snapshot),
      let found = LayoutDetection.detect(
        before: window.snapshot.text, mode: mode, truncated: window.truncated,
        autoConvertsOnSpace: autoConvertsOnSpace),
      found.layout == layout,
      !field.isTerminal || Command.countableInTerminal(found.source)
    else { return nil }
    let protection = exceptions().protection(in: window.snapshot.text)
    guard
      let found = eligibleCandidate(
        found, in: window.snapshot.text, protected: protection.ranges, mode: mode,
        autoConvertsOnSpace: autoConvertsOnSpace),
      !protection.ranges.intersects(integersIn: found.range.location..<NSMaxRange(found.range)),
      let converted = protection.preservingPunctuation(
        found.converted, original: found.source, range: found.range), converted != found.source
    else { return nil }
    let range = NSRange(
      location: window.snapshot.range.location + found.range.location, length: found.range.length)
    var checked: TextSnapshot
    if !window.truncated, let boundary = window.boundary {
      guard boundary.context == context,
        NSMaxRange(boundary.range) == window.snapshot.range.location
      else { return nil }
      checked = TextSnapshot(
        context: context, range: NSUnionRange(boundary.range, window.snapshot.range),
        text: boundary.text + window.snapshot.text)
    } else {
      checked = window.snapshot
    }
    var source = TextSnapshot(context: context, range: range, text: found.source)
    // Only a marker that delimited the original read must remain identical.
    checked.autoWindow = .init(
      text: checked.text, sourceStart: range.location,
      requiredParagraphStart: window.truncated ? nil : checked.nativeParagraphStart)
    source.autoWindow = checked.autoWindow
    let result = LayoutCandidate(
      range: found.range, source: found.source, converted: converted, layout: found.layout)
    candidate = (source, checked, result)
    return result
  }

  private func eligibleCandidate(
    _ found: LayoutCandidate, in text: String, protected: IndexSet, mode: DetectionMode,
    autoConvertsOnSpace: Bool
  ) -> LayoutCandidate? {
    let boundary = protected.rangeView.filter {
      $0.lowerBound < NSMaxRange(found.range) && $0.upperBound > found.range.location
    }.map(\.upperBound).max()
    guard let boundary else { return found }
    let source = text as NSString
    guard boundary < source.length else { return nil }
    let suffix = source.substring(from: boundary)
    guard
      let result = LayoutDetection.detect(
        before: suffix, mode: mode, truncated: false,
        autoConvertsOnSpace: autoConvertsOnSpace),
      result.layout == found.layout
    else { return nil }
    return LayoutCandidate(
      range: NSRange(location: boundary + result.range.location, length: result.range.length),
      source: result.source, converted: result.converted, layout: result.layout)
  }

  public var hasCandidate: Bool { candidate != nil }
  package var autoField: UUID? { candidate?.snapshot.context.origin }
  package var canRepeatLayout: Bool { undo?.restoring == false && undo?.repeatAction != nil }
  public var hasUndo: Bool { undo?.restoring == false && undo?.repeatAction != .redo }
  public var hasTypingRun: Bool { capture != nil }

  public func acceptDetection(switchKeyboard: Bool = true) async -> CommandStatus {
    await acceptDetection(switchKeyboard: switchKeyboard, eligible: { true })
  }

  package func acceptDetection(
    switchKeyboard: Bool = true, eligible: () -> Bool
  ) async -> CommandStatus {
    replacedBeyondLastWordSpan = false
    guard let candidate else { return .nothingToConvert }
    contextChanged()
    let token = generation
    guard canAutoCorrect, field.matches(candidate.window) else { return .stale }
    interruptedTyping = nil
    let before = (candidate.window.text as NSString).substring(
      to: candidate.snapshot.range.location - candidate.window.range.location)
    let status = await replace(
      candidate.snapshot, with: candidate.result.converted, isLayout: true,
      switchingTo: switchKeyboard ? candidate.result.layout.afterFix(behind: before) : nil,
      token: token
    ) { selection in
      self.holdsAutoWindow(candidate.window, selection: selection)
        && self.canAutoCorrect && eligible() && self.isCurrent(token)
    }
    return status
  }

  private func holdsAutoWindow(_ window: TextSnapshot, selection: NSRange) -> Bool {
    let expected = TextContext(origin: window.context.origin, selection: selection)
    guard field.context == expected,
      let actual = field.read(window.range, in: expected.origin, checking: { $0 == expected }),
      matchesSourceText(actual, expected: window.text), field.context == expected
    else { return false }
    return selection != window.context.selection
      || (field.matchesNativeParagraph(window) && field.context == expected)
  }

  /// Only consecutive layout commands on an unchanged result share a range.
  /// A command that finds nothing to work on leaves the current Undo record alone.
  public func perform(
    _ command: Command, settings: Settings,
    onRefusal: (@escaping @MainActor (String?) -> Bool) -> Void = { _ in }
  ) async -> CommandStatus {
    if !command.isLayout {
      replacedBeyondLastWordSpan = false
      requiresVerifiedLayout = false
      let selection: AISelection
      switch selectedTextForAI() {
      case .success(let source): selection = source
      case .failure(let status): return status
      }
      invalidate()
      pending = selection.snapshot
      let token = generation
      let reply = await generateAI(command, source: selection.text, settings: settings)
      guard isCurrent(token), stillSelects(selection) else {
        if token == generation { pending = nil }
        return .stale
      }
      pending = nil
      switch reply {
      case .success(let response): return await replaceAI(selection, with: response.text)
      case .failure(let status): return status
      }
    }
    return await performLayout(
      settings: settings, preflight: layoutPreflight, expected: nil, sourceReadable: true,
      typed: "", onRefusal: onRefusal)
  }

  package struct LayoutPreflight {
    fileprivate let token: UUID
    fileprivate let revision: UUID
  }

  package var layoutPreflight: LayoutPreflight {
    LayoutPreflight(token: generation, revision: valueRevision)
  }

  /// `typed` is what Pim saw typed up to the Insertion point, if it holds a letter.
  package func performLayout(
    settings: Settings, preflight: LayoutPreflight, expected: TextContext?, sourceReadable: Bool,
    typed: String, onRefusal: (@escaping @MainActor (String?) -> Bool) -> Void
  ) async -> CommandStatus {
    replacedBeyondLastWordSpan = false
    requiresVerifiedLayout = false
    // A failed read can still have seen a different caret or Selection.
    var interrupted = false
    func current() -> Bool {
      !interrupted && isCurrent(preflight.token) && valueRevision == preflight.revision
    }
    let observed = field.context
    guard current(), expected == nil || observed == expected else { return .stale }
    guard let context = observed else { return .unavailable }
    func check(_ observed: TextContext?) -> Bool {
      if observed != context { interrupted = true }
      return current()
    }
    func unavailable() -> CommandStatus {
      guard current() else { return .stale }
      // Copy and Paste would meet the same lines.
      if let refusal = field.refusal(toPasteOver: context) { return refusal }
      onRefusal { _ in check(self.field.context) }
      return .unavailable
    }
    guard sourceReadable else { return unavailable() }
    let token = preflight.token
    let revision = preflight.revision
    if let record = undo, let action = record.repeatAction {
      if context == record.after.context, field.matches(record.after), pendingTypingUnits() == 0 {
        requiresVerifiedLayout = true
        return await restore(context, repeating: action)
      }
      endLayoutRepeat()
    }
    let isSelection = context.selection.length > 0
    let smartFix = isSelection && settings.smartFix
    let undoRange = undo?.after.context.origin == context.origin ? undo?.after.range : nil
    func confirmSource() -> Bool {
      guard let undoRange else { return true }
      // A Smart Fix must finish its second read before it can clear an earlier overlap.
      let overlaps = NSIntersectionRange(context.selection, undoRange).length > 0
      let needsCount = overlaps || (!smartFix && undo?.countWhenSelected != nil)
      let count = needsCount ? fieldCount(in: context) : nil
      return confirmRead(context, token: token, revision: revision, count: count)
    }

    let activeKeyboardID = field.keyboardID
    let snapshot: TextSnapshot
    let extended: Bool
    var before = ""
    if isSelection {
      guard let text = field.read(context.selection, in: context.origin, checking: check),
        !text.isEmpty
      else { return unavailable() }
      snapshot = TextSnapshot(context: context, range: context.selection, text: text)
      guard confirmSource() else { return .stale }
      extended = false
    } else {
      guard let window = field.textBeforeInsertionPoint(checking: check) else {
        return unavailable()
      }
      guard check(window.snapshot.context), confirmSource() else { return .stale }
      var line = window.snapshot.text
      var prompt = 0
      if field.isTerminal, line.utf16.suffix(typed.utf16.count).elementsEqual(typed.utf16) {
        // A prompt ends in a space or in one of these signs. With nothing typed behind it, it is
        // all there is to convert. A word right behind a sign must not take the prompt along.
        let before = (line as NSString).substring(to: line.utf16.count - typed.utf16.count)
        let endsInSign = before.last.map { "%$#>❯".contains($0) } == true
        if typed.isEmpty, endsInSign || before.last?.isWhitespace == true {
          return .nothingToConvert
        }
        if endsInSign { (line, prompt) = (typed, before.utf16.count) }
      }
      guard
        let span = LayoutDetection.conversionSpan(
          before: line, truncated: window.truncated && prompt == 0,
          activeLayout: KeyboardLayout(sourceID: activeKeyboardID))
      else { return .nothingToConvert }
      extended = span.extended
      let range = NSRange(
        location: window.snapshot.range.location + prompt + span.range.location,
        length: span.range.length)
      let text = (line as NSString).substring(with: span.range)
      snapshot = TextSnapshot(context: context, range: range, text: text)
      // A terminal also shows its prompt there, so only what was typed counts.
      let typedBefore = typed.hasSuffix(text) ? String(typed.dropLast(text.count)) : ""
      before =
        field.isTerminal ? typedBefore : (line as NSString).substring(to: span.range.location)
      guard !field.isTerminal || Command.countableInTerminal(text) else { return .terminalMarks }
    }
    guard current() else { return .stale }
    guard Command.layout.acceptsSourceLength(snapshot.text) else { return unavailable() }
    let converted: (text: String, sourceLayout: KeyboardLayout?)
    var mayBegin: @MainActor () -> Bool = { true }
    let smartFixID = smartFix ? UUID() : nil
    defer {
      if let smartFixID, smartFixTarget?.id == smartFixID { smartFixTarget = nil }
    }
    if let smartFixID {
      requiresVerifiedLayout = true
      smartFixTarget = (smartFixID, context)
      let count = field.characterCount(in: context.origin)
      mayBegin = {
        self.smartFixTarget?.id == smartFixID && self.valueRevision == revision
          && (count == nil || self.field.characterCount(in: context.origin) == count)
      }
      let result = await LayoutDetection.smartConversion(
        snapshot.text, exceptions: settings.exceptions)
      guard recheck(snapshot, token: token, revision: revision), mayBegin() else { return .stale }
      guard let result else { return .noSmartFix }
      converted = result
    } else if let result = LayoutDetection.manualConversion(
      snapshot.text, activeKeyboardID: activeKeyboardID,
      preservingLiterals: settings.preservesLiterals, isSelection: isSelection)
    {
      converted = result
    } else {
      return isSelection ? .unconvertibleSelection : .nothingToConvert
    }
    let keyboard =
      settings.switchesKeyboardForManual
      ? converted.sourceLayout?.afterFix(behind: isSelection ? nil : before) : nil
    contextChanged()
    let status = await replace(
      snapshot, with: converted.text, isLayout: true, switchingTo: keyboard,
      token: generation, mayBegin: { _ in mayBegin() }, onRefusal: onRefusal)
    replacedBeyondLastWordSpan = status == .replaced && extended
    return status
  }

  package func selectedTextForAI(
    canReplace: @escaping () -> Bool = { true }, expectedValueRevision: UUID? = nil,
    expectedSelection: (range: NSRange?, text: String?)? = nil
  ) -> Result<AISelection, CommandStatus> {
    if let expectedValueRevision, expectedValueRevision != valueRevision {
      return .failure(.stale)
    }
    // A document marker has no index in the focused field. Use its own read-only text.
    if let expectedSelection, expectedSelection.range == nil { return .failure(.unavailable) }
    let token = generation
    let revision = valueRevision
    guard let context = field.context else { return .failure(.unavailable) }
    if let expectedSelection, context.selection != expectedSelection.range {
      return .failure(.stale)
    }
    guard canReplace() else { return .failure(.unavailable) }
    guard context.selection.length > 0 else { return .failure(.noSelection) }
    guard context.selection.length <= 16_384,
      let text = field.read(context.selection, in: context.origin), !text.isEmpty
    else { return .failure(.unavailable) }
    if let expected = expectedSelection?.text, !expected.utf16.elementsEqual(text.utf16) {
      return .failure(.stale)
    }
    let count = fieldCount(in: context)
    let snapshot = TextSnapshot(context: context, range: context.selection, text: text)
    guard confirmRead(context, token: token, revision: revision, count: count) else {
      return .failure(.stale)
    }
    return .success(
      AISelection(
        snapshot: snapshot, valueRevision: revision, characterCount: count, canReplace: canReplace))
  }

  package func generateAI(
    _ command: Command, source: String, settings: Settings
  ) async -> Result<AIResponse, CommandStatus> {
    guard command.acceptsSourceLength(source) else { return .failure(.unavailable) }
    do {
      let result = try await generate(command, source, settings)
      try Task.checkCancellation()
      return Command.acceptsReplacement(result.text) ? .success(result) : .failure(.failed)
    } catch is CancellationError {
      return .failure(.cancelled)
    } catch {
      return .failure(
        (error as? CommandStatus) ?? (error as? TranslationFailure)?.status ?? .failed)
    }
  }

  package func stillSelects(_ selection: AISelection) -> Bool {
    let snapshot = selection.snapshot
    guard selection.valueRevision == valueRevision, let count = selection.characterCount,
      selection.canReplace(), field.context == snapshot.context,
      let current = field.read(snapshot.range, in: snapshot.context.origin),
      current.utf16.elementsEqual(snapshot.text.utf16)
    else { return false }
    // A deletion can leave an identical occurrence at exactly the same offsets.
    return fieldCount(in: selection.snapshot.context) == count
  }

  // Explicit commands also confirm the selection and revision after the range read.
  package func recheckSelection(_ selection: AISelection) -> Bool {
    guard selection.canReplace(), let count = selection.characterCount else { return false }
    return recheck(
      selection.snapshot, token: generation, revision: selection.valueRevision, expectedCount: count
    )
  }

  private func recheck(
    _ snapshot: TextSnapshot, token: UUID, revision: UUID, expectedCount: Int? = nil
  ) -> Bool {
    guard isCurrent(token), revision == valueRevision else { return false }
    let context = snapshot.context
    guard undo != nil else {
      return field.matches(snapshot)
        && (expectedCount == nil || field.characterCount(in: context.origin) == expectedCount)
        && isCurrent(token) && revision == valueRevision
    }
    guard field.context == context, let text = field.read(snapshot.range, in: context.origin)
    else { return false }
    let matches = text.utf16.elementsEqual(snapshot.text.utf16)
    let count = matches ? fieldCount(in: context, including: snapshot.range) : nil
    return confirmRead(context, token: token, revision: revision, count: count)
      && matches && (expectedCount == nil || count == expectedCount)
  }

  package func replaceAI(
    _ selection: AISelection, with result: String, eligible: () -> Bool = { true }
  ) async -> CommandStatus {
    guard recheckSelection(selection) else { return .stale }
    contextChanged()
    let token = generation
    // A terminal prompt gets the answer next to the Selection, and a line break there is Return.
    let result =
      field.isTerminal ? result : Self.keepingEdges(of: selection.text, around: result)
    return await replace(selection.snapshot, with: result, token: token) { _ in
      self.recheckSelection(selection) && self.isCurrent(token) && eligible()
    }
  }

  /// Models drop the indentation and the line break around a selected paragraph.
  static func keepingEdges(of source: String, around result: String) -> String {
    func edges(_ text: String) -> (leading: Substring, core: Substring, trailing: Substring) {
      let scalars = text.unicodeScalars
      let start = scalars.firstIndex { !$0.properties.isWhitespace } ?? scalars.endIndex
      let end =
        scalars.lastIndex { !$0.properties.isWhitespace }.map(scalars.index(after:)) ?? start
      return (text[..<start], text[start..<end], text[end...])
    }
    let (source, result) = (edges(source), edges(result))
    guard !source.core.isEmpty else { return String(result.core) }
    return String(source.leading + result.core + source.trailing)
  }

  /// Restores the exact original of the latest Replacement from RAM, whoever issued it.
  public func undo() async -> CommandStatus {
    // Refresh focus before checking the stored range, including recycled Chromium nodes.
    let context = field.context
    dropUndoUnlessHeld()
    if let context {
      if let undo, !undo.restoring, context != undo.after.context { endLayoutRepeat() }
      observeUndoSelection(context, checkedResult: true)
    }
    guard hasUndo, let undo, let context, context.origin == undo.after.context.origin else {
      // The reason belongs to the field that held the result, not to another one.
      guard let context, undoLostToEdit?.origin == context.origin else { return .noUndo }
      return .undoTextChanged
    }
    return await restore(context, repeating: nil)
  }

  /// The notice and the command must agree about what a terminal can undo or redo.
  package var canOfferRestore: Bool {
    guard let undo, !undo.restoring else { return false }
    return (try? restoreText(undo)) != nil
  }

  private func restoreText(_ undo: UndoRecord) throws(CommandStatus) -> FieldText {
    guard !field.isTerminal || Command.countableInTerminal(undo.after.text) else {
      throw .terminalMarks
    }
    // A terminal prompt is one line, so a break at the edge of the old text stays behind.
    let original =
      field.isTerminal ? undo.before.trimmingCharacters(in: .newlines) : undo.before
    guard let before = FieldText(original, for: field) else { throw .failed }
    return before
  }

  private func restore(_ context: TextContext, repeating action: RepeatAction?) async
    -> CommandStatus
  {
    guard let undo, !undo.restoring else { return .noUndo }
    let before: FieldText
    do { before = try restoreText(undo) } catch { return error }
    let lifetime = undoLifetime
    let token = generation
    guard let count = verifiedUndoCount(undo, at: context.selection), lifetime == undoLifetime
    else {
      if lifetime == undoLifetime { expireUndo() }
      return .noUndo
    }
    // Keep observing edits and selection changes until the transport reports submission.
    self.undo?.restoring = true
    let keyboard = action != nil && undo.keyboard != nil ? field.keyboardID : nil
    // The write gate compares the Selection of now: moving it since the Replacement is allowed,
    // moving it while Undo writes is not.
    let caret: CaretTarget =
      action == nil
      ? .bestEffort(
        Self.selectionAfterUndo(
          context.selection, result: undo.after.range, restored: before.string.utf16.count))
      : .endOfResult
    let selection = RestoreSelection(context)
    var source = TextSnapshot(context: context, range: undo.after.range, text: undo.after.text)
    source.bringsBackText = true
    let evidence = ReplacementEvidence(
      hasPendingInput: { self.hasPendingInput() },
      commandIsCurrent: {
        self.isCurrent(token) && self.undoLifetime == lifetime && !selection.moved
      })
    let restored = await write(
      source, with: before, caret: caret, evidence: evidence, observing: selection
    ) { _ in
      guard self.isCurrent(token), self.undoLifetime == lifetime else { return false }
      guard self.verifiedUndoCount(undo, at: context.selection) == count else {
        if self.undoLifetime == lifetime { self.expireUndo() }
        return false
      }
      return self.isCurrent(token) && self.undoLifetime == lifetime
    }
    if case .sourceChanged = restored, !selection.moved {
      if lifetime == undoLifetime { expireUndo() }
      return .stale
    }
    switch restored {
    case .notStarted, .sourceChanged, .refused:
      if lifetime == undoLifetime {
        self.undo?.restoring = false
        if action == .redo && self.undo?.repeatAction == nil { self.undo = nil }
      }
      if case .refused(let reason) = restored, isCurrent(token) { return reason }
      return isCurrent(token) && !evidence.isHeldBack ? .failed : .stale
    case .written, .unverified: break
    }
    if lifetime == undoLifetime { self.undo = nil }
    // A submitted restore can contradict its own source during readback.
    if undoLostToEdit?.lifetime == lifetime { undoLostToEdit = nil }
    guard isCurrent(token) else { return .stale }
    invalidate()
    guard case .written(let after) = restored else {
      return field.stillSelects(source) ? .selectionLeft : .unverified
    }
    if let action, !selection.moved || action == .redo {
      // A verified Redo still has a dedicated Undo when movement ended the repeat gesture.
      let inverse: RepeatAction = action == .undo ? .redo : .undo
      recordChange(
        before: undo.after.text, after: after, keyboard: keyboard,
        repeatAction: selection.moved ? nil : inverse)
    }
    if let keyboard = undo.keyboard { _ = field.selectKeyboard(keyboard) }
    return action == .redo ? .replaced : .undone
  }

  /// A Selection after the result follows the length change, one before it stays, and anything
  /// touching the result becomes an Insertion point after the restored text.
  static func selectionAfterUndo(_ selection: NSRange, result: NSRange, restored: Int) -> NSRange {
    if selection.location >= NSMaxRange(result) {
      return NSRange(
        location: selection.location + restored - result.length, length: selection.length)
    }
    if NSMaxRange(selection) <= result.location { return selection }
    return NSRange(location: result.location + restored, length: 0)
  }

  private func isCurrent(_ token: UUID) -> Bool {
    token == generation && !Task.isCancelled
  }

  private func hasPendingInput() -> Bool { pendingTypingUnits() > 0 || hasPendingKeyOrClick() }

  private func replace(
    _ snapshot: TextSnapshot, with result: String, isLayout: Bool = false,
    switchingTo keyboard: KeyboardLayout? = nil,
    token: UUID, mayBegin: @MainActor (NSRange) -> Bool = { _ in true },
    onRefusal: (@escaping @MainActor (String?) -> Bool) -> Void = { _ in }
  ) async -> CommandStatus {
    let revision = valueRevision
    let originalKeyboard = keyboard != nil ? field.keyboardID : nil
    // An AI reply may arrive after the Selection moved without a notification.
    guard isCurrent(token), pending == nil || field.matches(snapshot) else {
      return .stale
    }
    pending = nil
    guard Command.acceptsReplacement(result) else { return .failed }
    guard let text = FieldText(result, for: field) else {
      return isLayout ? .unconvertibleSelection : .failed
    }
    var source = snapshot
    if isLayout {
      source.layoutWrite = LayoutWrite(
        origin: snapshot.context.origin, resultEnd: snapshot.range.location + result.utf16.count,
        pendingUnits: { [weak self] in self?.pendingTypingUnits() ?? 0 })
      layoutWrite = source.layoutWrite
    }
    defer { if layoutWrite === source.layoutWrite { layoutWrite = nil } }
    // A notification before submission can identify a shifted duplicate. After submission
    // the editor can report our own edit, so only readback decides whether it succeeded.
    let lifetime = undoLifetime
    let selection = RestoreSelection(snapshot.context)
    let evidence = ReplacementEvidence(
      hasPendingInput: { self.hasPendingInput() },
      commandIsCurrent: {
        self.isCurrent(token) && revision == self.valueRevision && !selection.moved
      })
    func authorized(_ expected: NSRange) -> Bool {
      evidence.mayPrepare && evidence.confirm(mayBegin(expected)) && evidence.mayPrepare
    }
    let replacement = await write(
      source, with: text, caret: .endOfResult, evidence: evidence, observing: selection,
      mayBegin: authorized)
    let current = isCurrent(token)
    if case .sourceChanged = replacement { return .stale }
    // A page can still apply the selection and caret in order. Never paste between them.
    if case .refused(.failed) = replacement { requiresVerifiedLayout = true }
    if case .refused(let reason) = replacement { return current ? reason : .stale }
    if case .notStarted = replacement {
      func stillCurrent(_ copied: String?) -> Bool {
        if let copied, snapshot.context.selection.length > 0,
          !matchesSourceText(copied, expected: snapshot.text)
        {
          return false
        }
        guard isCurrent(token), revision == valueRevision else { return false }
        let count = field.characterCount(in: snapshot.context.origin)
        guard var length = evidence.measure(count, replacing: snapshot, with: result),
          field.matches(snapshot), field.context == snapshot.context,
          length.stillMatches(field.characterCount(ifMatching: snapshot.context))
        else { return false }
        return isCurrent(token) && revision == valueRevision
      }
      guard authorized(snapshot.context.selection), stillCurrent(nil),
        recheck(snapshot, token: token, revision: revision)
      else { return .stale }
      if let refusal = field.refusal(toPasteOver: snapshot.context) { return refusal }
      onRefusal(stillCurrent)
      return .failed
    }
    undoLostToEdit = nil
    onWriteSubmitted()
    guard current, source.layoutWrite?.interrupted != true, case .written(let after) = replacement
    else {
      // Even a cancelled readback supersedes the edit preceding a submitted write.
      if lifetime == undoLifetime { expireUndo() }
      guard current else { return .stale }
      return field.stillSelects(source) ? .selectionLeft : .unverified
    }
    recordChange(
      before: snapshot.text, after: after, keyboard: originalKeyboard,
      repeatAction: source.layoutWrite?.canContinue == true && !selection.moved ? .undo : nil)
    if let keyboard { _ = field.selectKeyboard(Keyboard.sourceID(for: keyboard)) }
    return .replaced
  }

  private func write(
    _ snapshot: TextSnapshot, with text: FieldText, caret: CaretTarget,
    evidence: ReplacementEvidence, observing selection: RestoreSelection,
    mayBegin: @MainActor (NSRange) -> Bool
  ) async -> WriteResult {
    var source = snapshot
    source.restoreSelection = selection
    restoreSelection = selection
    defer {
      if restoreSelection === selection {
        if let unverified = selection.unverifiedSelection { recordSelectionMove(unverified) }
        restoreSelection = nil
      }
    }
    let result = await field.replace(source, with: text, caret: caret, evidence: evidence) {
      guard mayBegin($0), !selection.moved else { return false }
      if snapshot.isAutoCorrection { return true }
      selection.beginWrite(
        NSRange(location: snapshot.range.location, length: text.string.utf16.count), caret: caret)
      return true
    }
    switch result {
    case .written, .unverified: return result
    case .notStarted, .sourceChanged, .refused:
      return field.mayKeepSelection(of: snapshot, evidence: evidence)
        ? .refused(.selectionLeft) : result
    }
  }

  /// Keep the ordinary Undo only if its own reader confirms both sides of the same edit.
  package func prepareUndo(for edit: SentenceEdit) -> (@MainActor (Bool) -> Void)? {
    let old = edit.reversed(revision: edit.revision, layout: edit.layout).replacement
    guard !hasSubmittedWrite, let context = field.context, !field.isTerminal,
      context.selection == NSRange(location: edit.caret, length: 0),
      field.matches(.init(context: context, range: edit.range, text: old))
    else { return nil }
    let key = field.keyboardID
    return { [weak self] switched in
      let after = TextSnapshot(context: context, range: edit.range, text: edit.replacement)
      guard let self, !hasSubmittedWrite, field.matches(after), !hasPendingInput() else { return }
      onWriteSubmitted()
      undoLostToEdit = nil
      recordChange(before: old, after: after, keyboard: switched ? key : nil, repeatAction: nil)
      undo?.typingStart = edit.caret
      undo?.suggestion = edit.id
    }
  }

  package func tookBack(_ id: UUID) { if undo?.suggestion == id { expireUndo() } }

  private func recordChange(
    before: String, after: TextSnapshot, keyboard: String?,
    repeatAction: RepeatAction?
  ) {
    let characterCount = field.characterCount(in: after.context.origin)
    undoLifetime = UUID()
    undo = UndoRecord(
      before: before, after: after, keyboard: keyboard, characterCount: characterCount,
      repeatAction: repeatAction, lastSelection: after.context.selection,
      verifiedLength: max(characterCount ?? 0, NSMaxRange(after.range)),
      typingStart: NSMaxRange(after.range))
    field.readObserver = TextReadObserver { [weak self, undoLifetime] origin, read in
      guard let self, self.undoLifetime == undoLifetime, let undo = self.undo,
        undo.after.context.origin == origin
      else { return }
      if undo.after.conflicts(with: read) {
        self.expireUndo(editedIn: origin)
      } else if case .count(let count) = read {
        // Overwriting a draft can recreate the result at exactly the same offsets.
        if let previous = undo.countWhenSelected, previous != count {
          self.expireUndo()
        } else if self.exceedsUndoLength(count, undo) {
          self.expireUndo()
        } else {
          // An earlier selection cannot prove which span a later paste replaced.
          let growth = count - undo.verifiedLength
          if growth < undo.observedGrowth {
            self.expireUndo()
          } else if growth <= undo.typed.units {
            self.undo?.observedGrowth = growth
          }
        }
      }
    }
    onUndoRecorded()
  }
}
