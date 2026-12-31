import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor final class SessionHarness {
  let field: TestField
  let commands: CommandController
  let clipboard = CompatibilityHarness()
  var session: CommandSession!
  var available = true
  var sourceBundle: String?
  var blocked: CommandStatus?
  var retypes = false
  var allowsClipboardFallback = false
  var readableSelection: String?
  var hasSelection = false
  var selectionIsTooLong = false
  var drag: AccessibilityText.DragSelection?
  var selectionMarker: CFTypeRef?
  var canReplaceAI: () -> Bool = { true }
  var quickActions: (action: ShortcutAction, selection: CommandSession.QuickSelection?)?
  let terminal = RetypeHarness()
  var statuses: [String] = []
  var notice: String?
  var aiResult: CommandSession.AIResult?
  var cardEvents: [String] = []
  var resultMode = AIResultMode.replaceWhenPossible
  var copiedResult: String?
  var onCopyResult: () -> Bool = { true }
  var hiddenNotices: Set<ShortcutAction> = []
  var seenNotices: [String] = []
  var announced: [String] = []
  var expiry: Timer?
  var prepareTarget: @MainActor () async -> Void = {}
  var targetReads = 0
  var inspectLayout: (() -> TextContext?)?
  var onTargetRead: () -> Void = {}
  var activeWork = false
  var onActiveWork: (Bool) -> Void = { _ in }
  /// Wired like the app's own check, but never fired by the clock.
  private(set) lazy var contextCheck = RepeatingCheck(
    every: 3600, while: { [unowned self] in session.mayNeedContextValidation }, check: {})
  var dismissesAIOnEscape = false
  var refreshes = 0
  var deferredRefreshes = 0
  var timers: [Timer] = []
  var counted: [String] = []
  var countedMistakes: [[GrammarRule.Kind]] = []
  var takenBackMistakes: [[GrammarRule.Kind]] = []
  var pasted: [UUID] = []
  var events = [DiagnosticEvent]()
  var usageDefaults: UserDefaults?
  var mistakeDefaults: UserDefaults?

  init(
    _ text: String, method: ReplacementMethod = .clipboardFree, input: InputMonitor? = nil,
    timeToSeeResult: Duration = .zero,
    generate: @escaping @MainActor (Command, String, Settings) async throws -> String = { _, _, _ in
      throw CancellationError()
    }
  ) {
    field = TestField(text)
    commands = CommandController(field: field, generate: generate)
    if method == .keyboard {
      field.useKeyboardTransport()
    }
    var elements = [UUID: AXUIElement]()
    session = CommandSession(
      commands: commands,
      compatibility: clipboard.controller(),
      retype: terminal.controller(),
      prepareTarget: { [unowned self] in await prepareTarget() },
      target: { [unowned self] request in
        targetReads += 1
        let observed = request.action == .layout ? inspectLayout?() : nil
        onTargetRead()
        guard available, input?.suspended != true else { return nil }
        let origin = readableSelection.map { _ in
          let element =
            elements[field.origin] ?? AXUIElementCreateApplication(pid_t(999_900 + elements.count))
          elements[field.origin] = element
          return AccessibilityText.AISelectionOrigin(
            element: element, focus: element, window: nil, range: hasSelection ? range : nil,
            marker: selectionMarker)
        }
        return .init(
          method: method, blocked: blocked, bundle: sourceBundle, retype: retypes,
          allowsClipboardFallback: allowsClipboardFallback, layoutContext: observed,
          hasSelection: hasSelection, selectionIsTooLong: selectionIsTooLong,
          readableSelection: readableSelection, selectionOrigin: origin, canReplaceAI: canReplaceAI,
          sourceSelection: drag)
      },
      canRewriteTranslation: { input?.allowsCommand(.rewrite) ?? true },
      resultMode: { [unowned self] _ in resultMode },
      showsNotice: { [unowned self] action in !hiddenNotices.contains(action) },
      copyResult: { [unowned self] text in
        guard onCopyResult() else { return false }
        copiedResult = text
        return true
      },
      emit: { [unowned self] effect in
        switch effect {
        case .showNotice(let text, _, _):
          notice = text
          seenNotices.append(text)
        case .announce(let text): announced.append(text)
        case .hideNotice: notice = nil
        case .showQuickActions(let action, let selection, _, let onPresented):
          quickActions = (action, selection)
          onPresented?()
        case .showAIProgress:
          aiResult = nil
          cardEvents.append("processing")
        case .showAIFailure:
          aiResult = nil
          cardEvents.append("error")
        case .showAIResult(let result):
          aiResult = result
          cardEvents.append("answer")
        case .hideAIResult:
          aiResult = nil
          cardEvents.append("hide")
        case .refreshIndicator: refreshes += 1
        case .refreshIndicatorSoon: deferredRefreshes += 1
        }
      },
      onActiveWorkChange: { [unowned self] in
        activeWork = $0
        contextCheck.update()
        dismissesAIOnEscape = session.canDismissAI
        onActiveWork($0)
      },
      diagnose: { [unowned self] in events.append($0) },
      count: { [unowned self] action, target, status in
        if let usageDefaults {
          UsageCount.record(action: action, target: target, status: status, defaults: usageDefaults)
        }
        statuses.append(status.message)
        counted.append("\(action?.rawValue ?? "auto") \(target.method.rawValue) \(status.rawValue)")
      },
      countMistakes: { [unowned self] kinds in
        guard let mistakeDefaults else { return [] }
        let kinds = MistakeCount.add(kinds, defaults: mistakeDefaults)
        countedMistakes.append(kinds)
        return kinds
      },
      takeBackMistakes: { [unowned self] kinds in
        guard let mistakeDefaults else { return }
        MistakeCount.takeBack(kinds, defaults: mistakeDefaults)
        takenBackMistakes.append(kinds)
      },
      pasted: { [unowned self] in pasted.append($0) },
      timeToSeeResult: timeToSeeResult,
      startExpiry: { [unowned self] action in
        let timer = Timer(timeInterval: 60, repeats: false) { _ in
          MainActor.assumeIsolated { action() }
        }
        expiry = timer
        timers.append(timer)
        return timer
      })
  }

  var text: String {
    get { field.view.string }
    set { field.view.string = newValue }
  }

  var range: NSRange {
    get { field.view.selectedRange() }
    set { field.view.setSelectedRange(newValue) }
  }

  var keyboard: String { field.keyboardID }

  func type(_ value: String, mode: String) {
    for character in value {
      let key = String(character)
      session.typed(key, layout: .english, mode: mode)
      let insertion = range
      text = (text as NSString).replacingCharacters(in: insertion, with: key)
      range = NSRange(location: insertion.location + key.utf16.count, length: 0)
    }
  }

  func startAuto(_ source: String) throws -> Task<Void, Never> {
    commands.typed(source, layout: .english)
    field.insert(source)
    _ = try #require(commands.detect(.auto))
    return session.handle(nil, settings: .init())
  }

  func perform(_ action: ShortcutAction) async {
    await session.handle(action, settings: .init()).value
    expectContextCheck()
  }

  /// The app reads the field again only while this check runs, so it must never be missing.
  func expectContextCheck() {
    #expect(contextCheck.isRunning || !session.needsContextValidation)
  }

  func useClipboardWithoutFocus(_ selection: String) {
    allowsClipboardFallback = true
    clipboard.focusAvailable = false
    clipboard.fallbackSelection = selection
  }

  func rewriteWithoutNotice() async {
    hiddenNotices.insert(.rewrite)
    field.selectText("private")
    await perform(.rewrite)
  }

  func useTerminal(_ line: String) {
    terminal.line = line
    blocked = .noInsertionPoint
    allowsClipboardFallback = true
    retypes = true
    clipboard.isTerminal = true
    clipboard.focusAvailable = false
  }

  /// Terminal and iTerm2 show their cursor and accept a write.
  func useWritableTerminal() {
    field.isTerminal = true
    clipboard.isTerminal = true
    allowsClipboardFallback = true
  }

  func onContextRead(_ index: Int, perform: @escaping () -> Void) {
    var reads = 0
    field.onContextRead = {
      reads += 1
      if reads == index { perform() }
    }
  }

  /// The app answers a focus query of this input step too late.
  func withSlowFocus(_ work: () -> Void) {
    FocusedElement.withInputBudget {
      _ = FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
        FocusedElement.query(AXUIElementCreateApplication(999_993)) { .cannotComplete }
      }
      field.exposesContext = false
      work()
      field.exposesContext = true
    }
  }

  func waitUntil(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !ready(), ContinuousClock.now < deadline {
      expectContextCheck()
      try await Task.sleep(for: .milliseconds(5))
    }
    expectContextCheck()
    try #require(ready(), "Command session did not reach the expected output")
  }

  func close() {
    expectContextCheck()
    session.invalidate()
    contextCheck.stop()
  }
}

@Test(arguments: [ReplacementMethod.clipboardFree, .keyboard]) @MainActor
func sessionConvertsAndUndoesThroughTheSameInterface(method: ReplacementMethod) async {
  let h = SessionHarness("ก่อน wmp", method: method)
  defer { h.close() }
  await h.perform(.layout)
  #expect(h.text == "ก่อน ไทย")
  #expect(h.statuses == [CommandStatus.replaced.message])
  #expect(h.notice == nil)
  #expect(h.keyboard == KeyboardLayout.thai.rawValue)
  await h.perform(.undo)
  #expect(h.text == "ก่อน wmp" && h.keyboard == KeyboardLayout.english.rawValue)
  #expect(h.statuses.last == CommandStatus.undone.message)
}

@Test @MainActor func aCorrectionWithoutANoticeIsStillAnnounced() async {
  let h = SessionHarness("ก่อน wmp")
  defer { h.close() }
  await h.perform(.layout)
  #expect(h.text == "ก่อน ไทย" && h.notice == nil)
  #expect(h.announced == [CommandStatus.replaced.message])
  // Undo shows a notice, which is announced on its own.
  await h.perform(.undo)
  #expect(h.notice != nil && h.announced.count == 1)
  h.hiddenNotices.insert(.layout)
  h.field.selectText("wmp")
  await h.perform(.layout)
  #expect(h.text == "ก่อน ไทย" && h.announced.count == 1)
}

@Test @MainActor func replaceSurvivesWhileTheResultPanelHasTheKeyboard() async {
  let h = SessionHarness("wrong words") { _, _, _ in "right words" }
  defer { h.close() }
  h.resultMode = .suggestFirst
  h.field.selectText("wrong words")
  await h.perform(.rewrite)
  #expect(h.aiResult?.canReplace == true)
  let selection = h.range
  // An app whose window is no longer key can report no selection.
  h.session.panelTookKeyboard()
  h.range = NSRange(location: 0, length: 0)
  h.session.validateContext()
  h.session.textDidChange()
  #expect(h.aiResult?.canReplace == true && !h.session.showsSource())
  h.range = selection
  #expect(h.session.showsSource())
  h.session.panelReturnedKeyboard()
  #expect(h.aiResult?.canReplace == true)
  await h.session.replaceAIResult()
  #expect(h.text == "right words")
}

@Test @MainActor func aMomentWithoutFocusDoesNotEndReplace() async throws {
  let h = SessionHarness("wrong words") { _, _, _ in "right words" }
  defer { h.close() }
  h.resultMode = .suggestFirst
  h.field.selectText("wrong words")
  await h.perform(.rewrite)
  h.session.panelTookKeyboard()
  // A read without a focused field forgets it, as in `AccessibilityText.context`.
  h.field.onContextRead = { [unowned h] in
    if !h.field.exposesContext { h.field.origin = UUID() }
  }
  h.field.exposesContext = false
  var asked = 0
  let keyboard = KeyboardReturn()
  keyboard.isBack = { [unowned h] choice in
    asked += 1
    if asked == 3 { h.field.exposesContext = true }
    return h.field.exposesContext && h.session.showsSource(of: choice)
  }
  keyboard.onFinish = { [unowned h] in h.session.panelReturnedKeyboard() }
  var replaced = false
  keyboard.start(then: {
    Task {
      await h.session.replaceAIResult()
      replaced = true
    }
  })
  try await waitForQuickInput { replaced }
  #expect(asked == 3 && h.text == "right words")
}

@Test(arguments: [false, true]) @MainActor
func aShortcutThatWaitsNeverRunsOnAnotherSelection(moved: Bool) async throws {
  var generated: [String] = []
  let h = SessionHarness("first second") { _, source, _ in
    generated.append(source)
    return "better"
  }
  defer { h.close() }
  func select(_ text: String) {
    h.field.selectText(text)
    h.readableSelection = text
    h.hasSelection = true
  }
  select("first")
  h.resultMode = .suggestFirst
  await h.perform(.translation)
  #expect(generated == ["first"])
  h.resultMode = .replaceWhenPossible
  h.session.panelTookKeyboard()
  // Rewrite is pressed inside the result. Its text is selected no more when the app is back.
  if moved { select("second") }
  let keyboard = KeyboardReturn()
  var asked = 0
  keyboard.isBack = { [unowned h] choice in
    asked += 1
    return h.session.showsSource(of: choice)
  }
  keyboard.onFinish = { [unowned h] in h.session.panelReturnedKeyboard() }
  var running: Task<Void, Never>?
  keyboard.start(
    then: h.session.onlyForSource { [unowned h] in
      running = h.session.handle(.rewrite, invocation: .shortcut)
    })
  try await waitForQuickInput { !keyboard.isHoldingWork }
  await running?.value
  #expect(asked == (moved ? 10 : 1))
  #expect(generated == (moved ? ["first"] : ["first", "first"]))
  #expect(h.text == (moved ? "first second" : "better second"))
  #expect((h.notice == CommandStatus.stale.message) == moved)
}

@Test @MainActor func aSelectionLostBehindTheResultPanelIsNeverReplaced() async {
  let h = SessionHarness("wrong words") { _, _, _ in "right words" }
  defer { h.close() }
  h.resultMode = .suggestFirst
  h.field.selectText("wrong words")
  await h.perform(.rewrite)
  h.session.panelTookKeyboard()
  h.range = NSRange(location: 0, length: 5)
  #expect(h.aiResult?.canReplace == true)
  h.session.panelReturnedKeyboard()
  #expect(h.aiResult?.canReplace == false)
  // The button was still there when it was pressed, so say why nothing happens.
  await h.session.replaceAIResult()
  #expect(h.text == "wrong words" && h.notice == CommandStatus.stale.message)
}

@Test(arguments: [ReplacementMethod.clipboardFree, .keyboard]) @MainActor
func sessionTranslationAndRewriteUseOnlySelectionAndRestoreOriginal(method: ReplacementMethod)
  async throws
{
  for action in [ShortcutAction.translation, .rewrite] {
    var seen: [String] = []
    let h = SessionHarness("ก่อน this are wrong หลัง", method: method) { command, source, _ in
      #expect(command.rawValue == action.rawValue)
      seen.append(source)
      return "This is correct. 👩🏽‍💻"
    }
    defer { h.close() }
    h.range = (h.text as NSString).range(of: "this are wrong")
    await h.perform(action)
    #expect(seen == ["this are wrong"])
    if action == .translation {
      #expect(h.text == "ก่อน this are wrong หลัง" && h.aiResult?.canReplace == true)
      await h.session.replaceAIResult()
    }
    #expect(h.text == "ก่อน This is correct. 👩🏽‍💻 หลัง")
    #expect(h.statuses.last == CommandStatus.replaced.message)
    await h.perform(.undo)
    #expect(h.text == "ก่อน this are wrong หลัง")
    #expect(h.statuses.last == CommandStatus.undone.message)
  }
}

@Test(arguments: [ReplacementMethod.clipboardFree, .keyboard]) @MainActor
func translationFailuresKeepTheSelectionAndReportTheirCause(method: ReplacementMethod) async {
  for (failure, expected) in [
    (TranslationFailure.undeterminedLanguage, CommandStatus.undeterminedLanguage),
    (.unsupported, .translationUnsupported),
    (.alreadyInTargetLanguage, .alreadyInTargetLanguage),
    (.preparingLanguages, .preparingLanguages),
    (.aiUnavailable, .aiUnavailable),
    (.invalidResult, .failed),
  ] {
    let h = SessionHarness("original", method: method) { _, _, _ in throw failure }
    defer { h.close() }
    h.range = NSRange(location: 0, length: 8)
    await h.perform(.translation)
    #expect(h.text == "original")
    if expected == .undeterminedLanguage {
      #expect(h.quickActions?.action == .translation)
      #expect(h.quickActions?.selection?.text == "original" && h.statuses.isEmpty)
    } else {
      #expect(h.statuses.last == expected.message)
    }
  }
}

@Test(arguments: [ReplacementMethod.clipboardFree, .keyboard]) @MainActor
func sessionTogglesWholeSelectionWithCustomShortcut(method: ReplacementMethod) async {
  let restore = preserveDefaults(["shortcut.layout"])
  defer { restore() }
  let key = Shortcut(key: 40, flags: [.maskControl, .maskShift])
  #expect(Preferences.save(key, for: .layout))
  let h = SessionHarness("ก่อน l;ylfu 8iy[ หลัง", method: method)
  defer { h.close() }
  h.field.selectText("l;ylfu 8iy[")
  for _ in 0..<2 {
    await h.perform(.layout)
    #expect(h.text == "ก่อน สวัสดี ครับ หลัง")
    await h.perform(.layout)
    #expect(h.text == "ก่อน l;ylfu 8iy[ หลัง")
    #expect(h.notice == S.redoHint(CommandStatus.undone.message, key.title))
  }
}

@Test @MainActor func sessionQueuesRapidLayoutPresses() async {
  let h = SessionHarness("l;ylfu 8iy[")
  defer { h.close() }
  h.field.replacementDelay = .milliseconds(5)
  for _ in 0..<2 { h.session.handle(.layout) }
  await h.perform(.layout)
  #expect(h.text == "สวัสดี ครับ")
  #expect(
    h.statuses == [
      CommandStatus.replaced.message, CommandStatus.undone.message,
      CommandStatus.replaced.message,
    ])
}

@Test(arguments: ["undo", "redo", "dedicated"], ["queued", "warmup", "blocked", "modifiers"])
@MainActor func aSupersededRestoreCannotBecomeAFreshLayoutOrPaste(
  action: String, stage: String
) async throws {
  let original = "wmp l;ylfu 8iy["
  let h = SessionHarness(original, method: .keyboard)
  defer { h.close() }
  h.field.selectText("l;ylfu 8iy[")
  await h.perform(.layout)
  let redo = action == "redo"
  if redo { await h.perform(.layout) }
  try #require(h.text == (redo ? original : "wmp สวัสดี ครับ"))
  let caret = h.range
  let keyboard = h.keyboard
  let deadline = try #require(h.timers.last(where: { $0.isValid && $0 !== h.expiry }))
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "wmp"
  let post = try #require(h.field.keyboardEvents)
  var writes = 0
  h.field.keyboardEvents = { event in
    if event.type == .keyDown { writes += 1 }
    return post(event)
  }
  let move: @MainActor () -> Void = { [unowned h] in
    h.field.selectText("wmp")
    h.session.textDidChange()
    h.range = caret
    h.session.textDidChange()
  }
  if stage == "blocked" { h.blocked = .noInsertionPoint }
  if stage == "warmup" || stage == "blocked" { h.prepareTarget = move }
  if stage == "modifiers" {
    var waiting = false
    h.field.keyboardModifiers = {
      if waiting {
        move()
        return []
      }
      waiting = true
      return .maskCommand
    }
  }
  let task = h.session.handle(action == "dedicated" ? .undo : .layout, settings: .init())
  if stage == "queued" { move() }
  await task.value
  #expect(writes == 0)
  #expect(h.text == (redo ? original : "wmp สวัสดี ครับ"))
  #expect(h.range == caret && h.keyboard == keyboard)
  #expect(h.clipboard.copies == 0 && h.clipboard.pastedText.isEmpty && h.terminal.events == 0)
  #expect(h.statuses.last == (stage == "modifiers" ? CommandStatus.failed : .stale).message)
  h.blocked = nil
  h.prepareTarget = {}
  h.field.keyboardModifiers = { [] }
  if !redo { #expect(deadline.isValid) }
  await h.perform(.undo)
  #expect(h.statuses.last == (redo ? CommandStatus.noUndo : .undone).message)
  #expect(h.text == original && h.keyboard == KeyboardLayout.english.rawValue)
}

@Test(arguments: [ShortcutAction.undo, .layout], ["readback", "warmup", "none"]) @MainActor
func queuedRestoreChecksForMovementAfterTheFirstVerifiedWrite(
  action: ShortcutAction, stage: String
) async throws {
  let moved = stage != "none"
  let h = SessionHarness("wmp l;ylfu 8iy[")
  defer { h.close() }
  h.field.selectText("l;ylfu 8iy[")
  h.field.replacementDelay = .milliseconds(5)
  var next: Task<Void, Never>?
  h.field.onReplacement = { [unowned h] in
    h.field.onReplacement = {}
    next = h.session.handle(action, settings: .init())
    h.session.textDidChange(valueChanged: true)
    let notify: @MainActor () -> Void = { [unowned h] in
      let caret = h.range
      if moved { h.field.selectText("wmp") }
      h.session.textDidChange()
      h.range = caret
      h.session.textDidChange(valueChanged: true)
    }
    if stage == "readback" { notify() } else { h.prepareTarget = notify }
  }
  await h.perform(.layout)
  let queued = try #require(next)
  await queued.value
  if stage == "readback" {
    #expect(h.statuses == [CommandStatus.unverified.message])
    #expect(!h.commands.hasUndo && !h.commands.canRepeatLayout)
    #expect(h.notice == CommandStatus.unverified.message)
  } else {
    #expect(
      h.statuses == [
        CommandStatus.replaced.message, (moved ? CommandStatus.stale : .undone).message,
      ])
  }
  #expect(h.text == (moved ? "wmp สวัสดี ครับ" : "wmp l;ylfu 8iy["))
  #expect(h.keyboard == (stage == "warmup" ? KeyboardLayout.thai : .english).rawValue)
}

@Test(arguments: [ShortcutAction.undo, .layout], ["value", "selection", "move", "noHistoryMove"])
@MainActor func queuedShortcutDistinguishesAIWriteFromLaterMovement(
  action: ShortcutAction, notification: String
) async throws {
  let prior = notification != "noHistoryMove"
  let moved = notification == "move" || !prior
  let answer = action == .undo ? "rewritten" : "l;ylfu"
  let h = SessionHarness(prior ? "wmp" : "ไทย") { _, _, _ in answer }
  defer { h.close() }
  if prior {
    h.field.selectText("wmp")
    await h.perform(.layout)
    try #require(h.text == "ไทย")
  }
  h.field.selectText("ไทย")
  h.field.replacementStarted = false
  h.field.replacementDelay = .milliseconds(5)
  var next: Task<Void, Never>?
  // Queue during the first readback, while the field still shows the old selection.
  h.field.onContextRead = { [unowned h] in
    guard h.field.replacementStarted else { return }
    h.field.onContextRead = {}
    next = h.session.handle(action, settings: .init())
  }
  h.field.onReplacement = { [unowned h] in
    h.field.onReplacement = {}
    h.field.replacementDelay = nil
    h.session.textDidChange(valueChanged: notification != "selection")
    if moved {
      let caret = h.range
      h.range = NSRange(location: 1, length: 0)
      h.session.textDidChange()
      h.range = caret
      h.session.textDidChange()
    }
  }
  await h.perform(.rewrite)
  let queued = try #require(next)
  await queued.value
  let expected: CommandStatus = moved ? .stale : (action == .undo ? .undone : .replaced)
  #expect(h.statuses.suffix(2) == [CommandStatus.replaced.message, expected.message])
  #expect(h.text == (moved ? answer : (action == .undo ? "ไทย" : "สวัสดี")))
  if moved {
    await h.perform(.undo)
    #expect(h.text == "ไทย" && h.statuses.last == CommandStatus.undone.message)
  }
}

@Test(arguments: [ShortcutAction.undo, .layout], [false, true]) @MainActor
func queuedShortcutRecognizesFreshLayoutSelectionPreparation(
  action: ShortcutAction, interrupted: Bool
) async throws {
  let h = SessionHarness("l;ylfu wmp", method: .keyboard)
  defer { h.close() }
  h.field.selectText("l;ylfu")
  await h.session.handle(.layout, settings: .init(switchesKeyboardForManual: false)).value
  try #require(h.text == "สวัสดี wmp")
  let caret = NSRange(location: h.text.utf16.count, length: 0)
  h.range = caret
  h.session.textDidChange()
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "wmp"
  var next: Task<Void, Never>?
  h.field.keyboardModifiers = { [unowned h] in
    if next != nil { return [] }
    next = h.session.handle(action, settings: .init())
    return .maskShift
  }
  var prepared = false
  h.field.setSelection = { [unowned h] range in
    h.range = range
    guard !prepared else { return }
    prepared = true
    h.session.textDidChange()
    if interrupted {
      h.field.selectText("สวัสดี")
      h.session.textDidChange()
      h.range = range
      h.session.textDidChange()
    }
  }
  await h.perform(.layout)
  let queued = try #require(next)
  await queued.value
  let statuses: [CommandStatus] = interrupted ? [.stale, .stale] : [.replaced, .undone]
  #expect(prepared && Array(h.statuses.suffix(2)) == statuses.map(\.message))
  let expected = interrupted ? (h.text as NSString).range(of: "wmp") : caret
  #expect(h.text == "สวัสดี wmp" && h.range == expected)
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  #expect(h.clipboard.copies == 0 && h.clipboard.pastedText.isEmpty && h.terminal.events == 0)
  if interrupted {
    await h.perform(.undo)
    #expect(h.text == "l;ylfu wmp" && h.statuses.last == CommandStatus.undone.message)
  }
}

@Test(arguments: [false, true]) @MainActor
func queuedUndoRecognizesEachChunkOfAReviewedAIWrite(moved: Bool) async throws {
  let answer = "1234567890ABCDEF and more"
  let h = SessionHarness("wmp", method: .keyboard) { _, _, _ in answer }
  defer { h.close() }
  await h.perform(.layout)
  h.field.selectText("ไทย")
  await h.perform(.translation)
  try #require(h.aiResult?.canReplace == true)
  let post = try #require(h.field.keyboardEvents)
  var next: Task<Void, Never>?
  var chunks = 0
  h.field.keyboardEvents = { [unowned h] event in
    guard event.type == .keyDown else { return post(event) }
    if chunks == 0 { next = h.session.handle(.undo, settings: .init()) }
    chunks += 1
    if chunks == 2 { h.field.keyboardEvents = post }
    let sent = post(event)
    h.session.textDidChange()
    h.session.textDidChange(valueChanged: true)
    if moved && chunks == 2 {
      let caret = h.range
      h.range = NSRange(location: 4, length: 0)
      h.session.textDidChange(valueChanged: true)
      h.range = caret
      h.session.textDidChange()
    }
    return sent
  }
  await h.session.replaceAIResult()
  let queued = try #require(next)
  await queued.value
  #expect(chunks == 2)
  #expect(h.statuses.last == (moved ? CommandStatus.stale : .undone).message)
  #expect(h.text == (moved ? answer : "ไทย"))
}

@Test(
  arguments: ["direct", "collapse", "retained", "unrelated", "rebound", "origin", "premature"],
  [false, true])
@MainActor func queuedLayoutFollowsRangeUndoOnlyThroughItsOwnCaretChanges(
  publication: String, selected: Bool
) async throws {
  let h = SessionHarness("hi wmp") { _, _, _ in "สวัสดี" }
  defer { h.close() }
  h.field.selectText("hi")
  await h.perform(.rewrite)
  try #require(h.text == "สวัสดี wmp")
  h.range = NSRange(location: selected ? 7 : 10, length: selected ? 3 : 0)
  h.session.textDidChange()
  let wanted = NSRange(location: selected ? 3 : 6, length: selected ? 3 : 0)
  let moved = ["unrelated", "rebound", "origin", "premature"].contains(publication)
  var next: Task<Void, Never>?
  var restored: [NSRange] = []
  h.field.setSelection = { [unowned h] range in
    restored.append(range)
    h.range = range
    h.session.textDidChange()
    h.session.textDidChange(valueChanged: true)
  }
  h.field.axWrite = { [unowned h] range, text in
    h.field.axWrite = nil
    next = h.session.handle(.layout, settings: .init())
    h.field.view.insertText(text, replacementRange: range)
    let end = NSRange(location: 2, length: 0)
    let origin = h.field.origin
    switch publication {
    case "retained": h.field.selectText("hi")
    case "direct", "rebound", "origin": #expect(h.range == wanted)
    default: h.range = end
    }
    if publication == "origin" { h.field.origin = UUID() }
    h.session.textDidChange(valueChanged: true)
    h.field.origin = origin
    if moved {
      if publication != "premature" {
        h.range = publication == "unrelated" ? NSRange(location: 1, length: 0) : end
        h.session.textDidChange()
      }
      h.range = wanted
      h.session.textDidChange()
    }
  }
  await h.perform(.undo)
  let queued = try #require(next)
  await queued.value
  let needsRestore = publication == "collapse" || publication == "retained"
  #expect(restored == (needsRestore ? [wanted] : []))
  let expected: CommandStatus = moved ? .stale : .replaced
  #expect(h.statuses.suffix(2) == [CommandStatus.undone.message, expected.message])
  #expect(h.text == (moved ? "hi wmp" : "hi ไทย"))
  #expect(h.clipboard.copies == 0 && h.clipboard.pastedText.isEmpty && h.terminal.events == 0)
}

@Test(arguments: ["immediate", "delayed", "retained", "move", "rebound", "beforeContent"])
@MainActor func queuedLayoutRecognizesOnlyThePendingAXSelectedTextRange(
  publication: String
) async throws {
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  h.field.selectText("private")
  await h.perform(.rewrite)
  try #require(h.text == "Hello")
  let source = NSRange(location: 0, length: 5)
  let end = NSRange(location: 7, length: 0)
  let before = publication == "beforeContent"
  let moved = before || publication == "move" || publication == "rebound"
  var next: Task<Void, Never>?
  var writes = 0
  h.field.usesSelectedText = true
  h.field.setSelection = { [unowned h] range in
    h.range = range
    if range == source {
      next = h.session.handle(.layout, settings: .init())
      if publication == "immediate" || before { h.session.textDidChange() }
      if before {
        h.range = NSRange(location: 1, length: 0)
        h.session.textDidChange()
        h.range = source
        h.session.textDidChange()
      }
    } else {
      h.session.textDidChange()
    }
  }
  h.field.axWrite = { [unowned h] range, text in
    h.field.axWrite = nil
    writes += 1
    #expect(range == source)
    // Deliver the delayed notification while AX still reports the temporary selection.
    let publish = { [unowned h] in
      h.session.textDidChange()
      h.session.textDidChange(valueChanged: true)
      h.field.insert(text)
      if publication == "retained" { h.field.selectText("private") }
      h.session.textDidChange(valueChanged: true)
      if moved {
        h.range = publication == "move" ? NSRange(location: 1, length: 0) : source
        h.session.textDidChange()
        h.range = end
        h.session.textDidChange()
      }
    }
    if publication == "delayed" { Task { @MainActor in publish() } } else { publish() }
  }
  await h.perform(.undo)
  let queued = try #require(next)
  await queued.value
  #expect(writes == (before ? 0 : 1))
  let first: CommandStatus = before ? .failed : .undone
  let second: CommandStatus = moved ? .stale : .replaced
  #expect(h.statuses.suffix(2) == [first.message, second.message])
  #expect(h.text == (before ? "Hello" : (moved ? "private" : "ยพรอฟะำ")))
}

@Test(arguments: [false, true]) @MainActor
func aStationaryEarlierSelectionStillAllowsDedicatedUndo(notified: Bool) async {
  let h = SessionHarness("wmp tail")
  defer { h.close() }
  h.field.selectText("wmp")
  await h.perform(.layout)
  h.field.selectText("tail")
  if notified { h.session.textDidChange() }
  h.prepareTarget = { [unowned h] in h.session.textDidChange() }
  await h.perform(.undo)
  #expect(h.text == "wmp tail")
  #expect(h.range == NSRange(location: 4, length: 4))
  #expect(h.statuses.last == CommandStatus.undone.message)
}

@Test(arguments: [true, false]) @MainActor
func refusedLayoutRepeatNeverPastesOverAMovedSelection(expired: Bool) async throws {
  let h = SessionHarness("wmp l;ylfu", method: .keyboard)
  defer { h.close() }
  h.allowsClipboardFallback = true
  h.field.selectText("wmp")
  await h.perform(.layout)
  try #require(h.text == "ไทย l;ylfu")
  let expiry = try #require(h.timers.first)
  var waiting = false
  h.field.keyboardModifiers = { [unowned h] in
    if !waiting {
      waiting = true
      return .maskShift
    }
    if expired { expiry.fire() }
    h.field.selectText("l;ylfu")
    h.clipboard.fallbackSelection = "l;ylfu"
    h.session.textDidChange()
    return []
  }
  await h.perform(.layout)
  #expect(waiting)
  #expect(h.statuses.last == CommandStatus.failed.message)
  #expect(h.clipboard.copies == 0 && h.clipboard.pastedText.isEmpty)
  #expect(h.clipboard.fallbackSelection == "l;ylfu")
  if expired {
    await h.perform(.undo)
    #expect(h.statuses.last == CommandStatus.noUndo.message)
  }
}

