import AppKit
import TypingAssistantCore

/// What the line says, from left to right.
struct SuggestionLineContent: Equatable {
  var pieces: [Suggestion.Piece] = []
  /// Small text behind the words.
  var note = ""
  var buttons: [String] = []

  /// The button where the shortcut would do something else than the line says.
  static let click = "✓"
  static let readOnly = "Can’t edit this field"

  /// The button names the shortcut only when both do the same.
  @MainActor static func suggestion(
    _ suggestion: Suggestion, room: CGFloat, shortcut: String? = nil, writable: Bool = false
  ) -> Self {
    let note = writable ? "" : readOnly
    let buttons = writable ? [shortcut ?? click] : []
    let pieces = suggestion.forms.first ?? []
    let limit = min(room, SuggestionPlacement.longest)
    var content = Self(pieces: suggestion.forms.last ?? [], note: note, buttons: buttons)
    if SuggestionLineView.width(of: content) > room { content.note = "" }
    // Keep as many complete corrections as fit, starting with the one nearest the caret.
    for start in pieces.indices.reversed() where pieces[start].isNew {
      let candidate = Self(pieces: Array(pieces[start...]), note: note, buttons: buttons)
      guard SuggestionLineView.width(of: candidate) <= limit else { break }
      content = candidate
    }
    return content
  }

  /// How many corrections the line shows.
  var count: Int { pieces.filter(\.isNew).count }
}

/// What draws the suggestion. Tests put something else in its place, so that they open no window.
@MainActor protocol SuggestionDisplay: AnyObject {
  var onPress: (Int) -> Void { get set }
  /// `marks` are the rows of the wrong word. The origin is at the top left of the first screen.
  func show(
    _ content: SuggestionLineContent, at spot: SuggestionPlacement.Spot, marks: [CGRect])
  func hide()
}

/// The line beside the sentence and the mark under the word: two panels that never take the
/// keyboard from the app.
@MainActor final class SuggestionLine: SuggestionDisplay {
  final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(_ view: NSView) {
      super.init(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: true)
      level = .floating
      isReleasedWhenClosed = false
      isOpaque = false
      backgroundColor = .clear
      hasShadow = false
      hidesOnDeactivate = false
      animationBehavior = .none
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      contentView = view
    }
  }

  let view = SuggestionLineView()
  let marks = SuggestionMarkView()
  private let glass = NSVisualEffectView()
  private(set) lazy var line: Panel = {
    glass.material = .popover
    glass.blendingMode = .behindWindow
    glass.state = .active
    let content = NSView()
    content.addSubview(glass)
    content.addSubview(view)
    let panel = Panel(content)
    panel.setAccessibilityLabel("Pim suggestion")
    return panel
  }()
  private(set) lazy var ink: Panel = {
    let panel = Panel(marks)
    panel.ignoresMouseEvents = true
    marks.setAccessibilityElement(false)
    return panel
  }()

  var onPress: (Int) -> Void {
    get { view.onPress }
    set { view.onPress = newValue }
  }

  func show(
    _ content: SuggestionLineContent, at spot: SuggestionPlacement.Spot, marks rows: [CGRect]
  ) {
    let isNew = !line.isVisible
    layOut(content, at: spot)
    if isNew { line.alphaValue = reducesMotion ? 1 : 0 }
    line.orderFrontRegardless()
    line.displayIfNeeded()
    if isNew, !reducesMotion {
      NSAnimationContext.runAnimationGroup {
        $0.duration = 0.19
        line.animator().alphaValue = 1
      }
    }
    guard layOut(marks: rows) else { return ink.orderOut(nil) }
    ink.orderFrontRegardless()
    ink.displayIfNeeded()
  }

  func hide() {
    line.orderOut(nil)
    ink.orderOut(nil)
    // The words do not stay in a view that nobody sees.
    view.content = SuggestionLineContent()
  }

  private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  /// Everything except bringing the panel to the front.
  func layOut(_ content: SuggestionLineContent, at spot: SuggestionPlacement.Spot) {
    let margin = SuggestionLineView.margin
    line.setFrame(Self.appKit(spot.box).insetBy(dx: -margin, dy: -margin), display: false)
    view.frame = NSRect(origin: .zero, size: line.frame.size)
    glass.frame = view.frame.insetBy(dx: margin, dy: margin)
    if view.pad != spot.pad || glass.maskImage == nil {
      glass.maskImage = Self.mask(radius: SuggestionPlacement.row / 2 + spot.pad)
    }
    view.pad = spot.pad
    view.content = content
  }

  private func layOut(marks rows: [CGRect]) -> Bool {
    let lines = rows.map { CGRect(x: $0.minX, y: $0.maxY - 2, width: $0.width, height: 2) }
      .filter { $0.width > 1 }
    guard let first = lines.first else { return false }
    let box = lines.dropFirst().reduce(first) { $0.union($1) }
    ink.setFrame(Self.appKit(box), display: false)
    marks.rows = lines.map { $0.offsetBy(dx: -box.minX, dy: -box.minY) }
    return true
  }

  /// Accessibility counts from the top of the first screen, AppKit from its bottom.
  static func appKit(_ box: CGRect) -> CGRect {
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    return CGRect(x: box.minX, y: top - box.maxY, width: box.width, height: box.height)
  }

  private static func mask(radius: CGFloat) -> NSImage {
    let side = 2 * radius + 1
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { box in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }
}

