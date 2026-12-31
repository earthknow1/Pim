import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor private final class RecoveryQuickRecorder {
  var requests: [(command: Command, source: String, options: AIOptions)] = []
  var reply:
    @MainActor (Command, String, AIOptions) -> Result<
      CommandController.AIResponse, CommandStatus
    > = { _, _, _ in .success(("Retried answer", "Local")) }
}

@MainActor private final class RecoverySessionRecorder {
  var sources: [String] = []
  var generate:
    @MainActor (Command, String, Settings) async throws -> CommandController.AIResponse = {
      _, _, _ in throw CommandStatus.modelFailed
    }
  var effects: [CommandSession.Effect] = []
  var notices: [(text: String, anchor: AIResultAnchor?)] = []
  var shownResult: CommandSession.AIResult?
  var copied: String?
  var failed: CommandSession.AIFailure?
}

@MainActor private final class RecoveryEffectSink {
  var handler: (CommandSession.Effect) -> Void = { _ in }
  func handle(_ effect: CommandSession.Effect) { handler(effect) }
}

@MainActor private final class RecoveryFixture {
  let anchor: AIResultAnchor
  let board: NSPasteboard
  let quickPanel: AIFloatingPanel
  let resultPanel: AIFloatingPanel
  let quick: QuickActionsWindow
  let resultWindow: AIResultWindow
  let quickModel: QuickInputModel
  let field: TestField
  let compatibility: CompatibilityHarness
  let session: CommandSession
  let store: LocalModelStore
  let quickRecorder: RecoveryQuickRecorder
  let sessionRecorder: RecoverySessionRecorder
  let modelRoot: URL
  let defaults: UserDefaults
  let suiteName: String
  let selected = "Please check the new selection."
  let draft = "Please review this"
  let imageDraftText: String
  var retry: TranslationRetry?
  var suspended = false
  lazy var recovery = AIResultRecovery(
    quickActions: quick, session: session, models: store,
    canUseAI: { [weak self] in
      guard let self else { return false }
      return !suspended && Preferences.aiEnabled()
    })