@Test(arguments: ["move", "expire", "invalidate", "edit", "append"]) @MainActor
func interruptedKeyboardUndoKeepsOnlyTheUntouchedUnexpiredEdit(change: String) async throws {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  await h.perform(.layout)
  try #require(h.text == "ไทย")
  let deadline = try #require(h.timers.first)
  let timers = h.timers.count
  var waiting = false
  h.field.keyboardModifiers = {
    waiting = true
    return .maskCommand
  }
  let undo = h.session.handle(.undo, settings: .init())
  try await h.waitUntil { waiting }
  h.range = NSRange(location: 1, length: 0)
  h.session.contextChanged()
  if change == "expire" { deadline.fire() }
  if change == "invalidate" { h.session.invalidate() }
  if change == "edit" {
    h.text = "ไxย"
    h.session.textDidChange(valueChanged: true)
    h.text = "ไทย"
  }
  let suffix = change == "append" ? " ต่อ" : ""
  if change == "append" {
    h.range = NSRange(location: 3, length: 0)
    h.type(suffix, mode: "Manual")
    h.session.textDidChange(valueChanged: true)
  }
  await undo.value
  #expect(h.text == "ไทย" + suffix && h.keyboard == KeyboardLayout.thai.rawValue)
  if change != "append" { #expect(h.timers.count == timers) }
  h.field.keyboardModifiers = { [] }
  let retry = change == "move" || change == "append"
  if retry { #expect(deadline.isValid) }
  await h.perform(.undo)
  #expect(h.text == (retry ? "wmp" : "ไทย") + suffix)
  #expect(h.keyboard == (retry ? KeyboardLayout.english : .thai).rawValue)
  await h.perform(.undo)
  #expect(h.statuses.last != CommandStatus.undone.message)
}

@Test @MainActor func undoCannotStartWritingAfterExpiryDuringModifierWait() async throws {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  await h.perform(.layout)
  let deadline = try #require(h.timers.first)
  var waiting = false
  h.field.keyboardModifiers = {
    if waiting {
      deadline.fire()
      return []
    }
    waiting = true
    return .maskCommand
  }
  await h.perform(.undo)
  #expect(waiting && h.text == "ไทย" && h.keyboard == KeyboardLayout.thai.rawValue)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

@Test @MainActor func repeatedDedicatedUndoFinishesTheFirstReadbackAndRestoresTheKeyboard()
  async throws
{
  let h = SessionHarness("wmp")
  defer { h.close() }
  await h.perform(.layout)
  h.field.replacementDelay = .milliseconds(5)
  var second: Task<Void, Never>?
  h.field.onReplacement = {
    h.field.onReplacement = {}
    second = h.session.handle(.undo, settings: .init())
  }
  await h.perform(.undo)
  let queued = try #require(second)
  await queued.value
  #expect(h.text == "wmp")
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  #expect(
    h.statuses == [
      CommandStatus.replaced.message, CommandStatus.undone.message,
      CommandStatus.noUndo.message,
    ])
}

@Test @MainActor func sessionAutoFixesMistypedTextAndSupportsUndo() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.type("wmp ", mode: "Auto")
  try await h.waitUntil { h.text == "ไทย " }
  #expect(h.statuses.last == CommandStatus.replaced.message)
  #expect(h.keyboard == KeyboardLayout.thai.rawValue)
  await h.perform(.undo)
  #expect(h.text == "wmp ")
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
}

@Test(arguments: [false, true]) @MainActor
func sessionDropsInterruptedAutoQueueAndRecovers(focus: Bool) async throws {
  let h = SessionHarness("wmp")
  defer { h.close() }
  func key(_ text: String, remaining: Int) {
    h.commands.pendingTypingUnits = { remaining }
    h.session.typed(text, layout: .english, mode: "Auto", asynchronous: true)
  }

  key(" ", remaining: 2)
  h.session.contextChanged()
  if focus { h.session.textDidChange(checkingUndo: true) }
  key("p", remaining: 1)
  key(" ", remaining: 0)
  h.field.insert(" ")
  try await Task.sleep(for: .milliseconds(350))
  #expect(h.text == "wmp ")
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  try #require(h.statuses.isEmpty && !h.commands.hasUndo)

  h.field.insert("p ")
  for (index, character) in "l;ylfu ".enumerated() {
    key(String(character), remaining: 6 - index)
  }
  h.field.insert("l;ylfu ")
  try await h.waitUntil { !h.statuses.isEmpty }
  #expect(h.text == "wmp p สวัสดี ")
  await h.perform(.undo)
  #expect(h.text == "wmp p l;ylfu ")
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
}

@Test @MainActor func autoRecoversWhenInterruptedQueueDropsLastCallback() async throws {
  let (field, commands) = commandFixture("")
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  input.trackPendingInput(for: commands)
  commands.typed(" ", layout: .english, asynchronous: true)

  // The event tap drains even when the last key has no supported layout translation.
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true))
  key.flags = []
  _ = input.handle(.keyDown, key)
  try #require(input.pendingTypingUnits > 0)
  commands.contextChanged()
  await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
  try #require(input.pendingTypingUnits == 0)

  for (index, character) in "wmp ".enumerated() {
    commands.pendingTypingUnits = { 3 - index }
    commands.typed(String(character), layout: .english, asynchronous: true)
  }
  field.insert("wmp ")
  #expect(commands.detect(.auto)?.converted == "ไทย ")
  #expect(await commands.acceptDetection() == .replaced)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp ")
}

@Test(arguments: ["scroll", "read", "undo"]) @MainActor
func autoRejectsQueuedScrollBeforeItsCallbackOrShortcut(event: String) async throws {
  let (field, commands) = commandFixture("")
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  input.trackPendingInput(for: commands)
  input.hasActiveSessionWork = true
  input.onInvalidate = { commands.contextChanged() }
  let scroll = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  if event == "undo" {
    let shortcut = Preferences.shortcut(.undo)
    let code = try #require(CGKeyCode(exactly: shortcut.key))
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    key.flags = CGEventFlags(rawValue: shortcut.modifiers)
    try #require(input.handle(.keyDown, key) == nil)
    #expect(commands.detect(.auto) == nil)
    return
  }
  _ = try #require(commands.detect(.auto))
  if event == "read" {
    field.afterRead = { _ in
      field.afterRead = nil
      _ = input.handle(.scrollWheel, scroll)
    }
  } else {
    _ = input.handle(.scrollWheel, scroll)
  }
  #expect(await commands.acceptDetection() == .stale)
  #expect(field.view.string == "wmp ")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(!commands.hasUndo)
}

@Test(arguments: [ShortcutAction.undo, .layout]) @MainActor
func sessionExplicitCommandPreemptsPendingAuto(action: ShortcutAction) async throws {
  let h = SessionHarness("wmp")
  defer { h.close() }
  let settings = Settings(switchesKeyboardForManual: false)
  await h.session.handle(.layout, settings: settings).value
  try #require(h.text == "ไทย")
  h.type(" l;ylfu ", mode: "Auto")

  var gate: CheckedContinuation<Void, Never>?
  h.prepareTarget = {
    await withCheckedContinuation { gate = $0 }
  }
  let explicit = h.session.handle(action, settings: settings)
  try await h.waitUntil { gate != nil }
  h.prepareTarget = {}
  try await Task.sleep(for: .milliseconds(350))
  gate?.resume()
  await explicit.value
  try await h.waitUntil { h.statuses.count == 2 }
  #expect(!explicit.isCancelled)
  #expect(h.text == (action == .undo ? "wmp l;ylfu " : "ไทย สวัสดี "))
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  let expected: CommandStatus = action == .undo ? .undone : .replaced
  #expect(h.statuses == [CommandStatus.replaced.message, expected.message])
}

@Test(arguments: [ShortcutAction.undo, .layout], [false, true]) @MainActor
func sessionExplicitCommandPreemptsPreparingAuto(action: ShortcutAction, waitingForModifiers: Bool)
  async throws
{
  let h = SessionHarness("wmp")
  defer { h.close() }
  let settings = Settings(switchesKeyboardForManual: false)
  await h.session.handle(.layout, settings: settings).value
  try #require(h.text == "ไทย")
  var gate: CheckedContinuation<Void, Never>?
  let held = Changing(true)
  var waiting = false
  var selected = false
  if waitingForModifiers {
    h.field.setSelection = { [unowned h] range in
      if range.length > 0 { selected = true }
      h.range = range
    }
    h.field.useKeyboardTransport()
    h.field.keyboardModifiers = {
      waiting = true
      return held.value ? .maskShift : []
    }
  } else {
    h.prepareTarget = { await withCheckedContinuation { gate = $0 } }
  }
  h.type(" l;ylfu ", mode: "Auto")
  try await h.waitUntil { waiting || gate != nil }
  h.prepareTarget = {}
  h.field.keyboardEvents = nil
  let explicit = h.session.handle(action, settings: settings)
  held.value = false
  gate?.resume()
  await explicit.value

  #expect(!selected)
  #expect(!explicit.isCancelled)
  #expect(h.text == (action == .undo ? "wmp l;ylfu " : "ไทย สวัสดี "))
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  let expected: CommandStatus = action == .undo ? .undone : .replaced
  #expect(h.statuses == [CommandStatus.replaced.message, expected.message])
  #expect(!h.commands.hasCandidate)
  #expect(h.commands.hasUndo == (action == .layout))
}

@Test(arguments: [ShortcutAction.undo, .layout]) @MainActor
func sessionExplicitCommandWaitsForSubmittedAuto(action: ShortcutAction) async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.field.replacementDelay = .milliseconds(80)
  h.type("wmp ", mode: "Auto")
  try await h.waitUntil { h.field.replacementStarted }
  try #require(h.text == "wmp ")
  await h.perform(action)
  #expect(h.text == "wmp ")
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  #expect(h.statuses == [CommandStatus.replaced.message, CommandStatus.undone.message])
}

@Test @MainActor func sessionSerializesCommandsAndSuppressesCancelledResults() async throws {
  var oldReply: CheckedContinuation<String, Never>?
  var calls = 0
  let h = SessionHarness("original") { _, _, _ in
    calls += 1
    if calls == 1 {
      return await withCheckedContinuation { oldReply = $0 }
    }
    return "current"
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  let old = h.session.handle(.translation, settings: .init())
  try await h.waitUntil { oldReply != nil }
  let next = h.session.handle(.translation, settings: .init())
  await Task.yield()
  #expect(calls == 1 && h.targetReads == 1)
  oldReply?.resume(returning: "obsolete")
  await old.value
  await next.value
  #expect(calls == 2 && h.targetReads == 2)
  #expect(h.text == "original" && h.aiResult?.text == "current")
  #expect(h.statuses == [CommandStatus.resultReady.message])
  await h.perform(.undo)
  #expect(h.text == "original")
}

@Test(arguments: [false, true], [ShortcutAction.undo, .layout]) @MainActor
func sessionUndoWaitsForLayoutReadback(automatic: Bool, shortcut: ShortcutAction) async throws {
  let original = automatic ? "wmp " : "wmp"
  let h = SessionHarness(automatic ? "" : original)
  defer { h.close() }
  h.field.replacementDelay = .milliseconds(5)
  var undo: Task<Void, Never>?
  h.field.onReplacement = {
    h.field.onReplacement = {}
    undo = h.session.handle(shortcut, settings: .init())
  }

  if automatic {
    h.type(original, mode: "Auto")
  } else {
    _ = h.session.handle(.layout, settings: .init())
  }
  try await h.waitUntil { undo != nil }
  await undo?.value

  #expect(h.text == original)
  #expect(h.statuses == [CommandStatus.replaced.message, CommandStatus.undone.message])
}

@Test(arguments: [ShortcutAction.translation, .rewrite]) @MainActor
func sessionUndoCancelsAIImmediately(action: ShortcutAction) async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("original") { _, _, _ in
    await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  let ai = h.session.handle(action, settings: .init())
  try await h.waitUntil { reply != nil }
  let undo = h.session.handle(.undo, settings: .init())
  #expect(ai.isCancelled)
  reply?.resume(returning: "obsolete")
  await undo.value

  #expect(h.text == "original")
  #expect(h.statuses == [CommandStatus.noUndo.message])
}

@Test @MainActor func sessionRechecksGateAfterWaitingAndCancelsDebouncedTyping() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("original") { _, _, _ in
    await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  let old = h.session.handle(.translation, settings: .init())
  try await h.waitUntil { reply != nil }
  _ = h.session.handle(.layout, settings: .init())
  h.available = false
  reply?.resume(returning: "obsolete")
  await old.value
  try? await Task.sleep(for: .milliseconds(20))
  #expect(h.text == "original" && h.statuses.isEmpty)
  #expect(h.targetReads == 2)
  h.session.invalidate()
  #expect(h.notice == nil)

  h.available = true
  h.text = ""
  h.range = NSRange(location: 0, length: 0)
  h.type("wmp ", mode: "Auto")
  h.session.invalidate()
  try await Task.sleep(for: .milliseconds(300))
  #expect(h.text == "wmp " && h.statuses.isEmpty)
}

@Test @MainActor func sessionDoesNotDoubleWriteOrFallbackAfterUnverifiedAXWrite() async throws {
  let h = SessionHarness("wmp")
  defer { h.close() }
  h.allowsClipboardFallback = false
  h.available = false
  await h.perform(.layout)
  #expect(h.statuses.isEmpty && h.text == "wmp")
  h.available = true
  for blocked in [CommandStatus.unavailable, .noInsertionPoint] {
    h.blocked = blocked
    await h.perform(.layout)
    #expect(h.statuses.last == blocked.message && h.notice == blocked.message)
    #expect(h.text == "wmp")
  }
  h.blocked = nil
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "wmp"
  h.field.replacementDelay = .milliseconds(10)
  h.field.corruptsReplacement = true
  var writes = 0
  h.field.onReplacement = { writes += 1 }
  await h.perform(.layout)
  #expect(h.statuses.last == CommandStatus.unverified.message)
  #expect(h.notice == CommandStatus.unverified.message)
  #expect(writes == 1 && h.clipboard.copies == 0 && h.clipboard.pastedText.isEmpty)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

/// Copy and Paste would replace the same text, and join the same lines.
@Test(arguments: [false, true], [false, true]) @MainActor
func aRefusalToJoinLinesIsFinal(isSelected: Bool, canRead: Bool) async {
  let h = SessionHarness("first l;ylfu")
  defer { h.close() }
  h.field.hidesLineEnds = true
  h.field.canReadRange = canRead
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "l;ylfu"
  if isSelected { h.field.selectText("l;ylfu") }
  if !canRead { h.blocked = .unavailable }
  await h.perform(.layout)
  #expect(h.text == "first l;ylfu")
  #expect(h.notice == CommandStatus.lineBelow.message)
  #expect(h.clipboard.copies == 0 && h.clipboard.pastedText.isEmpty)
  #expect(h.clipboard.fallbackSelection == "l;ylfu")
  await h.perform(.undo)
  #expect(h.text == "first l;ylfu" && h.statuses.last == CommandStatus.noUndo.message)
}

/// Auto meets the same line end with every word, and every notice covers the text.
@Test @MainActor func autoExplainsARefusedLineOnceInEachField() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  let reason = CommandStatus.lineBelow.message
  h.field.hidesLineEnds = true
  for _ in 1...3 { await (try h.startAuto("wmp ")).value }
  #expect(h.text == "wmp wmp wmp " && h.seenNotices == [reason])
  // A key that the person presses is answered every time, and does not start Auto again.
  await h.perform(.layout)
  await h.perform(.layout)
  #expect(h.seenNotices == [reason, reason, reason])
  await (try h.startAuto("wmp ")).value
  #expect(h.seenNotices.count == 3)
  // The next field gets its own notice.
  h.field.origin = UUID()
  for _ in 1...2 { await (try h.startAuto("wmp ")).value }
  #expect(h.seenNotices.count == 4)
}

/// The one notice has its two seconds, also when the next word comes at once.
@Test @MainActor func autoLeavesANoticeWhereItHasNothingNewToSay() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.field.hidesLineEnds = true
  for _ in 1...2 { await (try h.startAuto("wmp ")).value }
  #expect(h.notice == CommandStatus.lineBelow.message)
  // The answer to a shortcut stays too.
  h.session.showNotice("newer")
  await (try h.startAuto("wmp ")).value
  #expect(h.notice == "newer")
  // Each reason is given once: a slow answer does not use up the notice about the line.
  h.field.origin = UUID()
  for reason in [CommandStatus.noFieldAnswer, .lineBelow, .noFieldAnswer] {
    h.field.lineRefusal = reason
    await (try h.startAuto("wmp ")).value
  }
  #expect(
    h.seenNotices.suffix(2) == [
      CommandStatus.noFieldAnswer.message, CommandStatus.lineBelow.message,
    ])
  // A word that Auto fixes has its own notice.
  h.field.hidesLineEnds = false
  await (try h.startAuto("wmp ")).value
  #expect(h.notice?.contains(CommandStatus.replaced.message) == true)
}

@Test @MainActor func aRewriteThatCouldJoinLinesIsOfferedAsACopy() async throws {
  let h = SessionHarness("first we need it") { _, _, _ in "We need it." }
  defer { h.close() }
  h.field.selectText("we need it")
  h.field.hidesLineEnds = true
  await h.perform(.rewrite)
  #expect(h.text == "first we need it")
  #expect(h.notice == CommandStatus.lineBelow.message)
  let result = try #require(h.aiResult)
  #expect(result.text == "We need it." && !result.canReplace)
  h.session.copyAIResult()
  #expect(h.copiedResult == "We need it.")
}

@Test @MainActor func unifiedCascadeFallsBackToSelectionClipboardAndTerminalRetype() async {
  // 1. Field hides insertion point, but user selected text -> Tier 3 Selection Clipboard Fallback.
  let h = SessionHarness("ignored")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.clipboard.fallbackSelection = "l;ylfu"
  await h.perform(.layout)
  #expect(h.terminal.events == 0)
  #expect(h.clipboard.fallbackSelection == "สวัสดี")
  #expect(h.statuses.last == CommandStatus.replaced.message)
  await h.perform(.undo)
  #expect(h.clipboard.fallbackSelection == "l;ylfu")
  #expect(h.statuses.last == CommandStatus.undone.message)

  // 2. No selection: only an explicit layout command may retype the run.
  let term = SessionHarness("")
  defer { term.close() }
  term.useTerminal("")
  var attempts = 0
  term.clipboard.onCopyAttempt = { attempts += 1 }
  for key in "l;ylfu " {
    term.terminal.line.append(key)
    term.session.typed(String(key), layout: .english, mode: "Manual")
  }
  await term.perform(.layout)
  #expect(term.terminal.line == "สวัสดี ")
  #expect(attempts == 1 && term.clipboard.copies == 0)
  await term.perform(.undo)
  #expect(term.statuses.last == CommandStatus.noUndo.message)

  // 3. Terminal after click (no run) + selected text -> uses Tier 3 Selection Clipboard Fallback.
  term.session.contextChanged()
  term.clipboard.fallbackSelection = "l;ylfu"
  await term.perform(.layout)
  #expect(term.clipboard.fallbackSelection == "สวัสดี")
  #expect(term.clipboard.copies == 1)

  // 4. Terminal after click with NO selection -> reports noInsertionPoint clearly.
  term.clipboard.fallbackSelection = nil
  await term.perform(.layout)
  #expect(term.statuses.last == CommandStatus.noInsertionPoint.message)
}

/// Spotlight over a document. Everything Pim could reach belongs to the document behind.
@Test(arguments: [ShortcutAction.layout, .undo, .translation, .rewrite]) @MainActor
func aPanelOfAnotherAppStopsTheCommandAndKeepsUndo(action: ShortcutAction) async throws {
  let h = SessionHarness("behind l;ylfu") { _, _, _ in "an answer" }
  defer { h.close() }
  await h.perform(.layout)
  try #require(h.text == "behind สวัสดี" && h.commands.hasUndo)
  h.blocked = .keyboardElsewhere
  h.clipboard.fallbackSelection = "l;ylfu"
  await h.perform(action)
  #expect(h.text == "behind สวัสดี")
  #expect(h.clipboard.copies == 0 && h.aiResult == nil && h.quickActions == nil)
  #expect(h.notice == CommandStatus.keyboardElsewhere.message)
  h.blocked = nil
  await h.perform(.undo)
  #expect(h.text == "behind l;ylfu")
}

/// The front app can report a focus change when Spotlight opens. Its field cannot be read then.
@Test @MainActor func aFocusEventBehindAPanelKeepsUndo() async throws {
  let h = SessionHarness("behind l;ylfu")
  defer { h.close() }
  await h.perform(.layout)
  try #require(h.commands.hasUndo)
  h.field.keyboardIsElsewhere = true
  h.session.focusChanged()
  #expect(h.commands.hasUndo)
  h.field.keyboardIsElsewhere = false
  await h.perform(.undo)
  #expect(h.text == "behind l;ylfu")
}

/// A panel can open and close at any moment around the check. Only the words in the document decide.
@Test(arguments: ["never", "before", "during"], [true, false]) @MainActor
func aPanelNeverDecidesAboutUndo(panel: String, held: Bool) async throws {
  let h = SessionHarness("behind l;ylfu")
  defer { h.close() }
  await h.perform(.layout)
  try #require(h.commands.hasUndo)
  let origin = h.field.origin
  if !held { h.text = "behind another" }
  var checks = 0
  h.field.keyboardIsElsewhere = panel == "before"
  h.field.beforeHolds = { [unowned h] in
    checks += 1
    if panel == "during" { h.field.keyboardIsElsewhere = true }
  }
  h.field.afterHolds = { [unowned h] in
    if panel == "during" { h.field.keyboardIsElsewhere = false }
  }
  h.session.focusChanged()
  #expect(checks > 0 && h.commands.hasUndo == held && h.field.origin == origin)
  h.field.beforeHolds = {}
  h.field.afterHolds = {}
  h.field.keyboardIsElsewhere = false
  await h.perform(.undo)
  #expect(h.text == (held ? "behind l;ylfu" : "behind another"))
}

/// The event tap also hears what is typed in Spotlight. None of it reaches the document.
@Test(arguments: ["Manual", "Auto"]) @MainActor
func typingInAPanelKeepsUndo(mode: String) async throws {
  let h = SessionHarness("behind l;ylfu")
  defer { h.close() }
  await h.perform(.layout)
  try #require(h.commands.hasUndo)
  h.field.keyboardIsElsewhere = true
  h.session.typed("calc", layout: .english, mode: mode)
  h.field.keyboardIsElsewhere = false
  await h.perform(.undo)
  #expect(h.text == "behind l;ylfu")
}

/// Typing ends a Selection, so a copy now can only be the line of the cursor. CodeMirror copies it
/// without a line break or any other mark.
/// A text area without a cursor also allows Backspace, although it is no terminal.
@Test(arguments: [false, true]) @MainActor
func typingWithoutAReadableCursorNeverPastesTheLine(allowsRetype: Bool) async {
  let h = SessionHarness("")
  defer { h.close() }
  h.useClipboardWithoutFocus("I said l;ylfu")
  h.retypes = allowsRetype
  h.terminal.line = "I said l;ylfu"
  h.blocked = .noInsertionPoint
  h.session.typed("l;ylfu", layout: .english, mode: "Manual")
  // Pressing again must not get further than the first press.
  for _ in 0..<2 {
    await h.perform(.layout)
    #expect(allowsRetype || h.clipboard.copies == 0)
    #expect(h.clipboard.pastedText.isEmpty && h.terminal.line == "I said l;ylfu")
    #expect(h.notice == CommandStatus.noInsertionPoint.message)
  }
  // A click or a key such as Shift-Left can select text again.
  h.session.contextChanged()
  h.clipboard.fallbackSelection = "l;ylfu"
  await h.perform(.layout)
  #expect(h.clipboard.pastedText == ["สวัสดี"])
}

/// A completion can select text right after typing. The field reports the range but not the words.
@Test(arguments: [false, true]) @MainActor
func aKnownSelectionAfterTypingIsStillConverted(moves: Bool) async {
  let h = SessionHarness("I said wmp")
  defer { h.close() }
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.field.selectText("wmp")
  h.session.textDidChange()
  h.field.canReadRange = false
  h.blocked = .unavailable
  h.inspectLayout = { [unowned h] in h.field.context }
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "wmp"
  h.clipboard.selectedRange = NSRange(location: 7, length: 3)
  if moves {
    h.clipboard.pasteboard.onWrite = { [unowned h] in
      h.clipboard.selectedRange = NSRange(location: 0, length: 3)
    }
  }
  await h.perform(.layout)
  #expect(h.clipboard.copies == 1)
  #expect(h.clipboard.pastedText == (moves ? [] : ["ไทย"]))
  #expect(h.statuses.last == (moves ? CommandStatus.stale : .replaced).message)
}

/// A terminal can expose its output as selected text, but writes land at the prompt.
@Test(
  arguments: [
    ("ำแ้น นืำ\nำแ้น ะไน\n", nil), ("ำแ้น นืำ\r", nil), ("ำแ้น นืำ", "echo one"),
  ] as [(String, String?)], [true, false])
@MainActor func terminalPromptReceivesOnlyOneLineConversions(
  line: (output: String, prompt: String?), exposesSelection: Bool
) async {
  let h = SessionHarness(line.output, method: .keyboard)
  defer { h.close() }
  h.field.keyboardID = KeyboardLayout.thai.rawValue
  h.clipboard.keyboardID = KeyboardLayout.thai.rawValue
  h.field.isTerminal = true
  h.clipboard.isTerminal = true
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = line.output
  h.field.selectText(line.output)
  if !exposesSelection { h.blocked = .noInsertionPoint }
  var prompt = ""
  h.field.keyboardEvents = { event in
    if event.type == .keyDown { prompt += NSEvent(cgEvent: event)!.characters! }
    return true
  }
  await h.perform(.layout)
  #expect(prompt + h.clipboard.pastedText.joined() == line.prompt ?? "")
  if line.prompt == nil {
    #expect(h.statuses == [CommandStatus.unconvertibleSelection.message])
  }
}

/// Measured in Terminal 2.15 and iTerm2 3.7.10: with a mark in the source they remove one letter
/// too many or none, and the line is garbled.
@Test(arguments: ["ผมพูดว่า ้ำสสน", "ชอบ้ำสสน", "สวัสดี"]) @MainActor
func aTerminalKeepsThaiWithMarks(line: String) async {
  let h = SessionHarness(line)
  defer { h.close() }
  h.useWritableTerminal()
  h.field.keyboardID = KeyboardLayout.thai.rawValue
  await h.perform(.layout)
  #expect(h.text == line && h.clipboard.copies == 0)
  #expect(h.notice == CommandStatus.terminalMarks.message)
}

/// Nothing is typed yet, so the text before the cursor is the prompt itself.
@Test(arguments: ["pim% ", "~ ❯ ", "$ ", "pim%", "sh-3.2$", "root#", "C:>", "~ ❯"]) @MainActor
func aTerminalKeepsItsEmptyPrompt(prompt: String) async {
  let h = SessionHarness(prompt)
  defer { h.close() }
  h.useWritableTerminal()
  await h.perform(.layout)
  #expect(h.text == prompt && h.clipboard.copies == 0)
  #expect(h.notice == CommandStatus.nothingToConvert.message)
}

@Test(arguments: [
  ("pim% I said l;ylfu", "pim% I said สวัสดี", ""),
  ("pim% l;ylfu8iy[ ;yoouhwxwsoc]h;", "pim% สวัสดีครับ วันนี้ไปไหนแล้ว", ""),
  ("pim% I said l;ylfu ", "pim% I said สวัสดี ", "I said l;ylfu "),
  ("pim% l;ylfu", "pim% สวัสดี", "l;ylfu"),
  ("pim% x]k;k>", "pim% ปลาวาฬ", "x]k;k>"),
  // Typed right behind the sign of a prompt, which stays as it is.
  ("pim%l;ylfu", "pim%สวัสดี", "l;ylfu"),
  ("sh-3.2$I said l;ylfu ", "sh-3.2$I said สวัสดี ", "I said l;ylfu "),
  // Only the end of the word was typed since the last click. The whole word is still meant.
  ("pim% l;ylfu", "pim% สวัสดี", "fu"),
]) @MainActor
func aTerminalStillConvertsEnglishText(line: String, result: String, typed: String) async {
  let h = SessionHarness(line)
  defer { h.close() }
  h.useWritableTerminal()
  if !typed.isEmpty { h.session.typed(typed, layout: .english, mode: "Manual") }
  await h.perform(.layout)
  #expect(h.text == result)
}

@Test(arguments: [false, true]) @MainActor
func autoLeavesThaiWithMarksInATerminalAlone(terminal: Bool) {
  let (field, commands) = commandFixture("")
  field.isTerminal = terminal
  field.keyboardID = KeyboardLayout.thai.rawValue
  commands.typed("้ำสสน ", layout: .thai)
  field.insert("้ำสสน ")
  #expect((commands.detect(.auto) == nil) == terminal)
}

/// The answer lands at the prompt, not over the Selection, so the line break must stay behind.
@Test @MainActor func terminalPromptReceivesAOneLineAnswerForALineWithItsBreak() async {
  let h = SessionHarness("echo one\n", method: .keyboard) { _, _, _ in "echo two" }
  defer { h.close() }
  h.resultMode = .suggestFirst
  h.field.isTerminal = true
  h.field.selectText("echo one\n")
  var prompt = ""
  h.field.keyboardEvents = { event in
    if event.type == .keyDown { prompt += NSEvent(cgEvent: event)!.characters! }
    return true
  }
  await h.perform(.rewrite)
  await h.session.replaceAIResult()
  #expect(prompt == "echo two")
  #expect(h.notice != CommandStatus.failed.message)
}

/// The answer has lost the line break of the Selection. Undo would bring it back as Return.
@Test(arguments: [
  ("echo one\n", "echo one", CommandStatus.undone),
  ("echo one\necho three", "echo two", CommandStatus.failed),
]) @MainActor
func undoNeverPressesReturnAtATerminalPrompt(
  original: String, text: String, status: CommandStatus
) async {
  let h = SessionHarness(original, method: .keyboard) { _, _, _ in "echo two" }
  defer { h.close() }
  h.field.isTerminal = true
  h.field.selectText(original)
  await h.perform(.rewrite)
  #expect(h.text == "echo two")
  #expect(h.session.showsUndoNotice == (status == .undone))
  await h.perform(.undo)
  #expect(h.text == text)
  #expect(h.statuses.last == status.message)
}

@Test @MainActor func retypeDoesNotRunForAutomaticDetectionOrAnUnreadableCopy() async {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Auto")
  var attempts = 0
  h.clipboard.onCopyAttempt = { attempts += 1 }
  await h.session.handle(nil).value
  #expect(attempts == 0 && h.terminal.events == 0)
  h.session.typed("x", layout: .english, mode: "Auto")
  h.terminal.line += "x"
  h.clipboard.fallbackSelection = ""
  await h.perform(.layout)
  #expect(attempts == 1 && h.terminal.events == 0)
}

@Test @MainActor func retypeStopsWhenFocusChangesWhileCheckingSelection() async {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.clipboard.onCopyAttempt = { [unowned h] in h.retypes = false }
  await h.perform(.layout)
  #expect(h.terminal.events == 0)
}

@Test @MainActor func retypeRechecksTheFieldAfterShortcutModifiersLift() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.terminal.flags = .maskCommand
  let press = h.session.handle(.layout, settings: .init())
  try await h.waitUntil { h.terminal.modifierReads > 0 }
  h.retypes = false
  h.terminal.flags = []
  await press.value
  #expect(h.terminal.events == 0)
  #expect(h.terminal.line == "wmp")
}

@Test @MainActor func retypeStopsIfCopyArrivesWhileShortcutIsHeld() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.terminal.flags = .maskControl
  let press = h.session.handle(.layout, settings: .init())
  try await h.waitUntil { h.terminal.modifierReads > 0 }
  h.clipboard.pasteboard.clearContents()
  h.clipboard.pasteboard.setString("late selection", forType: .string)
  h.terminal.flags = []
  await press.value
  #expect(h.terminal.events == 0)
  #expect(h.clipboard.pasteboard.copiedString() == "late selection")
}

@Test(arguments: [ShortcutAction.translation, .rewrite], ["Manual", "Auto"]) @MainActor
func directAIReplyKeepsTheLastKeyDeadline(action: ShortcutAction, mode: String) async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("Send the report") { _, _, _ in
    await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  if mode == "Manual" {
    h.readableSelection = h.text
  } else {
    h.field.selectText(h.text)
  }
  let ai = h.session.handle(action, settings: .init())
  try await h.waitUntil { reply != nil }
  h.readableSelection = nil
  h.range = NSRange(location: h.text.utf16.count, length: 0)
  h.type("wmp", mode: mode)
  let timer = try #require(h.expiry)
  let earlierKeys = h.timers.dropLast()
  reply?.resume(returning: "answer")
  await ai.value
  for earlier in earlierKeys { earlier.fire() }
  #expect(h.activeWork)
  #expect(timer.isValid)
  timer.fire()
  #expect(!h.activeWork)
  #expect(!h.session.needsContextValidation)
  #expect(h.aiResult?.text == "answer" && h.aiResult?.canReplace == false)

  h.useTerminal("wmp")
  await h.perform(.layout)
  #expect(h.terminal.events == 0)
  #expect(h.terminal.line == "wmp")
}

@Test @MainActor func sessionPollsActiveSmartFixTargetDuringModifierWait() async {
  let source = "API l;ylfu 16:30"
  let h = SessionHarness(source, method: .keyboard)
  defer {
    h.field.keyboardModifiers = { [] }
    h.close()
  }
  h.range = (h.text as NSString).range(of: source)
  var polls = 0
  var stage = 0
  h.field.keyboardModifiers = {
    stage += 1
    if stage == 1 { return .maskShift }
    if stage == 2, h.session.needsContextValidation {
      h.expectContextCheck()
      h.session.validateContext()
      polls += 1
      let selected = h.range
      h.range = (h.text as NSString).range(of: "16:30")
      h.session.validateContext()
      polls += 1
      h.range = selected
    }
    return []
  }
  let task = h.session.handle(.layout, settings: .init(smartFix: true))
  await task.value
  #expect(polls == 2)
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(h.text == source)
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  #expect(!h.session.needsContextValidation)
}

@Test(arguments: [true, false]) @MainActor
func autoTypingExpiresAfterUnsuccessfulUndo(available: Bool) async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.type("wmp", mode: "Auto")
  let timer = try #require(h.expiry)
  h.available = available
  await h.perform(.undo)
  if available { #expect(h.statuses.last == CommandStatus.noUndo.message) }
  #expect(h.session.needsContextValidation)
  timer.fire()
  #expect(!h.activeWork)
  #expect(!h.session.needsContextValidation)
}

@Test @MainActor func retypeExpiresWhenLayoutInterruptsUndoWarmup() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.type("wmp", mode: "Manual")
  let timer = try #require(h.expiry)
  var warmup: CheckedContinuation<Void, Never>?
  h.prepareTarget = { await withCheckedContinuation { warmup = $0 } }
  let undo = h.session.handle(.undo, settings: .init())
  try await h.waitUntil { warmup != nil }
  h.prepareTarget = {}
  h.clipboard.onCopyAttempt = { timer.fire() }
  let layout = h.session.handle(.layout, settings: .init())
  warmup?.resume()
  await undo.value
  await layout.value
  #expect(h.terminal.events == 0)
  #expect(h.terminal.line == "wmp")
}

@Test @MainActor func autoCandidateExpiresWhilePreparingItsTarget() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.type("wmp ", mode: "Auto")
  let timer = try #require(h.expiry)
  var warmup: CheckedContinuation<Void, Never>?
  h.prepareTarget = { await withCheckedContinuation { warmup = $0 } }
  try await h.waitUntil { warmup != nil }
  timer.fire()
  warmup?.resume()
  try await h.waitUntil { !h.activeWork }
  #expect(!h.session.needsContextValidation)
  #expect(!h.field.replacementStarted)
  #expect(h.text == "wmp ")
}

@Test(arguments: [true, false]) @MainActor
func typingExpiryPreservesNewerUndo(clipboard: Bool) async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.type("wmp", mode: "Auto")
  let timer = try #require(h.expiry)
  if clipboard {
    h.useTerminal("wmp")
    h.clipboard.fallbackSelection = "wmp"
  }
  await h.perform(.layout)
  #expect((clipboard ? h.clipboard.fallbackSelection : h.text) == "ไทย")
  timer.fire()
  h.blocked = nil
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.undone.message)
  #expect((clipboard ? h.clipboard.fallbackSelection : h.text) == "wmp")
}

@Test @MainActor func retypeExpiresWhileCheckingForSelection() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  let timer = try #require(h.expiry)
  h.clipboard.onCopyAttempt = { timer.fire() }
  await h.perform(.layout)
  #expect(h.terminal.events == 0)
}

