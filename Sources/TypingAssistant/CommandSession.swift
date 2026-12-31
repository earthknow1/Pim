import AppKit
import TypingAssistantCore

/// Owns the command lifecycle across the unified cascade (Direct AX -> Keyboard -> Selection
/// Clipboard Fallback -> Terminal Retype).
@MainActor final class CommandSession {
  struct TargetRequest {
    let action: ShortcutAction?
    var drag: AccessibilityText.DragSelection?
  }

  struct Target {
    var method: ReplacementMethod
    /// Decided before the command runs: e.g., secure fields cannot take commands, while
    /// `.noInsertionPoint` / `.unavailable` can try Selection Clipboard Fallback when permitted.
    var blocked: CommandStatus?
    /// The frontmost app, for usage counts and diagnostics.
    var bundle: String?
    var applyingPreview = false
    /// A text field or terminal window with no exposed insertion point (ADR 0017).
    var retype = false
    /// Allows Tier 3 Selection Clipboard Fallback when AX cannot read/write the range.
    /// An AI command only reads that way.
    var allowsClipboardFallback = false
    var layoutContext: TextContext?
    var hasSelection = false
    var selectionIsTooLong = false
    var readableSelection: String? = nil
    var selectionOrigin: AccessibilityText.AISelectionOrigin?
    var canReplaceAI: () -> Bool = { true }
    var sourceSelection: AccessibilityText.DragSelection? = nil
  }

  /// Remember exactly what was selected when the chooser opened. A read-only selection
  /// cannot acquire write access by moving to an editable copy of the same text.
  struct QuickSelection {
    let text: String
    let writable: AISelection?
    var origin: AccessibilityText.AISelectionOrigin?
    /// Read with Copy, because the app shows Pim no Selection. It cannot be read again to compare,
    /// so the text stays what it was, and the answer can only be copied.
    var isCopy = false
  }

  enum Invocation {
    case command
    case shortcut
    case choice(QuickSelection)
    case floating(original: AccessibilityText.DragSelection?, isCurrent: () -> Bool)

    var drag: AccessibilityText.DragSelection? {
      if case .floating(let original, _) = self { original } else { nil }
    }
  }

  struct AIResult {
    let id = UUID()
    let action: ShortcutAction
    let text: String
    let anchor: AIResultAnchor?
    var canReplace: Bool
    var modelName: String?
    var original: String?
    var translationTarget: TranslationLanguage?
    var mistakes: [GrammarCheck.Mistake] = []
    var options = AIOptions()
    var rewriteOfTranslation = false
    var inlineError: String?
    var sourceBundle: String?
    /// Nothing has happened since the command read a source it cannot write to.
    var sourceIsUntouched = false

    /// The shortcut that opened this answer. A rewrite of a translation still belongs to Translate.
    var command: ShortcutAction { rewriteOfTranslation ? .translation : action }
    /// What repeating that shortcut does, when Pim can tell without reading the source again.
    var repeatUses: ResultUse? { canReplace ? .replace : sourceIsUntouched ? .copy : nil }
  }

  enum ResultUse { case replace, copy }

  /// A failed command with no earlier answer to return to. The source stays in memory until
  /// the card closes, so trying again or editing does not depend on the selection surviving.
  struct AIFailure {
    let id = UUID()
    let action: ShortcutAction
    let status: CommandStatus
    let source: String
    let options: AIOptions
    let sourceBundle: String?
    let anchor: AIResultAnchor?
  }

  private struct PresentedAI {
    var result: AIResult
    var target: Target
    var selection: AISelection?
    let source: QuickSelection
    var shown = ContinuousClock.now
    let trace: CommandTrace
  }

  private struct PresentedFailure {
    let failure: AIFailure
    let target: Target
    var selection: AISelection?
    let source: QuickSelection
  }

  private enum AIPhase {
    case idle, generating, writing, dismissedWhileWriting

    var isWriting: Bool { self == .writing || self == .dismissedWhileWriting }
  }

  enum Effect {
    case showNotice(String, NoticeKind, anchor: AIResultAnchor?)
    /// The change is plain to see, so it is only said, and only while VoiceOver is on.
    case announce(String)
    case hideNotice
    case showQuickActions(
      ShortcutAction, selection: QuickSelection?, anchor: AIResultAnchor?,
      onPresented: (@MainActor () -> Void)? = nil)
    case showAIProgress(ShortcutAction, anchor: AIResultAnchor?, progress: AIRequestProgress)
    case showAIResult(AIResult)
    case showAIFailure(AIFailure)
    case hideAIResult
    case refreshIndicator
    /// Input-driven: the renderer refreshes outside the event tap callback and coalesces.
    case refreshIndicatorSoon
  }

  private let commands: CommandController
  private let compatibility: CompatibilityController
  private let retype: RetypeController?
  private let prepareTarget: @MainActor () async -> Void
  private let prepareLayout: @MainActor () async -> Void
  var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
  private let clearWarmedFocus: () -> Void
  private let target: (TargetRequest) -> Target?
  private let canRewriteTranslation: () -> Bool
  private let resultMode: (ShortcutAction) -> AIResultMode
  private let showsNotice: (ShortcutAction) -> Bool
  private let copyResult: @MainActor (String) -> Bool
  private var presentedAI: PresentedAI?
  private var translationBeforeRewrite: PresentedAI?
  private var rewriteInProgress = false
  private var aiPhase = AIPhase.idle
  private var showsAIProgress = false
  private var presentedFailure: PresentedFailure?
  var failure: AIFailure? { presentedFailure?.failure }
  private var pendingAI: AISelection?
  private let emit: (Effect) -> Void
  private let onActiveWorkChange: (Bool) -> Void
  private let diagnose: CommandTrace.Recorder
  private let count: (ShortcutAction?, Target, CommandStatus) -> Void
  private let countMistakes: ([GrammarRule.Kind]) -> [GrammarRule.Kind]
  private let takeBackMistakes: ([GrammarRule.Kind]) -> Void
  private let pasted: (UUID) -> Void
  /// What the latest Undo record added to the count of repeated mistakes.
  private var countedMistakes: [GrammarRule.Kind] = []
  private let startExpiry: (@escaping @MainActor () -> Void) -> Timer
  private let timeToSeeResult: Duration
  private var operation: (task: Task<Void, Never>, action: ShortcutAction?, trace: CommandTrace)?
  private var queuedAI: Task<Void, Never>?
  private var layoutInputRevision = UUID()
  private var inputRevision = UUID()
  /// No click, arrow key, shortcut or app switch since the last typed letter.
  private var typedLast = false
  private var autoTask: Task<Void, Never>?
  private var expiry: Timer?
  /// Sixty seconds from the Replacement; typing, clicks and idle commands never restart it.
  private var undoExpiry: Timer?
  private var noticeRevision = 0
  /// The last field in which Auto refused to edit and the reasons it has given there.
  private var autoExplained: (field: UUID?, reasons: Set<CommandStatus>) = (nil, [])
  private var copyNoticeResultID: UUID?
  private var noticeKind = NoticeKind.problem
  private var noticeTask: Task<Void, Never>?
  private var noticeShown = ContinuousClock.now
  private var noticeEnds = ContinuousClock.now

