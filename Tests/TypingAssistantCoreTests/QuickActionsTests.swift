import AppKit
import CoreText
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor func waitForQuickInput(
  timeout: Duration = .seconds(3), sourceLocation: SourceLocation = #_sourceLocation,
  _ condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while ContinuousClock.now < deadline {
    if condition() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(condition(), sourceLocation: sourceLocation)
}

@MainActor private func sampleImage(_ text: String = "Meet at 10:30 AM in Room B.") throws -> Data {
  let ctx = try #require(
    CGContext(
      data: nil, width: 740, height: 106, bitsPerComponent: 8, bytesPerRow: 740 * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  )
  ctx.setFillColor(CGColor(red: 0.12, green: 0.24, blue: 0.48, alpha: 1))
  ctx.fill(CGRect(x: 0, y: 0, width: 740, height: 106))
  let line = CTLineCreateWithAttributedString(
    NSAttributedString(
      string: text,
      attributes: [.font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.white]))
  ctx.textPosition = CGPoint(x: 42, y: 42)
  CTLineDraw(line, ctx)
  let image = NSBitmapImageRep(cgImage: try #require(ctx.makeImage()))
  return try #require(image.representation(using: .png, properties: [:]))
}

@Test @MainActor func quickInputReadsOnlyAnExplicitSingleItemAndPrefersBrowserImageBytes() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  #expect(throws: QuickInput.Failure.unavailable) { _ = try QuickInput.read(board) }
  let sample = "สวัสดี 👋🏽\nPlease review."
  board.setString(sample, forType: .string)
  let revision = board.changeCount
  guard case .text(let text) = try QuickInput.read(board) else {
    Issue.record("Expected text")
    return
  }
  #expect(text == sample && board.changeCount == revision)
  board.clearContents()
  let picture = try sampleImage()
  let item = NSPasteboardItem()
  item.setString("https://example.invalid/image", forType: .string)
  item.setData(picture, forType: .png)
  #expect(board.writeObjects([item]))
  guard case .image(let bytes) = try QuickInput.read(board) else {
    Issue.record("Expected image")
    return
  }
  #expect(bytes == picture)
  for mark in ["org.nspasteboard.ConcealedType", "com.agilebits.onepassword"] {
    board.clearContents()
    let hidden = NSPasteboardItem()
    hidden.setString("sample", forType: .string)
    hidden.setData(Data(), forType: .init(mark))
    #expect(board.writeObjects([hidden]))
    #expect(throws: QuickInput.Failure.unavailable) { _ = try QuickInput.read(board) }
  }
  board.clearContents()
  board.setString(String(repeating: "😀", count: 8193), forType: .string)
  #expect(throws: QuickInput.Failure.tooLong) { _ = try QuickInput.read(board) }
}

@Test @MainActor func quickInputRequiresReviewAndNeverExportsAStaleAnswer() async throws {
  var submitted = [String]()
  let model = QuickInputModel { command, text, _ in
    submitted.append(text)
    return .success(("\(command.rawValue) result", "Local"))
  }
  model.reset(preferred: .rewrite)
  #expect(!model.canRun && model.action == .rewrite)
  model.paste(.text("first"))
  #expect(submitted.isEmpty && model.canRun)
  model.edit("edited")
  model.run(.rewrite)
  try await waitForQuickInput { model.phase == .ready }
  #expect(submitted == ["edited"] && model.answer?.text == "rewrite result")
  model.run(.translation)
  try await waitForQuickInput { model.phase == .ready }
  #expect(submitted == ["edited", "edited"] && model.answer?.text == "translation result")
  model.edit("new draft")
  #expect(model.answer == nil)
  model.edit(" \n")
  #expect(!model.canRun)
  model.edit(String(repeating: "x", count: 16_385))
  #expect(!model.canRun && model.error != nil)
  model.reset()
  #expect(model.image == nil && model.text.isEmpty && model.error == nil)
}

@Test @MainActor func failedQuickInputKeepsTheDraftForCorrectionAndRetry() async throws {
  var attempts = 0
  let model = QuickInputModel(
    scan: { _ in throw QuickInput.Failure.noText },
    generate: { _, _, _ in
      attempts += 1
      return attempts == 1 ? .failure(.modelFailed) : .success(("ready", nil))
    })
  model.paste(.text("Keep this text"))
  model.paste(.image(Data([0])))
  try await waitForQuickInput { model.phase == .editing }
  #expect(model.text == "Keep this text" && model.error == QuickInput.Failure.noText.rawValue)
  #expect(attempts == 0)
  model.run(.translation)
  try await waitForQuickInput { model.phase == .failed }
  #expect(model.error != nil && model.answer == nil && model.text == "Keep this text")
  model.run(.translation)
  try await waitForQuickInput { model.phase == .ready }
  #expect(model.answer?.text == "ready" && model.error == nil && attempts == 2)
}

@Test @MainActor func cancellingQuickInputDiscardsLateGenerationAndRecognition() async throws {
  var reply: CheckedContinuation<Void, Never>?
  let model = QuickInputModel(
    scan: { _ in
      try? await Task.sleep(for: .seconds(10))
      throw QuickInput.Failure.unreadable
    },
    generate: { _, _, _ in
      await withCheckedContinuation { reply = $0 }
      return .success(("old result", nil))
    })
  model.paste(.image(Data()))
  #expect(!model.canRun && model.phase == .reading)
  await Task.yield()
  model.paste(.text("new draft"))
  model.run(.translation)
  try await waitForQuickInput { reply != nil }
  model.reset()
  reply?.resume()
  try await Task.sleep(for: .milliseconds(20))
  #expect(
    model.error == nil && model.text.isEmpty && model.phase == .editing && model.answer == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_QUICK_OCR"] == "1"))
@MainActor func quickInputReadsMultilingualImagesLocally() async throws {
  for sample in [
    "Meet at 10:30 AM in Room B.", "กรุณาส่งไฟล์ฉบับแก้ไขภายในวันศุกร์",
    "明日の朝に報告書を送ってください。", "Bonjour, envoyez le rapport demain.",
    "안녕하세요. 회의는 내일입니다.", "请在明天早上发送报告。", "Привет, пришлите отчёт завтра.",
  ] {
    let result = try await QuickInput.recognize(sampleImage(sample))
    #expect(result.text == sample)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_QUICK_MODELS"] == "1"))
@MainActor func quickInputRoutesRealPastesThroughOnDeviceModelsWithoutTouchingTheSelection()
  async throws
{
  let env = ProcessInfo.processInfo.environment
  let directory = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_DIRECTORY"]))
  let helper = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_HELPER"]))
  let store = LocalModelStore(directory: directory, helperURL: helper)
  defer { store.cancelAll() }
  let service = AIService(localModels: store, selectedModel: { _ in LocalModel.chinda4.id })
  let field = TestField("unchanged")
  field.selectText("unchanged")
  field.onContextRead = { Issue.record("A pasted draft must not inspect the original field") }
  let commands = CommandController(
    field: field,
    generateResponse: { command, text, _ in
      try await service.response(command, text: text)
    })
  let input = QuickInputModel { command, text, _ in
    await commands.generateAI(command, source: text, settings: .init())
  }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for thai in [false, true] {
    let text = thai ? "ช่วยส่งรายงานให้ผมพรุ่งนี้หน่อยครับ" : "Please send the report tomorrow."
    board.clearContents()
    if thai {
      board.setString(text, forType: .string)
    } else {
      board.setData(try sampleImage(text), forType: .png)
    }
    let revision = board.changeCount
    input.paste(try QuickInput.read(board))
    try await waitForQuickInput(timeout: .seconds(90)) { input.phase != .reading }
    try #require(input.text == text)
    for action in [ShortcutAction.translation, .rewrite] {
      let route: ModelRoute =
        action == .translation
        ? (thai ? .thaiToEnglish : .englishToThai)
        : (thai ? .rewriteThai : .rewriteEnglish)
      input.run(action)
      try await waitForQuickInput(timeout: .seconds(120)) { input.phase != .generating }
      let response = try #require(input.answer, "Failed \(route): \(input.error ?? "no output")")
      #expect(response.modelName == LocalModel.chinda4.title)
      let thaiOutput = route == .englishToThai || route == .rewriteThai
      #expect(response.text.localizedCaseInsensitiveContains(thaiOutput ? "รายงาน" : "report"))
      #expect(response.text.localizedCaseInsensitiveContains(thaiOutput ? "พรุ่งนี้" : "tomorrow"))
      #expect(input.text == text && board.changeCount == revision)
    }
  }
  #expect(
    field.rangeReadCount == 0 && field.view.string == "unchanged" && !field.replacementStarted)
}

@Test @MainActor func quickInputPanelHandlesKeyboardPastingAndCopyWithoutAnExternalTarget()
  async throws
{
  let native = ProcessInfo.processInfo.environment["TA_QUICK_NATIVE"] == "1"
  let defaults = UserDefaults.standard
  let args = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
  var overrides = args
  overrides["reduceMotion"] = !native
  overrides["reduceTransparency"] = !native
  overrides["rewriteTone"] = RewriteTone.standard.rawValue
  overrides["translationTarget"] = TranslationLanguage.thai.identifier
  defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
  defer { defaults.setVolatileDomain(args, forName: UserDefaults.argumentDomain) }
  launchTestApp()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let sample = "Meet at 10:30 AM in Room B."
  let image = try sampleImage()
  let picture = try #require(NSBitmapImageRep(data: image)?.cgImage)
  var calls = [Command]()
  let model = QuickInputModel(
    scan: { _ in QuickInput.Scan(image: picture, text: sample) },
    generate: {
      command, text, _ in
      calls.append(command)
      #expect(text == sample)
      return .success(
        (
          command == .translation
            ? "พบกันเวลา 10:30 น. ที่ห้อง B" : "Please meet in Room B at 10:30 AM.",
          "Local model"
        ))
    })
  var reads = 0
  let panel = AIFloatingPanel()
  // The display link stops ticking while the screen is locked.
  panel.animates = native
  if let theme = ProcessInfo.processInfo.environment["TA_QUICK_THEME"] {
    panel.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
  }
  let quick = QuickActionsWindow(
    model: model, panel: panel,
    pasteboard: {
      reads += 1
      return board
    })
  defer { quick.hide() }
  var copied: String?
  quick.copyResult = {
    copied = $0
    return true
  }
  var mode: InputMonitor.QuickMode?
  quick.onModeChange = { mode = $0 }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let anchor = AIResultAnchor(
    position: .selection, mouse: CGPoint(x: screen.midX, y: screen.midY),
    selection: NSRect(x: screen.midX - 60, y: screen.midY, width: 120, height: 20), visible: screen)
  let selection = CommandSession.QuickSelection(text: "Selected text", writable: nil)
  quick.show(preferred: .quickActions, selection: selection, anchor: anchor)
  #expect(panel.accessibilityIdentifier() == "ai.quick.window")
  func settle() async throws {
    try await Task.sleep(for: .milliseconds(230))
    panel.layoutIfNeeded()
    panel.displayIfNeeded()
  }
  func control(_ name: String) throws -> SettingsAX {
    let window = try #require(SettingsAX.application.windows.first { $0.id == "ai.quick.window" })
    let node = try #require(window.find("ai.quick." + name))
    #expect(window.frame.insetBy(dx: -1, dy: -1).contains(node.frame))
    return node
  }
  func pressControl(_ id: String) throws {
    let target = try control(id)
    #expect(target.pressInEventLoop() == .success)
  }
  func clickCopy() throws {
    if native {
      try pressControl("copy")
      return
    }
    try control("copy").click(in: panel)
  }
  func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: code))
    panel.sendEvent(event)
  }
  func render(_ name: String) throws {
    guard let directory = renderDirectory else { return }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let destination = directory.appendingPathComponent("quick-" + name + ".png")
    if native {
      let capture = Process()
      capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      capture.arguments = ["-x", "-o", "-l", String(panel.windowNumber), destination.path]
      try capture.run()
      capture.waitUntilExit()
      try #require(capture.terminationStatus == 0)
      return
    }
    let view = try #require(panel.contentView)
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: destination)
  }
  try await settle()
  #expect(mode == .menu && !panel.isKeyWindow && panel.styleMask.contains(.nonactivatingPanel))
  if native {
    #expect(try control("rewrite").name == "Rewrite")
    #expect(try control("translation").name == "Translate")
    #expect(try control("tone").string(kAXValueAttribute) == "Default")
    #expect(try control("target").string(kAXValueAttribute) == "Thai")
  }
  try render("menu")
  #expect(panel.frame.width >= 288 && panel.frame.height >= 118)
  var chosen: ShortcutAction?
  quick.onChoice = { action, selected, _, options in
    #expect(selected.text == selection.text)
    #expect(options.tone == .friendly && options.target == .thai)
    chosen = action
  }
  model.options.tone = .friendly
  model.options.target = .thai
  quick.handle(.left)
  quick.handle(.confirm)
  #expect(chosen == .rewrite && !quick.isVisible && reads == 0)
  quick.show(preferred: .rewrite, selection: nil, anchor: anchor)
  try await settle()
  #expect(mode == .editor && reads == 0 && model.action == .rewrite)
  #expect(model.options == Preferences.aiOptions())
  #expect(panel.frame.width >= 388 && panel.frame.height >= 236)
  try render("empty")
  let editor = try #require(panel.firstResponder as? NSTextView)
  editor.insertText("Draft", replacementRange: editor.selectedRange())
  #expect(model.text == "Draft")
  model.options.target = .english
  model.options.rewriteAfterTranslation = true
  editor.selectAll(nil)
  if native {
    #expect(panel.isKeyWindow)
    #expect(try control("input").frame.height > 40)
  }
  board.setString(sample, forType: .string)
  try key(9, flags: .command)
  try await settle()
  #expect(model.text == sample && calls.isEmpty && reads == 1)
  #expect(model.options == Preferences.aiOptions())
  try render("text")
  try key(124, flags: .function)
  #expect(model.action == .translation)
  try key(36)
  try await waitForQuickInput { model.phase == .ready }
  try await settle()
  #expect(calls == [.translation] && copied == nil)
  try render("answer")
  #expect(panel.frame.height < 216)
  quick.shortcut(.quickActions)
  #expect(model.phase == .ready && model.answer != nil)
  try pressControl("edit")
  try await settle()
  #expect(model.text == sample && model.answer == nil)
  try key(53)
  #expect(!quick.isVisible && mode == nil && model.text.isEmpty)
  board.clearContents()
  board.setData(image, forType: .png)
  let revision = board.changeCount
  quick.show(preferred: .quickActions, selection: selection, anchor: anchor)
  quick.handle(.paste)
  try await waitForQuickInput { model.image != nil }
  try await settle()
  #expect(mode == .editor && calls == [.translation] && reads == 2)
  try render("image")
  #expect(panel.frame.height >= 340)
  #expect(model.text == sample && !model.text.isEmpty)
  try key(123)
  try key(36)
  try await waitForQuickInput { model.phase == .ready }
  try await settle()
  #expect(calls == [.translation, .rewrite])
  try clickCopy()
  try await settle()
  #expect(!quick.isVisible && model.image == nil && board.changeCount == revision)
  #expect(copied == "Please meet in Room B at 10:30 AM.")

  copied = nil
  quick.show(preferred: .translation, selection: nil, anchor: anchor)
  try await settle()
  try control("paste").click(in: panel)
  try await waitForQuickInput { model.image != nil }
  model.edit("ตรวจแล้ว 10:30 ห้อง C")
  try await settle()
  quick.clipboardBusy = { true }
  try pressControl("copyText")
  #expect(quick.isVisible && copied == nil && model.error == QuickInput.Failure.busy.rawValue)
  quick.clipboardBusy = { false }
  try pressControl("copyText")
  try await settle()
  #expect(copied == "ตรวจแล้ว 10:30 ห้อง C")
  #expect(!quick.isVisible && model.image == nil && model.text.isEmpty)
  #expect(calls == [.translation, .rewrite])
}

