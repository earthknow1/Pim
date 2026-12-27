import AppKit
import ApplicationServices
import Testing

@testable import TypingAssistant

@MainActor private func axWindow(_ window: NSWindow) -> SettingsAX? {
  SettingsAX.application.windows.first { $0.id == window.accessibilityIdentifier() }
}

@MainActor func viewWithID(_ id: String, in node: NSView?) -> NSView? {
  guard let node else { return nil }
  if node.accessibilityIdentifier() == id { return node }
  return node.subviews.lazy.compactMap { viewWithID(id, in: $0) }.first
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_AI_RENDER_DIRECTORY"] != nil))
@MainActor func nativeResultKeepsItsPanelAndReadableControlsAcrossAppearances() throws {
  let env = ProcessInfo.processInfo.environment
  let directory = URL(fileURLWithPath: try #require(env["TA_AI_RENDER_DIRECTORY"]))
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let reduced = env["TA_AI_RENDER_REDUCED"] == "1"
  let defaults = UserDefaults.standard
  let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
  defaults.setVolatileDomain(
    arguments.merging(["reduceMotion": reduced, "reduceTransparency": reduced]) { _, new in new },
    forName: UserDefaults.argumentDomain)
  defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
  #expect(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion == reduced)
  #expect(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency == reduced)

  let restore = preserveDefaults(["appLanguage", Preferences.showModelNameKey])
  defer { restore() }
  // Confirm floating AI labels remain English-only even when App language is Thai.
  Preferences.setLanguage(.thai)
  defaults.set(true, forKey: Preferences.showModelNameKey)

  let app = launchTestApp()
  let oldAppearance = app.appearance
  defer { app.appearance = oldAppearance }

  let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
  let primaryTop = NSScreen.screens.first?.frame.maxY ?? screenFrame.maxY

  // Create a realistic simulated document backdrop so Liquid Glass composites over real text.
  let backdropRect = NSRect(
    x: screenFrame.minX + 40,
    y: screenFrame.minY + 40,
    width: min(920, screenFrame.width - 80),
    height: min(620, screenFrame.height - 80))
  let backdrop = NSWindow(
    contentRect: backdropRect, styleMask: [.titled], backing: .buffered, defer: false)
  backdrop.title = "Preview Backdrop"
  backdrop.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
  backdrop.isReleasedWhenClosed = false
  let backdropText = NSTextField(wrappingLabelWithString: "")
  backdropText.font = .systemFont(ofSize: 16)
  backdropText.frame = NSRect(x: 430, y: 260, width: 440, height: 130)
  backdrop.contentView?.addSubview(backdropText)
  backdrop.orderFrontRegardless()
  defer { backdrop.close() }

  let selectionAppKit = NSRect(
    x: backdropRect.minX + 430, y: backdropRect.minY + 340, width: 420, height: 48)
  let selectionHighlight = NSView(
    frame: NSRect(x: 430, y: 340, width: 420, height: 48))
  selectionHighlight.wantsLayer = true
  selectionHighlight.layer?.cornerRadius = 4
  selectionHighlight.layer?.backgroundColor =
    NSColor.selectedTextBackgroundColor.withAlphaComponent(0.45).cgColor
  backdrop.contentView?.addSubview(selectionHighlight, positioned: .below, relativeTo: backdropText)

  let axSelection = CGRect(
    x: selectionAppKit.minX,
    y: primaryTop - selectionAppKit.maxY,
    width: selectionAppKit.width,
    height: selectionAppKit.height)
  let anchor = try #require(
    AIResultAnchor.capture(position: .selection, mouse: .zero, selection: axSelection))

  let result = AIResultWindow()
  let selectionButton = SelectionButton()
  defer {
    result.hide()
    selectionButton.hide()
  }

  func captureComposite(_ rect: NSRect, filename: String) throws {
    let cgRect = CGRect(
      x: rect.minX,
      y: primaryTop - rect.maxY,
      width: rect.width,
      height: rect.height)
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = [
      "-x", "-o",
      "-R", "\(Int(cgRect.minX)),\(Int(cgRect.minY)),\(Int(cgRect.width)),\(Int(cgRect.height))",
      directory.appendingPathComponent(filename).path,
    ]
    try capture.run()
    capture.waitUntilExit()
    try #require(capture.terminationStatus == 0)
  }

  func waitAndPump(_ seconds: TimeInterval = 0.25) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
  }

  let longAnswer =
    "การแปลข้อความที่ยาวพอสมควรเพื่อทดสอบการตัดบรรทัดและการเลื่อนข้อความในหน้าต่างผลลัพธ์ AI แบบ Liquid Glass ให้คล้ายกับ Writing Tools ของ macOS โดยต้องรักษาความโปร่งแสงที่อ่านชัดทั้งบนพื้นสว่างและพื้นมืด พร้อมแสดงแถวปุ่ม Replace และ Copy ที่ด้านล่างอย่างสมดุล "
    + "เมื่อข้อความยาวเกินความสูงสูงสุด หน้าต่างต้องสามารถเลื่อนอ่านได้โดยไม่ล้นขอบจอ และรักษาปลายลูกศรชี้ไปยังข้อความที่เลือกไว้ได้อย่างแม่นยำ."

  for name in [NSAppearance.Name.aqua, .darkAqua] {
    let theme = name == .aqua ? "light" : "dark"
    let suffix = reduced ? "-reduced" : ""
    app.appearance = NSAppearance(named: name)
    backdrop.appearance = NSAppearance(named: name)
    backdrop.backgroundColor =
      name == .aqua ? .white : NSColor(white: 0.11, alpha: 1)
    backdropText.textColor = .labelColor
    backdropText.stringValue =
      "I caved. Multi-window is now supported in T3 Code. Pop any thread out to keep track of it as you please."
    backdrop.displayIfNeeded()

    // 1. Selection badge & Command Popover
    selectionButton.show(anchor)
    waitAndPump(0.22)
    let buttonWin = try #require(
      app.windows.first { $0.accessibilityIdentifier() == "ai.selection.window" })
    let badgeAX = try #require(axWindow(buttonWin))
    #expect(badgeAX.find("ai.selection.button") != nil)
    try captureComposite(
      buttonWin.frame.union(selectionAppKit).insetBy(dx: -16, dy: -16),
      filename: "selection-button-\(theme)\(suffix).png")

    try #require(badgeAX.find("ai.selection.button")?.press() == .success)
    waitAndPump(0.22)
    let cmdWin = try #require(
      app.windows.first { $0.accessibilityIdentifier() == "ai.commands.window" })
    let cmdAX = try #require(axWindow(cmdWin))
    #expect(cmdAX.find("ai.commands.translation")?.name == "Translate")
    #expect(cmdAX.find("ai.commands.rewrite")?.name == "Rewrite")
    try captureComposite(
      cmdWin.frame.union(selectionAppKit).insetBy(dx: -16, dy: -16),
      filename: "command-popover-\(theme)\(suffix).png")
    selectionButton.hide()

    // 2. Loading -> Short Answer -> Long Answer -> Copy Only in the SAME panel
    result.showProgress(.rewrite, anchor: anchor)
    waitAndPump(0.22)
    let panel = try #require(
      app.windows.first { $0.accessibilityIdentifier() == "ai.result.window" })
    let number = panel.windowNumber
    #expect(try #require(axWindow(panel)).find("ai.result.processing")?.name == "Rewriting…")
    try captureComposite(
      panel.frame.union(selectionAppKit).insetBy(dx: -12, dy: -12),
      filename: "result-loading-\(theme)\(suffix).png")

    let short = CommandSession.AIResult(
      action: .rewrite,
      text:
        "I gave in. Multi-window support is now available in T3 Code. You can pop out any thread to track it as you wish.",
      anchor: anchor, canReplace: true, modelName: LocalModel.chinda4.title)
    result.show(short)
    waitAndPump(0.28)
    #expect(panel.isVisible && panel.windowNumber == number)
    let panelAX = try #require(axWindow(panel))
    #expect(panelAX.find("ai.result.processing") == nil)
    #expect(panelAX.find("ai.result.modelName")?.name == LocalModel.chinda4.title)
    defaults.set(false, forKey: Preferences.showModelNameKey)
    waitAndPump(0.15)
    #expect(try #require(axWindow(panel)).find("ai.result.modelName") == nil)
    defaults.set(true, forKey: Preferences.showModelNameKey)
    waitAndPump(0.15)
    let answer = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
    #expect(answer.string == short.text)
    #expect(panelAX.find("ai.result.replace")?.name == "Replace")
    #expect(panelAX.find("ai.result.copy")?.name == "Copy")
    try captureComposite(
      panel.frame.union(selectionAppKit).insetBy(dx: -12, dy: -12),
      filename: "result-short-\(theme)\(suffix).png")

    // Revoke Replace live
    var revoked = short
    revoked.canReplace = false
    result.show(revoked)
    waitAndPump(0.12)
    let revokedAX = try #require(axWindow(panel))
    #expect(revokedAX.find("ai.result.replace") == nil)
    #expect(revokedAX.find("ai.result.copy")?.name == "Copy")
    try captureComposite(
      panel.frame.union(selectionAppKit).insetBy(dx: -12, dy: -12),
      filename: "result-copy-only-\(theme)\(suffix).png")

    // Long scrollable answer
    result.show(
      .init(
        action: .translation, text: longAnswer, anchor: anchor, canReplace: true,
        modelName: "Apple Foundation Models"))
    waitAndPump(0.28)
    #expect(panel.windowNumber == number)
    let longView = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
    #expect(longView.string == longAnswer)
    try captureComposite(
      panel.frame.union(selectionAppKit).insetBy(dx: -12, dy: -12),
      filename: "result-long-\(theme)\(suffix).png")
    result.hide()

    // 3. Liquid Glass Notice Pill
    let noticeText = "✓ Replaced · ⌃⌥⌘6 undo"
    let pill = NoticeGeometry.view(for: noticeText)
    let noticePanel = NSPanel(
      contentRect: NSRect(
        x: selectionAppKit.minX, y: selectionAppKit.minY - pill.frame.height - 10,
        width: pill.frame.width, height: pill.frame.height),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    noticePanel.level = .floating
    noticePanel.isOpaque = false
    noticePanel.hasShadow = true
    noticePanel.backgroundColor = .clear
    noticePanel.contentView = pill
    noticePanel.orderFrontRegardless()
    waitAndPump(0.15)
    try captureComposite(
      noticePanel.frame.insetBy(dx: -24, dy: -20),
      filename: "notice-\(theme)\(suffix).png")
    noticePanel.orderOut(nil)
  }
}