  init(
    commands: CommandController, compatibility: CompatibilityController,
    retype: RetypeController? = nil,
    prepareTarget: @escaping @MainActor () async -> Void = {},
    prepareLayout: (@MainActor () async -> Void)? = nil,
    clearWarmedFocus: @escaping () -> Void = {},
    target: @escaping (TargetRequest) -> Target?,
    canRewriteTranslation: @escaping () -> Bool = { true },
    resultMode: @escaping (ShortcutAction) -> AIResultMode,
    showsNotice: @escaping (ShortcutAction) -> Bool = { _ in true },
    copyResult: @escaping @MainActor (String) -> Bool = { _ in false },
    emit: @escaping (Effect) -> Void,
    onActiveWorkChange: @escaping (Bool) -> Void = { _ in },
    diagnose: @escaping CommandTrace.Recorder = { _ in },
    count: @escaping (ShortcutAction?, Target, CommandStatus) -> Void = { _, _, _ in },
    countMistakes: @escaping ([GrammarRule.Kind]) -> [GrammarRule.Kind] = { _ in [] },
    takeBackMistakes: @escaping ([GrammarRule.Kind]) -> Void = { _ in },
    pasted: @escaping (UUID) -> Void = { _ in },
    timeToSeeResult: Duration = .milliseconds(700),
    startExpiry: @escaping (@escaping @MainActor () -> Void) -> Timer = { expire in
      Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { _ in
        MainActor.assumeIsolated { expire() }
      }
    }
  ) {
    self.commands = commands
    self.compatibility = compatibility
    self.retype = retype
    self.prepareTarget = prepareTarget
    self.prepareLayout = prepareLayout ?? prepareTarget
    self.clearWarmedFocus = clearWarmedFocus
    self.target = target
    self.canRewriteTranslation = canRewriteTranslation
    self.resultMode = resultMode
    self.showsNotice = showsNotice
    self.copyResult = copyResult
    self.emit = emit
    self.onActiveWorkChange = onActiveWorkChange
    self.diagnose = diagnose
    self.count = count
    self.countMistakes = countMistakes
    self.takeBackMistakes = takeBackMistakes
    self.pasted = pasted
    self.timeToSeeResult = timeToSeeResult
    self.startExpiry = startExpiry
    commands.onUndoRecorded = { [weak self] in
      self?.scheduleUndoExpiry()
      self?.countedMistakes = []
    }
    commands.onUndoInvalidated = { [weak self] in
      self?.clearUndoNotice()
    }
    commands.onWriteSubmitted = { [weak self] in self?.compatibility.clearSelectionUndo() }
  }

  private func scheduleUndoExpiry() {
    undoExpiry?.invalidate()
    undoExpiry = startExpiry { [weak self] in
      guard let self else { return }
      commands.expireUndo()
      if compatibility.hasSelectionUndo {
        compatibility.clearSelectionUndo()
        clearUndoNotice()
        syncActiveWork()
      }
    }
  }

  var needsContextValidation: Bool {
    pendingAI != nil || presentedAI?.selection != nil || (commands.hasUndo && showsUndoNotice)
      || commands.hasTypingRun || commands.hasCandidate || commands.hasSmartFixTarget
  }

  /// A running command can start to need validation between two `onActiveWorkChange` calls.
  var mayNeedContextValidation: Bool { operation != nil || needsContextValidation }

  /// A typing run is an ordinary draft. Only an in-flight command needs to finish first.
  func prepareForVoice() -> Bool {
    guard operation == nil else { return false }
    invalidate()
    return true
  }

  func finishVoiceUndo(_ undone: Bool, canRetry: Bool, bundle: String?) {
    let target = Target(method: .clipboardFree, blocked: nil, bundle: bundle)
    let status: CommandStatus = undone ? .undone : (canRetry ? .failed : .undoTextChanged)
    count(.undo, target, status)
    if !undone {
      showNotice(
        canRetry
          ? status.message
          : Localized(
            "คืนข้อความเดิมไม่ได้ เพราะข้อความเปลี่ยนไปแล้ว",
            "Pim can’t undo this because the text has changed."
          ).s)
    }
  }

  /// Stopping here would leave only part of the result in the field. Scrolling and focus
  /// notices do not prove a changed target, and the writer checks the field before each part.
  /// Typing, clicks, app switches and Pause still stop it. Retype cannot check its field, so
  /// everything stops it.
  var isWriting: Bool { commands.hasSubmittedWrite }

  private func syncActiveWork() {
    onActiveWorkChange(
      operation?.task.isCancelled == false || commands.hasTypingRun
        || compatibility.hasSelectionUndo || retype?.hasRun == true)
  }

