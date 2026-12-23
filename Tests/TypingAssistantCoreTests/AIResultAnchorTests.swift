import AppKit
import Testing

@testable import TypingAssistant

@Test(arguments: [AIResultPosition.topCenter, .selection, .mouse])
func aiResultUsesTheFocusedWindowDisplayWhenSelectionHasNoBounds(position: AIResultPosition) throws
{
  let lower = NSRect(x: 0, y: 0, width: 1512, height: 982)
  let upper = NSRect(x: -246, y: 982, width: 1920, height: 1080)
  let upperVisible = upper.insetBy(dx: 0, dy: 22)
  let sourceWindow = CGRect(x: -80, y: -920, width: 940, height: 760)
  let anchor = try #require(
    AIResultAnchor.capture(
      position: position, mouse: NSPoint(x: 50, y: 500), selection: nil,
      sourceWindow: sourceWindow, screens: [(lower, lower), (upper, upperVisible)]))
  let placement = anchor.place(NSSize(width: 380, height: 160))
  let display = position == .mouse ? lower : upperVisible
  #expect(display.contains(placement.frame))
  #expect(placement.arrowEdge == nil)
  if position != .mouse { #expect(placement.frame.midX == upperVisible.midX) }
}

@Test func aiResultPrefersSideFirstPlacementMatchingWritingTools() throws {
  let visible = NSRect(x: 0, y: 0, width: 1400, height: 900)

  // Room on the left -> places left of selection with trailing arrow.
  let leftAnchor = AIResultAnchor(
    position: .selection, mouse: .zero,
    selection: CGRect(x: 620, y: 440, width: 220, height: 22), visible: visible)
  let leftPlacement = leftAnchor.place(NSSize(width: 380, height: 140))
  #expect(leftPlacement.arrowEdge == .trailing)
  #expect(leftPlacement.frame.maxX < 620)
  #expect(visible.contains(leftPlacement.frame))

  // Narrow left edge -> places right of selection with leading arrow.
  let rightAnchor = AIResultAnchor(
    position: .selection, mouse: .zero,
    selection: CGRect(x: 40, y: 440, width: 220, height: 22), visible: visible)
  let rightPlacement = rightAnchor.place(NSSize(width: 380, height: 140))
  #expect(rightPlacement.arrowEdge == .leading)
  #expect(rightPlacement.frame.minX > 260)
  #expect(visible.contains(rightPlacement.frame))

  // Narrow on both sides -> falls back below selection with top arrow.
  let wideSelectionAnchor = AIResultAnchor(
    position: .selection, mouse: .zero,
    selection: CGRect(x: 150, y: 500, width: 1100, height: 22), visible: visible)
  let belowPlacement = wideSelectionAnchor.place(NSSize(width: 380, height: 140))
  #expect(belowPlacement.arrowEdge == .top)
  #expect(belowPlacement.frame.maxY < 500)
  #expect(visible.contains(belowPlacement.frame))

  // Narrow on both sides and near screen bottom -> flips above selection with bottom arrow.
  let lowWideAnchor = AIResultAnchor(
    position: .selection, mouse: .zero,
    selection: CGRect(x: 150, y: 40, width: 1100, height: 22), visible: visible)
  let abovePlacement = lowWideAnchor.place(NSSize(width: 380, height: 140))
  #expect(abovePlacement.arrowEdge == .bottom)
  #expect(abovePlacement.frame.minY > 62)
  #expect(visible.contains(abovePlacement.frame))
}

@Test func aiResultPrefersPublishedSelectionBoundsOverTheFocusedWindowDisplay() throws {
  let lower = NSRect(x: 0, y: 0, width: 1512, height: 982)
  let upper = NSRect(x: -246, y: 982, width: 1920, height: 1080)
  let anchor = try #require(
    AIResultAnchor.capture(
      position: .selection, mouse: .zero, selection: CGRect(x: 80, y: -500, width: 60, height: 20),
      sourceWindow: CGRect(x: 35, y: 15, width: 900, height: 760),
      screens: [(lower, lower), (upper, upper)]))
  let placement = anchor.place(NSSize(width: 380, height: 160))
  #expect(upper.contains(placement.frame))
  #expect(placement.arrowEdge != nil)
}

@Test func progressAndLongAnswerStayOnTheSameSideAndKeepHeaderStable() {
  let visible = CGRect(x: 0, y: 0, width: 1200, height: 800)
  let selectionAnchor = AIResultAnchor(
    position: .selection, mouse: CGPoint(x: 300, y: 500),
    selection: CGRect(x: 540, y: 500, width: 160, height: 24),
    visible: visible)
  let reserved = NSSize(width: 380, height: 390)
  let loading = selectionAnchor.place(NSSize(width: 380, height: 125), reservingSize: reserved)
  let answer = selectionAnchor.place(NSSize(width: 380, height: 350), reservingSize: reserved)
  #expect(loading.arrowEdge == .trailing)
  #expect(answer.arrowEdge == .trailing)
  #expect(loading.frame.maxX == answer.frame.maxX)
  #expect(loading.frame.maxY == answer.frame.maxY)

  let mouseAnchor = AIResultAnchor(
    position: .mouse, mouse: CGPoint(x: 300, y: 190),
    selection: CGRect(x: 280, y: 180, width: 40, height: 20),
    visible: CGRect(x: 0, y: 0, width: 1000, height: 800))
  let mouseLoading = mouseAnchor.place(NSSize(width: 380, height: 125), reservingSize: reserved)
  let mouseAnswer = mouseAnchor.place(NSSize(width: 380, height: 350), reservingSize: reserved)
  #expect(mouseLoading.frame.minY == mouseAnswer.frame.minY)
  #expect(mouseLoading.frame.minY > 190)
}

