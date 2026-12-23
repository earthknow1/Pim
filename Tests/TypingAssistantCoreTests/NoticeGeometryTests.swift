import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test @MainActor func voiceStatusStaysVisibleWithoutMenuBarSpace() throws {
  _ = NSApplication.shared
  let restore = preserveDefaults(["appLanguage", Preferences.voiceModelNameKey])
  defer { restore() }
  let panel = VoiceStatusPanel()
  defer { panel.orderOut(nil) }
  UserDefaults.standard.removeObject(forKey: Preferences.voiceModelNameKey)
  let listening = VoiceStatus(engine: .apple, phase: .listening)
  panel.update(listening, sourceWindow: nil)
  #expect(!panel.isVisible)
  #expect(!MenuBarIcon.voice(listening).tooltip.contains("Apple Speech"))
  UserDefaults.standard.set(true, forKey: Preferences.voiceModelNameKey)
  #expect(MenuBarIcon.voice(listening).tooltip.contains("Apple Speech"))
  let original = NSApp.keyWindow
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    for engine in VoiceEngine.allCases {
      let name = engine == .apple ? "Apple Speech" : "Lomasub"
      for (phase, th, en) in [
        (VoiceStatus.Phase.preparing, "กำลังเตรียม", "Preparing"),
        (.listening, "กำลังฟัง", "Listening"), (.finishing, "กำลังถอดเสียง", "Transcribing"),
      ] {
        panel.update(VoiceStatus(engine: engine, phase: phase), sourceWindow: nil)
        let label = try #require(panel.accessibilityLabel())
        #expect(label.contains("Pim") && label.contains(name))
        #expect(label.contains(language == .thai ? th : en))
        #expect(panel.isVisible && !panel.isKeyWindow && panel.ignoresMouseEvents)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(NSApp.keyWindow === original)
        #expect(NSScreen.screens.contains { $0.visibleFrame.contains(panel.frame) })
      }
      panel.update(nil, sourceWindow: nil)
      #expect(!panel.isVisible)
    }
  }
}

@MainActor @Test func noticeSizeHugsShortMessagesAndWrapsLongOnesWithoutCuttingThem() throws {
  let inset = NoticeGeometry.inset
  let text = "คืนข้อความต้นฉบับแล้ว"
  let line = (text as NSString).size(withAttributes: [.font: NoticeGeometry.font])
  // One line hugs the text: the label cell's 2 pt on each side plus the inset.
  let short = NoticeGeometry.size(for: text)
  #expect(short.width == ceil(line.width + 4) + inset.width * 2)
  #expect(short.height == ceil(line.height) + inset.height * 2)
  // A copy edit can make an actual notice fit one line. Keep a guaranteed wrap
  // fixture as well as checking the real messages below.
  let wrapped = Array(repeating: S.unconvertibleSelection.th, count: 2).joined(separator: " ")
  let long = NoticeGeometry.size(for: wrapped)
  #expect(long.width <= NoticeGeometry.maxWidth)
  #expect(long.height > short.height)
  let messages =
    [wrapped]
    + [
      S.nothingToConvert, S.unconvertibleSelection, S.unverified, S.preparingLanguages,
      S.quickActionsDraftOpen,
    ].flatMap {
      [$0.th, $0.en]
    }
  for message in messages {
    let pill = NoticeGeometry.view(for: message)
    #expect(pill.frame.size == NoticeGeometry.size(for: message))
    let label = try #require(findNoticeLabel(in: pill))
    #expect(label.maximumNumberOfLines == 0 && label.lineBreakMode == .byWordWrapping)
    // The label is tall enough for every line it wraps to, so nothing is clipped.
    let needed = try #require(
      label.cell?.cellSize(
        forBounds: NSRect(
          x: 0, y: 0, width: label.bounds.width, height: CGFloat.greatestFiniteMagnitude)))
    #expect(needed.height <= label.bounds.height, "\(message)")
  }
  if let directory = ProcessInfo.processInfo.environment["TA_SETTINGS_RENDER_DIR"] {
    // Offscreen rendering checks wrapping, padding and appearance using the opaque fallback.
    let samples = [
      ("short-th", S.undoHint.th, S.replaced.th), ("short-en", S.undoHint.en, S.replaced.en),
    ].map { ($0.0, String(format: $0.1, $0.2, "⌃⌥⌘6")) }
    let longest = [
      ("long-th", S.unverified.th), ("long-en", S.unverified.en),
    ]
    let standard = (samples + longest).map { ($0.0, $0.1, NoticeGeometry.maxWidth) }
    let narrow: [(String, String, CGFloat)] = [
      ("narrow-th", S.unverified.th, 300), ("narrow-en", S.unverified.en, 300),
    ]
    for (name, message, width) in standard + narrow {
      let pill = NoticeGeometry.view(for: message, availableWidth: width)
      let host = NSView(
        frame: NSRect(x: 0, y: 0, width: pill.frame.width + 48, height: pill.frame.height + 48))
      pill.setFrameOrigin(NSPoint(x: 24, y: 24))
      host.addSubview(pill)
      let window = NSWindow(
        contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
      window.contentView = host
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        window.appearance = NSAppearance(named: appearance)
        for (backdrop, color) in [
          ("light", NSColor.white), ("dark", NSColor(white: 0.12, alpha: 1)),
        ] {
          let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
          let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
          NSGraphicsContext.saveGraphicsState()
          NSGraphicsContext.current = context
          color.setFill()
          host.bounds.fill()
          NSGraphicsContext.restoreGraphicsState()
          host.displayIgnoringOpacity(host.bounds, in: context)
          let file =
            "notice-\(name)-\(appearance == .aqua ? "light" : "dark")-over-\(backdrop).png"
          try bitmap.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: directory).appendingPathComponent(file))
        }
      }
    }
  }
}

