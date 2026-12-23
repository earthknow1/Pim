import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test @MainActor func quickPanelKeepsDraftAndAnswerWhenFocusMovesAway() async throws {
  launchTestApp()
  let anchor = try topCenterTestAnchor()
  let panel = makeTestPanel()
  let draft = QuickInputModel { _, _, _ in .success(("Answer", nil)) }
  let quick = QuickActionsWindow(model: draft, panel: panel)
  defer { quick.hide() }
  var mode: InputMonitor.QuickMode?
  quick.onModeChange = { mode = $0 }
  quick.show(preferred: .quickActions, selection: nil, anchor: anchor)
  draft.edit("Keep this draft")
  let lostFocus = Notification(name: NSWindow.didResignKeyNotification, object: panel)
  quick.windowDidResignKey(lostFocus)
  try #require(quick.isVisible && mode == nil)
  #expect(draft.text == "Keep this draft")
  quick.shortcut(.quickActions)
  #expect(mode == .editor)
  quick.handle(.confirm)
  quick.windowDidResignKey(lostFocus)
  try await waitForQuickInput { draft.phase == .ready }
  #expect(quick.isVisible && mode == nil && draft.answer?.text == "Answer")
  quick.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: panel))
  #expect(mode == .editor)
  quick.windowDidResignKey(lostFocus)
  #expect(quick.isVisible && draft.answer?.text == "Answer")
  panel.cancelOperation(nil)
  #expect(!quick.isVisible && draft.text.isEmpty && draft.answer == nil)
}

@Test @MainActor func quickChooserReleasesKeysWithoutClosingOrChangingSelection() throws {
  launchTestApp()
  let visible = try #require(NSScreen.main?.visibleFrame)
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in .failure(.unavailable) }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  quick.onModeChange = { input.quickMode = $0 }
  quick.show(
    preferred: .quickActions, selection: .init(text: "Original", writable: nil),
    anchor: AIResultAnchor(position: .topCenter, mouse: .zero, selection: nil, visible: visible))
  #expect(input.quickMode == .menu)
  quick.releaseMenuKeys()
  #expect(quick.isMenu && input.quickMode == nil)
  for code: CGKeyCode in [123, 124, 36, 9] {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    key.flags = code == 9 ? .maskCommand : []
    #expect(input.handle(.keyDown, key) != nil)
  }
  quick.shortcut(.quickActions)
  #expect(input.quickMode == .menu && !panel.isKeyWindow)
  var chosen: String?
  quick.onChoice = { _, selection, _, _ in chosen = selection.text }
  quick.handle(.confirm)
  #expect(chosen == "Original" && !quick.isVisible)
}

@Test @MainActor func quickPanelPreservesDragAndReturnsFocusToTheDraft() async throws {
  let restore = preserveDefaults(["comparison.rewrite"])
  defer { restore() }
  UserDefaults.standard.set("onDemand", forKey: "comparison.rewrite")
  launchTestApp()
  let anchor = try topCenterTestAnchor()
  let panel = makeTestPanel()
  let draft = QuickInputModel { _, _, _ in
    try? await Task.sleep(for: .milliseconds(300))
    return .success(("A new answer", nil))
  }
  let quick = QuickActionsWindow(model: draft, panel: panel)
  defer { quick.hide() }
  func settle() async throws {
    try await Task.sleep(for: .milliseconds(100))
    panel.layoutIfNeeded()
  }
  func checkHeader(_ phase: String) throws {
    let content = try #require(panel.contentView)
    let p = NSPoint(x: panel.frame.width * 0.38, y: panel.frame.height - 24)
    let hit = content.hitTest(p)
    #expect(
      hit?.accessibilityIdentifier() == "ai.header.drag", "\(phase) header did not receive drag")
    let closePoint = NSPoint(x: panel.frame.width - 28, y: panel.frame.height - 24)
    #expect(content.hitTest(closePoint)?.accessibilityIdentifier() != "ai.header.drag")
  }
  quick.show(preferred: .rewrite, selection: nil, anchor: anchor)
  try await settle()
  try checkHeader("Empty")
  #expect(panel.hasShadow && panel.isMovable)
  #expect(!quick.contains(NSPoint(x: panel.frame.minX - 1, y: panel.frame.midY)))
  if ProcessInfo.processInfo.environment["TA_QUICK_NATIVE"] == "1", let dir = renderDirectory {
    try checkPanelShadow(panel, directory: dir)
  }
  #expect(abs(panel.frame.width - 388) <= 1)
  let original = panel.frame
  let moved = CGPoint(x: original.minX + 68, y: original.maxY - 77)
  NotificationCenter.default.post(name: NSWindow.willMoveNotification, object: panel)
  panel.setFrameTopLeftPoint(moved)
  let editor = try #require(panel.firstResponder as? NSTextView)
  editor.insertText("Please review this.", replacementRange: editor.selectedRange())
  let range = NSRange(location: 7, length: 6)
  editor.setSelectedRange(range)
  try await settle()
  #expect(abs(panel.frame.minX - moved.x) < 1 && abs(panel.frame.maxY - moved.y) < 1)
  quick.handle(.confirm)
  try await settle()
  try checkHeader("Generating")
  #expect(abs(panel.frame.minX - moved.x) < 1 && abs(panel.frame.maxY - moved.y) < 1)
  try await waitForQuickInput { draft.phase == .ready }
  try await settle()
  try checkHeader("Answer")
  #expect(abs(panel.frame.minX - moved.x) < 1 && abs(panel.frame.maxY - moved.y) < 1)
  draft.toggleComparison()
  try await settle()
  #expect(abs(panel.frame.minX - moved.x) < 1 && abs(panel.frame.maxY - moved.y) < 1)
  let ax = try #require(SettingsAX.application.windows.first { $0.id == "ai.quick.window" })
  let edit = try #require(ax.find("ai.quick.edit"))
  #expect(edit.pressInEventLoop() == .success)
  try await settle()
  let focused = panel.firstResponder as? NSTextView
  #expect(focused?.selectedRange() == range)
  #expect(focused?.string == "Please review this.")
  #expect(abs(panel.frame.minX - moved.x) < 1 && abs(panel.frame.maxY - moved.y) < 1)
  quick.hide()
  quick.show(preferred: .rewrite, selection: nil, anchor: anchor)
  try await settle()
  #expect(panel.frame == original)
}

