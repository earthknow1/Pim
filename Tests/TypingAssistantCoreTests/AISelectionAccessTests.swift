import ApplicationServices
import Foundation
import Testing

@testable import TypingAssistantCore

@Test @MainActor func readOnlySelectionOriginTracksDocumentFocusWindowAndLocation() {
  let document = AXUIElementCreateApplication(999_991)
  let other = AXUIElementCreateApplication(999_992)
  let first = AXTextMarkerCreate(nil, [1], 1)
  let second = AXTextMarkerCreate(nil, [2], 1)
  let third = AXTextMarkerCreate(nil, [3], 1)
  let marker = AXTextMarkerRangeCreate(nil, first, second)
  func origin(
    focus: AXUIElement? = nil, window: AXUIElement? = nil, range: NSRange? = nil,
    marker: AXTextMarkerRange? = nil
  ) -> AccessibilityText.AISelectionOrigin {
    .init(element: document, focus: focus, window: window, range: range, marker: marker)
  }
  #expect(origin(focus: document) != origin(focus: other))
  #expect(origin(window: document) != origin(window: other))
  #expect(
    origin(range: NSRange(location: 0, length: 4)) != origin(range: NSRange(location: 5, length: 4))
  )
  #expect(origin(marker: marker) == origin(marker: marker))
  #expect(origin(marker: marker) != origin(marker: AXTextMarkerRangeCreate(nil, second, third)))
}

@Test @MainActor func readOnlySelectionMarkerIsCapturedWhenSelectedTextIsAvailable() {
  let first = AXTextMarkerCreate(nil, [1], 1)
  let second = AXTextMarkerCreate(nil, [2], 1)
  let third = AXTextMarkerCreate(nil, [3], 1)
  let firstMarker = AXTextMarkerRangeCreate(nil, first, second)
  let secondMarker = AXTextMarkerRangeCreate(nil, second, third)
  func read(_ marker: CFTypeRef) -> (text: String?, marker: CFTypeRef?) {
    AccessibilityText.aiSelectionRead(
      range: nil, document: true,
      readRange: { _ in nil },
      readMarker: { marker },
      readMarkerText: { _ in "same" },
      readSelectedText: { "same" })
  }
  let observed = read(firstMarker)
  let moved = read(secondMarker)
  #expect(observed.text == "same" && moved.text == "same")
  #expect(observed.marker.map { CFEqual($0, firstMarker) } == true)
  #expect(moved.marker.map { CFEqual($0, secondMarker) } == true)
  #expect(
    observed.marker.map { first in moved.marker.map { CFEqual(first, $0) } ?? false } != true)
  let markerOnly = AccessibilityText.aiSelectionRead(
    range: nil, document: true,
    readRange: { _ in nil },
    readMarker: { firstMarker },
    readMarkerText: { _ in "same" },
    readSelectedText: { nil })
  #expect(markerOnly.text == "same")
  #expect(markerOnly.marker.map { CFEqual($0, firstMarker) } == true)
  var markerReads = 0
  let collapsed = AccessibilityText.aiSelectionRead(
    range: NSRange(location: 2, length: 0), document: false,
    readRange: { _ in nil },
    readMarker: {
      markerReads += 1
      return firstMarker
    },
    readMarkerText: { _ in "same" },
    readSelectedText: { "same" })
  #expect(collapsed.text == nil && collapsed.marker == nil && markerReads == 0)
}

@Test @MainActor func aiSelectionReadsTheIndexedRangeOrMatchingSelectedText() {
  let range = NSRange(location: 10, length: 4)
  #expect(
    AccessibilityText.aiSelectedText(
      range: range, document: false,
      readRange: { $0 == range ? "word" : nil }, readMarkerRange: { nil },
      readSelectedText: { "prefer the indexed range" }) == "word")
  #expect(
    AccessibilityText.aiSelectedText(
      range: range, document: false, readRange: { _ in nil }, readMarkerRange: { nil },
      readSelectedText: { "word" }) == "word")
  #expect(
    AccessibilityText.aiSelectedText(
      range: range, document: false, readRange: { _ in nil }, readMarkerRange: { nil },
      readSelectedText: { "the entire line" }) == nil)
}

@Test @MainActor func aiSelectionReadsDocumentMarkersEvenWhenTheIndexedRangeIsUnavailable() {
  for range in [nil, NSRange(location: 0, length: 0)] {
    #expect(
      AccessibilityText.aiSelectedText(
        range: range, document: true, readRange: { _ in nil },
        readMarkerRange: { "across inline elements" }, readSelectedText: { nil })
        == "across inline elements")
  }
}

@Test @MainActor func collapsedOrOversizedEditorSelectionNeverRequestsText() {
  for range in [NSRange(location: 0, length: 0), NSRange(location: 8, length: 16_385)] {
    var reads = 0
    func text() -> String? {
      reads += 1
      return "the entire line"
    }
    #expect(
      AccessibilityText.aiSelectedText(
        range: range, document: false, readRange: { _ in text() }, readMarkerRange: text,
        readSelectedText: text) == nil)
    #expect(reads == 0)
  }
}

@Test @MainActor func chromiumSelectionRetriesOnlyEmptyBoundsWithReversedMarkers() {
  let first = AXTextMarkerCreate(nil, [1], 1)
  let last = AXTextMarkerCreate(nil, [2], 1)
  let forward = AXTextMarkerRangeCreate(nil, first, last)
  let backward = AXTextMarkerRangeCreate(nil, last, first)
  let expected = CGRect(x: -103, y: -814, width: 535, height: 124)
  var calls = 0
  func measure(_ marker: CFTypeRef) -> CGRect {
    calls += 1
    return CFEqual(marker, forward) ? expected : .zero
  }
  #expect(AccessibilityText.selectionMarkerBounds(forward, read: measure) == expected)
  #expect(calls == 1)
  #expect(AccessibilityText.selectionMarkerBounds(backward, read: measure) == expected)
  #expect(calls == 3)
  let caret = AXTextMarkerRangeCreate(nil, first, first)
  #expect(AccessibilityText.selectionMarkerBounds(caret, read: measure) == nil)
  #expect(calls == 4)
  #expect(AccessibilityText.selectionMarkerBounds(backward, read: { _ in .zero }) == nil)
}
