import AppKit
import ApplicationServices

/// The window that Return reads during a screen capture. Everything here has to be the same again
/// right before the picture is taken.
struct FrontWindow: Equatable {
  /// A window on the screen, as macOS lists them from front to back.
  typealias Listed = (number: CGWindowID, pid: pid_t, frame: CGRect)

  let pid: pid_t
  let element: AXUIElement
  /// Counted down from the top left of the main display, as in Accessibility.
  let frame: CGRect
  let number: CGWindowID
  /// The picture would show something else too, such as a sheet or a window of another app.
  let isCovered: Bool

  /// Nil unless exactly one listed window fits, because the wrong one could hold other text.
  /// - Parameter ignored: Windows of Pim that stay out of the picture, or nil for all of them.
  init?(
    _ window: (pid: pid_t, element: AXUIElement, frame: CGRect), hasKeyboard: Bool,
    in list: [Listed], ignoring ignored: Set<CGWindowID>?
  ) {
    let fitting = list.indices.filter {
      let frame = list[$0].frame
      // Half a point can get lost on the way through Accessibility.
      return list[$0].pid == window.pid && abs(frame.minX - window.frame.minX) <= 1
        && abs(frame.minY - window.frame.minY) <= 1 && abs(frame.maxX - window.frame.maxX) <= 1
        && abs(frame.maxY - window.frame.maxY) <= 1
    }
    guard fitting.count == 1, let index = fitting.first else { return nil }
    pid = window.pid
    element = window.element
    frame = window.frame
    number = list[index].number
    let own = ProcessInfo.processInfo.processIdentifier
    isCovered =
      !hasKeyboard
      || list[..<index].contains {
        guard !(ignored?.contains($0.number) ?? ($0.pid == own)) else { return false }
        let shared = $0.frame.intersection(window.frame)
        return shared.width > 1 && shared.height > 1
      }
  }

  /// The list can be long, so it is read off the main thread.
  static func list() async -> [Listed] {
    await Task.detached {
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      return visible(in: list as? [[CFString: Any]] ?? []) {
        NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
      }
    }.value
  }

  /// VoiceOver draws its cursor and its captions over the document, and Accessibility Keyboard and
  /// Switch Control their panels. They stay out of the picture, so they cover nothing.
  static let assistive: Set = ["com.apple.VoiceOver", "com.apple.inputmethod.AssistiveControl"]

  /// The menu bar, the Dock and the pointer lie over every window and hold no text of a document.
  static func visible(in list: [[CFString: Any]], bundle: (pid_t) -> String?) -> [Listed] {
    list.compactMap { info in
      guard let number = info[kCGWindowNumber] as? CGWindowID,
        let pid = info[kCGWindowOwnerPID] as? pid_t,
        let bounds = info[kCGWindowBounds] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds),
        info[kCGWindowAlpha] as? Double != 0,
        // Not an app, so it has no bundle identifier.
        info[kCGWindowOwnerName] as? String != "Window Server"
      else { return nil }
      let owner = bundle(pid) ?? ""
      if owner == "com.apple.dock" || assistive.contains(owner) { return nil }
      return (number, pid, frame)
    }
  }

  /// The display that shows most of the window, and the drag over that part, counted from the
  /// bottom left of the display.
  func drag(on displays: [CGRect]) -> (display: Int, from: CGPoint, to: CGPoint)? {
    guard let main = displays.first else { return nil }
    let box = CGRect(
      x: frame.minX, y: main.maxY - frame.maxY, width: frame.width, height: frame.height)
    let parts = displays.map(box.intersection)
    guard let most = parts.indices.max(by: { parts[$0].area < parts[$1].area }),
      parts[most].area > 0
    else { return nil }
    let part = parts[most].offsetBy(dx: -displays[most].minX, dy: -displays[most].minY)
    return (most, CGPoint(x: part.minX, y: part.minY), CGPoint(x: part.maxX, y: part.maxY))
  }
}

extension CGRect {
  fileprivate var area: CGFloat { isNull ? 0 : width * height }
}
