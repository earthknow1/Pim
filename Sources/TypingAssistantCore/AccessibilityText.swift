import AppKit
import ApplicationServices
import Carbon
import os

/// What the focused field allows, without writing to it.
public enum FieldSupport: Equatable, Sendable {
  case none, editable, unsupported, secure
  /// No text before the Insertion point: an empty field, the start of a text, or an editor that
  /// keeps its text to itself. All three report the same position.
  case nothingBefore
  /// Pim could not confirm its last write in this field.
  case unconfirmed
}

extension NSRange {
  var endCaret: NSRange { NSRange(location: NSMaxRange(self), length: 0) }
}

/// One supplied source can reach multiple writers. Keep its first known length across refusals.
@MainActor public final class ReplacementEvidence {
  private var originalCount: Int?
  private(set) var isCurrent = true
  /// The person moved on, or a panel took the keyboard. Nothing may go out any more, but the source
  /// is not in doubt, so what Pim selected itself can still be put back.
  private(set) var isHeldBack = false
  /// The first part of a posted text is out. Stopping now would leave half of it.
  var submitted = false
  /// Pim asked for a selection and the app did not answer then, so the word can still be selected.
  var missedSelection = false
  private let hasPendingInput: () -> Bool
  private let commandIsCurrent: () -> Bool

  /// `hasPendingInput` is true while a key or click waits for main, where it will end the command.
  init(
    hasPendingInput: @escaping () -> Bool = { false },
    commandIsCurrent: @escaping () -> Bool = { true }
  ) {
    self.hasPendingInput = hasPendingInput
    self.commandIsCurrent = commandIsCurrent
  }

  // Preparation must not start a content submission or disown a selection we can still restore.
  var mayPrepare: Bool {
    if hasPendingInput() { isHeldBack = true }
    return isCurrent && !isHeldBack && commandIsCurrent()
  }

  /// The last check of every write. macOS takes time to say where the keyboard is, so the answer
  /// comes in first and what Pim knows by itself is asked after it.
  func mayWrite(ifKeyboardStays stays: Bool) -> Bool {
    if !stays { isHeldBack = true }
    return mayPrepare
  }

  // Voice can revoke permission during an AX query. AI's gate enters the writing phase.
  func permitsPreparation(forDictation: Bool, mayBegin: () -> Bool) -> Bool {
    mayPrepare && (!forDictation || mayBegin())
  }

  func permitsKeyboardPost(
    secureInput: Bool, origin: UUID, expectedOrigin: UUID,
    foregroundPID: @autoclosure () -> pid_t?, destination: pid_t
  ) -> Bool {
    confirm(!secureInput && origin == expectedOrigin && foregroundPID() == destination)
  }

  // A later matching selection cannot undo an observed interruption.
  func confirm(_ matches: Bool) -> Bool {
    if !matches { isCurrent = false }
    return isCurrent
  }

  /// A lost context after a successful selection can bypass cleanup. The caller still
  /// needs to warn before the next key, without reclaiming an unconfirmed selection.
  func confirmSelection(_ current: TextContext?, expecting selected: TextContext) -> Bool {
    if current == nil, selected.selection.length > 0 { missedSelection = true }
    return confirm(current == selected)
  }

  func measure(_ count: Int?, replacing source: TextSnapshot, with text: String)
    -> ReplacementLength?
  {
    guard isCurrent else { return nil }
    if let originalCount, count != originalCount { return nil }
    originalCount = count
    if source.range.location == 0 && source.range.length == count {
      source.restoreSelection?.wholeFieldSource = source.range
    }
    return ReplacementLength(count, replacing: source, with: text)
  }
}

/// An absent count permits text and caret verification. A contradictory count invalidates the edit.
struct ReplacementLength {
  let original: Int?
  let expected: Int?
  private(set) var observed: Int?

  var refusal: WriteResult { observed == original ? .notStarted : .sourceChanged }

  init?(_ count: Int?, replacing source: TextSnapshot, with text: String) {
    original = count
    observed = count
    guard let count else {
      expected = nil
      return
    }
    guard count >= NSMaxRange(source.range), count >= NSMaxRange(source.context.selection)
    else { return nil }
    let (total, overflow) = (count - source.range.length).addingReportingOverflow(text.utf16.count)
    guard !overflow else { return nil }
    expected = total
  }

  mutating func stillMatches(_ count: @autoclosure () -> Int?) -> Bool {
    guard let original else { return true }
    observed = count()
    return observed == original
  }
}

// Chromium exposes the <br> of an empty final paragraph as a newline. Typing
// can remove it, and deleting the draft can bring it back.
enum DictationPlaceholder {
  case inserting, deleting

  @MainActor init?(
    field: any TextAccess, source: TextSnapshot, text: String, count: Int?
  ) {
    let start = source.range.location
    let origin = source.context.origin
    guard let count, source.context.selection == source.range.endCaret else { return nil }
    if source.range.length == 0, !text.isEmpty, count - start == 1,
      field.read(NSRange(location: start, length: 1), in: origin) == "\n"
    {
      self = .inserting
    } else if source.range.length > 0, text.isEmpty, count == NSMaxRange(source.range) {
      self = .deleting
    } else {
      return nil
    }
    guard start == 0 || field.read(NSRange(location: start - 1, length: 1), in: origin) == "\n"
    else { return nil }
  }
}

extension TextSnapshot {
  /// AppKit may extend the requested range left to include a combining mark's base.
  func selectionPrefix(for selection: NSRange, read: (NSRange) -> String?) -> String? {
    if selection == range { return "" }
    let length = range.location - selection.location
    guard length > 0, NSMaxRange(selection) == NSMaxRange(range),
      let expanded = read(selection)
    else { return nil }
    let prefix = InsertionPointText.leadingClusterPrefix(in: expanded, at: length, truncated: false)
    guard prefix.utf16.count == length, matchesSourceText(expanded, expected: prefix + text)
    else { return nil }
    return prefix
  }

  var startsAtLeadingMark: Bool {
    context.selection == range.endCaret
      && text.unicodeScalars.first?.properties.generalCategory == .nonspacingMark
  }

  // A bounded window can expose only the tail of the source at the caret.
  func agreesWithInsertionWindow(_ window: TextSnapshot) -> Bool {
    let overlap = min(range.length, window.range.length)
    return window.context == context && NSMaxRange(window.range) == NSMaxRange(range)
      && window.text.utf16.suffix(overlap).elementsEqual(text.utf16.suffix(overlap))
  }

  func leadingClusterPrefix(
    in window: (snapshot: TextSnapshot, truncated: Bool, boundary: TextSnapshot?)
  ) -> String? {
    guard range.location >= window.snapshot.range.location else { return nil }
    return InsertionPointText.leadingClusterPrefix(
      in: window.snapshot.text, at: range.location - window.snapshot.range.location,
      truncated: window.truncated)
  }
}

/// Only a selection created before content submission can be unwound.
@MainActor enum TemporarySelection {
  case pendingAX
  case missedAXReply
  case ax(TextContext)
  case arrows(TextContext)

  /// A cancellation cannot retract an accepted AX request or an arrow key-down.
  /// An unchanged range at the deadline is distinct from losing the field.
  static func observe(
    from before: TextContext, until deadline: ContinuousClock.Instant,
    context: @escaping @MainActor () -> TextContext?
  ) async -> TextContext? {
    guard let current = context(), current.origin == before.origin else { return nil }
    if current != before { return current }
    return await Task { @MainActor () -> TextContext? in
      var delay = ReadbackDelay()
      while ContinuousClock.now < deadline {
        do { try await delay.wait(until: deadline) } catch { return nil }
        guard let current = context(), current.origin == before.origin else { return nil }
        if current != before { return current }
      }
      return before
    }.value
  }

  func restore(
    original: TextSnapshot, target: TextSnapshot, length: ReplacementLength,
    evidence: ReplacementEvidence, context: @escaping @MainActor () -> TextContext?,
    read: @MainActor (NSRange, TextContext) -> String?,
    characterCount: @MainActor () -> Int?, mayRecover: @MainActor () -> Bool,
    select: @MainActor (NSRange, TextContext) -> Bool
  ) async {
    let missedReply = if case .missedAXReply = self { true } else { false }
    defer { if missedReply { _ = evidence.confirm(false) } }
    func maySelect() -> Bool {
      guard missedReply else { return true }
      return !Task.isCancelled && !evidence.submitted && original.layoutWrite?.canContinue != false
        && original.restoreSelection?.mayRestore != false
        && mayRecover()
    }
    guard original.restoreSelection?.mayRestore != false else { return }
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
    let selected: TextContext
    switch self {
    case .missedAXReply:
      guard original.context.selection.length == 0, target.range.length > 0,
        length.original != nil, length.observed == length.original, maySelect()
      else { return }
      selected = TextContext(origin: original.context.origin, selection: target.range)
    case .pendingAX:
      guard
        let changed = await Self.observe(
          from: original.context, until: deadline, context: context)
      else {
        _ = evidence.confirm(false)
        return
      }
      selected = changed
    case .ax(let observed), .arrows(let observed):
      selected = observed
    }
    // A good first reply does not prove that the caret came back. Count or text can
    // disappear during cleanup. Only flag a range this writer tried to select.
    if original.context.selection.length == 0, selected.selection == target.range,
      target.range.length > 0
    {
      evidence.missedSelection = true
    }
    var destination = original.context.selection
    if length.observed != length.original {
      // A stale offset cannot be restored. Only collapse the exact selection we saw
      // before refusing submission, with the new length and source confirmed again.
      guard let count = length.observed, count >= NSMaxRange(target.range),
        selected.selection == target.range, target.range.length > 0
      else { return }
      destination = target.range.endCaret
    }
    guard selected != original.context else { return }
    func ownsSelection() -> Bool {
      if case .arrows = self { return true }
      // A leading-mark request can include the following character, and the last letter
      // comes with what was typed onto it. Only undo that expansion, never type over it or claim
      // an arbitrary containing selection.
      var range = selected.selection
      if NSMaxRange(range) > NSMaxRange(target.range) {
        let end = NSMaxRange(target.range)
        let extra = NSRange(location: end, length: NSMaxRange(range) - end)
        guard range.location <= target.range.location, let suffix = read(extra, selected),
          original.startsAtLeadingMark && suffix.count == 1
            || (target.text + suffix).count == target.text.count
        else { return false }
        range.length = NSMaxRange(target.range) - range.location
      }
      return target.selectionPrefix(for: range, read: { read($0, selected) }) != nil
    }
    // The host can restore the caret itself. A third context rules out fallback,
    // even if the original caret is visible again on the next read.
    func stillSelected(allowRestored: Bool) -> Bool {
      let current = context()
      if allowRestored && current == original.context { return false }
      return evidence.confirm(current == selected) && maySelect()
    }
    let confirmed: Bool
    if case .arrows = self {
      confirmed = true
    } else {
      confirmed = selected.selection == target.range
    }
    guard evidence.confirm(selected.origin == original.context.origin),
      stillSelected(allowRestored: confirmed),
      length.observed == nil || evidence.confirm(characterCount() == length.observed),
      evidence.confirm(ownsSelection()),
      let actual = read(target.range, selected),
      evidence.confirm(matchesSourceText(actual, expected: target.text)),
      !missedReply || evidence.confirm(characterCount() == length.original),
      stillSelected(allowRestored: true),
      ContinuousClock.now < deadline, select(destination, selected)
    else { return }
    if missedReply { return }
    let restored = await Self.observe(from: selected, until: deadline, context: context)
    if restored == original.context { evidence.missedSelection = false }
    _ = evidence.confirm(restored == selected || restored?.selection == destination)
  }
}