@MainActor @Test func noticePlacementPrefersCaretThenFieldThenMouse() {
  let size = NSSize(width: 200, height: 24)
  let caret = CGRect(x: 300, y: 100, width: 1, height: 16)
  let field = CGRect(x: 250, y: 90, width: 400, height: 30)
  let mouse = NSPoint(x: 10, y: 20)
  let byCaret = NoticeGeometry.origin(
    caret: caret, field: field, mouse: mouse, primaryTop: 1000, size: size)
  #expect(byCaret == NSPoint(x: 300, y: 1000 - 116 - 24 - 6))
  let byField = NoticeGeometry.origin(
    caret: nil, field: field, mouse: mouse, primaryTop: 1000, size: size)
  #expect(byField == NSPoint(x: 250, y: 1000 - 120 - 24 - 6))
  // No room below the field at the bottom of the screen: the notice goes above it.
  let low = CGRect(x: 250, y: 960, width: 400, height: 20)
  let flipped = NoticeGeometry.origin(
    caret: nil, field: low, mouse: mouse, primaryTop: 1000, size: size,
    visible: NSRect(x: 0, y: 0, width: 1500, height: 1000))
  #expect(flipped == NSPoint(x: 250, y: 1000 - 960 + 6))
  let byMouse = NoticeGeometry.origin(
    caret: nil, field: nil, mouse: mouse, primaryTop: 1000, size: size)
  #expect(byMouse == NSPoint(x: 26, y: 20 - 24 - 24))
}

@MainActor @Test func noticeNeverOverlapsTheCaretLineAtEndMiddleOrScreenBottom() {
  let primaryTop: CGFloat = 1000
  let visible = NSRect(x: 0, y: 0, width: 1500, height: 1000)
  let size = NSSize(width: 300, height: 48)
  for caret in [
    CGRect(x: 700, y: 200, width: 1, height: 22),
    CGRect(x: 300, y: 450, width: 1, height: 22),
    CGRect(x: 300, y: 960, width: 1, height: 22),
  ] {
    let origin = NoticeGeometry.origin(
      caret: caret, field: nil, mouse: .zero, primaryTop: primaryTop, size: size,
      visible: visible)
    let pill = NSRect(origin: origin, size: size)
    let line = NSRect(x: 100, y: primaryTop - caret.maxY, width: 1100, height: caret.height)
    #expect(NSIntersectionRect(pill, line).isEmpty)
    let gap = pill.maxY <= line.minY ? line.minY - pill.maxY : pill.minY - line.maxY
    #expect(gap >= 4)
  }
}

@MainActor @Test func noticeCaretBoundsCorrectAnAXEmptyRangeAboveItsGlyphLine() throws {
  let glyph = CGRect(x: 544, y: -310, width: 4, height: 18)
  let misplaced = CGRect(x: 548, y: -328, width: 0, height: 18)
  let corrected = try #require(
    AccessibilityText.noticeCaretBounds(caret: misplaced, previousCharacter: glyph))
  #expect(corrected == CGRect(x: 548, y: -310, width: 0, height: 18))
  let size = NSSize(width: 200, height: 24)
  let pill = NSRect(
    origin: NoticeGeometry.origin(
      caret: corrected, field: nil, mouse: .zero, primaryTop: 1000, size: size), size: size)
  let line = NSRect(x: 500, y: 1000 - glyph.maxY, width: 350, height: glyph.height)
  #expect(NSIntersectionRect(pill, line).isEmpty)
  #expect(line.minY - pill.maxY >= 4)
  #expect(
    AccessibilityText.noticeCaretBounds(caret: corrected, previousCharacter: glyph) == corrected)
  for caret in [
    CGRect(x: 500, y: -292, width: 0, height: 18), CGRect(x: 500, y: -328, width: 0, height: 18),
  ] {
    #expect(AccessibilityText.noticeCaretBounds(caret: caret, previousCharacter: glyph) == caret)
  }
  #expect(AccessibilityText.noticeCaretBounds(caret: nil, previousCharacter: glyph) == glyph)
}