@Test @MainActor func draggedQuickMenuHandsOffItsPositionAndKeepsSourceFocus() async throws {
  launchTestApp()
  let visible = try #require(NSScreen.main?.visibleFrame)
  let selection = NSRect(x: visible.midX - 45, y: visible.midY, width: 90, height: 18)
  let anchor = AIResultAnchor(
    position: .selection, mouse: .zero, selection: selection, visible: visible)
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in .failure(.unavailable) }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  var forwarded: AIResultAnchor?
  quick.onChoice = { _, source, anchor, _ in
    #expect(source.text == "Keep this selection")
    forwarded = anchor
  }
  quick.show(
    preferred: .quickActions,
    selection: .init(text: "Keep this selection", writable: nil), anchor: anchor)
  try await Task.sleep(for: .milliseconds(100))
  #expect(!panel.isKeyWindow)
  let point = NSPoint(x: visible.midX - 195, y: visible.midY + 200)
  NotificationCenter.default.post(name: NSWindow.willMoveNotification, object: panel)
  panel.setFrameTopLeftPoint(point)
  try await Task.sleep(for: .milliseconds(80))
  #expect(!panel.isKeyWindow)
  quick.handle(.left)
  quick.handle(.confirm)
  let received = try #require(forwarded)
  #expect(received.selection == selection)
  for height in [125, 390] {
    let placement = received.place(NSSize(width: 380, height: height))
    #expect(placement.arrowEdge == nil)
    #expect(abs(placement.frame.minX - point.x) < 1 && abs(placement.frame.maxY - point.y) < 1)
  }
}

/// Include the native shadow in this capture. A screenshot with -o removes the very
/// pixels we need to inspect, and a cached SwiftUI bitmap may be entirely transparent.
@MainActor private func checkPanelShadow(_ panel: NSPanel, directory: URL) throws {
  let file = directory.appendingPathComponent("quick-native-shadow.png")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let capture = Process()
  capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  capture.arguments = ["-x", "-l", String(panel.windowNumber), file.path]
  try capture.run()
  capture.waitUntilExit()
  try #require(capture.terminationStatus == 0)
  let image = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
  let w = image.pixelsWide
  let h = image.pixelsHigh
  let scale = panel.backingScaleFactor
  try #require(image.hasAlpha && CGFloat(w) > panel.frame.width * scale)
  func alpha(_ x: Int, _ y: Int) -> CGFloat {
    image.colorAt(x: x, y: y)?.alphaComponent ?? 1
  }
  #expect(alpha(w / 2, h / 2) > 0.5)
  let limit = CGFloat(1) / 255
  #expect((0..<w).allSatisfy { alpha($0, 0) <= limit && alpha($0, h - 1) <= limit })
  #expect((0..<h).allSatisfy { alpha(0, $0) <= limit && alpha(w - 1, $0) <= limit })
  let outside = NSPoint(x: panel.frame.minX - 1, y: panel.frame.midY)
  #expect(NSWindow.windowNumber(at: outside, belowWindowWithWindowNumber: 0) != panel.windowNumber)
}

