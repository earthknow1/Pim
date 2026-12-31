import AppKit
import ApplicationServices
import Foundation
import Testing

@testable import TypingAssistantCore

@MainActor @Suite struct AccessibilityReplacementTests {
  @Test func rangeReplacementRechecksAnIdenticalFieldBeforeSubmitting() async throws {
    let first = TestField("wmp")
    let other = TestField("wmp")
    let source = TextSnapshot(
      context: try #require(first.context), range: NSRange(location: 0, length: 3), text: "wmp")
    #expect(first.matches(source))
    let result = await AccessibilityText.replaceRange(
      source, with: "ไทย", caret: .endOfResult, window: { nil }, matches: other.matches,
      write: { range, text in
        first.view.insertText(text, replacementRange: range)
        return (.success, true)
      }, readback: { _, _, _ in nil })
    #expect(first.view.string == "wmp")
    #expect(other.view.string == "wmp")
    guard case .notStarted = result else {
      Issue.record("A stale range reached the AX writer")
      return
    }
  }

  @Test(arguments: [AXError.cannotComplete, .failure, .success, .noValue])
  func rangeReplacementDoesNotRetryAfterLosingTheReply(_ status: AXError) async throws {
    let field = TestField("wmp")
    let source = TextSnapshot(
      context: try #require(field.context), range: NSRange(location: 0, length: 3), text: "wmp")
    var submissions = 0
    let direct = await AccessibilityText.replaceRange(
      source, with: "ไทย", caret: .endOfResult, window: { nil }, matches: field.matches,
      write: { _, _ in
        submissions += 1
        return (status, nil)
      }, readback: { _, _, _ in nil })
    let result = await AccessibilityText.replaceWithKeyboardFallback(
      direct, canFallback: { field.matches(source) },
      keyboardWrite: {
        submissions += 1
        return .unverified
      })
    #expect(submissions == 1)
    guard case .unverified = result else {
      Issue.record("A lost write reply must not permit another transport")
      return
    }
  }

  @Test(arguments: [AXError.success, .parameterizedAttributeUnsupported, .notImplemented])
  func rangeReplacementAllowsFallbackAfterExplicitRejection(_ status: AXError) async {
    let range = NSRange(location: 0, length: 3)
    let source = TextSnapshot(
      context: TextContext(origin: UUID(), selection: range), range: range, text: "wmp")
    let direct = await AccessibilityText.replaceRange(
      source, with: "ไทย", caret: .endOfResult, window: { nil }, matches: { _ in true },
      write: { _, _ in (status, status == .success ? false : nil) },
      readback: { _, _, _ in
        Issue.record("Rejected writes should switch transport without polling")
        return nil
      })
    guard case .notStarted = direct else {
      Issue.record("Expected a confirmed rejection to allow keyboard fallback")
      return
    }
  }

  @Test func rangeReadbackDoesNotAdoptAnotherOriginDuringCaretRestoration() async {
    let field = TestField("result")
    let origin = field.origin
    field.setSelection = { [unowned field] _ in field.origin = UUID() }
    let result = await field.replacementReadback(
      origin: origin, range: NSRange(location: 0, length: 6), text: "result",
      caret: .bestEffort(NSRange(location: 2, length: 0)))
    #expect(result == nil)
  }

  @Test func rangeReadbackDoesNotCollapseANewerSelection() async {
    let field = TestField("result result")
    let range = NSRange(location: 0, length: 6)
    let newer = NSRange(location: 7, length: 6)
    field.view.setSelectedRange(range)
    let result = await field.waitForReplacement(
      origin: field.origin, range: range, text: "result", caret: .endOfResult,
      read: {
        field.view.setSelectedRange(newer)
        return "result"
      }, confirm: { field.context == $0 })
    #expect(result == nil)
    #expect(field.collapses == 0)
    #expect(field.view.selectedRange() == newer)
  }

  @Test func rangeUndoReadbackDoesNotMoveANewerSelection() async throws {
    let field = TestField("wmp end")
    let range = NSRange(location: 0, length: 3)
    let wanted = NSRange(location: 3, length: 0)
    let newer = NSRange(location: 4, length: 3)
    field.view.setSelectedRange(wanted)
    let result = await field.waitForReplacement(
      origin: field.origin, range: range, text: "wmp", caret: .bestEffort(wanted),
      read: {
        field.view.setSelectedRange(newer)
        return "wmp"
      }, confirm: { field.context == $0 })
    #expect(result?.context.selection == newer)
    #expect(field.view.selectedRange() == newer)
    #expect(field.collapses == 0)
    field.insert("x")
    #expect(field.view.string == "wmp x")
  }

  @Test @MainActor func sourceChecksRequireExactUTF16Sequence() async throws {
    let field = TestField("\u{212B}")
    field.view.setSelectedRange(NSRange(location: 0, length: 1))
    let snapshot = TextSnapshot(
      context: try #require(field.context), range: NSRange(location: 0, length: 1),
      text: "\u{00C5}")
    #expect(!field.matches(snapshot))
    #expect(!field.holds(snapshot))

    let origin = UUID()
    let range = NSRange(location: 0, length: 1)
    let source = TextSnapshot(
      context: TextContext(origin: origin, selection: NSRange(location: 1, length: 0)),
      range: range, text: "\u{00C5}")
    var selection = source.context.selection
    var writes = 0
    let result = await AccessibilityText.replaceSelectedText(
      source, with: "ไทย", caret: .endOfResult,
      context: { TextContext(origin: origin, selection: selection) },
      read: { _, readOrigin in readOrigin == origin ? "\u{212B}" : nil },
      select: {
        selection = $0
        return true
      },
      characterCount: { nil },
      write: { _ in
        writes += 1
        selection = NSRange(location: 1, length: 0)
        return .success
      })
    #expect(writes == 0)
    #expect(selection == range)
    guard case .notStarted = result else {
      Issue.record("The AX selected-text writer accepted a different UTF-16 source")
      return
    }
  }

  @Test(arguments: ["ทดสอบพิมพ์สระ ", "อีก"], [AXError.success, .cannotComplete])
  func rangeReplacementPreservesThePrefixOfACombiningVowel(prefix: String, status: AXError) async {
    let source = "ืนกำ"
    let original = prefix + source
    let origin = UUID()
    let end = NSRange(location: original.utf16.count, length: 0)
    let context = TextContext(origin: origin, selection: end)
    let sourceRange = NSRange(location: prefix.utf16.count, length: source.utf16.count)
    var actual = original
    let result = await AccessibilityText.replaceRange(
      TextSnapshot(context: context, range: sourceRange, text: source),
      with: "node", caret: .endOfResult,
      window: {
        (
          TextSnapshot(
            context: context, range: NSRange(location: 0, length: end.location),
            text: original), false, nil
        )
      },
      matches: { (actual as NSString).substring(with: $0.range) == $0.text },
      write: { range, text in
        // T3 Code acknowledges a range that starts at the mark but leaves the mark in place.
        let location = range.location == sourceRange.location ? range.location + 1 : range.location
        let applied = NSRange(location: location, length: NSMaxRange(range) - location)
        actual = (actual as NSString).replacingCharacters(in: applied, with: text)
        return (status, status == .success ? true : nil)
      },
      readback: { range, expected, _ in
        let text = (actual as NSString).substring(with: range)
        guard text == expected, NSMaxRange(range) == actual.utf16.count else { return nil }
        return TextSnapshot(context: context, range: range, text: text)
      })
    #expect(actual == prefix + "node")
    guard case .written(let readback) = result else {
      Issue.record("The complete replacement must verify")
      return
    }
    #expect(readback.range == sourceRange)
    #expect(readback.text == "node")
  }

  @Test(arguments: [true, false], [true, false])
  func selectedTextRechecksPermissionAfterTheSourceRead(revoke: Bool, rangeWriter: Bool)
    async throws
  {
    let field = TestField("draft")
    let context = try #require(field.context)
    let source = TextSnapshot(context: context, range: context.selection, text: "")
    var active = true
    var writes = 0
    func read(_ range: NSRange, _ origin: UUID) -> String? {
      if range == source.range, revoke { active = false }
      return field.read(range, in: origin)
    }
    let result: WriteResult
    if rangeWriter {
      result = await AccessibilityText.replaceRange(
        source, with: "x", caret: .endOfResult, window: { nil },
        matches: {
          active && read($0.range, context.origin) == $0.text && field.context == $0.context
        }, maySubmit: { active },
        write: { range, text in
          writes += 1
          field.view.insertText(text, replacementRange: range)
          return (.success, true)
        },
        readback: { range, text, caret in
          await field.replacementReadback(
            origin: context.origin, range: range, text: text, caret: caret)
        })
    } else {
      result = await AccessibilityText.replaceSelectedText(
        source, with: "x", caret: .endOfResult, context: { field.context },
        read: read, select: { _ in false },
        characterCount: { field.characterCount(in: context.origin) },
        forDictation: true, mayBegin: { active },
        write: { text in
          writes += 1
          field.insert(text)
          return .success
        })
    }
    #expect(active == !revoke)
    #expect(writes == (revoke ? 0 : 1))
    #expect(field.view.string == (revoke ? "draft" : "draftx"))
    switch (revoke, result) {
    case (true, .notStarted), (false, .written): break
    default: Issue.record("Unexpected AX submission after the source read")
    }
  }

  @Test(arguments: [true, false])
  func selectedTextRefusesShiftedIdenticalSource(impossibleCount: Bool) async throws {
    let field = TestField("wmp")
    let context = try #require(field.context)
    let source = TextSnapshot(context: context, range: NSRange(location: 0, length: 3), text: "wmp")
    var writes = 0
    let direct = await AccessibilityText.replaceSelectedText(
      source, with: "ไทย", caret: .endOfResult, context: { field.context }, read: field.read,
      select: { range in
        field.view.string = "wmp wmp"
        field.view.setSelectedRange(range)
        return true
      }, characterCount: { impossibleCount ? 2 : field.characterCount(in: context.origin) },
      write: { text in
        writes += 1
        field.insert(text)
        return .success
      })
    _ = await AccessibilityText.replaceWithKeyboardFallback(
      direct, canFallback: { true },
      keyboardWrite: {
        Issue.record("A contradictory source must not enter keyboard fallback")
        return .unverified
      })
    #expect(writes == 0)
    #expect(field.view.string == (impossibleCount ? "wmp" : "wmp wmp"))
    #expect(field.view.selectedRange() == context.selection)
    field.insert("x")
    #expect(field.view.string == (impossibleCount ? "wmpx" : "wmpx wmp"))
  }

  @Test func selectedTextChecksSelectionAfterAIGate() async throws {
    let field = TestField("wmp wmp")
    field.view.setSelectedRange(NSRange(location: 4, length: 3))
    let commands = CommandController(field: field)
    let selection = try commands.selectedTextForAI().get()
    let newer = NSRange(location: 0, length: 3)
    func mayBegin() -> Bool {
      field.readCharacterCount = { [unowned field] in
        field.view.setSelectedRange(newer)
        return 7
      }
      return commands.stillSelects(selection)
    }
    let result = await AccessibilityText.replaceSelectedText(
      selection.snapshot, with: "ไทย", caret: .endOfResult, context: { field.context },
      read: field.read, select: { field.select($0, from: selection.snapshot.context) },
      characterCount: { field.characterCount(in: field.origin) }, mayBegin: mayBegin,
      write: { text in
        field.insert(text)
        return .success
      })
    #expect(field.view.string == "wmp wmp")
    #expect(field.view.selectedRange() == newer)
    guard case .notStarted = result else {
      Issue.record("The AX setter received a different selection")
      return
    }
  }

  @Test func selectedTextRejectsContradictoryCount() async {
    let field = SelectedTextField()
    field.countBeforeWrite = 8
    let result = await field.replace()
    #expect(field.selectionRequests.isEmpty)
    #expect(field.writes == 0)
    guard case .sourceChanged = result else {
      Issue.record("The selected range extends beyond the reported field length")
      return
    }
  }

  @Test func selectedTextRejectsEqualLengthPartialWrite() async {
    let field = SelectedTextField()
    field.result = "กขคงจ"
    field.countBeforeWrite = 10
    field.countAfterWrite = 12
    let result = await field.replace()
    #expect(field.writes == 1)
    #expect(field.selection == field.resultEnd)
    guard case .unverified = result else {
      Issue.record("The matching prefix and caret conceal two leftover source units")
      return
    }
  }

  @Test(arguments: [AXError.success, .cannotComplete])
  func selectedTextWaitsForAXReadbackAfterSubmission(writeStatus: AXError) async {
    let field = SelectedTextField()
    field.writeStatus = writeStatus
    field.readsBeforeResult = 1
    guard case .written(let written) = await field.replace() else {
      Issue.record("Submitted write must verify after stale readback, AX status \(writeStatus)")
      return
    }
    #expect(written.text == field.result)
    #expect(written.context.selection == field.resultEnd)
    #expect(field.writes == 1)
    #expect(field.selectionRequests == [field.range])
  }

  @Test(arguments: [true, false])
  func selectedTextRestoresTemporarySelectionWhenVerificationFails(delayedSelection: Bool) async {
    let field = SelectedTextField()
    if delayedSelection {
      field.delayedSelection = field.range
    } else {
      field.sourceReadFailures = 1
    }
    if case .notStarted = await field.replace() {
    } else {
      Issue.record("Text submission requires synchronous Selection and source verification")
    }
    #expect(field.writes == 0)
    #expect(field.selection == field.initialSelection)
    #expect(field.selectionRequests == [field.range, field.initialSelection])
  }

  @Test func selectedTextRechecksTheSourceEvenWhenAlreadySelected() async {
    let field = SelectedTextField()
    field.initialSelection = field.range
    field.selection = field.range
    field.sourceReadback = "other"
    if case .notStarted = await field.replace() {
    } else {
      Issue.record("A Selection whose text changed cannot receive the result")
    }
    #expect(field.writes == 0)
    #expect(field.selectionRequests.isEmpty)
  }

  @Test(arguments: [true, false])
  func selectedTextConfirmsCaretAfterCollapsingSelection(retainsSourceRange: Bool) async {
    let field = SelectedTextField()
    if retainsSourceRange {
      field.selectionAfterWrite = field.range
      field.sourceReadbackAfterWrite = "กขคfg"
    } else {
      field.selectionAfterWrite = field.resultRange
      field.delayedSelection = field.resultEnd
    }
    guard case .written(let written) = await field.replace() else {
      Issue.record("Matching text and the final caret are required")
      return
    }
    #expect(written.context.selection == field.resultEnd)
    #expect(field.selectionRequests == [field.range, field.resultEnd])
    #expect(field.writes == 1)
  }

  @Test func selectedTextDoesNotWriteOrRestoreAfterLosingSourceSelection() async {
    let field = SelectedTextField()
    let moved = NSRange(location: 0, length: 0)
    field.onSelectionRequest = { [weak field] in field?.selection = moved }
    if case .notStarted = await field.replace() {
    } else {
      Issue.record("An unrelated caret ends the operation before the text write")
    }
    #expect(field.writes == 0)
    #expect(field.selection == moved)
    #expect(field.selectionRequests == [field.range])
  }

  enum UnverifiedWrite: CaseIterable {
    case unchangedSource, retainedSuffix, wrongLength, changedOrigin, missingOutput
  }

  @Test(arguments: UnverifiedWrite.allCases)
  func selectedTextDoesNotMoveCaretOrRetryAfterUnverifiedWrite(_ failure: UnverifiedWrite) async {
    let field = SelectedTextField()
    switch failure {
    case .unchangedSource:
      field.result = "abc"
      field.selectionAfterWrite = field.range
      field.sourceReadbackAfterWrite = field.source
    case .retainedSuffix:
      field.selectionAfterWrite = field.range
      field.sourceReadbackAfterWrite = "กขคde"
    case .wrongLength:
      field.countBeforeWrite = 12
      field.countAfterWrite = 12
    case .changedOrigin:
      field.selectionAfterWrite = field.resultRange
      field.onResultRead = { [weak field] in field?.currentOrigin = UUID() }
    case .missingOutput:
      field.publishResult = false
      field.selectionAfterWrite = field.resultRange
    }
    if case .unverified = await field.replace() {
    } else {
      Issue.record("Expected unverified status for \(failure)")
    }
    #expect(field.selectionRequests == [field.range])
    #expect(field.writes == 1)
  }

  @Test func selectedTextRechecksOriginAfterAnUnavailableCharacterCount() async {
    let field = SelectedTextField()
    field.onCountRead = { [weak field] in field?.currentOrigin = UUID() }
    if case .notStarted = await field.replace() {
    } else {
      Issue.record("An unavailable metadata query must not hide the loss of this Text origin")
    }
    #expect(field.selectionRequests.isEmpty)
    #expect(field.writes == 0)
  }

  @Test func selectedTextWaitsForAnAvailableCharacterCountToCatchUp() async {
    let field = SelectedTextField()
    field.countBeforeWrite = 12
    field.countAfterWrite = 10
    field.staleCountReads = 1
    if case .written = await field.replace() {
    } else {
      Issue.record("The text, caret and character count all eventually verify")
    }
    #expect(field.selectionRequests == [field.range])
    #expect(field.writes == 1)
  }

  @Test func selectedTextDoesNotMoveCaretAfterCancellationDuringReadback() async {
    let field = SelectedTextField()
    field.selectionAfterWrite = field.resultRange
    field.onResultRead = { withUnsafeCurrentTask { $0?.cancel() } }
    let operation = Task { @MainActor in
      if case .unverified = await field.replace() { return true }
      return false
    }
    #expect(await operation.value)
    #expect(field.selectionRequests == [field.range])
    #expect(field.writes == 1)
  }

  @Test func selectedTextUndoDoesNotRestoreOverAnUnrelatedCaret() async {
    let field = SelectedTextField()
    let moved = NSRange(location: 2, length: 0)
    field.selectionAfterWrite = moved
    let result = await field.replace(caret: .bestEffort(field.initialSelection))
    guard case .written(let written) = result else {
      Issue.record("Best-effort Undo only requires verified text")
      return
    }
    #expect(written.context.selection == moved)
    #expect(field.selectionRequests == [field.range])
    #expect(field.writes == 1)
  }

  @Test func selectedTextKeepsEditorPublishedNonbreakingSpace() async {
    let origin = UUID()
    let text = "a b"
    let range = NSRange(location: 0, length: 3)
    let caret = NSRange(location: 3, length: 0)
    var selected = range
    var actual = "xyz"
    let result = await AccessibilityText.replaceSelectedText(
      TextSnapshot(
        context: TextContext(origin: origin, selection: range), range: range, text: actual),
      with: text, caret: .endOfResult,
      context: { TextContext(origin: origin, selection: selected) },
      read: { _, _ in actual },
      select: {
        selected = $0
        return true
      },
      characterCount: { nil },
      write: { _ in
        actual = "a\u{00A0}b"
        selected = caret
        return .success
      })
    guard case .written(let readback) = result else {
      Issue.record("Expected normalized replacement to verify")
      return
    }
    #expect(readback.context == TextContext(origin: origin, selection: caret))
    #expect(readback.range == range)
    #expect(readback.text == "a\u{00A0}b")
  }

  @Test func zeroLengthSourceProbeUsesCharacterCountAndRangeStatusesSeparately() {
    func readable(
      _ countStatus: AXError, _ count: Int?, _ supportsRange: Bool? = nil,
      _ zeroStatus: AXError = .failure, _ probeStatus: AXError? = nil, _ units: Int? = nil
    ) -> Bool {
      AccessibilityText.zeroSelectionReadable(
        characterCountStatus: countStatus, characterCount: count,
        supportsStringForRange: supportsRange
      ) { length in
        length == 0 ? (zeroStatus, nil) : (probeStatus ?? .failure, units)
      }
    }
    let absent: [AXError] = [.attributeUnsupported, .noValue]
    let broken: [AXError] = [.failure, .cannotComplete, .invalidUIElement]
    for status in broken + [.parameterizedAttributeUnsupported] {
      #expect(!readable(status, nil, true, .success))
    }
    #expect(!readable(.success, nil, true, .success))
    #expect(!readable(.success, -1, true, .success))
    #expect(readable(.success, 0, true))
    for status: AXError in [.success, .noValue, .illegalArgument] {
      #expect(readable(.success, 0, false, status))
    }
    let unreadableRanges = broken + [.attributeUnsupported, .parameterizedAttributeUnsupported]
    for status in unreadableRanges {
      #expect(!readable(.success, 0, nil, status))
      #expect(!readable(.success, 1, true, .success, status, 1))
    }
    for status in absent {
      #expect(readable(status, nil, nil, .success))
      for rangeStatus in unreadableRanges + [.noValue, .illegalArgument] {
        #expect(!readable(status, nil, true, rangeStatus))
      }
    }
    #expect(readable(.success, 5, false, .failure, .success, 1))
    #expect(!readable(.success, 5, true, .success, .success, 0))
    #expect(!readable(.success, 5, true, .success, .success, 2))
  }

  @Test func onlyDeadNodesInTheSameWindowMayKeepTheirOrigin() {
    func keeps(_ status: AXError, _ sameWindow: Bool, _ id: String?, _ role: String?) -> Bool {
      AccessibilityText.canKeepOriginAcrossNodeChange(
        previousStatus: status, previousDOMID: "editor", previousRole: kAXTextAreaRole,
        previousWindowMatches: sameWindow, targetDOMID: id, targetRole: role)
    }
    #expect(!keeps(.success, true, "editor", kAXTextAreaRole))
    #expect(!keeps(.success, false, "editor", kAXTextAreaRole))
    #expect(!keeps(.cannotComplete, true, "editor", kAXTextAreaRole))
    #expect(!keeps(.invalidUIElement, false, "editor", kAXTextAreaRole))
    #expect(!keeps(.invalidUIElement, true, "other", kAXTextAreaRole))
    #expect(!keeps(.invalidUIElement, true, "editor", kAXTextFieldRole))
    #expect(keeps(.invalidUIElement, true, "editor", kAXTextAreaRole))
  }

  @Test func focusLossPreservesOriginOnlyDuringSameAppTimeout() {
    let pid: pid_t = 999_988
    defer { FocusedElement.clearCache(for: pid) }
    FocusedElement.withInputBudget {
      let element = AXUIElementCreateApplication(pid)
      _ = FocusedElement.query(element) { .cannotComplete }
      #expect(AccessibilityText.shouldForgetFocus(sameUnprotectedApp: true))
      FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
        _ = FocusedElement.query(element) { .cannotComplete }
      }
      #expect(FocusedElement.timedOutInCurrentBudget)
      #expect(!AccessibilityText.shouldForgetFocus(sameUnprotectedApp: true))
      #expect(AccessibilityText.shouldForgetFocus(sameUnprotectedApp: false))
    }
  }

  @Test func commandContextForgetsFocusWithoutNotifyingSynchronously() throws {
    let field = AccessibilityText()
    let app = NSRunningApplication.current
    let selection = NSRange(location: 0, length: 0)
    let target = AccessibilityText.Field(
      element: AXUIElementCreateApplication(app.processIdentifier), app: app,
      role: kAXTextAreaRole, secure: false, enabled: true, selection: selection)
    let probe = AccessibilityText.Probe.editable(target, selection)
    var notifications = 0
    field.onFocusChange = { notifications += 1 }

    let original = try #require(FocusedElement.withInputBudget { field.context(after: probe) })
    #expect(field.context(after: .unsupported) == nil)
    #expect(notifications == 0)
    let refreshed = try #require(FocusedElement.withInputBudget { field.context(after: probe) })
    #expect(refreshed.origin != original.origin)
  }

  /// A finished dictation finds its text again by the origin of its field. A command looks at other
  /// fields meanwhile, so voice has a field of its own.
  @Test func aLookOfTheCommandsElsewhereKeepsTheFieldOfADictation() throws {
    let commands = AccessibilityText()
    let dictation = AccessibilityText(forDictation: true)
    func look(_ field: AccessibilityText, _ id: pid_t) throws -> UUID {
      try #require(FocusedElement.withInputBudget { field.context(after: focus(id)) }).origin
    }
    let command = try look(commands, 811_021)
    let spoken = try look(dictation, 811_021)
    _ = try look(commands, 811_022)
    #expect(commands.context(after: .unsupported) == nil)
    #expect(try look(commands, 811_021) != command)
    #expect(try look(dictation, 811_021) == spoken)
  }

  @Test func validSelectionReplyUsesTheConfirmedOriginAfterAWebNodeChange() throws {
    let field = AccessibilityText()
    let old = AXUIElementCreateApplication(999_961)
    let active = focus(999_962, at: NSRange(location: 3, length: 3))
    let original = try #require(FocusedElement.withInputBudget { field.context(after: active) })
    let evidence = ReplacementEvidence()
    let reply = field.firstSelectionContext(
      after: active, in: old, origin: original.origin, evidence: evidence)
    #expect(reply == original && evidence.mayPrepare)
  }

  @Test(arguments: [false, true])
  func missingRangeOnTheFirstAXReadAllowsOnlyCaretCleanup(roleChanges: Bool) async throws {
    let field = AccessibilityText()
    let id: pid_t = 999_963
    let element = AXUIElementCreateApplication(id)
    let range = NSRange(location: 3, length: 3)
    var selection = range.endCaret
    var sameRole = true
    var changedOnce = false
    func current() -> TextContext? {
      sameRole = !(roleChanges && !changedOnce && selection == range)
      if !sameRole {
        changedOnce = true
        let changed = AccessibilityText.Field(
          element: element, app: .current, role: kAXTextFieldRole, secure: false, enabled: true,
          selection: selection)
        return field.context(after: field.probe(changed))
      }
      return FocusedElement.withInputBudget { field.context(after: focus(id, at: selection)) }
    }
    let original = try #require(current())
    var error = AXError.noValue
    let missing = try #require(AXValueCreate(.axError, &error))
    let reply = try #require(
      AccessibilityText.field(
        element, app: .current,
        values: [kAXTextAreaRole as NSString, NSNull(), NSNumber(value: true), missing]))
    let evidence = ReplacementEvidence()
    var requests: [NSRange] = []
    var reads = 0
    let result = await AccessibilityText.replaceSelectedText(
      TextSnapshot(context: original, range: range, text: "wmp"), with: "ไทย", caret: .endOfResult,
      evidence: evidence, context: current,
      firstSelectionRead: {
        field.firstSelectionContext(
          after: field.probe(reply), in: element, origin: original.origin, evidence: evidence)
      },
      sameSelectionTarget: { sameRole },
      read: { requested, origin in
        reads += 1
        return requested == range && origin == original.origin ? "wmp" : nil
      },
      select: {
        requests.append($0)
        selection = $0
        return true
      }, characterCount: { 6 },
      write: { _ in
        Issue.record("A missed Selection reply must stop text submission")
        return .failure
      })
    guard case .notStarted = result else {
      Issue.record("The write must stop before submission")
      return
    }
    #expect(!evidence.mayPrepare)
    if roleChanges {
      #expect(changedOnce && reads == 0 && requests == [range])
      return
    }
    #expect(requests == [range, original.selection])
    #expect(current() == original)

    #expect(field.context(after: field.probe(reply)) == nil)
    let refreshed = try #require(current())
    #expect(refreshed.origin != original.origin)
  }