@Test @MainActor func rewriteToneIsCapturedForOneQuickActionWithoutChangingTheDefault() async throws
{
  let restore = preserveDefaults(["rewriteTone"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "rewriteTone")
  #expect(Preferences.aiOptions().tone == .standard)
  let settings = SettingsModel()
  settings.setTone(.professional)
  let input = QuickInputModel { command, text, options in
    .success(("\(options.tone.rawValue) \(text)", nil))
  }
  input.reset(preferred: .rewrite)
  #expect(input.options.tone == .professional)
  input.edit("Send the report")
  input.options.tone = .concise
  input.run(.rewrite)
  input.options.tone = .friendly
  try await waitForQuickInput { input.phase == .ready }
  #expect(input.answer?.text == "concise Send the report")
  input.reset(preferred: .rewrite)
  #expect(input.options.tone == .professional)
  #expect(SettingsModel().tone == .professional)
}

@Test @MainActor func translationTargetIsScopedToTheDraftAndTheSelectedModel() async throws {
  let restore = preserveDefaults(["translationTarget", "aiModel.translation.other", "rewriteTone"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "translationTarget")
  #expect(Preferences.aiOptions().preferredTarget == .thai)
  let french = TranslationRules.Language(identifier: "fr")
  #expect(LocalModel.chinda4.translationLanguages == [.thai, .english])
  #expect(!LocalModel.chinda4.supports(route: .otherTranslation))
  #expect(LocalModel.gemmaANE.translationLanguages.isEmpty)
  Preferences.setModelID(LocalModel.chinda4.id, for: .otherTranslation)
  #expect(Preferences.modelID(.otherTranslation) == LocalModel.appleID)
  let settings = SettingsModel()
  settings.setTranslationTarget(french)
  #expect(SettingsModel().translationTarget == .thai)
  settings.setTranslationTarget(.english)
  #expect(SettingsModel().translationTarget == .english)
  let input = QuickInputModel { _, text, options in
    let destination =
      options.target
      ?? .destination(
        for: TranslationRules.sourceLanguage(for: text),
        preferred: options.preferredTarget)
    return .success((destination.identifier, nil))
  }
  input.reset()
  input.edit("Bonjour, pouvez-vous relire ce document ?")
  #expect(input.options.preferredTarget == .english && input.options.target == nil)
  input.options.target = .thai
  input.run(.translation)
  try await waitForQuickInput { input.phase == .ready }
  #expect(input.answer?.text == "th")
  input.reset()
  #expect(input.options.preferredTarget == .english && input.options.target == nil)
  settings.setTranslationTarget(nil)
  #expect(Preferences.aiOptions().preferredTarget == .thai)
}

@Test @MainActor func quickTranslationExplainsMismatchesAndKeepsTheChosenTargetForRetry()
  async throws
{
  let restore = preserveDefaults(["translationTarget"])
  defer { restore() }
  Preferences.setTranslationTarget(.thai)
  var attempts = 0
  let draft = QuickInputModel { _, _, options in
    attempts += 1
    #expect(options.target == .english)
    return attempts == 1 ? .failure(.translationMismatch) : .success(("Meeting at 16:30", nil))
  }
  draft.edit("ประชุมเวลา 16:30")
  draft.options.target = .english
  draft.run(.translation)
  try await waitForQuickInput { draft.phase == .failed }
  #expect(draft.error?.localizedCaseInsensitiveContains("number") == true)
  #expect(draft.answer == nil && draft.text == "ประชุมเวลา 16:30")
  draft.run(.translation)
  try await waitForQuickInput { draft.phase == .ready }
  #expect(attempts == 2 && draft.options.target == nil)
  #expect(draft.options.preferredTarget == .thai)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_QUICK_NATIVE"] == "1"))
@MainActor func nativePickersKeepTheSelectionAndUseTheChosenOptions() throws {
  let restore = preserveDefaults(["rewriteTone", "translationTarget"])
  defer { restore() }
  launchTestApp()
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in .failure(.unavailable) }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  var modes: [InputMonitor.QuickMode?] = []
  var chosen: AIOptions?
  quick.onModeChange = { modes.append($0) }
  quick.onChoice = { action, _, _, options in
    #expect(action == .rewrite)
    chosen = options
  }
  let screen = try #require(NSScreen.main?.visibleFrame)
  quick.show(
    preferred: .quickActions, selection: .init(text: "Please review the file.", writable: nil),
    anchor: AIResultAnchor(position: .topCenter, mouse: .zero, selection: nil, visible: screen))
  RunLoop.main.run(until: .now.addingTimeInterval(0.2))
  let window = try #require(SettingsAX.application.windows.first { $0.id == "ai.quick.window" })
  let target = try #require(window.find("ai.quick.target"))
  #expect(target.string(kAXValueAttribute) == "Thai")
  try target.chooseMenuItem("Thai", options: ["Thai", "English"])
  #expect(model.options.target == .thai)
  try target.chooseMenuItem("English")
  #expect(model.options.target == .english)
  try target.chooseMenuItem("Thai")
  try #require(window.find("ai.quick.tone")).chooseMenuItem("Friendly")
  #expect(quick.isMenu && !panel.isKeyWindow)
  #expect(model.options.target == .thai && model.options.tone == .friendly)
  #expect(modes.contains(.picking) && modes.last == .menu)
  quick.handle(.confirm)
  #expect(chosen == AIOptions(tone: .friendly, target: .thai))
  #expect(!quick.isVisible)
}

@Test @MainActor func editingTranslationKeepsSourceAppToneForTheNextPaste() throws {
  let restore = preserveDefaults(["appAI", "rewriteTone"])
  defer { restore() }
  let bundle = "com.example.source"
  UserDefaults.standard.set(RewriteTone.standard.rawValue, forKey: "rewriteTone")
  Preferences.setAppAI(.init(tone: .formal), for: bundle)
  let model = QuickInputModel { _, _, _ in .failure(.unavailable) }
  let quick = QuickActionsWindow(model: model, panel: AIFloatingPanel())
  defer { quick.hide() }
  let anchor = try topCenterTestAnchor()
  quick.openInput(
    "First draft", for: .translation, options: Preferences.aiOptions(in: bundle), anchor: anchor,
    bundle: bundle)
  #expect(model.options.tone == .formal)
  model.paste(.text("Next draft"))
  #expect(model.options.tone == .formal)
}

@Test @MainActor func editInputAndNewPasteUseDefaultsAfterAOneShotOverride() async throws {
  let restore = preserveDefaults(["rewriteTone", "translationTarget"])
  defer { restore() }
  let settings = SettingsModel()
  settings.setTone(.formal)
  settings.setTranslationTarget(.thai)
  let input = QuickInputModel { _, _, options in
    .success((options.tone.rawValue + " " + (options.target?.identifier ?? "Auto"), nil))
  }
  input.edit("Please send the report.")
  input.options = .init(tone: .concise, target: .english)
  input.run(.translation)
  try await waitForQuickInput { input.phase == .ready }
  #expect(input.answer?.text == "concise en")
  input.edit(input.text)
  #expect(input.options == AIOptions(tone: .formal, preferredTarget: .thai))
  input.paste(.text("A new draft."))
  input.run(.rewrite)
  try await waitForQuickInput { input.phase == .ready }
  #expect(input.answer?.text == "formal Auto")
}

@Test(arguments: [false, true])
@MainActor func replacingAFailedDraftRestoresAppOptionsAfterRetry(pasteImage: Bool) async throws {
  let restore = preserveDefaults(["appAI", "translationTarget"])
  defer { restore() }
  let bundle = "test.draft"
  Preferences.setAppAI(.init(tone: .friendly), for: bundle)
  Preferences.setTranslationTarget(.thai)
  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  var requests: [AIOptions] = []
  let input = QuickInputModel(
    scan: { bytes in
      guard !bytes.isEmpty else { throw QuickInput.Failure.noText }
      return .init(image: image, text: "A new draft.")
    },
    generate: { _, _, options in
      requests.append(options)
      return .failure(.modelFailed)
    })
  input.reset(bundle: bundle)
  var override = AIOptions(tone: .concise, target: .english)
  override.rewriteAfterTranslation = true
  input.options = override
  input.paste(.text("ส่งไฟล์"))
  input.run(.translation)
  try await waitForQuickInput { input.phase == .failed }
  input.run(.translation)
  try await waitForQuickInput { input.phase == .failed }
  input.edit("ส่งไฟล์วันนี้")
  input.run(.translation)
  try await waitForQuickInput { input.phase == .failed }
  #expect(requests == [override, override, override])
  if pasteImage {
    input.paste(.image(Data()))
    try await waitForQuickInput { input.phase == .editing }
    #expect(input.text == "ส่งไฟล์วันนี้" && input.options == override)
  }
  input.paste(pasteImage ? .image(Data([1])) : .text("A new draft."))
  try await waitForQuickInput { input.phase == .editing }
  #expect(input.text == "A new draft." && (input.image != nil) == pasteImage)
  #expect(input.options == AIOptions(tone: .friendly, preferredTarget: .thai))
}

@Test func screenshotRegionClipsReverseDragsAndScalesWithinOneDisplay() throws {
  let bounds = CGRect(x: 0, y: 0, width: 2560, height: 1440)
  let region = try #require(
    ScreenshotCapture.Region(
      display: 4, bounds: bounds, scale: 2, from: CGPoint(x: 140, y: 310),
      to: CGPoint(x: -30, y: 180)))
  #expect(region.source == CGRect(x: 0, y: 1130, width: 140, height: 130))
  #expect(region.display == 4 && region.scale == 2)
  let all = try #require(
    ScreenshotCapture.Region(
      display: 7, bounds: bounds, scale: 2, from: .zero, to: CGPoint(x: 3000, y: 1500)))
  #expect(all.source == bounds && all.scale * bounds.width == 4096)
  #expect(
    ScreenshotCapture.Region(
      display: 4, bounds: bounds, scale: 2, from: .zero, to: CGPoint(x: 2, y: 3)) == nil)
}