// Live WindowServer and AX test. Run by itself like the other native panel checks.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_AI_RESULT_SMOKE"] == "1"))
@MainActor func nativeLongResultScrollsAndClosesWithoutActivatingSource() throws {
  let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
  let app = launchTestApp()
  func settle(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
  }
  let anchor = try topCenterTestAnchor()
  let result = AIResultWindow()
  defer { result.hide() }

  var targetID: UUID?
  var dismissed = 0
  var copies = 0
  var replacements = 0
  result.onScrollTargetChange = { targetID = $0?.id }
  result.onDismiss = {
    dismissed += 1
    result.hide()
  }
  result.onCopy = { copies += 1 }
  result.onReplace = { _ in replacements += 1 }

  for action in [ShortcutAction.translation, .rewrite] {
    let expectedDismissals = dismissed

    result.showProgress(action, anchor: anchor)
    settle(0.26)
    let panel = try #require(
      app.windows.first { $0.isVisible && $0.accessibilityIdentifier() == "ai.result.window" })
    let closeWhileLoading = try #require(axWindow(panel)?.find("ai.result.close"))
    #expect(closeWhileLoading.name == "Close")
    #expect(targetID != nil)  // Loading cards still shield the source app.
    #expect(closeWhileLoading.press() == .success)
    settle(0.05)
    #expect(dismissed == expectedDismissals + 1 && !panel.isVisible && targetID == nil)

    result.showProgress(action, anchor: anchor)
    settle(0.26)
    // Simulate the native move notification and frame change before generation finishes.
    let moved = NSPoint(x: panel.frame.minX + 70, y: panel.frame.maxY - 90)
    result.windowWillMove(Notification(name: NSWindow.willMoveNotification, object: panel))
    panel.setFrameTopLeftPoint(moved)
    let short = CommandSession.AIResult(
      action: action, text: "Short result", anchor: anchor, canReplace: true)
    result.show(short)
    settle(0.26)
    #expect(targetID == short.id)
    #expect(abs(panel.frame.minX - moved.x) < 1)
    #expect(abs(panel.frame.maxY - moved.y) < 1)
    let shortText = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
    #expect(shortText.enclosingScrollView?.hasVerticalScroller == false)

    var answer = CommandSession.AIResult(
      action: action,
      text: (1...80).map { "Line \($0): ข้อความตัวอย่างสำหรับทดสอบการเลื่อนที่ยาวพอ" }.joined(
        separator: "\n"),
      anchor: anchor, canReplace: true)
    result.show(answer)
    settle(0.26)
    #expect(targetID == answer.id)
    let text = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
    let nativeScroll = try #require(text.enclosingScrollView)
    #expect(nativeScroll.hasVerticalScroller)
    #expect(text.frame.height > nativeScroll.contentView.bounds.height)
    let wheel = try #require(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -12, wheel2: 0, wheel3: 0
      ))
    let initialOffset = nativeScroll.contentView.bounds.minY
    wheel.location = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
    result.scroll(wheel, id: UUID())
    #expect(nativeScroll.contentView.bounds.minY == initialOffset)
    result.scroll(wheel, id: answer.id)
    settle(0.5)
    let scrolledOffset = nativeScroll.contentView.bounds.minY
    #expect(scrolledOffset > initialOffset)
    answer.canReplace = false
    result.show(answer)
    settle(0.12)
    #expect(nativeScroll.contentView.bounds.minY >= scrolledOffset)
    let readyAX = try #require(axWindow(panel))
    #expect(readyAX.find("ai.result.copy")?.name == "Copy")
    #expect(readyAX.find("ai.result.replace") == nil)
    let close = try #require(readyAX.find("ai.result.close"))
    #expect(close.press() == .success)
    settle(0.05)
    #expect(dismissed == expectedDismissals + 2 && !panel.isVisible && targetID == nil)
    #expect(copies == 0 && replacements == 0)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost)
  }
}