  init(showsNotice: Bool = true) throws {
    launchTestApp()
    let visible = try #require(NSScreen.main?.visibleFrame)
    let anchor = AIResultAnchor(
      position: .topCenter, mouse: .zero, selection: nil, visible: visible)
    let board = NSPasteboard.withUniqueName()
    let quickPanel = makeTestPanel()
    let resultPanel = makeTestPanel()
    let quickRecorder = RecoveryQuickRecorder()
    let sessionRecorder = RecoverySessionRecorder()
    let modelRoot = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: modelRoot, withIntermediateDirectories: true)
    try Data("GGUF".utf8).write(to: modelRoot.appendingPathComponent("ChindaMT-4B.gguf"))
    let store = LocalModelStore(
      directory: modelRoot, helperURL: URL(fileURLWithPath: "/usr/bin/true"),
      chinda4Fingerprint: (4, "fixture"))
    let image = try #require(
      CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )?.makeImage())
    let imageDraftText = "Image draft text"
    let quickModel = QuickInputModel(
      scan: { _ in QuickInput.Scan(image: image, text: imageDraftText) },
      generate: { command, source, options in
        quickRecorder.requests.append((command, source, options))
        return quickRecorder.reply(command, source, options)
      })
    let suiteName = TestSettings.suite("PimTests.quickRecovery")
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let quick = QuickActionsWindow(
      model: quickModel, panel: quickPanel, pasteboard: { board })
    let field = TestField("Please check the new selection.")
    let compatibility = CompatibilityHarness()
    let commands = CommandController(
      field: field,
      generateResponse: { command, source, settings in
        sessionRecorder.sources.append(source)
        return try await sessionRecorder.generate(command, source, settings)
      })
    let sink = RecoveryEffectSink()
    let resultWindow = AIResultWindow(panel: resultPanel)
    let session = CommandSession(
      commands: commands, compatibility: compatibility.controller(),
      target: { _ in
        .init(method: .clipboardFree, blocked: nil, bundle: "test.editor", hasSelection: true)
      },
      resultMode: { _ in .suggestFirst }, showsNotice: { _ in showsNotice },
      copyResult: { text in
        sessionRecorder.copied = text
        return true
      },
      emit: { sink.handle($0) })
    self.anchor = anchor
    self.board = board
    self.quickPanel = quickPanel
    self.resultPanel = resultPanel
    self.quick = quick
    self.resultWindow = resultWindow
    self.quickModel = quickModel
    self.field = field
    self.compatibility = compatibility
    self.session = session
    self.store = store
    self.quickRecorder = quickRecorder
    self.sessionRecorder = sessionRecorder
    self.modelRoot = modelRoot
    self.defaults = defaults
    self.suiteName = suiteName
    self.imageDraftText = imageDraftText
    sink.handler = { [weak self] effect in self?.handle(effect) }
    recovery.install(on: resultWindow)
  }

  func close() {
    session.invalidate()
    resultWindow.hide()
    quick.hide()
    board.releaseGlobally()
    store.cancelAll()
    defaults.removePersistentDomain(forName: suiteName)
    try? FileManager.default.removeItem(at: modelRoot)
  }

  func openTextDraft() throws -> NSTextView {
    quick.show(preferred: .quickActions, selection: nil, anchor: anchor)
    let editor = try #require(quickPanel.firstResponder as? NSTextView)
    editor.insertText(draft, replacementRange: editor.selectedRange())
    let range = NSRange(location: 7, length: 6)
    editor.setSelectedRange(range)
    return editor
  }

  func openImageDraft() async throws -> NSTextView {
    quick.show(preferred: .quickActions, selection: nil, anchor: anchor)
    board.clearContents()
    board.setData(Data([1]), forType: .png)
    quick.handle(.paste)
    try await waitForQuickInput { quickModel.image != nil && quickModel.phase == .editing }
    try await waitForQuickInput {
      viewWithID("ai.quick.input", in: quickPanel.contentView) is NSTextView
    }
    #expect(quick.shortcut(.quickActions))
    try await waitForQuickInput { quickPanel.firstResponder is NSTextView }
    let editor = try #require(quickPanel.firstResponder as? NSTextView)
    try await waitForQuickInput { editor.string == imageDraftText }
    editor.setSelectedRange(NSRange(location: 6, length: 5))
    return editor
  }

  func blur() {
    quick.windowDidResignKey(.init(name: NSWindow.didResignKeyNotification, object: quickPanel))
  }

  func runSelectionTranslation(options: AIOptions) async throws {
    field.selectText(selected)
    #expect(!quick.shortcut(.translation))
    await session.handle(
      .translation, settings: Settings(ai: options), anchor: anchor, invocation: .shortcut
    ).value
  }

  func handle(_ effect: CommandSession.Effect) {
    sessionRecorder.effects.append(effect)
    switch effect {
    case .showNotice(let text, _, let anchor):
      sessionRecorder.notices.append((text, anchor))
    case .showAIProgress(let action, let anchor, let progress):
      resultWindow.showProgress(action, anchor: anchor, progress: progress)
    case .showAIResult(let result):
      sessionRecorder.shownResult = result
      let retry = recovery.translationRetry(for: result)
      self.retry = retry
      resultWindow.show(result, retry: retry)
    case .showAIFailure(let failure):
      sessionRecorder.failed = failure
      recovery.show(failure, in: resultWindow)
    case .hideAIResult:
      resultWindow.hide()
    case .showQuickActions(let action, let selection, let anchor, let onPresented):
      if quick.show(preferred: action, selection: selection, anchor: anchor) {
        onPresented?()
      } else if action == .translation, selection != nil {
        session.showNotice(S.undeterminedLanguage.s, anchor: anchor)
      }
    case .announce, .hideNotice, .refreshIndicator, .refreshIndicatorSoon:
      break
    }
  }
}

@MainActor private func recoveryControl(_ id: String) async throws -> SettingsAX {
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while ContinuousClock.now < deadline {
    if let window = SettingsAX.application.windows.first(where: { $0.id == "ai.result.window" }),
      let control = window.find(id)
    {
      return control
    }
    try await Task.sleep(for: .milliseconds(20))
  }
  return try #require(
    SettingsAX.application.windows.first { $0.id == "ai.result.window" }?.find(id),
    "Missing result control \(id)")
}

@MainActor private func quickRecoveryControl(_ id: String) async throws -> SettingsAX {
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while ContinuousClock.now < deadline {
    if let window = SettingsAX.application.windows.first(where: { $0.id == "ai.quick.window" }),
      let control = window.find(id)
    {
      return control
    }
    try await Task.sleep(for: .milliseconds(20))
  }
  return try #require(
    SettingsAX.application.windows.first { $0.id == "ai.quick.window" }?.find(id),
    "Missing Quick Actions control \(id)")
}

@MainActor private func pressResultControl(_ id: String) async throws {
  let control = try await recoveryControl(id)
  #expect(control.pressInEventLoop() == .success, "AXPress \(id)")
  try await Task.sleep(for: .milliseconds(60))
}

@MainActor private func closeQuickDraft(_ fixture: RecoveryFixture) async throws {
  let control = try await quickRecoveryControl("ai.quick.close")
  #expect(control.pressInEventLoop() == .success, "AXPress ai.quick.close")
  try await waitForQuickInput { !fixture.quick.isVisible }
}