  @Test func missingSelectionDoesNotPreserveAnUnverifiedField() throws {
    let id: pid_t = 999_964
    let element = AXUIElementCreateApplication(id)
    let other = AXUIElementCreateApplication(id + 1)
    let field = AccessibilityText()
    func current() -> TextContext? {
      FocusedElement.withInputBudget { field.context(after: focus(id)) }
    }
    func reply(
      _ target: AXUIElement, role: String = kAXTextAreaRole, subrole: AnyObject = NSNull(),
      enabled: AnyObject = NSNumber(value: true), selection: AnyObject = NSNull()
    ) -> AccessibilityText.Probe {
      guard
        let decoded = AccessibilityText.field(
          target, app: .current, values: [role as NSString, subrole, enabled, selection])
      else { return .none }
      return field.probe(decoded)
    }
    for (probe, stale) in [
      (reply(other), false), (reply(element, role: kAXTextFieldRole), false),
      (reply(element, subrole: kAXSecureTextFieldSubrole as NSString), false),
      (reply(element, enabled: NSNumber(value: false)), false),
      (reply(element, enabled: NSNull()), false),
      (reply(element, selection: "malformed" as NSString), false),
      (.none, false), (reply(element), true),
    ] {
      let original = try #require(current())
      let evidence = ReplacementEvidence()
      let expected = stale ? UUID() : original.origin
      #expect(
        field.firstSelectionContext(
          after: probe, in: element, origin: expected, evidence: evidence) == nil)
      #expect(!evidence.mayPrepare)
      let refreshed = try #require(current())
      #expect(refreshed.origin != original.origin)
    }
  }

  /// A field of this process, told apart by its element alone.
  private func focus(
    _ element: pid_t, at selection: NSRange = NSRange(location: 6, length: 0)
  ) -> AccessibilityText.Probe {
    let field = AccessibilityText.Field(
      element: AXUIElementCreateApplication(element), app: .current, role: kAXTextAreaRole,
      secure: false, enabled: true, selection: selection)
    return .editable(field, selection)
  }

  /// Focus a field the way a command does, then end one write there.
  private func write(
    _ result: WriteResult, to element: pid_t, in field: AccessibilityText,
    during: () -> Void = {}
  ) async throws {
    let context = try #require(
      FocusedElement.withInputBudget { field.context(after: focus(element)) })
    _ = await field.noting(AXUIElementCreateApplication(element), in: context.origin) {
      during()
      return result
    }
  }

  @Test func fieldIndicatorPromisesNoFixAndFindsNoTextAtTheStart() {
    let field = AccessibilityText()
    #expect(field.support(after: .none) == .none)
    #expect(field.support(after: .behindPanel) == .none)
    #expect(field.support(after: .secure) == .secure)
    #expect(field.support(after: .unsupported) == .unsupported)
    // An empty field, the start of a text and an editor that hides its text all look like this.
    #expect(field.support(after: focus(811_005, at: NSRange())) == .nothingBefore)
    #expect(field.support(after: focus(811_005)) == .editable)
    let selected = NSRange(location: 0, length: 6)
    #expect(field.support(after: focus(811_005, at: selected)) == .editable)
  }

  @Test func onlyTheFieldThatGotAnUnconfirmedWriteIsMarkedUntilOneIsConfirmed() async throws {
    let field = AccessibilityText()
    let written = TextSnapshot(
      context: TextContext(origin: UUID(), selection: NSRange()), range: NSRange(), text: "")
    // The person moves on while Pim still looks for the result.
    try await write(.unverified, to: 811_005, in: field) {
      _ = FocusedElement.withInputBudget { field.context(after: self.focus(811_006)) }
    }
    #expect(field.support(after: focus(811_005)) == .unconfirmed)
    #expect(field.support(after: focus(811_006)) == .editable)
    // Nothing is left to check in an empty field, and a password field stays closed.
    #expect(field.support(after: focus(811_005, at: NSRange())) == .nothingBefore)
    #expect(field.support(after: .secure) == .secure)

    // A terminal never confirms a write. That must not wipe the mark of another app.
    try await write(.unverified, to: 811_007, in: field)
    #expect(field.support(after: focus(811_005)) == .unconfirmed)
    #expect(field.support(after: focus(811_007)) == .unconfirmed)

    // Where nothing was sent, the last write is still the unconfirmed one.
    for refused in [WriteResult.notStarted, .sourceChanged, .refused(.lineBelow)] {
      try await write(refused, to: 811_005, in: field)
      try await write(refused, to: 811_006, in: field)
      #expect(field.support(after: focus(811_005)) == .unconfirmed)
      #expect(field.support(after: focus(811_006)) == .editable)
    }
    try await write(.written(written), to: 811_005, in: field)
    #expect(field.support(after: focus(811_005)) == .editable)
    #expect(field.support(after: focus(811_007)) == .unconfirmed)
  }

  @Test func aPasteIsUnconfirmedOnlyInTheFieldOfItsCommand() throws {
    let field = AccessibilityText()
    let first = try #require(
      FocusedElement.withInputBudget { field.context(after: focus(811_005)) })
    field.noteUnconfirmedWrite(in: UUID())
    #expect(field.support(after: focus(811_005)) == .editable)
    field.noteUnconfirmedWrite(in: first.origin)
    #expect(field.support(after: focus(811_005)) == .unconfirmed)
    _ = FocusedElement.withInputBudget { field.context(after: focus(811_006)) }
    field.noteUnconfirmedWrite(in: first.origin)
    #expect(field.support(after: focus(811_006)) == .editable)
  }

  @Test func rangeReadbackRejectsFocusMovingToAnotherFieldDuringRead() async {
    let field = TestField("result")
    let range = NSRange(location: 0, length: 6)
    let origin = field.origin
    let result = await field.waitForReplacement(
      origin: origin, range: range, text: "result", caret: .endOfResult,
      read: {
        field.origin = UUID()
        return "result"
      }, confirm: { field.context == $0 })
    #expect(result == nil)
  }

  @Test func zeroLengthMarkerRangeKeepsTheCaretAsParagraphStart() {
    #expect(AXParagraph.offset(caret: 20, paragraphLength: 0) == 20)
    #expect(AXParagraph.offset(caret: 20, paragraphLength: 14) == 6)
    #expect(AXParagraph.offset(caret: 20, paragraphLength: 21) == nil)
  }

  @Test func acceptsWebAreaAndGroupOnlyWhenSelectionRangeIsPresent() {
    #expect(AccessibilityText.acceptsFieldRole(kAXTextFieldRole, hasSelectionRange: false))
    #expect(AccessibilityText.acceptsFieldRole(kAXTextAreaRole, hasSelectionRange: false))
    #expect(AccessibilityText.acceptsFieldRole(kAXComboBoxRole, hasSelectionRange: false))
    #expect(AccessibilityText.acceptsFieldRole("AXWebArea", hasSelectionRange: true))
    #expect(AccessibilityText.acceptsFieldRole(kAXGroupRole, hasSelectionRange: true))
    #expect(!AccessibilityText.acceptsFieldRole("AXWebArea", hasSelectionRange: false))
    #expect(!AccessibilityText.acceptsFieldRole(kAXGroupRole, hasSelectionRange: false))
    #expect(!AccessibilityText.acceptsFieldRole(kAXButtonRole, hasSelectionRange: true))
  }

  @Test func backgroundCooldownDoesNotBlockUserSelectedTextReplacement() async {
    let element = AXUIElementCreateApplication(getppid())
    FocusedElement.withInputBudget {
      _ = FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
        FocusedElement.query(element) { .cannotComplete }
      }
    }
    #expect(FocusedElement.isCoolingDown(pid: getppid()))

    let field = SelectedTextField()
    var axQueriesRun = 0
    let result = await AccessibilityText.replaceSelectedText(
      TextSnapshot(
        context: TextContext(origin: field.origin, selection: field.initialSelection),
        range: field.range, text: field.source),
      with: field.result, caret: .endOfResult,
      context: { TextContext(origin: field.origin, selection: field.selection) },
      read: { range, origin in
        guard origin == field.origin else { return nil }
        return field.writes == 0 ? field.source : (range == field.resultRange ? field.result : nil)
      },
      select: {
        field.selection = $0
        return true
      },
      characterCount: { nil },
      write: { _ in
        FocusedElement.query(element) {
          axQueriesRun += 1
          field.writes += 1
          field.selection = field.resultEnd
          return .success
        }
      })
    guard case .written = result else {
      Issue.record("Background 80 ms cooldown must never abort a user-initiated write")
      return
    }
    #expect(axQueriesRun == 1)
  }

  @Test func keyboardFallbackRunsOnlyAfterNotStartedAndNeverAfterUnverified() async {
    var keyboardCalls = 0
    let fellBack = await AccessibilityText.replaceWithKeyboardFallback(
      .notStarted, canFallback: { true },
      keyboardWrite: {
        keyboardCalls += 1
        return .unverified
      })
    if case .unverified = fellBack {
    } else {
      Issue.record("Expected keyboard fallback to execute")
    }
    #expect(keyboardCalls == 1)

    let unverified = await AccessibilityText.replaceWithKeyboardFallback(
      .unverified, canFallback: { true },
      keyboardWrite: {
        keyboardCalls += 1
        return .unverified
      })
    if case .unverified = unverified {
    } else {
      Issue.record("Expected direct unverified result")
    }
    #expect(keyboardCalls == 1)
  }
}