@Test(arguments: [false, true]) @MainActor
func retypeExpiresDuringCopyWithUndoQueued(selection: Bool) async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  if selection { h.clipboard.fallbackSelection = "l;ylfu" }
  let timer = try #require(h.expiry)
  var undo: Task<Void, Never>?
  h.clipboard.onCopyAttempt = { [unowned h] in
    undo = h.session.handle(.undo, settings: .init())
    #expect(timer.isValid)
    timer.fire()
  }
  await h.perform(.layout)
  let queued = try #require(undo)
  await queued.value
  #expect(h.terminal.events == 0)
  #expect(h.terminal.line == "wmp")
  #expect(h.clipboard.pastedText == (selection ? ["สวัสดี"] : []))
  #expect(h.statuses.last == (selection ? CommandStatus.undone : .noUndo).message)
}

@Test(arguments: [false, true]) @MainActor
func retypeStopsForSameAppInputAfterFirstDeletion(typing: Bool) async {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.terminal.onKeyDown = { [unowned h] in
    guard h.terminal.events == 1 else { return }
    #expect(h.terminal.line == "wm")
    if typing {
      h.terminal.line += "x"
      h.session.typed("x", layout: .english, mode: "Manual")
    } else {
      h.terminal.line = "safe"
      h.session.contextChanged()
    }
  }
  await h.perform(.layout)
  #expect(h.terminal.events == 2)
  #expect(h.terminal.keyUps == [51])
  #expect(h.terminal.line == (typing ? "wmx" : "safe"))
  #expect(h.terminal.keyboard == nil)
  #expect(h.statuses.isEmpty)
  #expect(h.seenNotices == (typing ? [CommandStatus.unverified.message] : []))
  if typing {
    await h.perform(.layout)
    #expect(h.terminal.line == "wmป")
  }
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

@Test(arguments: [1, 7, 11], [false, true]) @MainActor
func retypeWarnsOnceWhenTypingInterruptsASubmittedEdit(event: Int, hidden: Bool) async throws {
  let h = SessionHarness("")
  defer { h.close() }
  if hidden { h.hiddenNotices = [.layout] }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  var lastKey: Timer?
  h.terminal.onKeyDown = { [unowned h] in
    guard h.terminal.events == event else { return }
    for key in ["x", "y"] {
      h.terminal.line += key
      h.session.typed(key, layout: .english, mode: "Manual")
    }
    lastKey = h.expiry
  }
  await h.perform(.layout)
  #expect(h.terminal.events == event + 1)
  #expect(h.terminal.keyUps.last == (event == 1 ? 51 : 0))
  #expect(h.terminal.line == (event == 1 ? "wmxy" : event == 7 ? "ไxy" : "ไทยxy"))
  #expect(h.terminal.keyboard == nil)
  #expect(h.seenNotices == [CommandStatus.unverified.message])
  #expect(!h.session.showsUndoNotice)
  #expect(h.counted.isEmpty)
  #expect(h.events.map(\.status) == ["cancelled"])
  let log = String(decoding: try JSONEncoder().encode(h.events), as: UTF8.self)
  #expect(!log.contains("wmp") && !log.contains("ไทย") && !log.contains(h.terminal.line))
  let timer = try #require(lastKey)
  #expect(h.expiry === timer && timer.isValid && h.activeWork)
  timer.fire()
  #expect(!h.activeWork)
}

@Test(arguments: [false, true]) @MainActor
func retypeCancellationBeforeSubmissionStaysQuiet(typing: Bool) async {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.onTargetRead = { [unowned h] in
    guard h.targetReads == 2 else { return }
    if typing {
      h.terminal.line += "x"
      h.session.typed("x", layout: .english, mode: "Manual")
    } else {
      withUnsafeCurrentTask { $0?.cancel() }
    }
  }
  await h.perform(.layout)
  #expect(h.targetReads == 2)
  #expect(h.terminal.events == 0)
  #expect(h.seenNotices.isEmpty && h.counted.isEmpty)
  #expect(h.events.map(\.status) == ["cancelled"])
}

@Test @MainActor func retypeWarnsAfterDirectCancellationOnlyOnce() async {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.terminal.onKeyDown = { withUnsafeCurrentTask { $0?.cancel() } }
  await h.perform(.layout)
  #expect(h.terminal.events == 2 && h.terminal.line == "wm")
  #expect(h.seenNotices == [CommandStatus.unverified.message])
  #expect(h.counted.isEmpty && h.events.map(\.status) == ["cancelled"])
}

@Test(arguments: [false, true], [false, true]) @MainActor
func retypeDoesNotWarnInAnotherAppOrSecureInput(secure: Bool, typing: Bool) async {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.terminal.onKeyDown = { [unowned h] in
    if typing { h.session.typed("x", layout: .english, mode: "Manual") }
    if secure { h.terminal.secureInput = true } else { h.terminal.pid = 7 }
  }
  await h.perform(.layout)
  #expect(h.terminal.events == 2 && h.terminal.line == "wm")
  #expect(h.seenNotices.isEmpty)
  #expect(h.counted == (typing ? [] : ["layout keyboard unverified"]))
  #expect(h.events.map(\.status) == [typing ? "cancelled" : "unverified"])
}

private enum RetypeInterruption: CaseIterable {
  case focus, reset, ineligible, newerCommand, newerNotice, noticeDuringFocusCheck
}

@Test(arguments: RetypeInterruption.allCases) @MainActor
private func retypeWarningCannotOutliveItsTargetOrNotice(interruption: RetypeInterruption) async {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  var next: Task<Void, Never>?
  h.terminal.onKeyDown = { [unowned h] in
    h.session.typed("x", layout: .english, mode: "Manual")
    switch interruption {
    case .focus: h.session.contextChanged()
    case .reset: h.session.invalidate()
    case .ineligible: h.retypes = false
    case .newerCommand:
      h.blocked = nil
      next = h.session.handle(.undo, settings: .init())
    case .newerNotice: h.session.showNotice("newer")
    case .noticeDuringFocusCheck:
      h.onTargetRead = { [unowned h] in h.session.showNotice("newer") }
    }
    if interruption == .focus || interruption == .reset {
      h.session.typed("y", layout: .english, mode: "Manual")
    }
  }
  await h.perform(.layout)
  await next?.value
  #expect(h.terminal.events == 2)
  switch interruption {
  case .newerCommand: #expect(h.seenNotices == [CommandStatus.noUndo.message])
  case .newerNotice, .noticeDuringFocusCheck:
    #expect(h.seenNotices == ["newer"] && h.notice == "newer")
  default: #expect(h.seenNotices.isEmpty)
  }
}

@Test(arguments: [false, true]) @MainActor
func retypeStopsForInputQueuedDuringFinalTargetRead(typing: Bool) async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("abcwmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  let input = h.terminal.input
  input.onInvalidate = { [weak h] in h?.session.contextChanged() }
  input.onTyping = { [weak h] text, layout, mode in
    h?.session.typed(text, layout: layout, mode: mode)
  }
  let key = try #require(
    CGEvent(keyboardEventSource: nil, virtualKey: typing ? 7 : 123, keyDown: true))
  key.flags = []
  h.onTargetRead = { [unowned h] in
    guard h.targetReads == 2 else { return }
    #expect(input.handle(.keyDown, key) != nil)
    // The terminal has already handled X or Left while the tap delivery waits for main.
    h.terminal.line = typing ? "abcwmpx" : "abcwm"
  }
  await h.perform(.layout)
  #expect(h.targetReads == 2)
  #expect(h.terminal.events == 0)
  #expect(h.terminal.line == (typing ? "abcwmpx" : "abcwm"))
  #expect(h.terminal.keyboard == nil)
}

@Test @MainActor func retypeForgetsTypingOnSecureCommandPreflight() async {
  let h = SessionHarness("")
  defer { h.close() }
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.blocked = .unavailable
  await h.perform(.layout)
  #expect(!h.activeWork)
  h.useTerminal("abc")
  await h.perform(.layout)
  #expect(h.terminal.events == 0)
  #expect(h.terminal.line == "abc")
}

@Test @MainActor func retypeForgetsTypingAfterUnverifiedAutoWrite() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.field.replacementDelay = .milliseconds(5)
  h.field.corruptsReplacement = true
  h.type("wmp ", mode: "Auto")
  try await h.waitUntil { !h.statuses.isEmpty }
  try #require(h.statuses.last == CommandStatus.unverified.message)
  h.useTerminal(h.text)
  await h.perform(.layout)
  #expect(h.terminal.events == 0)
  #expect(h.terminal.line == h.text)
}

@Test @MainActor func retypeKeepsOnlyNewTypingDuringClipboardCleanup() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("old")
  h.session.typed("old", layout: .english, mode: "Manual")
  h.clipboard.fallbackSelection = "wmp"
  let paste = h.session.handle(.layout, settings: .init())
  try await h.waitUntil { !h.clipboard.pastedText.isEmpty }
  h.clipboard.fallbackSelection = nil
  h.terminal.line = "ไทยwmp"
  h.session.typed("wmp", layout: .english, mode: "Manual")
  await paste.value
  await h.perform(.layout)
  #expect(h.terminal.line == "ไทยไทย")
}

@Test @MainActor func theContextCheckRunsOnlyWhileSomethingNeedsIt() async {
  let h = SessionHarness("ก่อน wmp")
  defer { h.close() }
  #expect(!h.contextCheck.isRunning)
  h.type("x", mode: "Manual")
  #expect(!h.contextCheck.isRunning)
  h.type("x", mode: "Auto")
  #expect(h.contextCheck.isRunning)
  h.session.invalidate()
  #expect(!h.contextCheck.isRunning)
}

@Test @MainActor func aRepeatingCheckStopsItselfWhenNothingNeedsIt() async throws {
  var needed = false
  var checks = 0
  let check = RepeatingCheck(
    every: 0.01, while: { needed },
    check: {
      checks += 1
      if checks == 3 { needed = false }
    })
  defer { check.stop() }
  check.update()
  #expect(!check.isRunning)
  needed = true
  check.update()
  check.update()
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while check.isRunning, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(!check.isRunning && checks == 3)
  // The second update must not have left a timer behind.
  try await Task.sleep(for: .milliseconds(50))
  #expect(checks == 3)
  needed = true
  check.update()
  #expect(check.isRunning)
}

@Test @MainActor func aRepeatingCheckEndsItsTimerWhenItsOwnerIsGone() async throws {
  weak var timer: Timer?
  var checks = 0
  do {
    let check = RepeatingCheck(every: 0.01, while: { true }, check: { checks += 1 })
    check.update()
    timer = check.timer
    #expect(timer?.isValid == true)
  }
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while timer?.isValid == true, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(timer?.isValid != true && checks == 0)
}

@Test @MainActor func sessionPollsOnlyForVisibleUndoOrActiveTyping() async {
  let h = SessionHarness("ก่อน wmp")
  defer { h.close() }
  #expect(!h.session.needsContextValidation)
  await h.perform(.layout)
  #expect(!h.session.showsUndoNotice)
  #expect(!h.session.needsContextValidation)
  h.type("x", mode: "Auto")
  #expect(h.session.needsContextValidation)
  h.session.invalidate()
  #expect(!h.session.needsContextValidation)
}

@Test @MainActor func sessionExpiryClearsUndoWithoutAWindow() async throws {
  let h = SessionHarness("wmp")
  defer { h.close() }
  await h.perform(.layout)
  let first = try #require(h.expiry)
  first.fire()
  #expect(h.notice == nil)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message && h.text == "ไทย")
  let second = try #require(h.expiry)
  h.session.invalidate()
  #expect(!second.isValid)
}

@Test(arguments: [ShortcutAction.quickActions, .rewrite, .translation]) @MainActor
func shortcutsWithoutASelectionOfferPasteWithoutProbingTheClipboard(action: ShortcutAction) async {
  let h = SessionHarness("private unselected text") { _, _, _ in
    Issue.record("Opening Quick Actions must not generate text")
    return "unexpected"
  }
  defer { h.close() }
  h.allowsClipboardFallback = true
  await h.session.handle(action, invocation: .shortcut).value
  #expect(h.quickActions?.action == action)
  #expect(h.quickActions?.selection == nil)
  #expect(h.counted.isEmpty && h.notice == nil && h.clipboard.copies == 0)
  h.quickActions = nil
  h.allowsClipboardFallback = false
  h.blocked = .unavailable
  await h.session.handle(action, invocation: .shortcut).value
  #expect(h.quickActions == nil && h.clipboard.copies == 0)
  h.blocked = nil
  h.hasSelection = true
  await h.session.handle(action, invocation: .shortcut).value
  #expect(h.quickActions == nil)
}

@Test @MainActor func openingQuickActionsCancelsPendingAutoCorrection() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.type("wmp ", mode: "Auto")
  await h.perform(.quickActions)
  try await Task.sleep(for: .milliseconds(310))
  #expect(h.text == "wmp " && h.quickActions?.action == .quickActions)
  #expect(h.counted.isEmpty && !h.session.openingQuickActions)
}

@Test @MainActor func directShortcutReleasesPasteAsSoonAsSelectionGenerationStarts() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("hello") { _, _, _ in
    await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.hiddenNotices = [.translation]
  h.range = NSRange(location: 0, length: 5)
  let work = h.session.handle(.translation, invocation: .shortcut)
  #expect(h.session.openingQuickActions)
  try await h.waitUntil { reply != nil }
  #expect(!h.session.openingQuickActions && h.quickActions == nil)
  reply?.resume(returning: "สวัสดี")
  await work.value
  #expect(h.text == "hello" && h.aiResult?.text == "สวัสดี")
}

@Test @MainActor func quickActionsRevalidatesTheOriginalSelectionBeforeRunning() async throws {
  var generated: [String] = []
  let h = SessionHarness("same same") { _, input, _ in
    generated.append(input)
    return "rewritten"
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 4)
  await h.perform(.quickActions)
  let choice = try #require(h.quickActions?.selection)
  #expect(choice.text == "same" && generated.isEmpty)
  h.range = NSRange(location: 5, length: 4)
  await h.session.handle(.rewrite, invocation: .choice(choice)).value
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(generated.isEmpty && h.text == "same same")
  await h.perform(.quickActions)
  let current = try #require(h.quickActions?.selection)
  await h.session.handle(.rewrite, invocation: .choice(current)).value
  #expect(generated == ["same"] && h.text == "same rewritten")
  await h.perform(.undo)
  #expect(h.text == "same same")
}

@Test @MainActor func quickActionsNeverUpgradesAnOriginallyReadOnlySelection() async throws {
  let h = SessionHarness("hello") { _, _, _ in "สวัสดี" }
  defer { h.close() }
  h.readableSelection = "hello"
  await h.perform(.quickActions)
  let choice = try #require(h.quickActions?.selection)
  #expect(choice.writable == nil)
  h.range = NSRange(location: 0, length: 5)
  await h.session.handle(.translation, invocation: .choice(choice)).value
  #expect(h.aiResult?.text == "สวัสดี" && h.aiResult?.canReplace == false)
  #expect(h.text == "hello" && h.clipboard.copies == 0)
}

@Test @MainActor func sessionOwnsPresentationTimeoutsAndCancelsOlderHides() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  await h.perform(.translation)
  #expect(h.notice == CommandStatus.noSelection.message)
  try await Task.sleep(for: .milliseconds(1100))
  await h.perform(.layout)
  let latest = h.notice
  #expect(latest == CommandStatus.nothingToConvert.message)
  try await Task.sleep(for: .milliseconds(1100))
  #expect(h.notice == latest)
  h.session.showNotice("Done", .done)
  try await h.waitUntil { h.notice == nil }
}

@Test @MainActor func longerProblemsStayReadableUntilTypingOrNewerMessages() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  let problem = CommandStatus.unverified.message
  h.session.showNotice(problem)
  try await Task.sleep(for: .milliseconds(2300))
  #expect(h.notice == problem)

  // Past the first two seconds, the next key gives the space back to the text.
  h.type("x", mode: "Manual")
  try await h.waitUntil { h.notice == nil }

  // A warning caused by typing still gets those two seconds while the user keeps going.
  h.session.showNotice(problem)
  for _ in 0..<3 { h.type("x", mode: "Manual") }
  try await Task.sleep(for: .milliseconds(1500))
  #expect(h.notice == problem)
  try await Task.sleep(for: .milliseconds(800))
  #expect(h.notice == nil)

  // The timer of a long message must not hide or outlive the one that replaced it.
  h.session.showNotice(problem)
  h.session.showNotice("Done", .done)
  #expect(h.notice == "Done")
  try await h.waitUntil { h.notice == nil }
  h.session.showNotice(problem)
  h.session.contextChanged()
  #expect(h.notice == nil)
}

@Test @MainActor func everyFailureMessageGetsTimeToBeRead() {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  let failures: [CommandStatus] = [
    .unavailable, .noSelection, .nothingToConvert, .unconvertibleSelection, .noInsertionPoint,
    .keyboardElsewhere, .terminalMarks, .stale, .failed, .undeterminedLanguage,
    .translationUnsupported,
    .translationMismatch,
    .alreadyInTargetLanguage, .preparingLanguages, .aiUnavailable, .modelUnavailable,
    .modelFailed, .modelInputTooLong, .undoTextChanged, .unverified, .clipboardProtected,
    .lineBelow, .lineUnclear, .singleLineOnly, .caretElsewhere, .noFieldAnswer,
  ]
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    for status in failures {
      let text = status.message
      let time = NoticeKind.problem.readingTime(text)
      #expect(time >= .seconds(4) && time <= .seconds(10))
      // No faster than 20 characters a second, after a second to find the message.
      #expect(time >= .seconds(1 + Double(text.count) / 20), "\(text)")
      #expect(time > NoticeKind.done.readingTime(text))
    }
    let done = S.undoHint(CommandStatus.replaced.message, "⌃⌥⌘6")
    #expect(NoticeKind.undoable.readingTime(done) < .seconds(4))
  }
}

@Test(arguments: [ReplacementMethod.clipboardFree, .keyboard]) @MainActor
func sessionAnnouncesAPrimaryKeyThatFixedMoreThanTheLastWordSpan(method: ReplacementMethod)
  async
{
  let original = "hello l;ylfu 8iy["
  let h = SessionHarness(original, method: method)
  defer { h.close() }
  await h.perform(.layout)
  #expect(h.text == "hello สวัสดี ครับ")
  #expect(h.keyboard == KeyboardLayout.thai.rawValue)
  #expect(
    h.notice
      == S.undoHint(CommandStatus.replaced.message, Preferences.shortcut(.layout).title))
  await h.perform(.undo)
  #expect(h.text == original && h.keyboard == KeyboardLayout.english.rawValue)
}

@Test(arguments: [ReplacementMethod.clipboardFree, .keyboard]) @MainActor
func sessionKeepsUndoThroughInputFocusAndModeChanges(method: ReplacementMethod) async {
  let h = SessionHarness("ก่อน wmp", method: method)
  defer { h.close() }
  await h.perform(.layout)
  #expect(h.text == "ก่อน ไทย")
  let refreshes = h.refreshes
  h.type(" ต่อ", mode: "Auto")
  h.session.contextChanged()
  h.session.contextChanged()
  #expect(h.refreshes == refreshes && h.deferredRefreshes == 2)
  await h.perform(.undo)
  #expect(h.text == "ก่อน wmp ต่อ" && h.keyboard == KeyboardLayout.english.rawValue)
  #expect(h.statuses.last == CommandStatus.undone.message)
}

@Test func usageCountsIncludeQuickActionsAndLegacyCommandsInAppTotals() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  defaults.set(
    [
      "createPrompt|standard|old.editor|resultReady": 2,
      "selectionLayout|keyboard|old.editor|replaced": 1,
      "accept|keyboard|old.editor|undone": 1,
      "removed|keyboard|old.editor|cancelled": 4,
    ], forKey: UsageCount.countsKey)
  UsageCount.record(
    action: .quickActions, method: .keyboard, bundle: "test.chat", status: .noSelection,
    defaults: defaults)
  let result = UsageCount.summary(defaults: defaults)
  #expect(result.commands == [.quickActions: 1, .other: 2, .layout: 1, .undo: 1])
  #expect(result.apps == ["old.editor": 4, "test.chat": 1] && result.failures == 1)
  #expect(result.apps.values.reduce(0, +) == result.commands.values.reduce(0, +))
}

@Test func usageRecordPreservesCurrentAndLegacyCountsWhenOneValueIsMalformed() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let stored: [String: Any] = [
    "rewrite|keyboard|test.editor|replaced": 2,
    "translation|keyboard|test.editor|failed": 3,
    "createPrompt|standard|old.editor|resultReady": 4,
    "removed|keyboard|old.editor|cancelled": 5,
    "layout|keyboard|test.editor|replaced": "invalid",
    "auto|keyboard|test.editor|replaced": -1,
  ]
  defaults.set(stored, forKey: UsageCount.countsKey)
  defaults.set("2025-02-01", forKey: UsageCount.sinceKey)

  UsageCount.record(
    action: .rewrite, method: .keyboard, bundle: "test.editor", status: .replaced,
    defaults: defaults)

  let counts = defaults.dictionary(forKey: UsageCount.countsKey) as? [String: Int]
  #expect(
    counts == [
      "rewrite|keyboard|test.editor|replaced": 3,
      "translation|keyboard|test.editor|failed": 3,
      "createPrompt|standard|old.editor|resultReady": 4,
      "removed|keyboard|old.editor|cancelled": 5,
    ])
  #expect(defaults.string(forKey: UsageCount.sinceKey) == "2025-02-01")
}

@Test func usageRecordMovesOnePreviewWhenAnUnrelatedValueIsMalformed() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let preview = "rewrite|keyboard|test.editor|resultReady"
  let replaced = "rewrite|keyboard|test.editor|replaced"
  let stored: [String: Any] = [preview: 2, replaced: 3, "broken": "invalid"]
  defaults.set(stored, forKey: UsageCount.countsKey)

  UsageCount.record(
    action: .rewrite, method: .keyboard, bundle: "test.editor", status: .replaced,
    defaults: defaults, applyingPreview: true)

  let counts = defaults.dictionary(forKey: UsageCount.countsKey) as? [String: Int]
  #expect(counts == [preview: 1, replaced: 4])
}

@Test func usageRecordRecoversAMalformedOutcomeButRequiresAValidPreview() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let preview = "rewrite|keyboard|test.editor|resultReady"
  let replaced = "rewrite|keyboard|test.editor|replaced"
  func apply() {
    UsageCount.record(
      action: .rewrite, method: .keyboard, bundle: "test.editor", status: .replaced,
      defaults: defaults, applyingPreview: true)
  }

  let invalid: [String: Any] = [preview: "invalid", replaced: 3]
  defaults.set(invalid, forKey: UsageCount.countsKey)
  apply()
  let unchanged = defaults.dictionary(forKey: UsageCount.countsKey)
  #expect(unchanged?[preview] as? String == "invalid")
  #expect(unchanged?[replaced] as? Int == 3)
  #expect(defaults.object(forKey: UsageCount.sinceKey) == nil)

  for value: Any in ["invalid", 0, -2] {
    defaults.set([preview: 2, replaced: value], forKey: UsageCount.countsKey)
    apply()
    let counts = defaults.dictionary(forKey: UsageCount.countsKey) as? [String: Int]
    #expect(counts == [preview: 1, replaced: 1])
  }
}

@Test func usageRecordStartsNegativeCountsAtZeroAndCapsAtIntMax() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let replaced = "rewrite|keyboard|test.editor|replaced"

  for (initial, expected) in [(-2, 1), (Int.max, Int.max)] {
    defaults.set([replaced: initial], forKey: UsageCount.countsKey)
    UsageCount.record(
      action: .rewrite, method: .keyboard, bundle: "test.editor", status: .replaced,
      defaults: defaults)
    let counts = defaults.dictionary(forKey: UsageCount.countsKey) as? [String: Int]
    #expect(counts == [replaced: expected])
  }

  let full = [replaced: Int.max, "rewrite|keyboard|test.editor|resultReady": 1]
  defaults.set(full, forKey: UsageCount.countsKey)
  UsageCount.record(
    action: .rewrite, method: .keyboard, bundle: "test.editor", status: .replaced,
    defaults: defaults, applyingPreview: true)
  #expect(defaults.dictionary(forKey: UsageCount.countsKey) as? [String: Int] == full)

  defaults.set(
    [
      "rewrite|keyboard|test.editor|failed": Int.max,
      "rewrite|standard|test.editor|failed": 1,
      "translation|standard|test.chat|replaced": 2,
    ], forKey: UsageCount.countsKey)
  let totals = UsageCount.summary(defaults: defaults)
  #expect(totals.commands == [.rewrite: Int.max, .translation: 2])
  #expect(totals.apps == ["test.editor": Int.max, "test.chat": 2])
  #expect(totals.failures == Int.max && totals.canReset)
}

@Test func usageRecordLeavesMalformedStorageUntouchedOnCancellationOrMissingPreview() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let original = ["broken": "invalid"]
  defaults.set(original, forKey: UsageCount.countsKey)

  for status in [CommandStatus.cancelled, .replaced] {
    UsageCount.record(
      action: .rewrite, method: .keyboard, bundle: "test.editor", status: status,
      defaults: defaults, applyingPreview: status == .replaced)
    #expect(defaults.dictionary(forKey: UsageCount.countsKey) as? [String: String] == original)
    #expect(defaults.object(forKey: UsageCount.sinceKey) == nil)
  }
}

@Test @MainActor func usageCountsPreviewThenReplaceOnceAndResetPreservesSettings() async throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let h = SessionHarness("please help") { _, _, _ in "Please help." }
  defer { h.close() }
  h.usageDefaults = defaults
  h.resultMode = .suggestFirst
  h.field.selectText("please help")
  await h.perform(.rewrite)
  #expect(UsageCount.summary(defaults: defaults).commands[.rewrite] == 1)
  await h.session.replaceAIResult()
  #expect(h.text == "Please help.")
  await h.perform(.undo)
  UsageCount.record(
    action: nil, method: .keyboard, bundle: "test.chat", status: .unverified,
    defaults: defaults)
  let result = UsageCount.summary(defaults: defaults)
  #expect(result.commands == [.rewrite: 1, .undo: 1, .auto: 1])
  #expect(result.apps == ["unknown": 2, "test.chat": 1] && result.failures == 1)
  #expect(result.since != nil)
  Preferences.setAutoMode(true, defaults: defaults)
  UsageCount.reset(defaults: defaults)
  #expect(UsageCount.summary(defaults: defaults).commands.isEmpty)
  #expect(UsageCount.summary(defaults: defaults).since == nil)
  #expect(Preferences.mode(defaults: defaults) == "Auto")
}

@Test @MainActor func usageIgnoresProviderCancellationBeforeTheFirstAttempt() async throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let h = SessionHarness("hello") { _, _, _ in throw CancellationError() }
  defer { h.close() }
  h.usageDefaults = defaults
  h.sourceBundle = "test.editor"
  h.field.selectText("hello")
  await h.perform(.translation)
  #expect(h.events.last?.status == "cancelled")
  #expect(defaults.dictionary(forKey: UsageCount.countsKey) == nil)
  #expect(UsageCount.summary(defaults: defaults).since == nil)
}

@Test func usageCanResetLegacyCancellationsWithoutCountingThem() throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  defaults.set(["translation|keyboard|test.editor|cancelled": 2], forKey: UsageCount.countsKey)
  let totals = UsageCount.summary(defaults: defaults)
  #expect(totals.commands.isEmpty && totals.apps.isEmpty && totals.failures == 0)
  #expect(totals.canReset)
  UsageCount.reset(defaults: defaults)
  #expect(!UsageCount.summary(defaults: defaults).canReset)
}

@Test @MainActor func usageCountsFailedReplaceOnceAcrossRetriesAndReset() async throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  var attempts = 0
  let h = SessionHarness("hello", method: .keyboard) { _, _, _ in
    attempts += 1
    if attempts == 1 { throw CommandStatus.modelFailed }
    return "สวัสดี"
  }
  defer { h.close() }
  h.usageDefaults = defaults
  h.sourceBundle = "test.editor"
  h.field.selectText("hello")
  await h.perform(.translation)
  await h.perform(.translation)
  h.session.copyAIResult()
  await h.perform(.translation)
  h.field.keyboardEvents = { _ in false }
  await h.session.replaceAIResult()
  await h.session.replaceAIResult()
  #expect(h.text == "hello")
  let reopened = try #require(UserDefaults(suiteName: name))
  let totals = UsageCount.summary(defaults: reopened)
  #expect(totals.commands == [.translation: 3])
  #expect(totals.apps == ["test.editor": 3])
  #expect(totals.failures == 2)

  await h.perform(.translation)
  UsageCount.reset(defaults: reopened)
  h.field.useKeyboardTransport()
  await h.session.replaceAIResult()
  #expect(h.text == "สวัสดี")
  #expect(UsageCount.summary(defaults: defaults).commands.isEmpty)
  #expect(UsageCount.summary(defaults: defaults).since == nil)
}

@Test @MainActor func sessionCountsFinishedCommandsInUsageCounts() async {
  let h = SessionHarness("ก่อน wmp")
  defer { h.close() }
  await h.perform(.layout)
  await h.perform(.undo)
  await h.perform(.translation)
  h.blocked = .noInsertionPoint
  await h.perform(.layout)
  #expect(
    h.counted == [
      "layout clipboardFree replaced",
      "undo clipboardFree undone",
      "translation clipboardFree noSelection",
      "layout clipboardFree noInsertionPoint",
    ])
}

private enum LayoutEdit: CaseIterable {
  case countOnly, notified, notificationOnly, afterSubmission
}

@Test(arguments: LayoutEdit.allCases) @MainActor
private func sessionRefusesShiftedIdenticalSource(_ edit: LayoutEdit) async {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  if edit == .notificationOnly { h.field.readCharacterCount = { nil } }
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "wmp"
  h.field.setSelection = { [unowned h] range in
    if edit != .afterSubmission { h.text = "wmp wmp" }
    h.range = range
    if edit == .notified || edit == .notificationOnly {
      h.session.textDidChange(valueChanged: true)
    }
  }
  var posted = 0
  h.field.keyboardEvents = { [unowned h] event in
    posted += 1
    if event.type == .keyDown {
      h.field.insert("ไทย")
      h.session.textDidChange(valueChanged: true)
    }
    return true
  }
  await h.perform(.layout)
  let allowed = edit == .afterSubmission
  #expect(h.text == (allowed ? "ไทย" : "wmp wmp"))
  #expect(posted == (allowed ? 2 : 0))
  #expect(h.clipboard.copies == 0)
  let expected: CommandStatus = allowed ? .replaced : .stale
  #expect(h.statuses.last == expected.message)
  #expect(h.range == NSRange(location: 3, length: 0))
  h.field.insert("x")
  #expect(h.text == (allowed ? "ไทยx" : "wmpx wmp"))
}

