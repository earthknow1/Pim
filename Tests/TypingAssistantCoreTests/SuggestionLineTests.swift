import AppKit
import SwiftUI
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

/// Everything about the line that needs no screen. No test here brings a window to the front.
@Suite(.serialized) @MainActor struct SuggestionLineTests {
  static let meeting = SuggestionLineContent(
    pieces: [.init("พรุ่งนี้มี ", isNew: false), .init("meeting", isNew: true)],
    buttons: ["⇧⌫"])
  static let word = SuggestionLineContent(
    pieces: [.init("พรุ่งนี้ คุยกัน", isNew: true)], buttons: [SuggestionLineContent.click])
  static let closed = SuggestionLineContent(
    pieces: [.init("meeting", isNew: true)], note: SuggestionLineContent.readOnly)
  static let contents = [("sentence", meeting), ("word", word), ("closed", closed)]

  private func view(_ content: SuggestionLineContent, pad: CGFloat = 2) -> SuggestionLineView {
    let view = SuggestionLineView()
    let height = SuggestionPlacement.row + 2 * pad
    view.frame = NSRect(
      x: 0, y: 0, width: SuggestionLineView.width(of: content) + 2 * SuggestionLineView.margin,
      height: height + 2 * SuggestionLineView.margin)
    view.pad = pad
    view.content = content
    return view
  }

  @Test(arguments: [2, 4, 8] as [CGFloat])
  func theButtonTakesTheClicksOnIt(_ pad: CGFloat) {
    for (name, content) in [("key", Self.meeting), ("click", Self.word)] {
      let view = view(content, pad: pad)
      let glass = view.bounds.insetBy(
        dx: SuggestionLineView.margin, dy: SuggestionLineView.margin)
      var pressed: [Int] = []
      view.onPress = { pressed.append($0) }
      let targets = view.targets
      #expect(targets.count == 1, "\(name)")
      #expect(targets.allSatisfy { glass.contains($0) && $0.height >= 26 && $0.width >= 40 })
      for target in targets { view.press(at: CGPoint(x: target.midX, y: target.midY)) }
      #expect(pressed == [0])
      // The words are no button, and neither is the shadow around the glass.
      view.press(at: CGPoint(x: glass.minX + 20, y: glass.midY))
      view.press(at: CGPoint(x: glass.maxX + 2, y: glass.midY))
      #expect(pressed == [0])
      #expect(view.hitTest(CGPoint(x: glass.maxX + 2, y: glass.midY)) == nil)
      #expect(view.hitTest(CGPoint(x: glass.midX, y: glass.midY)) === view)
    }
  }