@MainActor private func prepareRecoveryPreferences() -> @MainActor () -> Void {
  let restore = preserveDefaults(["aiEnabled", "appLanguage"])
  Preferences.setAIEnabled(true)
  Preferences.setLanguage(.english)
  return restore
}

let quickActionsDraftConflictNotice =
  "Quick Actions still holds your unfinished text. Copy it if you need it, then close Quick Actions and try again."

@Test(arguments: [false, true]) @MainActor
func draftKeepsReadyTranslationEditInputResponsiveUntilDismissed(imageDraft: Bool) async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture()
  defer { fixture.close() }
  fixture.sessionRecorder.generate = { _, _, _ in ("Translated result", "Local model") }
  let options = AIOptions(tone: .formal, target: .thai)
  let editor = imageDraft ? try await fixture.openImageDraft() : try fixture.openTextDraft()
  let range = editor.selectedRange()
  let draftText = fixture.quickModel.text
  let hasImage = fixture.quickModel.image != nil
  #expect(draftText == (imageDraft ? fixture.imageDraftText : fixture.draft))
  #expect(hasImage == imageDraft)
  fixture.blur()
  #expect(fixture.quick.isVisible && fixture.quick.hasDraft)
  try await fixture.runSelectionTranslation(options: options)
  let result = try #require(fixture.sessionRecorder.shownResult)
  #expect(result.original == fixture.selected && result.text == "Translated result")
  #expect(fixture.sessionRecorder.sources == [fixture.selected])
  let host = try #require(fixture.resultPanel.contentView)
  #expect(fixture.resultPanel.isVisible && fixture.session.isShowingResult(result.id))
  #expect(try await recoveryControl("ai.result.more").frame.width > 0)

  try chooseResultItem("Edit Input", in: resultMoreMenu(in: fixture.resultPanel))
  #expect(fixture.sessionRecorder.notices.map(\.text) == [quickActionsDraftConflictNotice])
  #expect(fixture.sessionRecorder.notices.last?.anchor != nil)
  #expect(fixture.resultPanel.isVisible && fixture.resultPanel.contentView === host)
  #expect(fixture.session.isShowingResult(result.id))
  #expect(try await recoveryControl("ai.result.more").frame.width > 0)
  #expect(fixture.quick.isVisible && fixture.quick.hasDraft)
  #expect(fixture.quickModel.phase == .editing && fixture.quickModel.text == draftText)
  #expect((fixture.quickModel.image != nil) == imageDraft)
  if imageDraft {
    #expect(fixture.quickModel.image?.width == 8)
  } else {
    #expect(fixture.quickModel.image == nil)
  }
  #expect(fixture.quickPanel.contentView != nil)
  let surviving = try #require(
    viewWithID("ai.quick.input", in: fixture.quickPanel.contentView) as? NSTextView)
  #expect(surviving.string == draftText && surviving.selectedRange() == range)
  #expect(fixture.quickRecorder.requests.isEmpty)
  #expect(fixture.field.view.string == fixture.selected && !fixture.field.replacementStarted)
  #expect(
    NSApp.windows.filter { $0.isVisible && $0.accessibilityIdentifier() == "ai.quick.window" }.count
      == 1)

  try await closeQuickDraft(fixture)
  #expect(!fixture.quick.isVisible && fixture.quickModel.text.isEmpty)
  #expect(fixture.resultPanel.isVisible && fixture.session.isShowingResult(result.id))

  try chooseResultItem("Edit Input", in: resultMoreMenu(in: fixture.resultPanel))
  try await waitForQuickInput {
    !fixture.resultPanel.isVisible && fixture.quick.isVisible
      && (fixture.quickPanel.firstResponder as? NSTextView)?.string == fixture.selected
  }
  #expect(!fixture.session.isShowingResult(result.id) && !fixture.session.canDismissAI)
  #expect(fixture.quickModel.phase == .editing && fixture.quickModel.text == fixture.selected)
  #expect(fixture.quickModel.image == nil && fixture.quickModel.answer == nil)
  #expect(fixture.quickModel.options == Preferences.aiOptions(in: result.sourceBundle))
  #expect(!fixture.quick.isMenu && fixture.quick.hasDraft)
  let restored = try #require(fixture.quickPanel.firstResponder as? NSTextView)
  #expect(restored.string == fixture.selected)
  #expect(fixture.quickRecorder.requests.isEmpty)
  #expect(fixture.field.view.string == fixture.selected && !fixture.field.replacementStarted)
}