@Test @MainActor func resultPreviewComparesInPlaceAndStillRevokesReplace() throws {
  let restore = preserveDefaults(["comparison.translation", "comparison.rewrite"])
  defer { restore() }
  let defaults = UserDefaults.standard
  defaults.set("onDemand", forKey: "comparison.translation")
  defaults.set("always", forKey: "comparison.rewrite")
  let app = launchTestApp()
  let result = AIResultWindow()
  defer { result.hide() }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let selection = NSRect(
    x: screen.minX + 12, y: screen.minY + 58,
    width: screen.width - 24, height: 24)
  let anchor = AIResultAnchor(
    position: .selection, mouse: NSPoint(x: screen.midX, y: screen.midY),
    selection: selection, visible: screen)
  var answer = CommandSession.AIResult(
    action: .translation, text: "Please follow up on PO-742.",
    anchor: anchor, canReplace: true, modelName: "On device", original: "ตามงาน PO-742 ด้วยครับ")
  result.show(answer)
  let panel = try #require(
    app.windows.first {
      $0.accessibilityIdentifier() == "ai.result.window" && $0.isVisible
    })
  func settle() { RunLoop.main.run(until: .now.addingTimeInterval(0.25)) }
  func capture(_ name: String) throws {
    if let dir = renderDirectory {
      let capture = Process()
      capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      capture.arguments = [
        "-x", "-o", "-l", String(panel.windowNumber),
        dir.appendingPathComponent(name + ".png").path,
      ]
      try capture.run()
      capture.waitUntilExit()
      #expect(capture.terminationStatus == 0)
    }
  }
  settle()
  let originalMinY = panel.frame.minY
  let toggle = try #require(axWindow(panel)?.find("ai.result.compare"))
  #expect(toggle.name == "Show Original")
  #expect(toggle.pressInEventLoop() == .success)
  settle()
  #expect(abs(panel.frame.minY - originalMinY) < 1)
  #expect(panel.frame.minY > selection.maxY)
  let visible = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  #expect(visible.string.contains("ตามงาน PO-742 ด้วยครับ") && visible.string.contains(answer.text))
  answer.canReplace = false
  result.show(answer)
  settle()
  #expect(axWindow(panel)?.find("ai.result.replace") == nil)
  #expect(axWindow(panel)?.find("ai.result.compare")?.name == "Hide Original")
  try capture("compare-translation")
  result.show(
    .init(
      action: .rewrite, text: "Please send the report today.", anchor: anchor,
      canReplace: true, modelName: LocalModel.chinda4.title,
      original: "Please send the file today."))
  settle()
  #expect(axWindow(panel)?.find("ai.result.compare")?.name == "Hide Changes")
  let text = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  #expect(text.string.contains("file") && text.string.contains("report"))
  try capture("compare-rewrite")
  defaults.set("off", forKey: "comparison.rewrite")
  result.show(
    .init(action: .rewrite, text: "New", anchor: anchor, canReplace: false, original: "Old"))
  settle()
  #expect(axWindow(panel)?.find("ai.result.compare") == nil)
}