@Test @MainActor func screenshotReadsAndTranslatesOnceWithoutSelectionOrClipboard() async throws {
  // The opt-in native screen test exercises Vision. Keep first-run model preparation out of CI.
  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  let scan = QuickInput.Scan(image: image, text: "Meet at 10:30 AM in Room B.")
  var submitted = [String]()
  let model = QuickInputModel(
    scanScreenshot: { _ in scan },
    generate: { command, source, _ in
      #expect(command == .translation)
      submitted.append(source)
      return .success(("พบกันเวลา 10:30 น. ที่ห้อง B", "Local"))
    })
  let panel = makeTestPanel()
  let window = QuickActionsWindow(
    model: model, panel: panel,
    pasteboard: {
      Issue.record("A screenshot must never read the clipboard")
      return .withUniqueName()
    })
  window.onChoice = { _, _, _, _ in Issue.record("A screenshot must never target a selection") }
  window.copyResult = { _ in
    Issue.record("Only explicit Copy may export a screenshot result")
    return false
  }
  defer { window.hide() }
  let anchor = try topCenterTestAnchor()
  window.show(
    preferred: .quickActions, selection: .init(text: "Selection", writable: nil), anchor: anchor)
  window.translateScreenshot(scan.image, anchor: anchor)
  try await waitForQuickInput { model.phase == .ready || model.error != nil }
  #expect(submitted == [scan.text] && scan.text.contains("10:30"))
  #expect(!window.isMenu && model.image != nil && model.answer?.text == "พบกันเวลา 10:30 น. ที่ห้อง B")
  window.shortcut(.quickActions)
  #expect(model.phase == .ready && model.text == scan.text && model.answer != nil)
  model.edit("Keep this draft")
  window.translateScreenshot(scan.image, anchor: anchor)
  #expect(model.text == "Keep this draft" && model.phase == .editing)
  window.hide()
  #expect(model.image == nil && model.text.isEmpty && model.answer == nil)
  window.translateScreenshot(scan.image, anchor: anchor)
  #expect(model.phase == .reading)
  let escape = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false, keyCode: 53))
  panel.sendEvent(escape)
  #expect(!window.isVisible && model.phase == .editing && !window.hasDraft)
  window.translateScreenshot(scan.image, anchor: anchor)
  try await waitForQuickInput { model.phase == .ready }
  #expect(submitted == [scan.text, scan.text] && model.error == nil)
}