@Test @MainActor func draftKeepsTranslateAgainResponsiveUntilDismissed() async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture()
  defer { fixture.close() }
  fixture.sessionRecorder.generate = { _, _, _ in ("First translation", "First model") }
  fixture.quickRecorder.reply = { command, source, options in
    #expect(command == .translation && source == fixture.selected)
    #expect(options.translationModelID != nil)
    return .success(("Retried translation", "Choice model"))
  }
  let options = AIOptions(tone: .friendly, target: .thai)
  let editor = try fixture.openTextDraft()
  let range = editor.selectedRange()
  fixture.blur()
  try await fixture.runSelectionTranslation(options: options)
  let result = try #require(fixture.sessionRecorder.shownResult)
  #expect(result.original == fixture.selected && result.options == options)
  let retry = try #require(fixture.retry)
  let choice = try #require(retry.choices.first { $0.id != LocalModel.appleID })
  _ = try await recoveryControl("ai.result.more")
  let menu = try resultMoreMenu(in: fixture.resultPanel)
  let choices = try #require(menu.item(withTitle: "Translate Again")?.submenu)
  try chooseResultItem(choice.title, in: choices)
  #expect(fixture.sessionRecorder.notices.map(\.text) == [quickActionsDraftConflictNotice])
  #expect(fixture.sessionRecorder.notices.last?.anchor != nil)
  #expect(fixture.session.isShowingResult(result.id))
  #expect(fixture.resultPanel.isVisible)
  #expect(fixture.quick.isVisible && fixture.quick.hasDraft)
  #expect(fixture.quickModel.phase == .editing && fixture.quickModel.text == fixture.draft)
  #expect(fixture.quickRecorder.requests.isEmpty)
  let surviving = try #require(
    viewWithID("ai.quick.input", in: fixture.quickPanel.contentView) as? NSTextView)
  #expect(surviving.string == fixture.draft && surviving.selectedRange() == range)
  #expect(fixture.field.view.string == fixture.selected && !fixture.field.replacementStarted)

  try await closeQuickDraft(fixture)
  #expect(fixture.resultPanel.isVisible && fixture.session.isShowingResult(result.id))

  retry.retry(with: choice)
  try await waitForQuickInput {
    fixture.quickModel.phase == .ready && !fixture.resultPanel.isVisible && fixture.quick.isVisible
  }
  #expect(!fixture.session.isShowingResult(result.id) && !fixture.session.canDismissAI)
  #expect(fixture.quickRecorder.requests.count == 1)
  let request = try #require(fixture.quickRecorder.requests.last)
  #expect(request.command == .translation && request.source == fixture.selected)
  #expect(request.options.translationModelID == choice.id)
  #expect(request.options.tone == options.tone && request.options.target == options.target)
  #expect(fixture.quickModel.answer?.text == "Retried translation")
  #expect(fixture.quickModel.image == nil && !fixture.quick.isMenu)
  #expect(fixture.field.view.string == fixture.selected && !fixture.field.replacementStarted)
}

@Test @MainActor func draftKeepsFailedTranslationEditInputResponsiveUntilDismissed() async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture()
  defer { fixture.close() }
  fixture.sessionRecorder.generate = { _, _, _ in throw CommandStatus.modelFailed }
  let options = AIOptions(tone: .concise, target: .thai)
  let editor = try fixture.openTextDraft()
  let range = editor.selectedRange()
  fixture.blur()
  try await fixture.runSelectionTranslation(options: options)
  let failed = try #require(fixture.sessionRecorder.failed)
  #expect(failed.source == fixture.selected && failed.options == options)
  #expect(fixture.session.failure?.id == failed.id)
  #expect(fixture.resultPanel.isVisible)
  #expect(try await recoveryControl("ai.result.edit").name == "Edit Input")
  #expect(fixture.quick.isVisible && fixture.quickModel.text == fixture.draft)

  try await pressResultControl("ai.result.edit")
  #expect(fixture.sessionRecorder.notices.map(\.text) == [quickActionsDraftConflictNotice])
  #expect(fixture.sessionRecorder.notices.last?.anchor != nil)
  #expect(fixture.session.failure?.id == failed.id)
  #expect(fixture.resultPanel.isVisible)
  #expect(try await recoveryControl("ai.result.edit").name == "Edit Input")
  #expect(fixture.quick.isVisible && fixture.quickModel.phase == .editing)
  #expect(fixture.quickModel.text == fixture.draft)
  let surviving = try #require(
    viewWithID("ai.quick.input", in: fixture.quickPanel.contentView) as? NSTextView)
  #expect(surviving.string == fixture.draft && surviving.selectedRange() == range)
  #expect(fixture.quickRecorder.requests.isEmpty)
  #expect(fixture.field.view.string == fixture.selected && !fixture.field.replacementStarted)

  try await closeQuickDraft(fixture)
  #expect(fixture.resultPanel.isVisible && fixture.session.failure?.id == failed.id)

  try await pressResultControl("ai.result.edit")
  try await waitForQuickInput {
    !fixture.resultPanel.isVisible && fixture.quick.isVisible
      && fixture.quickPanel.firstResponder is NSTextView
  }
  #expect(fixture.session.failure == nil && !fixture.session.canDismissAI)
  #expect(fixture.quickModel.phase == .editing && fixture.quickModel.text == fixture.selected)
  #expect(fixture.quickModel.image == nil && fixture.quickModel.answer == nil)
  #expect(fixture.quickModel.options == options)
  #expect(!fixture.quick.isMenu && fixture.quick.hasDraft)
  let restored = try #require(fixture.quickPanel.firstResponder as? NSTextView)
  #expect(restored.string == fixture.selected)
  #expect(fixture.quickRecorder.requests.isEmpty)
  #expect(fixture.field.view.string == fixture.selected && !fixture.field.replacementStarted)
}

