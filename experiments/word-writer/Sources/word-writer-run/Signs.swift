import AppKit
import ApplicationServices
import Carbon

/// Everything about a document in which plain and rich text could differ.
@MainActor enum Signs {
  static func of(_ page: Page) -> [String: String] {
    var signs: [String: String] = [:]
    signs["attributes"] = Ask.names(page.element, parameterized: false).sorted()
      .joined(separator: " ")
    signs["parameterized"] = Ask.names(page.element, parameterized: true).sorted()
      .joined(separator: " ")
    if let window = Ask.element(page.element, kAXWindowAttribute) {
      let document = Ask.value(window, kAXDocumentAttribute).value as? String ?? "none"
      signs["file type"] = (document as NSString).pathExtension
      var roles: [String: Int] = [:]
      count(window, depth: 6, into: &roles)
      signs["parts of the window"] = roles.sorted { $0.key < $1.key }
        .map { "\($0.key) \($0.value)" }.joined(separator: ", ")
      signs["ruler"] = roles.keys.contains { $0.hasPrefix("AXRuler") } ? "yes" : "no"
    }
    signs["letter attributes"] = letterAttributes(page.element)
    let app = AXUIElementCreateApplication(page.pid)
    if let bar = Ask.element(app, kAXMenuBarAttribute) {
      signs["menu"] = items(bar, depth: 4).filter {
        $0.contains("Plain Text") || $0.contains("Rich Text")
      }.joined(separator: ", ")
    }
    return signs
  }

  private static func count(_ element: AXUIElement, depth: Int, into roles: inout [String: Int]) {
    guard depth > 0 else { return }
    for child in Ask.children(element) {
      let role = Ask.value(child, kAXRoleAttribute).value as? String ?? "?"
      let subrole = Ask.value(child, kAXSubroleAttribute).value as? String
      roles[subrole.map { "\(role)/\($0)" } ?? role, default: 0] += 1
      count(child, depth: depth - 1, into: &roles)
    }
  }

  private static func letterAttributes(_ element: AXUIElement) -> String {
    var range = CFRange(location: 0, length: 1)
    var value: CFTypeRef?
    guard let place = AXValueCreate(.cfRange, &range),
      AXUIElementCopyParameterizedAttributeValue(
        element, kAXAttributedStringForRangeParameterizedAttribute as CFString, place, &value)
        == .success, let text = value as? NSAttributedString, text.length > 0
    else { return "no answer" }
    let attributes = text.attributes(at: 0, effectiveRange: nil)
    return attributes.keys.map(\.rawValue).sorted().joined(separator: " ")
  }

  private static func items(_ element: AXUIElement, depth: Int) -> [String] {
    guard depth > 0 else { return [] }
    return Ask.children(element).flatMap { child in
      let title = Ask.value(child, kAXTitleAttribute).value as? String ?? ""
      return [title] + items(child, depth: depth - 1)
    }
  }
}

@MainActor enum InputSource {
  /// The keys are typed by their U.S. positions, so a U.S. layout has to be on.
  static func plain() -> String {
    let fits = ["com.apple.keylayout.ABC", "com.apple.keylayout.US"]
    if let id = name(TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()), fits.contains(id) {
      return id
    }
    let all = TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource] ?? []
    guard let source = all.first(where: { fits.contains(name($0) ?? "") }) else { return "none" }
    TISEnableInputSource(source)
    let status = TISSelectInputSource(source)
    return "\(name(source) ?? "?") selected, status \(status)"
  }

  private static func name(_ source: TISInputSource?) -> String? {
    guard let source, let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
    else { return nil }
    return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
  }

  static func focusedApp() -> String {
    let (status, value) = Ask.value(
      AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute)
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
      return "no answer \(status.rawValue)"
    }
    let pid = Ask.pid(unsafeDowncast(value, to: AXUIElement.self))
    return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "process \(pid)"
  }
}

enum Preferences {
  /// The test ends TextEdit by force. It must not bring the old documents back afterwards.
  static func forgetWindows() {
    write("com.apple.TextEdit", "NSQuitAlwaysKeepsWindows", false)
    write("com.apple.TextEdit", "ApplePersistenceIgnoreState", true)
  }

  /// How much macOS changes typed text by itself.
  enum Helpers { case none, spelling, all }

  /// Only on a Mac that is thrown away afterwards. TextEdit has to be closed, and to have run once
  /// before.
  static func setHelpers(_ helpers: Helpers) {
    forgetWindows()
    let (spells, all) = (helpers != .none, helpers == .all)
    for (name, on) in [
      ("NSAutomaticSpellingCorrectionEnabled", spells), ("NSAutomaticCapitalizationEnabled", all),
      ("NSAutomaticPeriodSubstitutionEnabled", all), ("NSAutomaticDashSubstitutionEnabled", all),
      ("NSAutomaticQuoteSubstitutionEnabled", all), ("NSAutomaticTextReplacementEnabled", all),
      ("NSAutomaticInlinePredictionEnabled", all),
    ] { write("NSGlobalDomain", name, on) }
    for (name, on) in [
      ("CheckSpellingWhileTyping", spells), ("CorrectSpellingAutomatically", spells),
      ("TextReplacement", all), ("SmartQuotes", all), ("SmartDashes", all),
    ] { write("com.apple.TextEdit", name, on) }
    write("com.apple.TextEdit", "SmartSubstitutionsEnabledInRichTextOnly", false)
  }

  private static func write(_ domain: String, _ name: String, _ value: Bool) {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/defaults")
    process.arguments = ["write", domain, name, "-bool", value ? "true" : "false"]
    try? process.run()
    process.waitUntilExit()
  }
}