@Test @MainActor func onlyTextTheUserEnteredBlocksTheNextScreenshot() async throws {
  launchTestApp()
  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  let reply = Changing(
    Result<CommandController.AIResponse, CommandStatus>.success(("คำแปล", "Local")))
  let model = QuickInputModel(
    scan: { _ in .init(image: image, text: "Pasted image") },
    scanScreenshot: { .init(image: $0, text: "Screen area") },
    generate: { _, _, _ in reply.value })
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let window = QuickActionsWindow(model: model, panel: makeTestPanel(), pasteboard: { board })
  defer { window.hide() }
  let anchor = try topCenterTestAnchor()

  // An answer or a failure from a screen area can be read again, so it never blocks.
  window.translateScreenshot(image, anchor: anchor)
  #expect(!window.hasDraft && model.phase == .reading)
  try await waitForQuickInput { model.phase == .ready }
  #expect(window.isVisible && !window.hasDraft)
  reply.value = .failure(.modelFailed)
  window.translateScreenshot(image, anchor: anchor)
  try await waitForQuickInput { model.phase == .failed }
  #expect(!window.hasDraft)

  // Correcting the text read from the image makes it the user's work, including its answer.
  model.edit("Corrected area")
  #expect(window.hasDraft)
  reply.value = .success(("คำแปล", "Local"))
  model.run(.translation)
  try await waitForQuickInput { model.phase == .ready }
  #expect(window.hasDraft)
  window.translateScreenshot(image, anchor: anchor)
  #expect(model.text == "Corrected area" && model.phase == .ready)

  // So do pasted text and a pasted image, even while Pim still reads the image.
  for picture in [false, true] {
    window.hide()
    window.show(preferred: .translation, selection: nil, anchor: anchor)
    #expect(!window.hasDraft)
    board.clearContents()
    if picture {
      board.setData(Data([1]), forType: .png)
    } else {
      board.setString("Pasted text", forType: .string)
    }
    window.handle(.paste)
    #expect(window.hasDraft)
    try await waitForQuickInput { model.phase == .editing && model.canRun }
    #expect(window.hasDraft && model.text == (picture ? "Pasted image" : "Pasted text"))
  }
}