@Test(arguments: [ShortcutAction.translation, .rewrite]) @MainActor
func failureLooksAndRecoversTheSameInBothPanels(action: ShortcutAction) async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  // Floating panels stay English even when the rest of Pim is Thai.
  Preferences.setLanguage(.thai)
  for status in [CommandStatus.translationMismatch, .modelUnavailable, .modelInputTooLong] {
    let fixture = try RecoveryFixture()
    defer { fixture.close() }
    fixture.sessionRecorder.generate = { _, _, _ in throw status }
    fixture.quickRecorder.reply = { _, _, _ in .failure(status) }
    fixture.field.selectText(fixture.selected)
    await fixture.session.handle(
      action, settings: Settings(ai: .init(target: .thai)), anchor: fixture.anchor,
      invocation: .shortcut
    ).value
    let selection = try await [
      recoveryControl("ai.result.error").name, recoveryControl("ai.result.retry").name,
      recoveryControl("ai.result.edit").name, fixture.resultPanel.title,
    ]
    #expect(selection.dropFirst() == ["Try Again", "Edit Input", action.floatingFailureTitle])
    #expect(selection[0].contains(/\p{Thai}/) == false)
    if status == .translationMismatch, let dir = renderDirectory {
      try capturePanel(fixture.resultPanel, at: dir.path, name: "result-failed-\(action.rawValue)")
    }

    // Edit Input keeps the command, so Return repeats what failed.
    // The press hides its own window, so AX may report the action as failed. Check its effect.
    _ = try await recoveryControl("ai.result.edit").pressInEventLoop()
    try await waitForQuickInput { fixture.quick.isVisible && !fixture.resultPanel.isVisible }
    #expect(fixture.quickModel.action == action && fixture.quickModel.text == fixture.selected)
    fixture.quick.handle(.confirm)
    try await waitForQuickInput { fixture.quickModel.phase == .failed }
    let input = try await [
      quickRecoveryControl("ai.quick.error").name, quickRecoveryControl("ai.quick.retry").name,
      quickRecoveryControl("ai.quick.edit").name,
    ]
    #expect(input == Array(selection.prefix(3)))
    if status == .translationMismatch, let dir = renderDirectory {
      try await Task.sleep(for: .milliseconds(120))
      try capturePanel(fixture.quickPanel, at: dir.path, name: "quick-failed-\(action.rawValue)")
    }
  }
}

@Test @MainActor func tryAgainKeepsTheFailureCardInPlace() async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture()
  defer { fixture.close() }
  fixture.field.selectText(fixture.selected)
  await fixture.session.handle(.rewrite, settings: .init(), anchor: fixture.anchor).value
  let number = fixture.resultPanel.windowNumber
  fixture.suspended = true
  try await pressResultControl("ai.result.retry")
  #expect(fixture.sessionRecorder.sources.count == 1 && fixture.resultPanel.isVisible)
  fixture.suspended = false
  fixture.sessionRecorder.generate = { _, _, _ in ("Please check it.", "Local model") }
  try await pressResultControl("ai.result.retry")
  try await waitForQuickInput { fixture.sessionRecorder.shownResult != nil }
  #expect(fixture.resultPanel.isVisible && fixture.resultPanel.windowNumber == number)
  #expect(try await recoveryControl("ai.result.replace").name == "Replace")
  #expect(
    !fixture.sessionRecorder.effects.contains { if case .hideAIResult = $0 { true } else { false } }
  )
  #expect(!fixture.quick.isVisible && !fixture.resultPanel.isKeyWindow)
}