@Test(arguments: [ComparisonMode.always, .onDemand])
@MainActor func selectionRewriteRevealsAnInsertionOnceAndKeepsTheReadingPosition(
  mode: ComparisonMode
)
  async throws
{
  let restore = preserveDefaults(["comparison.rewrite"])
  defer { restore() }
  Preferences.setComparison(mode, for: .rewrite)
  launchTestApp()
  let panel = makeTestPanel()
  let window = AIResultWindow(panel: panel)
  defer { window.hide() }
  let anchor = try topCenterTestAnchor()
  let source = String(repeating: "สรุปผล\n", count: 28) + "Send the report"
  let answer = source + " by Friday"
  var item = CommandSession.AIResult(
    action: .rewrite, text: answer, anchor: anchor, canReplace: true, original: source)
  window.show(item)
  try await waitForQuickInput { axWindow(panel)?.find("ai.result.compare") != nil }
  let view = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  let storage = try #require(view.textStorage)
  let index = (answer as NSString).range(of: "Friday").location
  if mode == .onDemand {
    #expect(storage.attribute(.underlineStyle, at: index, effectiveRange: nil) == nil)
    try #require(axWindow(panel)?.find("ai.result.compare")).click(in: panel)
  }
  try await waitForQuickInput { axWindow(panel)?.find("ai.result.compare")?.name == "Hide Changes" }
  let clip = try #require(view.enclosingScrollView?.contentView)
  // The reveal can finish while SwiftUI still has the text at a temporary half-point origin.
  // Scrolling there is rounded to whole points on a 1x display and never settles back to zero.
  try await waitForQuickInput {
    clip.bounds.minY > 0
      && panel.contentView?.bounds.contains(clip.convert(clip.bounds, to: nil)) == true
  }
  #expect(view.string == answer)
  #expect(storage.attribute(.underlineStyle, at: index, effectiveRange: nil) != nil)
  #expect(clip.documentRect.maxY - clip.bounds.maxY < 3)
  // Establish the reader's position without an animated AppKit scroll racing the update.
  clip.scroll(to: .zero)
  view.enclosingScrollView?.reflectScrolledClipView(clip)
  try #require(clip.bounds.minY == 0)
  item.canReplace = false
  window.show(item)
  try await waitForQuickInput { axWindow(panel)?.find("ai.result.replace") == nil }
  #expect(clip.bounds.minY == 0)
  try #require(axWindow(panel)?.find("ai.result.compare")).click(in: panel)
  try await waitForQuickInput { axWindow(panel)?.find("ai.result.compare")?.name == "Show Changes" }
  #expect(view.string == answer)
  #expect(storage.attribute(.underlineStyle, at: index, effectiveRange: nil) == nil)
}