@Test @MainActor func verifiedTranslationExposesRewriteInBothPanels() async throws {
  launchTestApp()
  let anchor = try topCenterTestAnchor()
  let restore = preserveDefaults(["rewriteTone", "appAI", "comparison.rewrite"])
  defer { restore() }
  Preferences.setComparison(.onDemand, for: .rewrite)
  UserDefaults.standard.set(RewriteTone.friendly.rawValue, forKey: "rewriteTone")
  let bundle = "test.translation-origin"
  Preferences.setAppAI(.init(tone: .formal), for: bundle)
  let panel = makeTestPanel()
  let result = AIResultWindow(panel: panel)
  defer { result.hide() }
  var selectionTones = [RewriteTone]()
  result.onRewrite = { _, tone in selectionTones.append(tone) }
  result.show(
    .init(
      action: .translation, text: "ส่งรายงาน", anchor: anchor, canReplace: true,
      original: "Send the report", translationTarget: .thai,
      options: Preferences.aiOptions(in: bundle)))
  try await Task.sleep(for: .milliseconds(150))
  let selection = try #require(SettingsAX.application.windows.first { $0.id == "ai.result.window" })
  if let dir = renderDirectory {
    try capturePanel(panel, at: dir.path, name: "result-translation-min")
  }
  let more = try #require(selection.find("ai.result.more"))
  #expect(selection.frame.contains(more.frame))
  #expect(selection.find("ai.result.close") != nil)
  let menu = try resultMoreMenu(in: panel)
  #expect(menu.item(withTitle: "Edit Input") != nil)
  let tones = try #require(menu.item(withTitle: "Tone")?.submenu)
  try chooseResultItem("Rewrite", in: menu)
  try chooseResultItem(RewriteTone.friendly.title(thai: false), in: tones)
  #expect(selectionTones == [.formal, .friendly])
  result.show(
    .init(
      action: .rewrite, text: "ส่งรายงาน", anchor: anchor, canReplace: true,
      original: "ส่งรายงาน", rewriteOfTranslation: true))
  try await waitForQuickInput { selection.find("ai.result.back") != nil }
  #expect(selection.find("ai.result.compare") == nil)
  #expect(selection.find("ai.result.unchanged")?.name == "No changes")
  #expect(selection.find("ai.result.replace") != nil && selection.find("ai.result.copy") != nil)
  result.hide()

  var requests = [Command]()
  var quickTones = [RewriteTone]()
  let model = QuickInputModel { command, _, options in
    requests.append(command)
    if command == .rewrite { quickTones.append(options.tone) }
    return .success(("ส่งรายงาน", "Test model"))
  }
  let quickPanel = makeTestPanel()
  let quick = QuickActionsWindow(model: model, panel: quickPanel)
  defer { quick.hide() }
  quick.show(preferred: .translation, selection: nil, anchor: anchor, bundle: bundle)
  model.edit("Send the report")
  model.run(.translation)
  quick.windowDidResignKey(.init(name: NSWindow.didResignKeyNotification, object: quickPanel))
  try await waitForQuickInput { model.phase == .ready }
  try await Task.sleep(for: .milliseconds(150))
  let input = try #require(SettingsAX.application.windows.first { $0.id == "ai.quick.window" })
  #expect(input.find("ai.quick.rewriteAnswer") == nil && input.find("ai.translateAgain") == nil)
  try chooseResultItem("Rewrite", in: resultMoreMenu(in: quickPanel, "ai.quick.more"))
  try await waitForQuickInput { model.canGoBackToTranslation }
  #expect(quickTones == [.formal] && requests == [.translation, .rewrite])
  #expect(input.find("ai.quick.replace") == nil)
  try await waitForQuickInput { input.find("ai.quick.back") != nil }
  if let dir = renderDirectory {
    try await Task.sleep(for: .milliseconds(120))
    try capturePanel(quickPanel, at: dir.path, name: "quick-unchanged-min")
  }
  #expect(input.find("ai.quick.compare") == nil)
  #expect(input.find("ai.quick.unchanged")?.name == "No changes")
  #expect(
    Preferences.aiOptions(in: bundle).tone == .formal && Preferences.aiOptions().tone == .friendly)
}

@Test(arguments: [false, true]) @MainActor
func answersLookAndWorkTheSameInBothPanels(rewrite: Bool) async throws {
  let restore = preserveDefaults(["comparison.rewrite", "comparison.translation"])
  defer { restore() }
  Preferences.setComparison(.onDemand, for: .rewrite)
  Preferences.setComparison(.onDemand, for: .translation)
  launchTestApp()
  let anchor = try topCenterTestAnchor()
  let source = "Please check the report."
  let answer = "Kindly check the report."
  let action: ShortcutAction = rewrite ? .rewrite : .translation

  let panel = makeTestPanel()
  let result = AIResultWindow(panel: panel)
  defer { result.hide() }
  var edited: UUID?
  result.onEditInput = { edited = $0 }
  let shown = CommandSession.AIResult(
    action: action, text: answer, anchor: anchor, canReplace: true, modelName: "Test model",
    original: source, translationTarget: rewrite ? nil : .english)
  result.show(shown)
  let quickPanel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in .success((answer, "Test model")) }
  let quick = QuickActionsWindow(model: model, panel: quickPanel)
  defer { quick.hide() }
  quick.show(preferred: action, selection: nil, anchor: anchor)
  model.edit(source)
  model.options.target = .english
  model.run(action)
  func tree(_ id: String) -> SettingsAX? {
    SettingsAX.application.windows.first { $0.id == id }
  }
  try await waitForQuickInput {
    tree("ai.result.window")?.find("ai.result.copy") != nil
      && tree("ai.quick.window")?.find("ai.quick.copy") != nil
  }
  try await Task.sleep(for: .milliseconds(150))
  if let dir = renderDirectory {
    try capturePanel(panel, at: dir.path, name: "same-result-\(action.rawValue)")
    try capturePanel(quickPanel, at: dir.path, name: "same-quick-\(action.rawValue)")
  }
  let selection = try #require(tree("ai.result.window"))
  let input = try #require(tree("ai.quick.window"))

  // The same control sits at the same distance from the same corner of either panel.
  func gap(_ window: SettingsAX, _ id: String, fromRight: Bool) throws -> CGPoint {
    let frame = try #require(window.find(id)).frame
    return CGPoint(
      x: fromRight ? window.frame.maxX - frame.maxX : frame.minX - window.frame.minX,
      y: frame.midY - window.frame.minY)
  }
  #expect(panel.frame.height == quickPanel.frame.height)
  for (name, fromRight) in [
    ("close", true), ("expand", true), ("modelName", false), ("compare", true),
  ] {
    let a = try gap(selection, "ai.result." + name, fromRight: fromRight)
    let b = try gap(input, "ai.quick." + name, fromRight: fromRight)
    #expect(abs(a.x - b.x) <= 1 && abs(a.y - b.y) <= 1, "\(name) \(a) \(b)")
  }
  let first = try gap(selection, "ai.result.replace", fromRight: false)
  let other = try gap(input, "ai.quick.copy", fromRight: false)
  #expect(abs(first.x - other.x) <= 1 && abs(first.y - other.y) <= 1)
  #expect(selection.find("ai.result.copy") != nil && input.find("ai.quick.edit") != nil)
  #expect(input.find("ai.quick.replace") == nil && selection.find("ai.result.edit") == nil)

  // Secondary actions share one menu. Only Edit Input moves, because Quick Actions shows it.
  func titles(_ panel: NSWindow, _ id: String) throws -> [String] {
    guard viewWithID(id, in: panel.contentView) != nil else { return [] }
    return try resultMoreMenu(in: panel, id).items.dropFirst().filter { !$0.isSeparatorItem }
      .map(\.title)
  }
  let more = try titles(panel, "ai.result.more")
  #expect(more == (rewrite ? ["Edit Input"] : ["Rewrite", "Tone", "Edit Input"]))
  let quickMore = try titles(quickPanel, "ai.quick.more").filter { $0 != "Translate Again" }
  #expect(quickMore == more.dropLast())
  try chooseResultItem("Edit Input", in: resultMoreMenu(in: panel))
  #expect(edited == shown.id)
}