@Test(arguments: [false, true]) @MainActor
func cancellingTheNextScreenshotReturnsTheEarlierAnswer(stillTranslating: Bool) async throws {
  launchTestApp()
  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  var resume: CheckedContinuation<Void, Never>?
  let model = QuickInputModel(
    scanScreenshot: { .init(image: $0, text: "First area") },
    generate: { _, _, _ in
      if stillTranslating { await withCheckedContinuation { resume = $0 } }
      return .success(("คำแปลแรก", "Local"))
    })
  let panel = makeTestPanel()
  let window = QuickActionsWindow(model: model, panel: panel)
  defer { window.hide() }
  window.translateScreenshot(image, anchor: try topCenterTestAnchor())
  try await waitForQuickInput { stillTranslating ? resume != nil : model.phase == .ready }
  let host = panel.contentView
  window.setAside()
  #expect(!window.isVisible)
  resume?.resume()
  try await waitForQuickInput { model.phase == .ready }
  // A late answer must not cover the screen while the user is choosing an area.
  try await Task.sleep(for: .milliseconds(60))
  #expect(!window.isVisible)
  window.bringBack()
  try await waitForQuickInput { window.isVisible }
  #expect(panel.contentView === host && model.answer?.text == "คำแปลแรก" && !panel.isKeyWindow)
  window.setAside()
  window.hide()
  window.bringBack()
  #expect(!window.isVisible && model.answer == nil)
}