@Test @MainActor func streamingTextKeepsOneViewportAndNeverPublishesActionsEarly() async throws {
  let app = launchTestApp()
  let anchor = try topCenterTestAnchor()
  let result = AIResultWindow()
  defer { result.hide() }
  let progress = AIRequestProgress()
  var target: UUID?
  result.onScrollTargetChange = { target = $0?.id }
  result.showProgress(.translation, anchor: anchor, progress: progress)
  try await waitForQuickInput { target != nil }
  let panel = try #require(
    app.windows.first { $0.isVisible && $0.accessibilityIdentifier() == "ai.result.window" })
  let number = panel.windowNumber
  let paragraph = "พรุ่งนี้ทีมจะส่งร่างฉบับแรกให้ตรวจ กรุณารอยืนยันก่อนส่งให้ลูกค้า"
  progress.publish(paragraph, completed: 100, total: 1000)
  try await waitForQuickInput { viewWithID("ai.preview.text", in: panel.contentView) != nil }
  let view = try #require(viewWithID("ai.preview.text", in: panel.contentView) as? NSTextView)
  let clip = try #require(view.enclosingScrollView?.contentView)
  #expect(!view.isSelectable && !view.isEditable && view.string == paragraph)
  #expect(target == progress.id && panel.windowNumber == number)
  // The first passage expands the loading panel once. Later passages keep its frame.
  try await waitForQuickInput { panel.frame.height > 260 }
  try await Task.sleep(for: .milliseconds(180))
  let frame = panel.frame
  let longer = Array(repeating: paragraph, count: 12).joined(separator: "\n\n")
  progress.publish(longer, completed: 400, total: 1000)
  try await waitForQuickInput { view.string == longer }
  try await Task.sleep(for: .milliseconds(120))
  #expect(clip.bounds.minY > 0)
  #expect(abs(clip.bounds.maxY - clip.documentRect.maxY) < 3)
  let wheel = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 10, wheel2: 0, wheel3: 0))
  result.scroll(wheel, id: progress.id)
  try await Task.sleep(for: .milliseconds(50))
  let readingAt = clip.bounds.minY
  #expect(clip.bounds.maxY < clip.documentRect.maxY - 12)
  let more = longer + "\n\n" + paragraph
  progress.publish(more, completed: 600, total: 1000)
  try await waitForQuickInput { view.string == more }
  #expect(abs(clip.bounds.minY - readingAt) < 1)
  #expect(panel.frame == frame)
  let ax = try #require(axWindow(panel))
  #expect(ax.find("ai.preview.progress")?.name == "Translating… 60%")
  #expect(ax.find("ai.result.copy") == nil && ax.find("ai.result.replace") == nil)
  view.scrollToEndOfDocument(nil)
  progress.publish(more + "\n\n" + paragraph, completed: 800, total: 1000)
  try await waitForQuickInput { view.string == progress.preview }
  #expect(abs(clip.bounds.maxY - clip.documentRect.maxY) < 3)
  if let path = ProcessInfo.processInfo.environment["TA_STREAM_RENDER_DIR"] {
    try capturePanel(panel, at: path, name: "selection")
  }
  let final = CommandSession.AIResult(
    action: .translation, text: more + "\n\nFinal", anchor: anchor, canReplace: true)
  result.show(final)
  try await waitForQuickInput { viewWithID("ai.result.text", in: panel.contentView) != nil }
  #expect(panel.windowNumber == number && progress.preview.isEmpty)
  #expect(viewWithID("ai.preview.text", in: panel.contentView) == nil)
  let ready = try #require(axWindow(panel))
  #expect(ready.find("ai.result.copy") != nil && ready.find("ai.result.replace") != nil)
}

