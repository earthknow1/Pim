import AppKit

@MainActor final class RegionOverlay: NSView {
  var finish: (CGPoint?, CGPoint?) -> Void = { _, _ in }
  var copiesText = false
  var isPanning: () -> Bool = { false }
  var onDrag: () -> Void = {}
  /// Takes the place of the hint until the next drag.
  var problem: String? { didSet { needsDisplay = true } }
  private var drag: RegionDrag?
  var selectionRect: CGRect? { drag?.rect }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: copiesText && drag != nil ? .arrow : .crosshair)
  }

  override func mouseDown(with event: NSEvent) {
    problem = nil
    onDrag()
    drag = RegionDrag(at: convert(event.locationInWindow, from: nil), in: bounds)
    if copiesText {
      window?.invalidateCursorRects(for: self)
      NSCursor.arrow.set()
    }
    needsDisplay = true
  }

  override func mouseDragged(with event: NSEvent) {
    drag?.move(
      to: convert(event.locationInWindow, from: nil),
      square: copiesText && event.modifierFlags.contains(.shift),
      centered: copiesText && event.modifierFlags.contains(.option),
      panning: copiesText && isPanning())
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    guard let drag else { return }
    let point = convert(event.locationInWindow, from: nil)
    if copiesText, drag.hasMoved(to: point) { mouseDragged(with: event) }
    let rect = selectionRect
    self.drag = nil
    if copiesText, let rect {
      finish(CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY))
    } else {
      finish(drag.anchor, point)
    }
  }

  override func rightMouseDown(with event: NSEvent) {
    drag = nil
    finish(nil, nil)
  }

  override func draw(_ dirtyRect: NSRect) {
    if copiesText {
      drawCopySelection()
    } else {
      drawTranslationSelection()
    }
  }

  private func drawTranslationSelection() {
    NSColor.black.withAlphaComponent(0.28).setFill()
    bounds.fill(using: .copy)
    if let rect = selectionRect {
      NSColor.clear.setFill()
      rect.fill(using: .copy)
      NSColor.white.setStroke()
      NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5)).stroke()
    } else {
      drawHint(problem ?? "Drag to translate  ·  Return for the front window  ·  Esc to cancel")
    }
  }

  private func drawHint(_ text: String) {
    let hint = NSAttributedString(
      string: text,
      attributes: [
        .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white,
      ])
    let size = hint.size()
    let frame = NSRect(
      x: bounds.midX - size.width / 2, y: bounds.maxY - 74,
      width: size.width, height: size.height)
    NSColor.black.withAlphaComponent(0.76).setFill()
    NSBezierPath(roundedRect: frame.insetBy(dx: -16, dy: -9), xRadius: 18, yRadius: 18).fill()
    hint.draw(in: frame)
  }

  private func drawCopySelection() {
    NSColor.clear.setFill()
    bounds.fill(using: .copy)
    guard let rect = selectionRect, !rect.isEmpty else {
      if let problem { drawHint(problem) }
      return
    }
    let radius: CGFloat = 8
    let selection = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    let dim = NSBezierPath(rect: bounds)
    dim.append(selection)
    dim.windingRule = .evenOdd
    NSColor.black.withAlphaComponent(0.18).setFill()
    dim.fill()

    let blue = NSColor(srgbRed: 46.0 / 255.0, green: 140.0 / 255.0, blue: 1, alpha: 1)
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowOffset = .zero
    glow.shadowBlurRadius = 9
    glow.shadowColor = blue.withAlphaComponent(0.55)
    glow.set()
    blue.withAlphaComponent(0.98).setStroke()
    let bluePath = NSBezierPath(
      roundedRect: rect.insetBy(dx: -1.5, dy: -1.5), xRadius: radius + 1.5,
      yRadius: radius + 1.5)
    bluePath.lineWidth = 3
    bluePath.stroke()
    NSGraphicsContext.restoreGraphicsState()

    NSColor.white.withAlphaComponent(0.95).setStroke()
    let whitePath = NSBezierPath(
      roundedRect: rect.insetBy(dx: -0.5, dy: -0.5), xRadius: radius + 0.5,
      yRadius: radius + 0.5)
    whitePath.lineWidth = 1
    whitePath.stroke()

    drawPixelBadge(for: rect)
  }

  private func drawPixelBadge(for rect: CGRect) {
    let scale = window?.backingScaleFactor ?? 1
    let pixels = Self.pixelSize(for: rect, scale: scale)
    let text = NSAttributedString(
      string: "\(pixels.width) × \(pixels.height)",
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
        .foregroundColor: NSColor.white,
      ])
    let textSize = text.size()
    let badge = Self.badgeFrame(textSize: textSize, selection: rect, bounds: bounds)
    NSColor.black.withAlphaComponent(0.72).setFill()
    NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
    let frame = CGRect(
      x: badge.minX + 7, y: badge.minY + 3, width: textSize.width, height: textSize.height)
    text.draw(in: frame)
  }

  static func pixelSize(for rect: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
    let factor = scale > 0 ? scale : 1
    return (
      max(0, Int((rect.width * factor).rounded())),
      max(0, Int((rect.height * factor).rounded()))
    )
  }

  static func badgeFrame(textSize: CGSize, selection: CGRect, bounds: CGRect) -> CGRect {
    let width = textSize.width + 14
    let height = textSize.height + 6
    let clearance: CGFloat = 6
    let gap: CGFloat = 7
    let below = selection.minY - gap - height
    let preferredY = below >= bounds.minY + clearance ? below : selection.maxY + gap
    let minY = bounds.minY + clearance
    let maxY = bounds.maxY - clearance - height
    let y = maxY >= minY ? min(max(preferredY, minY), maxY) : minY
    let centeredX = selection.midX - width / 2
    let minX = bounds.minX + clearance
    let maxX = bounds.maxX - clearance - width
    let x = maxX >= minX ? min(max(centeredX, minX), maxX) : minX
    return CGRect(x: x, y: y, width: width, height: height)
  }
}