/// The result range belongs to Undo. The write can cover a leading part of the same grapheme.
struct TextReplacement {
  let resultRange: NSRange
  private(set) var source: TextSnapshot
  private(set) var writeText: String

  init(_ source: TextSnapshot, with text: String) {
    resultRange = NSRange(location: source.range.location, length: text.utf16.count)
    self.source = source
    writeText = text
  }

  var writeRange: NSRange {
    NSRange(location: source.range.location, length: writeText.utf16.count)
  }

  mutating func updateSource(in context: TextContext, preserving leading: String = "") {
    let length = leading.utf16.count
    source = TextSnapshot(
      context: context,
      range: NSRange(
        location: source.range.location - length, length: source.range.length + length),
      text: leading + source.text)
    writeText = leading + writeText
  }

  func result(from verified: TextSnapshot) -> TextSnapshot {
    TextSnapshot(
      context: verified.context, range: resultRange,
      text: (verified.text as NSString).substring(
        from: resultRange.location - source.range.location))
  }
}

@MainActor public final class AccessibilityText: TextAccess {
  private var element: AXUIElement?
  private var origin = UUID()
  private var pid: pid_t = 0
  private var observer: AXObserver?
  private var observesValueChanges = false
  private var role: String?
  private var domIdentity: (identifier: String, window: AXUIElement)?
  /// Several, because a terminal confirms no write and would wipe the mark of every other app.
  private var unconfirmedFields: [AXUIElement] = []

  struct Field {
    let element: AXUIElement
    let app: NSRunningApplication
    let role: String
    let secure: Bool
    let enabled: Bool
    let selection: NSRange?
    var characterCount: Int?
    var missingSelectionReply = false

    @MainActor var editableSelection: NSRange? {
      guard enabled, AccessibilityText.acceptsFieldRole(role, hasSelectionRange: selection != nil)
      else { return nil }
      return selection
    }

    // Some web containers report a placeholder zero range even without a text field.
    @MainActor func commandSelection(countStatus: @autoclosure () -> AXError) -> NSRange? {
      guard let selection = editableSelection else { return nil }
      if selection == NSRange(location: 0, length: 0), [kAXGroupRole, "AXWebArea"].contains(role) {
        switch countStatus() {
        case .failure, .cannotComplete, .invalidUIElement: return nil
        default: break
        }
      }
      return selection
    }
  }

  private struct FieldCapabilities {
    let element: AXUIElement
    let writable: Bool
    let supportsRangeReplacement: Bool
    let supportsStringForRange: Bool
    let isChromium: Bool
  }
  private var capabilities: FieldCapabilities?
  private var warmedFocus: (pid: pid_t, element: AXUIElement, at: ContinuousClock.Instant)?
  private var isWriting = false
  /// The change that a running write has to keep in one line of a web field.
  private var lineChange: WebLine.Change<AXTextMarker>?
  public var onFocusChange: () -> Void = {}
  public var onTextChange: () -> Void = {}
  public var readObserver: TextReadObserver?
  /// The field's value changed, as opposed to its Selection only.
  public var onValueChange: () -> Void = {}
  /// The transport chosen in preflight for the running command.
  public var commandUsesKeyboardEvents = false

  public func clearWarmedFocus() { warmedFocus = nil }

  /// Warms Electron's AX tree asynchronously before preflight without blocking the main thread.
  public func warmFocusAsync(forLayout layout: Bool = false) async {
    warmedFocus = nil
    guard ControlAccess.isFull, !IsSecureEventInputEnabled(), let pid = KeyboardFocus.pid
    else { return }
    guard let element = await FocusedElement.ofAsync(pid: pid, layout: layout), !Task.isCancelled,
      ControlAccess.isFull, !IsSecureEventInputEnabled(), KeyboardFocus.pid == pid
    else { return }
    warmedFocus = (pid, element, .now)
  }