@Test @MainActor func aDraftSetAsideWithAMenuOpenGetsTheKeyboardBack() throws {
  launchTestApp()
  let model = QuickInputModel(generate: { _, _, _ in .success(("answer", "Local")) })
  let panel = makeTestPanel()
  let window = QuickActionsWindow(model: model, panel: panel)
  defer { window.hide() }
  #expect(window.show(preferred: .translation, selection: nil, anchor: try topCenterTestAnchor()))
  model.edit("A draft")
  var mode: InputMonitor.QuickMode?
  window.onModeChange = { mode = $0 }
  NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
  #expect(mode == .picking)
  window.setAside(stoppingWork: true)
  NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nil)
  #expect(mode == nil && !window.isVisible)
  window.bringBack()
  panel.orderFrontRegardless()
  window.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: panel))
  #expect(mode == .editor)
}

@Test @MainActor func anUnfinishedScreenshotDoesNotComeBackAsAnEmptyPanel() async throws {
  launchTestApp()
  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  let (started, start) = AsyncStream<Void>.makeStream()
  let (gate, open) = AsyncStream<Void>.makeStream()
  let model = QuickInputModel(
    scanScreenshot: {
      start.yield()
      for await _ in gate { break }
      return .init(image: $0, text: "Too late")
    },
    generate: { _, _, _ in .success(("คำแปล", "Local")) })
  let window = QuickActionsWindow(model: model, panel: makeTestPanel())
  defer { window.hide() }
  window.translateScreenshot(image, anchor: try topCenterTestAnchor())
  for await _ in started { break }
  window.setAside(stoppingWork: true)
  open.yield()
  window.bringBack()
  try await Task.sleep(for: .milliseconds(60))
  #expect(!window.isVisible && !window.hasDraft)
}

@Test @MainActor func answerHoldingTheKeyboardStillLetsTheNextShortcutThrough() async throws {
  let restore = preserveDefaults(["shortcut.screenshot", "aiEnabled"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "shortcut.screenshot")
  Preferences.setAIEnabled(true)
  let app = launchTestApp()
  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  let model = QuickInputModel(
    scanScreenshot: { .init(image: $0, text: "Screen area") },
    generate: { _, _, _ in .success(("คำแปล", "Local")) })
  let panel = makeTestPanel()
  let window = QuickActionsWindow(model: model, panel: panel)
  defer { window.hide() }
  window.translateScreenshot(image, anchor: try topCenterTestAnchor())
  try await waitForQuickInput { model.phase == .ready }
  // Another window in this process may have held the keyboard when the answer opened.
  window.shortcut(.quickActions)
  try await waitForQuickInput { panel.isKeyWindow }

  // macOS 27 calls Pim active here, although the app being translated is still in front.
  #expect(!app.isActiveInFront)
  let delegate = AppDelegate()
  defer { delegate.settingsWindow.window.close() }
  #expect(delegate.ownAppIsFrontmost == false)
  let input = InputMonitor(secureInputEnabled: { false })
  input.quickMode = .editor
  var pressed: ShortcutAction?
  input.onActionAtPoint = { action, _, _ in pressed = action }
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 23, keyDown: true))
  key.flags = [.maskControl, .maskAlternate, .maskCommand]
  #expect(input.handle(.keyDown, key) == nil)
  try await waitForQuickInput { pressed != nil }
  #expect(pressed == .screenshot)
}

