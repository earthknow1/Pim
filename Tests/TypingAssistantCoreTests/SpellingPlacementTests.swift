import CoreGraphics
import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

private func makeScene(
  active: [CGRect], caret: CGRect? = nil,
  field: CGRect = CGRect(x: 100, y: 100, width: 500, height: 460),
  window: CGRect = CGRect(x: 100, y: 70, width: 500, height: 490),
  screen: CGRect = CGRect(x: 0, y: 25, width: 1280, height: 775),
  isOneLine: Bool = false
) -> SuggestionScene {
  var scene = SuggestionScene()
  scene.active = active
  scene.first = active.first
  scene.last = active.last
  scene.column = active.map(\.minX).min() ?? field.minX
  scene.caret =
    caret
    ?? active.last.map { CGRect(x: $0.maxX, y: $0.minY, width: 1, height: $0.height) }
  scene.field = field
  scene.window = window
  scene.screen = screen
  scene.isOneLine = isOneLine
  return scene
}

private func assertSafe(
  _ box: CGRect, in scene: SuggestionScene, avoiding: CGRect? = nil
) {
  #expect(scene.screen.contains(box), "box \(box) outside screen \(scene.screen)")
  for obstacle in SuggestionPlacement.guarded(scene) {
    #expect(!SuggestionPlacement.meets(obstacle, box), "box \(box) overlaps guarded \(obstacle)")
  }
  if let avoiding, !avoiding.isEmpty {
    #expect(!SuggestionPlacement.meets(avoiding, box), "box \(box) overlaps avoiding \(avoiding)")
  }
}

@Test func spellingPlacementPrefersAboveAndGrowsUpwardWithoutJitter() throws {
  var placement = SpellingPlacement()
  let row1 = CGRect(x: 105, y: 300, width: 140, height: 20)
  let scene1 = makeScene(active: [row1])
  let onePosition = placement.place(scene1, size: CGSize(width: 240, height: 46), minHeight: 46)
  let one = try #require(onePosition)
  #expect(one.isAbove)
  #expect(one.box.maxY == row1.minY - SpellingPlacement.textGap)
  #expect(one.box.height == 46)
  assertSafe(one.box, in: scene1)

  let typedFurther = makeScene(
    active: [CGRect(x: 105, y: 300, width: 280, height: 20)],
    caret: CGRect(x: 385, y: 300, width: 1, height: 20))
  let steadyPosition = placement.place(
    typedFurther, size: CGSize(width: 240, height: 46), minHeight: 46)
  let steady = try #require(steadyPosition)
  #expect(steady == one)

  let twoRowsPosition = placement.place(
    typedFurther, size: CGSize(width: 260, height: 81), minHeight: 46)
  let twoRows = try #require(twoRowsPosition)
  #expect(twoRows.isAbove)
  #expect(twoRows.box.maxY == one.box.maxY)
  #expect(twoRows.box.minY == one.box.maxY - 81)
  #expect(twoRows.box.minX == one.box.minX)
  assertSafe(twoRows.box, in: typedFurther)

  let wrapped = makeScene(active: [
    CGRect(x: 105, y: 300, width: 480, height: 20),
    CGRect(x: 105, y: 320, width: 120, height: 20),
  ])
  let afterWrapPosition = placement.place(
    wrapped, size: CGSize(width: 260, height: 116), minHeight: 46)
  let afterWrap = try #require(afterWrapPosition)
  #expect(afterWrap.isAbove)
  #expect(afterWrap.box.maxY == one.box.maxY)
  #expect(afterWrap.box.minX == one.box.minX)
  assertSafe(afterWrap.box, in: wrapped)
}

@Test func spellingPlacementClampsExcessHeightAboveForScrollingInsteadOfDropping() throws {
  var placement = SpellingPlacement()
  let row = CGRect(x: 105, y: 136, width: 160, height: 20)
  let scene = makeScene(active: [row])
  let spotPosition = placement.place(scene, size: CGSize(width: 260, height: 151), minHeight: 46)
  let spot = try #require(spotPosition)
  #expect(spot.isAbove)
  #expect(spot.box.minY >= scene.screen.minY + SpellingPlacement.screenEdge)
  #expect(spot.box.maxY == row.minY - SpellingPlacement.textGap)
  #expect(spot.box.height == 95)
  assertSafe(spot.box, in: scene)
}