@Test(arguments: [true, false], [true, false]) @MainActor
func layoutDetectsCountDriftAfterReadingTheSelectedWord(arrows: Bool, atKey: Bool) async {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "wmp"
  h.field.rejectsSelect = arrows
  let word = NSRange(location: 0, length: 3)
  var observed = 0
  var content = 0
  h.field.readCharacterCount = { [unowned h] in
    if h.range == word, h.text == "wmp" {
      h.field.onContextRead = { [unowned h] in
        observed += 1
        guard observed == (atKey ? 2 : 1) else { return }
        h.field.onContextRead = {}
        h.text = "wmp wmp"
        h.range = word
      }
    }
    return h.text.utf16.count
  }
  h.field.keyboardEvents = { [unowned h] event in
    guard event.type == .keyDown else { return true }
    switch event.getIntegerValueField(.keyboardEventKeycode) {
    case 123: h.field.view.moveLeftAndModifySelection(nil)
    case 124: h.field.view.moveRight(nil)
    default:
      content += 1
      h.field.insert("ไทย")
    }
    return true
  }
  await h.perform(.layout)
  #expect(observed == (atKey ? 2 : 1))
  #expect(content == 0)
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(h.clipboard.copies == 0)
  #expect(h.text == "wmp wmp")
  #expect(h.range == word.endCaret)
  h.field.insert("x")
  #expect(h.text == "wmpx wmp")
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

private enum PreparationChange: CaseIterable {
  case stable, releasingShift, beforeAX, refusedAX, firstArrow, afterSelection, finalCount
}

@Test(arguments: PreparationChange.allCases) @MainActor
private func layoutChecksRevisionBeforePreparingTheSelection(_ change: PreparationChange) async {
  let h = SessionHarness("wmp abc", method: .keyboard)
  defer { h.close() }
  let word = NSRange(location: 0, length: 3)
  h.range = word.endCaret
  h.useClipboardWithoutFocus("wmp")
  var notified = false
  let revise = { [unowned h] in
    let range = h.range
    h.text = "wmp wmp"
    h.range = range
    h.session.textDidChange(valueChanged: true)
    notified = true
  }
  if change == .beforeAX {
    h.field.axRefusal = .selectedText
    h.field.readCharacterCount = {
      if !notified { revise() }
      return 7
    }
  }
  if change == .finalCount {
    var checks = 0
    h.field.readCharacterCount = { [unowned h] in
      if h.range == word {
        checks += 1
        if checks == 2 { revise() }
      }
      return 7
    }
  }
  var polls = 0
  h.field.keyboardModifiers = {
    polls += 1
    if polls == 1 { return .maskShift }
    if polls == 2 && change == .releasingShift { revise() }
    return polls > 2 && change == .releasingShift ? .maskShift : []
  }
  h.field.rejectsSelect = true
  var requests = 0
  h.field.beforeSelect = { range in
    if range == word {
      requests += 1
      if change == .refusedAX { revise() }
    }
  }
  var keys: [Int64] = []
  h.field.keyboardEvents = { [unowned h] event in
    guard event.type == .keyDown else { return true }
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    keys.append(code)
    switch code {
    case 123:
      h.field.view.moveLeftAndModifySelection(nil)
      if change == .firstArrow && keys.count == 1 || change == .afterSelection && h.range == word {
        revise()
      }
    case 124: h.field.view.moveRight(nil)
    default: h.field.insert("ไทย")
    }
    return true
  }
  await h.perform(.layout)
  #expect(notified == (change != .stable))
  if change == .beforeAX { #expect(polls == 0) }
  #expect(requests == (change == .releasingShift || change == .beforeAX ? 0 : 1))
  #expect(!h.field.replacementStarted)
  switch change {
  case .stable: #expect(keys == [123, 123, 123, 0])
  case .firstArrow: #expect(keys == [123, 124])
  case .afterSelection, .finalCount: #expect(keys == [123, 123, 123, 124])
  default: #expect(keys.isEmpty)
  }
  #expect(h.clipboard.postedFlags.isEmpty)
  #expect(h.range == word.endCaret)
  #expect(h.statuses.last == (change == .stable ? CommandStatus.replaced : .stale).message)
  #expect(h.keyboard == (change == .stable ? KeyboardLayout.thai : .english).rawValue)
  h.field.insert("x")
  #expect(h.text == (change == .stable ? "ไทยx abc" : "wmpx wmp"))
  if change != .stable {
    await h.perform(.undo)
    #expect(h.statuses.last == CommandStatus.noUndo.message)
  }
}

private enum InitialRead: CaseIterable {
  case moved, rebound, changedOrigin, notified, unreadable, beforeCopy, afterCopy, beforePaste
  case rangeRebound
}

@Test(arguments: [false, true], InitialRead.allCases) @MainActor
private func layoutBindsFallbackToTheFirstContext(selected: Bool, read: InitialRead) async {
  let h = SessionHarness("wmp l;ylfu")
  defer { h.close() }
  let initial = NSRange(location: 0, length: 3)
  let original = selected ? initial : initial.endCaret
  let other = NSRange(location: 4, length: 6)
  h.range = original
  h.useClipboardWithoutFocus("wmp")
  h.field.canReadRange = read == .notified || read == .rangeRebound || (read == .moved && !selected)
  var rebounded = false
  h.field.rangeContext = { [unowned h] in
    if read == .rangeRebound && !rebounded {
      rebounded = true
      return TextContext(origin: h.field.origin, selection: other)
    }
    return h.field.context
  }
  let move: @MainActor () -> Void = { [unowned h] in
    h.range = other
    h.clipboard.fallbackSelection = "l;ylfu"
  }
  h.field.afterContextRead = { [unowned h] in
    h.field.afterContextRead = {}
    switch read {
    case .moved: move()
    case .rebound:
      move()
      h.field.afterContextRead = { [unowned h] in
        h.field.afterContextRead = {}
        h.range = original
        h.clipboard.fallbackSelection = "wmp"
        rebounded = true
      }
    case .changedOrigin: h.field.origin = UUID()
    case .notified: h.session.textDidChange(valueChanged: true)
    case .beforeCopy: h.clipboard.pasteboard.onSnapshot = move
    case .afterCopy: h.clipboard.onCopy = move
    case .beforePaste: h.clipboard.pasteboard.onWrite = move
    case .unreadable, .rangeRebound: break
    }
  }
  await h.perform(.layout)
  let allowed = read == .unreadable
  #expect(rebounded == (read == .rebound || read == .rangeRebound))
  #expect(!h.field.replacementStarted && h.text == "wmp l;ylfu")
  #expect(h.clipboard.copies == (allowed || read == .afterCopy || read == .beforePaste ? 1 : 0))
  #expect(h.clipboard.pastedText == (allowed ? ["ไทย"] : []))
  #expect(h.clipboard.keyboardID == (allowed ? KeyboardLayout.thai : .english).rawValue)
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  #expect(h.statuses.last == (allowed ? CommandStatus.replaced : .stale).message)
  await h.perform(.undo)
  #expect(h.statuses.last == (allowed ? CommandStatus.undone : .noUndo).message)
}

/// What can happen while Pim asks macOS where the keyboard is.
private enum DuringTheQuestion: CaseIterable {
  /// The app handles these after Pim has stopped.
  case arrow, letter
  /// The app handled the click already.
  case click
  /// The second one is gone again before Pim puts the caret back.
  case panel, briefPanel
}

private enum WriteWay: CaseIterable {
  case range, selectedText, keys, arrowKeys
}

private enum Rewriting: CaseIterable {
  case layout, repeatedUndo, redo, undo
}

extension SessionHarness {
  fileprivate func use(_ way: WriteWay) {
    switch way {
    case .range, .selectedText:
      field.usesSelectedText = way == .selectedText
      field.axWrite = { [unowned field] in field.view.insertText($1, replacementRange: $0) }
    case .keys, .arrowKeys:
      field.rejectsSelect = way == .arrowKeys
      field.useKeyboardTransport()
    }
  }

  /// Real events through the real queue, as the app wires them.
  fileprivate func connect() -> InputMonitor {
    let input = InputMonitor(
      secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil },
      keyboardID: { KeyboardLayout.english.rawValue })
    input.trackPendingInput(for: commands)
    input.onInvalidate = { [weak self] in self?.session.contextChanged() }
    input.onTyping = { [weak self] in
      self?.session.typed($0, layout: $1, mode: $2, asynchronous: true)
    }
    return input
  }
}

/// Before each write, and before each ⇧← that selects the source, Pim asks where the keyboard is.
/// Whatever comes during any of these questions, the text stays as it was and nothing stays selected.
@Test(arguments: WriteWay.allCases, Rewriting.allCases) @MainActor
private func nothingIsWrittenOnceThePersonMoves(way: WriteWay, rewriting: Rewriting) async throws {
  func run(_ event: DuringTheQuestion?, at moment: Int = 0) async throws -> Int {
    let h = SessionHarness("I said wmp")
    defer { h.close() }
    let input = h.connect()
    h.use(way)
    if rewriting != .layout { await h.perform(.layout) }
    if rewriting == .redo { await h.perform(.layout) }
    let (text, caret) = (h.text, h.range)
    try #require(text == (rewriting == .layout || rewriting == .redo ? "I said wmp" : "I said ไทย"))
    let key = try #require(
      CGEvent(keyboardEventSource: nil, virtualKey: event == .letter ? 7 : 124, keyDown: true))
    key.flags = []
    let click = try #require(
      CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
        mouseButton: .left))
    var questions = 0
    h.field.onKeyboardQuestion = { [unowned h] in
      questions += 1
      guard questions == moment else { return }
      switch event {
      case .arrow, .letter: #expect(input.handle(.keyDown, key) != nil)
      case .click:
        #expect(input.handle(.leftMouseDown, click) != nil)
        h.range = NSRange(location: 0, length: 0)
      case .panel, .briefPanel: h.field.keyboardIsElsewhere = true
      case nil: break
      }
    }
    h.field.afterKeyboardQuestion = { [unowned h] in
      if event == .briefPanel { h.field.keyboardIsElsewhere = false }
    }
    await h.perform(rewriting == .undo ? .undo : .layout)
    guard let event else {
      #expect(h.text != text && h.range.length == 0)
      return questions
    }
    #expect(questions >= moment && h.text == text, "\(event) at question \(moment)")
    #expect(h.range == (event == .click ? NSRange(location: 0, length: 0) : caret))
    #expect(h.statuses.last == CommandStatus.stale.message)
    h.field.onKeyboardQuestion = {}
    h.field.keyboardIsElsewhere = false
    if event == .letter { h.field.insert("x") }
    await drainInputQueue()
    if rewriting == .undo || rewriting == .repeatedUndo {
      await h.perform(.undo)
      #expect(h.text == (event == .letter ? "I said wmpx" : "I said wmp"), "\(event)")
    }
    return questions
  }
  let questions = try await run(nil)
  try #require(questions > 0)
  for event in DuringTheQuestion.allCases {
    for moment in 1...questions { _ = try await run(event, at: moment) }
  }
}

/// A scroll moves no caret, and its momentum can last longer than any command.
@Test(arguments: WriteWay.allCases) @MainActor
private func aScrollDuringTheQuestionStopsNothing(way: WriteWay) async throws {
  let h = SessionHarness("I said wmp")
  defer { h.close() }
  let input = h.connect()
  input.hasActiveSessionWork = true
  input.isWriting = { true }
  h.use(way)
  let wheel = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0))
  var scrolls = 0
  h.field.onKeyboardQuestion = {
    scrolls += 1
    #expect(input.handle(.scrollWheel, wheel) != nil && input.hasPendingInput)
  }
  await h.perform(.layout)
  #expect(scrolls > 0 && h.text == "I said ไทย")
  #expect(h.statuses.last == CommandStatus.replaced.message)
  await drainInputQueue()
}

/// ⇧⌫ and Spotlight at once: the text is out before the panel hides the field.
@Test(arguments: WriteWay.allCases) @MainActor
private func aPanelRightAfterTheWriteKeepsTheResult(way: WriteWay) async {
  let h = SessionHarness("I said wmp")
  defer { h.close() }
  h.use(way)
  if let write = h.field.axWrite {
    h.field.axWrite = { [unowned h] in
      write($0, $1)
      h.field.keyboardIsElsewhere = true
    }
  } else if let post = h.field.keyboardEvents {
    h.field.keyboardEvents = { [unowned h] event in
      defer {
        if event.type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 0 {
          h.field.keyboardIsElsewhere = true
        }
      }
      return post(event)
    }
  }
  await h.perform(.layout)
  #expect(h.field.keyboardIsElsewhere && h.text == "I said ไทย")
  #expect(h.statuses.last == CommandStatus.replaced.message)
  #expect(h.keyboard == KeyboardLayout.thai.rawValue)
  h.field.keyboardIsElsewhere = false
  h.use(way)
  await h.perform(.undo)
  #expect(h.text == "I said wmp")
}

/// The same gap before a posted key. The clipboard must not get a second try either.
@Test(arguments: [false, true]) @MainActor
func aLetterDuringTheFocusQuestionStopsThePostedText(selected: Bool) async {
  let h = SessionHarness("I said wmp", method: .keyboard)
  defer { h.close() }
  if selected { h.field.selectText("wmp") }
  h.useClipboardWithoutFocus("wmp")
  let before = h.field.view.selectedRange()
  var waiting = 0
  h.commands.pendingTypingUnits = { waiting }
  h.field.canDispatch = { _ in
    waiting = 1
    return true
  }
  var posted = 0
  h.field.keyboardEvents = { _ in
    posted += 1
    return true
  }
  await h.perform(.layout)
  #expect(waiting == 1 && posted == 0)
  #expect(h.text == "I said wmp" && h.field.view.selectedRange() == before)
  #expect(h.clipboard.copies == 0 && h.clipboard.pastedText.isEmpty)
  #expect(h.statuses.last == CommandStatus.stale.message)
}

/// The app refuses the direct write while a letter waits. That is no reason to try another way.
@Test @MainActor func aLetterDuringARefusedWriteEndsTheCommand() async {
  let h = SessionHarness("wmp")
  defer { h.close() }
  h.field.selectText("wmp")
  h.useClipboardWithoutFocus("wmp")
  var waiting = 0
  h.commands.pendingTypingUnits = { waiting }
  h.field.beforeWrite = { waiting = 1 }
  h.field.refusesWrite = true
  await h.perform(.layout)
  #expect(waiting == 1 && h.text == "wmp" && h.clipboard.copies == 0)
  #expect(h.statuses.last == CommandStatus.stale.message)
}

private enum DispatchCheck: CaseIterable {
  case secureInput, otherOrigin, background, refusedTransport, refusedUp, stable
}

@Test(arguments: DispatchCheck.allCases) @MainActor
private func layoutKeepsTheNativeDispatchRefusal(_ check: DispatchCheck) async {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  h.field.selectText("wmp")
  h.useClipboardWithoutFocus("wmp")
  let origin = h.field.origin
  let pid = h.clipboard.pid
  var checks = 0
  h.field.canDispatch = { evidence in
    checks += 1
    let interrupted = check == .refusedUp ? checks == 2 : checks == 1
    return evidence.permitsKeyboardPost(
      secureInput: interrupted && check == .secureInput,
      origin: interrupted && check == .otherOrigin ? UUID() : origin, expectedOrigin: origin,
      foregroundPID: interrupted && (check == .background || check == .refusedUp) ? pid + 1 : pid,
      destination: pid)
  }
  var posted = [CGEventType]()
  h.field.keyboardEvents = { [unowned h] event in
    guard check != .refusedTransport else { return false }
    posted.append(event.type)
    if event.type == .keyDown { h.field.insert("ไทย") }
    return true
  }
  await h.perform(.layout)
  let fallback = check == .refusedTransport
  let submitted = check == .stable || check == .refusedUp
  #expect(checks == (submitted ? 2 : 1))
  #expect(posted == (check == .stable ? [.keyDown, .keyUp] : submitted ? [.keyDown] : []))
  #expect(h.text == (submitted ? "ไทย" : "wmp"))
  #expect(h.clipboard.copies == (fallback ? 1 : 0))
  #expect(h.clipboard.pastedText == (fallback ? ["ไทย"] : []))
  #expect(h.clipboard.keyboardID == (fallback ? KeyboardLayout.thai : .english).rawValue)
  #expect(h.keyboard == (check == .stable ? KeyboardLayout.thai : .english).rawValue)
  let status: CommandStatus =
    fallback || check == .stable ? .replaced : check == .refusedUp ? .unverified : .stale
  #expect(h.statuses.last == status.message)
  if check != .stable {
    await h.perform(.undo)
    #expect(h.statuses.last == (fallback ? CommandStatus.undone : .noUndo).message)
  }
}

private enum ModifierWait: CaseIterable {
  case stable, duplicate, shifted, lostCount, noCount, firstCountOnRelease, timeout, cancelled
}

@Test(arguments: [TestField.AXRefusal.range, .selectedText], ModifierWait.allCases) @MainActor
private func layoutKeepsAXEvidenceWhileWaitingForShift(
  _ refusal: TestField.AXRefusal, _ wait: ModifierWait
) async {
  await checkModifierWait(refusal: refusal, wait: wait)
}

@Test(arguments: ModifierWait.allCases) @MainActor
private func layoutKeepsKeyboardEvidenceWhileWaitingForShift(_ wait: ModifierWait) async {
  await checkModifierWait(refusal: nil, wait: wait)
}

@MainActor private func checkModifierWait(refusal: TestField.AXRefusal?, wait: ModifierWait) async {
  let h = SessionHarness(wait == .duplicate ? "wmp wmp" : "wmp", method: .keyboard)
  defer { h.close() }
  h.field.selectText("wmp")
  h.field.axRefusal = refusal
  h.useClipboardWithoutFocus("wmp")
  var polls = 0
  var counts = [Int?]()
  h.field.readCharacterCount = { [unowned h] in
    let missing =
      wait == .noCount || (wait == .firstCountOnRelease && polls < 2)
      || (wait == .lostCount && polls >= 2)
    let count = missing ? nil : h.text.utf16.count
    counts.append(count)
    return count
  }
  h.field.keyboardModifiers = { [unowned h] in
    polls += 1
    if polls == 1 { return .maskShift }
    if polls == 2 {
      if wait == .shifted || wait == .timeout {
        h.text = "wmp wmp"
        h.field.selectText("wmp")
      }
      if wait == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
    }
    return wait == .timeout ? .maskShift : []
  }
  var downs = 0
  h.field.keyboardEvents = { [unowned h] event in
    if event.type == .keyDown {
      downs += 1
      h.field.insert("ไทย")
    }
    return true
  }
  await h.perform(.layout)
  #expect(h.field.replacementStarted == (refusal != nil) && polls >= 2)
  let success = [.stable, .duplicate, .noCount, .firstCountOnRelease].contains(wait)
  #expect(downs == (success ? 1 : 0), "observed counts \(counts)")
  #expect(h.clipboard.postedFlags.isEmpty)
  #expect(h.clipboard.pastedText.isEmpty)
  if success {
    #expect(h.text == (wait == .duplicate ? "ไทย wmp" : "ไทย"))
    #expect(h.statuses.last == CommandStatus.replaced.message)
  } else {
    #expect(h.text == (wait == .shifted || wait == .timeout ? "wmp wmp" : "wmp"))
    #expect(h.range == NSRange(location: 0, length: 3))
    #expect(h.keyboard == KeyboardLayout.english.rawValue)
    if wait == .cancelled {
      #expect(h.statuses.isEmpty)
    } else {
      #expect(h.statuses.last == CommandStatus.stale.message)
    }
  }
  h.field.axRefusal = nil
  h.field.keyboardEvents = nil
  await h.perform(.undo)
  let canVerify = success && wait != .noCount
  #expect(h.statuses.last == (canVerify ? CommandStatus.undone : .noUndo).message)
  if wait == .noCount { #expect(h.text == "ไทย") }
}

private enum SelectionObservation: CaseIterable {
  case handoff, afterWait, afterRead, beforeKey
}

@Test(arguments: SelectionObservation.allCases) @MainActor
private func axRefusalCannotForgetAChangedSelectionBeforeClipboardFallback(
  _ observation: SelectionObservation
) async {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  h.field.selectText("wmp")
  h.field.axRefusal = .range
  h.useClipboardWithoutFocus("wmp")
  var changed = false
  var released = false
  h.field.keyboardModifiers = {
    released = true
    return []
  }
  var countsAfterWait = 0
  var confirmations = 0
  h.field.readCharacterCount = {
    if released { countsAfterWait += 1 }
    return 3
  }
  h.field.onContextRead = { [unowned h] in
    guard h.field.replacementStarted, !changed else { return }
    if countsAfterWait == 2 { confirmations += 1 }
    switch observation {
    case .handoff: break
    case .afterWait: guard released else { return }
    case .afterRead: guard confirmations == 1 else { return }
    case .beforeKey: guard confirmations == 2 else { return }
    }
    changed = true
    h.range = h.range.endCaret
    h.field.afterContextRead = { [unowned h] in
      h.field.afterContextRead = {}
      h.field.selectText("wmp")
    }
  }
  await h.perform(.layout)
  #expect(changed && h.text == "wmp")
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(h.clipboard.postedFlags.isEmpty)
}

@Test(arguments: [true, false], [7, nil]) @MainActor
func refusedWriteKeepsCountEvidenceFromSelectionCleanup(ax: Bool, observed: Int?) async {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  h.useClipboardWithoutFocus("wmp")
  if ax { h.field.axRefusal = .selectedText }
  var rejectedKey = false
  var observedCleanup = false
  h.field.readCharacterCount = { [unowned h] in
    guard !observedCleanup, h.field.replacementStarted || rejectedKey else { return 3 }
    observedCleanup = true
    #expect(h.range == NSRange(location: 0, length: 3))
    // The editor restores its original caret and count before the next transport reads them.
    h.range = h.range.endCaret
    return observed
  }
  h.field.keyboardEvents = { _ in
    rejectedKey = true
    return false
  }
  await h.perform(.layout)
  #expect(observedCleanup)
  #expect(rejectedKey == !ax)
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(h.clipboard.postedFlags.isEmpty)
  #expect(h.text == "wmp" && h.range == NSRange(location: 3, length: 0))
}

private enum CleanupObservation: CaseIterable {
  case unchanged, alreadyRestored, otherCaret, otherSelection, otherOrigin, beforeRestore, settling
}

@Test(arguments: [true, false], CleanupObservation.allCases) @MainActor
private func refusedWriteKeepsContextEvidenceFromSelectionCleanup(
  ax: Bool, observation: CleanupObservation
) async {
  let h = SessionHarness("wmp abc", method: .keyboard)
  defer { h.close() }
  let caret = NSRange(location: 3, length: 0)
  let origin = h.field.origin
  h.range = caret
  h.useClipboardWithoutFocus("wmp")
  if ax { h.field.axRefusal = .selectedText }
  var downs = 0
  h.field.keyboardEvents = { [unowned h] event in
    if event.type == .keyDown {
      downs += 1
      if !ax { return false }
      h.field.insert("ไทย")
    }
    return true
  }
  var reads = 0
  let stable = observation == .unchanged || observation == .alreadyRestored
  h.field.onContextRead = { [unowned h] in
    guard h.field.replacementStarted || downs > 0 else { return }
    reads += 1
    if observation == .settling {
      guard h.range == caret else { return }
    } else {
      guard reads == (observation == .beforeRestore ? 2 : 1) else { return }
    }
    h.field.onContextRead = {}
    if observation == .unchanged { return }
    if !stable { h.text = "wmp wmp" }
    switch observation {
    case .alreadyRestored: h.range = caret
    case .otherSelection: h.range = NSRange(location: 4, length: 3)
    case .otherOrigin:
      h.field.origin = UUID()
      h.range = NSRange(location: 0, length: 3)
    default: h.range = NSRange(location: 7, length: 0)
    }
    // The next read sees the original caret, even after an unrelated selection was observed.
    h.field.afterContextRead = { [unowned h] in
      h.field.afterContextRead = {}
      h.field.origin = origin
      h.range = caret
    }
  }
  await h.perform(.layout)
  #expect(reads > 0)
  #expect(h.field.replacementStarted == ax)
  #expect(downs == (ax && !stable ? 0 : 1))
  #expect(h.clipboard.copies == (!ax && stable ? 1 : 0))
  #expect(h.clipboard.pastedText == (!ax && stable ? ["ไทย"] : []))
  #expect(h.statuses.last == (stable ? CommandStatus.replaced : .stale).message)
  #expect(h.text == (stable ? (ax ? "ไทย abc" : "wmp abc") : "wmp wmp"))
  #expect(h.range == caret)
  if !stable {
    #expect(h.keyboard == KeyboardLayout.english.rawValue)
    await h.perform(.undo)
    #expect(h.statuses.last == CommandStatus.noUndo.message)
  }
}

private enum SelectionInterruptionPoint: CaseIterable {
  case requesting, published, window, windowSelection, firstArrow, arrowOrigin, restoring
  case recoveryArrow, readingSource, readingCleanup
}

@Test(arguments: SelectionInterruptionPoint.allCases) @MainActor
private func layoutStopsAfterAnInterruptedSelectionRequest(
  _ point: SelectionInterruptionPoint
) async {
  let h = SessionHarness("wmp abc", method: .keyboard)
  defer { h.close() }
  let caret = NSRange(location: 3, length: 0)
  let origin = h.field.origin
  h.range = caret
  h.useClipboardWithoutFocus("wmp")
  var interrupted = false
  func interrupt() {
    interrupted = true
    h.text = "wmp wmp"
    if point == .arrowOrigin { h.field.origin = UUID() }
    h.range = point == .window ? NSRange(location: 7, length: 0) : NSRange(location: 4, length: 3)
    h.field.afterContextRead = { [unowned h] in
      h.field.afterContextRead = {}
      h.field.origin = origin
      h.range = caret
    }
  }
  let readingWindow = point == .window || point == .windowSelection
  h.field.rejectsSelect =
    readingWindow || [.firstArrow, .arrowOrigin, .recoveryArrow].contains(point)
  let recovering = [.restoring, .recoveryArrow, .readingCleanup].contains(point)
  var downs = 0
  var arrows = 0
  if point == .readingSource || point == .readingCleanup {
    h.field.rangeContext = { [unowned h] in
      if !interrupted && h.range.length > 0 && (downs > 0) == recovering {
        let selected = h.range
        interrupt()
        h.field.afterContextRead = { [unowned h] in
          h.field.afterContextRead = {}
          h.range = selected
        }
      }
      return h.field.context
    }
  }
  h.field.beforeSelect = { range in
    if point == .requesting || (point == .restoring && range == caret) { interrupt() }
    if readingWindow {
      var reads = 0
      h.field.onContextRead = {
        reads += 1
        if reads == 3 { interrupt() }
      }
    }
  }
  if point == .published { h.field.setSelection = { _ in interrupt() } }
  h.field.keyboardModifiers = {
    if point == .recoveryArrow && downs > 0 { interrupt() }
    return []
  }
  h.field.keyboardEvents = { [unowned h] event in
    guard event.type == .keyDown else { return true }
    switch event.getIntegerValueField(.keyboardEventKeycode) {
    case 123:
      arrows += 1
      if point == .firstArrow || point == .arrowOrigin {
        interrupt()
      } else {
        h.field.view.moveLeftAndModifySelection(nil)
      }
    case 124: h.field.view.moveRight(nil)
    default:
      downs += 1
      if recovering { return false }
      h.field.insert("ไทย")
    }
    return true
  }
  await h.perform(.layout)
  h.field.onContextRead = {}
  h.field.beforeSelect = { _ in }
  h.field.rangeContext = nil
  h.field.setSelection = nil
  h.field.keyboardModifiers = { [] }
  h.field.keyboardEvents = nil
  #expect(interrupted)
  let expectedArrows = point == .firstArrow || point == .arrowOrigin ? 1 : 0
  #expect(arrows == (point == .recoveryArrow ? 3 : expectedArrows))
  #expect(downs == (recovering ? 1 : 0))
  // Here the word is still selected, and the next letter would replace it.
  let isSelected = point == .readingSource || point == .readingCleanup
  #expect(
    h.statuses.last == (isSelected ? CommandStatus.selectionLeft : CommandStatus.stale).message)
  #expect(h.text == "wmp wmp")
  #expect(h.range == (isSelected ? NSRange(location: 0, length: 3) : caret))
  #expect(h.clipboard.postedFlags.isEmpty)
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

@Test @MainActor func layoutNeverRetriesALostAXReply() async {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  h.field.selectText("wmp")
  h.field.axRefusal = .lostReply
  h.useClipboardWithoutFocus("wmp")
  h.field.keyboardModifiers = {
    Issue.record("Ambiguous submission reached keyboard fallback")
    return []
  }
  await h.perform(.layout)
  #expect(h.field.replacementStarted)
  #expect(h.statuses.last == CommandStatus.unverified.message)
  #expect(h.text == "wmp" && h.clipboard.postedFlags.isEmpty)
}

private enum ClipboardStage: CaseIterable {
  case refusedKey, lostCount, snapshot, copied, claimed, notified, changedOrigin, movedSelection
  case differentCopy, cancelled, stable, noCount, firstCountOnKey, firstCountOnRefusal, cancelCopy
}

@Test(arguments: ClipboardStage.allCases) @MainActor
private func layoutKeepsTheSourceUntilClipboardSubmission(_ stage: ClipboardStage) async {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  h.field.selectText("wmp")
  h.useClipboardWithoutFocus(stage == .differentCopy ? "l;ylfu" : "wmp")
  let board = h.clipboard.pasteboard
  #expect(board.writeString("saved"))
  var attempts = 0
  if stage == .firstCountOnKey { h.field.axRefusal = .range }
  h.field.readCharacterCount = { [unowned h] in
    if stage == .firstCountOnKey && !h.field.replacementStarted { return nil }
    if stage == .firstCountOnRefusal && attempts == 0 { return nil }
    if stage == .noCount || (stage == .lostCount && attempts > 0) { return nil }
    return h.text.utf16.count
  }
  let prepend = { [unowned h] in
    h.text = "wmp wmp"
    h.field.selectText("wmp")
  }
  h.field.keyboardEvents = { _ in
    attempts += 1
    if stage == .refusedKey || stage == .firstCountOnKey { prepend() }
    return false
  }
  board.onSnapshot = { [unowned h] in
    if stage == .snapshot || stage == .firstCountOnRefusal { prepend() }
    if stage == .cancelCopy {
      h.clipboard.onPIDRead = { withUnsafeCurrentTask { $0?.cancel() } }
    }
  }
  h.clipboard.onCopy = { [unowned h] in
    switch stage {
    case .copied: prepend()
    case .notified: h.session.textDidChange(valueChanged: true)
    case .changedOrigin: h.field.origin = UUID()
    case .movedSelection: h.range = h.range.endCaret
    default: break
    }
  }
  board.onWrite = {
    if stage == .claimed { prepend() }
    if stage == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
  }
  await h.perform(.layout)
  #expect(attempts == 1)
  let allowed = stage == .stable || stage == .noCount
  let beforeCopy = [
    ClipboardStage.refusedKey, .lostCount, .snapshot, .firstCountOnKey, .firstCountOnRefusal,
    .cancelCopy,
  ].contains(stage)
  #expect(h.clipboard.copies == (beforeCopy ? 0 : 1))
  #expect(h.clipboard.pastedText == (allowed ? ["ไทย"] : []))
  #expect(board.copiedString() == "saved")
  #expect(board.restores == (beforeCopy ? 0 : 1))
  if stage == .cancelled || stage == .cancelCopy {
    #expect(h.statuses.isEmpty)
  } else {
    #expect(h.statuses.last == (allowed ? CommandStatus.replaced : .stale).message)
  }
  await h.perform(.undo)
  #expect(h.statuses.last == (allowed ? CommandStatus.undone : .noUndo).message)
}

@Test @MainActor func refusedToggleRetiresChangedHistoryWithoutTryingTheClipboard() async {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  await h.perform(.layout)
  #expect(h.text == "ไทย")
  h.field.axRefusal = .range
  h.useClipboardWithoutFocus("ไทย")
  var polls = 0
  h.field.keyboardModifiers = { [unowned h] in
    polls += 1
    if polls == 1 { return .maskShift }
    h.text = "ไทย ไทย"
    h.range = NSRange(location: 3, length: 0)
    return []
  }
  await h.perform(.layout)
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(h.text == "ไทย ไทย" && h.clipboard.postedFlags.isEmpty)
  h.field.axRefusal = nil
  h.field.keyboardModifiers = { [] }
  h.text = "ไทย"
  h.range = NSRange(location: 3, length: 0)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.text == "ไทย")
}

private enum RefusalChange: CaseIterable {
  case selection, origin, source, unchanged
}

@Test(arguments: RefusalChange.allCases) @MainActor
private func refusedLayoutRevalidatesTheSourceAfterReadingTheCount(_ change: RefusalChange) async {
  let h = SessionHarness("wmp l;ylfu", method: .keyboard)
  defer { h.close() }
  h.field.selectText("wmp")
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "wmp"
  h.field.keyboardModifiers = { .maskShift }
  h.field.readCharacterCount = { [unowned h] in
    switch change {
    case .selection:
      h.field.selectText("l;ylfu")
      h.clipboard.fallbackSelection = "l;ylfu"
    case .origin: h.field.origin = UUID()
    case .source:
      h.text = "abc l;ylfu"
      h.field.selectText("abc")
    case .unchanged: break
    }
    return 10
  }
  await h.perform(.layout)
  #expect(h.clipboard.copies == (change == .unchanged ? 1 : 0))
  #expect(h.clipboard.pastedText == (change == .unchanged ? ["ไทย"] : []))
  let expected: CommandStatus = change == .unchanged ? .replaced : .stale
  #expect(h.statuses.last == expected.message)
}

@Test(arguments: [2, 3, nil]) @MainActor
func contradictoryCharacterCountStopsBeforeClipboardWhileMissingCountFallsBack(later: Int?) async {
  let h = SessionHarness("wmp", method: .keyboard)
  defer { h.close() }
  var counts = 0
  h.field.readCharacterCount = {
    counts += 1
    return counts == 1 ? 2 : later
  }
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "wmp"
  await h.perform(.layout)
  #expect(h.text == "wmp")
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  #expect(h.clipboard.copies == 0)
  #expect(h.clipboard.pastedText.isEmpty)
  #expect(h.clipboard.postedFlags.isEmpty)
  #expect(h.statuses.last == CommandStatus.stale.message)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.clipboard.fallbackSelection == "wmp")
}

@Test @MainActor func missingCountStillAllowsClipboardFallback() async {
  // Missing AX count metadata remains a genuinely AX-hidden field that may use clipboard fallback.
  let missing = SessionHarness("ก่อน wmp", method: .keyboard)
  defer { missing.close() }
  missing.field.readCharacterCount = { nil }
  missing.field.rejectsSelect = true
  missing.field.keyboardEvents = { _ in false }
  missing.allowsClipboardFallback = true
  missing.clipboard.fallbackSelection = "l;ylfu"
  await missing.perform(.layout)
  #expect(missing.clipboard.copies == 1)
  #expect(missing.clipboard.fallbackSelection == "สวัสดี")
  #expect(missing.counted.last == "layout standard replaced")
}

@Test @MainActor
func sessionFallsBackAfterFailureOrUnavailableWhileSkippingNoSelectionAndNothingToConvert() async {
  // Tier 1 returns `.failed` when write fails before starting -> Tier 3 Selection Clipboard Fallback takes over.
  let failed = SessionHarness("ก่อน wmp", method: .clipboardFree)
  defer { failed.close() }
  failed.field.keyboardEvents = { _ in false }
  failed.field.rejectsSelect = true
  failed.allowsClipboardFallback = true
  failed.clipboard.fallbackSelection = "l;ylfu"
  await failed.perform(.layout)
  #expect(failed.clipboard.fallbackSelection == "สวัสดี")
  #expect(failed.clipboard.copies == 1)
  #expect(failed.counted.last == "layout standard replaced")

  // If Tier 3 sees no selection after Tier 1 failed, original `.failed` is preserved.
  failed.clipboard.fallbackSelection = nil
  await failed.perform(.layout)
  #expect(failed.statuses.last == CommandStatus.failed.message)

  // Genuine AX `.noSelection` for `.translation` NEVER fires `⌘C` (avoids copying whole line in editors).
  let aiNoSelection = SessionHarness("ก่อน ", method: .clipboardFree) { _, _, _ in "unused" }
  defer { aiNoSelection.close() }
  aiNoSelection.allowsClipboardFallback = true
  aiNoSelection.clipboard.fallbackSelection = "should not copy"
  await aiNoSelection.perform(.translation)
  #expect(aiNoSelection.statuses.last == CommandStatus.noSelection.message)
  #expect(aiNoSelection.clipboard.copies == 0)

  // Genuine `.nothingToConvert` for `.layout` NEVER fires `⌘C`.
  let nothing = SessionHarness("12345 ", method: .clipboardFree)
  defer { nothing.close() }
  nothing.allowsClipboardFallback = true
  nothing.clipboard.fallbackSelection = "wmp"
  await nothing.perform(.layout)
  #expect(nothing.statuses.last == CommandStatus.nothingToConvert.message)
  #expect(nothing.clipboard.copies == 0)
}

private enum PreflightChange: CaseIterable {
  case stable, moved, otherField, lost, rebound, notified
}

@Test(arguments: [false, true], PreflightChange.allCases) @MainActor
private func layoutChecksTheSelectionSeenByPreflight(readable: Bool, change: PreflightChange) async
{
  let h = SessionHarness("wmp l;ylfu")
  defer { h.close() }
  h.field.selectText("wmp")
  h.field.canReadRange = readable
  h.useClipboardWithoutFocus("wmp")
  h.inspectLayout = { [unowned h] in
    let observed = h.field.context
    h.blocked =
      AppDelegate.commandPlan(
        facts: .init(exposesInsertionPoint: true, writable: true), sourceReadable: { readable }
      ).blocked
    switch change {
    case .stable: break
    case .moved:
      h.field.selectText("l;ylfu")
      h.clipboard.fallbackSelection = "l;ylfu"
    case .otherField: h.field.origin = UUID()
    case .lost, .rebound:
      h.field.protected = true
      if change == .rebound {
        h.field.afterContextRead = { [unowned h] in h.field.protected = false }
      }
    case .notified: h.session.textDidChange(valueChanged: true)
    }
    return observed
  }
  await h.perform(.layout)
  let direct = change == .stable && readable
  let paste = change == .stable && !readable
  #expect(h.field.replacementStarted == direct)
  #expect(h.text == (direct ? "ไทย l;ylfu" : "wmp l;ylfu"))
  #expect(h.clipboard.copies == (paste ? 1 : 0))
  #expect(h.clipboard.pastedText == (paste ? ["ไทย"] : []))
  #expect(h.keyboard == (direct ? KeyboardLayout.thai : .english).rawValue)
  #expect(h.clipboard.keyboardID == (paste ? KeyboardLayout.thai : .english).rawValue)
  #expect(h.statuses.last == (change == .stable ? CommandStatus.replaced : .stale).message)
  await h.perform(.undo)
  #expect(h.statuses.last == (change == .stable ? CommandStatus.undone : .noUndo).message)
}

private enum UnreadableSelection: CaseIterable {
  case stable, beforeCopy, afterCopy, beforePaste, lostContext, otherField, valueChanged
}

