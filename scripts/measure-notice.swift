// Read-only metadata capture while a synthetic practice or TextEdit fixture has focus.
// Usage: swift scripts/measure-notice.swift > notice-geometry.json
import AppKit
import ApplicationServices

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
    return nil
  }
  return value
}
func rectangle(_ value: CFTypeRef?) -> CGRect? {
  guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
  var rect = CGRect.zero
  return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgRect, &rect) ? rect : nil
}
func json(_ rect: CGRect?) -> Any {
  guard let rect else { return NSNull() }
  return ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
}
var output: [String: Any] = [
  "coordinateSystem": "AX top-left", "accessibilityTrusted": AXIsProcessTrusted(),
]
if let app = NSWorkspace.shared.frontmostApplication {
  output["bundleIdentifier"] = app.bundleIdentifier ?? ""
}
let frontmost = NSWorkspace.shared.frontmostApplication
let focusedApp = frontmost.map { AXUIElementCreateApplication($0.processIdentifier) }
if let focusedApp,
  let raw = attribute(focusedApp, kAXFocusedUIElementAttribute),
  CFGetTypeID(raw) == AXUIElementGetTypeID()
{
  let field = unsafeDowncast(raw, to: AXUIElement.self)
  var point = CGPoint.zero
  var size = CGSize.zero
  if let position = attribute(field, kAXPositionAttribute),
    let extent = attribute(field, kAXSizeAttribute),
    CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(extent) == AXValueGetTypeID(),
    AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &point),
    AXValueGetValue(unsafeDowncast(extent, to: AXValue.self), .cgSize, &size)
  {
    output["focusedFieldFrame"] = json(CGRect(origin: point, size: size))
  }
  if let value = attribute(field, kAXSelectedTextRangeAttribute),
    CFGetTypeID(value) == AXValueGetTypeID()
  {
    var selection = CFRange()
    if AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &selection) {
      output["selectedRange"] = ["location": selection.location, "length": selection.length]
      for (name, range) in [
        ("insertionPointBounds", CFRange(location: selection.location, length: 0)),
        (
          "previousCharacterBounds",
          CFRange(location: max(0, selection.location - 1), length: min(1, selection.location))
        ),
      ] {
        var range = range
        var bounds: CFTypeRef?
        if let parameter = AXValueCreate(.cfRange, &range) {
          AXUIElementCopyParameterizedAttributeValue(
            field, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &bounds)
        }
        output[name] = json(rectangle(bounds))
      }
    }
  } else {
    output["selectedRange"] = NSNull()
  }
}
let windows =
  CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
  as? [[String: Any]] ?? []
let assistantPID = NSRunningApplication.runningApplications(
  withBundleIdentifier: "dev.earthknow.TypingAssistant"
).first?.processIdentifier
output["noticeFrames"] = windows.compactMap { window -> Any? in
  guard window[kCGWindowOwnerPID as String] as? Int32 == assistantPID,
    window[kCGWindowLayer as String] as? Int == Int(NSWindow.Level.floating.rawValue),
    let bounds = window[kCGWindowBounds as String]
  else { return nil }
  return bounds
}
let data = try JSONSerialization.data(
  withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write(Data("\n".utf8))
