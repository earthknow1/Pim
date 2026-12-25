import AppKit
import ApplicationServices

/// Accessibility for the test itself. The writer has its own.
@MainActor enum Ask {
  static func value(_ element: AXUIElement, _ name: String) -> (status: AXError, value: AnyObject?)
  {
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return (status, value)
  }

  static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = value(element, name).value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
  }

  static func children(_ element: AXUIElement) -> [AXUIElement] {
    value(element, kAXChildrenAttribute).value as? [AXUIElement] ?? []
  }

  static func windows(_ app: AXUIElement) -> [AXUIElement] {
    value(app, kAXWindowsAttribute).value as? [AXUIElement] ?? []
  }

  /// On the screen, from its upper left corner.
  static func frame(_ element: AXUIElement) -> CGRect? {
    rect(value(element, "AXFrame").value)
  }

  /// Where these letters stand on the screen.
  static func bounds(_ element: AXUIElement, _ range: NSRange) -> CGRect? {
    var place = CFRange(location: range.location, length: range.length)
    var value: CFTypeRef?
    guard let place = AXValueCreate(.cfRange, &place),
      AXUIElementCopyParameterizedAttributeValue(
        element, kAXBoundsForRangeParameterizedAttribute as CFString, place, &value) == .success
    else { return nil }
    return rect(value)
  }

  private static func rect(_ raw: AnyObject?) -> CGRect? {
    var rect = CGRect.zero
    guard let raw, CFGetTypeID(raw) == AXValueGetTypeID(),
      AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cgRect, &rect)
    else { return nil }
    return rect
  }

  static func names(_ element: AXUIElement, parameterized: Bool) -> [String] {
    var names: CFArray?
    _ =
      parameterized
      ? AXUIElementCopyParameterizedAttributeNames(element, &names)
      : AXUIElementCopyAttributeNames(element, &names)
    return names as? [String] ?? []
  }

  static func range(_ raw: AnyObject?) -> NSRange? {
    var range = CFRange()
    guard let raw, CFGetTypeID(raw) == AXValueGetTypeID(),
      AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cfRange, &range)
    else { return nil }
    return NSRange(location: range.location, length: range.length)
  }

  static func pid(_ element: AXUIElement) -> pid_t {
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    return pid
  }
}

/// One open document.
@MainActor struct Page {
  let name: String
  let pid: pid_t
  let element: AXUIElement

  /// What the app itself says, read apart from the writer.
  var text: String { patiently(kAXValueAttribute) as? String ?? "" }
  var selection: NSRange? { Ask.range(patiently(kAXSelectedTextRangeAttribute)) }

  /// The writer sets a short limit on the same element. A slow answer must not look like damage.
  private func patiently(_ name: String) -> AnyObject? {
    for _ in 0..<3 {
      AXUIElementSetMessagingTimeout(element, 5)
      if let value = Ask.value(element, name).value { return value }
    }
    return nil
  }
  var caret: Int { selection.map { $0.length == 0 ? $0.location : -$0.length } ?? -1 }
}

@MainActor final class TextEditApp {
  static let bundle = "com.apple.TextEdit"
  private let folder = FileManager.default.temporaryDirectory.appending(path: "word-writer")
  private var opened = 0
  /// Who was in front with which windows when a document did not open.
  private(set) var trouble = ""

  init() { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

  private var running: NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundle).first
  }

  var windows: Int {
    running.map { Ask.windows(AXUIElementCreateApplication($0.processIdentifier)).count } ?? 0
  }

  /// Ends it without questions. Its documents are throwaway files.
  func quit() async {
    guard let app = running else { return }
    app.forceTerminate()
    _ = await waitUntil(5000) { app.isTerminated }
    await pause(300)
    opened = 0
  }

  /// Nil when TextEdit does not open it in time. Then it is ended, because it opens no other one
  /// either.
  func open(
    rich: Bool = false, _ text: String = "", within limit: Double = 15_000, elseQuit: Bool = true
  ) async -> Page? {
    if opened >= 20 { await quit() }
    opened += 1
    let name = "\(UUID().uuidString.prefix(8)).\(rich ? "rtf" : "txt")"
    let file = folder.appending(path: name)
    let content =
      rich
      ? "{\\rtf1\\ansi\\f0\\fs24 \(text)}" : text
    try? Data(content.utf8).write(to: file)
    if !rich {
      // Otherwise TextEdit guesses the encoding of a file without Thai letters.
      let encoding = Array("utf-8;134217984".utf8)
      setxattr(file.path, "com.apple.TextEncoding", encoding, encoding.count, 0, 0)
    }
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/open")
    process.arguments = ["-a", "TextEdit", file.path]
    guard (try? process.run()) != nil else { return nil }
    var page: Page?
    let found = await waitUntil(limit) {
      page = self.front(named: name)
      return page != nil
    }
    guard found else {
      let status = process.isRunning ? "still runs" : "ended with \(process.terminationStatus)"
      trouble = "\(name) did not open, the command \(status); \(situation())"
      if elseQuit { await quit() }
      return nil
    }
    // Some later answers of a window that has just opened come late.
    await pause(150)
    return page
  }

  /// The document in front that has the keys.
  func front(named name: String? = nil) -> Page? {
    guard let app = running, NSWorkspace.shared.frontmostApplication == app else { return nil }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    guard let text = Ask.element(element, kAXFocusedUIElementAttribute),
      Ask.value(text, kAXRoleAttribute).value as? String == kAXTextAreaRole,
      let window = Ask.element(text, kAXWindowAttribute)
    else { return nil }
    let title = Ask.value(window, kAXTitleAttribute).value as? String ?? ""
    let stem = name.map { ($0 as NSString).deletingPathExtension }
    guard stem.map(title.hasPrefix) ?? true else { return nil }
    return Page(name: title, pid: app.processIdentifier, element: text)
  }

  /// For the log when something does not open: who is in front, and with which windows.
  func situation() -> String {
    let front = NSWorkspace.shared.frontmostApplication
    var words = ["front app \(front?.bundleIdentifier ?? "none")"]
    for app in [front, running].compactMap({ $0 }) {
      let element = AXUIElementCreateApplication(app.processIdentifier)
      let (status, windows) = Ask.value(element, kAXWindowsAttribute)
      let titles = (windows as? [AXUIElement] ?? []).map { window in
        ["AXTitle", "AXRole", "AXSubrole"].map { Ask.value(window, $0).value as? String ?? "-" }
          .joined(separator: "/")
      }
      words.append("\(app.bundleIdentifier ?? "-") windows (\(status.rawValue)): \(titles)")
    }
    return words.joined(separator: "; ")
  }
}