extension RecoveryFixture {
  fileprivate func showOverlappingResult() async throws {
    sessionRecorder.generate = { _, _, _ in
      (String(repeating: "Translated line.\n", count: 80), "Local")
    }
    try await runSelectionTranslation(options: AIOptions(target: .thai))
    try await waitForQuickInput {
      viewWithID("ai.result.text", in: self.resultPanel.contentView) != nil
    }
    try #require(quickPanel.frame.intersects(resultPanel.frame))
    try #require(try !quickIsInFront())
  }

  fileprivate func quickIsInFront() throws -> Bool {
    let order = try #require(NSWindow.windowNumbers(options: []))
    let quickIndex = try #require(order.firstIndex(of: NSNumber(value: quickPanel.windowNumber)))
    let resultIndex = try #require(order.firstIndex(of: NSNumber(value: resultPanel.windowNumber)))
    return quickIndex < resultIndex
  }
}

@Test @MainActor func quickChooserReturnsAboveSelectionResult() async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture()
  defer { fixture.close() }
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  let quick = fixture.quick
  quick.onModeChange = { input.quickMode = $0 }
  input.onQuickKey = { [weak quick] in quick?.handle($0) }
  fixture.field.selectText(fixture.selected)
  await fixture.session.handle(.quickActions, anchor: fixture.anchor, invocation: .shortcut).value
  try #require(quick.isMenu && input.quickMode == .menu)
  input.activateApp(enabled: true, bundle: "test.other")
  quick.targetChanged()
  fixture.session.invalidate(preservingAIResult: true)
  fixture.field.origin = UUID()
  try await fixture.showOverlappingResult()
  try #require(fixture.resultPanel.frame.intersects(fixture.quickPanel.frame))

  #expect(quick.shortcut(.quickActions))
  #expect(try fixture.quickIsInFront())
  #expect(input.quickMode == .menu && !fixture.quickPanel.isKeyWindow)
  var choice: Task<Void, Never>?
  quick.onChoice = { [session = fixture.session] action, selection, anchor, options in
    #expect(action == .rewrite)
    choice = session.handle(
      action, settings: Settings(ai: options), anchor: anchor, invocation: .choice(selection))
  }
  for code: CGKeyCode in [123, 36] {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    key.flags = []
    #expect(input.handle(.keyDown, key) == nil)
    #expect(input.handle(.keyUp, key) == nil)
  }
  try await waitForQuickInput { choice != nil }
  await choice?.value
  #expect(fixture.sessionRecorder.sources == [fixture.selected])
  #expect(fixture.sessionRecorder.notices.last?.text == CommandStatus.stale.message)
  #expect(fixture.field.view.string == fixture.selected)
}

@Test @MainActor func quickDraftReceivesScrollAboveSelectionResult() async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture()
  defer { fixture.close() }
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  fixture.quick.onModeChange = { input.quickMode = $0 }
  let top = try #require(NSScreen.screens.first?.frame.maxY)
  fixture.resultWindow.connect(to: input, quickActions: fixture.quick)
  let editor = try fixture.openTextDraft()
  let draft = String(repeating: "Please review this.\n", count: 80)
  editor.insertText(
    draft, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  let selection = NSRange(location: 7, length: 6)
  editor.setSelectedRange(selection)
  editor.scrollToBeginningOfDocument(nil)
  fixture.quickPanel.resignKey()
  fixture.blur()
  try await fixture.showOverlappingResult()
  #expect(fixture.quick.shortcut(.quickActions))
  try #require(try fixture.quickIsInFront())
  let scroll = try #require(editor.enclosingScrollView)
  let result = try #require(
    viewWithID("ai.result.text", in: fixture.resultPanel.contentView)?.enclosingScrollView)
  let overlap = fixture.quickPanel.convertToScreen(scroll.convert(scroll.bounds, to: nil))
    .intersection(fixture.resultPanel.convertToScreen(result.convert(result.bounds, to: nil)))
  try #require(!overlap.isEmpty)
  let wheel = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -4, wheel2: 0, wheel3: 0))
  wheel.location = CGPoint(x: overlap.midX, y: top - overlap.midY)
  let start = scroll.contentView.bounds.minY
  let behind = result.contentView.bounds.minY
  let passed = input.handle(.scrollWheel, wheel) != nil
  #expect(passed)
  if passed { scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel))) }
  await withCheckedContinuation { continuation in
    DispatchQueue.main.async { continuation.resume() }
  }
  #expect(result.contentView.bounds.minY == behind)
  if passed { try await waitForQuickInput { scroll.contentView.bounds.minY > start } }
  #expect(scroll.contentView.bounds.minY > start)
  #expect(fixture.quickPanel.firstResponder === editor && input.quickMode == .editor)
  #expect(fixture.quickModel.text == draft && editor.selectedRange() == selection)

  func gesture(_ phase: CGScrollPhase? = nil, momentum: CGMomentumScrollPhase = .none) -> Bool {
    wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
    wheel.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
    return input.handle(.scrollWheel, wheel) != nil
  }
  #expect(gesture(.began))
  fixture.resultPanel.orderFrontRegardless()
  try #require(try !fixture.quickIsInFront())
  #expect(gesture(.changed))
  #expect(gesture(.ended))
  #expect(!gesture())
  #expect(gesture(momentum: .begin))
  #expect(gesture(momentum: .end))

  #expect(!gesture(.began))
  #expect(fixture.quick.shortcut(.quickActions))
  #expect(!gesture(.ended))
  #expect(gesture())
  #expect(!gesture(momentum: .begin))
  #expect(!gesture(momentum: .end))
  let original = fixture.quickPanel.frame
  fixture.quickPanel.setFrameOrigin(NSPoint(x: overlap.midX + 10, y: original.minY))
  #expect(!gesture())
  fixture.quickPanel.setFrameOrigin(original.origin)
  #expect(gesture())
  fixture.quick.hide()
  #expect(!gesture())
}

