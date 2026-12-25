import AppKit
import ApplicationServices

/// The app that gets the keys. Spotlight and other floating panels take the keyboard while macOS
/// still calls the app behind them frontmost, so a field read there is not the one being typed in.
@MainActor public enum KeyboardFocus {
  /// The front app, or nil while a panel of another app has the keyboard.
  public static var app: NSRunningApplication? {
    guard let front = NSWorkspace.shared.frontmostApplication,
      !isElsewhere(front: front.processIdentifier, asking: .init())
    else { return nil }
    return front
  }

  public static var pid: pid_t? { app?.processIdentifier }

  public static var isElsewhere: Bool {
    guard let front = NSWorkspace.shared.frontmostApplication else { return false }
    return isElsewhere(front: front.processIdentifier, asking: .init())
  }

  @MainActor struct Questions {
    var ownPanelHasKeyboard: () -> Bool = { NSApp?.keyWindow != nil }
    var focusedApp: () -> pid_t? = {
      guard let app = KeyboardFocus.systemWide(kAXFocusedApplicationAttribute) else { return nil }
      var pid: pid_t = 0
      return AXUIElementGetPid(app, &pid) == .success && pid > 0 ? pid : nil
    }
    var bundle: (pid_t) -> URL? = { NSRunningApplication(processIdentifier: $0)?.bundleURL }
    var focusedElement: () -> AXUIElement? = {
      KeyboardFocus.systemWide(kAXFocusedUIElementAttribute)
    }
    var frontElement: (pid_t) -> AXUIElement? = { pid in
      AXUIElementCreateApplication(pid).element(kAXFocusedUIElementAttribute)
    }
  }

  /// Only a clear answer moves the keyboard away from the front app. A false alarm would stop Pim
  /// in a healthy field, so no answer, a helper process or the very same field all keep it there.
  static func isElsewhere(front: pid_t, asking ask: Questions) -> Bool {
    // The keyboard comes back from Pim's own panel before a command writes, and every write
    // confirms its source. Asking now would send the question to Pim itself.
    guard !ask.ownPanelHasKeyboard(), let focused = ask.focusedApp(), focused != front,
      focused != ProcessInfo.processInfo.processIdentifier,
      let bundle = ask.bundle(focused), !isHelper(bundle, of: ask.bundle(front))
    else { return false }
    guard let element = ask.focusedElement() else { return true }
    return ask.frontElement(front) != element
  }

  /// Web content, file panels and Electron run parts of an app in processes of their own.
  private static func isHelper(_ bundle: URL, of app: URL?) -> Bool {
    if bundle.pathExtension == "xpc" { return true }
    guard let app else { return false }
    return bundle.path.hasPrefix(app.path + "/")
  }

  private static let system = AXUIElementCreateSystemWide()
  private static let limit = 0.1
  private static var retry: ContinuousClock.Instant?

  /// The question can wait for a slow app. It gets a short limit and then a pause, outside
  /// `FocusedElement.query`, whose limit on this element would apply to every other one.
  private static func systemWide(_ attribute: String) -> AXUIElement? {
    let seconds = min(limit, FocusedElement.inputSecondsLeft.map { $0 / 2 } ?? limit)
    guard seconds > 0.001, retry.map({ .now >= $0 }) ?? true else { return nil }
    AXUIElementSetMessagingTimeout(system, Float(seconds))
    defer { AXUIElementSetMessagingTimeout(system, FocusedElement.messagingTimeout) }
    let started = ContinuousClock.now
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(system, attribute as CFString, &value)
    if status == .cannotComplete, started.duration(to: .now) >= .seconds(seconds / 2) {
      retry = .now.advanced(by: .seconds(2))
    }
    guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
  }
}

@MainActor extension AXUIElement {
  fileprivate func element(_ name: String) -> AXUIElement? {
    guard let value = attribute(name).value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
  }
}