@Test @MainActor func answerButtonShowsTheShortcutThatTriggersIt() async throws {
  let restore = preserveDefaults(["comparison.translation"])
  defer { restore() }
  Preferences.setComparison(.onDemand, for: .translation)
  launchTestApp()
  let panel = makeTestPanel()
  let window = AIResultWindow(panel: panel)
  defer { window.hide() }
  var title: String? = "⌃⌥⌘8"
  var asked: [ShortcutAction] = []
  window.shortcutTitle = {
    asked.append($0)
    return title
  }
  let anchor = try topCenterTestAnchor()
  var answer = CommandSession.AIResult(
    action: .rewrite, text: "ส่งรายงาน", anchor: anchor, canReplace: true, original: "Report",
    rewriteOfTranslation: true)
  func width(_ id: String) -> CGFloat? {
    let tree = SettingsAX.application.windows.first { $0.id == "ai.result.window" }
    return tree?.find("ai.result." + id)?.frame.width
  }
  window.show(answer)
  try await waitForQuickInput { width("replace") != nil }
  try await Task.sleep(for: .milliseconds(120))
  #expect(asked == [.translation])
  let labelled = try #require(width("replace"))
  let copy = try #require(width("copy"))
  if let dir = renderDirectory { try capturePanel(panel, at: dir.path, name: "shortcut-replace") }
  let tree = try #require(SettingsAX.application.windows.first { $0.id == "ai.result.window" })
  #expect(tree.find("ai.result.replace")?.name == "Replace")
  #expect(tree.find("ai.result.replace")?.string(kAXHelpAttribute) == "Replace (⌃⌥⌘8)")

  // Only the button the shortcut presses carries it.
  answer.canReplace = false
  answer.sourceIsUntouched = true
  window.show(answer)
  try await waitForQuickInput { width("replace") == nil && (width("copy") ?? 0) > copy + 20 }
  if let dir = renderDirectory { try capturePanel(panel, at: dir.path, name: "shortcut-copy") }
  answer.sourceIsUntouched = false
  window.show(answer)
  try await waitForQuickInput { width("copy") == copy }

  // An unassigned shortcut shows nothing, and an oversized one never pushes out the comparison.
  answer.canReplace = true
  title = nil
  window.show(answer)
  try await waitForQuickInput { (width("replace") ?? labelled) < labelled - 20 }
  let plain = try #require(width("replace"))
  title = String(repeating: "⌃⌥⇧⌘", count: 8)
  window.show(answer)
  try await Task.sleep(for: .milliseconds(120))
  #expect(width("replace") == plain)
  #expect(panel.frame.width <= 380)
}