struct RegionDrag {
  private let bounds: CGRect
  private(set) var anchor: CGPoint
  private var pointer: CGPoint
  private var lastPointer: CGPoint
  private var square = false
  private var centered = false

  init?(at point: CGPoint, in bounds: CGRect) {
    guard !bounds.isEmpty else { return nil }
    let start = Self.clamp(point, to: bounds)
    self.bounds = bounds
    anchor = start
    pointer = start
    lastPointer = start
  }

  var rect: CGRect {
    let dx = pointer.x - anchor.x
    let dy = pointer.y - anchor.y
    let spaceX =
      centered
      ? min(anchor.x - bounds.minX, bounds.maxX - anchor.x)
      : (dx < 0 ? anchor.x - bounds.minX : bounds.maxX - anchor.x)
    let spaceY =
      centered
      ? min(anchor.y - bounds.minY, bounds.maxY - anchor.y)
      : (dy < 0 ? anchor.y - bounds.minY : bounds.maxY - anchor.y)
    let width = square ? min(max(abs(dx), abs(dy)), spaceX, spaceY) : abs(dx)
    let height = square ? width : abs(dy)
    return CGRect(
      x: centered || dx < 0 ? anchor.x - width : anchor.x,
      y: centered || dy < 0 ? anchor.y - height : anchor.y,
      width: centered ? 2 * width : width,
      height: centered ? 2 * height : height
    ).intersection(bounds)
  }

  func hasMoved(to point: CGPoint) -> Bool {
    Self.clamp(point, to: bounds) != lastPointer
  }

  mutating func move(to point: CGPoint, square: Bool, centered: Bool, panning: Bool) {
    let next = Self.clamp(point, to: bounds)
    let delta = CGPoint(x: next.x - lastPointer.x, y: next.y - lastPointer.y)
    lastPointer = next
    if panning && !rect.isEmpty {
      let current = rect
      let dx = min(max(delta.x, bounds.minX - current.minX), bounds.maxX - current.maxX)
      let dy = min(max(delta.y, bounds.minY - current.minY), bounds.maxY - current.maxY)
      let shifted = current.offsetBy(dx: dx, dy: dy)
      pointer = CGPoint(
        x: pointer.x < anchor.x ? shifted.minX : shifted.maxX,
        y: pointer.y < anchor.y ? shifted.minY : shifted.maxY)
      anchor =
        self.centered
        ? CGPoint(x: shifted.midX, y: shifted.midY)
        : CGPoint(x: anchor.x + dx, y: anchor.y + dy)
    } else {
      self.square = square
      self.centered = centered
      pointer.x += delta.x
      pointer.y += delta.y
    }
  }

  private static func clamp(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
    CGPoint(
      x: min(max(point.x, bounds.minX), bounds.maxX),
      y: min(max(point.y, bounds.minY), bounds.maxY))
  }
}