@Test(arguments: UnreadableSelection.allCases) @MainActor
private func layoutKeepsUnreadableSelectionThroughClipboardFallback(_ change: UnreadableSelection)
  async
{
  let h = SessionHarness("wmp l;ylfu")
  defer { h.close() }
  h.field.selectText("wmp")
  h.field.canReadRange = false
  h.blocked =
    AppDelegate.commandPlan(
      facts: .init(exposesInsertionPoint: true, writable: true), sourceReadable: { false }
    ).blocked
  h.useClipboardWithoutFocus("wmp")
  let board = h.clipboard.pasteboard
  #expect(board.writeString("previous clipboard"))
  let move: @MainActor () -> Void = { [unowned h] in
    h.field.selectText("l;ylfu")
    h.clipboard.fallbackSelection = "l;ylfu"
    h.session.textDidChange()
  }
  switch change {
  case .stable: break
  case .beforeCopy: board.onSnapshot = move
  case .afterCopy: h.clipboard.onCopy = move
  case .beforePaste: board.onWrite = move
  case .lostContext: h.clipboard.onCopy = { [unowned h] in h.field.protected = true }
  case .otherField: h.clipboard.onCopy = { [unowned h] in h.field.origin = UUID() }
  case .valueChanged:
    h.clipboard.onCopy = { [unowned h] in h.session.textDidChange(valueChanged: true) }
  }
  await h.perform(.layout)
  let allowed = change == .stable
  #expect(h.clipboard.copies == (change == .beforeCopy ? 0 : 1))
  #expect(h.clipboard.pastedText == (allowed ? ["ไทย"] : []))
  #expect(h.clipboard.keyboardID == (allowed ? KeyboardLayout.thai : .english).rawValue)
  #expect(board.copiedString() == "previous clipboard")
  #expect(!h.field.replacementStarted && h.text == "wmp l;ylfu")
  #expect(h.statuses.last == (allowed ? CommandStatus.replaced : .stale).message)
  await h.perform(.undo)
  #expect(h.statuses.last == (allowed ? CommandStatus.undone : .noUndo).message)
}

@Test(arguments: [false, true]) @MainActor
func unreadableLayoutStillUsesClipboardAfterAnEarlierCorrection(hidden: Bool) async {
  let h = SessionHarness("wmp l;ylfu")
  defer { h.close() }
  h.field.selectText("wmp")
  await h.perform(.layout)
  #expect(h.text == "ไทย l;ylfu")
  h.field.selectText("l;ylfu")
  h.field.canReadRange = false
  h.inspectLayout = { [unowned h] in hidden ? nil : h.field.context }
  h.blocked = hidden ? .noInsertionPoint : .unavailable
  h.useClipboardWithoutFocus("l;ylfu")
  await h.perform(.layout)
  #expect(h.clipboard.copies == 1)
  #expect(h.clipboard.pastedText == ["สวัสดี"])
  #expect(h.counted.last == "layout standard replaced")
  // Pim cannot see what a Paste did. Without a cursor the ring already says what to do there.
  #expect(h.pasted == (hidden ? [] : [h.field.origin]))
  await h.perform(.undo)
  #expect(h.clipboard.fallbackSelection == "l;ylfu")
  #expect(h.statuses.last == CommandStatus.undone.message)
}

@Test(
  arguments: [kAXGroupRole, "AXWebArea"], [AXError.failure, .cannotComplete, .invalidUIElement])
@MainActor func unsupportedZeroRangeUsesSelectionClipboard(role: String, countStatus: AXError) async
{
  let h = SessionHarness("")
  defer { h.close() }
  let placeholder = NSRange(location: 0, length: 0)
  let field = AccessibilityText.Field(
    element: AXUIElementCreateApplication(getpid()), app: NSRunningApplication.current,
    role: role, secure: false, enabled: true, selection: placeholder)
  let observed = field.commandSelection(countStatus: countStatus)
  #expect(observed == nil)
  #expect(field.commandSelection(countStatus: .success) == placeholder)
  #expect(field.commandSelection(countStatus: .attributeUnsupported) == placeholder)
  let real = AccessibilityText.Field(
    element: field.element, app: field.app, role: role, secure: false, enabled: true,
    selection: NSRange(location: 0, length: 2))
  #expect(real.commandSelection(countStatus: countStatus) == real.selection)
  let plan = AppDelegate.commandPlan(
    facts: .init(exposesInsertionPoint: observed != nil, writable: false),
    sourceReadable: {
      AccessibilityText.zeroSelectionReadable(
        characterCountStatus: countStatus, characterCount: nil, supportsStringForRange: nil,
        read: { _ in
          Issue.record("Unexpected text read")
          return (.failure, nil)
        })
    })
  let initial = observed.map { TextContext(origin: h.field.origin, selection: $0) }
  h.inspectLayout = { initial }
  h.field.exposesContext = false
  h.blocked = plan.blocked
  h.useClipboardWithoutFocus("l;ylfu")
  await h.perform(.layout)
  #expect(h.clipboard.copies == 1 && h.clipboard.pastedText == ["สวัสดี"])
  #expect(h.counted.last == "layout standard replaced")
}

@Test @MainActor func unreadableWritableFieldGoesStraightToSelectionClipboard() async {
  let h = SessionHarness("")
  defer { h.close() }
  let plan = AppDelegate.commandPlan(
    facts: .init(exposesInsertionPoint: true, writable: true), sourceReadable: { false })
  #expect(plan.blocked == .unavailable)
  h.blocked = plan.blocked
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "l;ylfu"
  await h.perform(.layout)
  #expect(h.clipboard.fallbackSelection == "สวัสดี")
  #expect(h.clipboard.copies == 1)
  #expect(h.activeWork)
  h.session.contextChanged()
  #expect(!h.activeWork)
}

@Test @MainActor func sessionPublishesWorkUntilCommandAndTypingRunEnd() async {
  let h = SessionHarness("wmp")
  defer { h.close() }
  #expect(!h.activeWork)
  let task = h.session.handle(.layout, settings: .init())
  #expect(h.activeWork)
  await task.value
  #expect(!h.activeWork)
  h.type(" ต่อ", mode: "Auto")
  #expect(h.activeWork)
  h.session.invalidate()
  #expect(!h.activeWork)
}

@Test @MainActor func onlyFocusForcesUndoValidationWhenSuccessNoticeIsHidden() async {
  let h = SessionHarness("wmp")
  defer { h.close() }
  await h.perform(.layout)
  #expect(!h.session.showsUndoNotice)
  let reads = h.field.rangeReadCount
  h.session.textDidChange()
  #expect(h.field.rangeReadCount == reads)
  h.session.textDidChange(checkingUndo: true)
  #expect(h.field.rangeReadCount > reads)
}

@Test @MainActor func clipboardPasteStopsWhenOnlyTheSelectionMovesDuringCopy() async {
  let h = SessionHarness("wmp l;ylfu")
  defer { h.close() }
  h.blocked = .unavailable
  h.allowsClipboardFallback = true
  h.field.canReadRange = false
  h.field.selectText("wmp")
  h.clipboard.fallbackSelection = "wmp"
  h.clipboard.onCopy = { [unowned h] in
    h.field.selectText("l;ylfu")
    h.clipboard.fallbackSelection = "l;ylfu"
    h.session.textDidChange()
  }
  await h.perform(.layout)
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(h.clipboard.copies == 1 && h.clipboard.pastedText.isEmpty)
  #expect(h.clipboard.fallbackSelection == "l;ylfu")
  #expect(h.clipboard.keyboardID == KeyboardLayout.english.rawValue)
  #expect(h.clipboard.pasteboard.restores == 1)
  h.blocked = nil
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

@Test(arguments: ["Manual", "Auto"], [true, false]) @MainActor
func verifiedSuffixKeepsOnlyTheOriginalUndoDeadline(mode: String, expire: Bool) async throws {
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  h.field.selectText("private")
  await h.perform(.rewrite)
  let deadline = try #require(h.timers.first)
  let reads = h.field.rangeReadCount
  h.type(" Bob", mode: mode)
  #expect(h.field.rangeReadCount == reads)
  h.session.textDidChange(valueChanged: true)
  #expect(h.field.rangeReadCount == reads + 1)
  try #require(h.text == "Hello Bob" && deadline.isValid)
  if expire { deadline.fire() }
  h.field.replacementStarted = false
  await h.perform(.undo)
  #expect(h.text == (expire ? "Hello Bob" : "private Bob"))
  #expect(h.field.replacementStarted == !expire)
  #expect(h.statuses.last == (expire ? CommandStatus.noUndo : .undone).message)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

@Test @MainActor func queuedUndoCannotRestoreAnUnreportedDraftOverwrite() async throws {
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  h.field.selectText("private")
  await h.perform(.rewrite)
  try #require(h.text == "Hello" && h.session.showsUndoNotice)
  h.field.replacementStarted = false
  h.prepareTarget = { [unowned h] in
    h.prepareTarget = {}
    h.field.selectText("Hello")
    h.field.insert("Hello Bob")
  }
  let first = h.session.handle(.undo, settings: .init())
  let second = h.session.handle(.undo, settings: .init())
  await first.value
  await second.value
  #expect(h.statuses.suffix(2) == [CommandStatus.noUndo.message, CommandStatus.noUndo.message])
  #expect(!h.session.showsUndoNotice && !h.field.replacementStarted)
  #expect(h.text == "Hello Bob" && h.clipboard.pastedText.isEmpty)
}

@Test(arguments: [true, false]) @MainActor
func hiddenUndoCannotReviveWhenANewDraftRecreatesTheResult(overwrite: Bool) async throws {
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  try #require(h.text == "Hello" && !h.session.showsUndoNotice)
  if overwrite { h.field.selectText("Hello") }
  for key in overwrite ? "Hello Bob" : " Bob" {
    h.type(String(key), mode: "Manual")
    h.session.textDidChange(valueChanged: true)
  }
  try #require(h.text == "Hello Bob")
  await h.perform(.undo)
  #expect(h.text == (overwrite ? "Hello Bob" : "private Bob"))
  #expect(h.statuses.last == (overwrite ? CommandStatus.undoTextChanged : .undone).message)
}

@Test(arguments: [
  "value", "selectionFirst", "noNotification", "collapse", "append", "selectOnly", "adjacent",
])
@MainActor func undoAfterSelectingAndPastingAnIdenticalPrefix(change: String) async throws {
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  try #require(h.text == "Hello" && !h.session.showsUndoNotice)
  if change == "adjacent" {
    h.type(" Jane", mode: "Manual")
    h.field.selectText("Jane")
    h.session.textDidChange()
    h.field.insert("Bob")
  } else if change != "append" {
    h.field.selectText("Hello")
    h.session.textDidChange()
  }
  if change == "collapse" {
    h.range = NSRange(location: 5, length: 0)
    h.session.textDidChange()
    h.type(" Bob", mode: "Manual")
  } else if change != "selectOnly" && change != "adjacent" {
    h.session.contextChanged()
    h.field.insert(change == "append" ? " Bob" : "Hello Bob")
    if change == "selectionFirst" { h.session.textDidChange() }
  }
  if change != "noNotification" { h.session.textDidChange(valueChanged: true) }
  let selectedOnly = change == "selectOnly"
  try #require(h.text == (selectedOnly ? "Hello" : "Hello Bob"))
  await h.perform(.undo)
  let replaced = ["value", "selectionFirst", "noNotification", "append", "adjacent"].contains(
    change)
  let expected = selectedOnly ? "private" : "private Bob"
  #expect(h.text == (replaced ? "Hello Bob" : expected))
  #expect(h.statuses.last == (replaced ? CommandStatus.noUndo : .undone).message)
}

@Test(arguments: [true, false], [true, false]) @MainActor
func chooserSelectionGuidesUndoWithoutSelectionNotifications(overlap: Bool, reportsPaste: Bool)
  async throws
{
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  try #require(h.text == "Hello")
  let deadline = try #require(h.timers.first)
  if !overlap {
    h.type(" Jane", mode: "Manual")
    h.field.selectText("Hello")
    // The delayed value notification sees Hello selected before the user moves to Jane.
    h.session.textDidChange(valueChanged: true)
  }
  let selected = overlap ? "Hello" : "Jane"
  h.field.selectText(selected)
  var counts = 0
  h.field.onCountRead = { counts += 1 }
  await h.session.handle(.quickActions, invocation: .shortcut).value
  try #require(h.quickActions?.selection?.writable?.text == selected)
  h.session.dismissAIResult()
  h.session.contextChanged()
  #expect(counts == 2)  // Capture and revalidation only.
  #expect(h.timers.filter(\.isValid) == [deadline])
  h.field.insert(overlap ? "Hello Bob" : "Bob")
  if reportsPaste { h.session.textDidChange(valueChanged: true) }
  try #require(h.text == "Hello Bob")
  await h.perform(.undo)
  // An earlier selection outside the result cannot identify the range used by a later paste.
  #expect(h.text == "Hello Bob")
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

@Test(arguments: ["removed", "truncated", "suffix", "unknown"]) @MainActor
func chooserCountCanDisproveUndoBeyondTheSelection(change: String) async throws {
  let prefix = change == "truncated" ? "🙂" : "Hi"
  let suffix = change == "suffix"
  let h = SessionHarness(prefix + (suffix ? " private Jane" : " private")) { _, _, _ in "Hello" }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  try #require(h.text == prefix + (suffix ? " Hello Jane" : " Hello") && !h.session.showsUndoNotice)

  // No notification reports the intervening programmatic edit.
  h.text = prefix + (suffix ? " Hello Bob" : (change == "truncated" ? " Hell" : " "))
  h.field.selectText(prefix)
  h.field.exposesCount = change != "unknown"
  var counts = 0
  h.field.onCountRead = { counts += 1 }
  await h.session.handle(.quickActions, invocation: .shortcut).value
  let selection = try #require(h.quickActions?.selection)
  #expect(selection.text == prefix)
  #expect((selection.writable != nil) == h.field.exposesCount)
  #expect(counts == (h.field.exposesCount ? 2 : 1))
  h.session.dismissAIResult()
  h.field.exposesCount = true
  h.range = NSRange(location: h.text.utf16.count, length: 0)
  if !suffix { h.field.insert(change == "truncated" ? "o" : "Hello") }
  h.session.textDidChange(valueChanged: true)
  h.field.replacementStarted = false
  await h.perform(.undo)
  let restored = change == "unknown"
  #expect(h.text == prefix + (restored ? " private" : " Hello") + (suffix ? " Bob" : ""))
  #expect(h.field.replacementStarted == restored)
  let status: CommandStatus = restored ? .undone : (suffix ? .noUndo : .undoTextChanged)
  #expect(h.statuses.last == status.message)
}

@Test(arguments: ["poll", "selection", "value", "append", "expiry"]) @MainActor
func undoAfterAReviewSeesTheFieldLengthChangeAndReturn(check: String) async throws {
  let h = SessionHarness("private Jane") { _, source, _ in
    source == "private" ? "Hello" : "answer"
  }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  try #require(h.text == "Hello Jane" && !h.session.showsUndoNotice)
  let deadline = try #require(h.timers.first)
  let append = check == "append" || check == "expiry"
  let selected = append ? "Jane" : "Hello"
  h.resultMode = .suggestFirst
  h.field.selectText(selected)
  await h.perform(.rewrite)
  try #require(h.aiResult?.canReplace == true)

  if append {
    h.range = NSRange(location: 10, length: 0)
    h.type(" Bob", mode: "Manual")
  } else {
    h.field.insert("Hello Bob")
  }
  h.field.selectText(selected)
  let reads = h.field.rangeReadCount
  var contexts = 0
  var counts = 0
  h.field.onContextRead = { contexts += 1 }
  h.field.onCountRead = { counts += 1 }
  if check == "selection" || check == "value" {
    h.session.textDidChange(valueChanged: check == "value")
  } else {
    h.session.validateContext()
    #expect(contexts == 1 && counts == 1 && h.field.rangeReadCount == reads + 1)
  }
  #expect(h.aiResult?.canReplace == false)
  h.session.dismissAIResult()
  #expect(deadline.isValid)
  if check == "expiry" { deadline.fire() }

  if !append {
    h.field.selectText(" Jane")
    h.field.insert("!")
    try #require(h.text == "Hello Bob!" && h.range == NSRange(location: 10, length: 0))
  }
  let beforeUndo = h.text
  h.session.textDidChange(valueChanged: true)
  h.field.replacementStarted = false
  await h.perform(.undo)
  let restored = check == "append"
  #expect(h.field.replacementStarted == restored)
  #expect(h.text == (restored ? "private Jane Bob" : beforeUndo))
  #expect(h.keyboard == KeyboardLayout.english.rawValue)
  #expect(h.statuses.last == (restored ? CommandStatus.undone : .noUndo).message)
}

@Test @MainActor func passiveAIPollSeesAnIntactSelectionInAShortenedField() async throws {
  let h = SessionHarness("private") { _, source, _ in source == "private" ? "Hello" : "answer" }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  try #require(h.text == "Hello")
  h.resultMode = .suggestFirst
  h.field.selectText("Hel")
  await h.perform(.rewrite)
  try #require(h.aiResult?.canReplace == true && !h.session.showsUndoNotice)
  h.text = "Hel"
  h.field.selectText("Hel")
  let reads = h.field.rangeReadCount
  var contexts = 0
  var counts = 0
  h.field.onContextRead = { contexts += 1 }
  h.field.onCountRead = { counts += 1 }
  h.session.validateContext()
  #expect(contexts == 1 && counts == 1 && h.field.rangeReadCount == reads + 1)
  #expect(h.aiResult?.canReplace == false)
  h.session.dismissAIResult()
  h.field.insert("Hello")
  h.session.textDidChange(valueChanged: true)
  h.field.replacementStarted = false
  await h.perform(.undo)
  #expect(h.text == "Hello" && !h.field.replacementStarted)
  #expect(h.statuses.last == CommandStatus.undoTextChanged.message)
}

@Test(arguments: [ShortcutAction.quickActions, .layout], [true, false]) @MainActor
func verifiedSelectionConflictPreventsUndoAfterTheResultReturns(
  action: ShortcutAction, changed: Bool
) async throws {
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  try #require(h.text == "Hello" && !h.session.showsUndoNotice)
  if changed { h.text = "Other" }
  h.field.selectText(h.text)
  h.field.replacementStarted = false
  await h.session.handle(action, settings: .init(smartFix: true), invocation: .shortcut).value
  if action == .quickActions {
    try #require(h.quickActions?.selection?.writable?.text == h.text)
    h.session.dismissAIResult()
  } else {
    try #require(h.statuses.last == CommandStatus.noSmartFix.message)
  }
  try #require(h.range == NSRange(location: 0, length: 5) && !h.field.replacementStarted)
  if changed {
    h.session.contextChanged()
    h.field.insert("Hello")
    h.session.textDidChange(valueChanged: true)
  }
  await h.perform(.undo)
  #expect(h.text == (changed ? "Hello" : "private"))
  #expect(h.statuses.last == (changed ? CommandStatus.undoTextChanged : .undone).message)
  #expect(h.field.replacementStarted == !changed)
}

@Test(arguments: ["paste", "silentPaste", "collapse", "adjacent", "expiry"]) @MainActor
func smartFixNoOpObservesTheSelectionBeforeAnEdit(edit: String) async throws {
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  let deadline = try #require(h.timers.first)
  if edit == "adjacent" {
    h.type(" Jane", mode: "Manual")
    h.field.selectText("Hello")
    h.session.textDidChange()
    h.field.selectText("Jane")
  } else {
    h.field.selectText("Hello")
  }
  let reads = h.field.rangeReadCount
  await h.session.handle(.layout, settings: .init(smartFix: true)).value
  try #require(h.statuses.last == CommandStatus.noSmartFix.message)
  #expect(h.field.rangeReadCount == reads + 2)
  h.session.contextChanged()
  #expect(h.timers.filter(\.isValid) == [deadline])
  switch edit {
  case "collapse", "expiry":
    h.range = NSRange(location: 5, length: 0)
    h.session.textDidChange()
    if edit == "expiry" { deadline.fire() }
    h.type(" Bob", mode: "Manual")
  case "adjacent": h.field.insert("Bob")
  default: h.field.insert("Hello Bob")
  }
  if edit != "silentPaste" { h.session.textDidChange(valueChanged: true) }
  try #require(h.text == "Hello Bob")
  await h.perform(.undo)
  let untouched = edit == "collapse"
  #expect(h.text == (untouched ? "private Bob" : "Hello Bob"))
  #expect(h.statuses.last == (untouched ? CommandStatus.undone : .noUndo).message)
}

@Test @MainActor func conflictingTextDuringSelectionRecheckRetiresUndoForCopyOnlyChooser()
  async throws
{
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  h.field.selectText("private")
  await h.perform(.rewrite)
  h.field.selectText("Hello")
  h.field.onCountRead = { [unowned h] in
    h.field.onCountRead = {}
    h.text = "Other"
    h.field.selectText("Other")
  }
  await h.perform(.quickActions)
  let source = try #require(h.quickActions?.selection)
  try #require(source.text == "Hello" && source.writable == nil && h.text == "Other")
  h.session.dismissAIResult()
  h.field.insert("Hello")
  await h.perform(.undo)
  #expect(h.text == "Hello")
  #expect(h.statuses.last == CommandStatus.undoTextChanged.message)
}

@Test(arguments: [
  "poll", "notification", "partialConflict", "unchanged", "partial", "moved", "foreign",
  "unreadable", "append",
]) @MainActor
func passiveAISelectionChecksRetireUndoOnlyOnObservedConflicts(change: String) async throws {
  let h = SessionHarness("private") { _, source, _ in source == "private" ? "Hello" : "answer" }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  try #require(h.text == "Hello" && !h.session.showsUndoNotice)
  h.resultMode = .suggestFirst
  let partial = change.hasPrefix("partial")
  h.field.selectText(partial ? "Hel" : "Hello")
  await h.perform(.rewrite)
  try #require(h.aiResult?.canReplace == true && !h.session.showsUndoNotice)
  let origin = h.field.origin
  let conflict = ["poll", "notification", "partialConflict"].contains(change)
  if conflict || change == "foreign" {
    if change == "foreign" { h.field.origin = UUID() }
    h.text = "Other"
    h.field.selectText(partial ? "Oth" : "Other")
  }
  if change == "moved" || change == "append" { h.range = NSRange(location: 5, length: 0) }
  h.field.canReadRange = change != "unreadable"
  let reads = h.field.rangeReadCount
  var contexts = 0
  var counts = 0
  h.field.onContextRead = { contexts += 1 }
  h.field.onCountRead = { counts += 1 }
  let notification = change == "notification" || change == "append"
  if notification { h.session.textDidChange() } else { h.session.validateContext() }
  let sameSelection = !["moved", "foreign", "append"].contains(change)
  let matches = change == "unchanged" || change == "partial"
  #expect(h.field.rangeReadCount - reads == (sameSelection ? 1 : 0))
  #expect(contexts == (notification ? 2 : 1))
  #expect(counts == (notification || matches ? 1 : 0))
  #expect(h.aiResult?.canReplace == matches)
  h.session.dismissAIResult()
  h.field.origin = origin
  h.field.canReadRange = true
  if h.text == "Other" { h.text = "Hello" }
  if change == "append" { h.type(" Bob", mode: "Manual") }
  h.field.replacementStarted = false
  await h.perform(.undo)
  let restored = change == "append" ? "private Bob" : "private"
  #expect(h.text == (conflict ? "Hello" : restored))
  #expect(h.field.replacementStarted == !conflict)
  #expect(h.statuses.last == (conflict ? CommandStatus.undoTextChanged : .undone).message)
}

@Test @MainActor func aPollDuringGenerationProtectsUndoBeforeTheReplyArrives() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("private") { _, source, _ in
    if source == "private" { return "Hello" }
    return await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  h.field.selectText("Hello")
  let work = h.session.handle(.rewrite, settings: .init())
  try await h.waitUntil { reply != nil }
  h.text = "Other"
  h.field.selectText("Other")
  let reads = h.field.rangeReadCount
  h.session.validateContext()
  #expect(h.field.rangeReadCount == reads + 1)
  h.text = "Hello"
  h.field.selectText("Hello")
  reply?.resume(returning: "answer")
  await work.value
  try #require(h.aiResult?.canReplace == false && h.text == "Hello")
  await h.perform(.undo)
  #expect(h.text == "Hello")
  #expect(h.statuses.last == CommandStatus.undoTextChanged.message)
}

@Test(arguments: ["generation", "review", "layout"]) @MainActor
func explicitRechecksRetireUndoWhenASecondCommandCannotWrite(stage: String) async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("private") { _, source, _ in
    if source == "private" { return "Hello" }
    return await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  await h.rewriteWithoutNotice()
  h.field.selectText("Hello")
  h.field.replacementStarted = false
  let edit = { [unowned h] in
    h.text = "Other"
    h.field.selectText("Other")
  }
  if stage == "layout" {
    h.field.useKeyboardTransport()
    h.field.keyboardModifiers = { [unowned h] in
      h.field.keyboardModifiers = { [] }
      edit()
      return .maskShift
    }
    await h.perform(.layout)
    h.field.keyboardEvents = nil
    try #require(h.statuses.last == CommandStatus.stale.message)
  } else {
    h.resultMode = .suggestFirst
    let work = h.session.handle(.rewrite, settings: .init())
    try await h.waitUntil { reply != nil }
    if stage == "generation" { edit() }
    reply?.resume(returning: "answer")
    await work.value
    if stage == "review" {
      try #require(h.aiResult?.canReplace == true)
      let reads = h.field.rangeReadCount
      h.session.validateContext()
      #expect(h.field.rangeReadCount == reads + 1)
      edit()
      await h.session.replaceAIResult()
    }
    try #require(h.aiResult?.canReplace == false)
    h.session.dismissAIResult()
  }
  try #require(h.text == "Other" && !h.field.replacementStarted)
  h.field.insert("Hello")
  await h.perform(.undo)
  #expect(h.text == "Hello" && !h.field.replacementStarted)
  #expect(h.statuses.last == CommandStatus.undoTextChanged.message)
}

@Test(arguments: ["moved", "cancelled", "revised"]) @MainActor
func interruptedChooserReadCannotClearAnObservedOverlap(interruption: String) async throws {
  let h = SessionHarness("private Jane") { _, _, _ in "Hello" }
  defer { h.close() }
  h.field.selectText("private")
  await h.perform(.rewrite)
  try #require(h.text == "Hello Jane")
  h.field.selectText("Hello")
  h.session.textDidChange()
  h.field.selectText("Jane")
  h.field.onCountRead = { [unowned h] in
    h.field.onCountRead = {}
    if interruption == "cancelled" {
      h.session.dismissAIResult()
    } else {
      h.field.selectText("Hello")
      if interruption == "revised" {
        h.session.textDidChange(valueChanged: true)
        h.field.selectText("Jane")
      }
    }
  }
  await h.perform(.quickActions)
  #expect(h.quickActions == nil)
  h.field.selectText("Hello")
  h.field.insert("Hello Bob")
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.text == "Hello Bob Jane")
}

@Test(arguments: ["expired", "unverified", "refused"]) @MainActor
func newLayoutWriteRetiresThePreviousUndoFailureOnlyOnSubmission(outcome: String) async throws {
  let h = SessionHarness("wmp wmp")
  defer { h.close() }
  h.field.selectText("wmp")
  await h.perform(.layout)
  try #require(h.text == "ไทย wmp")
  h.text = "ไxย wmp"
  h.session.textDidChange(valueChanged: true)
  await h.perform(.undo)
  try #require(h.statuses.last == CommandStatus.undoTextChanged.message)
  h.field.selectText("wmp")
  if outcome == "unverified" {
    h.field.replacementDelay = .milliseconds(1)
    h.field.dropsReplacement = true
  } else if outcome == "refused" {
    h.field.useKeyboardTransport()
    h.field.keyboardModifiers = { [unowned h] in
      h.session.contextChanged()
      return .maskCommand
    }
  }
  await h.perform(.layout)
  h.session.contextChanged()
  if outcome == "expired" {
    try #require(h.text == "ไxย ไทย")
    let deadline = try #require(h.timers.last(where: { $0.isValid }))
    deadline.fire()
  } else if outcome == "unverified" {
    try #require(h.statuses.last == CommandStatus.unverified.message)
  }
  await h.perform(.undo)
  let expected: CommandStatus = outcome == "refused" ? .undoTextChanged : .noUndo
  #expect(h.statuses.last == expected.message)
}

@Test(arguments: [true, false]) @MainActor
func interruptedRewriteRetiresHistoryOnlyAfterSubmittingTheWrite(submitted: Bool) async throws {
  let h = SessionHarness("wmp source") { _, _, _ in "answer" }
  defer { h.close() }
  h.field.selectText("wmp")
  await h.perform(.layout)
  try #require(h.text == "ไทย source")
  h.field.selectText("source")
  if submitted {
    h.field.replacementDelay = .milliseconds(5)
    h.field.onReplacement = { [unowned h] in h.session.contextChanged() }
  } else {
    h.field.useKeyboardTransport()
    h.field.keyboardModifiers = { [unowned h] in
      h.session.contextChanged()
      return .maskCommand
    }
  }
  await h.perform(.rewrite)
  try #require(h.text == (submitted ? "ไทย answer" : "ไทย source"))
  h.field.replacementDelay = nil
  h.field.keyboardEvents = nil
  await h.perform(.undo)
  #expect(h.statuses.last == (submitted ? CommandStatus.noUndo : .undone).message)
  #expect(h.text == (submitted ? "ไทย answer" : "wmp source"))
}

@Test @MainActor func aiShortcutWaitsForSubmittedLayoutAndRetiresOlderClipboardUndo()
  async throws
{
  let h = SessionHarness("wmp source")
  defer { h.close() }
  h.blocked = .unavailable
  h.allowsClipboardFallback = true
  h.field.selectText("wmp")
  h.clipboard.fallbackSelection = "wmp"
  await h.perform(.layout)
  try #require(h.clipboard.fallbackSelection == "ไทย")
  #expect(h.clipboard.keyboardID == KeyboardLayout.thai.rawValue)
  h.blocked = nil
  h.field.selectText("wmp")
  let posted = h.clipboard.postedFlags.count
  h.field.replacementStarted = false
  h.field.replacementDelay = .milliseconds(200)
  let layout = h.session.handle(.layout, settings: .init())
  try await h.waitUntil { h.field.replacementStarted }
  await h.session.handle(.quickActions, settings: .init()).value
  await layout.value
  try await h.waitUntil { h.text == "ไทย source" }
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.undone.message)
  #expect(h.text == "wmp source")
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.clipboard.postedFlags.count == posted)
  #expect(h.clipboard.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(h.clipboard.fallbackSelection == "ไทย")
  #expect(h.text == "wmp source")
}

@Test @MainActor func aiShortcutCancellingLayoutBeforeWriteKeepsOlderClipboardUndo()
  async throws
{
  let h = SessionHarness("wmp source", method: .keyboard)
  defer { h.close() }
  h.blocked = .unavailable
  h.allowsClipboardFallback = true
  h.field.selectText("wmp")
  h.clipboard.fallbackSelection = "wmp"
  await h.perform(.layout)
  try #require(h.clipboard.fallbackSelection == "ไทย")
  let posted = h.clipboard.postedFlags.count
  h.blocked = nil
  h.field.selectText("source")
  var waiting = false
  h.field.keyboardModifiers = {
    waiting = true
    return .maskCommand
  }
  let layout = h.session.handle(.layout, settings: .init())
  try await h.waitUntil { waiting }
  let ai = h.session.handle(.quickActions, settings: .init())
  h.field.keyboardModifiers = { [] }
  await ai.value
  await layout.value
  #expect(h.text == "wmp source")
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.undone.message)
  #expect(h.clipboard.postedFlags.count == posted + 2)
  #expect(h.clipboard.keyboardID == KeyboardLayout.english.rawValue)
  #expect(h.clipboard.fallbackSelection == "wmp")
  #expect(h.text == "wmp source")
}

@Test(arguments: [ReplacementMethod.clipboardFree, .keyboard]) @MainActor
func aiShortcutWaitsForSubmittedLayoutAndRetiresEarlierVerifiedUndo(method: ReplacementMethod)
  async throws
{
  let h = SessionHarness("wmp l;ylfu", method: method)
  defer { h.close() }
  h.field.selectText("wmp")
  await h.perform(.layout)
  try #require(h.text == "ไทย l;ylfu")
  h.field.keyboardEvents = nil
  h.field.selectText("l;ylfu")
  h.field.replacementStarted = false
  h.field.replacementDelay = .milliseconds(200)
  let layout = h.session.handle(.layout, settings: .init())
  try await h.waitUntil { h.field.replacementStarted }
  await h.session.handle(.quickActions, settings: .init()).value
  await layout.value
  try await h.waitUntil { h.text == "ไทย สวัสดี" }
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.undone.message)
  #expect(h.text == "ไทย l;ylfu")
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.clipboard.postedFlags.isEmpty)
  #expect(h.text == "ไทย l;ylfu")
}

@Test(arguments: [ReplacementMethod.clipboardFree, .keyboard]) @MainActor
func aiShortcutCancellingLayoutBeforeWriteKeepsEarlierVerifiedUndo(method: ReplacementMethod)
  async throws
{
  let h = SessionHarness("wmp l;ylfu", method: method)
  defer { h.close() }
  h.field.selectText("wmp")
  await h.perform(.layout)
  try #require(h.text == "ไทย l;ylfu")
  if method == .clipboardFree { h.field.useKeyboardTransport() }
  h.field.selectText("l;ylfu")
  var waiting = false
  h.field.keyboardModifiers = {
    waiting = true
    return .maskCommand
  }
  let layout = h.session.handle(.layout, settings: .init())
  try await h.waitUntil { waiting }
  let ai = h.session.handle(.quickActions, settings: .init())
  h.field.keyboardModifiers = { [] }
  await ai.value
  await layout.value
  #expect(h.text == "ไทย l;ylfu")
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.undone.message)
  #expect(h.text == "wmp l;ylfu")
  #expect(h.field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test @MainActor func typingClearsSelectionClipboardUndoInManualMode() async {
  let h = SessionHarness("")
  h.terminal.enabled = false
  defer { h.close() }
  h.blocked = .unavailable
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "l;ylfu"
  await h.perform(.layout)
  #expect(h.clipboard.fallbackSelection == "สวัสดี")
  #expect(h.activeWork)
  h.session.typed("a", layout: .english, mode: "Manual")
  #expect(!h.activeWork)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.clipboard.fallbackSelection == "สวัสดี")
}

@Test(arguments: [true, false]) @MainActor
func unverifiedRewriteRetiresThePreviousUndo(clipboard: Bool) async throws {
  let h = SessionHarness("wmp source") { _, _, _ in "answer" }
  defer { h.close() }
  h.field.selectText("wmp")
  if clipboard {
    h.blocked = .unavailable
    h.allowsClipboardFallback = true
    h.clipboard.fallbackSelection = "wmp"
  }
  await h.perform(.layout)
  h.blocked = nil
  h.field.selectText("source")
  h.field.replacementDelay = .milliseconds(5)
  h.field.corruptsReplacement = true
  await h.perform(.rewrite)
  try #require(h.statuses.last == CommandStatus.unverified.message)
  let after = h.text
  h.field.replacementDelay = nil
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.text == after)
  if clipboard { #expect(h.clipboard.fallbackSelection == "ไทย") }
}