@Test(arguments: [ComparisonMode.onDemand, .always])
@MainActor func quickRewriteRevealsTheFirstEditAndCopiesThePlainAnswer(mode: ComparisonMode)
  async throws
{
  let restore = preserveDefaults(["comparison.rewrite"])
  defer { restore() }
  Preferences.setComparison(mode, for: .rewrite)
  launchTestApp()
  let panel = makeTestPanel()
  let start = String(repeating: "อ่านรายละเอียดของโครงการก่อนส่งเอกสารให้ทีม\n", count: 34)
  let translation = start + "ส่งรายงานวันศุกร์"
  let answer = start + "ส่งรายงานวันจันทร์"
  let model = QuickInputModel { command, _, _ in
    .success((command == .translation ? translation : answer, "ChindaMT 4B"))
  }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  var copied: String?
  quick.copyResult = {
    copied = $0
    return true
  }
  let anchor = try topCenterTestAnchor()
  quick.show(preferred: .translation, selection: nil, anchor: anchor)
  model.edit("Please send the report on Friday.")
  model.options.target = .thai
  quick.handle(.confirm)
  let window = try #require(SettingsAX.application.windows.first { $0.id == "ai.quick.window" })
  func click(_ id: String) async throws {
    // SwiftUI publishes the button before the queued panel resize has finished.
    let identifier = "ai.quick." + id
    var previous: NSRect?
    try await waitForQuickInput {
      panel.layoutIfNeeded()
      let frame = window.find(identifier)?.frame
      defer { previous = frame }
      return frame?.isEmpty == false && frame == previous
    }
    try #require(window.find(identifier)).click(in: panel)
  }
  try await waitForQuickInput { window.find("ai.quick.more") != nil }
  try await Task.sleep(for: .milliseconds(120))
  if mode == .onDemand, let dir = renderDirectory {
    try capturePanel(panel, at: dir.path, name: "quick-translation")
  }
  try chooseResultItem("Rewrite", in: resultMoreMenu(in: panel, "ai.quick.more"))
  try await waitForQuickInput { window.find("ai.quick.back") != nil }
  let text = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  if mode == .onDemand {
    try #require(text.string == answer)
    try await click("compare")
  }
  try await waitForQuickInput { window.find("ai.quick.compare")?.name == "Hide Changes" }
  try await waitForQuickInput { text.string.contains("ศุกร์") }
  if mode == .onDemand, let dir = renderDirectory {
    try capturePanel(panel, at: dir.path, name: "quick-changes")
  }
  let storage = try #require(text.textStorage)
  let deletion = (text.string as NSString).range(of: "ศุกร์")
  #expect(storage.attribute(.strikethroughStyle, at: deletion.location, effectiveRange: nil) != nil)
  let layout = try #require(text.layoutManager)
  let container = try #require(text.textContainer)
  let glyphs = layout.glyphRange(forCharacterRange: deletion, actualCharacterRange: nil)
  // AppKit scrolls during layout after the attributed string becomes observable.
  try await waitForQuickInput {
    panel.layoutIfNeeded()
    let frame = layout.boundingRect(forGlyphRange: glyphs, in: container)
    return text.visibleRect.intersects(frame)
  }
  let editFrame = layout.boundingRect(forGlyphRange: glyphs, in: container)
  #expect(text.visibleRect.intersects(editFrame), "Show Changes left the only edit offscreen")
  try await click("compare")
  try await waitForQuickInput { text.string == answer }
  try await click("compare")
  try await waitForQuickInput { text.string.contains("ศุกร์") }
  try await click("copy")
  #expect(copied == answer && !quick.isVisible)
  #expect(model.display == nil && model.answer == nil && !model.canGoBackToTranslation)
}