@MainActor private final class SelectedTextField {
  let origin = UUID()
  let range = NSRange(location: 5, length: 5)
  let source = "abcde"
  var result = "กขค"
  var initialSelection = NSRange(location: 10, length: 0)
  lazy var currentOrigin = origin
  var selection = NSRange(location: 10, length: 0)
  var delayedSelection: NSRange?
  var sourceReadback = "abcde"
  var sourceReadFailures = 0
  var sourceReadbackAfterWrite: String?
  var countBeforeWrite: Int?
  var countAfterWrite: Int?
  var staleCountReads = 0
  var publishResult = true
  var readsBeforeResult = 0
  var writeStatus = AXError.success
  var selectionAfterWrite: NSRange?
  var onSelectionRequest: () -> Void = {}
  var onResultRead: () -> Void = {}
  var onCountRead: () -> Void = {}
  fileprivate var writes = 0
  private(set) var selectionRequests: [NSRange] = []
  private var pendingSelection: NSRange?

  var resultRange: NSRange {
    NSRange(location: range.location, length: result.utf16.count)
  }

  var resultEnd: NSRange { NSRange(location: NSMaxRange(resultRange), length: 0) }

  func replace(caret: CaretTarget = .endOfResult) async -> WriteResult {
    await AccessibilityText.replaceSelectedText(
      TextSnapshot(
        context: TextContext(origin: origin, selection: initialSelection), range: range,
        text: source
      ), with: result, caret: caret,
      context: {
        let current = TextContext(origin: self.currentOrigin, selection: self.selection)
        if let pending = self.pendingSelection {
          self.pendingSelection = nil
          self.selection = pending
        }
        return current
      },
      read: { range, origin in
        guard origin == self.currentOrigin else { return nil }
        if self.writes == 0 {
          if self.sourceReadFailures > 0 {
            self.sourceReadFailures -= 1
            return nil
          }
          return self.sourceReadback
        }
        if range == self.range, range != self.resultRange { return self.sourceReadbackAfterWrite }
        if self.readsBeforeResult > 0 {
          self.readsBeforeResult -= 1
          return nil
        }
        self.onResultRead()
        return self.publishResult && range == self.resultRange ? self.result : nil
      },
      select: {
        self.selectionRequests.append($0)
        if self.delayedSelection == $0 {
          self.pendingSelection = $0
        } else {
          self.selection = $0
        }
        self.onSelectionRequest()
        return true
      },
      characterCount: {
        self.onCountRead()
        if self.writes == 0 { return self.countBeforeWrite }
        if self.staleCountReads > 0 {
          self.staleCountReads -= 1
          return self.countBeforeWrite
        }
        return self.countAfterWrite
      },
      write: { _ in
        self.writes += 1
        self.selection = self.selectionAfterWrite ?? self.resultEnd
        return self.writeStatus
      })
  }
}