@Test(arguments: [false, true]) @MainActor
func newSelectionResultReturnsAboveRetainedDraft(showsNotice: Bool) async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture(showsNotice: showsNotice)
  defer { fixture.close() }
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  fixture.resultWindow.connect(to: input, quickActions: fixture.quick)
  let editor = try fixture.openTextDraft()
  let selection = editor.selectedRange()
  fixture.quickPanel.resignKey()
  fixture.blur()
  fixture.sessionRecorder.generate = { _, _, _ in ("คำตอบแรก", "Local") }
  let options = AIOptions(target: .thai)
  try await fixture.runSelectionTranslation(options: options)
  try #require(try !fixture.quickIsInFront())
  try #require(fixture.quick.shortcut(.quickActions))
  try #require(try fixture.quickIsInFront())
  fixture.quickPanel.resignKey()
  fixture.blur()
  fixture.field.selectText("new selection")
  #expect(!fixture.quick.shortcut(.translation))
  fixture.sessionRecorder.generate = { _, _, _ in ("คำตอบใหม่", "Local") }
  await fixture.session.handle(
    .translation, settings: Settings(ai: options), anchor: fixture.anchor, invocation: .shortcut
  ).value
  #expect(fixture.sessionRecorder.sources == [fixture.selected, "new selection"])
  #expect(fixture.sessionRecorder.shownResult?.text == "คำตอบใหม่")
  #expect(try !fixture.quickIsInFront())
  #expect(!fixture.resultPanel.isKeyWindow)
  let overlap = fixture.resultPanel.frame.intersection(fixture.quickPanel.frame)
  try #require(!overlap.isEmpty)
  let top = try #require(NSScreen.screens.first?.frame.maxY)
  let wheel = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -4, wheel2: 0, wheel3: 0))
  wheel.location = CGPoint(x: overlap.midX, y: top - overlap.midY)
  #expect(input.handle(.scrollWheel, wheel) == nil)
  #expect(fixture.quick.shortcut(.quickActions))
  fixture.session.invalidate(preservingAIResult: true)
  #expect(try fixture.quickIsInFront())
  #expect(editor.string == fixture.draft && editor.selectedRange() == selection)
  #expect(fixture.field.view.string == fixture.selected && !fixture.field.replacementStarted)
}

@Test(arguments: [false, true], [false, true]) @MainActor
func returningToDraftDuringSelectionTranslationKeepsItInFront(
  showsNotice: Bool, previousResult: Bool
) async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture(showsNotice: showsNotice)
  defer { fixture.close() }
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  fixture.resultWindow.connect(to: input, quickActions: fixture.quick)
  let editor = try fixture.openTextDraft()
  let selection = editor.selectedRange()
  fixture.quickPanel.resignKey()
  fixture.blur()
  let options = AIOptions(target: .thai)
  if previousResult {
    // Repeating the shortcut on the same selection would use this answer instead.
    fixture.sessionRecorder.generate = { _, _, _ in ("คำตอบแรก", "Local") }
    fixture.field.selectText("new selection")
    await fixture.session.handle(
      .translation, settings: Settings(ai: options), anchor: fixture.anchor, invocation: .shortcut
    ).value
  }
  let quick = fixture.quick
  fixture.sessionRecorder.generate = { _, _, _ in
    #expect(quick.shortcut(.quickActions))
    return ("คำตอบใหม่", "Local")
  }
  try await fixture.runSelectionTranslation(options: options)
  #expect(fixture.sessionRecorder.shownResult?.text == "คำตอบใหม่")
  #expect(try fixture.quickIsInFront())
  #expect(editor.string == fixture.draft && editor.selectedRange() == selection)
}

