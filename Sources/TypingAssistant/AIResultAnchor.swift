import AppKit

/// Captures screen coordinates once at invocation. AX reports from the primary display's top.
struct AIResultAnchor {
  let position: AIResultPosition
  let mouse: NSPoint
  let selection: NSRect?
  let visible: NSRect
  /// Visual placement only. The captured selection continues to identify the source.
  var userTopLeft: NSPoint?

  func moved(to frame: NSRect, visible display: NSRect?) -> Self {
    Self(
      position: position, mouse: mouse, selection: selection, visible: display ?? visible,
      userTopLeft: NSPoint(x: frame.minX, y: frame.maxY))
  }

  @MainActor static func capture(
    position: AIResultPosition, mouse: NSPoint, selection ax: CGRect?, sourceWindow: CGRect? = nil
  ) -> Self? {
    capture(
      position: position, mouse: mouse, selection: ax, sourceWindow: sourceWindow,
      screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
  }

  static func capture(
    position: AIResultPosition, mouse: NSPoint, selection ax: CGRect?, sourceWindow: CGRect?,
    screens: [(frame: NSRect, visible: NSRect)]
  ) -> Self? {
    guard let primary = screens.first else { return nil }
    func appKitBounds(_ rect: CGRect) -> CGRect {
      CGRect(
        x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
    func screen(for bounds: CGRect) -> NSRect? {
      screens.max { lhs, rhs in
        intersectionArea(lhs.frame, bounds) < intersectionArea(rhs.frame, bounds)
      }.flatMap { intersectionArea($0.frame, bounds) > 0 ? $0.visible : nil }
    }
    let selection = ax.map(appKitBounds)
    let selectionScreen = selection.flatMap(screen)
    let mouseScreen = screens.first { $0.frame.contains(mouse) }?.visible ?? primary.visible
    let visible =
      position == .mouse
      ? mouseScreen
      : selectionScreen ?? sourceWindow.map(appKitBounds).flatMap(screen) ?? mouseScreen
    return Self(
      position: position, mouse: mouse, selection: selectionScreen == nil ? nil : selection,
      visible: visible)
  }

  /// AX bounds and pointer positions both use Quartz global coordinates. A drag elsewhere
  /// must not republish the last selection just because it is still exposed by the app.
  static func selectionMatchesDrag(
    bounds: CGRect?, container: CGRect? = nil, from start: CGPoint, to end: CGPoint
  ) -> Bool {
    guard let bounds, !bounds.isEmpty, !bounds.isInfinite else { return false }
    let hitArea = bounds.insetBy(dx: -16, dy: -16)
    let startNear = hitArea.contains(start)
    let endNear = hitArea.contains(end)
    if startNear && endNear { return true }
    // Selection geometry ends at the glyph, but a valid drag can start or end in the margin.
    guard startNear || endNear, let container, !container.isEmpty, !container.isInfinite
    else { return false }
    return container.contains(start) && container.contains(end)
  }

  private static func intersectionArea(_ frame: NSRect, _ bounds: NSRect) -> CGFloat {
    let overlap = frame.intersection(bounds)
    return overlap.isNull ? 0 : overlap.width * overlap.height
  }

  struct Placement: Equatable {
    var frame: NSRect
    var arrowEdge: PopoverArrowEdge? = nil
    /// Distance in SwiftUI local coordinates along `arrowEdge` (from top for horizontal edges,
    /// from leading for vertical edges).
    var arrowOffset: CGFloat = 0
  }

  func place(_ size: NSSize, pointsToSelection: Bool = true, reservingSize: NSSize? = nil)
    -> Placement
  {
    if let userTopLeft {
      let x = clamp(userTopLeft.x, visible.minX, visible.maxX - size.width)
      let y = clamp(userTopLeft.y - size.height, visible.minY, visible.maxY - size.height)
      return Placement(frame: NSRect(origin: NSPoint(x: x, y: y), size: size))
    }
    let margin: CGFloat = 10
    let gap: CGFloat = 6
    let arrowHeight: CGFloat = 9
    let arrowMargin: CGFloat = 30
    let inset = visible.insetBy(dx: margin, dy: margin)
    let selection = position == .selection ? selection : nil
    let reserveWidth = max(size.width, reservingSize?.width ?? size.width)
    let reserveHeight = max(size.height, reservingSize?.height ?? size.height)

    if position == .topCenter
      || (position == .selection && selection == nil && !visible.contains(mouse))
    {
      let x = clamp(visible.midX - size.width / 2, inset.minX, inset.maxX - size.width)
      let y = clamp(inset.maxY - size.height, inset.minY, inset.maxY - size.height)
      return Placement(frame: NSRect(origin: NSPoint(x: x, y: y), size: size))
    }

    guard let selection else {
      var x = mouse.x + 12
      if x + reserveWidth > inset.maxX, mouse.x - 12 - reserveWidth >= inset.minX {
        x = mouse.x - 12 - size.width
      }
      var y = mouse.y - size.height - 12
      if mouse.y - 12 - inset.minY < reserveHeight, inset.maxY - mouse.y > mouse.y - inset.minY {
        y = mouse.y + 12
      }
      x = clamp(x, inset.minX, inset.maxX - size.width)
      y = clamp(y, inset.minY, inset.maxY - size.height)
      return Placement(frame: NSRect(origin: NSPoint(x: x, y: y), size: size))
    }

    guard pointsToSelection else {
      let x = clamp(selection.midX - size.width / 2, inset.minX, inset.maxX - size.width)
      let below = selection.minY - gap - inset.minY
      let above = inset.maxY - (selection.maxY + gap)
      let y =
        below < reserveHeight && above > below
        ? selection.maxY + gap
        : selection.minY - gap - size.height
      return Placement(
        frame: NSRect(
          origin: NSPoint(x: x, y: clamp(y, inset.minY, inset.maxY - size.height)), size: size))
    }

    let leftRoom = selection.minX - gap - inset.minX
    let rightRoom = inset.maxX - (selection.maxX + gap)
    let belowRoom = selection.minY - gap - inset.minY
    let aboveRoom = inset.maxY - (selection.maxY + gap)

    // Side-first placement matching Apple Writing Tools: left of Selection, then right, then
    // below/above. Reserve the maximum answer footprint when picking the edge so loading and
    // answer morph in place without jumping sides.
    if leftRoom >= reserveWidth + arrowHeight || rightRoom >= reserveWidth + arrowHeight {
      let placeLeft = leftRoom >= reserveWidth + arrowHeight
      let outer = NSSize(width: size.width + arrowHeight, height: size.height)
      let x = placeLeft ? selection.minX - gap - outer.width : selection.maxX + gap
      let topAnchor = min(
        inset.maxY,
        max(inset.minY + outer.height, selection.midY + min(outer.height / 2, 44)))
      let y = clamp(topAnchor - outer.height, inset.minY, inset.maxY - outer.height)
      let rawOffset = (y + outer.height) - selection.midY
      let offset = clamp(rawOffset, arrowMargin, outer.height - arrowMargin)
      let clampedX = clamp(x, inset.minX, inset.maxX - outer.width)
      return Placement(
        frame: NSRect(origin: NSPoint(x: clampedX, y: y), size: outer),
        arrowEdge: placeLeft ? .trailing : .leading,
        arrowOffset: offset)
    }

    let outer = NSSize(width: size.width, height: size.height + arrowHeight)
    let placeBelow = belowRoom >= reserveHeight + arrowHeight || belowRoom >= aboveRoom
    let x = clamp(selection.midX - outer.width / 2, inset.minX, inset.maxX - outer.width)
    let y =
      placeBelow
      ? clamp(selection.minY - gap - outer.height, inset.minY, inset.maxY - outer.height)
      : clamp(selection.maxY + gap, inset.minY, inset.maxY - outer.height)
    let offset = clamp(selection.midX - x, arrowMargin, outer.width - arrowMargin)
    return Placement(
      frame: NSRect(origin: NSPoint(x: x, y: y), size: outer),
      arrowEdge: placeBelow ? .top : .bottom,
      arrowOffset: offset)
  }

  private func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
    let hi = max(lower, upper)
    return min(max(value, lower), hi)
  }
}