@Test func selectionBadgeCorrelatesAXSelectionWithDrag() {
  let selected = CGRect(x: 1900, y: 135, width: 155, height: 41)
  let start = CGPoint(x: 1920, y: 144)
  let end = CGPoint(x: 2060, y: 175)
  #expect(AIResultAnchor.selectionMatchesDrag(bounds: selected, from: start, to: end))
  #expect(AIResultAnchor.selectionMatchesDrag(bounds: selected, from: end, to: start))
  #expect(!AIResultAnchor.selectionMatchesDrag(bounds: nil, from: start, to: end))
  #expect(!AIResultAnchor.selectionMatchesDrag(bounds: .zero, from: start, to: end))
  #expect(!AIResultAnchor.selectionMatchesDrag(bounds: .infinite, from: start, to: end))
  // A button or scrollbar can leave an old selection behind, including on another screen.
  #expect(
    !AIResultAnchor.selectionMatchesDrag(
      bounds: selected, from: CGPoint(x: 50, y: 120), to: end))
  #expect(
    !AIResultAnchor.selectionMatchesDrag(
      bounds: selected, from: start, to: CGPoint(x: 2280, y: 160)))
}

@Test func selectionBadgeAllowsWhitespaceInTheSameTextContainer() {
  let selected = CGRect(x: 100, y: 100, width: 150, height: 20)
  let container = CGRect(x: 50, y: 50, width: 440, height: 100)
  let text = CGPoint(x: 105, y: 110)
  let whitespace = CGPoint(x: 425, y: 110)
  let otherControl = CGPoint(x: 540, y: 110)
  #expect(
    AIResultAnchor.selectionMatchesDrag(
      bounds: selected, container: container, from: text, to: whitespace))
  #expect(
    AIResultAnchor.selectionMatchesDrag(
      bounds: selected, container: container, from: whitespace, to: text))
  #expect(
    !AIResultAnchor.selectionMatchesDrag(
      bounds: selected, container: container, from: text, to: otherControl))
  #expect(
    !AIResultAnchor.selectionMatchesDrag(
      bounds: selected, container: container, from: whitespace, to: CGPoint(x: 370, y: 110)))
}

@Test func selectionBadgePlacementFollowsReleaseAndStaysOnItsScreen() throws {
  let primary = CGRect(x: 0, y: 0, width: 1000, height: 800)
  let second = CGRect(x: 1000, y: -100, width: 800, height: 700)
  let selection = CGRect(x: 140, y: 250, width: 400, height: 80)
  let ends = [CGPoint(x: 175, y: 510), CGPoint(x: 515, y: 480), CGPoint(x: 1796, y: -95)]
  for (i, end) in ends.enumerated() {
    let anchor = try #require(
      AIResultAnchor.capture(
        position: .mouse, mouse: end, selection: selection, sourceWindow: nil,
        screens: [(primary, primary), (second, second)]))
    let frame = anchor.place(CGSize(width: 26, height: 26)).frame
    #expect((i == 2 ? second : primary).contains(frame))
    #expect(!frame.contains(end))
    #expect(hypot(frame.midX - end.x, frame.midY - end.y) < 48)
  }
}

@Test(arguments: AIResultPosition.allCases)
func draggedPanelsKeepTheirDisplayWithoutChangingTheSelection(position: AIResultPosition) {
  let first = NSRect(x: 0, y: 0, width: 1200, height: 800)
  let second = NSRect(x: -1440, y: 22, width: 1440, height: 878)
  let original = AIResultAnchor(
    position: position, mouse: .init(x: 640, y: 600),
    selection: NSRect(x: 500, y: 560, width: 215, height: 16), visible: first)
  let moved = original.moved(
    to: NSRect(x: -960, y: 480, width: 388, height: 270), visible: second)
  #expect(moved.selection == original.selection)
  #expect(moved.visible == second)
  for height in [130, 152, 220, 270, 390, 460] {
    let size = NSSize(width: 388, height: height)
    let placement = moved.place(size)
    #expect(placement.frame.minX == -960 && placement.frame.maxY == 750)
    #expect(placement.arrowEdge == nil)
    #expect(first.contains(original.place(size).frame))
  }
  let edge = moved.moved(to: NSRect(x: -50, y: 30, width: 380, height: 110), visible: second)
  let clamped = edge.place(NSSize(width: 388, height: 390)).frame
  #expect(clamped.maxX == second.maxX && clamped.minY == second.minY)
}
