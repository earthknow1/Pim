import AppKit
import Testing

@testable import TypingAssistant

@Test @MainActor func spellingPanelConsumesTheRestOfADoubleClickAfterHiding() throws {
  let desk = PretendDesk()
  defer { desk.clear() }
  let monitor = desk.monitor
  monitor.spellingBox = CGRect(x: 20, y: 40, width: 270, height: 80)
  func click(_ count: Int64, _ now: ContinuousClock.Instant, _ point: CGPoint) throws -> [Bool] {
    try [CGEventType.leftMouseDown, .leftMouseUp].map { type in
      let event = try #require(
        CGEvent(
          mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
      event.setIntegerValueField(.mouseEventClickState, value: count)
      return monitor.handle(type, event, now: now) != nil
    }
  }
  let point = CGPoint(x: 145, y: 70)
  let now = ContinuousClock.now
  #expect(try click(1, now, point) == [true, true])
  monitor.spellingBox = nil
  #expect(try click(2, now + .milliseconds(40), point) == [false, false])
  #expect(try click(2, now + .milliseconds(60), CGPoint(x: 90, y: 120)) == [true, true])
  #expect(try click(1, now + .seconds(2), point) == [true, true])
}

@Test @MainActor func spellingPanelDoesNotInterruptTypingWhenClickedOrScrolled() async throws {
  let desk = PretendDesk()
  defer { desk.clear() }
  await desk.turnOn()
  desk.type("cat")
  await desk.settle()
  let panel = CGRect(x: 20, y: 40, width: 270, height: 80)
  let inside = CGPoint(x: panel.midX, y: panel.midY)
  let outside = CGPoint(x: panel.midX, y: panel.maxY + 10)
  desk.monitor.spellingBox = panel
  var events: [InputMonitor.KeyNews] = []
  desk.monitor.onKeyNews = { events.append($0) }
  let scroll = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
  desk.mouse(.leftMouseDown, at: inside)
  desk.mouse(.leftMouseUp, at: inside)
  #expect(desk.monitor.handle(.scrollWheel, scroll, scrollPointer: inside) != nil)
  await drainInputQueue()
  #expect(events.isEmpty && desk.letters == 3)

  _ = desk.monitor.handle(.scrollWheel, scroll, scrollPointer: outside)
  await drainInputQueue()
  #expect(events == [.init(hasScrolled: true)])
  desk.mouse(.leftMouseDown, at: outside)
  await drainInputQueue()
  #expect(events.last?.isInterrupted == true && desk.letters == 0)
}