@Test func screenshotKeepsListsParagraphsAndColumnsWhileJoiningEnglishWraps() {
  func line(_ text: String, _ y: CGFloat, x: CGFloat = 5, width: CGFloat = 500)
    -> (String, CGRect)
  {
    (text, CGRect(x: x, y: y, width: width, height: 18))
  }
  let lines = [
    line("The renderer can run across all available", 180),
    line("CPU cores.", 159, width: 110),
    line("> Display version 6.3 in the preview", 117),
    line("> Use 384 tiles with webgl2", 96),
    line("Second column", 96, x: 600),
    line("Open `tool --version` to review", 76, x: 600),
    line("the report.", 56, x: 600),
    line("A. Do not send the signed file", 36, x: 600),
    line("B. Wait for approval", 16, x: 600),
  ]
  #expect(
    QuickInput.screenshotText(lines) == """
      The renderer can run across all available CPU cores.

      > Display version 6.3 in the preview
      > Use 384 tiles with webgl2
      Second column
      Open `tool --version` to review
      the report.
      A. Do not send the signed file
      B. Wait for approval
      """)
}

@Test @MainActor func screenshotFailureKeepsActionsAndRetryInTheOriginalPanel() async throws {
  launchTestApp()
  let source = "First paragraph.\n\nSecond paragraph."
  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  let answer = String(repeating: "ย่อหน้าที่แปลเรียบร้อยแล้ว\n", count: 36)
  var calls = 0
  var resume: CheckedContinuation<Void, Never>?
  let model = QuickInputModel(
    scanScreenshot: { .init(image: $0, text: source) },
    generate: { _, text, _ in
      #expect(text == source)
      calls += 1
      if calls == 1 {
        AIRequestProgress.current?.publish("ย่อหน้าแรก", completed: 16, total: source.utf16.count)
        await withCheckedContinuation { resume = $0 }
        return .failure(.translationMismatch)
      }
      return .success((answer, "Local"))
    })
  let panel = makeTestPanel()
  let window = QuickActionsWindow(model: model, panel: panel)
  defer { window.hide() }
  let anchor = try topCenterTestAnchor()
  var copied: String?
  window.copyResult = { value in
    copied = value
    return true
  }
  window.translateScreenshot(image, anchor: anchor)
  let host = panel.contentView
  func control(_ id: String) -> SettingsAX? {
    SettingsAX.application.windows.first { $0.id == "ai.quick.window" }?.find(id)
  }
  try await waitForQuickInput { resume != nil && control("ai.preview.text") != nil }
  #expect(control("ai.quick.copy") == nil && model.answer == nil)
  resume?.resume()
  try await waitForQuickInput { model.phase == .failed && control("ai.quick.retry") != nil }
  #expect(model.progress.preview.isEmpty && model.answer == nil && copied == nil)
  #expect(panel.contentView === host && window.isVisible && model.image != nil)
  #expect(control("ai.quick.copy") == nil && control("ai.quick.input") == nil)
  #expect(control("ai.quick.edit") != nil && control("ai.quick.error") != nil)
  let retry = try #require(control("ai.quick.retry"))
  #expect(retry.pressInEventLoop() == .success)
  try await waitForQuickInput { model.phase == .ready && control("ai.quick.copy") != nil }
  #expect(calls == 2 && copied == nil && model.answer?.text == answer)
  #expect(window.isVisible && panel.contentView === host && control("ai.quick.edit") != nil)
  #expect(control("ai.result.text") != nil && control("ai.quick.retry") == nil)
  let text = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  let scroll = try #require(text.enclosingScrollView)
  #expect(text.isSelectable && !text.isEditable && scroll.hasVerticalScroller)
  text.scrollToEndOfDocument(nil)
  #expect(scroll.contentView.bounds.minY > 0)
  #expect(try #require(control("ai.quick.copy")).pressInEventLoop() == .success)
  try await waitForQuickInput { !window.isVisible }
  #expect(copied == answer)
}

@Test @MainActor func cancellingScreenshotDuringPreviewCannotOverwriteANewRequest() async throws {
  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  var reply: CheckedContinuation<Void, Never>?
  let model = QuickInputModel(
    scanScreenshot: { .init(image: $0, text: "The first report.\nThe last report.") },
    generate: { _, text, _ in
      if text == "Another draft." { return .success(("คำตอบใหม่", nil)) }
      AIRequestProgress.current?.publish("ตัวอย่าง", completed: 15, total: 32)
      await withCheckedContinuation { reply = $0 }
      return .success(("คำตอบเก่า", nil))
    })
  model.translateScreenshot(image)
  try await waitForQuickInput { reply != nil }
  let old = model.progress
  #expect(!old.preview.isEmpty && model.answer == nil && !model.canRun)
  model.reset()
  #expect(old.preview.isEmpty && model.image == nil)
  model.edit("Another draft.")
  model.run(.translation)
  try await waitForQuickInput { model.phase == .ready }
  reply?.resume()
  await Task.yield()
  #expect(model.answer?.text == "คำตอบใหม่" && model.progress !== old)
}

@Test @MainActor func quickRewriteKeepsTheVerifiedTranslationThroughCancelAndFailure() async throws
{
  let translated = "อย่าส่ง 3 รายการ"
  var reply: CheckedContinuation<CommandController.AIResponse, Never>?
  var events = [DiagnosticEvent]()
  let draft = QuickInputModel(
    diagnose: { events.append($0) },
    generate: { command, source, options in
      if command == .translation { return .success((translated, "Translation")) }
      #expect(source == translated && options.rewriteLanguage == .thai && options.tone == .concise)
      return await .success(withCheckedContinuation { reply = $0 })
    })
  draft.paste(.text("Do not send 3 items."))
  draft.options.target = .thai
  draft.run(.translation)
  try await waitForQuickInput { draft.phase == .ready }
  draft.toggleComparison()
  let displayed = try #require(draft.display?.content)
  draft.rewriteTranslation(tone: .concise)
  try await waitForQuickInput { reply != nil }
  #expect(draft.phase == .generating && draft.answer == nil && draft.display == nil)
  #expect(draft.cancelTranslationRewrite())
  #expect(draft.display?.content === displayed)
  reply?.resume(returning: ("กรุณาอย่าส่ง 3 รายการ", "Rewrite"))
  reply = nil
  draft.rewriteTranslation(tone: .concise)
  try await waitForQuickInput { reply != nil }
  reply?.resume(returning: ("ส่ง 3 รายการ", "Invalid rewrite"))
  try await waitForQuickInput { draft.phase == .ready }
  #expect(draft.answer?.text == translated && draft.action == .translation)
  #expect(draft.display?.content === displayed)
  #expect(draft.error != nil && draft.text == "Do not send 3 items.")
  #expect(events.map(\.status) == ["pasted", "resultReady", "cancelled", "translationMismatch"])
  #expect(Set(events.compactMap(\.traceID)).count == 1)
}