@Test @MainActor func clipboardUndoCannotBeExtendedByAnIdleCommand() async {
  let h = SessionHarness("")
  defer { h.close() }
  h.blocked = .unavailable
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "l;ylfu"
  await h.perform(.layout)
  let timers = h.timers
  h.blocked = nil
  await h.perform(.translation)
  for timer in timers { timer.fire() }
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.clipboard.fallbackSelection == "สวัสดี")
}

@Test @MainActor func previewExpiryCannotEraseUndoAfterReviewedReplacement() async throws {
  let h = SessionHarness("original") { _, _, _ in "updated" }
  defer { h.close() }
  h.field.selectText("original")
  await h.perform(.translation)
  let previewExpiry = try #require(h.expiry)
  await h.session.replaceAIResult()
  #expect(h.text == "updated")
  previewExpiry.fire()
  await h.perform(.undo)
  #expect(h.text == "original")
  #expect(h.statuses.last == CommandStatus.undone.message)
}

@Test @MainActor func clipboardCleanupDoesNotDiscardTypingAfterPaste() async throws {
  let h = SessionHarness("prefix ")
  defer { h.close() }
  h.blocked = .unavailable
  h.allowsClipboardFallback = true
  h.clipboard.fallbackSelection = "l;ylfu"
  let task = h.session.handle(.layout, settings: .init())
  let deadline = ContinuousClock.now.advanced(by: .seconds(1))
  while h.clipboard.pastedText.isEmpty, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(1))
  }
  #expect(h.clipboard.pastedText == ["สวัสดี"])
  h.type("a", mode: "Auto")
  await task.value
  #expect(h.session.needsContextValidation)
}

@Test(arguments: [false, true]) @MainActor
func defaultRewritePreservesThaiAroundEnglishSelection(copy: Bool) async throws {
  let name = TestSettings.suite("rewrite")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let original = "พรุ่งนี้ช่วยส่ง please check this file ให้พี่ด้วยนะ"
  let english = "please check this file"
  let result = "Please review this file."
  let h = SessionHarness(original) { _, source, _ in
    #expect(source == english)
    return result
  }
  defer { h.close() }
  h.range = (original as NSString).range(of: english)
  h.resultMode = Preferences.resultMode(.rewrite, defaults: defaults)
  await h.perform(.rewrite)
  try #require(h.text == original)
  #expect(h.aiResult?.text == result)
  #expect(h.aiResult?.canReplace == true)
  if copy {
    h.session.copyAIResult()
    #expect(h.copiedResult == result)
    #expect(h.text == original)
  } else {
    await h.session.replaceAIResult()
    #expect(h.text == "พรุ่งนี้ช่วยส่ง Please review this file. ให้พี่ด้วยนะ")
    await h.perform(.undo)
    #expect(h.text == original)
  }
}

@Test @MainActor func suggestedResultWritesOnlyOnReplaceAndSupportsUndo() async {
  let h = SessionHarness("original") { _, _, _ in "rewritten" }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  h.resultMode = .suggestFirst
  await h.perform(.rewrite)
  #expect(h.text == "original")
  #expect(h.aiResult?.canReplace == true)
  #expect(h.copiedResult == nil)
  await h.session.replaceAIResult()
  #expect(h.aiResult == nil)
  #expect(h.text == "rewritten")
  await h.perform(.undo)
  #expect(h.text == "original")
}

@Test @MainActor func identicalTextInAnotherSelectionCanOnlyBeCopied() async {
  let h = SessionHarness("same same") { _, _, _ in "rewritten" }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 4)
  h.resultMode = .suggestFirst
  await h.perform(.rewrite)
  h.range = NSRange(location: 5, length: 4)
  h.session.textDidChange()
  #expect(h.aiResult?.text == "rewritten")
  #expect(h.aiResult?.canReplace == false)
  h.range = NSRange(location: 0, length: 4)
  await h.session.replaceAIResult()
  #expect(h.text == "same same")
  h.session.copyAIResult()
  #expect(h.copiedResult == "rewritten")
  #expect(h.aiResult == nil)
}

@Test @MainActor func aiNeverReadsOrRestoresClipboardWhenTargetWouldRefuseCopy() async {
  var generated = false
  let h = SessionHarness("editor line") { _, _, _ in
    generated = true
    return "unexpected"
  }
  defer { h.close() }
  h.field.canReadRange = false
  h.range = NSRange(location: 0, length: 6)
  h.allowsClipboardFallback = true
  _ = h.clipboard.pasteboard.writeString("old clipboard")
  h.clipboard.onCopyAttempt = {
    _ = h.clipboard.pasteboard.writeString("concurrent writer")
  }
  let work = h.session.handle(.rewrite)
  await Task.yield()
  _ = h.clipboard.pasteboard.writeString("concurrent writer")
  await work.value
  #expect(!generated)
  #expect(h.clipboard.postedFlags.isEmpty)
  #expect(h.clipboard.pasteboard.restores == 0)
  #expect(h.clipboard.pasteboard.copiedString() == "concurrent writer")
  #expect(h.aiResult == nil)
}

@Test(arguments: [false, true]) @MainActor
func shiftedDuplicateDuringGenerationLeavesACopyableResult(notifiesValueChange: Bool) async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("same same") { _, source, _ in
    #expect(source == "same")
    return await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 4)
  let work = h.session.handle(.rewrite)
  try await h.waitUntil { reply != nil }
  // Delete the selected occurrence. The duplicate now has the same range and text.
  let changed = notifiesValueChange ? "same next" : "same"
  h.text = changed
  h.range = NSRange(location: 0, length: 4)
  if notifiesValueChange { h.session.textDidChange(valueChanged: true) }
  reply?.resume(returning: "rewritten")
  await work.value
  #expect(h.text == changed)
  #expect(h.aiResult?.canReplace == false)
  await h.session.replaceAIResult()
  #expect(h.text == changed)
  h.session.copyAIResult()
  #expect(h.copiedResult == "rewritten")
}