@Test @MainActor func resultPanelOpensAtStandardSizeAndExpandsFromTheHeaderButton() async throws {
  launchTestApp()
  let visible = try #require(NSScreen.main?.visibleFrame)
  let anchor = AIResultAnchor(
    position: .mouse, mouse: NSPoint(x: visible.midX, y: visible.midY),
    selection: nil, visible: visible)
  let restore = preserveDefaults(["aiResultPanelSize"])
  defer { restore() }
  UserDefaults.standard.set(["width": 560.0, "height": 480.0], forKey: "aiResultPanelSize")
  let panel = makeTestPanel()
  let result = AIResultWindow(panel: panel)
  defer { result.hide() }
  let longText = String(repeating: "Continue reading the report.\n", count: 42)
  let standardWidth = min(380, visible.width - 24)
  let expandedWidth = min(620, visible.width - 24)
  func show(_ text: String, in window: AIResultWindow) {
    window.show(.init(action: .rewrite, text: text, anchor: anchor, canReplace: false))
  }
  func sizeButton() throws -> SettingsAX {
    let tree = try #require(
      SettingsAX.application.windows.first { $0.id == "ai.result.window" })
    return try #require(tree.find("ai.result.expand"))
  }
  func settle() async throws {
    try await Task.sleep(for: .milliseconds(120))
  }
  func pressSizeButton() async throws {
    let button = try sizeButton()
    #expect(button.pressInEventLoop() == .success)
    try await settle()
  }
  var events = [DiagnosticEvent]()
  let trace = CommandTrace(.rewrite, record: { events.append($0) })
  var loading = NSRect.zero
  try CommandTrace.$current.withValue(trace) {
    result.showProgress(.rewrite, anchor: anchor)
    loading = panel.frame
    #expect(loading.width == standardWidth)
    #expect(loading.height < 200)
    try dragPanelCorner(panel, dx: 82, dy: -170)
    #expect(panel.frame == loading)
  }
  #expect(try sizeButton().name == "Expand")
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth)
  #expect(try sizeButton().name == "Collapse")
  try await pressSizeButton()
  #expect(panel.frame == loading)
  #expect(try sizeButton().name == "Expand")
  CommandTrace.$current.withValue(trace) {
    show(longText, in: result)
  }
  try await settle()
  let standardLong = panel.frame
  #expect(standardLong.width == standardWidth && standardLong.height > loading.height)
  #expect(events.isEmpty)
  if let dir = renderDirectory {
    try capturePanel(panel, at: dir.path, name: "result-standard")
  }
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth && panel.frame.height > standardLong.height)
  #expect(try sizeButton().name == "Collapse")
  if let dir = renderDirectory {
    try capturePanel(panel, at: dir.path, name: "result-expanded")
  }
  try await pressSizeButton()
  #expect(panel.frame == standardLong)
  #expect(try sizeButton().name == "Expand")
  let numbered =
    (1...60)
    .map { "Line \($0): " + String(repeating: "reading the wrapped report carefully ", count: 3) }
    .joined(separator: "\n")
  func resultTextView() throws -> NSTextView {
    try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  }
  CommandTrace.$current.withValue(trace) {
    show(numbered, in: result)
  }
  try await settle()
  try await waitForQuickInput {
    (viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)?
      .enclosingScrollView?.hasVerticalScroller == true
  }
  scrollTextViewToLogicalLine(30, in: try resultTextView())
  panel.contentView?.layoutSubtreeIfNeeded()
  let topBefore = try #require(topVisibleLogicalLine(in: try resultTextView()))
  #expect(topBefore.hasPrefix("Line 30:"))
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth)
  #expect(
    panel.frame.minX >= visible.minX && panel.frame.maxX <= visible.maxX
      && panel.frame.minY >= visible.minY && panel.frame.maxY <= visible.maxY)
  #expect(topVisibleLogicalLine(in: try resultTextView()) == topBefore)
  try await pressSizeButton()
  #expect(panel.frame.width == standardWidth)
  #expect(topVisibleLogicalLine(in: try resultTextView()) == topBefore)
  CommandTrace.$current.withValue(trace) {
    result.showProgress(.rewrite, anchor: anchor)
  }
  try await settle()
  #expect(panel.frame.width == standardWidth)
  #expect(try sizeButton().name == "Expand")
  #expect(events.isEmpty)
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth)
  #expect(try sizeButton().name == "Collapse")
  CommandTrace.$current.withValue(trace) {
    show(longText, in: result)
  }
  try await settle()
  #expect(panel.frame.width == expandedWidth)
  #expect(try sizeButton().name == "Collapse")
  result.hide()
  let reopened = makeTestPanel()
  let next = AIResultWindow(panel: reopened)
  defer { next.hide() }
  show("Done.", in: next)
  try await settle()
  #expect(reopened.frame.width == standardWidth)
  #expect(reopened.frame.height < standardLong.height)
  show(longText, in: next)
  try await settle()
  #expect(reopened.frame.size == standardLong.size)
  #expect(events.isEmpty)
}

@Test @MainActor func resultPanelStartsNewCommandAtStandardSizeWithoutProgressNotices() async throws
{
  launchTestApp()
  let visible = try #require(NSScreen.main?.visibleFrame)
  let anchor = AIResultAnchor(
    position: .mouse, mouse: NSPoint(x: visible.midX, y: visible.midY),
    selection: nil, visible: visible)
  let panel = makeTestPanel()
  let result = AIResultWindow(panel: panel)
  defer { result.hide() }
  let standardWidth = min(380, visible.width - 24)
  let expandedWidth = min(620, visible.width - 24)
  func sizeButton() throws -> SettingsAX {
    let tree = try #require(
      SettingsAX.application.windows.first { $0.id == "ai.result.window" })
    return try #require(tree.find("ai.result.expand"))
  }
  func settle() async throws {
    try await Task.sleep(for: .milliseconds(120))
  }
  func pressSizeButton() async throws {
    let button = try sizeButton()
    #expect(button.pressInEventLoop() == .success)
    try await settle()
  }
  let text = String(repeating: "Continue reading the report.\n", count: 30)
  result.show(.init(action: .rewrite, text: text, anchor: anchor, canReplace: false))
  try await settle()
  #expect(panel.frame.width == standardWidth)
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth)

  result.show(.init(action: .rewrite, text: "Second answer", anchor: anchor, canReplace: false))
  try await settle()
  #expect(panel.frame.width == standardWidth)
  #expect(try sizeButton().name == "Expand")

  result.showProgress(.translation, anchor: anchor)
  try await settle()
  #expect(panel.frame.width == standardWidth)
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth)
  result.showFailure(
    "Check the numbers and try again.", action: .translation, anchor: anchor, retry: {}, edit: {})
  try await settle()
  #expect(panel.frame.width == expandedWidth)
  #expect(try sizeButton().name == "Collapse")

  result.show(.init(action: .rewrite, text: text, anchor: anchor, canReplace: false))
  try await settle()
  #expect(panel.frame.width == standardWidth)
  #expect(try sizeButton().name == "Expand")
}