@Test func spellingPlacementAvoidsLayoutStripAboveBesideAndBelow() throws {
  let row = CGRect(x: 105, y: 240, width: 180, height: 20)
  let scene = makeScene(active: [row])
  let layoutStrip = CGRect(x: 92, y: 206, width: 220, height: 32)
  var stacked = SpellingPlacement()
  let aboveStripPosition = stacked.place(
    scene, size: CGSize(width: 250, height: 81), minHeight: 46, avoiding: layoutStrip)
  let aboveStrip = try #require(aboveStripPosition)
  #expect(aboveStrip.isAbove)
  #expect(aboveStrip.box.maxY <= layoutStrip.minY - SpellingPlacement.avoidanceGap)
  assertSafe(aboveStrip.box, in: scene, avoiding: layoutStrip)

  let nearTopRow = CGRect(x: 105, y: 104, width: 180, height: 20)
  let nearTopScene = makeScene(active: [nearTopRow])
  let highStrip = CGRect(x: 92, y: 64, width: 200, height: 32)
  var beside = SpellingPlacement()
  let sideSpotPosition = beside.place(
    nearTopScene, size: CGSize(width: 240, height: 46), minHeight: 46, avoiding: highStrip)
  let sideSpot = try #require(sideSpotPosition)
  #expect(sideSpot.isAbove)
  #expect(sideSpot.box.minX >= highStrip.maxX + SpellingPlacement.avoidanceGap)
  assertSafe(sideSpot.box, in: nearTopScene, avoiding: highStrip)

  let wideStrip = CGRect(x: 10, y: 50, width: 1260, height: 46)
  var fallback = SpellingPlacement()
  let belowSpotPosition = fallback.place(
    nearTopScene, size: CGSize(width: 240, height: 46), minHeight: 46, avoiding: wideStrip)
  let belowSpot = try #require(belowSpotPosition)
  #expect(!belowSpot.isAbove)
  #expect(belowSpot.box.minY >= nearTopRow.maxY + SpellingPlacement.textGap)
  assertSafe(belowSpot.box, in: nearTopScene, avoiding: wideStrip)
}

@Test func spellingPlacementFallsBackBelowOnlyWhenAboveIsBlocked() throws {
  let topRow = CGRect(x: 108, y: 40, width: 140, height: 20)
  let field = CGRect(x: 100, y: 34, width: 420, height: 32)
  let scene = makeScene(
    active: [topRow], field: field, window: CGRect(x: 100, y: 25, width: 420, height: 60),
    isOneLine: true)
  var placement = SpellingPlacement()
  let belowPosition = placement.place(scene, size: CGSize(width: 250, height: 46), minHeight: 46)
  let below = try #require(belowPosition)
  #expect(!below.isAbove)
  #expect(below.box.minY == topRow.maxY + SpellingPlacement.boxGap)
  assertSafe(below.box, in: scene)

  let bottomRow = CGRect(x: 108, y: 748, width: 160, height: 20)
  let bottomScene = makeScene(
    active: [bottomRow], field: CGRect(x: 100, y: 740, width: 420, height: 36),
    window: CGRect(x: 100, y: 300, width: 420, height: 480), isOneLine: true)
  var composer = SpellingPlacement()
  let aboveComposerPosition = composer.place(
    bottomScene, size: CGSize(width: 250, height: 116), minHeight: 46)
  let aboveComposer = try #require(aboveComposerPosition)
  #expect(aboveComposer.isAbove)
  #expect(aboveComposer.box.maxY == bottomRow.minY - SpellingPlacement.boxGap)
  assertSafe(aboveComposer.box, in: bottomScene)
}

@Test func spellingPlacementHandlesMultiScreenNegativeCoordinatesAndNarrowScreens() throws {
  let secondary = CGRect(x: -1440, y: -900, width: 1440, height: 875)
  let row = CGRect(x: -1435, y: -500, width: 140, height: 20)
  let scene = makeScene(
    active: [row], field: CGRect(x: -1435, y: -600, width: 400, height: 300),
    window: CGRect(x: -1435, y: -630, width: 400, height: 330), screen: secondary)
  var placement = SpellingPlacement()
  let spotPosition = placement.place(scene, size: CGSize(width: 260, height: 81), minHeight: 46)
  let spot = try #require(spotPosition)
  #expect(spot.isAbove)
  #expect(spot.box.minX == secondary.minX + SpellingPlacement.screenEdge)
  assertSafe(spot.box, in: scene)

  let rightMonitor = CGRect(x: 1280, y: 25, width: 640, height: 480)
  let rightRow = CGRect(x: 1800, y: 300, width: 100, height: 20)
  let rightScene = makeScene(
    active: [rightRow], field: CGRect(x: 1500, y: 120, width: 410, height: 320),
    window: CGRect(x: 1500, y: 90, width: 410, height: 350), screen: rightMonitor)
  let movedPosition = placement.place(
    rightScene, size: CGSize(width: 260, height: 46), minHeight: 46)
  let moved = try #require(movedPosition)
  #expect(moved.isAbove)
  #expect(moved.box.maxX <= rightMonitor.maxX - SpellingPlacement.screenEdge)
  assertSafe(moved.box, in: rightScene)

  let narrow = CGRect(x: 0, y: 25, width: 200, height: 300)
  let narrowScene = makeScene(
    active: [CGRect(x: 12, y: 180, width: 160, height: 20)],
    field: CGRect(x: 8, y: 60, width: 184, height: 220),
    window: narrow, screen: narrow)
  var narrowPlacement = SpellingPlacement()
  let clampedPosition = narrowPlacement.place(
    narrowScene, size: CGSize(width: 300, height: 46), minHeight: 46)
  let clamped = try #require(clampedPosition)
  #expect(clamped.box.width == narrow.width - 2 * SpellingPlacement.screenEdge)
  assertSafe(clamped.box, in: narrowScene)

  var tinyPlacement = SpellingPlacement()
  let tinyScene = makeScene(
    active: [CGRect(x: 10, y: 50, width: 80, height: 20)],
    field: CGRect(x: 0, y: 25, width: 100, height: 100),
    window: CGRect(x: 0, y: 25, width: 100, height: 100),
    screen: CGRect(x: 0, y: 25, width: 100, height: 100))
  #expect(
    tinyPlacement.place(tinyScene, size: CGSize(width: 240, height: 46), minHeight: 46) == nil)
}