@Test @MainActor func transientOriginChangeDuringGenerationPermanentlyRevokesReplacement()
  async throws
{
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("original") { _, _, _ in
    await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  let origin = h.field.origin
  let work = h.session.handle(.rewrite)
  try await h.waitUntil { reply != nil }
  h.field.origin = UUID()
  h.session.contextChanged()
  h.field.origin = origin
  reply?.resume(returning: "rewritten")
  await work.value
  #expect(h.text == "original")
  #expect(h.aiResult?.canReplace == false)
  h.session.copyAIResult()
  #expect(h.copiedResult == "rewritten")
}

@Test @MainActor func invalidNewAICommandPreservesAnExistingAnswer() async {
  let h = SessionHarness("original") { _, _, _ in "rewritten" }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  h.resultMode = .suggestFirst
  await h.perform(.rewrite)
  h.range = NSRange(location: 0, length: 0)
  await h.perform(.translation)
  #expect(h.notice == CommandStatus.noSelection.message)
  h.session.copyAIResult()
  #expect(h.copiedResult == "rewritten")
}

@Test @MainActor func processingUpdatesTheResultCardWithoutHidingIt() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("original") { _, _, _ in
    await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  h.resultMode = .suggestFirst
  let work = h.session.handle(.rewrite)
  try await h.waitUntil { reply != nil }
  #expect(h.cardEvents == ["processing"])
  #expect(h.notice == nil)
  h.session.copyAIResult()
  #expect(h.copiedResult == nil)
  reply?.resume(returning: "rewritten")
  await work.value
  #expect(h.cardEvents == ["processing", "answer"])
  #expect(h.aiResult?.canReplace == true)
}

@Test @MainActor func failedAICommandRestoresTheAnswerThatWasAlreadyOpen() async {
  let h = SessionHarness("original") { command, _, _ in
    if command == .translation { throw CommandStatus.modelFailed }
    return "rewritten"
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  h.resultMode = .suggestFirst
  await h.perform(.rewrite)
  let originalID = h.aiResult?.id
  await h.perform(.translation)
  #expect(h.cardEvents == ["processing", "answer", "processing", "answer"])
  #expect(h.aiResult?.id == originalID)
  #expect(h.notice == CommandStatus.modelFailed.message)
  h.session.copyAIResult()
  #expect(h.copiedResult == "rewritten")
}

@Test @MainActor func translationSupersedesTheOldAnswerWithoutReplacing() async {
  let h = SessionHarness("original") { command, _, _ in
    command == .translation ? "translated" : "rewritten"
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  h.resultMode = .suggestFirst
  await h.perform(.rewrite)
  h.resultMode = .replaceWhenPossible
  await h.perform(.translation)
  #expect(h.cardEvents == ["processing", "answer", "processing", "answer"])
  #expect(h.text == "original")
  #expect(h.aiResult?.text == "translated")
}

@Test @MainActor func escapeCancelsProcessingWithoutPresentingALateReply() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("original") { _, _, _ in
    await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  let work = h.session.handle(.rewrite)
  try await h.waitUntil { reply != nil }
  h.session.dismissAIResult()
  #expect(work.isCancelled)
  #expect(!h.session.canDismissAI)
  reply?.resume(returning: "cancelled answer")
  await work.value
  #expect(h.cardEvents == ["processing", "hide"])
  #expect(h.text == "original")
}

@Test @MainActor func translationEditorRetainsTheOriginAfterSwitchingApps() async throws {
  let h = SessionHarness("Hello") { _, _, _ in "สวัสดี" }
  defer { h.close() }
  h.sourceBundle = "com.example.source"
  h.field.selectText("Hello")
  await h.perform(.translation)
  let id = try #require(h.aiResult?.id)
  h.sourceBundle = "com.example.other"
  h.session.invalidate(preservingAIResult: true)
  let input = try #require(h.session.originalInput(for: id))
  #expect(input.sourceBundle == "com.example.source")
  #expect(!input.canReplace)
}

@Test(arguments: [AIResultMode.replaceWhenPossible, .suggestFirst], [true, false]) @MainActor
func quickActionsDuringAIReadbackKeepsUndo(mode: AIResultMode, dismiss: Bool) async throws {
  let h = SessionHarness("original") { _, _, _ in "rewritten" }
  defer { h.close() }
  h.resultMode = mode
  h.field.selectText("original")
  h.field.replacementDelay = .milliseconds(60)
  let work = Task {
    await h.perform(.rewrite)
    if mode == .suggestFirst { await h.session.replaceAIResult() }
  }
  try await h.waitUntil { h.field.replacementStarted }
  let opening = h.session.handle(.quickActions)
  #expect(h.session.openingQuickActions)
  if dismiss {
    h.session.dismissAIResult()
    #expect(!h.session.openingQuickActions)
  }
  await opening.value
  await work.value
  try await h.waitUntil { h.text == "rewritten" }
  #expect(h.quickActions?.selection == nil)
  #expect(h.quickActions?.action == (dismiss ? nil : .quickActions))
  h.field.replacementDelay = nil
  await h.perform(.undo)
  #expect(h.text == "original")
}

@Test(arguments: [AIResultMode.replaceWhenPossible, .suggestFirst]) @MainActor
func dismissDuringAIReadbackKeepsUndo(mode: AIResultMode) async throws {
  let h = SessionHarness("original") { _, _, _ in "rewritten" }
  defer { h.close() }
  h.resultMode = mode
  h.field.selectText("original")
  h.field.replacementDelay = .milliseconds(60)
  let work = Task {
    await h.perform(.rewrite)
    if mode == .suggestFirst { await h.session.replaceAIResult() }
  }
  try await h.waitUntil { h.field.replacementStarted }
  h.session.dismissAIResult()
  #expect(!h.session.canDismissAI)
  #expect(h.cardEvents.last == "hide")
  h.session.dismissAIResult()
  await work.value
  #expect(h.text == "rewritten")
  #expect(h.statuses.last == CommandStatus.replaced.message)
  #expect(h.cardEvents.last == "hide")
  await h.perform(.undo)
  #expect(h.text == "original")
}

@Test @MainActor func dismissedWriteNeverReopensTheCardWhenReadbackLosesFocus() async throws {
  let h = SessionHarness("original") { _, _, _ in "rewritten" }
  defer { h.close() }
  h.field.selectText("original")
  h.field.replacementDelay = .milliseconds(60)
  h.field.dropsReplacement = true
  let work = h.session.handle(.rewrite)
  try await h.waitUntil { h.field.replacementStarted }
  h.session.dismissAIResult()
  h.field.origin = UUID()
  await work.value
  #expect(h.cardEvents == ["processing", "hide"])
  #expect(h.statuses.last == CommandStatus.unverified.message)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

@Test @MainActor func closingBeforeFirstAIKeystrokeCancelsTheWrite() async throws {
  let h = SessionHarness("original", method: .keyboard) { _, _, _ in "rewritten" }
  defer { h.close() }
  h.field.selectText("original")
  var waiting = false
  h.field.keyboardModifiers = {
    waiting = true
    return .maskShift
  }
  let task = h.session.handle(.rewrite)
  try await h.waitUntil { waiting }
  h.session.dismissAIResult()
  h.field.keyboardModifiers = { [] }
  await task.value
  #expect(task.isCancelled)
  #expect(h.text == "original")
  #expect(h.cardEvents == ["processing", "hide"])
}

@Test @MainActor func closingAfterFirstAIKeystrokeCompletesAllChunksAndQueuedUndo() async throws {
  let answer = "1234567890ABCDEF and the remaining text"
  let h = SessionHarness("original", method: .keyboard) { _, _, _ in answer }
  defer { h.close() }
  h.field.selectText("original")
  h.hiddenNotices = [.rewrite]
  var firstChunk: String?
  h.field.keyboardEvents = { [unowned h] event in
    if event.type == .keyDown, let text = NSEvent(cgEvent: event)?.characters {
      if firstChunk == nil {
        firstChunk = text
      } else {
        h.field.insert(text)
      }
    }
    return true
  }
  let work = h.session.handle(.rewrite)
  try await h.waitUntil { firstChunk != nil }
  #expect(h.dismissesAIOnEscape)
  h.session.dismissAIResult()
  #expect(!h.dismissesAIOnEscape)
  let undo = h.session.handle(.undo)
  h.field.insert(try #require(firstChunk))
  await work.value
  await undo.value
  #expect(h.statuses == [CommandStatus.replaced.message, CommandStatus.undone.message])
  #expect(h.text == "original")
}

@Test @MainActor func anAttributableReadOnlySelectionProducesACopyableAnswer() async {
  var seen: [String] = []
  let h = SessionHarness("editor contents") { _, text, _ in
    seen.append(text)
    return "rewritten article text"
  }
  defer { h.close() }
  h.field.canReadRange = false
  h.readableSelection = "selected article text"
  await h.perform(.rewrite)
  #expect(seen == ["selected article text"])
  #expect(h.text == "editor contents")
  #expect(h.aiResult?.canReplace == false)
  #expect(h.clipboard.postedFlags.isEmpty)
  h.session.copyAIResult()
  #expect(h.copiedResult == "rewritten article text")
}

@Test @MainActor func hidingNoticesKeepsAIResultsAndFailures() async {
  let h = SessionHarness("original") { _, _, _ in "rewritten" }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  h.hiddenNotices = [.translation]
  h.resultMode = .suggestFirst
  await h.perform(.translation)
  #expect(h.seenNotices.isEmpty)
  #expect(h.cardEvents == ["answer"])
  #expect(h.aiResult?.text == "rewritten")
  h.session.dismissAIResult()
  h.range = NSRange(location: 0, length: 0)
  await h.perform(.translation)
  #expect(h.seenNotices == [CommandStatus.noSelection.message])
}

@Test @MainActor func exceptionsProtectAutoAndSmartFixWithoutDisablingTheExplicitCaretKey()
  async throws
{
  let restore = preserveDefaults(["layoutExceptions", "smartFix"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "smartFix")
  UserDefaults.standard.removeObject(forKey: "layoutExceptions")
  #expect(!Preferences.layoutSettings().smartFix)
  let settings = SettingsModel()
  UserDefaults.standard.set(true, forKey: "smartFix")
  settings.addException("  WMP  ")
  let enabled = SettingsModel()
  #expect(Preferences.layoutSettings().smartFix && enabled.exceptions.contains("wmp"))
  let chat = SessionHarness("")
  defer { chat.close() }
  chat.type("wmp ", mode: "Auto")
  try await Task.sleep(for: .milliseconds(400))
  #expect(chat.text == "wmp " && chat.counted.isEmpty)
  await chat.session.handle(.layout).value
  #expect(chat.text == "ไทย ")
  let h = SessionHarness("wmp l;ylfu")
  defer { h.close() }
  h.field.selectText(h.text)
  await h.session.handle(.layout).value
  #expect(h.text == "wmp สวัสดี")
  settings.removeException("wmp")
  let updated = SessionHarness("")
  defer { updated.close() }
  updated.type("wmp ", mode: "Auto")
  try await updated.waitUntil { updated.text == "ไทย " }
  settings.removeException("df")
  #expect(!SettingsModel().exceptions.contains("df"))
}

@Test @MainActor func refusedSmartSelectionDoesNotFallThroughToAWholeClipboardSwap() async {
  let h = SessionHarness("API l;ylfu", method: .keyboard)
  defer { h.close() }
  h.allowsClipboardFallback = true
  h.field.selectText(h.text)
  h.field.keyboardModifiers = { .maskCommand }
  h.clipboard.fallbackSelection = h.text
  await h.session.handle(.layout, settings: Settings(smartFix: true)).value
  #expect(h.text == "API l;ylfu" && h.clipboard.copies == 0)
  #expect(h.statuses.last == CommandStatus.failed.message)
}

@Test @MainActor func compareKeepsOnlyTheRequestedSourceWhenTheSelectionChanges() async throws {
  let h = SessionHarness("ก่อน please help หลัง") { _, _, _ in "Please help." }
  defer { h.close() }
  h.resultMode = .suggestFirst
  h.field.selectText("please help")
  await h.perform(.rewrite)
  #expect(h.aiResult?.original == "please help")
  h.field.selectText("ก่อน")
  h.session.textDidChange()
  let result = try #require(h.aiResult)
  #expect(result.original == "please help" && !result.canReplace)
  h.session.copyAIResult()
  #expect(h.copiedResult == "Please help." && h.text == "ก่อน please help หลัง")
}

@Test @MainActor func unclearShortcutOffersALanguageWithoutGivingAwayTheSelection() async throws {
  let h = SessionHarness("สองภาษา with English") { _, _, settings in
    guard let language = settings.ai.target else { throw TranslationFailure.undeterminedLanguage }
    return language == .english ? "Two languages with English" : "unexpected"
  }
  defer { h.close() }
  h.field.selectText(h.text)
  await h.session.handle(.translation, settings: Settings(), invocation: .shortcut).value
  let selected = try #require(h.quickActions?.selection)
  #expect(h.quickActions?.action == .translation && h.counted.isEmpty)
  #expect(h.text == "สองภาษา with English")
  await h.session.handle(
    .translation, settings: Settings(ai: .init(target: .english)),
    invocation: .choice(selected)
  ).value
  #expect(h.text == "สองภาษา with English" && h.aiResult?.canReplace == true)
  #expect(h.aiResult?.text == "Two languages with English" && h.counted.count == 1)
}

@Test @MainActor func reviewBeforeReplacingCombinedActionsAndMissingInstructions() async throws {
  for combined in [false, true] {
    let original = "วันนี้ไม่ต้องส่งแล้วครับ รอผมยืนยันพรุ่งนี้ก่อน"
    let reply =
      combined
      ? "No need to send it today. Please wait for my confirmation tomorrow."
      : "No need to send it today. I will confirm it tomorrow first."
    let h = SessionHarness(original) { _, _, _ in reply }
    defer { h.close() }
    h.field.selectText(original)
    var options = AIOptions()
    options.rewriteAfterTranslation = combined
    await h.session.handle(.translation, settings: Settings(ai: options)).value
    #expect(h.aiResult?.text == reply && h.text == original)
    #expect(h.aiResult?.canReplace == true)
    await h.session.replaceAIResult()
    #expect(h.text == reply)
  }
}

@Test @MainActor func mixedTranslationWaitsForReviewBeforeWriting() async throws {
  for (original, reply) in [
    ("Do not send the file to ก้อง.", "ส่งไฟล์ให้ก้อง"),
    ("If approved, send the report to ก้อง.", "ส่งรายงานให้ก้อง"),
    ("Do not send the invoice. Do not cancel the booking.", "ส่งใบแจ้งหนี้ อย่ายกเลิกการจอง"),
    ("ห้ามส่งให้ Tom และอย่ายกเลิกงาน", "Send it to Tom and do not cancel the job."),
  ] {
    let h = SessionHarness(original) { _, _, _ in reply }
    defer { h.close() }
    h.field.selectText(original)
    await h.perform(.translation)
    #expect(h.text == original && h.aiResult?.canReplace == true)
    #expect(h.events.last?.status == "resultReady")
    let encoded = String(decoding: try JSONEncoder().encode(h.events), as: UTF8.self)
    #expect(!encoded.contains(original) && !encoded.contains(reply) && !encoded.contains("ก้อง"))
    await h.session.replaceAIResult()
    #expect(h.text == reply && h.events.last?.status == "replaced")
  }
  let original = "Do not send the file to ก้อง."
  let correct = "อย่าส่งไฟล์ให้ก้อง"
  let h = SessionHarness(original) { _, _, _ in correct }
  defer { h.close() }
  h.field.selectText(original)
  await h.perform(.translation)
  #expect(h.text == original && h.aiResult?.text == correct)
}

@Test @MainActor func screenshotCancelsPendingAutoWithoutInspectingSelection() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.type("l;ylfu ", mode: "Auto")
  #expect(h.session.prepareScreenshot())
  try await Task.sleep(for: .milliseconds(350))
  #expect(h.targetReads == 0 && h.text == "l;ylfu " && !h.field.replacementStarted)
}

@Test @MainActor func failedSelectionTranslationKeepsAReadOnlyRecoveryCardUntilDismissed() async {
  let h = SessionHarness("original") { _, _, _ in
    AIRequestProgress.current?.publish("preview", completed: 4, total: 8)
    throw CommandStatus.modelFailed
  }
  defer { h.close() }
  h.range = NSRange(location: 0, length: 8)
  await h.perform(.translation)
  #expect(h.cardEvents == ["processing", "error"])
  #expect(h.session.canDismissAI && h.notice == nil && h.session.failure != nil)
  h.session.copyAIResult()
  await h.session.replaceAIResult()
  #expect(h.text == "original" && h.copiedResult == nil)
  h.session.dismissAIResult()
  #expect(!h.session.canDismissAI && h.cardEvents.last == "hide")
}

@Test(arguments: [ShortcutAction.translation, .rewrite], [false, true]) @MainActor
func failedCommandCanBeTriedAgainInTheSameCard(action: ShortcutAction, hidden: Bool) async throws {
  var sources: [String] = []
  let h = SessionHarness("Send the report") { _, source, settings in
    #expect(settings.ai.tone == .formal)
    sources.append(source)
    if sources.count < 3 { throw CommandStatus.modelFailed }
    return "Please send the report"
  }
  defer { h.close() }
  if hidden { h.hiddenNotices = [.translation, .rewrite] }
  h.resultMode = .suggestFirst
  h.field.selectText(h.text)
  let options = AIOptions(tone: .formal, target: action == .translation ? .english : nil)
  await h.session.handle(action, settings: Settings(ai: options)).value
  let first = try #require(h.session.failure)
  #expect(first.action == action && first.status == .modelFailed && first.source == h.text)
  #expect(h.cardEvents.last == "error" && h.notice == nil && h.session.canDismissAI)

  // A second failure keeps the way forward. An outdated card can no longer start work.
  await h.session.retryFailedAI(first.id)
  let second = try #require(h.session.failure)
  #expect(second.id != first.id && h.cardEvents.suffix(2) == ["processing", "error"])
  await h.session.retryFailedAI(first.id)
  #expect(sources.count == 2)
  #expect(!h.cardEvents.contains("hide"))

  await h.session.retryFailedAI(second.id)
  #expect(sources == Array(repeating: "Send the report", count: 3))
  #expect(h.session.failure == nil && h.aiResult?.canReplace == true)
  #expect(h.events.map(\.status) == ["modelFailed", "modelFailed", "resultReady"])
  #expect(Set(h.events.map(\.traceID)).count == 3)
  let log = String(decoding: try JSONEncoder().encode(h.events), as: UTF8.self)
  #expect(!log.contains("report"))
  await h.session.replaceAIResult()
  #expect(h.text == "Please send the report")
  await h.perform(.undo)
  #expect(h.text == "Send the report")
}

@Test(
  arguments: [ReplacementMethod.clipboardFree, .keyboard],
  [ShortcutAction.translation, .rewrite])
@MainActor func repeatingTheShortcutReplacesTheOriginalSelectionWithUndo(
  method: ReplacementMethod, action: ShortcutAction
) async throws {
  var generated = 0
  let h = SessionHarness("Send the report now", method: method) { _, _, _ in
    generated += 1
    return "Please send it"
  }
  defer { h.close() }
  h.resultMode = .suggestFirst
  h.field.selectText("Send the report")
  await h.session.handle(action, invocation: .shortcut).value
  #expect(h.aiResult?.repeatUses == .replace && h.text == "Send the report now")

  // Repeat inside the active replacement, independent of how long the runner takes to resume.
  var repeated: Task<Void, Never>?
  func repeatShortcut() {
    repeated = h.session.handle(action, invocation: .shortcut)
    #expect(!h.session.openingQuickActions && h.aiResult != nil)
  }
  if method == .keyboard {
    h.field.keyboardModifiers = {
      guard repeated == nil else { return [] }
      #expect(h.text == "Send the report now")
      repeatShortcut()
      return .maskCommand
    }
  } else {
    h.field.replacementDelay = .milliseconds(30)
    h.field.onReplacement = { repeatShortcut() }
  }
  await h.session.handle(action, invocation: .shortcut).value
  h.field.onReplacement = {}
  h.field.keyboardModifiers = { [] }
  let second = try #require(repeated)
  await second.value
  #expect(h.text == "Please send it now" && generated == 1)
  #expect(h.aiResult == nil && h.quickActions == nil && h.copiedResult == nil)
  #expect(
    h.notice
      == S.undoHint(CommandStatus.replaced.message, Preferences.shortcut(.undo).title))
  #expect(h.events.map(\.status) == ["resultReady", "replaced"])
  #expect(Set(h.events.map(\.traceID)).count == 1)
  await h.perform(.undo)
  #expect(h.text == "Send the report now")
}

private enum RepeatSource: CaseIterable { case same, otherText, otherPlace, nothing }

@Test(arguments: RepeatSource.allCases) @MainActor
private func repeatingTheShortcutCopiesOnlyWhileTheSameTextIsSelected(source: RepeatSource)
  async throws
{
  var generated: [String] = []
  let h = SessionHarness("page") { _, text, _ in
    generated.append(text)
    return "คำแปล \(generated.count)"
  }
  defer { h.close() }
  h.canReplaceAI = { false }
  h.readableSelection = "Read this article"
  h.hasSelection = true
  await h.session.handle(.translation, invocation: .shortcut).value
  #expect(h.aiResult?.canReplace == false && h.aiResult?.repeatUses == .copy)

  // Pim cannot watch this selection, so a click withdraws the promise but not the shortcut.
  h.session.contextChanged()
  #expect(h.aiResult?.repeatUses == nil && h.aiResult?.text == "คำแปล 1")
  switch source {
  case .same: break
  case .otherText: h.readableSelection = "Another article"
  case .otherPlace: h.field.origin = UUID()
  case .nothing:
    h.readableSelection = nil
    h.hasSelection = false
  }
  await h.session.handle(.translation, invocation: .shortcut).value
  switch source {
  case .same:
    #expect(h.copiedResult == "คำแปล 1" && h.aiResult == nil && generated.count == 1)
    #expect(h.events.map(\.status) == ["resultReady", "copied"])
  case .otherText, .otherPlace:
    #expect(h.copiedResult == nil && h.aiResult?.text == "คำแปล 2")
    #expect(generated == ["Read this article", h.readableSelection])
  case .nothing:
    #expect(h.copiedResult == nil && generated.count == 1)
    #expect(h.quickActions?.action == .translation && h.quickActions?.selection == nil)
  }
  #expect(h.text == "page" && !h.field.replacementStarted)
}

@Test(arguments: [false, true]) @MainActor
func repeatingTheShortcutAfterReplaceWasRevokedNeverWrites(reselected: Bool) async throws {
  var generated = 0
  let h = SessionHarness("same same") { _, _, _ in
    generated += 1
    return "different \(generated)"
  }
  defer { h.close() }
  h.readableSelection = "same"
  h.hasSelection = true
  h.range = NSRange(location: 0, length: 4)
  await h.session.handle(.translation, invocation: .shortcut).value
  #expect(h.aiResult?.repeatUses == .replace)
  h.range = NSRange(location: 5, length: 4)
  h.session.textDidChange()
  #expect(h.aiResult?.canReplace == false && h.aiResult?.repeatUses == nil)
  if reselected { h.range = NSRange(location: 0, length: 4) }
  await h.session.handle(.translation, invocation: .shortcut).value
  if reselected {
    #expect(h.copiedResult == "different 1" && generated == 1)
  } else {
    #expect(h.copiedResult == nil && h.aiResult?.text == "different 2")
  }
  #expect(h.text == "same same" && !h.field.replacementStarted)
}

@Test(arguments: [false, true]) @MainActor
func repeatingTheShortcutTooSoonLeavesTheNewAnswerToBeRead(readOnly: Bool) async throws {
  var generated: [String] = []
  let h = SessionHarness("Send it now", timeToSeeResult: .milliseconds(150)) { _, source, _ in
    generated.append(source)
    return "คำแปล \(generated.count)"
  }
  defer { h.close() }
  h.canReplaceAI = { !readOnly }
  func select(_ text: String) {
    h.field.selectText(text)
    h.readableSelection = text
    h.hasSelection = true
  }
  func press() async { await h.session.handle(.translation, invocation: .shortcut).value }
  select("Send it")
  await press()
  await press()
  #expect(h.text == "Send it now" && h.copiedResult == nil)
  #expect(h.aiResult?.text == "คำแปล 1" && generated == ["Send it"])

  // A new selection is a new request, however quickly it follows.
  select("now")
  await press()
  #expect(h.aiResult?.text == "คำแปล 2" && generated == ["Send it", "now"])
  try await Task.sleep(for: .milliseconds(180))
  await press()
  #expect(generated.count == 2 && h.aiResult == nil)
  #expect(h.copiedResult == (readOnly ? "คำแปล 2" : nil))
  #expect(h.text == (readOnly ? "Send it now" : "Send it คำแปล 2"))
}

@Test @MainActor func rewrittenTranslationBelongsToTheTranslateShortcut() async throws {
  var commands: [String] = []
  let h = SessionHarness("Send the report") { command, source, _ in
    commands.append(source)
    if command == .translation { return "ส่งรายงาน" }
    return source == "ส่งรายงาน" ? "กรุณาส่งรายงาน" : "Kindly send the report"
  }
  defer { h.close() }
  h.resultMode = .suggestFirst
  h.field.selectText(h.text)
  let options = Settings(ai: .init(target: .thai))
  await h.session.handle(.translation, settings: options, invocation: .shortcut).value
  await h.session.rewriteTranslation(tone: .formal)
  let rewrite = try #require(h.aiResult)
  #expect(rewrite.action == .rewrite && rewrite.command == .translation)
  await h.session.handle(.translation, settings: options, invocation: .shortcut).value
  #expect(h.text == "กรุณาส่งรายงาน" && commands.count == 2)
  await h.perform(.undo)

  // Rewrite is a different command, so it starts from the selected text as before.
  h.field.selectText(h.text)
  await h.session.handle(.translation, settings: options, invocation: .shortcut).value
  await h.session.rewriteTranslation(tone: .formal)
  await h.session.handle(.rewrite, invocation: .shortcut).value
  #expect(commands.last == "Send the report" && h.aiResult?.text == "Kindly send the report")
  #expect(h.text == "Send the report")
}

@Test(arguments: [false, true]) @MainActor
func pendingTranslateShortcutStopsOnBackOrCancellation(goBack: Bool) async throws {
  let h = SessionHarness("Send the report") { command, _, _ in
    command == .translation ? "ส่งรายงาน" : "กรุณาส่งรายงาน"
  }
  defer { h.close() }
  h.resultMode = .suggestFirst
  h.field.selectText(h.text)
  let options = Settings(ai: .init(target: .thai))
  await h.session.handle(.translation, settings: options, invocation: .shortcut).value
  let translation = try #require(h.aiResult)
  await h.session.rewriteTranslation(tone: .formal)
  let rewrite = try #require(h.aiResult)
  try #require(rewrite.rewriteOfTranslation && rewrite.repeatUses == .replace)

  let pending = h.session.handle(.translation, invocation: .shortcut)
  if goBack {
    h.session.backToTranslation()
  } else {
    pending.cancel()
  }
  await pending.value

  let expected = goBack ? translation : rewrite
  #expect(h.text == "Send the report" && !h.field.replacementStarted)
  #expect(h.aiResult?.id == expected.id && h.aiResult?.repeatUses == .replace)
  await h.session.handle(.translation, invocation: .shortcut).value
  #expect(h.text == expected.text && h.aiResult == nil)
}

@Test @MainActor func onlyTheRepeatedShortcutActsOnAnOpenAnswer() async throws {
  let restore = preserveDefaults(["shortcut.translation", "aiEnabled"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "shortcut.translation")
  Preferences.setAIEnabled(true)
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  var generated = 0
  let h = SessionHarness("Send it", method: .keyboard, input: input) { _, _, _ in
    generated += 1
    return "ส่งเลย"
  }
  defer { h.close() }
  // Route keys the way the app delegate does.
  func route() {
    if input.quickMode == .opening && !h.session.openingQuickActions { input.quickMode = nil }
    input.dismissesAIOnEscape = h.session.canDismissAI
  }
  h.onActiveWork = { active in
    input.hasActiveSessionWork = active
    route()
  }
  var presses = 0
  input.onActionAtPoint = { action, _, _ in
    presses += 1
    h.session.handle(action, invocation: .shortcut)
    route()
  }
  func key(_ code: CGKeyCode, _ flags: CGEventFlags = [], held: Bool = false) throws -> CGEvent {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    event.flags = flags
    event.setIntegerValueField(.keyboardEventAutorepeat, value: held ? 1 : 0)
    return event
  }
  func passes(_ event: CGEvent) -> Bool { input.handle(.keyDown, event) != nil }
  let chord: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
  h.field.selectText("Send it")
  #expect(try !passes(key(28, chord)))
  try await h.waitUntil { h.aiResult != nil && !h.session.openingQuickActions }

  // Holding the shortcut down is one press, however long the answer takes.
  for _ in 0..<5 { #expect(try !passes(key(28, chord, held: true))) }
  _ = try input.handle(.keyUp, key(28, chord))
  try await Task.sleep(for: .milliseconds(30))
  #expect(presses == 1 && generated == 1 && h.text == "Send it" && input.dismissesAIOnEscape)

  // The source app still owns every ordinary key while the answer is open.
  for event in try [key(36), key(36, .maskCommand), key(8, .maskCommand), key(48), key(123)] {
    #expect(passes(event))
  }
  input.paused = true
  #expect(try passes(key(28, chord)))
  input.paused = false
  try await Task.sleep(for: .milliseconds(30))
  #expect(presses == 1 && h.aiResult != nil && h.text == "Send it")

  let held = Changing(chord)
  h.field.keyboardModifiers = { held.value }
  #expect(try !passes(key(28, chord)))
  try await h.waitUntil { presses == 2 }
  try await Task.sleep(for: .milliseconds(20))
  // Quick Actions is not opening, so Return and Paste must not be held for it.
  #expect(try passes(key(36)) && passes(key(9, .maskCommand)))
  #expect(h.text == "Send it")
  held.value = []
  try await h.waitUntil { h.aiResult == nil }
  #expect(h.text == "ส่งเลย" && generated == 1 && presses == 2 && h.quickActions == nil)
}

@Test @MainActor func menuAndButtonCommandsAlwaysRunAgain() async throws {
  var generated = 0
  let h = SessionHarness("Send it") { _, _, _ in
    generated += 1
    return "ส่งเลย"
  }
  defer { h.close() }
  h.field.selectText("Send it")
  await h.session.handle(.translation, invocation: .shortcut).value
  await h.session.handle(.translation, invocation: .command).value
  #expect(generated == 2 && h.text == "Send it" && h.aiResult != nil)
}

private enum SelectionLoss: CaseIterable { case edited, moved, switchedApps }

@Test(arguments: SelectionLoss.allCases) @MainActor
private func tryingAgainAfterLosingTheSelectionOffersOnlyCopy(loss: SelectionLoss) async throws {
  var attempts = 0
  let h = SessionHarness("same same") { _, source, _ in
    attempts += 1
    #expect(source == "same")
    if attempts == 1 { throw CommandStatus.modelFailed }
    return "different"
  }
  defer { h.close() }
  h.resultMode = .replaceWhenPossible
  h.range = NSRange(location: 0, length: 4)
  await h.perform(.rewrite)
  let failure = try #require(h.session.failure)
  switch loss {
  case .edited: h.session.textDidChange(valueChanged: true)
  case .moved: h.range = NSRange(location: 5, length: 4)
  case .switchedApps: h.session.invalidate(preservingAIResult: true)
  }
  #expect(h.session.failure?.id == failure.id)
  await h.session.retryFailedAI(failure.id)
  #expect(h.aiResult?.text == "different" && h.aiResult?.canReplace == false)
  #expect(h.text == "same same" && !h.field.replacementStarted)
}

@Test @MainActor func voiceCanFollowTypingWithoutTriggeringLayoutConversion() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.type("wmp", mode: "Auto")
  try #require(h.activeWork)
  try #require(h.session.prepareForVoice())
  let voice = VoiceSession(field: h.field)
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.final(" 10:30"), for: id)
  try await Task.sleep(for: .milliseconds(300))
  #expect(h.text == "wmp 10:30")
  #expect(!h.activeWork)
}

@Test @MainActor func translatePreviewsEvenWithImmediateReplacementConfigured() async throws {
  let original = "Please send the report."
  let translated = "กรุณาส่งรายงาน"
  let h = SessionHarness(original) { _, _, _ in translated }
  defer { h.close() }
  h.range = NSRange(location: 0, length: original.utf16.count)
  h.resultMode = .replaceWhenPossible
  await h.perform(.translation)
  let preview = try #require(h.aiResult)
  #expect(preview.canReplace)
  #expect(preview.text == translated)
  #expect(h.text == original)
  await h.session.replaceAIResult()
  #expect(h.text == translated)
  await h.perform(.undo)
  #expect(h.text == original)
}

@Test @MainActor func rewriteUsesVerifiedTranslationAndUndoRestoresOriginal() async throws {
  let original = "Send 3 to ก้อง."
  let translated = "ส่ง 3 ให้ก้อง"
  let rewritten = "กรุณาส่ง 3 ให้ก้อง"
  let h = SessionHarness(original) { command, source, settings in
    if command == .translation {
      #expect(settings.ai.rewriteAfterTranslation)
      return translated
    }
    #expect(source == translated)
    #expect(settings.ai.rewriteLanguage == .thai)
    #expect(settings.ai.tone == .formal)
    return rewritten
  }
  defer { h.close() }
  h.field.selectText(original)
  h.hiddenNotices = [.rewrite, .translation]
  var options = AIOptions(target: .thai)
  options.rewriteAfterTranslation = true
  await h.session.handle(.translation, settings: Settings(ai: options)).value
  try #require(h.aiResult?.text == translated)
  await h.session.rewriteTranslation(tone: .formal)
  let result = try #require(h.aiResult)
  #expect(h.cardEvents == ["answer", "processing", "answer"])
  #expect(result.text == rewritten && result.original == translated)
  #expect(result.canReplace && h.text == original)
  #expect(h.events.last?.action == "rewrite")
  #expect(h.events.last?.traceID == h.events.first?.traceID)
  await h.session.replaceAIResult()
  await h.perform(.undo)
  #expect(h.text == original)
}

@Test @MainActor func resultRewriteKeepsTheTranslationWhenAShortAnswerChangesLanguage()
  async throws
{
  let original = "หวัดดี"
  let h = SessionHarness(original) { command, _, _ in
    command == .translation ? "Hello" : "สวัสดี"
  }
  defer { h.close() }
  h.field.selectText(original)
  await h.session.handle(.translation, settings: Settings(ai: .init(target: .english))).value
  let translation = try #require(h.aiResult)
  await h.session.rewriteTranslation(tone: .formal)
  let restored = try #require(h.aiResult)
  #expect(restored.id == translation.id && restored.text == "Hello")
  #expect(restored.inlineError != nil && restored.canReplace && h.text == original)
  #expect(h.events.last?.status == "translationMismatch")
}

@Test @MainActor func thaiTranslationRejectsAnUppercaseEnglishReply() async throws {
  let h = SessionHarness("I agree") { command, _, _ in
    command == .translation ? "ฉันเห็นด้วย" : "I AGREE"
  }
  defer { h.close() }
  h.field.selectText("I agree")
  await h.session.handle(.translation, settings: Settings(ai: .init(target: .thai))).value
  let translation = try #require(h.aiResult)
  await h.session.rewriteTranslation(tone: .formal)
  #expect(h.aiResult?.id == translation.id && h.aiResult?.inlineError != nil)
  await h.session.replaceAIResult()
  #expect(h.text == "ฉันเห็นด้วย")
}

@Test @MainActor func typingExpiresDuringTranslationRewriteWithoutCancellingIt() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("Send the report") { command, _, _ in
    if command == .translation { return "ส่งรายงาน" }
    return await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.field.selectText("Send the report")
  await h.session.handle(.translation, settings: Settings(ai: .init(target: .thai))).value
  h.field.view.setSelectedRange(NSRange(location: h.text.utf16.count, length: 0))
  h.session.typed("x", layout: .english, mode: "Auto")
  h.field.insert("x")
  h.session.textDidChange(valueChanged: true)
  let timer = try #require(h.expiry)
  let rewrite = Task { await h.session.rewriteTranslation(tone: .formal) }
  try await h.waitUntil { reply != nil }
  timer.fire()
  reply?.resume(returning: "โปรดส่งรายงาน")
  await rewrite.value
  #expect(h.aiResult?.text == "โปรดส่งรายงาน")
  h.session.dismissAIResult()
  #expect(!h.activeWork)
  #expect(!h.session.needsContextValidation)
}

@Test @MainActor func translatedLabelsCannotBecomeAnUnrelatedRewrite() async throws {
  let source = "Press Go and then Back"
  let translated = "กด Go แล้วกด Back"
  let h = SessionHarness(source) { command, _, _ in
    command == .translation ? translated : "Go back"
  }
  defer { h.close() }
  h.field.selectText(source)
  await h.session.handle(.translation, settings: Settings(ai: .init(target: .thai))).value
  let preview = try #require(h.aiResult)
  await h.session.rewriteTranslation(tone: .formal)
  #expect(h.aiResult?.id == preview.id && h.aiResult?.inlineError != nil)
  await h.session.replaceAIResult()
  #expect(h.text == translated)
}

@Test @MainActor func cancellingRewriteAllowsImmediateReplaceBeforeTheLateAnswer() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("Send the report") { command, _, _ in
    if command == .translation { return "ส่งรายงาน" }
    return await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.field.selectText("Send the report")
  await h.session.handle(.translation, settings: Settings(ai: .init(target: .thai))).value
  let rewrite = Task { await h.session.rewriteTranslation(tone: .professional) }
  try await h.waitUntil { reply != nil }
  #expect(h.session.cancelTranslationRewrite())
  await h.session.replaceAIResult()
  #expect(h.text == "ส่งรายงาน")
  reply?.resume(returning: "โปรดส่งรายงาน")
  await rewrite.value
  #expect(h.text == "ส่งรายงาน" && h.aiResult == nil)
  await h.perform(.undo)
  #expect(h.text == "Send the report")
}

@Test(arguments: [false, true], [false, true]) @MainActor
func unrelatedPublishedSelectionBlocksFallbackEvenWhenCleanupCannotRead(
  ax: Bool, caretReturnsDuringRead: Bool
) async {
  let h = SessionHarness("wmp abc", method: .keyboard)
  defer { h.close() }
  let caret = NSRange(location: 3, length: 0)
  let target = NSRange(location: 0, length: 3)
  let moved = NSRange(location: 4, length: 3)
  h.range = caret
  h.useClipboardWithoutFocus("wmp")
  if ax { h.field.axRefusal = .selectedText }

  var downs = 0
  h.field.keyboardEvents = { [unowned h] event in
    if event.type == .keyDown {
      downs += 1
      h.field.insert("ไทย")
    }
    return true
  }
  var beforeRead: Int?
  h.field.onContextRead = { [unowned h] in
    if let beforeRead {
      if h.field.rangeReadCount > beforeRead {
        h.field.onContextRead = {}
        h.field.canReadRange = true
        h.range = caret
      }
    } else if h.range == target {
      h.text = "wmp wmp"
      h.range = moved
      beforeRead = h.field.rangeReadCount
      h.field.canReadRange = false
      if caretReturnsDuringRead {
        h.field.rangeContext = { [unowned h] in h.field.context }
      }
    }
  }
  await h.perform(.layout)
  h.field.onContextRead = {}
  h.field.rangeContext = nil
  h.field.canReadRange = true
  #expect(beforeRead != nil && !h.field.replacementStarted)
  #expect(downs == 0 && h.clipboard.copies == 0 && h.clipboard.pastedText.isEmpty)
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(h.text == "wmp wmp" && h.keyboard == KeyboardLayout.english.rawValue)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

@Test(arguments: ["Manual", "Auto"], [true, false]) @MainActor
func selectedContinuationCannotAuthorizeAnAmbiguousPaste(mode: String, replaceAll: Bool)
  async throws
{
  let h = SessionHarness("private") { _, _, _ in "Hello" }
  defer { h.close() }
  h.field.selectText("private")
  await h.perform(.rewrite)
  h.type(" Jane", mode: mode)
  h.field.selectText("Jane")
  h.session.textDidChange()
  try #require(h.text == "Hello Jane" && h.range == NSRange(location: 6, length: 4))
  h.field.replacementStarted = false
  // Both edits can arrive as a single value callback with no further selection notification.
  if replaceAll { h.field.selectText("Hello Jane") }
  h.field.insert(replaceAll ? "Hello Bob" : "Bob")
  h.session.textDidChange(valueChanged: true)
  try #require(h.text == "Hello Bob" && h.range == NSRange(location: 9, length: 0))
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(!h.field.replacementStarted)
  #expect(h.text == "Hello Bob")
  #expect(!h.session.showsUndoNotice)
  h.text = "Hello Jane"
  await h.perform(.undo)
  #expect(!h.field.replacementStarted && h.text == "Hello Jane")
}

@Test(arguments: ["Manual", "Auto"], [" Jane", "."]) @MainActor
func undoPreservesTypingAtTheResultCaretBeforeExistingText(mode: String, tail: String) async throws
{
  let h = SessionHarness("private" + tail) { _, _, _ in "Hello" }
  defer { h.close() }
  h.field.selectText("private")
  await h.perform(.rewrite)
  try #require(h.text == "Hello" + tail && h.range == NSRange(location: 5, length: 0))
  h.type(" Bob", mode: mode)
  h.session.textDidChange(valueChanged: true)
  try #require(h.text == "Hello Bob" + tail)
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.undone.message)
  #expect(h.text == "private Bob" + tail)
}

@Test(arguments: ["Manual", "Auto"], [true, false]) @MainActor
func existingTailCannotAuthorizeAnAmbiguousPaste(mode: String, replaceAll: Bool) async throws {
  for notification in ["value", "none", "reverted"] {
    let h = SessionHarness("private") { _, _, _ in "Hello" }
    defer { h.close() }
    h.range = NSRange(location: 7, length: 0)
    h.type(" Jane", mode: mode)
    h.field.selectText("private")
    await h.perform(.rewrite)
    try #require(h.text == "Hello Jane" && h.session.showsUndoNotice)
    h.field.selectText("Jane")
    h.session.textDidChange()
    h.field.replacementStarted = false
    if replaceAll { h.field.selectText("Hello Jane") }
    h.field.insert(replaceAll ? "Hello Bob" : "Bob")
    if notification != "none" { h.session.textDidChange(valueChanged: true) }
    try #require(h.text == "Hello Bob" && h.range == NSRange(location: 9, length: 0))
    if notification == "reverted" {
      h.text = "Hello Jane"
      h.session.textDidChange(valueChanged: true)
    }
    await h.perform(.undo)
    #expect(h.statuses.last == CommandStatus.noUndo.message)
    #expect(!h.field.replacementStarted)
    #expect(h.text == (notification == "reverted" ? "Hello Jane" : "Hello Bob"))
    #expect(!h.session.showsUndoNotice)
    h.text = "Hello Jane"
    await h.perform(.undo)
    #expect(h.statuses.last == CommandStatus.noUndo.message)
    #expect(!h.field.replacementStarted && h.text == "Hello Jane")
  }
}

@Test(arguments: [ShortcutAction.layout, .undo], [1, 7])
@MainActor func typingCancelsQueuedCommandWithoutHidingPartialRetype(
  queuedAction: ShortcutAction, event: Int
) async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  if event == 1 { h.hiddenNotices = [.layout] }
  h.session.typed("wmp", layout: .english, mode: "Manual")
  var queued: Task<Void, Never>?
  h.clipboard.onCopyAttempt = { [unowned h] in
    queued = h.session.handle(queuedAction, settings: .init())
  }
  h.terminal.onKeyDown = { [unowned h] in
    guard h.terminal.events == event else { return }
    h.terminal.line += "x"
    h.session.typed("x", layout: .english, mode: "Manual")
  }
  await h.perform(.layout)
  let waiter = try #require(queued)
  await waiter.value
  #expect(h.terminal.line == (event == 1 ? "wmx" : "ไx"))
  #expect(h.terminal.events == event + 1)
  #expect(h.seenNotices == [CommandStatus.unverified.message])
  #expect(!h.session.showsUndoNotice)
  #expect(h.counted.isEmpty)
  #expect(h.activeWork)
}

@Test(arguments: [ShortcutAction.layout, .undo], [true, false])
@MainActor func queuedTapResolvesBeforePartialRetypeWarning(
  queuedAction: ShortcutAction, typing: Bool
) async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  h.hiddenNotices = [.layout]
  let input = h.terminal.input
  let key = try #require(
    CGEvent(keyboardEventSource: nil, virtualKey: typing ? 7 : 123, keyDown: true))
  key.flags = []
  input.hasActiveSessionWork = true
  input.onInvalidate = { [weak h] in h?.session.contextChanged() }
  input.onTyping = { [weak h] _, _, _ in
    h?.session.typed("x", layout: .english, mode: "Manual")
  }
  var queued: Task<Void, Never>?
  h.clipboard.onCopyAttempt = { [unowned h] in
    queued = h.session.handle(queuedAction, settings: .init())
  }
  var injected = false
  h.terminal.onPIDRead = { [unowned h] in
    guard !injected, h.terminal.events == 2 else { return }
    injected = true
    #expect(input.handle(.keyDown, key) != nil)
    #expect(input.hasPendingInput)
    if typing { h.terminal.line += "x" }
  }
  await h.perform(.layout)
  let waiter = try #require(queued)
  await waiter.value
  #expect(injected && h.terminal.events == 2)
  #expect(h.terminal.line == (typing ? "wmx" : "wm"))
  #expect(h.seenNotices == (typing ? [CommandStatus.unverified.message] : []))
  #expect(!h.session.showsUndoNotice)
}

@Test(arguments: [true, false]) @MainActor
func expiredUndoRecoversOnlyItsOwnArrowSelection(moved: Bool) async throws {
  let h = SessionHarness("prefix wmp", method: .keyboard)
  defer { h.close() }
  await h.perform(.layout)
  try #require(h.text == "prefix ไทย")
  let deadline = try #require(h.timers.first)
  h.field.rejectsSelect = true
  var keys: [Int64] = []
  h.field.keyboardEvents = { [unowned h] event in
    guard event.type == .keyDown else { return true }
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    keys.append(code)
    switch code {
    case 123:
      h.field.view.moveLeftAndModifySelection(nil)
      h.session.textDidChange()
      deadline.fire()
      if moved {
        h.field.selectText("prefix")
        h.session.textDidChange()
      }
    case 124:
      h.field.view.moveRight(nil)
    default:
      Issue.record("Expired Undo must not post a content key")
      return false
    }
    return true
  }
  await h.perform(.undo)
  #expect(keys == (moved ? [123] : [123, 124]))
  #expect(h.text == "prefix ไทย")
  h.field.insert("x")
  #expect(h.text == (moved ? "x ไทย" : "prefix ไทยx"))
}

@Test(arguments: [false, true], [nil, "key", "notice"]) @MainActor
func sessionAutoReadbackAfterTyping(beforePublication: Bool, slow: String?) async throws {
  let h = SessionHarness("", method: .keyboard)
  defer { h.close() }
  var chunks = [String]()
  h.field.keyboardEvents = { event in
    if event.type == .keyDown, let text = NSEvent(cgEvent: event)?.characters {
      chunks.append(text)
    }
    return true
  }
  h.type("wmp ", mode: "Auto")
  try await h.waitUntil { !chunks.isEmpty }
  func typeNextKey() {
    let type = { h.session.typed("a", layout: .english, mode: "Auto", asynchronous: true) }
    if slow == "key" { h.withSlowFocus(type) } else { type() }
  }
  if beforePublication { typeNextKey() }
  h.field.insert(try #require(chunks.first))
  h.field.insert("a")
  if !beforePublication { typeNextKey() }
  let notice = { h.session.textDidChange(valueChanged: true) }
  if slow == "notice" { h.withSlowFocus(notice) } else { notice() }
  try await h.waitUntil { !h.events.isEmpty }
  #expect(chunks == ["ไทย "])
  #expect(h.text == "ไทย a")
  #expect(h.statuses == [CommandStatus.replaced.message])
  #expect(h.commands.hasUndo)
  #expect(!h.commands.canRepeatLayout)
  // The key whose place could not be read starts no Typing run.
  #expect(h.commands.hasTypingRun == (slow != "key"))
  #expect(h.keyboard == KeyboardLayout.thai.rawValue)
  h.field.useKeyboardTransport()
  await h.perform(.undo)
  #expect(h.text == "wmp a")
}

@Test(arguments: [false, true]) @MainActor
func autoRechecksAConfirmedSuffixOrEditorCollapseDuringRead(collapse: Bool) async throws {
  let h = SessionHarness("", method: .keyboard)
  defer { h.close() }
  var chunks = [String]()
  h.field.keyboardEvents = { event in
    if event.type == .keyDown, let text = NSEvent(cgEvent: event)?.characters {
      chunks.append(text)
    }
    return true
  }
  h.type("wmp ", mode: "Auto")
  try await h.waitUntil { !chunks.isEmpty }
  let result = try #require(chunks.first)
  let range = NSRange(location: 0, length: result.utf16.count)
  if !collapse { h.session.typed("a", layout: .english, mode: "Auto", asynchronous: true) }
  h.field.insert(result)
  if collapse { h.range = range }
  var advanced = false
  h.field.afterRead = { [unowned h] observed in
    guard observed == range else { return }
    h.field.afterRead = nil
    advanced = true
    if collapse { h.range = range.endCaret } else { h.field.insert("a") }
  }
  try await h.waitUntil { !h.events.isEmpty }
  #expect(advanced && chunks == ["ไทย "])
  #expect(h.text == (collapse ? "ไทย " : "ไทย a"))
  #expect(h.statuses == [CommandStatus.replaced.message])
  #expect(h.commands.hasUndo && h.keyboard == KeyboardLayout.thai.rawValue)
  h.field.useKeyboardTransport()
  await h.perform(.undo)
  #expect(h.text == (collapse ? "wmp " : "wmp a"))
}

@Test(arguments: [ShortcutAction.quickActions, .translation, .rewrite], [false, true]) @MainActor
func sessionAIWaitsForSubmittedLayout(action: ShortcutAction, automatic: Bool) async throws {
  let h = SessionHarness(automatic ? "" : "wmp")
  defer { h.close() }
  h.field.replacementDelay = .milliseconds(80)
  if automatic {
    h.type("wmp ", mode: "Auto")
  } else {
    _ = h.session.handle(.layout, settings: .init())
  }
  try await h.waitUntil { h.field.replacementStarted }
  try #require(h.text == (automatic ? "wmp " : "wmp"))
  await h.perform(action)
  let settledAtInvocation = h.commands.hasUndo
  try await h.waitUntil { h.text == (automatic ? "ไทย " : "ไทย") }
  #expect(settledAtInvocation)
  #expect(h.statuses.first == CommandStatus.replaced.message)
  #expect(h.commands.hasUndo)
  #expect(!h.commands.canRepeatLayout)
  #expect(h.keyboard == KeyboardLayout.thai.rawValue)
  #expect((h.quickActions != nil) == (action == .quickActions))
  await h.perform(.undo)
  #expect(h.text == (automatic ? "wmp " : "wmp"))
}

@Test(arguments: [
  "typed", "queued", "caret", "focus", "queuedUndo", "queuedLayout", "queuedAI", "unchanged",
])
@MainActor func sessionAutoChecksEachChunk(change: String) async throws {
  let h = SessionHarness("", method: .keyboard)
  defer { h.close() }
  h.hiddenNotices = [.layout]
  var chunks = [String]()
  h.field.keyboardEvents = { [unowned h] event in
    if event.type == .keyDown, let text = NSEvent(cgEvent: event)?.characters {
      chunks.append(text)
      if chunks.count > 1 { h.field.insert(text) }
    }
    return true
  }
  let source = "l;ylfu l;ylfu l;ylfu "
  let work = try h.startAuto(source)
  try await h.waitUntil { !chunks.isEmpty }
  let first = try #require(chunks.first)
  try #require(first.utf16.count < source.utf16.count)
  let followUp: Task<Void, Never>? =
    switch change {
    case "queuedUndo": h.session.handle(.undo, settings: .init())
    case "queuedLayout": h.session.handle(.layout, settings: .init())
    case "queuedAI": h.session.handle(.rewrite, settings: .init())
    default: nil
    }
  h.field.insert(first)
  let after = h.range
  switch change {
  case "typed", "queuedUndo":
    h.session.typed("a", layout: .english, mode: "Auto", asynchronous: true)
  case "queued", "queuedLayout", "queuedAI":
    h.commands.pendingTypingUnits = { 1 }
  case "caret":
    h.range = NSRange(location: 1, length: 0)
    h.session.textDidChange()
    h.range = after
  case "focus":
    let origin = h.field.origin
    h.field.origin = UUID()
    h.session.validateContext()
    h.field.origin = origin
  default: break
  }
  await work.value
  await followUp?.value
  if change == "unchanged" {
    #expect(h.text == "สวัสดี สวัสดี สวัสดี ")
    #expect(h.statuses == [CommandStatus.replaced.message])
    #expect(h.commands.hasUndo)
  } else {
    #expect(chunks == [first])
    #expect(h.text == first)
    #expect(h.statuses == [CommandStatus.unverified.message])
    #expect(h.notice == CommandStatus.unverified.message)
    #expect(!h.commands.hasUndo)
    #expect(h.keyboard == KeyboardLayout.english.rawValue)
    #expect(h.clipboard.copies == 0 && h.terminal.events == 0)
    if change == "typed" || change == "queuedUndo" {
      #expect(h.commands.hasTypingRun)
    }
  }
}

@Test(arguments: ["before", "after", "mismatch", "changed", "moved"]) @MainActor
func sessionDelayedLayoutVerifiesOnlyTheTypedSuffix(timing: String) async throws {
  let h = SessionHarness("hello ")
  defer { h.close() }
  h.field.replacementDelay = .milliseconds(60)
  let work = try h.startAuto("wmp ")
  try await h.waitUntil { h.field.replacementStarted }
  let suffix = "a👋"
  var typingExpiry: Timer?
  func typeSuffix() {
    h.session.typed(suffix, layout: .english, mode: "Auto", asynchronous: true)
    typingExpiry = h.expiry
  }
  if timing == "before" { typeSuffix() }
  h.field.onReplacement = {
    h.field.insert(timing == "mismatch" ? "b👋" : suffix)
    if timing == "changed" { h.text = "hello xxx " + suffix }
    if timing == "moved" { h.range = NSRange(location: 1, length: 0) }
    if timing != "before" { typeSuffix() }
  }
  try await h.waitUntil { h.text.hasSuffix("👋") }
  h.field.onReplacement = {}
  await work.value
  if timing == "before" || timing == "after" {
    #expect(h.text == "hello ไทย " + suffix)
    #expect(h.statuses == [CommandStatus.replaced.message])
    #expect(h.commands.hasUndo && !h.commands.canRepeatLayout)
    #expect(h.keyboard == KeyboardLayout.thai.rawValue)
    #expect(h.commands.hasTypingRun)
    #expect(typingExpiry?.isValid == true)
    h.field.replacementDelay = nil
    await h.perform(.undo)
    #expect(h.text == "hello wmp " + suffix)
  } else {
    #expect(h.statuses == [CommandStatus.unverified.message])
    #expect(h.notice == CommandStatus.unverified.message)
    #expect(!h.commands.hasUndo)
    #expect(h.keyboard == KeyboardLayout.english.rawValue)
  }
}

@Test @MainActor func submittedAutoKeepsANewerNoticeAndCountsOnce() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.field.replacementDelay = .milliseconds(10)
  h.field.onReplacement = { [unowned h] in h.session.showNotice("newer") }
  try await h.startAuto("wmp ").value
  #expect(h.text == "ไทย ")
  #expect(h.notice == "newer")
  #expect(h.statuses == [CommandStatus.replaced.message])
}

@Test @MainActor func translationExpiryDoesNotCancelAnActiveRewrite() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("Send the report") { command, _, _ in
    if command == .translation { return "ส่งรายงาน" }
    return await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.field.selectText(h.text)
  await h.perform(.translation)
  let expiry = try #require(h.expiry)
  let rewrite = Task { await h.session.rewriteTranslation(tone: .formal) }
  try await h.waitUntil { reply != nil }
  expiry.fire()
  reply?.resume(returning: "โปรดส่งรายงาน")
  await rewrite.value
  #expect(h.aiResult?.text == "โปรดส่งรายงาน")
  h.session.backToTranslation()
  #expect(h.aiResult?.text == "ส่งรายงาน")
}

@Test @MainActor func switchingAppsAllowsAnotherRewriteBeforeTheCancelledReply() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("Send the report") { command, _, settings in
    if command == .translation { return "ส่งรายงาน" }
    if settings.ai.tone == .formal { return "โปรดส่งรายงาน" }
    return await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.field.selectText(h.text)
  await h.perform(.translation)
  let first = Task { await h.session.rewriteTranslation(tone: .friendly) }
  try await h.waitUntil { reply != nil }
  h.session.invalidate(preservingAIResult: true)
  #expect(h.aiResult?.text == "ส่งรายงาน" && h.aiResult?.canReplace == false)
  await h.session.rewriteTranslation(tone: .formal)
  reply?.resume(returning: "ช่วยส่งรายงานหน่อย")
  await first.value
  #expect(h.aiResult?.text == "โปรดส่งรายงาน" && h.aiResult?.canReplace == false)
  h.session.copyAIResult()
  #expect(h.copiedResult == "โปรดส่งรายงาน" && h.text == "Send the report")
}

@Test(arguments: [false, true]) @MainActor
func preservedTranslationOnlyRewritesWhileAIIsEnabledAndActive(paused: Bool) async throws {
  let restore = preserveDefaults(["aiEnabled"])
  defer { restore() }
  Preferences.setAIEnabled(true)
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  var tones: [RewriteTone] = []
  let h = SessionHarness("Send the report", input: input) { command, _, settings in
    if command == .translation { return "ส่งรายงาน" }
    tones.append(settings.ai.tone)
    return "โปรดส่งรายงาน"
  }
  defer { h.close() }
  h.field.selectText(h.text)
  await h.perform(.translation)
  let id = try #require(h.aiResult?.id)

  if paused {
    input.paused = true
  } else {
    Preferences.setAIEnabled(false)
  }
  h.session.invalidate(preservingAIResult: true)
  await h.session.rewriteTranslation(tone: .concise, id: id)
  #expect(tones.isEmpty)
  #expect(h.aiResult?.id == id && h.aiResult?.canReplace == false)

  Preferences.setAIEnabled(true)
  input.paused = false
  await h.session.rewriteTranslation(tone: .formal, id: id)
  #expect(tones == [.formal])
  #expect(h.aiResult?.text == "โปรดส่งรายงาน" && h.aiResult?.canReplace == false)
}

@Test @MainActor func typingExpiryKeepsASlowDirectRewriteForCopy() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("original") { _, _, _ in
    await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.field.selectText(h.text)
  let work = h.session.handle(.rewrite)
  try await h.waitUntil { reply != nil }
  h.range = NSRange(location: h.text.utf16.count, length: 0)
  h.type("x", mode: "Auto")
  #expect(h.expiry?.isValid == true)
  h.expiry?.fire()
  reply?.resume(returning: "Rewritten")
  await work.value
  #expect(h.aiResult?.canReplace == false)
  await h.session.replaceAIResult()
  h.session.copyAIResult()
  #expect(h.text == "originalx" && h.copiedResult == "Rewritten")
}

@Test(arguments: [false, true]) @MainActor
func editSuccessfulSelectionUsesSourceDefaultsAfterOneTimeChoices(rewrite: Bool) async throws {
  let restore = preserveDefaults(["appAI", "translationTarget"])
  defer { restore() }
  let bundle = "com.example.source"
  Preferences.setAppAI(.init(tone: .formal), for: bundle)
  Preferences.setTranslationTarget(.thai)
  let h = SessionHarness("ส่งรายงาน") { command, _, _ in
    command == .translation ? "Send the report" : "Please send the report"
  }
  defer { h.close() }
  h.sourceBundle = bundle
  h.field.selectText(h.text)
  await h.perform(.quickActions)
  let selection = try #require(h.quickActions?.selection)
  var options = AIOptions(tone: .concise, target: .english)
  options.rewriteAfterTranslation = true
  await h.session.handle(
    .translation, settings: Settings(ai: options), invocation: .choice(selection)
  ).value
  #expect(h.aiResult?.options == options)
  if rewrite {
    await h.session.rewriteTranslation(tone: .friendly)
    try #require(h.aiResult?.rewriteOfTranslation == true)
  }
  let id = try #require(h.aiResult?.id)
  let edit = try #require(h.session.originalInput(for: id))
  let original = try #require(edit.original)
  h.session.dismissAIResult()

  var request: AIOptions?
  let input = QuickInputModel { _, _, options in
    request = options
    return .success(("โปรดส่งรายงาน", nil))
  }
  let quick = QuickActionsWindow(model: input, panel: AIFloatingPanel())
  defer { quick.hide() }
  quick.openInput(
    original, for: .translation, options: edit.options, anchor: edit.anchor,
    bundle: edit.sourceBundle)
  #expect(input.text == "ส่งรายงาน")
  #expect(input.options == AIOptions(tone: .formal, preferredTarget: .thai))
  input.edit("ส่งรายงานวันนี้")
  quick.openInput(
    "Other selection", for: .translation, options: options, anchor: nil, bundle: nil)
  #expect(input.text == "ส่งรายงานวันนี้")
  input.run(.rewrite)
  try await waitForQuickInput { input.phase == .ready }
  #expect(request == AIOptions(tone: .formal, preferredTarget: .thai))
}

@Test @MainActor func englishRewriteWithThaiNameRestoresVerifiedTranslation() async throws {
  let h = SessionHarness("Send to Somchai") { command, _, _ in
    command == .translation ? "ส่งให้สมชาย" : "Send to สมชาย"
  }
  defer { h.close() }
  h.field.selectText("Send to Somchai")
  await h.session.handle(.translation, settings: Settings(ai: .init(target: .thai))).value
  let translation = try #require(h.aiResult)
  await h.session.rewriteTranslation(tone: .formal)
  #expect(h.aiResult?.id == translation.id && h.aiResult?.inlineError != nil)
  await h.session.replaceAIResult()
  #expect(h.text == "ส่งให้สมชาย")
}

@Test(arguments: [ShortcutAction.rewrite, .translation], [false, true]) @MainActor
func selectionPreflightKeepsItsSourceWhenTheFieldChanges(
  action: ShortcutAction, sameDestination: Bool
) async {
  var seen: [String] = []
  let h = SessionHarness("later") { _, text, _ in
    seen.append(text)
    return "answer"
  }
  defer { h.close() }
  h.hasSelection = true
  h.readableSelection = "first"
  h.canReplaceAI = { sameDestination }
  h.field.selectText("later")
  await h.perform(action)
  #expect(seen == ["first"])
  #expect(h.aiResult?.original == "first" && h.aiResult?.canReplace == false)
  await h.session.replaceAIResult()
  #expect(h.text == "later" && !h.field.replacementStarted)
  h.session.copyAIResult()
  #expect(h.copiedResult == "answer")
}

@Test @MainActor func shortcutCannotAdoptASelectionThatAppearedAfterPreflight() async {
  let h = SessionHarness("later") { _, _, _ in
    Issue.record("The shortcut had no selection")
    return "answer"
  }
  defer { h.close() }
  h.canReplaceAI = { false }
  h.field.selectText("later")
  await h.session.handle(.rewrite, invocation: .shortcut).value
  #expect(h.quickActions?.action == .rewrite && h.quickActions?.selection == nil)
  #expect(h.aiResult == nil && h.text == "later")
}

/// An article that is selected whole used to open the same empty window as no selection at all.
@Test(arguments: [ShortcutAction.quickActions, .rewrite, .translation, .check], [false, true])
@MainActor func aSelectionThatIsTooLongSaysSo(action: ShortcutAction, isFloating: Bool) async {
  let h = SessionHarness("page") { _, _, _ in
    Issue.record("Nothing was read")
    return "answer"
  }
  defer { h.close() }
  h.canReplaceAI = { false }
  h.hasSelection = true
  h.selectionIsTooLong = true
  let page = AXUIElementCreateApplication(999_985)
  h.drag = .init(
    element: page, focus: page, window: nil, range: NSRange(location: 0, length: 20_000),
    marker: nil, bounds: CGRect(x: 0, y: 0, width: 40, height: 20))
  let invocation: CommandSession.Invocation =
    isFloating ? .floating(original: h.drag, isCurrent: { true }) : .shortcut
  await h.session.handle(action, invocation: invocation).value
  #expect(h.statuses == [CommandStatus.modelInputTooLong.message])
  #expect(h.quickActions == nil && h.aiResult == nil && h.text == "page")
}

@Test(arguments: [ShortcutAction.quickActions, .rewrite, .translation]) @MainActor
func rangeOnlyPreflightCannotReadAnotherField(action: ShortcutAction) async {
  var inputs: [String] = []
  let h = SessionHarness("source") { _, text, _ in
    inputs.append(text)
    return "answer"
  }
  defer { h.close() }
  h.field.selectText("source")
  h.hasSelection = true
  let origin = h.field.origin
  h.canReplaceAI = { [unowned h] in h.field.origin == origin }
  h.onContextRead(1) { [unowned h] in
    h.field.origin = UUID()
    h.text = "other!"
    h.field.selectText("other!")
  }
  await h.session.handle(action, invocation: .shortcut).value
  #expect(h.field.rangeReadCount == 0)
  #expect(inputs.isEmpty)
  #expect(h.quickActions == nil && h.cardEvents.isEmpty)
  #expect(h.text == "other!" && !h.field.replacementStarted)
}

@Test(arguments: [ShortcutAction.rewrite, .translation]) @MainActor
func staleIndexedReadKeepsShortcutSourceForCopy(action: ShortcutAction) async {
  var inputs: [String] = []
  let h = SessionHarness("source") { _, text, _ in
    inputs.append(text)
    return "answer"
  }
  defer { h.close() }
  h.field.selectText("source")
  h.hasSelection = true
  h.readableSelection = "source"
  let origin = h.field.origin
  h.canReplaceAI = { [unowned h] in h.field.origin == origin }
  h.onContextRead(2) { [unowned h] in
    h.field.origin = UUID()
    h.text = "other!"
    h.field.selectText("other!")
  }
  await h.session.handle(action, invocation: .shortcut).value
  #expect(inputs == ["source"] && h.aiResult?.canReplace == false)
  await h.session.replaceAIResult()
  #expect(h.text == "other!" && !h.field.replacementStarted)
  h.session.copyAIResult()
  #expect(h.copiedResult == "answer")
}

@Test(arguments: [ShortcutAction.quickActions, .translation]) @MainActor
func readOnlyChoiceRejectsIdenticalTextInAnotherField(action: ShortcutAction) async throws {
  var calls = 0
  let h = SessionHarness("source") { command, _, _ in
    if command == .translation { throw TranslationFailure.undeterminedLanguage }
    calls += 1
    return "answer"
  }
  defer { h.close() }
  h.field.selectText("source")
  h.hasSelection = true
  h.readableSelection = "source"
  h.canReplaceAI = { false }
  await h.perform(action)
  let choice = try #require(h.quickActions?.selection)
  try #require(choice.writable == nil)
  h.field.origin = UUID()
  h.canReplaceAI = { true }
  await h.session.handle(.rewrite, invocation: .choice(choice)).value
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(calls == 0 && h.aiResult == nil && !h.field.replacementStarted)
}

@Test(arguments: [
  (ShortcutAction.quickActions, false), (.rewrite, false), (.translation, false),
  (.rewrite, true), (.translation, true),
]) @MainActor
func dismissDuringSelectionRecheckStopsDispatch(action: ShortcutAction, choosing: Bool)
  async throws
{
  var calls = 0
  let h = SessionHarness("source") { _, _, _ in
    calls += 1
    return "answer"
  }
  defer { h.close() }
  h.field.selectText("source")
  var invocation = CommandSession.Invocation.shortcut
  if choosing {
    await h.perform(.quickActions)
    invocation = .choice(try #require(h.quickActions?.selection))
    h.quickActions = nil
  }
  h.onContextRead(choosing ? 4 : 3) { [unowned h] in h.session.dismissAIResult() }
  let task = h.session.handle(action, invocation: invocation)
  await task.value
  #expect(task.isCancelled)
  #expect(h.quickActions == nil && h.cardEvents.isEmpty)
  #expect(calls == 0)
  #expect(h.text == "source" && h.counted.isEmpty && !h.session.canDismissAI)
}

@Test(arguments: [ShortcutAction.quickActions, .translation]) @MainActor
func quickChoiceRejectsAReboundDestinationWithMatchingText(action: ShortcutAction) async throws {
  var calls = 0
  let h = SessionHarness("same") { command, _, _ in
    if command == .translation { throw TranslationFailure.undeterminedLanguage }
    calls += 1
    return "replacement"
  }
  defer { h.close() }
  h.field.selectText("same")
  var sameWindow = true
  h.canReplaceAI = { sameWindow }
  await h.perform(action)
  let choice = try #require(h.quickActions?.selection)
  try #require(choice.writable != nil)
  // The editor kept its logical origin, but the original AX destination no longer matches.
  sameWindow = false
  h.canReplaceAI = { true }
  await h.session.handle(.rewrite, invocation: .choice(choice)).value
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(calls == 0 && h.text == "same" && !h.field.replacementStarted)
}

@Test(arguments: [ShortcutAction.quickActions, .rewrite], [false, true]) @MainActor
func dismissDuringSelectionLookupNeverStartsWork(action: ShortcutAction, selected: Bool) async {
  var calls = 0
  let h = SessionHarness("source") { _, _, _ in
    calls += 1
    return "answer"
  }
  defer { h.close() }
  if selected { h.field.selectText("source") }
  h.field.onContextRead = { [unowned h] in
    h.field.onContextRead = {}
    h.session.dismissAIResult()
  }
  let task = h.session.handle(action, invocation: .shortcut)
  await task.value
  #expect(task.isCancelled)
  #expect(h.quickActions == nil && h.cardEvents.isEmpty && calls == 0)
  #expect(h.text == "source" && h.counted.isEmpty && !h.session.canDismissAI)
}

@Test @MainActor func reviewedReplacementRequiresTheExactSelectedUnits() async {
  let h = SessionHarness("\u{00C5}") { _, _, _ in "answer" }
  defer { h.close() }
  h.field.selectText(h.text)
  await h.perform(.translation)
  #expect(h.aiResult?.canReplace == true)
  h.text = "\u{212B}"
  h.field.selectText(h.text)
  await h.session.replaceAIResult()
  #expect(h.text.utf16.elementsEqual("\u{212B}".utf16))
  #expect(h.aiResult?.canReplace == false && !h.field.replacementStarted)
}

@Test(arguments: [
  "Send the reports\nThen call me back.", "Send the reports\n\n\tThen call me back.",
  "พรุ่งนี้เช้าผมจะส่งรายงานให้ครับ\nรบกวนช่วยตรวจให้ด้วยนะครับ",
]) @MainActor
func aLineAfterAFullChunkArrivesInAWebPage(answer: String) async {
  let h = SessionHarness("source", method: .keyboard) { _, _, _ in answer }
  defer { h.close() }
  h.resultMode = .replaceWhenPossible
  h.field.selectText("source")
  h.field.keyboardEvents = { [unowned h] event in
    guard event.type == .keyDown, let text = NSEvent(cgEvent: event)?.characters else {
      return true
    }
    // Measured in Chrome 159 and WebKit: the line break counts as Return, its chunk is lost.
    h.field.insert(text.first?.isNewline == true ? "\n" : text)
    return true
  }
  await h.perform(.rewrite)
  #expect(h.text == answer)
  #expect(h.statuses.last == CommandStatus.replaced.message && h.commands.hasUndo)
}

@Test(arguments: [
  ("first\nsource", "\nsource", "firstbetter"),
  ("first\r\n\n\tsource\n", "\r\n\n\tsource\n", "firstbetter\n"),
  ("first\n  source ", "\n  source ", "first  better "),
]) @MainActor
func aTypedAnswerLeavesOutTheLineBreakItsSelectionStartsWith(
  text: String, selection: String, expected: String
) async {
  let h = SessionHarness(text, method: .keyboard) { _, _, _ in "better" }
  defer { h.close() }
  h.resultMode = .replaceWhenPossible
  h.field.selectText(selection)
  h.field.keyboardEvents = { [unowned h] event in
    guard event.type == .keyDown, let text = NSEvent(cgEvent: event)?.characters else {
      return true
    }
    // Measured in Chrome 159 and WebKit: the line break counts as Return, its chunk is lost.
    h.field.insert(text.first?.isNewline == true ? "\n" : text)
    return true
  }
  await h.perform(.rewrite)
  #expect(h.text == expected)
  #expect(h.statuses.last == CommandStatus.replaced.message && h.commands.hasUndo)
}

@Test(arguments: [false, true]) @MainActor
func keyboardUndoVerifiesTheLeadingLineBreakAfterATypedRewrite(webInput: Bool) async throws {
  let original = "first\nsource"
  let selection = "\nsource"
  let h = SessionHarness(original, method: .keyboard) { _, _, _ in "better" }
  defer { h.close() }
  h.field.selectText(selection)
  var payloads: [String] = []
  h.field.keyboardEvents = { [unowned h] event in
    guard event.type == .keyDown else { return true }
    #expect(event.getIntegerValueField(.keyboardEventKeycode) == 0)
    guard let text = NSEvent(cgEvent: event)?.characters else {
      Issue.record("Missing Unicode payload")
      return false
    }
    payloads.append(text)
    // A web input treats a leading line break as Return and drops the rest of the chunk.
    h.field.insert(webInput && text.first?.isNewline == true ? "\n" : text)
    return true
  }

  await h.perform(.rewrite)
  try #require(h.text == "firstbetter" && h.commands.hasUndo)
  try #require(h.statuses == [CommandStatus.replaced.message] && payloads == ["better"])
  let caret = h.range
  await h.perform(.undo)
  #expect(h.clipboard.postedFlags.isEmpty)
  if webInput && payloads.count == 1 {
    // Refusing before dispatch leaves the verified rewrite untouched and retryable.
    #expect(h.statuses == [CommandStatus.replaced.message, CommandStatus.failed.message])
    #expect(h.text == "firstbetter" && h.range == caret && h.commands.hasUndo)
    return
  }

  #expect(payloads.count == 2)
  #expect(!h.commands.hasUndo)
  if webInput && payloads.last == selection {
    #expect(h.text == "first\n")
    #expect(h.statuses == [CommandStatus.replaced.message, CommandStatus.unverified.message])
    #expect(h.seenNotices.last == CommandStatus.unverified.message)
  } else {
    #expect(h.text.utf16.elementsEqual(original.utf16))
    #expect(h.statuses == [CommandStatus.replaced.message, CommandStatus.undone.message])
  }

  let afterUndo = h.text
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(payloads.count == 2 && h.clipboard.postedFlags.isEmpty)
  #expect(h.text.utf16.elementsEqual(afterUndo.utf16))
}

@Test(arguments: [AIResultMode.replaceWhenPossible, .suggestFirst]) @MainActor
func unverifiedAIWriteLeavesOnlyOneCopyableAnswer(mode: AIResultMode) async {
  let h = SessionHarness("source") { _, _, _ in "answer" }
  defer { h.close() }
  h.resultMode = mode
  h.field.selectText("source")
  h.allowsClipboardFallback = true
  h.field.replacementDelay = .milliseconds(5)
  h.field.corruptsReplacement = true
  var writes = 0
  h.field.onReplacement = { writes += 1 }
  await h.perform(.rewrite)
  if mode == .suggestFirst { await h.session.replaceAIResult() }
  #expect(h.statuses.last == CommandStatus.unverified.message)
  #expect(h.aiResult?.canReplace == false)
  await h.session.replaceAIResult()
  #expect(writes == 1 && h.text == "answer!" && h.clipboard.postedFlags.isEmpty)
  h.session.copyAIResult()
  #expect(h.copiedResult == "answer")
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
}

@Test @MainActor func reviewedResultCannotMoveToAnIdenticalSelectionInAnotherField() async {
  let h = SessionHarness("same") { _, _, _ in "answer" }
  defer { h.close() }
  h.field.selectText("same")
  await h.perform(.translation)
  #expect(h.aiResult?.canReplace == true)
  h.field.origin = UUID()
  await h.session.replaceAIResult()
  #expect(h.aiResult?.canReplace == false && !h.field.replacementStarted)
  #expect(h.text == "same")
  h.session.copyAIResult()
  #expect(h.copiedResult == "answer")
}

@Test @MainActor func dismissDuringFinalReviewedSelectionCheckCannotWrite() async {
  let h = SessionHarness("source") { _, _, _ in "answer" }
  defer { h.close() }
  h.field.selectText("source")
  await h.perform(.translation)
  #expect(h.aiResult?.canReplace == true)
  h.onContextRead(4) { [unowned h] in h.session.dismissAIResult() }
  await h.session.replaceAIResult()
  #expect(h.text == "source" && !h.field.replacementStarted)
  #expect(h.aiResult == nil)
  #expect(h.statuses == [CommandStatus.resultReady.message])
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.text == "source")
}

@Test @MainActor func dismissDuringFinalImmediateRewriteSelectionCheckCannotWrite() async {
  let h = SessionHarness("source") { _, _, _ in "answer" }
  defer { h.close() }
  h.field.selectText("source")
  h.onContextRead(7) { [unowned h] in h.session.dismissAIResult() }
  let task = h.session.handle(.rewrite)
  await task.value
  #expect(task.isCancelled)
  #expect(h.text == "source" && !h.field.replacementStarted)
  #expect(h.aiResult == nil && h.statuses.isEmpty)
  #expect(h.cardEvents == ["processing", "hide"])
  await h.perform(.undo)
  #expect(h.statuses.last == CommandStatus.noUndo.message)
  #expect(h.text == "source")
}

@Test(arguments: [ShortcutAction.quickActions, .translation]) @MainActor
func readOnlyChoiceRejectsSameTextWithAChangedMarker(action: ShortcutAction) async throws {
  let first = AXTextMarkerCreate(nil, [1], 1)
  let second = AXTextMarkerCreate(nil, [2], 1)
  let third = AXTextMarkerCreate(nil, [3], 1)
  let original = AXTextMarkerRangeCreate(nil, first, second)
  let moved = AXTextMarkerRangeCreate(nil, second, third)
  var calls = 0
  let h = SessionHarness("same") { command, _, _ in
    if command == .translation { throw TranslationFailure.undeterminedLanguage }
    calls += 1
    return "answer"
  }
  defer { h.close() }
  h.field.selectText("same")
  h.readableSelection = "same"
  h.selectionMarker = original
  h.canReplaceAI = { false }
  await h.perform(action)
  let choice = try #require(h.quickActions?.selection)
  try #require(choice.writable == nil)
  #expect(choice.origin?.marker.map { CFEqual($0, original) } == true)
  h.selectionMarker = moved
  await h.session.handle(.rewrite, invocation: .choice(choice)).value
  #expect(h.statuses.last == CommandStatus.stale.message)
  #expect(calls == 0 && h.aiResult == nil && !h.field.replacementStarted)
  #expect(h.text == "same")
}

@Test @MainActor func noticePriorityDuringHiddenAIAndVoiceTransitions() async throws {
  var reply: CheckedContinuation<String, Never>?
  let h = SessionHarness("hello") { _, _, _ in
    await withCheckedContinuation { reply = $0 }
  }
  defer { h.close() }
  h.hiddenNotices = [.translation, .rewrite, .layout, .undo]
  h.field.selectText("hello")
  for _ in 0..<30 {
    h.session.showNotice("old", .undoable)
    h.session.showNotice(S.unverified.en)
    #expect(!h.session.showsUndoNotice && h.notice == S.unverified.en)
    h.session.contextChanged()
    #expect(h.notice == nil)
  }
  let work = h.session.handle(.translation)
  try await h.waitUntil { reply != nil }
  #expect(!h.session.prepareForVoice() && h.cardEvents.isEmpty)
  reply?.resume(returning: "สวัสดี")
  await work.value
  #expect(h.aiResult?.text == "สวัสดี" && h.notice == nil)
  h.session.showNotice(S.unverified.th)
  #expect(h.aiResult != nil && h.notice == S.unverified.th)
  #expect(h.session.prepareForVoice())
  #expect(h.aiResult == nil && h.notice == nil)
  h.blocked = .unavailable
  await h.perform(.layout)
  #expect(h.notice == CommandStatus.unavailable.message)
}

@Test(arguments: [false, true]) @MainActor
func retainedTranslationCanBeCopiedWhileRewriteIsDisabled(paused: Bool) async throws {
  let restore = preserveDefaults(["aiEnabled"])
  defer { restore() }
  Preferences.setAIEnabled(true)
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  let h = SessionHarness("Send the report", input: input) { command, _, _ in
    #expect(command == .translation)
    return "ส่งรายงาน"
  }
  defer { h.close() }
  h.field.selectText(h.text)
  await h.perform(.translation)
  let id = try #require(h.aiResult?.id)
  input.paused = paused
  Preferences.setAIEnabled(paused)
  h.session.invalidate(preservingAIResult: true)
  await h.session.rewriteTranslation(tone: .formal, id: id)
  h.session.copyAIResult()
  #expect(h.copiedResult == "ส่งรายงาน")
  #expect(h.text == "Send the report" && h.aiResult == nil)
}

@Test @MainActor func usageCountsDedicatedVoiceUndoOnceInTheOriginalEditor() async throws {
  let name = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let h = SessionHarness("Draft ")
  defer { h.close() }
  h.usageDefaults = defaults
  let voice = VoiceSession(field: h.field)
  for changed in [false, true] {
    let id = try #require(voice.begin(engine: .apple))
    await voice.receive(.final("spoken"), for: id)
    try #require(voice.canUndo)
    if changed { h.field.insert("!") }
    let undone = await voice.undo()
    h.session.finishVoiceUndo(undone, canRetry: voice.canUndo, bundle: "test.editor")
    #expect(h.text == (changed ? "Draft spoken!" : "Draft "))
    #expect((h.notice != nil) == changed)
  }
  let result = UsageCount.summary(defaults: try #require(UserDefaults(suiteName: name)))
  #expect(result.commands == [.undo: 2])
  #expect(result.apps == ["test.editor": 2])
  #expect(result.failures == 1)
}

@Test @MainActor func usageCountsRetryableVoiceUndoWithoutClaimingAnEdit() {
  let h = SessionHarness("Draft spoken")
  defer { h.close() }
  h.session.finishVoiceUndo(false, canRetry: true, bundle: "test.editor")
  #expect(h.notice == CommandStatus.failed.message)
  #expect(h.statuses == [CommandStatus.failed.message])
  #expect(h.text == "Draft spoken")
}

@Test(
  arguments: [ShortcutAction.layout, .rewrite, .undo],
  ["scroll", "focus", "shortcut", "click", "other field"]
) @MainActor
func onlyRealInputStopsAWriteThatReachedTheField(action: ShortcutAction, event: String)
  async throws
{
  let long = "l;ylfu l;ylfu l;ylfu"
  let answer = "A rewritten sentence that needs several keyboard events."
  let h = SessionHarness(long, method: .keyboard) { _, _, _ in answer }
  defer { h.close() }
  let input = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil })
  input.trackPendingInput(for: h.commands)
  input.isWriting = { h.session.isWriting }
  input.onInvalidate = { h.session.contextChanged() }
  input.hasActiveSessionWork = true
  h.field.selectText(long)
  if action == .undo {
    await h.perform(.rewrite)
    try #require(h.text == answer)
  }

  var first: String?
  h.field.keyboardEvents = { [unowned h] event in
    if event.type == .keyDown, let text = NSEvent(cgEvent: event)?.characters {
      if first == nil { first = text } else { h.field.insert(text) }
    }
    return true
  }
  let work = h.session.handle(action, settings: .init())
  try await h.waitUntil { first != nil }
  var next: Task<Void, Never>?
  switch event {
  case "scroll":
    let scroll = try #require(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
    _ = input.handle(.scrollWheel, scroll)
  case "click":
    let click = try #require(
      CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
        mouseButton: .left))
    _ = input.handle(.leftMouseDown, click)
  case "shortcut":
    next = h.session.handle(.translation, settings: .init())
  default:
    if event == "other field" { h.field.origin = UUID() }
    h.session.focusChanged()
  }
  await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
  let chunk = try #require(first)
  h.field.insert(chunk)
  await work.value
  await next?.value
  if event == "click" || event == "other field" {
    #expect(h.text == chunk)
    #expect(!h.commands.hasUndo)
    // The click's own focus notice arrives after the writer stopped.
    h.session.focusChanged()
    #expect(h.notice == CommandStatus.unverified.message)
  } else {
    let written =
      switch action {
      case .layout: "สวัสดี สวัสดี สวัสดี"
      case .undo: long
      default: answer
      }
    #expect(h.text == written)
    #expect(h.commands.hasUndo == (action != .undo))
    #expect(!h.session.isWriting)
  }
}