private enum SelectedTextAbort: CaseIterable {
  case pending, cancelled, rejected, invalidated, changedLength
}

@Test(arguments: SelectedTextAbort.allCases) @MainActor
private func selectedTextSettlesSelectionBeforeReturningToFallback(_ reason: SelectedTextAbort)
  async throws
{
  let field = TestField("prefix wmp")
  let original = try #require(field.context)
  let source = TextSnapshot(context: original, range: NSRange(location: 7, length: 3), text: "wmp")
  var requests: [NSRange] = []
  var publications: [Task<Void, Never>] = []
  var writes = 0
  let writer = Task { @MainActor in
    let direct = await AccessibilityText.replaceSelectedText(
      source, with: "ไทย", caret: .endOfResult, context: { field.context }, read: field.read,
      select: { range in
        requests.append(range)
        if range == source.range && reason != .pending {
          field.view.setSelectedRange(range)
          if reason == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
        } else {
          publications.append(
            Task { @MainActor in
              try? await Task.sleep(for: .milliseconds(20))
              field.view.setSelectedRange(range)
            })
        }
        return true
      }, characterCount: { field.characterCount(in: original.origin) },
      mayBegin: {
        if reason == .changedLength {
          field.view.string = "prefix wmp!"
          field.view.setSelectedRange(source.range)
        }
        return reason == .rejected || reason == .pending
      },
      write: { _ in
        writes += 1
        return .attributeUnsupported
      })
    if case .notStarted = direct { return true }
    return false
  }
  #expect(await writer.value)
  let expected = reason == .changedLength ? source.range : original.selection
  #expect(field.view.selectedRange() == expected)
  for publication in publications { await publication.value }
  #expect(field.view.selectedRange() == expected)
  #expect(
    requests == (reason == .changedLength ? [source.range] : [source.range, original.selection]))
  #expect(writes == (reason == .rejected ? 1 : 0))
}