@Test @MainActor func quickRewriteReturnsToTheSamePlaceInATranslatedTable() async throws {
  launchTestApp()
  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  let source = "This is a synthetic table."
  let row = "รายละเอียดของรายการสำหรับตรวจสอบตัวอย่างยาว\tข้อมูลเพิ่มเติมสำหรับตรวจสอบตัวอย่างยาว"
  let translation = Array(repeating: row, count: 40).joined(separator: "\n")
  var finish: CheckedContinuation<Void, Never>?
  let model = QuickInputModel(
    scanScreenshot: { .init(image: $0, text: source) },
    generate: {
      command, _, _ in
      if command == .translation { return .success((translation, nil)) }
      await withCheckedContinuation { finish = $0 }
      return .success(("ตรวจสอบรายการ", nil))
    })
  let panel = makeTestPanel()
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  let anchor = try topCenterTestAnchor()
  quick.translateScreenshot(image, anchor: anchor)
  func scroll() -> NSScrollView? {
    (viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)?.enclosingScrollView
  }
  try await waitForQuickInput { model.phase == .ready && scroll()?.hasVerticalScroller == true }
  let first = try #require(scroll())
  #expect(first.hasHorizontalScroller)
  let clip = first.contentView
  clip.scroll(to: NSPoint(x: 65, y: 260))
  first.reflectScrolledClipView(clip)
  let reading = clip.bounds.origin
  try #require(reading.x > 0 && reading.y > 0)

  model.rewriteTranslation(tone: .formal)
  try await waitForQuickInput { finish != nil && scroll() == nil }
  quick.dismissOnEscape()
  finish?.resume()
  try await waitForQuickInput { model.phase == .ready && scroll() != nil }
  try await Task.sleep(for: .milliseconds(100))
  let returned = try #require(scroll()).contentView.bounds.origin
  #expect(abs(returned.x - reading.x) < 1 && abs(returned.y - reading.y) < 1)
}

@Test @MainActor func quickRewriteKeepsTheTranslationWhenAShortAnswerChangesLanguage() async throws
{
  let draft = QuickInputModel { command, _, _ in
    .success((command == .translation ? "Hello" : "สวัสดี", nil))
  }
  draft.edit("หวัดดี")
  draft.options.target = .english
  draft.run(.translation)
  try await waitForQuickInput { draft.canRewriteTranslation }
  draft.rewriteTranslation(tone: .formal)
  try await waitForQuickInput { draft.phase == .ready }
  #expect(draft.answer?.text == "Hello" && draft.error != nil)
  #expect(draft.canRewriteTranslation && !draft.canGoBackToTranslation)
}

@Test @MainActor func quickActionsKeepsPickersAndTableErrorsInsideSmallWindows() async throws {
  launchTestApp()
  let saved = preserveDefaults(["comparison.translation"])
  defer { saved() }
  Preferences.setComparison(.onDemand, for: .translation)
  let table = """
    Column Alpha Header\tColumn Beta Header\tColumn Gamma Header\tColumn Delta Header
    1000.50\t2000.75\t3000.25\t4000.00
    5000.50\t6000.75\t7000.25\t8000.00
    """
  let model = QuickInputModel(
    scanScreenshot: { .init(image: $0, text: table) },
    generate: { command, text, _ in
      command == .translation ? .success((text, nil)) : .failure(.translationMismatch)
    })
  let panel = makeTestPanel()
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let narrow = NSRect(x: screen.midX - 170, y: screen.midY - 250, width: 340, height: 500)
  quick.show(
    preferred: .translation, selection: nil,
    anchor: .init(position: .topCenter, mouse: .zero, selection: nil, visible: narrow))
  func checkBounds(_ ids: [String]) throws {
    let ui = try #require(SettingsAX.application.windows.first { $0.id == "ai.quick.window" })
    for id in ids {
      let control = try #require(ui.find("ai.quick." + id))
      #expect(ui.frame.contains(control.frame), "\(id) clipped at \(panel.frame.size)")
    }
  }
  try await Task.sleep(for: .milliseconds(120))
  try checkBounds(["tone", "target", "paste", "translation", "rewrite"])
  if let dir = renderDirectory { try capturePanel(panel, at: dir.path, name: "quick-narrow") }
  quick.hide()

  let image = try #require(NSBitmapImageRep(data: try sampleImage())?.cgImage)
  let anchor = AIResultAnchor(position: .topCenter, mouse: .zero, selection: nil, visible: screen)
  quick.translateScreenshot(image, anchor: anchor)
  try await waitForQuickInput { model.canRewriteTranslation }
  try await Task.sleep(for: .milliseconds(120))
  model.rewriteTranslation(tone: .concise)
  try await waitForQuickInput { model.phase == .ready && model.error != nil }
  try await Task.sleep(for: .milliseconds(120))
  let text = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  #expect(text.enclosingScrollView?.hasHorizontalScroller == true)
  #expect(panel.frame.width == min(388, screen.width - 32))
  try checkBounds(["copy", "edit", "compare", "error"])
  if let dir = renderDirectory { try capturePanel(panel, at: dir.path, name: "quick-table-error") }
}
