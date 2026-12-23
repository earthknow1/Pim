import AppKit
import Testing

@testable import TypingAssistant

@MainActor private func mouseEvent(
  _ type: NSEvent.EventType, at point: CGPoint, flags: NSEvent.ModifierFlags = []
) throws -> NSEvent {
  try #require(
    NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: flags, timestamp: 0, windowNumber: 0,
      context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
}

@Test @MainActor func dragGeometrySupportsReverseDragsAndClampsPreviewAndCommitToDisplay() throws {
  let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
  var drag = try #require(RegionDrag(at: CGPoint(x: 320, y: 220), in: bounds))
  drag.move(to: CGPoint(x: 80, y: 60), square: false, centered: false, panning: false)
  #expect(drag.rect == CGRect(x: 80, y: 60, width: 240, height: 160))

  drag.move(to: CGPoint(x: -50, y: 500), square: false, centered: false, panning: false)
  #expect(drag.rect == CGRect(x: 0, y: 220, width: 320, height: 80))

  let outside = try #require(RegionDrag(at: CGPoint(x: -20, y: 400), in: bounds))
  #expect(outside.rect == CGRect(x: 0, y: 300, width: 0, height: 0))
}

@Test @MainActor func dragGeometryAppliesShiftSquareAndOptionCenterOut() throws {
  let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
  var drag = try #require(RegionDrag(at: CGPoint(x: 200, y: 150), in: bounds))
  drag.move(to: CGPoint(x: 260, y: 180), square: true, centered: false, panning: false)
  #expect(drag.rect == CGRect(x: 200, y: 150, width: 60, height: 60))

  drag.move(to: CGPoint(x: 140, y: 120), square: true, centered: false, panning: false)
  #expect(drag.rect == CGRect(x: 140, y: 90, width: 60, height: 60))

  drag.move(to: CGPoint(x: 260, y: 180), square: false, centered: true, panning: false)
  #expect(drag.rect == CGRect(x: 140, y: 120, width: 120, height: 60))

  drag.move(to: CGPoint(x: 260, y: 180), square: true, centered: true, panning: false)
  #expect(drag.rect == CGRect(x: 140, y: 90, width: 120, height: 120))

  drag.move(to: CGPoint(x: 380, y: 180), square: false, centered: true, panning: false)
  #expect(drag.rect == CGRect(x: 20, y: 120, width: 360, height: 60))
}

@Test @MainActor func dragGeometryPansDuringDragWithoutJumpOnReleaseAndClampsWithinDisplay() throws
{
  let bounds = CGRect(x: 0, y: 0, width: 260, height: 220)
  var drag = try #require(RegionDrag(at: CGPoint(x: 100, y: 100), in: bounds))
  drag.move(to: CGPoint(x: 200, y: 150), square: false, centered: false, panning: false)
  #expect(drag.rect == CGRect(x: 100, y: 100, width: 100, height: 50))

  drag.move(to: CGPoint(x: 230, y: 170), square: false, centered: false, panning: true)
  #expect(drag.rect == CGRect(x: 130, y: 120, width: 100, height: 50))

  drag.move(to: CGPoint(x: 230, y: 170), square: false, centered: false, panning: false)
  #expect(drag.rect == CGRect(x: 130, y: 120, width: 100, height: 50))

  drag.move(to: CGPoint(x: 240, y: 170), square: false, centered: false, panning: false)
  #expect(drag.rect == CGRect(x: 130, y: 120, width: 110, height: 50))

  drag.move(to: CGPoint(x: 400, y: 400), square: false, centered: false, panning: true)
  #expect(drag.rect == CGRect(x: 150, y: 170, width: 110, height: 50))

  drag.move(to: CGPoint(x: 400, y: 400), square: false, centered: false, panning: false)
  #expect(drag.rect == CGRect(x: 150, y: 170, width: 110, height: 50))
}