@Test(arguments: [ShortcutAction.layout, .rewrite, .undo]) @MainActor
func aQueuedCommandDoesNotFollowAWriteThatLostItsField(action: ShortcutAction) async throws {
  let long = "l;ylfu l;ylfu l;ylfu"
  let answer = "A rewritten sentence that needs several keyboard events."
  let h = SessionHarness(long, method: .keyboard) { _, _, _ in answer }
  defer { h.close() }
  h.field.selectText(long)
  if action == .undo {
    await h.perform(.rewrite)
    try #require(h.text == answer)
  }
  var started = false
  h.field.keyboardEvents = { [unowned h] event in
    if event.type == .keyDown, let text = NSEvent(cgEvent: event)?.characters {
      if started { h.field.insert(text) }
      started = true
    }
    return true
  }
  let work = h.session.handle(action, settings: .init())
  try await h.waitUntil { started }
  let next = h.session.handle(.rewrite, settings: .init())
  let other = "Text in another field"
  h.field.origin = UUID()
  h.field.view.string = other
  h.field.selectText(other)
  h.session.focusChanged()
  await work.value
  await next.value
  #expect(h.text == other)
  #expect(h.notice == CommandStatus.unverified.message)
}

@Test @MainActor func aQueuedCommandDoesNotFollowARetryThatLostItsField() async throws {
  let text = "Send the report"
  var attempts = 0
  let h = SessionHarness(text, method: .keyboard) { _, _, _ in
    attempts += 1
    if attempts == 1 { throw CommandStatus.modelFailed }
    return "A rewritten sentence that needs several keyboard events."
  }
  defer { h.close() }
  h.resultMode = .replaceWhenPossible
  h.field.selectText(text)
  await h.perform(.rewrite)
  let failure = try #require(h.session.failure)
  var started = false
  h.field.keyboardEvents = { [unowned h] event in
    if event.type == .keyDown, let text = NSEvent(cgEvent: event)?.characters {
      if started { h.field.insert(text) }
      started = true
    }
    return true
  }
  let work = Task { await h.session.retryFailedAI(failure.id) }
  try await h.waitUntil { started }
  let next = h.session.handle(.rewrite, settings: .init())
  let other = "Text in another field"
  h.field.origin = UUID()
  h.field.view.string = other
  h.field.selectText(other)
  h.session.focusChanged()
  await work.value
  await next.value
  #expect(h.text == other && attempts == 2)
  #expect(h.notice == CommandStatus.unverified.message)
}

@Test @MainActor func slowBackgroundReadDoesNotDisownASubmittedLayoutFix() async throws {
  let h = SessionHarness("l;ylfu")
  defer { h.close() }
  h.field.replacementDelay = .milliseconds(60)
  let work = h.session.handle(.layout, settings: .init())
  try await h.waitUntil { h.field.replacementStarted }
  // The app publishes the change but answers the notification's focus query too late.
  h.withSlowFocus { h.session.textDidChange(valueChanged: true) }
  await work.value
  #expect(h.text == "สวัสดี")
  #expect(h.statuses == [CommandStatus.replaced.message])
  #expect(h.keyboard == KeyboardLayout.thai.rawValue)
  await h.perform(.undo)
  #expect(h.text == "l;ylfu")
}

@Test(arguments: [
  ("first\nsecond", "first\n", "result", "result\nsecond"),
  ("  indented\r\nnext", "  indented\r\n", "result\n", "  result\r\nnext"),
  ("a b c", "b", " result ", "a result c"),
  ("first\nsource", "\nsource", "better", "first\nbetter"),
])
@MainActor func aiReplacementKeepsTheWhitespaceAroundTheSelection(
  text: String, selection: String, answer: String, expected: String
) async {
  let h = SessionHarness(text) { _, _, _ in answer }
  defer { h.close() }
  h.resultMode = .suggestFirst
  h.field.selectText(selection)
  await h.perform(.rewrite)
  // Copy keeps the answer itself. A line break belongs to the document, not to the answer.
  #expect(h.aiResult?.text == answer)
  await h.session.replaceAIResult()
  #expect(h.text == expected)
  await h.perform(.undo)
  #expect(h.text == text)
}

@Test(arguments: [71, 114, 115, 116, 119, 121, 122] as [CGKeyCode]) @MainActor
func undoSurvivesKeysThatInsertNoText(code: CGKeyCode) async throws {
  let h = SessionHarness("wmp")
  defer { h.close() }
  let input = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil },
    keyboardID: { KeyboardLayout.english.rawValue })
  input.onTyping = { h.session.typed($0, layout: $1, mode: $2, asynchronous: true) }
  input.onInvalidate = { h.session.contextChanged() }
  await h.perform(.layout)
  try #require(h.text == "ไทย")
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
  event.flags = []
  #expect(input.handle(.keyDown, event) != nil)
  await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
  await h.perform(.undo)
  #expect(h.text == "wmp")
  #expect(h.statuses.last == CommandStatus.undone.message)
}

@Test(arguments: [true, false]) @MainActor
func aCopiedPasswordStopsTheFixAndTheNoticeSaysWhy(terminal: Bool) async {
  let h = SessionHarness("")
  defer { h.close() }
  if terminal {
    h.useTerminal("echo ")
    h.terminal.pid = h.clipboard.pid
    for character in "l;ylfu" {
      h.session.typed(String(character), layout: .english, mode: "Manual")
      h.terminal.line.append(character)
    }
  } else {
    h.blocked = .unavailable
    h.useClipboardWithoutFocus("l;ylfu")
  }
  h.clipboard.pasteboard.setString("synthetic secret", forType: .string)
  h.clipboard.pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
  await h.perform(.layout)
  #expect(h.notice == CommandStatus.clipboardProtected.message)
  #expect(h.clipboard.postedFlags.isEmpty && h.clipboard.pasteboard.restores == 0)
  #expect(h.clipboard.fallbackSelection == (terminal ? nil : "l;ylfu"))
  #expect(h.terminal.line == (terminal ? "echo l;ylfu" : ""))
}

@Test @MainActor func aRewriteThatReplacesTextNeverTouchesTheClipboard() async {
  let h = SessionHarness("original") { _, _, _ in "rewritten" }
  defer { h.close() }
  h.allowsClipboardFallback = true
  h.clipboard.pasteboard.setString("synthetic secret", forType: .string)
  h.clipboard.pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
  let revision = h.clipboard.pasteboard.changeCount
  h.field.selectText("original")
  await h.perform(.rewrite)
  #expect(h.text == "rewritten")
  #expect(h.clipboard.pasteboard.changeCount == revision && h.clipboard.postedFlags.isEmpty)
}

@Test(arguments: [
  ("Please pay at https://example.com/a", "Pay at https://example.com/a, please"),
  ("Mail anna@example.com about it", "Write to anna@example.com about it"),
  // The same links in other places, which the check of the answer allows.
  ("Mine: a.example.com. Theirs: b.example.com.", "Mine: b.example.com. Theirs: a.example.com."),
  // Names that the link detector of macOS does not know.
  ("Report on my-bank.app today", "Today, report on my-bank.app"),
  // Only the answer has one.
  ("Please log in first", "Please log in at my-bank.app first"),
  ("ส่งงานให้ด้วย", "ส่งงานให้ด้วยที่ billing.shop"),
]) @MainActor
func aRewriteWithALinkIsShownBeforeItReplaces(source: String, answer: String) async {
  let h = SessionHarness(source) { _, _, _ in answer }
  defer { h.close() }
  h.resultMode = .replaceWhenPossible
  h.field.selectText(source)
  await h.perform(.rewrite)
  #expect(h.text == source)
  #expect(h.aiResult?.text == answer && h.aiResult?.canReplace == true)
  #expect(h.statuses == [CommandStatus.resultReady.message])
  // The person can still use it, and undo it.
  await h.session.replaceAIResult()
  #expect(h.text == answer)
  await h.perform(.undo)
  #expect(h.text == source)
}

@Test @MainActor func aRewriteWithoutALinkStillReplacesAtOnce() async {
  let h = SessionHarness("Pls send 3.5 kg by 10.30 a.m.") { _, _, _ in
    "Please send 3.5 kg by 10.30 a.m."
  }
  defer { h.close() }
  h.field.selectText("Pls send 3.5 kg by 10.30 a.m.")
  await h.perform(.rewrite)
  #expect(h.text == "Please send 3.5 kg by 10.30 a.m." && h.aiResult == nil)
}

@Test(arguments: [WriteWay.selectedText, .keys, .arrowKeys]) @MainActor
private func focusQuestionsNeverExposeATemporarySelection(way: WriteWay) async throws {
  let h = SessionHarness("I said wmp")
  defer { h.close() }
  h.use(way)
  var questions = 0
  h.field.onKeyboardQuestion = { [unowned h] in
    questions += 1
    if h.range.length > 0 { h.field.insert("x") }
  }
  await h.perform(.layout)
  #expect(questions > 0)
  #expect(h.text == "I said ไทย")
}

@Test(arguments: ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]) @MainActor
func repeatingAnAIShortcutLeavesProtectedCopiesAlone(mark: String) async {
  let h = SessionHarness("page") { _, _, _ in "คำแปล" }
  defer { h.close() }
  h.canReplaceAI = { false }
  h.readableSelection = "Read this article"
  h.hasSelection = true
  await h.session.handle(.translation, invocation: .shortcut).value
  h.session.contextChanged()
  let board = h.clipboard.pasteboard
  board.setString("synthetic", forType: .string)
  board.setData(Data(), forType: .init(mark))
  await h.session.handle(.translation, invocation: .shortcut).value
  #expect(h.copiedResult == nil && h.aiResult?.text == "คำแปล")
  #expect(board.holdsProtectedCopy)
  #expect(h.notice == S.protectedCopy.s && h.events.last?.status == "blocked")
  h.session.copyAIResult()
  #expect(h.copiedResult == "คำแปล" && h.aiResult == nil)
  #expect(h.notice == nil && h.events.last?.status == "copied")
}

private enum CopyNoticeTiming: CaseIterable { case none, beforeRetry, duringRetry, nestedFailure }

@Test(arguments: CopyNoticeTiming.allCases) @MainActor
private func retryingCopyDismissesOnlyItsOwnFailure(newer: CopyNoticeTiming) async {
  let h = SessionHarness("original") { _, _, _ in "answer" }
  defer { h.close() }
  h.field.selectText("original")
  await h.perform(.translation)
  h.onCopyResult = { false }
  h.session.copyAIResult()
  #expect(h.notice == CommandStatus.failed.message && h.aiResult?.text == "answer")

  // Another command can report the same failure.
  if newer == .beforeRetry { h.session.showNotice(CommandStatus.failed.message) }
  h.onCopyResult = { [unowned h] in
    if newer == .duringRetry { h.session.showNotice(CommandStatus.failed.message) }
    if newer == .nestedFailure {
      h.onCopyResult = { false }
      h.session.copyAIResult()
    }
    return true
  }
  h.session.copyAIResult()
  #expect(h.copiedResult == "answer" && h.aiResult == nil)
  #expect(h.notice == (newer == .none ? nil : CommandStatus.failed.message))
}

@Test @MainActor func aTerminalDoesNotOfferAnUndoItCannotPerform() async {
  let h = SessionHarness("pim% l;ylfu8iy[ ;yoouhwxwsoc]h;")
  defer { h.close() }
  h.useWritableTerminal()
  await h.perform(.layout)
  #expect(h.text == "pim% สวัสดีครับ วันนี้ไปไหนแล้ว")
  #expect(h.notice == CommandStatus.replaced.message)
  await h.perform(.undo)
  #expect(h.notice == CommandStatus.terminalMarks.message)
  #expect(h.text == "pim% สวัสดีครับ วันนี้ไปไหนแล้ว")
}

@Test(arguments: [false, true]) @MainActor
func retypeWarnsWhenTypingGoesToAPanel(changedBundle: Bool) async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.sourceBundle = "test.terminal"
  h.useTerminal("wmp")
  h.session.typed("wmp", layout: .english, mode: "Manual")
  let input = h.terminal.input
  input.hasActiveSessionWork = true
  input.onTyping = { [weak h] _, _, _ in h?.session.typed("x", layout: .english, mode: "Manual") }
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 7, keyDown: true))
  key.flags = []
  h.terminal.onKeyDown = { [unowned h] in
    guard h.terminal.events == 1 else { return }
    h.terminal.panelHasKeyboard = true
    h.retypes = false
    h.blocked = .keyboardElsewhere
    if changedBundle { h.sourceBundle = "test.other" }
    #expect(input.handle(.keyDown, key) != nil && input.hasPendingInput)
  }
  await h.perform(.layout)
  #expect(h.terminal.line == "wm" && h.terminal.keyUps == [51])
  #expect(h.seenNotices == (changedBundle ? [] : [CommandStatus.unverified.message]))
  #expect(!h.session.showsUndoNotice)
}

@Test @MainActor func aPanelDuringArrowSelectionUsesTheLastFocusAnswer() async throws {
  let h = SessionHarness("I said wmp")
  defer { h.close() }
  h.use(.arrowKeys)
  let post = try #require(h.field.keyboardEvents)
  h.field.keyboardEvents = { [unowned h] event in
    let result = post(event)
    if event.type == .keyDown && event.flags.contains(.maskShift) {
      h.field.keyboardIsElsewhere = true
    }
    return result
  }
  await h.perform(.layout)
  #expect(h.field.keyboardIsElsewhere && h.text == "I said ไทย")
}

@Test @MainActor func autoExplainsOtherRepeatedRefusalsOnlyOncePerField() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.field.refusesWrite = true
  for _ in 1...3 { await (try h.startAuto("wmp ")).value }
  #expect(h.seenNotices == [CommandStatus.failed.message])
  await h.perform(.layout)
  #expect(h.seenNotices.count == 2)
}

@Test @MainActor func autoExplainsABlockedPreflightOncePerField() async throws {
  let h = SessionHarness("")
  defer { h.close() }
  h.blocked = .keyboardElsewhere
  for _ in 1...2 { await (try h.startAuto("wmp ")).value }
  #expect(h.seenNotices == [CommandStatus.keyboardElsewhere.message])
  await h.perform(.layout)
  #expect(h.seenNotices.count == 2)
  #expect(h.text == "wmp wmp ")
}