@Test @MainActor func hiddenInsertionPointNoticeFitsTwoLinesInBothLanguages() {
  let oneLine = NoticeGeometry.size(for: "x").height
  let lineHeight = oneLine - NoticeGeometry.inset.height * 2
  for text in [S.noInsertionPoint.th, S.noInsertionPoint.en] {
    #expect(NoticeGeometry.size(for: text).height <= oneLine + lineHeight + 1, "\(text)")
  }
}

@Test func aiResultUsesCapturedDisplayWhenTheSelectionIsNearItsLowerEdge() {
  let display = CGRect(x: -246, y: 982, width: 1920, height: 1080)
  let anchor = AIResultAnchor(
    position: .selection, mouse: CGPoint(x: 100, y: 400),
    selection: CGRect(x: 1550, y: 989, width: 32, height: 20), visible: display)
  let placement = anchor.place(CGSize(width: 380, height: 170))
  #expect(placement.arrowEdge == .trailing)
  #expect(display.contains(placement.frame))

  let narrow = CGRect(x: 0, y: 982, width: 600, height: 1080)
  let narrowAnchor = AIResultAnchor(
    position: .selection, mouse: CGPoint(x: 100, y: 400),
    selection: CGRect(x: 200, y: 989, width: 200, height: 20), visible: narrow)
  let flipped = narrowAnchor.place(CGSize(width: 380, height: 170))
  #expect(flipped.arrowEdge == .bottom)
  #expect(narrow.contains(flipped.frame))
  #expect(flipped.frame.minY == 1015)

  let centered = AIResultAnchor(
    position: .topCenter, mouse: anchor.mouse, selection: anchor.selection, visible: display)
  let top = centered.place(CGSize(width: 380, height: 170))
  #expect(top.arrowEdge == nil)
  #expect(top.frame.midX == display.midX)
  #expect(top.frame.maxY == display.maxY - 10)
}

@MainActor @Test func noticeStaysOnTheDisplayContainingTheCaretAtAStackedScreenBoundary() {
  let primary = NSRect(x: 0, y: 0, width: 1512, height: 982)
  let upper = NSRect(x: -246, y: 982, width: 1920, height: 1080)
  let caret = CGRect(x: 600, y: -24, width: 0, height: 18)
  let layout = NoticeGeometry.layout(
    for: S.replaced.en, caret: caret, field: nil, mouse: .zero,
    screens: [(primary, primary), (upper, upper)])
  #expect(upper.contains(layout.frame))
  #expect(layout.frame.minY == 1012)
}

@MainActor @Test func noticeFitsNarrowDisplayForCaretAndCapturedSelection() throws {
  let primary = NSRect(x: 0, y: 0, width: 1440, height: 900)
  let narrow = NSRect(x: -320, y: 0, width: 320, height: 480)
  let caret = CGRect(x: -25, y: 860, width: 0, height: 18)
  let anchor = AIResultAnchor(
    position: .selection, mouse: .zero,
    selection: NSRect(x: -45, y: 22, width: 20, height: 18), visible: narrow)
  for text in [S.unverified.th, S.unverified.en] {
    let local = NoticeGeometry.layout(
      for: text, caret: caret, field: nil, mouse: .zero,
      screens: [(primary, primary), (narrow, narrow)])
    let captured = NoticeGeometry.layout(for: text, anchor: anchor)
    #expect(narrow.insetBy(dx: 8, dy: 8).contains(local.frame))
    #expect(narrow.insetBy(dx: 10, dy: 10).contains(captured.frame))
    for (view, frame) in [local, captured] {
      #expect(view.frame.size == frame.size)
      #expect(frame.minY >= 46)
      let label = try #require(findNoticeLabel(in: view))
      let bounds = NSRect(
        x: 0, y: 0, width: label.bounds.width, height: CGFloat.greatestFiniteMagnitude)
      let required = try #require(label.cell?.cellSize(forBounds: bounds))
      #expect(label.stringValue == text && required.height <= label.bounds.height)
    }
  }
}

@MainActor private func findNoticeLabel(in view: NSView) -> NSTextField? {
  if let field = view as? NSTextField { return field }
  return view.subviews.lazy.compactMap(findNoticeLabel(in:)).first
}
