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
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, Float(KeyboardFocus.limit))
      return app.element(kAXFocusedUIElementAttribute)
    }
  }

  /// Only a clear answer moves the keyboard away from the front app. A false alarm would stop Pim
  /// in a healthy field, so silence alone, a helper process or the very same field all keep it there.
  static func isElsewhere(front: pid_t, asking ask: Questions) -> Bool {
    // The keyboard comes back from Pim's own panel before a command writes, and every write
    // confirms its source. Asking now would send the question to Pim itself.
    guard !ask.ownPanelHasKeyboard() else { return false }
    // Silence leaves the last answer about this app in force. A panel's field can time out, and a
    // write in the pause after that must not land behind the panel.
    guard let focused = ask.focusedApp(),
      let elsewhere = isElsewhere(front: front, focused: focused, asking: ask)
    else { return behindPanel == front }
    behindPanel = elsewhere ? front : nil
    return elsewhere
  }

  /// The app that the last answer found behind a panel.
  private static var behindPanel: pid_t?

  /// No system query while a key could replace Pim's temporary selection.
  static func lastAnswerAllows(_ pid: pid_t) -> Bool { behindPanel != pid }

  /// Nil for a process without a bundle address, which can be anything.
  private static func isElsewhere(front: pid_t, focused: pid_t, asking ask: Questions) -> Bool? {
    guard focused != front, focused != ProcessInfo.processInfo.processIdentifier
    else { return false }
    guard let bundle = ask.bundle(focused) else { return nil }
    guard !isHelper(bundle, of: ask.bundle(front)) else { return false }
    guard let element = ask.focusedElement() else { return true }
    return ask.frontElement(front) != element
  }

  /// Web content, file panels and Electron run parts of an app in processes of their own. An
  /// input method types into the front app.
  private static func isHelper(_ bundle: URL, of app: URL?) -> Bool {
    if bundle.pathExtension == "xpc" || bundle.pathComponents.contains("Input Methods") {
      return true
    }
    guard let app else { return false }
    return bundle.path.hasPrefix(app.path + "/")
  }

  private static let system = AXUIElementCreateSystemWide()
  private static let limit = 0.1
  private static var pause = QuestionPause()

  /// The question can wait for a slow app. It gets a short limit and then a pause, outside
  /// `FocusedElement.query`, whose limit on this element would apply to every other one.
  private static func systemWide(_ attribute: String) -> AXUIElement? {
    let seconds = min(limit, FocusedElement.inputSecondsLeft.map { $0 / 2 } ?? limit)
    guard seconds > 0.001, pause.allows(inBackground: FocusedElement.isInputQuery, at: .now)
    else { return nil }
    AXUIElementSetMessagingTimeout(system, Float(seconds))
    defer { AXUIElementSetMessagingTimeout(system, FocusedElement.messagingTimeout) }
    let started = ContinuousClock.now
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(system, attribute as CFString, &value)
    if status == .cannotComplete, started.duration(to: .now) >= .seconds(seconds / 2) {
      pause.begin(inBackground: FocusedElement.isInputQuery, at: .now)
    }
    guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
  }
}

/// The pause after a slow answer. A background question waits for 40 ms at most, so its timeout
/// says little and must not leave the next command without an answer.
struct QuestionPause {
  private var background: ContinuousClock.Instant?
  private var command: ContinuousClock.Instant?

  mutating func begin(inBackground: Bool, at now: ContinuousClock.Instant) {
    let end = now.advanced(by: .seconds(2))
    if inBackground { background = end } else { command = end }
  }

  func allows(inBackground: Bool, at now: ContinuousClock.Instant) -> Bool {
    (inBackground ? background : command).map { now >= $0 } ?? true
  }
}

@MainActor extension AXUIElement {
  fileprivate func element(_ name: String) -> AXUIElement? {
    guard let value = attribute(name).value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
  }
}