private enum ClusterWindow: CaseIterable {
  case changedCaret, changedText, unavailable, stable
}

@Test(arguments: ClusterWindow.allCases) @MainActor
private func rangeRefusalKeepsContradictionsFromTheClusterWindow(_ change: ClusterWindow) async {
  let origin = UUID()
  let caret = TextContext(origin: origin, selection: NSRange(location: 2, length: 0))
  let source = TextSnapshot(context: caret, range: NSRange(location: 1, length: 1), text: "ั")
  var attempts = 0
  let direct = await AccessibilityText.replaceRange(
    source, with: "y", caret: .endOfResult,
    window: {
      if change == .unavailable { return nil }
      let value = change == .changedCaret ? "กัx" : (change == .changedText ? "กิ" : "กั")
      let range = NSRange(location: 0, length: value.utf16.count)
      let context = TextContext(origin: origin, selection: range.endCaret)
      return (TextSnapshot(context: context, range: range, text: value), false, nil)
    }, matches: { _ in true },
    write: { _, _ in
      attempts += 1
      return (.success, false)
    }, readback: { _, _, _ in nil })
  var fallback = false
  _ = await AccessibilityText.replaceWithKeyboardFallback(
    direct, canFallback: { true },
    keyboardWrite: {
      fallback = true
      return .notStarted
    })
  #expect(attempts == (change == .stable ? 1 : 0))
  #expect(fallback == (change == .stable || change == .unavailable))
}