@Test @MainActor func resultPanelReturnsToTheSamePlaceAfterReviewingARewrite() async throws {
  launchTestApp()
  let panel = makeTestPanel()
  let result = AIResultWindow(panel: panel)
  defer { result.hide() }
  let anchor = try topCenterTestAnchor()
  let text = (1...60).map { "Line \($0): Please check the report." }.joined(separator: "\n")
  var translation = CommandSession.AIResult(
    action: .translation, text: text, anchor: anchor, canReplace: true,
    translationTarget: .english)
  func scroll() -> NSScrollView? {
    (viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)?.enclosingScrollView
  }
  result.show(translation)
  try await waitForQuickInput { scroll()?.hasVerticalScroller == true }
  let first = try #require(scroll())
  first.contentView.scroll(to: NSPoint(x: 0, y: 300))
  first.reflectScrolledClipView(first.contentView)
  let reading = first.contentView.bounds.minY
  try #require(reading > 0)

  result.showProgress(.rewrite, anchor: anchor)
  try await waitForQuickInput { scroll() == nil }
  result.show(
    .init(
      action: .rewrite, text: "Please review the report.", anchor: anchor,
      canReplace: false, rewriteOfTranslation: true))
  try await waitForQuickInput { scroll() != nil }
  result.onBackToTranslation = {
    translation.canReplace = false
    result.show(translation)
  }
  defer { result.onBackToTranslation = {} }
  let tree = try #require(SettingsAX.application.windows.first { $0.id == "ai.result.window" })
  #expect(try #require(tree.find("ai.result.back")).pressInEventLoop() == .success)
  try await waitForQuickInput { scroll()?.hasVerticalScroller == true }
  try await Task.sleep(for: .milliseconds(75))
  #expect(abs((try #require(scroll())).contentView.bounds.minY - reading) < 1)
  #expect(tree.find("ai.result.replace") == nil && tree.find("ai.result.copy") != nil)
}

@MainActor func topVisibleLogicalLine(in textView: NSTextView) -> String? {
  guard let scroll = textView.enclosingScrollView, let manager = textView.layoutManager,
    let container = textView.textContainer, !textView.string.isEmpty
  else { return nil }
  manager.ensureLayout(for: container)
  let origin = scroll.contentView.bounds.origin
  let point = NSPoint(x: 0, y: max(0, origin.y - textView.textContainerOrigin.y))
  let glyph = manager.glyphIndex(for: point, in: container)
  guard glyph < manager.numberOfGlyphs else { return nil }
  let character = manager.characterIndexForGlyph(at: glyph)
  let nsText = textView.string as NSString
  var start = 0
  for line in nsText.components(separatedBy: "\n") {
    let end = start + (line as NSString).length
    if character <= end { return line }
    start = end + 1
  }
  return nil
}

@MainActor func scrollTextViewToLogicalLine(_ line: Int, in textView: NSTextView) {
  guard let scroll = textView.enclosingScrollView, let manager = textView.layoutManager,
    let container = textView.textContainer
  else { return }
  let nsText = textView.string as NSString
  let range = nsText.range(of: "Line \(line):")
  guard range.location != NSNotFound else { return }
  manager.ensureLayout(forCharacterRange: range)
  let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
  let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
  let clip = scroll.contentView
  let next = NSPoint(x: 0, y: rect.minY + textView.textContainerOrigin.y)
  clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: next, size: clip.bounds.size)).origin)
  scroll.reflectScrolledClipView(clip)
}

@MainActor func dragPanelCorner(_ panel: NSPanel, dx: CGFloat, dy: CGFloat) throws {
  let start = panel.convertPoint(toScreen: NSPoint(x: panel.frame.width - 2, y: 2))
  let end = start.applying(CGAffineTransform(translationX: dx, y: dy))
  for (type, position) in [
    (NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end),
    (.leftMouseUp, end),
  ] {
    let event = try #require(
      NSEvent.mouseEvent(
        with: type, location: panel.convertPoint(fromScreen: position), modifierFlags: [],
        timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
        clickCount: 1, pressure: 1))
    panel.sendEvent(event)
  }
}

@Test @MainActor func quickActionsKeepsExpandedSizeThroughFailureWithinTheCommand() async throws {
  launchTestApp()
  let visible = try #require(NSScreen.main?.visibleFrame)
  let anchor = AIResultAnchor(
    position: .topCenter, mouse: .zero, selection: nil, visible: visible)
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in
    try? await Task.sleep(for: .milliseconds(220))
    return .failure(.modelUnavailable)
  }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  let standardWidth = min(388, visible.width - 32)
  let expandedWidth = min(620, visible.width - 32)
  func sizeButton() throws -> SettingsAX {
    let tree = try #require(SettingsAX.application.windows.first { $0.id == "ai.quick.window" })
    return try #require(tree.find("ai.quick.expand"))
  }
  func settle() async throws {
    try await Task.sleep(for: .milliseconds(120))
  }
  func pressSizeButton() async throws {
    let button = try sizeButton()
    #expect(button.pressInEventLoop() == .success)
    try await settle()
  }
  quick.show(preferred: .translation, selection: nil, anchor: anchor)
  model.edit("Send the report")
  quick.handle(.confirm)
  try await waitForQuickInput { model.phase == .generating }
  try await Task.sleep(for: .milliseconds(60))
  #expect(panel.frame.width == standardWidth)
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth)
  try await waitForQuickInput { model.phase == .failed }
  try await settle()
  #expect(panel.frame.width == expandedWidth)
  #expect(try sizeButton().name == "Collapse")
  quick.handle(.confirm)
  try await waitForQuickInput { model.phase == .generating }
  try await Task.sleep(for: .milliseconds(60))
  #expect(panel.frame.width == standardWidth)
  #expect(try sizeButton().name == "Expand")
}