@Test func spellingPlacementReturnsNilWhenBlockedOrOffscreen() {
  let screen = CGRect(x: 0, y: 25, width: 720, height: 775)
  let lines = (0..<24).map {
    CGRect(x: 8, y: 25 + CGFloat($0) * 32, width: 684, height: 32)
  }
  let fullScene = makeScene(active: lines, field: screen, window: screen, screen: screen)
  var fullPlacement = SpellingPlacement()
  #expect(
    fullPlacement.place(fullScene, size: CGSize(width: 250, height: 46), minHeight: 46) == nil)
  #expect(fullPlacement.spot == nil)

  var scrolledPlacement = SpellingPlacement()
  let visible = makeScene(active: [CGRect(x: 105, y: 200, width: 140, height: 20)])
  #expect(
    scrolledPlacement.place(visible, size: CGSize(width: 240, height: 46), minHeight: 46) != nil)
  let offscreen = makeScene(active: [CGRect(x: 105, y: -200, width: 140, height: 20)])
  #expect(
    scrolledPlacement.place(offscreen, size: CGSize(width: 240, height: 46), minHeight: 46) == nil)
  #expect(scrolledPlacement.spot == nil)

  #expect(
    scrolledPlacement.place(SuggestionScene(), size: CGSize(width: 240, height: 46), minHeight: 46)
      == nil)
}

@Test @MainActor func spellingPanelModelGuardsStaleDoubleAndReadOnlyActionsAndClearsText() {
  let model = SpellingPanelModel()
  var clock = ContinuousClock.now
  model.now = { clock }
  var received: [(SpellingRow.ID, SpellingAction)] = []
  model.onAction = { received.append(($0, $1)) }

  let first = SpellingRow(id: UUID(), typed: "พรุ้งนี้", replacement: "พรุ่งนี้")
  let second = SpellingRow(id: UUID(), typed: "พรุ้งนี้", replacement: "พรุ่งนี้")
  model.update(rows: [first, second], writable: true, isScrollable: false)
  #expect(model.rows == [first, second])

  model.trigger(second.id, .apply)
  model.trigger(second.id, .apply)
  model.trigger(second.id, .dismiss)
  #expect(received.count == 1)
  #expect(received.first?.0 == second.id && received.first?.1 == .apply)

  clock += .milliseconds(600)
  #expect(!model.isPending(second.id))

  model.update(rows: [first], writable: true, isScrollable: false)
  model.trigger(second.id, .apply)
  #expect(received.count == 1)

  model.update(rows: [first], writable: false, isScrollable: false)
  model.trigger(first.id, .apply)
  #expect(received.count == 1)
  model.trigger(first.id, .dismiss)
  #expect(received.count == 2)
  #expect(received.last?.0 == first.id && received.last?.1 == .dismiss)

  model.clear()
  #expect(model.rows.isEmpty && model.pendingUntil.isEmpty)
  model.trigger(first.id, .dismiss)
  #expect(received.count == 2)
}

@Test @MainActor func spellingPanelMetricsScalesRowsAndCapsVisibleHeightForScrolling() {
  let rows = (0..<6).map { index in
    SpellingRow(id: UUID(), typed: "พรุ้งนี้\(index)", replacement: "พรุ่งนี้\(index)")
  }
  let one = SpellingPanelMetrics.desiredSize(
    for: Array(rows.prefix(1)), writable: true)
  let two = SpellingPanelMetrics.desiredSize(
    for: Array(rows.prefix(2)), writable: true)
  let four = SpellingPanelMetrics.desiredSize(
    for: Array(rows.prefix(4)), writable: true)
  let six = SpellingPanelMetrics.desiredSize(
    for: rows, writable: true)

  #expect(one.width >= SpellingPanelMetrics.minWidth && one.width <= SpellingPanelMetrics.maxWidth)
  #expect(one.height == SpellingPanelMetrics.singleRowHeight)
  #expect(two.height > one.height)
  #expect(four.height > two.height)
  #expect(six.height == four.height)
  #expect(SpellingPanelMetrics.contentHeight(for: rows.count) > six.height)
}