  /// Called outside the event tap callback via async main dispatch.
  func typed(_ text: String, layout: KeyboardLayout, mode: String, asynchronous: Bool = false) {
    defer { syncActiveWork() }
    noteInput()
    let writer = commands.hasSubmittedLayout ? operation?.task : nil
    if writer != nil, !commands.typedDuringLayout { retype?.invalidate() }
    endWorkForInput()
    let hadSelectionUndo = compatibility.hasSelectionUndo
    compatibility.clearSelectionUndo()
    if hadSelectionUndo || commands.canRepeatLayout || noticeKind == .busy {
      dismissNotice()
    } else {
      yieldNoticeToTyping()
    }
    if mode == "Auto" {
      commands.typed(text, layout: layout, asynchronous: asynchronous)
    } else {
      commands.manualInput(text)
    }
    retype?.typed(text, layout: layout)
    typedLast = true
    autoTask?.cancel()
    if mode == "Auto" {
      autoTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(250))
        await writer?.value
        guard !Task.isCancelled, let self,
          FocusedElement.withInputBudget({
            commands.detect(.auto, exceptions: Preferences.layoutSettings().exceptions)
          }) != nil
        else { return }
        handle(nil)
      }
    }
    if mode == "Auto" || retype?.hasRun == true { scheduleTypingExpiry() }
  }

  private func perform(
    _ action: ShortcutAction?, target: Target, settings: Settings,
    preflight: CommandController.LayoutPreflight, typed: String
  ) async -> (CommandStatus, ReplacementMethod) {
    let revision = layoutInputRevision
    let command: Command
    switch action {
    case .undo:
      if !commands.hasUndo, compatibility.hasSelectionUndo {
        return (await compatibility.undoSelectionFallback(), .standard)
      }
      let status = await commands.undo()
      if status == .undone {
        takeBackMistakes(countedMistakes)
        countedMistakes = []
      }
      return (status, target.method)
    case nil:
      // A shortcut can arrive during a modifier wait or before a keyboard retry.
      // Only arbitrate submission. A write already sent must finish its readback.
      let status = await commands.acceptDetection { self.operation?.action == nil }
      return (status, target.method)
    case .layout: command = .layout
    case .quickActions, .translation, .rewrite, .check, .screenshot, .captureText:
      return (.failed, target.method)
    }

    // Typing that cancelled the command may already have started a fresh run.
    defer { if !Task.isCancelled, revision == layoutInputRevision { retype?.invalidate() } }
    var validateSource: @MainActor (String?) -> Bool = { _ in true }
    let primaryStatus: CommandStatus
    if let blocked = target.blocked, blocked != .unavailable {
      primaryStatus = blocked
    } else {
      primaryStatus = await commands.performLayout(
        settings: settings, preflight: preflight, expected: target.layoutContext,
        sourceReadable: target.blocked == nil, typed: typed
      ) { validateSource = $0 }
      // A failed toggle or selective edit must never become a whole-selection paste.
      guard
        target.blocked != nil || (!commands.canRepeatLayout && !commands.requiresVerifiedLayout),
        primaryStatus == .unavailable || primaryStatus == .failed
      else {
        return (primaryStatus, target.method)
      }
    }
    // Typing ends a Selection. What Copy returned now would be a whole line, as in many code
    // editors. Where Pim may use Backspace it still asks, but only a terminal, which keeps its
    // highlighted output while a person types, gets a Paste.
    // A completion can still select text, and then the field reports the range.
    let hasKnownSelection = (target.layoutContext?.selection.length ?? 0) > 0
    guard target.allowsClipboardFallback, target.retype || !typedLast || hasKnownSelection
    else { return (primaryStatus, target.method) }

    let copyCount = target.retype ? compatibility.pasteboardChangeCount : nil
    let fallbackStatus = await compatibility.performSelectionFallback(
      command, settings: settings, afterTyping: typedLast, validateSource: validateSource
    ) {
      if let context = target.layoutContext { self.pasted(context.origin) }
      self.commands.invalidate()
      self.retype?.invalidate()
      self.scheduleUndoExpiry()
    }
    guard fallbackStatus == .noSelection else { return (fallbackStatus, .standard) }
    guard !Task.isCancelled, !commands.canRepeatLayout, let copyCount, let retype, retype.hasRun
    else { return (primaryStatus, target.method) }
    let status = await retype.perform(command, switchKeyboard: settings.switchesKeyboardForManual) {
      self.target(.init(action: .layout))?.retype == true
        && self.compatibility.pasteboardChangeCount == copyCount
    }
    return (status, .keyboard)
  }

  private func runAI(
    _ action: ShortcutAction, target: inout Target, settings: Settings, anchor: AIResultAnchor?,
    showProgress: Bool, invocation: Invocation, expectedValueRevision: UUID?, trace: CommandTrace
  ) async -> CommandStatus? {
    let source: String
    var editable: AISelection?
    var isCopy = false
    if let blocked = target.blocked { return blocked }
    if case .choice(let original) = invocation, original.isCopy {
      target.method = .standard
      return await generateAnswer(
        action, source: original, target: target, options: settings.ai, anchor: anchor,
        showProgress: showProgress, trace: trace)
    }
    let drag = invocation.drag
    if let drag, target.sourceSelection != drag { return .stale }
    // Before the empty chooser, which would look as if nothing had been selected.
    if target.selectionIsTooLong { return .modelInputTooLong }
    let selection = Signposts.measure("ai-read-selection") {
      commands.selectedTextForAI(
        canReplace: target.canReplaceAI, expectedValueRevision: expectedValueRevision,
        expectedSelection: drag.map { ($0.focusedRange, target.readableSelection) })
    }
    guard !Task.isCancelled else { return .cancelled }
    switch selection {
    case .success(let snapshot):
      // The focused field can change between the original AX read and the writable snapshot.
      source = target.readableSelection ?? snapshot.text
      if source.utf16.elementsEqual(snapshot.text.utf16), commands.recheckSelection(snapshot) {
        editable = snapshot
      }
    case .failure(let status):
      if status == .stale {
        if case .floating = invocation { return .stale }
        if case .choice = invocation { return .stale }
        if action == .quickActions { return .stale }
      }
      if let readable = target.readableSelection {
        source = readable
      } else if status != .stale,
        let copied = await copiedSelection(for: action, target: target, by: invocation)
      {
        guard !Task.isCancelled else { return .cancelled }
        switch copied {
        case .success(let text): source = text
        case .failure(let status): return status
        }
        target.method = .standard
        trace.event.method = target.method.rawValue
        isCopy = true
      } else {
        guard !Task.isCancelled else { return .cancelled }
        guard !target.hasSelection, status == .noSelection || status == .unavailable else {
          return status
        }
        if case .choice = invocation { return .stale }
        if case .floating = invocation { return .stale }
        if case .command = invocation, action != .quickActions { return status }
        clearAIResult()
        trace.end(.editorOpened)
        emit(.showQuickActions(action, selection: nil, anchor: anchor))
        return nil
      }
    }
    guard !source.isEmpty, Command.translation.acceptsSourceLength(source) else {
      return .unavailable
    }
    // Focus warmup and the AX reads can outlive the drag that opened the menu.
    if case .floating(_, let isCurrent) = invocation, !isCurrent() { return .stale }
    if case .choice(let original) = invocation {
      guard original.text.utf16.elementsEqual(source.utf16) else { return .stale }
      if let snapshot = original.writable {
        guard commands.recheckSelection(snapshot) else { return .stale }
        if editable != nil { editable = snapshot }
      } else {
        guard let origin = original.origin, origin == target.selectionOrigin else { return .stale }
        editable = nil
      }
    }
    guard !Task.isCancelled else { return .cancelled }
    let accepted = QuickSelection(
      text: source, writable: editable, origin: target.selectionOrigin, isCopy: isCopy)
    if action == .quickActions {
      clearAIResult()
      trace.end(.chooserOpened)
      emit(.showQuickActions(.quickActions, selection: accepted, anchor: anchor))
      return nil
    }
    return await generateAnswer(
      action, source: accepted, target: target, options: settings.ai, anchor: anchor,
      showProgress: showProgress, trace: trace)
  }

  /// Nil when nothing was copied. Then the command goes on as if nothing had been selected.
  private func copiedSelection(
    for action: ShortcutAction, target: Target, by invocation: Invocation
  ) async -> Result<String, CommandStatus>? {
    guard case .shortcut = invocation, target.allowsClipboardFallback else { return nil }
    switch await compatibility.copySelection() {
    case .success(let text):
      return Command.translation.acceptsSourceLength(text)
        ? .success(text) : .failure(.modelInputTooLong)
    case .failure(.stale): return .failure(.stale)
    // Whoever opens Quick Actions gets the window, also with a password on the clipboard.
    case .failure(.clipboardProtected) where action != .quickActions:
      return .failure(.clipboardProtected)
    case .failure: return nil
    }
  }

  /// Returns nil when the command continues in the language chooser instead of finishing here.
  private func generateAnswer(
    _ action: ShortcutAction, source selection: QuickSelection, target: Target,
    options: AIOptions, anchor: AIResultAnchor?, showProgress: Bool, trace: CommandTrace
  ) async -> CommandStatus? {
    guard let command = action.aiCommand else { return .unavailable }
    let source = selection.text
    let editable = selection.writable
    let mode = resultMode(action)
    let inputAtStart = inputRevision
    pendingAI = editable
    aiPhase = .generating
    // End the short paste guard as soon as we choose the selection path, even if the
    // user disabled the progress panel. Normal keyboard input now belongs to the source.
    syncActiveWork()
    let progress = AIRequestProgress()
    if showProgress {
      showsAIProgress = true
      emit(.showAIProgress(action, anchor: anchor, progress: progress))
    }
    defer {
      aiPhase = .idle
      finishAIProgress()
    }
    trace.event.stage = .generation
    let reply = await CommandTrace.$current.withValue(trace) {
      await AIRequestProgress.$current.withValue(progress) {
        await commands.generateAI(command, source: source, settings: Settings(ai: options))
      }
    }
    let mistakes = progress.takeMistakes()
    aiPhase = .idle
    validateAISelection(using: commands.recheckSelection)
    var writable = pendingAI
    pendingAI = nil
    switch reply {
    case .failure(.undeterminedLanguage) where action == .translation && options.target == nil:
      guard !Task.isCancelled, editable == nil || writable != nil else { return .stale }
      trace.finish(.undeterminedLanguage)
      let selection = QuickSelection(
        text: source, writable: writable, origin: selection.origin, isCopy: selection.isCopy)
      emit(
        .showQuickActions(
          .translation, selection: selection, anchor: anchor,
          onPresented: { [weak self] in self?.clearAIResult() }))
      return nil
    case .failure(let status):
      // Never replace an earlier verified answer with an error. Without one, the card explains
      // the failure and keeps the original selection for the next answer.
      if presentedAI == nil, !Task.isCancelled, status != .cancelled {
        showsAIProgress = false
        let failure = AIFailure(
          action: action, status: status, source: source, options: options,
          sourceBundle: target.bundle, anchor: anchor)
        presentedFailure = PresentedFailure(
          failure: failure, target: target, selection: writable, source: selection)
        emit(.showAIFailure(failure))
      }
      return status
    case .success(let response):
      let text = response.text
      guard !Task.isCancelled else { return .cancelled }
      var status = CommandStatus.resultReady
      let translationTarget =
        action == .translation
        ? progress.translationTarget ?? options.target
          ?? (try? TranslationPair(text: source, preferredTarget: options.preferredTarget))?
          .target
        : nil
      // The selection can hold text of somebody else. A rewrite can move a link from there into the
      // user's own sentence, or bring in a new one, so the person looks before it is written.
      let hasLink = TranslationRules.hasLink(source) || TranslationRules.hasLink(text)
      if action == .rewrite, mode == .replaceWhenPossible, !hasLink, let snapshot = writable {
        trace.event.stage = .replacement
        status = await writeAI(snapshot, with: text)
        guard !Task.isCancelled else { return .cancelled }
        if status == .replaced {
          clearAIResult()
          return status
        }
        if aiPhase == .dismissedWhileWriting { return status }
        writable = nil
      }
      dismissNotice()
      // Nothing to write and nothing new to copy. The same shortcut checks again.
      let isRight = action == .check && text == source
      if isRight { writable = nil }
      let result = AIResult(
        action: action, text: text, anchor: anchor, canReplace: writable != nil,
        modelName: response.modelName, original: source, translationTarget: translationTarget,
        mistakes: mistakes, options: options, sourceBundle: target.bundle,
        sourceIsUntouched: editable == nil && (selection.origin != nil || selection.isCopy)
          && inputRevision == inputAtStart && !isRight)
      var destination = target
      destination.readableSelection = nil
      destination.selectionOrigin = nil
      destination.canReplaceAI = { false }
      translationBeforeRewrite = nil
      presentedAI = PresentedAI(
        result: result, target: destination, selection: writable,
        source: QuickSelection(
          text: source, writable: nil, origin: isRight ? nil : selection.origin,
          isCopy: selection.isCopy),
        trace: trace)
      showsAIProgress = false
      emit(.showAIResult(result))
      return status
    }
  }

  /// Run a failed command again from the text it already read. The original selection is
  /// verified again once the answer arrives, exactly as on the first attempt.
  func retryFailedAI(_ id: UUID) async {
    guard operation == nil, let failed = presentedFailure, failed.failure.id == id else { return }
    let failure = failed.failure
    let trace = CommandTrace(
      failure.action, stage: .generation, origin: .selection, app: failure.sourceBundle,
      record: diagnose)
    trace.event.method = failed.target.method.rawValue
    let task = startOperation(failure.action, trace: trace) { [self] in
      guard !Task.isCancelled else { return }
      presentedFailure = nil
      let source = QuickSelection(
        text: failure.source, writable: failed.selection, origin: failed.source.origin,
        isCopy: failed.source.isCopy)
      let status = await generateAnswer(
        failure.action, source: source, target: failed.target, options: failure.options,
        anchor: failure.anchor, showProgress: true, trace: trace)
      guard !Task.isCancelled, let status else { return }
      trace.finish(status)
      count(failure.action, failed.target, status)
      if status == .unverified { cancelLayoutWaiters() }
      if status == .replaced {
        announceReplacement(by: failure.action, anchor: failure.anchor)
      } else if status != .resultReady, presentedFailure == nil {
        showNotice(status.message, anchor: failure.anchor)
      }
      emit(.refreshIndicator)
    }
    await task.value
  }

  private func announceReplacement(by action: ShortcutAction, anchor: AIResultAnchor?) {
    guard showsNotice(action) else { return }
    guard commands.canOfferRestore else {
      showNotice(CommandStatus.replaced.message, .done, anchor: anchor)
      return
    }
    showNotice(
      S.confirmation(CommandStatus.replaced.message, S.undoHint, Preferences.shortcut(.undo)),
      .undoable, anchor: anchor)
  }

  private func startOperation(
    _ action: ShortcutAction?, trace: CommandTrace, presenting effect: Effect? = nil,
    work: @escaping @MainActor () async -> Void
  ) -> Task<Void, Never> {
    let correcting = action == nil || action == .layout || action == .undo
    let end = correcting ? commands.corrections.begin() : nil
    let task = Task { @MainActor [self] in
      await work()
      end?()
      if Task.isCancelled { trace.end(.cancelled) }
      if operation?.trace === trace {
        operation = nil
        syncActiveWork()
      }
    }
    operation = (task, action, trace)
    if let effect { emit(effect) }
    syncActiveWork()
    return task
  }

  func rewriteTranslation(tone: RewriteTone, id: UUID? = nil) async {
    guard canRewriteTranslation(), operation == nil,
      let preview = presentedAI, preview.result.action == .translation,
      id == nil || preview.result.id == id, let language = preview.result.translationTarget
    else { return }
    let request = TranslationRewrite(text: preview.result.text, language: language)
    let trace = preview.trace.next(.generation, action: .rewrite)
    translationBeforeRewrite = preview
    rewriteInProgress = true
    aiPhase = .generating
    showsAIProgress = true
    await startOperation(
      .rewrite, trace: trace,
      presenting: .showAIProgress(
        .rewrite, anchor: preview.result.anchor, progress: AIRequestProgress())
    ) { [self] in
      let reply = await CommandTrace.$current.withValue(trace) {
        await request.run(tone: tone) { command, text, options in
          await commands.generateAI(command, source: text, settings: Settings(ai: options))
        }
      }
      guard !Task.isCancelled, var current = presentedAI else { return }
      validateAISelection(using: commands.recheckSelection)
      current = presentedAI ?? current
      rewriteInProgress = false
      aiPhase = .idle
      showsAIProgress = false
      switch reply {
      case .success(let response):
        trace.finish(.resultReady, method: current.target.method)
        count(.rewrite, current.target, .resultReady)
        presentedAI = PresentedAI(
          result: AIResult(
            action: .rewrite, text: response.text, anchor: preview.result.anchor,
            canReplace: current.selection != nil, modelName: response.modelName,
            original: preview.result.text, translationTarget: language,
            rewriteOfTranslation: true, sourceBundle: current.target.bundle,
            sourceIsUntouched: current.result.sourceIsUntouched),
          target: current.target, selection: current.selection, source: current.source,
          trace: trace)
      case .failure(let status):
        trace.finish(status, method: current.target.method)
        if status != .cancelled { count(.rewrite, current.target, status) }
        restoreTranslation(error: status == .cancelled ? nil : TranslationRewrite.failureMessage)
        return
      }
      if let presentedAI { emit(.showAIResult(presentedAI.result)) }
    }.value
  }

  @discardableResult func cancelTranslationRewrite() -> Bool {
    guard rewriteInProgress else { return false }
    operation?.task.cancel()
    operation?.trace.end(.cancelled)
    // The restored preview is usable even if the provider has yet to acknowledge cancellation.
    operation = nil
    rewriteInProgress = false
    aiPhase = .idle
    showsAIProgress = false
    restoreTranslation()
    syncActiveWork()
    return true
  }

  func backToTranslation() {
    guard !rewriteInProgress, !aiPhase.isWriting else { return }
    restoreTranslation()
  }

  /// What the user selected, even after the answer became a rewrite of its translation.
  func originalInput(for id: UUID) -> AIResult? {
    guard isShowingResult(id), !showsAIProgress,
      var input = translationBeforeRewrite?.result ?? presentedAI?.result
    else { return nil }
    input.options = Preferences.aiOptions(in: input.sourceBundle)
    return input
  }

  private func restoreTranslation(error: String? = nil) {
    guard var translation = translationBeforeRewrite, let current = presentedAI else { return }
    translationBeforeRewrite = nil
    translation.selection = current.selection
    translation.target = current.target
    translation.result.canReplace = current.selection != nil
    translation.result.sourceIsUntouched = current.result.sourceIsUntouched
    translation.shown = .now
    translation.result.inlineError = error
    presentedAI = translation
    emit(.showAIResult(translation.result))
  }

  private func writeAI(_ selection: AISelection, with text: String) async -> CommandStatus {
    // The transport checks this gate just before sending content, after any modifier wait.
    // A refused AX attempt may check again before keyboard fallback.
    let status = await commands.replaceAI(selection, with: text) {
      guard aiPhase != .dismissedWhileWriting else { return false }
      aiPhase = .writing
      return true
    }
    if status == .replaced || status == .unverified { compatibility.clearSelectionUndo() }
    return status
  }

  var openingQuickActions: Bool {
    queuedAI?.isCancelled == false
      || (operation?.action?.isAI == true && operation?.task.isCancelled == false
        && aiPhase == .idle && !isReplacing)
  }

  private var isReplacing: Bool { operation?.trace.event.stage == .replacement }

  var canDismissAI: Bool {
    if queuedAI?.isCancelled == false { return true }
    guard aiPhase != .dismissedWhileWriting else { return false }
    return presentedAI != nil || presentedFailure != nil
      || (operation?.action?.isAI == true && operation?.task.isCancelled == false)
  }

  func isShowingResult(_ id: UUID) -> Bool { presentedAI?.result.id == id && !aiPhase.isWriting }

  /// A screen selection has no text target. Stop pending typing work before the drag,
  /// but never interrupt the readback of a replacement that has already been sent.
  func prepareScreenshot() -> Bool {
    guard !aiPhase.isWriting, operation == nil || operation?.action?.isAI == true else {
      return false
    }
    dismissAIResult()
    contextChanged()
    return true
  }

  func dismissAIResult() {
    cancelQueuedAI()
    // After submission, Close and Escape dismiss only the UI. Readback owns the Undo record.
    if aiPhase.isWriting { aiPhase = .dismissedWhileWriting }
    clearAIResult()
    if operation?.action?.isAI == true, !aiPhase.isWriting {
      cancelOperation()
      dismissNotice()
    }
    // A command with progress hidden has no panel event to update Escape handling.
    syncActiveWork()
  }

  private func clearAIResult() {
    guard presentedAI != nil || showsAIProgress || presentedFailure != nil else { return }
    presentedFailure = nil
    translationBeforeRewrite = nil
    rewriteInProgress = false
    presentedAI = nil
    showsAIProgress = false
    emit(.hideAIResult)
  }

  private func finishAIProgress() {
    guard showsAIProgress else { return }
    showsAIProgress = false
    if let presentedAI {
      emit(.showAIResult(presentedAI.result))
    } else {
      emit(.hideAIResult)
    }
  }

  func copyAIResult(repeatedShortcut: Bool = false) {
    guard !showsAIProgress, let presentedAI else { return }
    let trace = presentedAI.trace.next(.copy)
    let result = presentedAI.result
    let noticeAtStart = noticeRevision
    @MainActor func showCopyProblem(_ text: String) {
      presentNotice(text, .problem, anchor: result.anchor, copyFor: result.id)
    }
    guard !compatibility.clipboardCaptureInFlight else {
      trace.end(.busy)
      showCopyProblem(S.copiedTextBusy.s)
      return
    }
    if repeatedShortcut && !compatibility.canReplaceClipboard {
      trace.end(.blocked)
      showCopyProblem(S.protectedCopy.s)
      return
    }
    if copyResult(result.text) {
      trace.end(.copied)
      clearAIResult()
      if copyNoticeResultID == result.id, noticeRevision == noticeAtStart, noticeTask != nil {
        dismissNotice()
      }
    } else {
      trace.end(.copyFailed)
      showCopyProblem(CommandStatus.failed.message)
    }
  }

  func scheduleAIReplacement(for id: UUID, unseen: Bool = false) -> Task<Void, Never> {
    Task {
      guard !Task.isCancelled, !unseen, isShowingResult(id) else { return }
      await replaceAIResult()
    }
  }

  func replaceAIResult() async {
    Signposts.measure("ai-click-selection") {
      validateAISelection(using: commands.recheckSelection)
    }
    guard operation == nil, !showsAIProgress, let presentation = presentedAI else { return }
    guard let snapshot = presentation.selection else {
      // Replace was still offered when it was pressed.
      showNotice(CommandStatus.stale.message, anchor: presentation.result.anchor)
      return
    }
    expiry?.invalidate()
    revokeAIReplace()
    let trace = presentation.trace.next(.replacement)
    trace.event.method = presentation.target.method.rawValue
    await startOperation(presentation.result.action, trace: trace) { [self] in
      guard !Task.isCancelled else { return }
      defer { aiPhase = .idle }
      let status = await writeAI(snapshot, with: presentation.result.text)
      guard !Task.isCancelled else { return }
      var target = presentation.target
      target.applyingPreview = true
      trace.finish(status)
      count(presentation.result.action, target, status)
      if status == .unverified { cancelLayoutWaiters() }
      if status == .replaced {
        // A change without a known rule may be a matter of taste.
        let kinds = presentation.result.mistakes.compactMap(\.rule?.kind)
        if !kinds.isEmpty { countedMistakes = countMistakes(kinds) }
        clearAIResult()
        announceReplacement(by: presentation.result.action, anchor: presentation.result.anchor)
      } else {
        showNotice(status.message, anchor: presentation.result.anchor)
      }
      emit(.refreshIndicator)
    }.value
  }

  /// While a Pim panel has the keyboard, the other app may report no focus or no selection.
  /// Nothing is dropped for that. Every write still confirms the selection first.
  private(set) var sourceIsAway = false

  func panelTookKeyboard() { sourceIsAway = true }

  func panelReturnedKeyboard() {
    guard sourceIsAway else { return }
    sourceIsAway = false
    validateAISelection(using: commands.stillSelects)
  }

  private var source: AISelection? { presentedAI?.selection ?? presentedFailure?.selection }

  /// Whether the other app shows the selection of this answer or choice again.
  func showsSource(of choice: QuickSelection? = nil) -> Bool {
    guard let selection = choice?.writable ?? source else { return true }
    return commands.stillSelects(selection)
  }

  /// A shortcut pressed inside the panel of an answer is for the text of that answer. While it waits
  /// for the keyboard another text can get selected, and the command would read and replace that.
  func onlyForSource(_ command: @escaping () -> Void) -> () -> Void {
    guard source != nil else { return command }
    return { [weak self] in
      guard let self else { return }
      if source != nil, FocusedElement.withInputBudget({ self.showsSource() }) {
        command()
      } else {
        showNotice(CommandStatus.stale.message)
      }
    }
  }

  private func validateAISelection(using matches: (AISelection) -> Bool) {
    guard !sourceIsAway else { return }
    if let pendingAI, !matches(pendingAI) {
      self.pendingAI = nil
    }
    guard let presentedAI, let selection = presentedAI.selection else { return }
    guard matches(selection) else {
      revokeAIReplace()
      return
    }
  }

  /// A key or click can move a selection Pim cannot watch, so stop promising Copy for it.
  private func noteInput() {
    inputRevision = UUID()
    if presentedAI?.result.sourceIsUntouched == true { revokeAIReplace() }
  }

  private func revokeAIReplace() {
    presentedFailure?.selection = nil
    guard var presentedAI, presentedAI.selection != nil || presentedAI.result.sourceIsUntouched
    else { return }
    presentedAI.selection = nil
    presentedAI.result.canReplace = false
    presentedAI.result.sourceIsUntouched = false
    self.presentedAI = presentedAI
    if !showsAIProgress { emit(.showAIResult(presentedAI.result)) }
  }

  /// Repeating a shortcut uses the answer it opened, through the same path as the button:
  /// Replace while the original selection holds, Copy while the same text is still selected.
  /// Returns nil when the command has to run again.
  private func reuseResult(
    for action: ShortcutAction, settings: Settings?, anchor: AIResultAnchor?
  ) -> Task<Void, Never>? {
    guard let shown = presentedAI, shown.result.command == action, !showsAIProgress else {
      return nil
    }
    // The press is already being carried out.
    if isReplacing, let operation { return operation.task }
    guard operation == nil, queuedAI == nil else { return nil }
    // For the same selection, a press made before the answer could be seen must not apply it.
    let unseen = shown.shown.duration(to: .now) < timeToSeeResult
    validateAISelection(using: commands.recheckSelection)
    if presentedAI?.selection != nil {
      return scheduleAIReplacement(for: shown.result.id, unseen: unseen)
    }
    // Reading it once more would press Copy again. No key and no click since then is enough.
    if shown.source.isCopy, shown.result.sourceIsUntouched {
      return Task {
        guard !unseen, isShowingResult(shown.result.id) else { return }
        copyAIResult(repeatedShortcut: true)
      }
    }
    guard let origin = shown.source.origin else { return nil }
    let reuse = Task { @MainActor [weak self] in
      guard let self else { return }
      await prepareTarget()
      guard !Task.isCancelled else { return }
      queuedAI = nil
      let current = target(.init(action: action))
      if presentedAI?.result.id == shown.result.id, current?.selectionOrigin == origin,
        current?.readableSelection?.utf16.elementsEqual(shown.source.text.utf16) == true
      {
        if !unseen { copyAIResult(repeatedShortcut: true) }
        syncActiveWork()
      } else {
        await run(action, settings: settings, anchor: anchor, invocation: .shortcut).value
      }
    }
    queuedAI = reuse
    return reuse
  }

  /// A new press or an uncertain write needs a fresh answer. Auto can hit the same
  /// preflight or writer refusal at the end of every word in the same field.
  private func shouldExplain(_ status: CommandStatus, autoField: UUID?) -> Bool {
    guard let autoField, ![.replaced, .unverified, .selectionLeft].contains(status) else {
      return true
    }
    if autoField != autoExplained.field { autoExplained = (autoField, []) }
    return autoExplained.reasons.insert(status).inserted
  }

  /// A nil action accepts the pending Auto detection.
  @discardableResult
  func handle(
    _ action: ShortcutAction?, settings: Settings? = nil, anchor: AIResultAnchor? = nil,
    invocation: Invocation = .command
  ) -> Task<Void, Never> {
    if case .shortcut = invocation, let action,
      let reuse = reuseResult(for: action, settings: settings, anchor: anchor)
    {
      return reuse
    }
    return run(action, settings: settings, anchor: anchor, invocation: invocation)
  }

  private func run(
    _ action: ShortcutAction?, settings: Settings?, anchor: AIResultAnchor?, invocation: Invocation
  ) -> Task<Void, Never> {
    let settings =
      settings
      ?? (action == .layout ? Preferences.layoutSettings() : Settings(ai: Preferences.aiOptions()))
    // An explicit command owns the next edit, even while it waits for focus.
    if action != nil { autoTask?.cancel() }
    cancelQueuedAI()
    let submitted = aiPhase.isWriting || commands.hasSubmittedWrite
    if action?.isAI == true, submitted, let writer = operation?.task {
      let queued = Task { @MainActor [weak self] in
        await writer.value
        guard let self, !Task.isCancelled else { return }
        queuedAI = nil
        await handle(action, settings: settings, anchor: anchor, invocation: invocation).value
      }
      queuedAI = queued
      return queued
    }
    let waitsForWrite =
      submitted
      || (action == .undo || action == .layout)
        && (operation?.action == .layout || operation?.action == .undo || operation?.action == nil)
    if action?.isAI == true {
      if presentedFailure != nil { clearAIResult() }
      commands.contextChanged()
      retype?.invalidate()
    }
    let regularNotices = showsNotice(action ?? .layout)
    let previous = operation?.task
    if action == .undo { commands.prepareDedicatedUndo() }
    let mayRestore =
      action == .undo || (action == .layout && (commands.canRepeatLayout || previous != nil))
    let selectionRevision = mayRestore ? commands.undoSelectionRevision : nil
    let revision = layoutInputRevision
    let inputAtStart = inputRevision
    if !waitsForWrite { cancelOperation() }
    let isAI = action?.isAI == true
    let floatingRevision: UUID? =
      if case .floating = invocation { commands.valueRevision } else { nil }
    let trace = CommandTrace(
      action, stage: isAI ? .selection : .command, origin: isAI ? .selection : nil,
      record: diagnose)
    return startOperation(action, trace: trace) { [self] in
      await withTaskCancellationHandler {
        await previous?.value
      } onCancel: {
        previous?.cancel()
      }
      guard !Task.isCancelled else { return }
      guard revision == layoutInputRevision else {
        trace.end(.cancelled)
        return
      }
      // A repeated press validates the previous write, which can still send value notifications.
      let recoverLayout = action == .layout && !commands.canRepeatLayout
      let layoutPID = recoverLayout ? frontmostPID() : nil
      let valueRevision = commands.valueRevision
      await (recoverLayout ? prepareLayout : prepareTarget)()
      guard !Task.isCancelled else { return }
      // Input cancels the command behind this one, which may not have passed that on yet.
      guard inputAtStart == inputRevision else {
        trace.end(.cancelled)
        return
      }
      if case .floating(_, let isCurrent) = invocation, !isCurrent() {
        trace.finish(.stale)
        return
      }
      if action == nil, operation?.trace !== trace {
        commands.contextChanged()
        trace.end(.cancelled)
        return
      }
      // Activation normally cancels this task. The notification can trail the focus reply.
      if recoverLayout, layoutPID != frontmostPID() {
        trace.end(.blocked)
        showNotice(S.windowChanged.s)
        return
      }
      if recoverLayout, valueRevision != commands.valueRevision {
        trace.finish(.stale)
        showNotice(CommandStatus.stale.message)
        return
      }
      let preflight = commands.layoutPreflight
      let autoField = action == nil ? commands.autoField : nil
      let inspected = target(.init(action: action, drag: invocation.drag))
      let retypes = action == .layout && inspected?.retype == true
      let typed = retype?.typedText ?? ""
      // Retire the source before a different write can race with further typing.
      if !retypes { retype?.invalidate() }
      guard var currentTarget = inspected else {
        trace.end(.blocked)
        return
      }
      trace.event.app = currentTarget.bundle
      trace.event.method = currentTarget.method.rawValue
      if let blocked = currentTarget.blocked, !retypes, !currentTarget.allowsClipboardFallback {
        trace.finish(blocked)
        count(action, currentTarget, blocked)
        if shouldExplain(blocked, autoField: autoField) {
          showNotice(blocked.message, anchor: anchor)
        }
        return
      }
      // Auto runs with every word, so it leaves a notice alone until it has something to show.
      if action != nil { dismissNotice() }
      let noticeAtStart = noticeRevision
      let retypePID = retypes ? retype?.runPID : nil
      let (result, usedMethod): (CommandStatus, ReplacementMethod)
      if let selectionRevision, selectionRevision != commands.undoSelectionRevision {
        retype?.invalidate()
        (result, usedMethod) = (.stale, currentTarget.method)
      } else if let action, action.isAI {
        guard
          let status = await runAI(
            action, target: &currentTarget, settings: settings, anchor: anchor,
            showProgress: regularNotices, invocation: invocation,
            expectedValueRevision: floatingRevision, trace: trace)
        else {
          scheduleIdleExpiry()
          return
        }
        (result, usedMethod) = (status, currentTarget.method)
      } else {
        let (status, method) = await perform(
          action, target: currentTarget, settings: settings, preflight: preflight, typed: typed)
        result = status == .stale && revision != layoutInputRevision ? .unverified : status
        usedMethod = method
      }
      // Typing can cancel the command after a Backspace reached the field. Only the
      // warning survives cancellation, and only while this command still owns the notice.
      let interruptedRetype = retypes && usedMethod == .keyboard && result == .unverified
      if interruptedRetype {
        // A tap can stop the writer before its queued input cancels the waiting command.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
      }
      @MainActor func ownsRetypeNotice(_ pid: pid_t) -> Bool {
        guard let operation, noticeRevision == noticeAtStart else { return false }
        let cancelledWaiter =
          operation.task.isCancelled && (operation.action == .layout || operation.action == .undo)
        return (operation.trace === trace || cancelledWaiter) && retype?.isCurrentApp(pid) == true
      }
      if interruptedRetype, let retypePID, ownsRetypeNotice(retypePID),
        let focused = target(.init(action: .layout)),
        focused.retype || focused.blocked == .keyboardElsewhere,
        focused.bundle == currentTarget.bundle,
        ownsRetypeNotice(retypePID)
      {
        showNotice(result.message, anchor: anchor)
      }
      guard !Task.isCancelled else { return }
      if action == nil, result == .stale, operation?.trace !== trace {
        trace.end(.cancelled)
        return
      }
      currentTarget.method = usedMethod
      trace.finish(result, method: usedMethod)
      count(action, currentTarget, result)
      let isLayout = action == nil || action == .layout
      defer {
        emit(.refreshIndicator)
        if revision == layoutInputRevision { scheduleIdleExpiry() }
        if result == .unverified || result == .selectionLeft {
          // A queued command must not turn an uncertain edit into another write.
          cancelLayoutWaiters()
        }
      }
      guard shouldExplain(result, autoField: autoField) else { return }
      if action == nil, noticeRevision == noticeAtStart { dismissNotice() }
      // Another command may have shown a warning while the editor published this write.
      let newerNotice = noticeRevision != noticeAtStart && noticeKind != .busy
      if isLayout, newerNotice, noticeTask != nil { return }
      if result == .replaced || result == .undone {
        setBusyNotice(nil)
        let retyped = result == .replaced && retypes && usedMethod == .keyboard
        let extended = usedMethod != .standard && commands.replacedBeyondLastWordSpan
        if regularNotices && !retyped && (action != .layout || extended || result == .undone) {
          let shortcut = Preferences.shortcut(commands.canRepeatLayout ? .layout : .undo)
          if result == .replaced, commands.canOfferRestore || compatibility.hasSelectionUndo {
            showNotice(
              S.confirmation(result.message, S.undoHint, shortcut), .undoable, anchor: anchor)
          } else if result == .undone, commands.canRepeatLayout, commands.canOfferRestore {
            showNotice(S.confirmation(result.message, S.redoHint, shortcut), .done, anchor: anchor)
          } else {
            showNotice(result.message, .done, anchor: anchor)
          }
        } else if regularNotices {
          emit(.announce(result.message))
        }
        if !regularNotices { dismissNotice() }
      } else if result == .cancelled {
        dismissNotice()
      } else if !interruptedRetype, result != .resultReady,
        !(action?.isAI == true && presentedFailure != nil)
      {
        // A new page may not expose its field yet. A missing context cannot prove incompatibility.
        let missingField =
          action == .layout && typedLast && result == .unavailable && currentTarget.blocked == nil
          && currentTarget.allowsClipboardFallback && currentTarget.layoutContext == nil
        showNotice(missingField ? S.fieldNotReady.s : result.message, anchor: anchor)
      }
    }
  }

  var showsUndoNotice: Bool { noticeKind == .undoable && noticeTask != nil }

  func textDidChange(valueChanged: Bool = false, checkingUndo: Bool? = nil) {
    guard valueChanged || !sourceIsAway else { return }
    compatibility.selectionDidChange()
    commands.textDidChange(
      valueChanged: valueChanged, checkingUndo: checkingUndo ?? showsUndoNotice)
    if valueChanged {
      pendingAI = nil
      revokeAIReplace()
    } else {
      validateAISelection(using: commands.stillSelects)
    }
    syncActiveWork()
  }

  func validateContext() {
    guard !sourceIsAway else { return }
    validateAISelection(using: commands.stillSelects)
    commands.validateContext(checkingUndo: showsUndoNotice)
    syncActiveWork()
  }

  /// Pause, Settings changes other than the mode, opening Settings, app switches, quitting and
  /// the memory expiry: everything goes, including the Undo record.
  func invalidate(preservingAIResult: Bool = false) {
    let shown = presentedAI?.result.action ?? presentedFailure?.failure.action
    let isOff = shown == .check && !Preferences.commandEnabled(.check)
    if preservingAIResult, !isOff { revokeAIReplace() } else { clearAIResult() }
    resetInput()
  }

  private func resetInput() {
    clearWarmedFocus()
    commands.invalidate()
    undoExpiry?.invalidate()
    endPendingWork()
    dismissNotice()
    emit(.refreshIndicator)
  }

  /// Keys, clicks, scrolling, focus notifications and mode changes. The Undo record of
  /// `CommandController` stays, so this path never reads the field.
  func contextChanged() { contextChanged(keepsProblem: false) }

  /// Some apps report a focus change while focus stays, or after the click that stopped a write.
  /// The Text origin decides about Undo: a new one, such as a password field in the same app, ends it.
  func focusChanged() {
    if !isWriting { contextChanged(keepsProblem: true) }
    commands.rereadField()
    textDidChange(checkingUndo: true)
  }

  private func contextChanged(keepsProblem: Bool) {
    clearWarmedFocus()
    noteInput()
    let losesHint = compatibility.hasSelectionUndo || commands.canRepeatLayout
    commands.contextChanged()
    if keepsProblem, noticeKind == .problem {
      yieldNoticeToTyping()
    } else if noticeKind != .undoable || losesHint {
      dismissNotice()
    }
    endWorkForInput()
    invalidateInputTransports()
    emit(.refreshIndicatorSoon)
  }

  private func cancelQueuedAI() {
    queuedAI?.cancel()
    queuedAI = nil
  }

  private func cancelOperation() {
    cancelQueuedAI()
    if cancelTranslationRewrite() { return }
    operation?.task.cancel()
    operation?.trace.end(.cancelled)
    aiPhase = .idle
    pendingAI = nil
    finishAIProgress()
  }

  private func endPendingWork() {
    cancelOperation()
    invalidateInputTransports()
  }

  private func cancelLayoutWaiters() {
    layoutInputRevision = UUID()
    cancelQueuedAI()
  }

  private func endWorkForInput() {
    if commands.hasSubmittedLayout {
      // Invalidate waiters, but leave the writer alive to account for the submitted edit.
      cancelLayoutWaiters()
    } else if aiPhase == .generating {
      pendingAI = nil
    } else {
      let cutShort = commands.hasSubmittedWrite
      cancelOperation()
      // The field may hold only part of the answer or the original, and Undo is gone.
      if cutShort { showNotice(CommandStatus.unverified.message) }
    }
  }

  private func invalidateInputTransports() {
    typedLast = false
    compatibility.invalidate()
    retype?.invalidate()
    autoTask?.cancel()
    expiry?.invalidate()
    syncActiveWork()
  }

  private func clearUndoNotice() {
    if noticeKind == .undoable { dismissNotice() }
  }

  private func dismissNotice() {
    noticeRevision += 1
    noticeTask?.cancel()
    noticeTask = nil
    noticeKind = .problem
    emit(.hideNotice)
  }

  private func scheduleIdleExpiry() {
    // A command finishing after a key must not restart that key's 60 seconds.
    guard !commands.hasTypingRun, !commands.hasCandidate, retype?.hasRun != true else { return }
    expiry?.invalidate()
    expiry = startExpiry { [weak self] in
      guard let self, operation == nil else { return }
      resetInput()
    }
  }

  private func scheduleTypingExpiry() {
    expiry?.invalidate()
    expiry = startExpiry { [weak self] in
      guard let self else { return }
      autoTask?.cancel()
      commands.expireTypingRun()
      retype?.invalidate()
      syncActiveWork()
    }
  }

  func setBusyNotice(_ press: ContinuousClock.Instant?) {
    if let press, commands.corrections.explain(press) { return }
    let show = press != nil
    if show, noticeTask == nil || noticeKind != .problem { showNotice(S.busyShortcut.s, .busy) }
    if !show, noticeKind == .busy, noticeTask != nil { dismissNotice() }
  }

  func showNotice(
    _ text: String, _ kind: NoticeKind = .problem, anchor: AIResultAnchor? = nil
  ) {
    presentNotice(text, kind, anchor: anchor, copyFor: nil)
  }

  private func presentNotice(
    _ text: String, _ kind: NoticeKind, anchor: AIResultAnchor?, copyFor resultID: UUID?
  ) {
    noticeRevision += 1
    copyNoticeResultID = resultID
    noticeKind = kind
    // The effect handler can synchronously replace or dismiss this notice.
    let revision = noticeRevision
    emit(.showNotice(text, kind, anchor: anchor))
    guard noticeRevision == revision else { return }
    noticeShown = .now
    hideNotice(at: noticeShown + kind.readingTime(text))
  }

  /// A longer message must not sit over the lines being typed. It keeps the two seconds needed
  /// to notice it, and the P menu still has the text afterwards.
  private func yieldNoticeToTyping() {
    let limit = noticeShown + .seconds(2)
    if noticeTask != nil, noticeEnds > limit { hideNotice(at: limit) }
  }

  private func hideNotice(at deadline: ContinuousClock.Instant) {
    noticeEnds = deadline
    noticeTask?.cancel()
    noticeTask = Task { @MainActor [weak self] in
      try? await Task.sleep(until: deadline, clock: .continuous)
      guard !Task.isCancelled, let self else { return }
      noticeTask = nil
      emit(.hideNotice)
    }
  }
}