@Test @MainActor func quickActionsOpensAtStandardSizeAndUsesHeaderExpandButton() async throws {
  launchTestApp()
  let visible = try #require(NSScreen.main?.visibleFrame)
  let anchor = AIResultAnchor(
    position: .topCenter, mouse: .zero, selection: nil, visible: visible)
  let restore = preserveDefaults(["quickActionsPanelSize"])
  defer { restore() }
  UserDefaults.standard.set(["width": 520.0, "height": 420.0], forKey: "quickActionsPanelSize")
  let panel = makeTestPanel()
  let answer =
    (1...80)
    .map { "Line \($0): " + String(repeating: "reading the wrapped report carefully ", count: 3) }
    .joined(separator: "\n")
  let model = QuickInputModel { _, _, _ in
    try? await Task.sleep(for: .milliseconds(220))
    return .success((answer, nil))
  }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  let standardWidth = min(388, visible.width - 32)
  let expandedWidth = min(620, visible.width - 32)
  func quickWindow() throws -> SettingsAX {
    try #require(SettingsAX.application.windows.first { $0.id == "ai.quick.window" })
  }
  func sizeButton() throws -> SettingsAX {
    try #require(try quickWindow().find("ai.quick.expand"))
  }
  func settle() async throws {
    try await Task.sleep(for: .milliseconds(120))
  }
  func pressSizeButton() async throws {
    let button = try sizeButton()
    #expect(button.pressInEventLoop() == .success)
    try await settle()
  }
  quick.show(
    preferred: .translation, selection: .init(text: "Send report", writable: nil), anchor: anchor)
  try await settle()
  let compact = panel.frame
  try dragPanelCorner(panel, dx: 88, dy: -65)
  #expect(panel.frame == compact)
  #expect(try quickWindow().find("ai.quick.expand") == nil)
  quick.show(preferred: .translation, selection: nil, anchor: anchor)
  try await settle()
  let editorFrame = panel.frame
  #expect(editorFrame.width == standardWidth)
  #expect(try sizeButton().name == "Expand")
  let editor = try #require(panel.firstResponder as? NSTextView)
  editor.insertText("Send the report", replacementRange: editor.selectedRange())
  let range = NSRange(location: 5, length: 3)
  editor.setSelectedRange(range)
  try dragPanelCorner(panel, dx: 88, dy: -65)
  #expect(panel.frame == editorFrame)
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth && panel.frame.height > editorFrame.height)
  #expect(try sizeButton().name == "Collapse")
  if let dir = renderDirectory {
    try capturePanel(panel, at: dir.path, name: "quick-editor-expanded")
  }
  try await pressSizeButton()
  #expect(panel.frame == editorFrame)
  #expect(try sizeButton().name == "Expand")
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth)
  quick.handle(.confirm)
  try await waitForQuickInput { model.phase == .generating }
  try await Task.sleep(for: .milliseconds(60))
  #expect(panel.frame.width == standardWidth)
  #expect(try sizeButton().name == "Expand")
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth)
  #expect(try sizeButton().name == "Collapse")
  try await waitForQuickInput { model.phase == .ready }
  try await settle()
  let expandedReady = panel.frame
  #expect(expandedReady.width == expandedWidth)
  #expect(
    expandedReady.minX >= visible.minX && expandedReady.maxX <= visible.maxX
      && expandedReady.minY >= visible.minY && expandedReady.maxY <= visible.maxY)
  #expect(try sizeButton().name == "Collapse")
  if let dir = renderDirectory {
    try capturePanel(panel, at: dir.path, name: "quick-expanded")
  }
  func quickTextView() throws -> NSTextView {
    try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  }
  try await waitForQuickInput {
    (viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)?
      .enclosingScrollView?.hasVerticalScroller == true
  }
  scrollTextViewToLogicalLine(40, in: try quickTextView())
  panel.contentView?.layoutSubtreeIfNeeded()
  let topBefore = try #require(topVisibleLogicalLine(in: try quickTextView()))
  #expect(topBefore.hasPrefix("Line 40:"))
  try await pressSizeButton()
  #expect(panel.frame.width == standardWidth)
  #expect(topVisibleLogicalLine(in: try quickTextView()) == topBefore)
  let ready = panel.frame
  if let dir = renderDirectory {
    try capturePanel(panel, at: dir.path, name: "quick-standard")
  }
  try await pressSizeButton()
  #expect(panel.frame.width == expandedWidth && panel.frame.height > ready.height)
  #expect(topVisibleLogicalLine(in: try quickTextView()) == topBefore)
  try await pressSizeButton()
  #expect(panel.frame == ready)
  #expect(try sizeButton().name == "Expand")
  let ax = try quickWindow()
  #expect(try #require(ax.find("ai.quick.edit")).pressInEventLoop() == .success)
  try await settle()
  #expect(panel.frame.width == standardWidth)
  #expect((panel.firstResponder as? NSTextView)?.selectedRange() == range)
  quick.hide()
  quick.show(preferred: .translation, selection: nil, anchor: anchor)
  try await settle()
  #expect(panel.frame.width == standardWidth)
  #expect(try sizeButton().name == "Expand")
}