private enum CaretCancellation: CaseIterable {
  case none, inSetter, whileWaiting
}

@Test(arguments: CaretCancellation.allCases) @MainActor
private func undoWaitsForAcceptedKeyboardCaretRestoration(_ cancel: CaretCancellation) async throws
{
  let field = TestField("ก่อน wmp")
  field.useKeyboardTransport()
  let commands = CommandController(field: field)
  try #require(await commands.perform(.layout, settings: .init()) == .replaced)
  commands.typed(" ab", layout: .english)
  field.insert(" ab")
  let entry = try #require(field.context)
  var placements = 0
  let undo = Task { @MainActor in await commands.undo() }
  var pending: Task<Void, Never>?
  field.setSelection = { [unowned field] range in
    if range != entry.selection {
      field.view.setSelectedRange(range)
      return
    }
    placements += 1
    if cancel == .inSetter { undo.cancel() }
    pending = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(5))
      if cancel == .whileWaiting { undo.cancel() }
      try? await Task.sleep(for: .milliseconds(45))
      field.view.setSelectedRange(range)
    }
  }
  #expect(await undo.value == (cancel == .none ? .undone : .stale))
  #expect(field.view.selectedRange() == entry.selection)
  field.insert("x")
  await pending?.value
  #expect(placements == 1)
  #expect(field.view.string == "ก่อน wmp abx")
  #expect(field.view.selectedRange() == NSRange(location: 12, length: 0))
}