  static func acceptsFieldRole(_ role: String, hasSelectionRange: Bool) -> Bool {
    if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) { return true }
    return hasSelectionRange && [kAXGroupRole, "AXWebArea"].contains(role)
  }

  /// What Write method selection may know without reading text. Nil without a usable text field.
  public struct FieldFacts: Equatable, Sendable {
    public let exposesInsertionPoint: Bool
    public let writable: Bool
    public let allowsRetype: Bool
    package fileprivate(set) var context: TextContext?
    public init(exposesInsertionPoint: Bool, writable: Bool, allowsRetype: Bool = false) {
      self.allowsRetype = allowsRetype
      self.exposesInsertionPoint = exposesInsertionPoint
      self.writable = writable
    }
  }

  // A missing range alone is not evidence of a text destination (e.g. a file list).
  static func allowsRetype(role: String, bundle: String?) -> Bool {
    if acceptsFieldRole(role, hasSelectionRange: false) { return true }
    guard role == kAXWindowRole, let bundle else { return false }
    return retypeTerminals.contains(bundle)
  }

  private static let retypeTerminals: Set = [
    "com.github.wez.wezterm", "org.wezfurlong.wezterm", "com.apple.Terminal",
    "com.googlecode.iterm2", "com.mitchellh.ghostty",
  ]

  package static func isTerminal(pid: pid_t) -> Bool {
    isTerminal(bundle: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
  }

  package static func isTerminal(bundle: String?) -> Bool {
    guard let bundle else { return false }
    return retypeTerminals.contains(bundle)
      || ["net.kovidgoyal.kitty", "org.alacritty", "dev.warp.Warp-Stable"].contains(bundle)
  }

  public var isTerminal: Bool { Self.isTerminal(pid: pid) }
  public var keyboardIsElsewhere: Bool { KeyboardFocus.isElsewhere }
  public var isSilent: Bool { FocusedElement.isCommandCoolingDown(pid: pid) }

  /// Inspects focus and capability once. Only commands may test the source with a text read.
  public func inspectForCommand(selectionOnly: Bool = false, captureContext: Bool = false) -> (
    secure: Bool, facts: FieldFacts?, sourceReadable: Bool
  ) {
    let warm = warmedFocus
    warmedFocus = nil
    guard ControlAccess.isFull else { return (false, nil, false) }
    guard !IsSecureEventInputEnabled() else { return (true, nil, false) }
    guard let app = KeyboardFocus.app else { return (false, nil, false) }
    let recent = warm.flatMap { cache in
      cache.pid == app.processIdentifier
        && ContinuousClock.now < cache.at.advanced(by: .milliseconds(100)) ? cache.element : nil
    }
    guard
      let target = recent.flatMap({ textField(prefetched: (app, $0)) }) ?? textField()
    else { return (false, nil, false) }
    if target.secure { return (true, nil, false) }
    guard target.enabled else { return (false, nil, false) }
    let zeroCount =
      !selectionOnly && target.editableSelection == NSRange(location: 0, length: 0)
      ? characterCount(of: target.element, minimum: 0) : nil
    guard
      let selection = target.commandSelection(
        countStatus: zeroCount?.status ?? .attributeUnsupported)
    else {
      return (
        false,
        FieldFacts(
          exposesInsertionPoint: false, writable: false,
          allowsRetype: target.selection == nil
            && Self.allowsRetype(role: target.role, bundle: app.bundleIdentifier)), false
      )
    }
    if capabilities?.writable == false { capabilities = nil }
    let facts = fieldCapabilities(target.element)
    var result = FieldFacts(exposesInsertionPoint: true, writable: facts.writable)
    if captureContext { result.context = context(after: .editable(target, selection)) }
    let readable =
      !selectionOnly
      && ((selection.length == 0 && selection.location > 0 && facts.writable)
        || (selection.length > 0 && facts.supportsStringForRange)
        || canReadSource(
          element: target.element, selection: selection, zeroCount: zeroCount,
          supportsStringForRange: facts.supportsStringForRange))
    return (false, result, readable)
  }

  private func canReadSource(
    element: AXUIElement, selection: NSRange, zeroCount: (status: AXError, count: Int?)?,
    supportsStringForRange: Bool
  ) -> Bool {
    if let (status, count) = zeroCount {
      return Self.zeroSelectionReadable(
        characterCountStatus: status, characterCount: count,
        supportsStringForRange: supportsStringForRange
      ) { length in
        let (status, value) = rangeRead(NSRange(location: 0, length: length), element: element)
        return (status, length == 0 ? nil : value?.utf16.count)
      }
    }
    let range =
      selection.length > 0
      ? selection : NSRange(location: selection.location - 1, length: 1)
    return readRaw(range, element: element) != nil
  }

  private func characterCount(of element: AXUIElement, minimum: Int? = nil)
    -> (status: AXError, count: Int?)
  {
    Self.readCharacterCount(
      of: element, tracked: self.element, origin: origin, observer: readObserver, minimum: minimum
    ) {
      element.attribute(kAXNumberOfCharactersAttribute)
    }
  }

  // Preflight and capability probes can inspect a different element before focus is committed.
  static func readCharacterCount(
    of element: AXUIElement, tracked: AXUIElement?, origin: UUID, observer: TextReadObserver?,
    minimum: Int?, read: () -> (AXError, CFTypeRef?)
  ) -> (status: AXError, count: Int?) {
    let (status, value) = read()
    guard status == .success, let value, CFGetTypeID(value) == CFNumberGetTypeID(),
      let count = value as? Int, count >= 0
    else { return (status, nil) }
    if let minimum, count >= minimum, let observer, let tracked, CFEqual(tracked, element) {
      observer.observe(origin, .count(count))
    }
    return (status, count)
  }

  static func zeroSelectionReadable(
    characterCountStatus: AXError, characterCount: Int?, supportsStringForRange: Bool?,
    read: (Int) -> (status: AXError, length: Int?)
  ) -> Bool {
    switch characterCountStatus {
    case .success:
      guard let characterCount, characterCount >= 0 else { return false }
      if characterCount > 0 {
        let probe = read(1)
        return probe.status == .success && probe.length == 1
      }
      return supportsStringForRange == true
        || [.success, .noValue, .illegalArgument].contains(read(0).status)
    case .attributeUnsupported, .noValue:
      return read(0).status == .success
    default:
      return false
    }
  }

  private let forDictation: Bool
  /// See `WebLineChange.swift`.
  private let fixesEveryWebLine: Bool

  public init(forDictation: Bool = false, fixesEveryWebLine: Bool = false) {
    self.forDictation = forDictation
    self.fixesEveryWebLine = fixesEveryWebLine
  }

  public var keyboardID: String { Keyboard.currentID ?? "" }
  public func selectKeyboard(_ id: String) -> Bool { Keyboard.select(id) }

  public var context: TextContext? {
    context(after: probe())
  }

  private func matchesSelectionField(_ field: Field) -> Bool {
    pid == field.app.processIdentifier && role == field.role
      && element.map { CFEqual($0, field.element) } == true
  }

  func firstSelectionContext(
    after probed: Probe, in target: AXUIElement?, origin expected: UUID,
    evidence: ReplacementEvidence
  ) -> TextContext? {
    if case .missingSelection(let field) = probed, let target,
      origin == expected, matchesSelectionField(field), CFEqual(target, field.element)
    {
      return nil
    }
    let previousRole = role
    let current = context(after: probed)
    guard evidence.confirm(current?.origin == expected && role == previousRole) else { return nil }
    return current
  }

  func context(after probed: Probe) -> TextContext? {
    guard case .editable(let field, let selection) = probed else {
      let secure: Bool = if case .secure = probed { true } else { false }
      let sameUnprotectedApp =
        ControlAccess.isFull && !IsSecureEventInputEnabled()
        && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !secure
      // The field is still there while a panel has the keyboard, and so is its Undo. The panel can
      // open or close between the two questions, so either answer counts.
      let wasBehindPanel: Bool = if case .behindPanel = probed { true } else { false }
      let behindPanel = sameUnprotectedApp && (wasBehindPanel || KeyboardFocus.isElsewhere)
      if Self.shouldForgetFocus(
        sameUnprotectedApp: sameUnprotectedApp, behindPanel: behindPanel, isSilent: isSilent)
      {
        // A synchronous focus notification would cancel the command before it can fall back.
        forget()
      }
      return nil
    }
    let target = field.element
    let targetPID = field.app.processIdentifier
    if pid != targetPID || element == nil || !CFEqual(element, target) {
      let sameNode =
        pid == targetPID
        && element.map { sharesDOMIdentifier($0, target, targetRole: field.role) } == true
      stopObserving()
      if let capabilities, !CFEqual(capabilities.element, target) { self.capabilities = nil }
      element = target
      pid = targetPID
      let deferIdentity = FocusedElement.isInputQuery && !sameNode
      if !sameNode {
        origin = UUID()
        domIdentity = nil
        if !deferIdentity { cacheDOMIdentity(target) }
      }
      let expectedOrigin = origin
      DispatchQueue.main.async { [weak self] in
        guard let self, self.origin == expectedOrigin, CFEqual(self.element, target) else { return }
        FocusedElement.withInputBudget {
          if deferIdentity { self.cacheDOMIdentity(target) }
          self.observe(target)
        }
      }
    }
    role = field.role
    return TextContext(origin: origin, selection: selection)
  }

  static func shouldForgetFocus(
    sameUnprotectedApp: Bool, behindPanel: Bool = false, isSilent: Bool = false
  ) -> Bool {
    !sameUnprotectedApp || !(behindPanel || isSilent || FocusedElement.timedOutInCurrentBudget)
  }

  private func cacheDOMIdentity(_ element: AXUIElement) {
    if let identifier = element.attribute("AXDOMIdentifier").value as? String,
      !identifier.isEmpty, let window = window(of: element)
    {
      domIdentity = (identifier, window)
    }
  }

  private func window(of element: AXUIElement) -> AXUIElement? {
    relatedElement(kAXWindowAttribute, of: element)
  }

  private func relatedElement(_ attribute: String, of element: AXUIElement) -> AXUIElement? {
    guard let value = element.attribute(attribute).value,
      CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
  }

  package var focusedWindowFrame: CGRect? { focusedWindow?.frame }

  package var focusedWindow: (pid: pid_t, element: AXUIElement, frame: CGRect)? {
    guard ControlAccess.isFull, let app = NSWorkspace.shared.frontmostApplication else {
      return nil
    }
    let application = AXUIElementCreateApplication(app.processIdentifier)
    guard
      let window = relatedElement(kAXFocusedWindowAttribute, of: application)
        ?? FocusedElement.of(pid: app.processIdentifier).flatMap({ self.window(of: $0) }),
      let origin = Self.decodeValue(
        window.attribute(kAXPositionAttribute).value, as: .cgPoint, into: CGPoint.zero),
      let size = Self.decodeValue(
        window.attribute(kAXSizeAttribute).value, as: .cgSize, into: CGSize.zero),
      size.width > 0, size.height > 0,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    else { return nil }
    return (app.processIdentifier, window, CGRect(origin: origin, size: size))
  }

  /// False while a sheet or another window of the app has the keyboard. Not every app tells.
  package func hasKeyboard(_ window: AXUIElement, of pid: pid_t) -> Bool {
    guard let focused = FocusedElement.of(pid: pid),
      let top = relatedElement(kAXTopLevelUIElementAttribute, of: focused)
    else { return true }
    return CFEqual(top, window)
  }

  private func sharesDOMIdentifier(
    _ previous: AXUIElement, _ target: AXUIElement, targetRole: String
  ) -> Bool {
    guard let domIdentity, role == targetRole,
      previous.attribute(kAXRoleAttribute).status == .invalidUIElement
    else { return false }
    return Self.canKeepOriginAcrossNodeChange(
      previousStatus: .invalidUIElement, previousDOMID: domIdentity.identifier, previousRole: role,
      previousWindowMatches: window(of: target).map { CFEqual(domIdentity.window, $0) } ?? false,
      targetDOMID: target.attribute("AXDOMIdentifier").value as? String, targetRole: targetRole)
  }

  static func canKeepOriginAcrossNodeChange(
    previousStatus: AXError, previousDOMID: String?, previousRole: String?,
    previousWindowMatches: Bool, targetDOMID: String?, targetRole: String?
  ) -> Bool {
    previousStatus == .invalidUIElement && previousWindowMatches
      && previousDOMID?.isEmpty == false && previousDOMID == targetDOMID
      && previousRole != nil && previousRole == targetRole
  }

  /// Non-writing capability check of the focused field, for preflight and the Field indicator.
  public var focusedFieldSupport: FieldSupport { support(after: probe()) }

  /// Uses only what the probe has read, and never promises that a write will be right.
  func support(after probed: Probe) -> FieldSupport {
    switch probed {
    case .editable(let field, let selection):
      // First, because the text of an earlier write can be gone, as in a chat box after Send.
      if selection == NSRange(location: 0, length: 0) { return .nothingBefore }
      return unconfirmedFields.contains(field.element) ? .unconfirmed : .editable
    case .unsupported, .missingSelection: return .unsupported
    case .secure: return .secure
    case .none, .behindPanel: return .none
    }
  }

  /// Remembers whether the last write in a field was confirmed. The focus may be elsewhere by then.
  func noting(
    _ element: AXUIElement, in origin: UUID, write: () async -> WriteResult
  ) async -> WriteResult {
    let result = await write()
    // A web editor can swap the node of a field while its origin stays.
    let current = origin == self.origin ? self.element ?? element : element
    switch result {
    case .notStarted, .sourceChanged, .refused: break
    case .written: unconfirmedFields.removeAll { $0 == element || $0 == current }
    case .unverified: noteUnconfirmedWrite(to: current)
    }
    return result
  }

  /// A Paste shows nothing that Pim could confirm.
  public func noteUnconfirmedWrite(in origin: UUID) {
    if origin == self.origin, let element { noteUnconfirmedWrite(to: element) }
  }

  private func noteUnconfirmedWrite(to element: AXUIElement) {
    unconfirmedFields.removeAll { $0 == element }
    unconfirmedFields = unconfirmedFields.suffix(15) + [element]
  }

  /// A document, window or app can publish selected text without an editable TextContext.
  package struct AISelectionOrigin: Equatable {
    let element: AXUIElement
    let focus: AXUIElement?
    let window: AXUIElement?
    let range: NSRange?
    let marker: CFTypeRef?

    package static func == (lhs: Self, rhs: Self) -> Bool {
      func same(_ first: CFTypeRef?, _ second: CFTypeRef?) -> Bool {
        guard let first, let second else { return first == nil && second == nil }
        return CFEqual(first, second)
      }
      return CFEqual(lhs.element, rhs.element) && same(lhs.focus, rhs.focus)
        && same(lhs.window, rhs.window) && lhs.range == rhs.range && same(lhs.marker, rhs.marker)
    }
  }

  /// Geometry-only identity for a drag. A document may expose markers instead of an index.
  package struct DragSelection: Equatable {
    let element: AXUIElement
    let focus: AXUIElement?
    let window: AXUIElement?
    let range: NSRange?
    let marker: AXTextMarkerRange?
    let bounds: CGRect

    // A document ancestor's indices are not positions in the focused child.
    package var focusedRange: NSRange? { element == focus ? range : nil }

    /// The badge can precede the first command in this field. Watch for edits without
    /// reading text or changing the field observed for Undo.
    @MainActor package func trackingValueChanges(_ isCurrent: @escaping () -> Bool) -> () -> Bool {
      var pid: pid_t = 0
      var observer: AXObserver?
      let invalidate: AXObserverCallback = { observer, _, _, _ in
        CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(observer))
      }
      guard AXUIElementGetPid(element, &pid) == .success,
        AXObserverCreate(pid, invalidate, &observer) == .success, let observer
      else { return isCurrent }
      let status = FocusedElement.withInputBudget {
        FocusedElement.query(element) {
          AXObserverAddNotification(observer, element, kAXValueChangedNotification as CFString, nil)
        }
      }
      guard status == .success else { return isCurrent }
      CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
      // The invocation keeps the observer alive through focus warmup after the badge closes.
      return { CFRunLoopSourceIsValid(AXObserverGetRunLoopSource(observer)) && isCurrent() }
    }
  }

  package struct AISelectionAccess {
    package var dragSelection: DragSelection?
    package var hasSelection = false
    /// Text is selected, and it is more than a command may take.
    package var isTooLong = false
    package var bounds: CGRect?
    package var containerBounds: CGRect?
    package var text: String?
    package var origin: AISelectionOrigin?
    package var destination: (() -> Bool)?
  }

  @MainActor struct SelectionQuery {
    let application: AXUIElement
    let focused: AXUIElement?
    let window: AXUIElement?
    let field: (AXUIElement) -> Field?
    let parent: (AXUIElement) -> AXUIElement?
    let active: () -> Bool
    let rangeBounds: (NSRange, AXUIElement) -> CGRect?
    let readRange: (NSRange, AXUIElement) -> String?
    var attribute: (AXUIElement, String) -> CFTypeRef? = { $0.attribute($1).value }
    var parameterized: (AXUIElement, String, CFTypeRef) -> CFTypeRef? = {
      $0.parameterizedAttribute($1, $2).value
    }
  }

  /// Reads Selection from the focused AX source. Geometry probes never request selected text.
  package func aiSelection(
    includeText: Bool = false, matching original: DragSelection? = nil,
    dragEndpoints: (CGPoint, CGPoint)? = nil
  ) -> AISelectionAccess {
    guard ControlAccess.isFull, !IsSecureEventInputEnabled(), let app = KeyboardFocus.app
    else { return .init() }
    let pid = app.processIdentifier
    let application = AXUIElementCreateApplication(pid)
    var focused = FocusedElement.of(pid: pid)
    let focusedWindow = relatedElement(kAXFocusedWindowAttribute, of: application)
    if focused == nil || (focusedWindow.map { CFEqual($0, focused) } ?? false) {
      if let focusedWindow {
        focused = relatedElement(kAXFocusedUIElementAttribute, of: focusedWindow) ?? focused
      }
    }
    let query = SelectionQuery(
      application: application, focused: focused, window: focusedWindow,
      field: { self.textField(prefetched: (app, $0)) },
      parent: { self.relatedElement(kAXParentAttribute, of: $0) },
      active: { !IsSecureEventInputEnabled() && KeyboardFocus.pid == pid },
      rangeBounds: selectionBounds, readRange: readRaw)
    return aiSelection(
      in: query, includeText: includeText, matching: original, dragEndpoints: dragEndpoints)
  }

  func aiSelection(
    in query: SelectionQuery, includeText: Bool, matching original: DragSelection? = nil,
    dragEndpoints: (CGPoint, CGPoint)? = nil
  ) -> AISelectionAccess {
    if let original, original.focus != query.focused || original.window != query.window {
      return .init()
    }
    func read(_ field: Field) -> AISelectionAccess {
      aiSelection(
        on: field, in: query, includeText: includeText, matching: original,
        dragEndpoints: dragEndpoints)
    }
    if let focused = query.focused {
      guard let field = query.field(focused), !field.secure, field.enabled else {
        return .init()
      }
      var result = read(field)
      let textControl = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(field.role)
      if result.hasSelection || original?.element == focused || textControl
        || query.attribute(field.element, "AXEditable") as? Bool == true
      {
        if includeText, original == nil || result.text != nil {
          result.destination = aiReplacementDestination(in: field)
        }
        return result
      }

      // Browsers may expose a document Selection on the focused object's WebArea parent.
      var child = focused
      for _ in 0..<6 {
        guard let parent = query.parent(child), parent != child, parent != query.window
        else { break }
        child = parent
        guard let field = query.field(parent),
          ["AXWebArea", "AXDocument"].contains(field.role), !field.secure, field.enabled
        else {
          if original?.element == parent { return .init() }
          continue
        }
        let result = read(field)
        if result.hasSelection || original?.element == parent { return result }
      }
    }
    // Read only the selection explicitly published by the focused window or app. An arbitrary
    // descendant could hold a different selection from an inactive view.
    if let original, original.element != query.window && original.element != query.application {
      return .init()
    }
    for node in [query.window, query.application].compactMap({ $0 }) {
      guard let field = query.field(node), !field.secure, field.enabled else {
        if original?.element == node { return .init() }
        continue
      }
      let result = read(field)
      if result.hasSelection || original?.element == node { return result }
    }
    return .init()
  }

  private func selectionGeometry(
    on field: Field, in query: SelectionQuery, selectedRange: NSRange?, document: Bool,
    dragEndpoints: (CGPoint, CGPoint)?
  ) -> AISelectionAccess {
    let target = field.element
    let rangeBounds = selectedRange.flatMap { query.rangeBounds($0, target) }
    var markerBounds: CGRect?
    var markerRange: AXTextMarkerRange?
    // Indexed bounds do not guarantee AXStringForRange. Pin the marker before any fallback.
    if field.selection?.length != 0 || document,
      let marker = query.attribute(target, "AXSelectedTextMarkerRange")
    {
      if CFGetTypeID(marker) == AXTextMarkerRangeGetTypeID() {
        markerRange = (marker as! AXTextMarkerRange)
      }
      if rangeBounds?.isEmpty != false {
        markerBounds = Self.selectionMarkerBounds(marker) { range in
          Self.decodeValue(
            query.parameterized(target, "AXBoundsForTextMarkerRange", range),
            as: .cgRect, into: CGRect.zero)
        }
      }
    }
    let bounds = markerBounds ?? rangeBounds
    let container = bounds.flatMap { bounds in
      dragEndpoints.flatMap { start, end in
        let padded = bounds.insetBy(dx: -16, dy: -16)
        return padded.contains(start) != padded.contains(end) ? frame(of: target) : nil
      }
    }
    return AISelectionAccess(
      dragSelection: bounds.map {
        DragSelection(
          element: target, focus: query.focused, window: query.window, range: selectedRange,
          marker: markerRange, bounds: $0)
      },
      hasSelection: selectedRange != nil || markerBounds != nil, bounds: bounds,
      containerBounds: container)
  }

  private func aiSelection(
    on field: Field, in query: SelectionQuery, includeText: Bool, matching original: DragSelection?,
    dragEndpoints: (CGPoint, CGPoint)?
  ) -> AISelectionAccess {
    let target = field.element
    let selectedRange = field.selection.flatMap { $0.length > 0 ? $0 : nil }
    let document = ["AXWebArea", "AXDocument", kAXGroupRole, kAXWindowRole, kAXApplicationRole]
      .contains(field.role)
    // Follow the same geometry-only search that found the badge. A text-only child
    // must not shadow its document or supply text for the document's marker.
    if !includeText || original != nil {
      let geometry = selectionGeometry(
        on: field, in: query, selectedRange: selectedRange, document: document,
        dragEndpoints: dragEndpoints)
      guard includeText, geometry.dragSelection == original else { return geometry }
    }

    @MainActor func matchesDrag() -> Bool {
      guard let original else { return true }
      guard query.active(), let current = query.field(target), !current.secure, current.enabled,
        current.selection == field.selection
      else { return false }
      guard let marker = original.marker else { return true }
      guard let currentMarker = query.attribute(target, "AXSelectedTextMarkerRange") else {
        return false
      }
      return CFEqual(marker, currentMarker)
    }

    // An unsupported read can fall through. A changed selection ends the entire acquisition,
    // even if the provider restores the original range before the command's final check.
    var isTooLong = (selectedRange?.length ?? 0) > 16_384
    @MainActor func checked(_ text: String?) throws -> String? {
      guard matchesDrag() else { throw CommandStatus.stale }
      if let text, !Command.translation.acceptsSourceLength(text) { isTooLong = true }
      return text
    }
    @MainActor func selectedText() throws -> String? {
      try checked(query.attribute(target, kAXSelectedTextAttribute) as? String)
    }
    guard matchesDrag() else { return .init() }
    let selection = try? Self.aiSelectionRead(
      range: field.selection, document: document, preferMarker: original != nil,
      readRange: { try checked(query.readRange($0, target)) },
      readMarker: {
        if let original { return original.marker }
        return query.attribute(target, "AXSelectedTextMarkerRange")
      },
      readMarkerText: { marker in
        if let plain = try checked(
          query.parameterized(target, "AXStringForTextMarkerRange", marker) as? String),
          !plain.isEmpty
        {
          return plain
        }
        let attributed =
          query.parameterized(target, "AXAttributedStringForTextMarkerRange", marker)
          as? NSAttributedString
        return try checked(attributed?.string)
      },
      readSelectedText: {
        guard let first = try selectedText() else { return nil }
        guard original != nil else { return first }
        guard Command.translation.acceptsSourceLength(first), let second = try selectedText(),
          first.utf16.elementsEqual(second.utf16)
        else { return nil }
        return first
      })
    guard query.active(), let selection,
      selectedRange != nil || selection.text != nil || isTooLong
    else { return .init() }
    let origin = AISelectionOrigin(
      element: target, focus: query.focused, window: query.window, range: selectedRange,
      marker: selection.marker)
    // Without a range, a shorter second reading may be a part of the first one.
    isTooLong = isTooLong && (selection.text == nil || selectedRange == nil)
    let text = isTooLong ? nil : selection.text
    return AISelectionAccess(
      dragSelection: text != nil || isTooLong ? original : nil,
      hasSelection: true, isTooLong: isTooLong, text: text, origin: origin)
  }

  static func selectionMarkerBounds(_ marker: CFTypeRef, read: (CFTypeRef) -> CGRect?) -> CGRect? {
    func bounds(_ value: CFTypeRef) -> CGRect? {
      guard let rect = read(value), !rect.isEmpty, !rect.isInfinite else { return nil }
      return rect
    }
    if let rect = bounds(marker) { return rect }
    // Chromium can expose a backward selection in drag order but only measure it in
    // document order. Reverse the geometry query without changing the user's selection.
    guard CFGetTypeID(marker) == AXTextMarkerRangeGetTypeID() else { return nil }
    let range = marker as! AXTextMarkerRange
    let start = AXTextMarkerRangeCopyStartMarker(range)
    let end = AXTextMarkerRangeCopyEndMarker(range)
    guard !CFEqual(start, end) else { return nil }
    return bounds(AXTextMarkerRangeCreate(nil, end, start))
  }

  static func aiSelectionRead(
    range: NSRange?, document: Bool, preferMarker: Bool = false,
    readRange: (NSRange) throws -> String?,
    readMarker: () -> CFTypeRef?,
    readMarkerText: (CFTypeRef) throws -> String?,
    readSelectedText: () throws -> String?
  ) rethrows -> (text: String?, marker: CFTypeRef?) {
    // A language choice re-reads the same source without the drag. Keep its marker even
    // when the indexed or selected-text read succeeds on one of the two attempts.
    let marker = range?.length == 0 && !document ? nil : readMarker()
    let text = try aiSelectedText(
      range: range, document: document, preferMarker: preferMarker,
      readRange: readRange,
      readMarkerRange: {
        guard let marker else { return nil }
        return try readMarkerText(marker)
      },
      readSelectedText: readSelectedText)
    return (text, marker)
  }

  static func aiSelectedText(
    range: NSRange?, document: Bool, preferMarker: Bool = false,
    readRange: (NSRange) throws -> String?, readMarkerRange: () throws -> String?,
    readSelectedText: () throws -> String?
  ) rethrows -> String? {
    func accepted(_ text: String?, length: Int? = nil) -> String? {
      guard let text, !text.isEmpty, Command.translation.acceptsSourceLength(text),
        length == nil || length == text.utf16.count
      else { return nil }
      return text
    }
    if let range, range.length > 0 {
      guard range.length <= 16_384 else { return nil }
      if let text = try accepted(readRange(range), length: range.length) { return text }
    }
    // A document may publish a placeholder {0, 0} and a real nonempty marker range.
    // A collapsed editable range never falls through to another text source.
    if range?.length == 0 { return document ? try accepted(readMarkerRange()) : nil }
    if preferMarker {
      return try accepted(readMarkerRange(), length: range?.length)
        ?? accepted(readSelectedText(), length: range?.length)
    }
    return try accepted(readSelectedText(), length: range?.length)
      ?? accepted(readMarkerRange(), length: range?.length)
  }

  private func aiReplacementDestination(in field: Field) -> (() -> Bool)? {
    guard let selectedRange = field.selection, selectedRange.length > 0,
      permitsAIReplacement(in: field)
    else { return nil }
    let target = field.element
    _ = context(after: .editable(field, selectedRange))
    if observer == nil {
      observe(target)
    } else {
      observeValueChanges(on: target)
    }
    guard observesValueChanges else { return nil }
    let targetPID = field.app.processIdentifier
    let window = window(of: target)
    return { [weak self] in
      guard let self, observesValueChanges,
        let current = textField(), current.app.processIdentifier == targetPID,
        CFEqual(current.element, target), current.selection == selectedRange,
        permitsAIReplacement(in: current)
      else { return false }
      if let window {
        return self.window(of: current.element).map { CFEqual(window, $0) } == true
      }
      return true
    }
  }

  private func permitsAIReplacement(in field: Field) -> Bool {
    guard !field.secure, field.editableSelection != nil else { return false }
    if field.element.attribute("AXEditable").value as? Bool == true { return true }
    if [kAXGroupRole, "AXWebArea"].contains(field.role) {
      // A Chromium article can advertise replacement capabilities on its AXWebArea.
      // Require an editable ancestor owned by that Selection for container roles.
      let ancestor = field.element.attribute("AXEditableAncestor").value
      return ancestor.map { CFGetTypeID($0) == AXUIElementGetTypeID() } == true
    }
    return fieldCapabilities(field.element).writable
      || settable(field.element, kAXValueAttribute) == true
  }

  private func selectionBounds(of range: NSRange, in target: AXUIElement) -> CGRect? {
    guard let value = Self.rangeValue(range),
      let rect = Self.decodeValue(
        target.directParameterizedAttribute(kAXBoundsForRangeParameterizedAttribute, value).value,
        as: .cgRect, into: CGRect.zero),
      rect.width > 0 || rect.height > 0
    else { return nil }
    return rect
  }

  public func dictationWordBounds(_ snapshot: TextSnapshot) -> CGRect? {
    guard snapshot.context.selection == snapshot.range.endCaret,
      let element = element(in: snapshot.context.origin), !snapshot.text.isEmpty,
      let frame = frame(of: element)
    else { return nil }
    func visible(_ raw: CFTypeRef?) -> CGRect? {
      guard let rect = Self.decodeValue(raw, as: .cgRect, into: CGRect.zero),
        !rect.isEmpty, frame.contains(rect)
      else { return nil }
      return rect
    }
    // Chromium can return an empty indexed rectangle even when its text markers are valid.
    if let selected = element.attribute("AXSelectedTextMarkerRange").value,
      CFGetTypeID(selected) == AXTextMarkerRangeGetTypeID()
    {
      let caret = AXTextMarkerRangeCopyStartMarker(selected as! AXTextMarkerRange)
      if let word = element.parameterizedAttribute("AXLeftWordTextMarkerRangeForTextMarker", caret)
        .value,
        let text = element.parameterizedAttribute("AXStringForTextMarkerRange", word).value
          as? String,
        !text.isEmpty, snapshot.text.hasSuffix(text),
        let bounds = visible(
          element.parameterizedAttribute("AXBoundsForTextMarkerRange", word).value)
      {
        return bounds
      }
    }
    var lastWord: NSRange?
    snapshot.text.enumerateSubstrings(
      in: snapshot.text.startIndex..<snapshot.text.endIndex, options: [.byWords, .reverse]
    ) { _, range, _, stop in
      lastWord = NSRange(range, in: snapshot.text)
      stop = true
    }
    guard var lastWord else { return nil }
    lastWord.location += snapshot.range.location
    guard let value = Self.rangeValue(lastWord) else { return nil }
    return visible(
      element.parameterizedAttribute(kAXBoundsForRangeParameterizedAttribute, value).value)
  }

  /// Screen bounds of the Insertion point (top-left origin, as AX reports), for Notice placement.
  public var insertionPointBounds: CGRect? {
    guard case .editable(let field, let selection) = probe() else {
      return nil
    }
    func bounds(_ range: NSRange) -> CGRect? {
      guard let value = Self.rangeValue(range),
        let rect = Self.decodeValue(
          field.element.directParameterizedAttribute(kAXBoundsForRangeParameterizedAttribute, value)
            .value,
          as: .cgRect, into: CGRect.zero),
        rect.width > 0 || rect.height > 0
      else { return nil }
      return rect
    }
    let caret = selection.location
    return Self.noticeCaretBounds(
      caret: bounds(NSRange(location: caret, length: 0)),
      previousCharacter: caret > 0 ? bounds(NSRange(location: caret - 1, length: 1)) : nil)
  }

  /// AppKit AX can place an empty range above its line. Correct only when the preceding glyph
  /// ends at the same x; a wrapped/new line has a different x and keeps its own caret bounds.
  static func noticeCaretBounds(caret: CGRect?, previousCharacter: CGRect?) -> CGRect? {
    guard let caret else { return previousCharacter }
    guard let previousCharacter, previousCharacter.width > 0,
      abs(caret.minX - previousCharacter.maxX) <= 1, caret.maxY <= previousCharacter.minY
    else { return caret }
    return CGRect(
      x: caret.minX, y: previousCharacter.minY, width: caret.width, height: previousCharacter.height
    )
  }

  /// Screen frame of the focused field (top-left origin, as AX reports), the Notice fallback
  /// when the field cannot place its Insertion point.
  public var focusedFieldFrame: CGRect? {
    guard case .editable(let field, _) = probe() else { return nil }
    return frame(of: field.element)
  }

  private func frame(of element: AXUIElement) -> CGRect? {
    guard
      let origin = Self.decodeValue(
        element.attribute(kAXPositionAttribute).value, as: .cgPoint, into: CGPoint.zero),
      let size = Self.decodeValue(
        element.attribute(kAXSizeAttribute).value, as: .cgSize, into: CGSize.zero),
      size.width > 0, size.height > 0
    else { return nil }
    return CGRect(origin: origin, size: size)
  }

  enum Probe {
    case none, secure, unsupported, behindPanel
    case missingSelection(Field)
    case editable(Field, NSRange)
  }

  /// During its own write Pim reads the field also behind a panel, to see the result or to take back
  /// its selection. The write itself asks where the keyboard is.
  private var app: NSRunningApplication? {
    isWriting ? NSWorkspace.shared.frontmostApplication : KeyboardFocus.app
  }

  private func probe() -> Probe {
    guard ControlAccess.isFull, NSWorkspace.shared.frontmostApplication != nil else {
      return .none
    }
    guard !IsSecureEventInputEnabled() else { return .secure }
    guard let app else { return .behindPanel }
    guard let element = FocusedElement.of(pid: app.processIdentifier),
      let target = textField(prefetched: (app, element))
    else { return .none }
    return probe(target)
  }

  func probe(_ target: Field) -> Probe {
    guard !target.secure else { return .secure }
    // A field that hides its Insertion point cannot be corrected by any write method.
    guard
      let selection = target.commandSelection(
        countStatus: characterCount(of: target.element, minimum: 0).status)
    else {
      if target.missingSelectionReply, target.enabled,
        Self.acceptsFieldRole(target.role, hasSelectionRange: false)
      {
        return .missingSelection(target)
      }
      return .unsupported
    }
    if forDictation {
      let access = fieldCapabilities(target.element)
      guard access.writable, access.supportsStringForRange, permitsAIReplacement(in: target)
      else { return .unsupported }
    }
    return .editable(target, selection)
  }

  /// The focused, enabled text field. Protection is read again every time: a web field can turn
  /// into a password field on the same element.
  private func textField(
    prefetched: (NSRunningApplication, AXUIElement)? = nil, includingCount: Bool = false
  ) -> Field? {
    guard ControlAccess.isFull, !IsSecureEventInputEnabled(),
      let app = prefetched?.0 ?? app,
      let target = prefetched?.1 ?? FocusedElement.of(pid: app.processIdentifier)
    else { return nil }
    var raw: CFArray?
    var names = [
      kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute, kAXSelectedTextRangeAttribute,
    ]
    if includingCount { names.append(kAXNumberOfCharactersAttribute) }
    guard
      FocusedElement.query(
        target,
        {
          AXUIElementCopyMultipleAttributeValues(target, names as CFArray, [], &raw)
        }) == .success,
      let values = raw as? [AnyObject], values.count == names.count
    else { return nil }
    return Self.field(target, app: app, values: values)
  }

  static func field(_ target: AXUIElement, app: NSRunningApplication, values: [AnyObject]) -> Field?
  {
    guard values.count == 4 || values.count == 5,
      values[1] is String || Self.optionalAttributeIsAbsent(values[1]),
      CFGetTypeID(values[2]) == CFBooleanGetTypeID() || Self.optionalAttributeIsAbsent(values[2])
    else { return nil }
    let selection = Self.range(values[3])
    return Field(
      element: target, app: app, role: values[0] as? String ?? "",
      secure: values[1] as? String == kAXSecureTextFieldSubrole,
      enabled: values[2] as? Bool != false,
      selection: selection,
      characterCount: values.count == 5 && CFGetTypeID(values[4]) == CFNumberGetTypeID()
        ? values[4] as? Int : nil,
      missingSelectionReply: selection == nil && values[2] as? Bool == true
        && (CFGetTypeID(values[3]) == CFNullGetTypeID()
          || decodeValue(values[3], as: .axError, into: AXError.failure) == .noValue)
    )
  }

  /// Bulk AX reads can succeed while individual attributes contain an AXError.
  static func optionalAttributeIsAbsent(_ value: CFTypeRef) -> Bool {
    if CFGetTypeID(value) == CFNullGetTypeID() { return true }
    let error = decodeValue(value, as: .axError, into: AXError.failure)
    return error == .attributeUnsupported || error == .noValue
  }

  nonisolated static let rangeReplacement = "AXReplaceRangeWithText"

  nonisolated static func replaceRange(_ range: NSRange, with text: String, in element: AXUIElement)
    -> (AXError, Bool?)
  {
    guard let value = rangeValue(range) else { return (.illegalArgument, nil) }
    let parameters = ["AXReplacementRange": value, "AXReplacementText": text] as CFDictionary
    let reply = element.directParameterizedAttribute(rangeReplacement, parameters)
    return (reply.status, reply.value as? Bool)
  }

  private func fieldCapabilities(_ element: AXUIElement) -> FieldCapabilities {
    if let capabilities, CFEqual(capabilities.element, element) { return capabilities }
    capabilities = nil
    let names = parameterizedAttributes(element)
    let supportsRange = names?.contains(Self.rangeReplacement) == true
    let writable =
      supportsRange
      ? true
      : settable(element, kAXSelectedTextAttribute).flatMap {
        $0 ? settable(element, kAXSelectedTextRangeAttribute) : false
      }
    let attributes = attributes(element)
    let result = FieldCapabilities(
      element: element, writable: writable == true, supportsRangeReplacement: supportsRange,
      supportsStringForRange: names?.contains(kAXStringForRangeParameterizedAttribute) == true,
      isChromium: WebLine.isChromium(attributes: attributes, parameterized: names))
    // A transient AX failure does not establish that a capability is absent.
    if names != nil, writable != nil, attributes != nil { capabilities = result }
    return result
  }

  public func read(_ range: NSRange, in origin: UUID, checking: (TextContext?) -> Bool) -> String? {
    let current = context
    guard checking(current), current?.origin == origin else { return nil }
    return readCurrentRange(range, in: origin)
  }

  public func characterCount(in origin: UUID) -> Int? {
    guard let element = element(in: origin) else { return nil }
    return characterCount(of: element).count
  }

  // Read count and selection in the same AX reply. The indexed source and the
  // subsequent write are separate calls, so this cannot lock the host editor.
  public func characterCount(ifMatching expected: TextContext) -> Int? {
    guard let element = element(in: expected.origin), let field = textField(includingCount: true),
      CFEqual(field.element, element), field.app.processIdentifier == pid,
      !field.secure, field.editableSelection == expected.selection
    else { return nil }
    return field.characterCount
  }

  // The caller just verified context, with no suspension between the two reads.
  private func readCurrentRange(_ range: NSRange, in origin: UUID) -> String? {
    guard let element = element(in: origin) else { return nil }
    return readRaw(range, element: element)
  }

  // The saved field, also behind a panel. Whoever needs the keyboard there asks for the context.
  private func element(in origin: UUID) -> AXUIElement? {
    guard self.origin == origin, let element, !IsSecureEventInputEnabled(),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    else { return nil }
    return element
  }

  public func holds(_ snapshot: TextSnapshot) -> Bool {
    guard ControlAccess.isFull, let element = element(in: snapshot.context.origin) else {
      return false
    }
    let (status, subrole) = element.attribute(kAXSubroleAttribute)
    guard
      status == .attributeUnsupported || status == .noValue
        || (status == .success
          && (subrole as? String).map { $0 != kAXSecureTextFieldSubrole } == true)
    else { return false }
    guard let actual = readRaw(snapshot.range, element: element) else { return false }
    return matchesSourceText(actual, expected: snapshot.text)
  }

  public func matches(_ snapshot: TextSnapshot) -> Bool {
    guard context == snapshot.context, let element,
      let actual = readRaw(snapshot.range, element: element),
      matchesSourceText(actual, expected: snapshot.text)
    else { return false }
    return snapshot.allowsParagraphStart(
      AXParagraph.start(in: element, caret: snapshot.context.selection.location))
  }

  public func textBeforeInsertionPoint(checking: (TextContext?) -> Bool)
    -> (snapshot: TextSnapshot, truncated: Bool, boundary: TextSnapshot?)?
  {
    guard let (context, element) = insertionPointField(checking: checking) else { return nil }
    return InsertionPointText.snapshot(
      context: context,
      paragraphStart: AXParagraph.start(in: element, caret: context.selection.location),
      read: { readRaw($0, element: element) })
  }

  private func readRaw(_ range: NSRange, element: AXUIElement) -> String? {
    // A Selection-only fallback would lose readback and Undo once the caret collapses.
    rangeRead(range, element: element).1
  }

  private func rangeRead(_ range: NSRange, element: AXUIElement) -> (AXError, String?) {
    guard range.location >= 0, range.length >= 0, range.length <= 32_768,
      let value = Self.rangeValue(range)
    else {
      return (.illegalArgument, nil)
    }
    // Preflight and AI can also inspect a document, window or app outside the tracked field.
    let observer = readObserver
    let tracked = self.element
    let origin = self.origin
    let (status, raw) = element.parameterizedAttribute(
      kAXStringForRangeParameterizedAttribute, value)
    guard let text = raw as? String, text.utf16.count == range.length else { return (status, nil) }
    if let observer, let tracked, CFEqual(tracked, element) {
      observer.observe(origin, .text(range, text))
    }
    return (status, text)
  }

  public func paragraphStart(in origin: UUID) -> Int? {
    guard let (context, element) = insertionPointField(), context.origin == origin else {
      return nil
    }
    return AXParagraph.start(in: element, caret: context.selection.location)
  }

  private func insertionPointField(checking: (TextContext?) -> Bool = { _ in true })
    -> (TextContext, AXUIElement)?
  {
    let current = context
    guard checking(current), let context = current, context.selection.length == 0, let element
    else { return nil }
    return (context, element)
  }

  public func replacementReadback(
    origin: UUID, range: NSRange, text: String, caret: CaretTarget, expectedCharacterCount: Int?,
    source: TextSnapshot? = nil
  ) async -> TextSnapshot? {
    await waitForReplacement(
      origin: origin, range: range, text: text, caret: caret,
      expectedCharacterCount: expectedCharacterCount, observing: source?.restoreSelection,
      layout: source?.layoutWrite, read: { readCurrentRange(range, in: origin) },
      confirm: { self.context == $0 })
  }

  public func replace(
    _ snapshot: TextSnapshot, with text: FieldText, caret: CaretTarget,
    evidence: ReplacementEvidence, mayBegin: @MainActor (NSRange) -> Bool
  ) async -> WriteResult {
    guard !Task.isCancelled, evidence.confirm(matches(snapshot)), let element else {
      return .notStarted
    }
    return await replace(
      snapshot, with: text.string, caret: caret, in: element, evidence: evidence,
      mayBegin: mayBegin)
  }

  func replace(
    _ snapshot: TextSnapshot, with text: String, caret: CaretTarget, in element: AXUIElement,
    evidence: ReplacementEvidence, mayBegin: @MainActor (NSRange) -> Bool
  ) async -> WriteResult {
    isWriting = true
    defer { isWriting = false }
    return await noting(element, in: snapshot.context.origin) {
      await write(
        snapshot, with: text, to: element, caret: caret, evidence: evidence,
        mayBegin: mayBegin)
    }
  }

  private func write(
    _ snapshot: TextSnapshot, with text: String, to element: AXUIElement, caret: CaretTarget,
    evidence: ReplacementEvidence, mayBegin: @MainActor (NSRange) -> Bool
  ) async -> WriteResult {
    let destination = pid
    var recoveryField: Field?
    func sameSelectionTarget() -> Bool {
      guard let recoveryField else { return false }
      return matchesSelectionField(recoveryField)
    }
    func firstSelectionRead(on selected: AXUIElement?) -> TextContext? {
      guard snapshot.context.selection.length == 0, snapshot.range.length > 0 else {
        return context
      }
      let observed = probe()
      if case .missingSelection(let field) = observed { recoveryField = field }
      return firstSelectionContext(
        after: observed, in: selected, origin: snapshot.context.origin, evidence: evidence)
    }
    // While a temporary selection is live, use the last focus answer and local state only.
    func sameTarget() -> Bool {
      self.origin == snapshot.context.origin && !IsSecureEventInputEnabled()
        && NSWorkspace.shared.frontmostApplication?.processIdentifier == destination
        && KeyboardFocus.lastAnswerAllows(destination)
    }
    let postKeyboard: @MainActor (CGEvent) -> Bool = { event in
      guard
        evidence.permitsKeyboardPost(
          secureInput: IsSecureEventInputEnabled(), origin: self.origin,
          expectedOrigin: snapshot.context.origin,
          foregroundPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
          destination: destination),
        KeyboardReplacement.mayPost(
          event, evidence: evidence, keyboardStays: KeyboardFocus.lastAnswerAllows(destination))
      else { return false }
      event.postToPid(destination)
      return true
    }
    // Decided once, before anything moves the selection. A refusal is final for every writer.
    let (writer, change) = plan(for: snapshot, with: text, in: element)
    lineChange = change
    defer { lineChange = nil }
    func keyboardWrite() async -> WriteResult {
      if let refusal = writer.keyRefusal { return .refused(refusal) }
      return await KeyboardReplacement.replace(
        snapshot, with: text, caret: caret, field: self, evidence: evidence,
        forDictation: forDictation, textStart: writer.needsTextStart ? element : nil,
        markerOnly: change?.wordStart != nil,
        checkKeyboard: { KeyboardFocus.pid == destination },
        keyboardStays: { sameTarget() && sameSelectionTarget() },
        firstSelectionRead: { firstSelectionRead(on: self.element) },
        mayBegin: mayBegin, post: postKeyboard)
    }
    if !writer.allowsDirect || (commandUsesKeyboardEvents && !forDictation) {
      return await keyboardWrite()
    }
    let minimumCount = max(NSMaxRange(snapshot.range), NSMaxRange(snapshot.context.selection))
    func confirmedCount(_ expected: TextContext) -> Int? {
      let observer = readObserver
      let count = characterCount(ifMatching: expected)
      if let count, count >= minimumCount { observer?.observe(expected.origin, .count(count)) }
      return count
    }
    // AI eligibility reads the field and must precede the final source checks.
    // Voice can be revoked by the event tap while those checks are in progress.
    let direct: WriteResult
    if fieldCapabilities(element).supportsRangeReplacement {
      // Chromium's indexed ranges can omit paragraph separators. The range writer may
      // address different text across that boundary, while the Selection setter round-trips it.
      let paragraph = AXParagraph.start(in: element, caret: snapshot.context.selection.location)
      guard evidence.confirm(snapshot.allowsParagraphStart(paragraph)) else {
        return .sourceChanged
      }
      if let paragraph, paragraph > 0, snapshot.range.location >= paragraph {
        return await keyboardWrite()
      }
      // WebKit advertises AXSelectedText as writable but can leave it unchanged.
      // Use its explicit range replacement and verify the asynchronously updated AX tree.
      guard
        var length = evidence.measure(
          characterCount(of: element, minimum: minimumCount).count, replacing: snapshot, with: text)
      else { return .sourceChanged }
      let placeholder =
        forDictation
        ? DictationPlaceholder(field: self, source: snapshot, text: text, count: length.original)
        : nil
      direct = await Self.replaceRange(
        snapshot, with: text, caret: caret,
        window: {
          let window = self.textBeforeInsertionPoint { evidence.confirm($0 == snapshot.context) }
          return evidence.confirm(snapshot.allowsAlignment(window)) ? window : nil
        },
        matches: {
          evidence.mayPrepare && mayBegin(snapshot.context.selection)
            && evidence.confirm(self.matches($0) && self.context == $0.context)
        },
        matchesCount: { length.stillMatches(confirmedCount(snapshot.context)) },
        maySubmit: {
          evidence.mayWrite(ifKeyboardStays: KeyboardFocus.pid == destination)
            && evidence.permitsPreparation(forDictation: self.forDictation) {
              mayBegin(snapshot.context.selection)
            }
        },
        write: { range, text in
          Self.replaceRange(range, with: text, in: element)
        },
        readback: { range, text, caret in
          await self.verifiedReplacement(
            origin: snapshot.context.origin, range: range, text: text, caret: caret,
            expectedCharacterCount: length.expected, source: snapshot, placeholder: placeholder)?
            .snapshot
        })
    } else {
      direct = await Self.replaceSelectedText(
        snapshot, with: text, caret: caret, evidence: evidence,
        context: { self.context }, firstSelectionRead: { firstSelectionRead(on: element) },
        sameSelectionTarget: sameSelectionTarget, read: readCurrentRange,
        select: { self.setRange($0, element: element) },
        characterCount: { self.characterCount(of: element, minimum: minimumCount).count },
        confirmedCount: confirmedCount,
        forDictation: forDictation,
        mayPrepareSelection: {
          !snapshot.isAutoCorrection || mayBegin(snapshot.context.selection)
        },
        mayBegin: { mayBegin(snapshot.range) },
        checkKeyboard: { KeyboardFocus.pid == destination }, keyboardStays: sameTarget,
        write: { value in
          element.setAttribute(kAXSelectedTextAttribute, to: value as CFString)
        })
    }
    if case .notStarted = direct { capabilities = nil }
    if forDictation || evidence.isHeldBack { return direct }
    return await Self.replaceWithKeyboardFallback(
      direct, canFallback: { evidence.mayPrepare && self.matches(snapshot) },
      keyboardWrite: keyboardWrite)
  }

  /// Which writers keep the lines of a web field apart. Other fields have no hidden breaks.
  func writer(
    for snapshot: TextSnapshot, with text: String, in element: AXUIElement,
    within limit: Duration = WebLine.timeLimit
  ) -> WebLine.Writer {
    guard fieldCapabilities(element).isChromium else { return .any }
    return WebLine.writer(
      for: snapshot.range, with: text, replacing: snapshot.text,
      selection: snapshot.context.selection, count: characterCount(of: element).count, in: element,
      within: limit)
  }

  /// The writer above, or the one for every line where it would not do.
  private func plan(
    for snapshot: TextSnapshot, with text: String, in element: AXUIElement,
    within limit: Duration = WebLine.timeLimit
  ) -> (writer: WebLine.Writer, change: WebLine.Change<AXTextMarker>?) {
    let writer = writer(for: snapshot, with: text, in: element, within: limit)
    if !fixesEveryWebLine,
      let word = WebLine.wordChange(
        snapshot, with: text, instead: writer, in: element,
        canSelectMarkers: settable(element, "AXSelectedTextMarkerRange") == true)
    {
      return (.keysOnly, word)
    }
    guard fixesEveryWebLine,
      let change = WebLine.change(
        to: snapshot.range, with: text, replacing: snapshot.text,
        selection: snapshot.context.selection, instead: writer, in: element)
    else { return (writer, nil) }
    return (.keysOnly, change)
  }

  public func refusal(toReplace snapshot: TextSnapshot) -> CommandStatus? {
    refusal(toReplace: snapshot, with: "")
  }

  public func refusal(toReplace snapshot: TextSnapshot, with text: String) -> CommandStatus? {
    element(in: snapshot.context.origin).flatMap {
      plan(for: snapshot, with: text, in: $0, within: WebLine.startLimit).writer.refusal
    }
  }

  public func refusal(toPasteOver context: TextContext) -> CommandStatus? {
    let selected = TextSnapshot(context: context, range: context.selection, text: "")
    // A Paste goes to the selection as it is.
    return element(in: context.origin).flatMap {
      writer(for: selected, with: "", in: $0).pasteRefusal(over: context.selection)
    }
  }

  public func keepsLine(_ context: TextContext) async -> Bool {
    guard let lineChange else { return true }
    guard let element = element(in: context.origin) else { return false }
    return await WebLine.keep(context.selection, of: lineChange, in: element) {
      self.context == context
    }
  }

  static func replaceWithKeyboardFallback(
    _ direct: WriteResult, canFallback: () -> Bool,
    keyboardWrite: () async -> WriteResult
  ) async -> WriteResult {
    guard case .notStarted = direct, !Task.isCancelled else { return direct }
    guard canFallback(), !Task.isCancelled else { return .sourceChanged }
    return await keyboardWrite()
  }

  static func replaceRange(
    _ snapshot: TextSnapshot, with text: String, caret: CaretTarget,
    window: () -> (snapshot: TextSnapshot, truncated: Bool, boundary: TextSnapshot?)?,
    matches: (TextSnapshot) -> Bool, matchesCount: () -> Bool = { true },
    maySubmit: () -> Bool = { true },
    write: (NSRange, String) -> (status: AXError, accepted: Bool?),
    readback: (NSRange, String, CaretTarget) async -> TextSnapshot?
  ) async -> WriteResult {
    var replacement = TextReplacement(snapshot, with: text)
    if snapshot.range.location > 0, snapshot.startsAtLeadingMark {
      // Chromium can leave the leading mark behind when an AX range starts inside its cluster.
      guard let window = window() else { return .notStarted }
      guard snapshot.agreesWithInsertionWindow(window.snapshot) else { return .sourceChanged }
      guard let prefix = snapshot.leadingClusterPrefix(in: window) else { return .notStarted }
      if !prefix.isEmpty {
        replacement.updateSource(in: snapshot.context, preserving: prefix)
      }
    }
    snapshot.restoreSelection?.step = .prepareIndexed(replacement.writeRange)
    guard !Task.isCancelled, matches(replacement.source) else { return .notStarted }
    guard matchesCount() else { return .sourceChanged }
    guard maySubmit(), snapshot.layoutWrite?.canContinue != false, !Task.isCancelled else {
      return .notStarted
    }
    if snapshot.isAutoCorrection {
      snapshot.restoreSelection?.step = .write(replacement.writeRange)
    }
    let reply = write(replacement.source.range, replacement.writeText)
    switch reply.status {
    case .success:
      if reply.accepted == false { return .notStarted }
    case .cannotComplete, .failure, .noValue:
      // A lost reply does not rule out a pending edit. Only readback can settle it.
      break
    default:
      return .notStarted
    }
    snapshot.layoutWrite?.submit(replacement.writeRange, replacing: snapshot.context.selection)
    let verified = await readback(replacement.writeRange, replacement.writeText, caret)
    return WriteResult(readback: verified.map(replacement.result(from:)))
  }

  static func replaceSelectedText(
    _ snapshot: TextSnapshot, with text: String, caret: CaretTarget,
    evidence: ReplacementEvidence = .init(),
    context: @escaping @MainActor () -> TextContext?,
    firstSelectionRead: (@MainActor () -> TextContext?)? = nil,
    sameSelectionTarget: @MainActor () -> Bool = { true },
    read: @MainActor (NSRange, UUID) -> String?,
    select: @MainActor (NSRange) -> Bool, characterCount: @MainActor () -> Int?,
    confirmedCount: (@MainActor (TextContext) -> Int?)? = nil,
    forDictation: Bool = false, mayPrepareSelection: @MainActor () -> Bool = { true },
    mayBegin: @MainActor () -> Bool = { true },
    checkKeyboard: @MainActor () -> Bool = { true },
    keyboardStays: @MainActor () -> Bool = { true },
    write: @MainActor (String) -> AXError
  ) async -> WriteResult {
    let origin = snapshot.context.origin
    let selected = TextContext(origin: origin, selection: snapshot.range)
    let range = NSRange(location: snapshot.range.location, length: text.utf16.count)
    guard !Task.isCancelled else { return .notStarted }
    let originalCount = withSelectedTextBudget(characterCount)
    guard var length = evidence.measure(originalCount, replacing: snapshot, with: text) else {
      return .sourceChanged
    }
    var temporary: TemporarySelection?
    func requestSelection(_ range: NSRange) -> Bool {
      snapshot.restoreSelection?.step = .select(range)
      return select(range)
    }
    func abort() async -> WriteResult {
      await temporary?.restore(
        original: snapshot, target: snapshot, length: length, evidence: evidence,
        context: context, read: { read($0, $1.origin) }, characterCount: characterCount,
        mayRecover: { keyboardStays() && sameSelectionTarget() && isCurrent() },
        select: { range, _ in requestSelection(range) })
      return length.refusal
    }
    func isCurrent() -> Bool {
      evidence.permitsPreparation(forDictation: forDictation, mayBegin: mayBegin)
    }
    func submissionCount() -> Int? {
      if let confirmedCount { return confirmedCount(selected) }
      let count = characterCount()
      return context() == selected ? count : nil
    }

    // Keep Selection, source verification, and text submission synchronous. While the
    // temporary Selection is live, a physical key must not be delivered across an await.
    let status = withSelectedTextBudget { () -> AXError? in
      guard evidence.confirm(context() == snapshot.context), !Task.isCancelled else { return nil }
      if selected != snapshot.context {
        guard isCurrent(), mayPrepareSelection(),
          evidence.mayWrite(ifKeyboardStays: checkKeyboard()),
          evidence.confirm(context() == snapshot.context), evidence.mayPrepare,
          requestSelection(snapshot.range)
        else {
          return nil
        }
        temporary = .pendingAX
      } else {
        // AI can query the field in its write gate. Confirm the selection again below.
        guard evidence.mayPrepare, mayBegin() else { return nil }
      }
      guard evidence.mayPrepare, !Task.isCancelled else { return nil }
      let observed =
        if case .pendingAX = temporary, let firstSelectionRead {
          firstSelectionRead()
        } else {
          context()
        }
      if observed == nil, case .pendingAX = temporary {
        temporary = .missedAXReply
        evidence.missedSelection = true
        return nil
      }
      guard
        evidence.confirm(
          temporary == nil ? observed == snapshot.context : observed?.origin == origin),
        let observed
      else {
        temporary = nil
        return nil
      }
      if temporary != nil, observed != snapshot.context { temporary = .ax(observed) }
      guard observed == selected else { return nil }
      if temporary != nil, snapshot.isAutoCorrection {
        guard mayBegin(), evidence.confirm(context() == selected) else { return nil }
      }
      guard length.stillMatches(characterCount()) else { return nil }
      guard let actual = read(snapshot.range, origin) else { return nil }
      guard
        evidence.confirm(matchesSourceText(actual, expected: snapshot.text)),
        evidence.confirmSelection(context(), expecting: selected)
      else {
        temporary = nil
        return nil
      }
      if temporary != nil {
        // A delayed selection callback may arrive while the editor is processing the write.
        snapshot.restoreSelection?.verifiedSource(selected)
        if !snapshot.isAutoCorrection {
          guard evidence.mayPrepare, mayBegin(), evidence.confirm(context() == selected)
          else { return nil }
        }
      }
      guard length.stillMatches(submissionCount()),
        temporary != nil || evidence.mayWrite(ifKeyboardStays: checkKeyboard()),
        evidence.mayWrite(ifKeyboardStays: keyboardStays()), isCurrent(),
        snapshot.layoutWrite?.canContinue != false, !Task.isCancelled
      else { return nil }
      if snapshot.isAutoCorrection { snapshot.restoreSelection?.step = .write(range) }
      return write(text)
    }
    guard let status else { return await abort() }
    switch status {
    case .success, .cannotComplete, .failure:
      // An AX timeout/generic failure cannot tell us whether the receiving editor applied it.
      break
    default:
      return await abort()
    }

    let layout = snapshot.layoutWrite
    layout?.submit(range, replacing: snapshot.range)
    let end = range.endCaret
    let wanted: NSRange = if case .bestEffort(let wanted) = caret { wanted } else { end }
    var placedCaret = false
    var restoringFrom: NSRange?
    func probeReadback() -> ReplacementReadback {
      guard let current = context(), current.origin == origin else { return .interrupted }
      layout?.observe(current)
      guard layout?.interrupted != true else { return .interrupted }
      let selection = current.selection
      let followsTyping = layout?.matchesSuffix(selection) { read($0, origin) } == true
      let selectionMayFollowWrite =
        selection == end || selection == range || selection == snapshot.range
      if caret == .endOfResult, !selectionMayFollowWrite, !followsTyping {
        return layout == nil ? .interrupted : .waiting
      }
      guard let actual = read(range, origin), matchesReplacementText(actual, expected: text)
      else { return .waiting }
      let verified = TextSnapshot(context: current, range: range, text: actual)
      // A retained suffix can pass text and caret readback even for equal-length replacements.
      if let expected = length.expected {
        let extra = followsTyping ? selection.location - NSMaxRange(range) : 0
        let (total, overflow) = expected.addingReportingOverflow(extra)
        guard !overflow, characterCount() == total else { return .waiting }
      } else if selection == snapshot.range, selection != range {
        // The old Selection can stay visible. A matching prefix of its unchanged text is
        // not a verified Replacement and does not authorize moving the caret.
        guard let old = read(snapshot.range, origin),
          !matchesSourceText(old, expected: snapshot.text)
        else { return .waiting }
        let leftover = snapshot.text.utf16.dropFirst(range.length)
        if !leftover.isEmpty, old.utf16.suffix(leftover.count).elementsEqual(leftover) {
          return .waiting
        }
      }
      guard let confirmed = context(), confirmed.origin == origin else { return .interrupted }
      layout?.observe(confirmed)
      guard layout?.interrupted != true else { return .interrupted }
      guard confirmed == current, !Task.isCancelled else { return .waiting }
      if selection == wanted || followsTyping { return .settled(verified) }
      if let restoringFrom {
        return selection == restoringFrom ? .restoringCaret(verified) : .settled(verified)
      }
      if !placedCaret, selectionMayFollowWrite, layout?.canContinue != false {
        placedCaret = true
        guard requestSelection(wanted) else { return .waiting }
        if caret == .endOfResult { return .collapsingSelection(current) }
        restoringFrom = selection
        return .restoringCaret(verified)
      }
      // Undo verifies the text, even if the field refuses or the caret has already moved.
      return caret == .endOfResult ? .waiting : .settled(verified)
    }
    return WriteResult(
      readback: await ReplacementReadback.poll(context: context) {
        withSelectedTextBudget(probeReadback)
      })
  }

  private static let signposter = OSSignposter(
    subsystem: "dev.earthknow.TypingAssistant", category: .pointsOfInterest)

  /// Command writes run under the command timeout and must not inherit the 80 ms background
  /// input budget or cooldown from indicator polls.
  private static func withSelectedTextBudget<T>(_ work: () -> T) -> T {
    let state = signposter.beginInterval("ax-selected-text")
    defer { signposter.endInterval("ax-selected-text", state) }
    return work()
  }

  public func select(
    _ range: NSRange, from expected: TextContext, maySelect: @MainActor () -> Bool,
    onMismatch: @MainActor (TextContext?) -> Void
  ) -> Bool {
    guard matchesContext(expected, onMismatch: onMismatch), let element, maySelect(),
      app?.processIdentifier == pid
    else { return false }
    if let change = lineChange, let wordStart = change.wordStart {
      if range == change.range { return element.select(from: wordStart, to: change.end) }
      if range == change.selection {
        return element.select(from: change.selected.start, to: change.selected.end)
      }
      return false
    }
    let isSet = setRange(range, element: element)
    // The index of a caret at the end of a line puts it in the next one, so the markers follow.
    if let lineChange, range == lineChange.selection {
      return element.select(from: lineChange.selected.start, to: lineChange.selected.end) || isSet
    }
    return isSet
  }

  private func forget() {
    stopObserving()
    element = nil
    role = nil
    domIdentity = nil
    capabilities = nil
    warmedFocus = nil
    pid = 0
    origin = UUID()
  }

  private func stopObserving() {
    if let observer {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
    observer = nil
    observesValueChanges = false
  }

  private func observe(_ target: AXUIElement) {
    guard observer == nil else { return }
    var observer: AXObserver?
    let callback: AXObserverCallback = { _, _, notification, pointer in
      guard let pointer else { return }
      MainActor.assumeIsolated {
        let owner = Unmanaged<AccessibilityText>.fromOpaque(pointer).takeUnretainedValue()
        switch notification as String {
        case kAXFocusedUIElementChangedNotification:
          owner.clearWarmedFocus()
          owner.capabilities = nil
          owner.onFocusChange()
        case kAXValueChangedNotification: owner.onValueChange()
        default: owner.onTextChange()
        }
      }
    }
    guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
    let pointer = Unmanaged.passUnretained(self).toOpaque()
    let notifications = [
      (AXUIElementCreateApplication(pid), kAXFocusedUIElementChangedNotification),
      (target, kAXSelectedTextChangedNotification),
    ]
    for (element, name) in notifications {
      _ = FocusedElement.query(element) {
        AXObserverAddNotification(observer, element, name as CFString, pointer)
      }
    }
    self.observer = observer
    observeValueChanges(on: target)
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
  }

  private func observeValueChanges(on target: AXUIElement) {
    guard !observesValueChanges, let observer else { return }
    let status = FocusedElement.query(target) {
      AXObserverAddNotification(
        observer, target, kAXValueChangedNotification as CFString,
        Unmanaged.passUnretained(self).toOpaque())
    }
    observesValueChanges = status == .success || status == .notificationAlreadyRegistered
  }

  private func settable(_ element: AXUIElement, _ name: String) -> Bool? {
    var result: DarwinBoolean = false
    let status = FocusedElement.query(element) {
      AXUIElementIsAttributeSettable(element, name as CFString, &result)
    }
    return switch status {
    case .success: result.boolValue
    case .attributeUnsupported, .notImplemented: false
    default: nil
    }
  }

  private func attributes(_ element: AXUIElement) -> [String]? {
    var names: CFArray?
    let status = FocusedElement.query(element) { AXUIElementCopyAttributeNames(element, &names) }
    return status == .success ? names as? [String] : nil
  }

  private func parameterizedAttributes(_ element: AXUIElement) -> [String]? {
    var names: CFArray?
    let status = FocusedElement.query(element) {
      AXUIElementCopyParameterizedAttributeNames(element, &names)
    }
    return switch status {
    case .success: names as? [String]
    case .attributeUnsupported, .parameterizedAttributeUnsupported, .notImplemented: []
    default: nil
    }
  }

  package static func selectedRange(of element: AXUIElement) -> NSRange? {
    element.attribute(kAXSelectedTextRangeAttribute).value.flatMap { range($0) }
  }

  nonisolated static func range(_ raw: CFTypeRef) -> NSRange? {
    // The other app chooses these numbers, and callers add text lengths to them.
    let offsets = 0...Int(Int32.max)
    guard let range = decodeValue(raw, as: .cfRange, into: CFRange()),
      offsets.contains(range.location), offsets.contains(range.length)
    else { return nil }
    return NSRange(location: range.location, length: range.length)
  }

  nonisolated static func decodeValue<T>(
    _ raw: CFTypeRef?, as type: AXValueType, into initial: T
  ) -> T? {
    guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    var value = initial
    guard
      withUnsafeMutablePointer(
        to: &value, { AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), type, $0) })
    else { return nil }
    let geometry: [CGFloat] =
      switch value {
      case let point as CGPoint: [point.x, point.y]
      case let size as CGSize: [size.width, size.height]
      case let rect as CGRect: [rect.minX, rect.minY, rect.width, rect.height]
      default: []
      }
    // AppKit refuses windows placed outside the 32-bit range. NaN fails the comparison too.
    return geometry.allSatisfy { abs($0) <= CGFloat(Int32.max / 2) } ? value : nil
  }

  private func setRange(_ range: NSRange, element: AXUIElement) -> Bool {
    guard let value = Self.rangeValue(range) else { return false }
    return element.setAttribute(kAXSelectedTextRangeAttribute, to: value) == .success
  }

  nonisolated static func rangeValue(_ range: NSRange) -> AXValue? {
    var value = CFRange(location: range.location, length: range.length)
    return AXValueCreate(.cfRange, &value)
  }
}

@MainActor extension AXUIElement {
  // Bounds and explicit range writes use the AX call without changing the query budget.
  nonisolated fileprivate func directParameterizedAttribute(_ name: String, _ parameter: CFTypeRef)
    -> (status: AXError, value: CFTypeRef?)
  {
    var value: CFTypeRef?
    let status = AXUIElementCopyParameterizedAttributeValue(
      self, name as CFString, parameter, &value)
    return (status, status == .success ? value : nil)
  }

  func setAttribute(_ name: String, to value: CFTypeRef) -> AXError {
    FocusedElement.query(self) { AXUIElementSetAttributeValue(self, name as CFString, value) }
  }
}
