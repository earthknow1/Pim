import AppKit
import ApplicationServices

/// "Do the keys go to exactly this field?" The front app is no answer to that, because a panel of
/// another app can take the keys while the app behind it stays in front.
@MainActor public struct KeyboardQuestion {
  var ownPanelHasKeyboard: () -> Bool = { NSApp?.keyWindow != nil }
  var focusedApp: () -> pid_t? = {
    guard let app = Self.systemWide(kAXFocusedApplicationAttribute) else { return nil }
    var pid: pid_t = 0
    return AXUIElementGetPid(app, &pid) == .success && pid > 0 ? pid : nil
  }
  var focusedField: () -> AXUIElement? = { Self.systemWide(kAXFocusedUIElementAttribute) }

  public init() {}

  /// Yes needs both names, the app and the field. Whatever is missing or does not fit together is
  /// no answer, and that is never turned into a yes.
  public func ask(for field: AXUIElement, of pid: pid_t) -> KeyboardAnswer {
    if ownPanelHasKeyboard() { return .no }
    guard let app = focusedApp(), let focused = focusedField() else { return .noAnswer }
    guard CFEqual(focused, field) else { return .no }
    return app == pid ? .yes : .noAnswer
  }

  private static func systemWide(_ attribute: String) -> AXUIElement? {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.25)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(system, attribute as CFString, &value) == .success,
      let value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
  }
}