  @Test func onlyTheFirstClickPresses() throws {
    let view = view(Self.meeting)
    var pressed = 0
    view.onPress = { _ in pressed += 1 }
    let target = try #require(view.targets.last)
    for (count, wanted) in [(1, 1), (2, 1), (3, 1)] {
      let event = try #require(
        NSEvent.mouseEvent(
          with: .leftMouseDown,
          location: view.convert(CGPoint(x: target.midX, y: target.midY), to: nil),
          modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
          clickCount: count, pressure: 1))
      view.mouseDown(with: event)
      #expect(pressed == wanted)
    }
    // Nothing to press where Pim cannot write.
    #expect(self.view(Self.closed).targets.isEmpty)
  }

  @Test func voiceOverHearsTheWordsAndPressesTheButton() throws {
    let view = view(Self.meeting)
    var pressed: [Int] = []
    view.onPress = { pressed.append($0) }
    let children = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
    #expect(
      children.map { $0.accessibilityLabel() } == [
        "พรุ่งนี้มี meeting", "Accept, Shift Delete",
      ])
    #expect(children.map { $0.accessibilityRole() } == [.staticText, .button])
    #expect(children[1].accessibilityPerformPress())
    #expect(pressed == [0])
    let click = self.view(Self.word).accessibilityChildren() as? [NSAccessibilityElement]
    #expect(click?.last?.accessibilityLabel() == "Accept")
    let closed = self.view(Self.closed).accessibilityChildren() as? [NSAccessibilityElement]
    #expect(closed?.map { $0.accessibilityLabel() } == ["meeting. Can’t edit this field"])
    // They keep their identity while the line stays, or VoiceOver loses its place.
    let again = view.accessibilityChildren() as? [NSAccessibilityElement]
    #expect(again?.first === children.first)
  }

  @Test func theLineSaysThatItOnlyShows() throws {
    let suggestion = try #require(Self.suggestion())
    let content = SuggestionLineContent.suggestion(suggestion, room: 400)
    #expect(content.note == SuggestionLineContent.readOnly && content.buttons.isEmpty)
    #expect(SuggestionLineView.width(of: content) <= 400)
    // A narrow field gets the word alone.
    let narrow = SuggestionLineContent.suggestion(suggestion, room: 120)
    #expect(narrow.pieces.map(\.text) == ["meeting"] && narrow.note.isEmpty)
    #expect(SuggestionLineView.width(of: narrow) <= 120)
  }

  @Test func theLineHoldsTheNewWordAndItsKey() throws {
    let suggestion = try #require(Self.suggestion())
    let key = SuggestionLineContent.suggestion(
      suggestion, room: 400, shortcut: "⇧⌫", writable: true)
    #expect(key == .init(pieces: [.init("meeting", isNew: true)], buttons: ["⇧⌫"]))
    let click = SuggestionLineContent.suggestion(suggestion, room: 400, writable: true)
    #expect(click.buttons == [SuggestionLineContent.click] && click.pieces == key.pieces)
  }

  private static func suggestion() -> Suggestion? {
    let text = "พรุ่งนี้มี ทำำะรืเ "
    let question = LayoutQuestion(
      text: text, layouts: Array(repeating: .thai, count: text.utf16.count), activeLayout: .thai,
      mode: .suggest)
    guard let range = text.range(of: "ทำำะรืเ") else { return nil }
    let sentence = NSRange(location: 0, length: text.utf16.count)
    let answer = LayoutAnswer(
      corrections: [
        .init(
          range: NSRange(range, in: text), replacement: "meeting", typedIn: .thai, confidence: 1,
          isCertain: true, reason: "test", sentence: sentence)
      ], nextLayout: nil, sentence: sentence, activeSentence: sentence)
    return Suggestion(question, answer, except: [])
  }

  @Test func thePanelsNeverTakeTheKeyboard() throws {
    _ = NSApplication.shared
    let line = SuggestionLine()
    line.layOut(
      Self.meeting,
      at: .init(
        box: CGRect(x: 300, y: 200, width: SuggestionLineView.width(of: Self.meeting), height: 26),
        isAbove: false, pad: 2))
    for panel in [line.line, line.ink] {
      #expect(!panel.canBecomeKey && !panel.canBecomeMain && !panel.isVisible)
      #expect(panel.styleMask.contains(.nonactivatingPanel) && !panel.isReleasedWhenClosed)
      #expect(panel.level == .floating && !panel.hidesOnDeactivate)
    }
    #expect(line.ink.ignoresMouseEvents && !line.line.ignoresMouseEvents)
    let top = try #require(NSScreen.screens.first).frame.maxY
    let margin = SuggestionLineView.margin
    #expect(line.line.frame.minX == 300 - margin && line.line.frame.maxY == top - 200 + margin)
    #expect(line.view.content == Self.meeting)
    line.hide()
    #expect(line.view.content.pieces.isEmpty && line.view.content.buttons.isEmpty)
  }

  // MARK: Pictures

  /// Draws the line beside a sentence as a text editor shows it. The glass itself needs a screen, so
  /// a flat colour stands in for it.
  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func drawsTheLine(_ name: NSAppearance.Name) throws {
    let appearance = try #require(NSAppearance(named: name))
    let isDark = name == .darkAqua
    let page = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 300))
    page.appearance = appearance
    let paper = Paper(frame: page.bounds)
    paper.isDark = isDark
    page.addSubview(paper)
    for (index, (_, content)) in Self.contents.enumerated() {
      let view = view(content)
      let y = CGFloat(220 - index * 80) - view.frame.height
      view.setFrameOrigin(NSPoint(x: 40 - SuggestionLineView.margin, y: y + 8))
      page.addSubview(view)
      let mark = SuggestionMarkView(
        frame: NSRect(x: 40 + paper.start, y: y + 47, width: 0, height: 2))
      mark.frame.size.width = paper.length
      mark.rows = [mark.bounds]
      page.addSubview(mark)
    }
    let image = try #require(page.bitmapImageRepForCachingDisplay(in: page.bounds))
    page.cacheDisplay(in: page.bounds, to: image)
    // Every line has drawn something other than paper.
    for index in 0..<3 {
      let scale = CGFloat(image.pixelsWide) / page.bounds.width
      let y = Int((CGFloat(300 - (220 - index * 80)) + 13) * scale)
      let colors = Set(
        stride(from: Int(50 * scale), to: Int(300 * scale), by: 1).compactMap {
          image.colorAt(x: $0, y: y)?.brightnessComponent
        })
      #expect(colors.count > 5, "line \(index)")
    }
    guard let directory = renderDirectory else { return }
    try image.representation(using: .png, properties: [:])?.write(
      to: directory.appendingPathComponent("line-\(isDark ? "dark" : "light").png"))
  }

  private final class Back: NSView {
    override func draw(_ dirty: NSRect) {
      NSColor.windowBackgroundColor.setFill()
      bounds.fill()
    }
  }

  private final class Paper: NSView {
    var isDark = false
    private let font = NSFont.systemFont(ofSize: 15)
    private func width(_ text: String) -> CGFloat {
      NSAttributedString(string: text, attributes: [.font: font]).size().width
    }
    var start: CGFloat { width("พรุ่งนี้มี ") }
    var length: CGFloat { width("ทำำะรืเ") }
    override func draw(_ dirty: NSRect) {
      (isDark ? NSColor(white: 0.12, alpha: 1) : .white).setFill()
      bounds.fill()
      for index in 0..<3 {
        NSAttributedString(
          string: "พรุ่งนี้มี ทำำะรืเ",
          attributes: [.font: font, .foregroundColor: isDark ? NSColor.white : .black]
        ).draw(at: NSPoint(x: 40, y: CGFloat(230 - index * 80)))
      }
    }
  }

  @Test(arguments: [
    (AppLanguage.thai, ColorScheme.light), (.thai, .dark), (.english, .light), (.english, .dark),
  ])
  func drawsTheLabsPage(_ language: AppLanguage, _ scheme: ColorScheme) throws {
    let restore = overrideSettingsAppearance(language, mode: .apple)
    defer { restore() }
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.record.setOn(true)
    desk.record.status = .shown
    for _ in 0..<12 { desk.record.count(.shown, in: "TextEdit") }
    for _ in 0..<7 { desk.record.count(.right, in: "TextEdit") }
    desk.record.count(.wrong, in: "TextEdit")
    for _ in 0..<3 { desk.record.count(.shown, in: "Notes") }
    let model = SettingsModel(labs: desk.record)
    model.readAccess = { .allApps }
    model.select(.labs)
    let host = NSHostingView(
      rootView: SettingsView(model: model, window: nil).environment(\.colorScheme, scheme))
    host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    host.frame = NSRect(x: 0, y: 0, width: 860, height: 640)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    host.layoutSubtreeIfNeeded()
    // A window would draw what is behind the page.
    let back = Back(frame: host.bounds)
    back.appearance = host.appearance
    back.addSubview(host)
    let image = try #require(back.bitmapImageRepForCachingDisplay(in: back.bounds))
    back.cacheDisplay(in: back.bounds, to: image)
    guard let directory = renderDirectory else { return }
    try image.representation(using: .png, properties: [:])?.write(
      to: directory.appendingPathComponent("labs-\(language)-\(scheme).png"))
  }
}