@Test(arguments: CaretCancellation.allCases) @MainActor
private func selectedTextWaitsForAcceptedCaretRestoration(_ cancel: CaretCancellation) async {
  let field = SelectedTextField()
  let writer = Task { @MainActor in
    let result = await field.replace(caret: .bestEffort(field.initialSelection))
    switch result {
    case .written(let verified):
      #expect(cancel == .none)
      #expect(verified.context.selection == field.initialSelection)
    case .unverified: #expect(cancel != .none)
    default: Issue.record("The AX write was already submitted")
    }
  }
  var pending: Task<Void, Never>?
  field.onSelectionRequest = { [unowned field] in
    guard field.writes == 1 else { return }
    field.selection = field.resultEnd
    if cancel == .inSetter { writer.cancel() }
    pending = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(5))
      if cancel == .whileWaiting { writer.cancel() }
      try? await Task.sleep(for: .milliseconds(45))
      field.selection = field.initialSelection
    }
  }
  await writer.value
  #expect(field.selection == field.initialSelection)
  await pending?.value
  #expect(field.selectionRequests == [field.range, field.initialSelection])
  #expect(field.writes == 1)
}

private enum SourceEdit: CaseIterable {
  case duringRead, duringConfirmation, newerSelection, changedOrigin, changedSource, unchanged
}

@Test(arguments: SourceEdit.allCases, [true, false]) @MainActor
private func axRechecksLengthAfterTheSourceRead(_ edit: SourceEdit, rangeWriter: Bool)
  async throws
{
  let field = TestField("wmp")
  let initial = try #require(field.context)
  let word = NSRange(location: 0, length: 3)
  let source = TextSnapshot(context: initial, range: word, text: "wmp")
  let newer = NSRange(location: 4, length: 3)
  var writes = 0
  var changed = false
  func change() {
    changed = true
    let selection = field.view.selectedRange()
    field.view.string = "wmp wmp"
    field.view.setSelectedRange(selection)
  }
  func read(_ range: NSRange, _ origin: UUID) -> String? {
    if !changed, writes == 0 {
      if edit == .duringConfirmation {
        field.onContextRead = { [unowned field] in
          field.onContextRead = {}
          change()
        }
      } else if edit != .unchanged {
        change()
      }
    }
    return field.read(range, in: origin)
  }
  func count() -> Int? {
    if changed && writes == 0 {
      switch edit {
      case .newerSelection: field.view.setSelectedRange(newer)
      case .changedOrigin: field.origin = UUID()
      case .changedSource:
        field.view.string = "abc wmp"
        field.view.setSelectedRange(word)
      default: break
      }
    }
    return field.characterCount(in: initial.origin)
  }
  let direct: WriteResult
  if rangeWriter {
    var length = try #require(ReplacementLength(count(), replacing: source, with: "ไทย"))
    direct = await AccessibilityText.replaceRange(
      source, with: "ไทย", caret: .endOfResult, window: { nil },
      matches: {
        read($0.range, initial.origin) == $0.text && field.context == $0.context
      },
      matchesCount: { length.stillMatches(count()) },
      write: { range, text in
        writes += 1
        field.view.insertText(text, replacementRange: range)
        return (.success, true)
      },
      readback: { range, text, caret in
        await field.replacementReadback(
          origin: initial.origin, range: range, text: text, caret: caret,
          expectedCharacterCount: length.expected)
      })
  } else {
    direct = await AccessibilityText.replaceSelectedText(
      source, with: "ไทย", caret: .endOfResult, context: { field.context }, read: read,
      select: {
        field.view.setSelectedRange($0)
        return true
      }, characterCount: count,
      write: { text in
        writes += 1
        field.insert(text)
        return .success
      })
  }
  _ = await AccessibilityText.replaceWithKeyboardFallback(
    direct, canFallback: { true },
    keyboardWrite: {
      Issue.record("Drift must not enter keyboard fallback")
      return .unverified
    })
  #expect(changed == (edit != .unchanged))
  #expect(writes == (edit == .unchanged ? 1 : 0))
  switch (edit, direct) {
  case (.unchanged, .written): #expect(field.view.string == "ไทย")
  case (_, .sourceChanged): #expect(edit != .unchanged)
  default: Issue.record("Unexpected write result for \(edit)")
  }
  switch edit {
  case .newerSelection: #expect(field.view.selectedRange() == newer)
  case .changedOrigin:
    #expect(field.origin != initial.origin)
    #expect(field.view.selectedRange() == (rangeWriter ? initial.selection : word))
  case .changedSource:
    #expect(field.view.string == "abc wmp")
    #expect(field.view.selectedRange() == word)
  case .duringRead, .duringConfirmation, .unchanged:
    #expect(field.view.selectedRange() == initial.selection)
    field.insert("x")
    #expect(field.view.string == (edit == .unchanged ? "ไทยx" : "wmpx wmp"))
  }
}

/// Spotlight can open while the last count is read. The saved field would still take the write.
/// It can also be gone again before Pim puts the caret back.
@Test(arguments: [true, false], [true, false]) @MainActor
func aPanelDuringTheLastReadStopsTheWrite(rangeWriter: Bool, closes: Bool) async throws {
  let field = TestField("I said l;ylfu")
  let initial = try #require(field.context)
  let source = TextSnapshot(
    context: initial, range: NSRange(location: 7, length: 6), text: "l;ylfu")
  let replacement = "สวัสดี"
  let evidence = ReplacementEvidence()
  let count = field.view.string.utf16.count
  var away = false
  var counted = false
  var writes = 0
  func confirmedCount() -> Int {
    away = true
    counted = true
    return count
  }
  func keyboardStays() -> Bool {
    defer { if closes { away = false } }
    return !away
  }
  let direct: WriteResult
  if rangeWriter {
    var length = try #require(evidence.measure(count, replacing: source, with: replacement))
    direct = await AccessibilityText.replaceRange(
      source, with: replacement, caret: .endOfResult, window: { nil }, matches: field.matches,
      matchesCount: { length.stillMatches(confirmedCount()) },
      maySubmit: { evidence.mayWrite(ifKeyboardStays: keyboardStays()) },
      write: { _, _ in
        writes += 1
        return (.success, true)
      }, readback: { _, _, _ in nil })
  } else {
    direct = await AccessibilityText.replaceSelectedText(
      source, with: replacement, caret: .endOfResult, evidence: evidence,
      context: { field.context }, read: { field.read($0, in: $1) },
      select: {
        field.view.setSelectedRange($0)
        return true
      }, characterCount: { count },
      confirmedCount: { _ in confirmedCount() }, keyboardStays: keyboardStays,
      write: { _ in
        writes += 1
        return .success
      })
  }
  #expect(counted && writes == 0)
  #expect(field.view.string == "I said l;ylfu")
  #expect(field.view.selectedRange() == initial.selection)
  #expect(away == !closes)
  guard case .notStarted = direct else {
    Issue.record("Expected .notStarted after the panel took the keyboard")
    return
  }
  _ = await AccessibilityText.replaceWithKeyboardFallback(
    direct, canFallback: { evidence.mayPrepare && field.matches(source) },
    keyboardWrite: {
      Issue.record("A panel interruption must rule out keyboard fallback")
      return .unverified
    })
  #expect(!evidence.mayWrite(ifKeyboardStays: !away))
}