@Test @MainActor func streamingQuickInputClearsDraftPreviewOnEscape() async throws {
  launchTestApp()
  let anchor = try topCenterTestAnchor()
  let panel = makeTestPanel()
  let model = QuickInputModel { _, _, _ in
    let partial =
      "The meeting has moved to Friday.\n\nPlease wait for confirmation before sending the report."
    AIRequestProgress.current?.publish(partial, completed: 3, total: 5)
    do { try await Task.sleep(for: .seconds(10)) } catch { return .failure(.cancelled) }
    return .success(("Finished", nil))
  }
  let quick = QuickActionsWindow(model: model, panel: panel)
  defer { quick.hide() }
  quick.show(preferred: .rewrite, selection: nil, anchor: anchor)
  model.edit("An editable source.\n\nSecond paragraph.")
  quick.handle(.confirm)
  try await waitForQuickInput { viewWithID("ai.preview.text", in: panel.contentView) != nil }
  try await Task.sleep(for: .milliseconds(120))
  let ax = try #require(axWindow(panel))
  #expect(ax.find("ai.quick.copy") == nil && ax.find("ai.quick.edit") == nil)
  #expect(ax.find("ai.preview.progress")?.name == "Rewriting… 60%")
  #expect(model.answer == nil && model.phase == .generating)
  if let path = ProcessInfo.processInfo.environment["TA_STREAM_RENDER_DIR"] {
    try capturePanel(panel, at: path, name: "quick")
  }
  panel.cancelOperation(nil)
  #expect(!quick.isVisible && model.progress.preview.isEmpty && model.answer == nil)
}