@Test(arguments: [false, true], [false, true]) @MainActor
func translationCompletionRespectsCurrentDraftFocus(failure: Bool, blurred: Bool) async throws {
  try await verifyResultOrder(failure: failure, blurred: blurred, rewrite: false)
}

@Test(arguments: [false, true], [false, true]) @MainActor
func followUpRewriteRespectsCurrentDraftFocus(failure: Bool, blurred: Bool) async throws {
  try await verifyResultOrder(failure: failure, blurred: blurred, rewrite: true)
}

@MainActor private func verifyResultOrder(failure: Bool, blurred: Bool, rewrite: Bool) async throws
{
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture()
  defer { fixture.close() }
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  fixture.resultWindow.connect(to: input, quickActions: fixture.quick)
  let editor = try fixture.openTextDraft()
  let range = editor.selectedRange()
  fixture.quickPanel.resignKey()
  fixture.blur()
  let options = AIOptions(target: .thai)
  if rewrite {
    fixture.sessionRecorder.generate = { _, _, _ in ("คำแปล", "Local") }
    try await fixture.runSelectionTranslation(options: options)
  }
  fixture.sessionRecorder.generate = { [unowned fixture] _, _, _ in
    try #require(fixture.resultPanel.isVisible)
    try #require(fixture.quick.shortcut(.quickActions))
    try #require(try fixture.quickIsInFront())
    if blurred {
      fixture.quickPanel.resignKey()
      fixture.blur()
    }
    if failure { throw CommandStatus.modelFailed }
    return ("คำตอบ", "Local")
  }
  if rewrite {
    await fixture.session.rewriteTranslation(tone: .formal)
    let result = try #require(fixture.sessionRecorder.shownResult)
    #expect(result.rewriteOfTranslation == !failure)
    #expect((result.inlineError != nil) == failure)
    #expect(result.text == (failure ? "คำแปล" : "คำตอบ"))
  } else {
    try await fixture.runSelectionTranslation(options: options)
    #expect((fixture.sessionRecorder.failed != nil) == failure)
    #expect((fixture.sessionRecorder.shownResult != nil) == !failure)
  }
  #expect(try fixture.quickIsInFront() == !blurred)
  #expect(!fixture.resultPanel.isKeyWindow)
  #expect(editor.string == fixture.draft && editor.selectedRange() == range)
  #expect(fixture.field.view.string == fixture.selected && !fixture.field.replacementStarted)
}

@Test(arguments: [false, true], [false, true]) @MainActor
func languageChooserOnlyReplacesAnAnswerWhenItCanOpen(occupied: Bool, notices: Bool) async throws {
  let restore = prepareRecoveryPreferences()
  defer { restore() }
  let fixture = try RecoveryFixture(showsNotice: notices)
  defer { fixture.close() }
  let editor = occupied ? try fixture.openTextDraft() : nil
  let range = editor?.selectedRange()
  if occupied {
    fixture.quickPanel.resignKey()
    fixture.blur()
  }
  fixture.sessionRecorder.generate = { _, _, _ in ("คำตอบเดิม", "Local") }
  try await fixture.runSelectionTranslation(options: .init(target: .thai))
  let previous = try #require(fixture.sessionRecorder.shownResult)
  fixture.field.view.string = "12345"
  fixture.field.selectText("12345")
  fixture.session.textDidChange(valueChanged: true)
  fixture.sessionRecorder.generate = { _, _, _ in throw TranslationFailure.undeterminedLanguage }
  await fixture.session.handle(
    .translation, settings: Settings(ai: .init()), anchor: fixture.anchor, invocation: .shortcut
  ).value
  #expect(fixture.sessionRecorder.sources == [fixture.selected, "12345"])
  #expect(fixture.session.isShowingResult(previous.id) == occupied)
  #expect(fixture.resultPanel.isVisible == occupied)
  if occupied {
    #expect(fixture.sessionRecorder.notices.last?.text == S.undeterminedLanguage.s)
    #expect(fixture.sessionRecorder.shownResult?.canReplace == false)
    #expect(editor?.string == fixture.draft && editor?.selectedRange() == range)
    fixture.session.copyAIResult()
    #expect(fixture.sessionRecorder.copied == previous.text)
  } else {
    #expect(fixture.quick.isMenu && fixture.quickModel.needsTranslationTarget)
  }
  #expect(fixture.field.view.string == "12345" && !fixture.field.replacementStarted)
}