/// The panel can close right after it hid the field. The next answer is healthy again.
@Test @MainActor func aFieldBehindAPanelIsNotForgotten() {
  #expect(!AccessibilityText.shouldForgetFocus(sameUnprotectedApp: true, behindPanel: true))
  #expect(AccessibilityText.shouldForgetFocus(sameUnprotectedApp: false, behindPanel: true))
  #expect(AccessibilityText.shouldForgetFocus(sameUnprotectedApp: true, behindPanel: false))
  #expect(!AccessibilityText.shouldForgetFocus(sameUnprotectedApp: true, isSilent: true))
  #expect(AccessibilityText.shouldForgetFocus(sameUnprotectedApp: false, isSilent: true))
}

/// macOS can be slow to name the focused app. A letter typed meanwhile would replace the source.
@Test @MainActor func aLetterDuringTheLastFocusQuestionStopsTheWrite() async throws {
  let field = TestField("I said l;ylfu")
  let initial = try #require(field.context)
  var source = TextSnapshot(
    context: initial, range: NSRange(location: 7, length: 6), text: "l;ylfu")
  var waiting = 0
  source.layoutWrite = LayoutWrite(
    origin: initial.origin, resultEnd: 13, pendingUnits: { waiting })
  var counted = false
  var writes = 0
  let result = await AccessibilityText.replaceSelectedText(
    source, with: "สวัสดี", caret: .endOfResult, context: { field.context },
    read: { field.read($0, in: $1) },
    select: {
      field.view.setSelectedRange($0)
      return true
    }, characterCount: { 13 },
    confirmedCount: { _ in
      counted = true
      return 13
    },
    keyboardStays: {
      // Only the last question. An earlier letter is caught by the checks in between.
      if counted { waiting = 1 }
      return true
    },
    write: { _ in
      writes += 1
      return .success
    })
  #expect(counted && writes == 0)
  #expect(field.view.selectedRange() == initial.selection)
  guard case .notStarted = result else {
    Issue.record("A stopped write must not look like a sent one")
    return
  }
}

private enum RetainedResult: CaseIterable {
  case selectedText, longerSource, range, keyboard
}

private enum ResultCollapse: CaseIterable {
  case none, inSetter, whileWaiting, refused, ignored
}

@Test(arguments: RetainedResult.allCases, ResultCollapse.allCases) @MainActor
private func replacementWaitsForAnAcceptedResultCollapse(
  _ transport: RetainedResult, _ outcome: ResultCollapse
) async throws {
  let field = TestField("wmp end")
  let word = NSRange(location: 0, length: 3)
  field.view.setSelectedRange(word)
  let initial = try #require(field.context)
  let source = TextSnapshot(context: initial, range: word, text: "wmp")
  let text = transport == .longerSource ? "ok" : "ไทย"
  let end = NSRange(location: text.utf16.count, length: 0)
  var writes = 0
  var requests: [NSRange] = []
  var pending: Task<Void, Never>?
  func write() {
    writes += 1
    field.insert(text)
    field.view.setSelectedRange(word)
  }
  let writer = Task { @MainActor in
    let result: WriteResult
    switch transport {
    case .selectedText, .longerSource:
      result = await AccessibilityText.replaceSelectedText(
        source, with: text, caret: .endOfResult, context: { field.context }, read: field.read,
        select: { field.select($0, from: initial) },
        characterCount: { field.characterCount(in: initial.origin) },
        write: { _ in
          write()
          return .success
        })
    case .range:
      result = await AccessibilityText.replaceRange(
        source, with: text, caret: .endOfResult, window: { nil }, matches: field.matches,
        write: { _, _ in
          write()
          return (.success, true)
        },
        readback: { range, text, caret in
          await field.replacementReadback(
            origin: initial.origin, range: range, text: text, caret: caret)
        })
    case .keyboard:
      result = await KeyboardReplacement.replace(
        source, with: text, field: field, modifiers: { [] },
        post: { event in
          if event.type == .keyDown { write() }
          return true
        })
    }
    switch result {
    case .written(let after):
      #expect(outcome == .none)
      #expect(after.context.selection == end)
    case .unverified: #expect(outcome != .none)
    default: Issue.record("Content was already submitted")
    }
  }
  field.rejectsSelect = outcome == .refused
  field.setSelection = { [unowned field] range in
    requests.append(range)
    if outcome == .ignored { return }
    if outcome == .inSetter { writer.cancel() }
    pending = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(5))
      if outcome == .whileWaiting { writer.cancel() }
      try? await Task.sleep(for: .milliseconds(45))
      field.view.setSelectedRange(range)
    }
  }
  await writer.value
  let moved = outcome != .refused && outcome != .ignored
  #expect(field.view.selectedRange() == (moved ? end : word))
  field.insert("x")
  await pending?.value
  let retained = transport == .longerSource ? "xend" : "x end"
  #expect(field.view.string == (moved ? text + "x end" : retained))
  #expect(writes == 1)
  #expect(requests == (outcome == .refused ? [] : [end]))
}

@Test(
  arguments: [
    (CFRange(location: 4, length: 3), NSRange(location: 4, length: 3)),
    (CFRange(location: 0, length: 0), NSRange(location: 0, length: 0)),
    (CFRange(location: -1, length: 0), nil),
    (CFRange(location: .max, length: 0), nil),
    (CFRange(location: 0, length: .max), nil),
    (CFRange(location: .max - 3, length: 3), nil),
  ] as [(CFRange, NSRange?)]) @MainActor
func reportedSelectionsStayWithinUsableOffsets(reported: CFRange, accepted: NSRange?) throws {
  var reported = reported
  let value = try #require(AXValueCreate(.cfRange, &reported))
  #expect(AccessibilityText.range(value) == accepted)
}

@Test(arguments: [
  (CGRect(x: -1_200, y: 40, width: 0, height: 16), true),
  (CGRect(x: CGFloat.nan, y: 40, width: 1, height: 16), false),
  (CGRect(x: 10, y: CGFloat.infinity, width: 1, height: 16), false),
  (CGRect(x: 10, y: 40, width: 1, height: CGFloat.nan), false),
  (CGRect(x: 1e300, y: 40, width: 1, height: 16), false),
]) @MainActor
func reportedBoundsCanPlaceAWindow(rect: CGRect, accepted: Bool) throws {
  var (rect, origin, size) = (rect, rect.origin, rect.size)
  let bounds = try #require(AXValueCreate(.cgRect, &rect))
  #expect(
    AccessibilityText.decodeValue(bounds, as: .cgRect, into: CGRect.zero)
      == (accepted ? rect : nil))
  let position = AccessibilityText.decodeValue(
    AXValueCreate(.cgPoint, &origin), as: .cgPoint, into: CGPoint.zero)
  let extent = AccessibilityText.decodeValue(
    AXValueCreate(.cgSize, &size), as: .cgSize, into: CGSize.zero)
  #expect((position != nil && extent != nil) == accepted)
}