@Test @MainActor func copyOverlayPansOnSpaceAndCommitsThePreviewedRectangle() throws {
  let overlay = RegionOverlay(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
  overlay.copiesText = true
  var calls: [(CGPoint?, CGPoint?)] = []
  overlay.finish = { calls.append(($0, $1)) }
  var panning = false
  overlay.isPanning = { panning }

  overlay.mouseDown(with: try mouseEvent(.leftMouseDown, at: CGPoint(x: 100, y: 80)))
  overlay.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: CGPoint(x: 220, y: 160)))
  #expect(overlay.selectionRect == CGRect(x: 100, y: 80, width: 120, height: 80))

  panning = true
  overlay.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: CGPoint(x: 260, y: 190)))
  #expect(overlay.selectionRect == CGRect(x: 140, y: 110, width: 120, height: 80))

  panning = false
  overlay.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: CGPoint(x: 260, y: 190)))
  #expect(overlay.selectionRect == CGRect(x: 140, y: 110, width: 120, height: 80))

  overlay.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: CGPoint(x: 270, y: 190)))
  #expect(overlay.selectionRect == CGRect(x: 140, y: 110, width: 130, height: 80))

  overlay.mouseUp(with: try mouseEvent(.leftMouseUp, at: CGPoint(x: 270, y: 190)))
  let call = try #require(calls.first)
  #expect(calls.count == 1)
  #expect(call.0 == CGPoint(x: 140, y: 110) && call.1 == CGPoint(x: 270, y: 190))
  #expect(overlay.selectionRect == nil)
}

@Test @MainActor func copyOverlayClampsDragAndModifiersToTheDisplayAndCancelsOnRightClick() throws {
  let overlay = RegionOverlay(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
  overlay.copiesText = true
  var calls: [(CGPoint?, CGPoint?)] = []
  overlay.finish = { calls.append(($0, $1)) }

  overlay.mouseDown(with: try mouseEvent(.leftMouseDown, at: CGPoint(x: 380, y: 280)))
  overlay.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: CGPoint(x: 500, y: -40)))
  #expect(overlay.selectionRect == CGRect(x: 380, y: 0, width: 20, height: 280))
  overlay.mouseUp(with: try mouseEvent(.leftMouseUp, at: CGPoint(x: 500, y: -40)))
  let call = try #require(calls.first)
  #expect(calls.count == 1)
  #expect(call.0 == CGPoint(x: 380, y: 0) && call.1 == CGPoint(x: 400, y: 280))

  overlay.mouseDown(with: try mouseEvent(.leftMouseDown, at: CGPoint(x: 200, y: 150)))
  overlay.mouseDragged(
    with: try mouseEvent(.leftMouseDragged, at: CGPoint(x: 260, y: 180), flags: .shift))
  #expect(overlay.selectionRect == CGRect(x: 200, y: 150, width: 60, height: 60))
  overlay.mouseDragged(
    with: try mouseEvent(.leftMouseDragged, at: CGPoint(x: 260, y: 180), flags: [.shift, .option])
  )
  #expect(overlay.selectionRect == CGRect(x: 140, y: 90, width: 120, height: 120))
  overlay.rightMouseDown(with: try mouseEvent(.rightMouseDown, at: CGPoint(x: 260, y: 180)))
  #expect(calls.count == 2)
  #expect(calls.last?.0 == nil && calls.last?.1 == nil)
  #expect(overlay.selectionRect == nil)

  overlay.mouseUp(with: try mouseEvent(.leftMouseUp, at: CGPoint(x: 260, y: 180)))
  #expect(calls.count == 2)
}

@Test(arguments: [NSEvent.ModifierFlags.shift, .option]) @MainActor
func copyOverlayCommitsThePreviewWhenReleasingModifiersBeyondTheDisplay(
  modifier: NSEvent.ModifierFlags
) throws {
  let overlay = RegionOverlay(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
  overlay.copiesText = true
  var start: CGPoint?
  var end: CGPoint?
  overlay.finish = {
    start = $0
    end = $1
  }
  let outside = CGPoint(x: 450, y: 190)
  overlay.mouseDown(with: try mouseEvent(.leftMouseDown, at: CGPoint(x: 200, y: 150)))
  overlay.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: outside, flags: modifier))
  let preview = try #require(overlay.selectionRect)
  overlay.mouseUp(with: try mouseEvent(.leftMouseUp, at: outside))
  #expect(start == preview.origin)
  #expect(end == CGPoint(x: preview.maxX, y: preview.maxY))
}