@MainActor func capturePanel(_ panel: NSWindow, at path: String, name: String) throws {
  try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
    panel.appearance = NSAppearance(named: appearance)
    panel.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.38))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = [
      "-x", "-o", "-l", String(panel.windowNumber), "\(path)/\(name)-\(suffix).png",
    ]
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
  }
}

@Test @MainActor func failedSelectionKeepsItsWindowWithoutCopyOrReplace() async throws {
  let app = launchTestApp()
  let anchor = try topCenterTestAnchor()
  let result = AIResultWindow()
  defer { result.hide() }
  let progress = AIRequestProgress()
  result.showProgress(.translation, anchor: anchor, progress: progress)
  let panel = try #require(
    app.windows.first { $0.isVisible && $0.accessibilityIdentifier() == "ai.result.window" })
  let number = panel.windowNumber
  progress.publish("ตัวอย่าง", completed: 100, total: 1000)
  try await waitForQuickInput { viewWithID("ai.preview.text", in: panel.contentView) != nil }
  var edits = 0
  var retries = 0
  result.showFailure(
    "Check the numbers and try again.", action: .translation, anchor: anchor,
    retry: { retries += 1 }, edit: { edits += 1 })
  try await waitForQuickInput { axWindow(panel)?.find("ai.result.edit") != nil }
  let ax = try #require(axWindow(panel))
  #expect(panel.isVisible && panel.windowNumber == number && progress.preview.isEmpty)
  #expect(ax.find("ai.result.more") == nil)
  #expect(ax.find("ai.result.error") != nil && ax.find("ai.preview.text") == nil)
  #expect(ax.find("ai.result.copy") == nil && ax.find("ai.result.replace") == nil)
  #expect(try #require(ax.find("ai.result.edit")).pressInEventLoop() == .success)
  #expect(try #require(ax.find("ai.result.retry")).pressInEventLoop() == .success)
  #expect(edits == 1 && retries == 1)
}

@MainActor func resultMoreMenu(in panel: NSWindow, _ id: String = "ai.result.more") throws -> NSMenu
{
  let button = try #require(viewWithID(id, in: panel.contentView) as? NSPopUpButton)
  return try #require(button.menu)
}

@MainActor func chooseResultItem(_ title: String, in menu: NSMenu) throws {
  let index = try #require(menu.items.firstIndex { $0.title == title })
  menu.performActionForItem(at: index)
}