/// Draws the words and the button, in the look chosen on 25 and 30 December 2026.
final class SuggestionLineView: NSView {
  /// Room for the short shadow around the glass.
  static let margin: CGFloat = 8
  private static let shapeHeight: CGFloat = 20
  private static let shapeInset: CGFloat = 9
  private static let narrowestShape: CGFloat = 36
  private static let shapeGap: CGFloat = 4
  private static let widestEnd: CGFloat = 10

  var onPress: (Int) -> Void = { _ in }
  var pad: CGFloat = 2 { didSet { if pad != oldValue { redraw() } } }
  var content = SuggestionLineContent() {
    didSet { if content != oldValue { redraw() } }
  }
  private var elements: [NSAccessibilityElement]?

  private func redraw() {
    needsDisplay = true
    elements = nil
  }

  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    redraw()
  }

  override var isFlipped: Bool { true }
  // Fixed colours keep their contrast on the glass. macOS would mix them with what is behind it.
  override var allowsVibrancy: Bool { false }
  // The panel never becomes key, so every click is a first one.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? {
    frame.insetBy(dx: Self.margin, dy: Self.margin).contains(point) ? self : nil
  }
  override func mouseDown(with event: NSEvent) {
    // The second click of a double click would answer the question that the first one brought.
    guard event.clickCount <= 1 else { return }
    press(at: convert(event.locationInWindow, from: nil))
  }

  func press(at point: NSPoint) {
    if let button = targets.firstIndex(where: { $0.contains(point) }) { onPress(button) }
  }

  // MARK: Measures

  private static func words(_ pieces: [Suggestion.Piece], _ colors: Colors) -> NSAttributedString {
    let result = NSMutableAttributedString()
    for piece in pieces {
      result.append(
        NSAttributedString(
          string: piece.text,
          attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: piece.isNew ? .semibold : .regular),
            .foregroundColor: piece.isNew ? colors.new : colors.text,
          ]))
    }
    return result
  }

  private static func small(_ text: String, _ colors: Colors) -> NSAttributedString {
    NSAttributedString(
      string: text,
      attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: colors.second])
  }

  private static func title(_ text: String, _ colors: Colors) -> NSAttributedString {
    NSAttributedString(
      string: text,
      attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: colors.onShape,
      ])
  }

  private static func shapeWidth(_ text: String) -> CGFloat {
    max(narrowestShape, title(text, .light).size().width.rounded(.up) + 2 * shapeInset)
  }

  static func width(of content: SuggestionLineContent) -> CGFloat {
    let words = Self.words(content.pieces, .light).size().width
    let note = small(content.note, .light).size().width
    let shapes = content.buttons.reduce(0) { $0 + shapeGap + shapeWidth($1) }
    let gap: CGFloat = words > 0 && note > 0 ? 12 : 0
    return (SuggestionPlacement.inset + words + gap + note + 4 + shapes + widestEnd).rounded(.up)
  }

  private var glass: CGRect { bounds.insetBy(dx: Self.margin, dy: Self.margin) }

  /// The drawn shapes, from the right end of the glass.
  private var shapes: [CGRect] {
    // As far from the end of the glass as from its top.
    var end = glass.maxX - 1 - min(pad, 8)
    let shapes = content.buttons.reversed().map { title in
      let width = Self.shapeWidth(title)
      defer { end -= width + Self.shapeGap }
      return CGRect(
        x: end - width, y: glass.midY - Self.shapeHeight / 2, width: width,
        height: Self.shapeHeight)
    }
    return shapes.reversed()
  }

  /// What takes clicks: as high as the glass, and up to its end.
  var targets: [CGRect] {
    let shapes = shapes
    return shapes.enumerated().map { index, shape in
      let start = shape.minX - Self.shapeGap / 2
      let end = index == shapes.count - 1 ? glass.maxX : shape.maxX + Self.shapeGap / 2
      return CGRect(x: start, y: glass.minY, width: end - start, height: glass.height)
    }
  }

  // MARK: Drawing

  struct Colors {
    let text: NSColor
    let new: NSColor
    let second: NSColor
    let fill: NSColor
    let shape: NSColor
    let onShape: NSColor
    let edges: (NSColor, NSColor)
    let shadow: NSColor

    static let light = Colors(
      text: NSColor(hex: 0x242226), new: NSColor(hex: 0x065CBF), second: NSColor(hex: 0x524F56),
      fill: NSColor(hex: 0xFFFFFF, alpha: 0.68), shape: NSColor(hex: 0x075DC6),
      onShape: NSColor(hex: 0xFFFFFF),
      edges: (NSColor(hex: 0xFFFFFF, alpha: 0.79), NSColor(hex: 0x292333, alpha: 0.08)),
      shadow: NSColor(hex: 0x4F2938, alpha: 0.122))
    static let dark = Colors(
      text: NSColor(hex: 0xF5F5F7), new: NSColor(hex: 0x82C1FF), second: NSColor(hex: 0xD1CFD6),
      fill: NSColor(hex: 0x211E25, alpha: 0.76), shape: NSColor(hex: 0x91C6FF),
      onShape: NSColor(hex: 0x081E36),
      edges: (NSColor(hex: 0xFFFFFF, alpha: 0.14), NSColor(hex: 0xFFFFFF, alpha: 0.09)),
      shadow: NSColor(hex: 0x000000, alpha: 0.4))
  }

  override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

  override func draw(_ dirty: NSRect) {
    let colors = isDark ? Colors.dark : .light
    let radius = SuggestionPlacement.row / 2 + pad
    let path = NSBezierPath(roundedRect: glass, xRadius: radius, yRadius: radius)
    NSGraphicsContext.saveGraphicsState()
    // The shadow lies around the glass and never behind it.
    let around = NSBezierPath(rect: bounds)
    around.append(path)
    around.windingRule = .evenOdd
    around.addClip()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 6
    shadow.shadowOffset = NSSize(width: 0, height: -1)
    shadow.shadowColor = colors.shadow
    shadow.set()
    NSColor.black.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
    colors.fill.setFill()
    path.fill()
    for (inset, color) in [(0.25, colors.edges.0), (-0.25, colors.edges.1)] {
      let edge = NSBezierPath(
        roundedRect: glass.insetBy(dx: inset, dy: inset), xRadius: radius - inset,
        yRadius: radius - inset)
      edge.lineWidth = 0.5
      color.setStroke()
      edge.stroke()
    }
    var x = glass.minX + SuggestionPlacement.inset
    func draw(_ text: NSAttributedString, in row: CGRect) {
      let size = text.size()
      text.draw(at: NSPoint(x: x, y: row.minY + ((row.height - size.height) / 2).rounded()))
      x += size.width
    }
    let words = Self.words(content.pieces, colors)
    draw(words, in: glass)
    if words.length > 0 { x += 12 }
    draw(Self.small(content.note, colors), in: glass)
    for (title, shape) in zip(content.buttons, shapes) {
      colors.shape.setFill()
      NSBezierPath(roundedRect: shape, xRadius: shape.height / 2, yRadius: shape.height / 2).fill()
      let title = Self.title(title, colors)
      x = shape.midX - title.size().width / 2
      draw(title, in: shape)
    }
  }

  // MARK: VoiceOver

  private final class Element: NSAccessibilityElement {
    var press: () -> Void = {}
    override func accessibilityPerformPress() -> Bool {
      press()
      return true
    }
  }

  override func isAccessibilityElement() -> Bool { false }
  override func accessibilityChildren() -> [Any]? {
    if let elements { return elements }
    func element(_ role: NSAccessibility.Role, _ label: String, _ box: CGRect) -> Element {
      let element = Element()
      element.setAccessibilityRole(role)
      element.setAccessibilityLabel(label)
      element.setAccessibilityParent(self)
      // Accessibility counts from the bottom of the view.
      element.setAccessibilityFrameInParentSpace(
        CGRect(x: box.minX, y: bounds.height - box.maxY, width: box.width, height: box.height))
      return element
    }
    let targets = targets
    let start = targets.first?.minX ?? glass.maxX
    let text = [content.pieces.map(\.text).joined(), content.note].filter { !$0.isEmpty }
    var made = [
      element(
        .staticText, text.joined(separator: ". "),
        CGRect(
          x: glass.minX, y: glass.minY, width: start - glass.minX, height: glass.height))
    ]
    for (index, (title, target)) in zip(content.buttons, targets).enumerated() {
      let key = title == SuggestionLineContent.click ? "" : ", " + Announcement.spoken(title)
      let button = element(.button, "Accept" + key, target)
      button.press = { [weak self] in self?.onPress(index) }
      made.append(button)
    }
    elements = made
    return made
  }
}

final class SuggestionMarkView: NSView {
  var rows: [CGRect] = [] { didSet { if rows != oldValue { needsDisplay = true } } }
  override var isFlipped: Bool { true }
  override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
  override func draw(_ dirty: NSRect) {
    NSColor(hex: isDark ? 0x0A84FF : 0x007AFF).setFill()
    for row in rows { NSBezierPath(roundedRect: row, xRadius: 1, yRadius: 1).fill() }
  }
}

extension NSView {
  fileprivate var isDark: Bool {
    effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  }
}

extension NSColor {
  fileprivate convenience init(hex: UInt32, alpha: CGFloat = 1) {
    self.init(
      srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
      blue: CGFloat(hex & 255) / 255, alpha: alpha)
  }
}