@Test @MainActor func translationOverlayKeepsDragEndpointsAndIgnoresPanningAndModifiers()
  throws
{
  let overlay = RegionOverlay(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
  #expect(!overlay.copiesText)
  var calls: [(CGPoint?, CGPoint?)] = []
  overlay.finish = { calls.append(($0, $1)) }
  overlay.isPanning = { true }

  overlay.mouseDown(with: try mouseEvent(.leftMouseDown, at: CGPoint(x: 120, y: 80)))
  overlay.mouseDragged(
    with: try mouseEvent(.leftMouseDragged, at: CGPoint(x: 20, y: 300), flags: [.shift, .option]))
  overlay.mouseUp(
    with: try mouseEvent(.leftMouseUp, at: CGPoint(x: 10, y: 350), flags: [.shift, .option]))
  let call = try #require(calls.first)
  #expect(calls.count == 1)
  #expect(call.0 == CGPoint(x: 120, y: 80) && call.1 == CGPoint(x: 10, y: 350))
  #expect(overlay.selectionRect == nil)

  overlay.rightMouseDown(with: try mouseEvent(.rightMouseDown, at: CGPoint(x: 10, y: 10)))
  #expect(calls.count == 2)
  #expect(calls.last?.0 == nil && calls.last?.1 == nil)
}

@Test @MainActor func pixelBadgeUsesBackingScaleInsetsClearanceAndFlipsAbove() {
  let pixels = RegionOverlay.pixelSize(
    for: CGRect(x: 0, y: 0, width: 529, height: 151), scale: 2)
  #expect(pixels.width == 1058 && pixels.height == 302)
  let fractional = RegionOverlay.pixelSize(
    for: CGRect(x: 0, y: 0, width: 10.25, height: 5.5), scale: 2)
  #expect(fractional.width == 21 && fractional.height == 11)

  let bounds = CGRect(x: 0, y: 0, width: 500, height: 400)
  let text = CGSize(width: 64, height: 14)
  let below = RegionOverlay.badgeFrame(
    textSize: text, selection: CGRect(x: 100, y: 100, width: 200, height: 80), bounds: bounds)
  #expect(below == CGRect(x: 161, y: 73, width: 78, height: 20))

  let above = RegionOverlay.badgeFrame(
    textSize: text, selection: CGRect(x: 100, y: 2, width: 200, height: 40), bounds: bounds)
  #expect(above == CGRect(x: 161, y: 49, width: 78, height: 20))

  let left = RegionOverlay.badgeFrame(
    textSize: text, selection: CGRect(x: 2, y: 100, width: 20, height: 40), bounds: bounds)
  #expect(left.minX == 6)
  let right = RegionOverlay.badgeFrame(
    textSize: text, selection: CGRect(x: 480, y: 100, width: 18, height: 40), bounds: bounds)
  #expect(right.maxX == 494)
}

@Test func panningACenteredRegionNearTheEdgeKeepsItsSizeAndSquare() throws {
  let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
  var drag = try #require(RegionDrag(at: CGPoint(x: 10, y: 45), in: bounds))
  drag.move(to: CGPoint(x: 30, y: 70), square: false, centered: true, panning: false)
  let before = drag.rect
  drag.move(to: CGPoint(x: 50, y: 70), square: false, centered: true, panning: true)
  #expect(drag.rect == before.offsetBy(dx: 20, dy: 0))
  drag.move(to: CGPoint(x: 50, y: 70), square: false, centered: true, panning: false)
  #expect(drag.rect == before.offsetBy(dx: 20, dy: 0))
  var square = try #require(RegionDrag(at: CGPoint(x: 195, y: 90), in: bounds))
  square.move(to: CGPoint(x: 200, y: 18), square: true, centered: false, panning: false)
  #expect(square.rect.width == 5 && square.rect.height == 5)
  square.move(to: CGPoint(x: 170, y: 25), square: true, centered: false, panning: true)
  #expect(square.rect.width == 5 && square.rect.height == 5)
}

@Test func changingOptionDuringSpacePanDoesNotResizeTheRectangle() throws {
  var drag = try #require(
    RegionDrag(at: CGPoint(x: 50, y: 50), in: CGRect(x: 0, y: 0, width: 400, height: 300)))
  drag.move(to: CGPoint(x: 150, y: 100), square: false, centered: false, panning: false)
  let initial = drag.rect
  drag.move(to: CGPoint(x: 170, y: 115), square: false, centered: true, panning: true)
  #expect(drag.rect == initial.offsetBy(dx: 20, dy: 15))
}
