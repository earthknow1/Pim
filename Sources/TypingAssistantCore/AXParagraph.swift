import ApplicationServices
import Foundation

/// Chromium's indexed text can omit paragraph separators. Text Marker boundaries still know
/// the paragraph: use only its length to bound the existing range read, never the whole value.
@MainActor public enum AXParagraph {
  private typealias CopyStart = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
  private typealias RangeTypeID = @convention(c) () -> CFTypeID
  private static let functions: (CopyStart, RangeTypeID)? = {
    guard let handle = dlopen(nil, RTLD_LAZY),
      let copy = dlsym(handle, "AXTextMarkerRangeCopyStartMarker"),
      let type = dlsym(handle, "AXTextMarkerRangeGetTypeID")
    else { return nil }
    return (unsafeBitCast(copy, to: CopyStart.self), unsafeBitCast(type, to: RangeTypeID.self))
  }()

  public static func start(in element: AXUIElement, caret: Int) -> Int? {
    guard caret > 0, let (copyStart, rangeTypeID) = functions,
      let selected = element.attribute("AXSelectedTextMarkerRange").value,
      CFGetTypeID(selected) == rangeTypeID(),
      let marker = copyStart(selected)?.takeRetainedValue(),
      let start = element.parameterizedAttribute(
        "AXPreviousParagraphStartTextMarkerForTextMarker", marker
      ).value,
      let range = element.parameterizedAttribute(
        "AXTextMarkerRangeForUnorderedTextMarkers", [start, marker] as CFArray
      ).value,
      let length = element.parameterizedAttribute("AXLengthForTextMarkerRange", range).value
        as? NSNumber
    else { return nil }
    return offset(caret: caret, paragraphLength: length.intValue)
  }

  static func offset(caret: Int, paragraphLength: Int) -> Int? {
    guard (0...caret).contains(paragraphLength) else { return nil }
    return caret - paragraphLength
  }
}
