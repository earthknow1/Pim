import AppKit
import ApplicationServices
import SwiftUI
import Testing

@testable import TypingAssistant

let modelPreferenceKeys =
  ["automaticModels", "modelMode", "aiModel.translation", "aiModel.rewrite"]
  + ModelTask.allCases.map(\.key) + ModelRoute.allCases.map { "aiModel.\($0.rawValue)" }

/// SwiftPM runners from separate builds can share persisted defaults on the same Mac.
/// Keep display-only fixtures local to their process. The picker test still writes real defaults.
@MainActor func overrideSettingsAppearance(_ language: AppLanguage, mode: ModelMode) -> () -> Void {
  let defaults = UserDefaults.standard
  let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
  var overrides = arguments
  overrides["appLanguage"] = language.rawValue
  overrides["modelMode"] = mode.rawValue
  defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
  return { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
}

/// Drives the live Settings window in the test process. The app delegate and event tap never start.
@MainActor final class SettingsFixture {
  let settings: SettingsWindow
  var window: NSWindow { settings.window }
  private let identifier = "settings.fixture.\(UUID())"
  private static let app = launchTestApp()

  init(settings: SettingsWindow? = nil) {
    _ = Self.app
    self.settings = settings ?? SettingsWindow()
    window.setAccessibilityIdentifier(identifier)
    window.makeKeyAndOrderFront(nil)
    settle()
    self.settings.focusSidebar()
  }

  var scrollViews: [NSScrollView] {
    func scrolls(_ view: NSView) -> [NSScrollView] {
      [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap(scrolls)
    }
    return window.contentView.map(scrolls) ?? []
  }

  func settle(_ duration: TimeInterval = 0.05) {
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(duration))
  }

  private func root() throws -> SettingsAX {
    // AppKit can temporarily withdraw the parent from AX while attaching a sheet.
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    var match = SettingsAX.application.windows.first { $0.id == identifier }
    while match == nil, window.isVisible, ContinuousClock.now < deadline {
      settle(0.02)
      match = SettingsAX.application.windows.first { $0.id == identifier }
    }
    return try #require(match, "Settings window did not register for Accessibility")
  }

  func waitForControl(_ id: String) throws -> SettingsAX {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    var control = try root().find(id)
    while control == nil, ContinuousClock.now < deadline {
      settle(0.02)
      control = try root().find(id)
    }
    return try #require(control, "Missing Settings control \(id)")
  }

  func tree() throws -> SettingsAX.Node { SettingsAX.Node(try root()) }

  func press(_ id: String) throws {
    let node = try #require(try root().find(id), "Missing Settings control \(id)")
    #expect(node.pressInEventLoop() == .success, "AXPress \(id)")
    settle()
  }

  func select(_ pane: SettingsPane) throws {
    let outline = try #require(try root().find("sidebar"))
    let row = try #require(outline.children.first { $0.find(pane.sidebarID) != nil })
    #expect(outline.write(kAXSelectedRowsAttribute, [row.element] as CFArray) == .success)
    settle()
  }

  func search(_ query: String, submit: Bool = true) throws {
    // AX can set the text on an inactive fixture after a sheet closes, but Return
    // goes to the key window. A click in the search field normally makes it key.
    if !window.isKeyWindow { window.makeKey() }
    try fill("sidebar.search", with: query)
    if submit { key(36, characters: "\r") }
  }

  func fill(_ id: String, with query: String) throws {
    let search = try #require(try root().find(id))
    _ = search.write(kAXFocusedAttribute, kCFBooleanTrue)
    #expect(search.write(kAXValueAttribute, query as CFString) == .success)
    settle()
  }

  func key(
    _ keyCode: UInt16, characters: String = "", modifiers: NSEvent.ModifierFlags = [],
    repeated: Bool = false
  ) {
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: characters,
      charactersIgnoringModifiers: characters, isARepeat: repeated, keyCode: keyCode)!
    NSApp.postEvent(event, atStart: true)
    if let next = NSApp.nextEvent(matching: .keyDown, until: .now, inMode: .default, dequeue: true)
    {
      NSApp.sendEvent(next)
    }
    settle()
  }

  func chooseMenu(_ title: String, in picker: String, options: [String]? = nil) throws {
    let control = try waitForControl(picker)
    try control.chooseMenuItem(title, options: options)
    settle()
  }

  func render(to url: URL, window target: NSWindow? = nil) throws {
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = [
      "-x", "-o", "-l", String((target ?? window.attachedSheet ?? window).windowNumber), url.path,
    ]
    try capture.run()
    capture.waitUntilExit()
    try #require(capture.terminationStatus == 0)
  }
}

/// Draws a view in light and dark without a window.
@MainActor func savePictures(of content: some View, width: CGFloat, as name: String) throws {
  for appearance in [NSAppearance.Name.aqua, .darkAqua] {
    let view = NSHostingView(
      rootView: VStack(alignment: .leading, spacing: 0) { content }
        .background(Color(nsColor: .windowBackgroundColor)))
    view.appearance = NSAppearance(named: appearance)
    view.frame.size = NSSize(width: width, height: view.fittingSize.height)
    view.layoutSubtreeIfNeeded()
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    let file = "\(name)-\(appearance == .aqua ? "light" : "dark").png"
    try image.representation(using: .png, properties: [:])?.write(
      to: #require(renderDirectory).appendingPathComponent(file))
  }
}

var renderDirectory: URL? {
  ProcessInfo.processInfo.environment["TA_SETTINGS_RENDER_DIR"].map {
    URL(fileURLWithPath: $0, isDirectory: true)
  }
}

@MainActor struct SettingsAX {
  let element: AXUIElement
  static let application = Self(element: AXUIElementCreateApplication(getpid()))

  var windows: [Self] { elements(kAXWindowsAttribute) }
  var children: [Self] { elements(kAXChildrenAttribute) }
  var id: String { string(kAXIdentifierAttribute) }
  var title: String { string(kAXTitleAttribute) }
  var name: String {
    [
      string(kAXDescriptionAttribute), title, string(kAXPlaceholderValueAttribute),
      string(kAXValueAttribute),
    ].first { !$0.isEmpty } ?? ""
  }

  func find(_ id: String) -> Self? {
    guard let values = attributeValues(Self.findAttributeNames) else { return nil }
    if Self.attributeString(values, 0) == id { return self }
    guard let children = Self.attributeValue(values, 1) as? [AXUIElement] else { return nil }
    for child in children {
      if let match = Self(element: child).find(id) { return match }
    }
    return nil
  }

  func click(in panel: NSWindow) throws {
    let button = frame
    let primaryTop = try #require(NSScreen.screens.first?.frame.maxY)
    let point = panel.convertPoint(fromScreen: NSPoint(x: button.midX, y: primaryTop - button.midY))
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try #require(
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
      panel.sendEvent(event)
    }
  }

  func press() -> AXError {
    AXUIElementPerformAction(element, kAXPressAction as CFString)
  }

  /// A local AXPress can stop its caller's run loop. Keep that stop inside the
  /// fixture so the next async Swift Testing case still runs.
  func pressInEventLoop() -> AXError? {
    var result: AXError?
    CFRunLoopPerformBlock(CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue) {
      MainActor.assumeIsolated { result = self.press() }
    }
    CFRunLoopRunInMode(.defaultMode, 0.04, false)
    return result
  }

  static func waitForMenu(_ work: Timer, until deadline: Date) {
    while work.isValid && Date() < deadline {
      RunLoop.main.run(until: min(deadline, Date().addingTimeInterval(0.02)))
    }
    work.invalidate()
  }

  func chooseMenuItem(_ title: String, options: [String]? = nil) throws {
    var didChoose = false
    // Quick Actions and Settings popups can enter the tracking loop before AX exposes items.
    let deadline = Date().addingTimeInterval(0.6)
    let work = Timer(timeInterval: 0.04, repeats: true) { timer in
      let finished = MainActor.assumeIsolated {
        let items = self.children.flatMap(\.children)
        if items.isEmpty && Date() < deadline { return false }
        if let options { #expect(items.map(\.name).sorted() == options.sorted()) }
        if let choice = items.first(where: { $0.name == title }) {
          didChoose = choice.press() == .success
        } else {
          NSApp.mainMenu?.cancelTracking()
          _ = AXUIElementPerformAction(self.element, kAXCancelAction as CFString)
          // A SwiftUI Menu can stay in its own tracking loop after AXCancel.
          // Dismiss it in the fixture process so a missing option fails instead of hanging CI.
          if let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false, keyCode: 53)
          {
            NSApp.postEvent(escape, atStart: true)
          }
        }
        return true
      }
      if finished { timer.invalidate() }
    }
    RunLoop.main.add(work, forMode: .common)
    _ = pressInEventLoop()
    Self.waitForMenu(work, until: deadline)
    try #require(didChoose, "Missing \(title) in \(id)")
  }

  func write(_ key: String, _ value: CFTypeRef) -> AXError {
    AXUIElementSetAttributeValue(element, key as CFString, value)
  }

  func read(_ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else {
      return nil
    }
    return value
  }

  func string(_ key: String) -> String {
    if let number = read(key) as? NSNumber { return number.stringValue }
    return read(key) as? String ?? ""
  }

  func elements(_ key: String) -> [Self] {
    (read(key) as? [AXUIElement] ?? []).map(Self.init)
  }

  private static let nodeAttributeNames = [
    kAXIdentifierAttribute, kAXTitleAttribute, kAXRoleAttribute, kAXValueAttribute,
    kAXHelpAttribute, kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute,
    kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXChildrenAttribute,
  ]
  private static let findAttributeNames = [kAXIdentifierAttribute, kAXChildrenAttribute]

  private func attributeValues(_ attributes: [String]) -> NSArray? {
    var raw: CFArray?
    guard
      AXUIElementCopyMultipleAttributeValues(
        element, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        == .success,
      let raw
    else { return nil }
    return raw as NSArray
  }

  private static func attributeValue(_ values: NSArray, _ index: Int) -> Any? {
    guard index < values.count else { return nil }
    let item = values[index]
    let value = item as CFTypeRef
    if CFGetTypeID(value) == AXValueGetTypeID() {
      let ax = unsafeDowncast(value, to: AXValue.self)
      if AXValueGetType(ax) == .axError { return nil }
    }
    return item
  }

  private static func attributeString(_ values: NSArray, _ index: Int) -> String {
    if let number = attributeValue(values, index) as? NSNumber { return number.stringValue }
    return attributeValue(values, index) as? String ?? ""
  }

  private func nodeSnapshot() -> NodeSnapshot {
    guard let values = attributeValues(Self.nodeAttributeNames) else { return NodeSnapshot() }
    var origin = CGPoint.zero
    var size = CGSize.zero
    if let rawPosition = Self.attributeValue(values, 6) {
      let position = rawPosition as CFTypeRef
      if CFGetTypeID(position) == AXValueGetTypeID() {
        AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &origin)
      }
    }
    if let rawSize = Self.attributeValue(values, 7) {
      let rectSize = rawSize as CFTypeRef
      if CFGetTypeID(rectSize) == AXValueGetTypeID() {
        AXValueGetValue(unsafeDowncast(rectSize, to: AXValue.self), .cgSize, &size)
      }
    }
    let enabled = Self.attributeValue(values, 5)
    return NodeSnapshot(
      id: Self.attributeString(values, 0),
      title: Self.attributeString(values, 1),
      role: Self.attributeString(values, 2),
      value: Self.attributeString(values, 3),
      help: Self.attributeString(values, 4),
      enabled: (enabled as? Bool) ?? (enabled as? NSNumber)?.boolValue ?? false,
      frame: CGRect(origin: origin, size: size),
      description: Self.attributeString(values, 8),
      placeholder: Self.attributeString(values, 9),
      children: Self.attributeValue(values, 10) as? [AXUIElement] ?? []
    )
  }

  struct NodeSnapshot {
    var id = ""
    var title = ""
    var role = ""
    var value = ""
    var help = ""
    var enabled = false
    var frame = CGRect.zero
    var description = ""
    var placeholder = ""
    var children: [AXUIElement] = []
  }

  var frame: CGRect {
    var origin = CGPoint.zero
    var size = CGSize.zero
    if let position = read(kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID() {
      AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &origin)
    }
    if let rectSize = read(kAXSizeAttribute), CFGetTypeID(rectSize) == AXValueGetTypeID() {
      AXValueGetValue(unsafeDowncast(rectSize, to: AXValue.self), .cgSize, &size)
    }
    return CGRect(origin: origin, size: size)
  }

  struct Node {
    let id: String
    let title: String
    let role: String
    let name: String
    let value: String
    let help: String
    let enabled: Bool
    let frame: CGRect
    let children: [Node]

    var all: [Node] { [self] + children.flatMap(\.all) }
    var isControl: Bool {
      [
        "AXButton", "AXCheckBox", "AXRadioGroup", "AXRadioButton", "AXTextField", "AXPopUpButton",
        "AXMenuButton",
      ].contains(role)
    }
    func find(_ id: String) -> Node? { all.first { $0.id == id } }

    @MainActor fileprivate init(_ ax: SettingsAX) {
      let snapshot = ax.nodeSnapshot()
      id = snapshot.id
      title = snapshot.title
      role = snapshot.role
      value = snapshot.value
      help = snapshot.help
      enabled = snapshot.enabled
      frame = snapshot.frame
      name =
        [snapshot.description, snapshot.title, snapshot.placeholder, snapshot.value]
        .first { !$0.isEmpty } ?? ""
      children = snapshot.children.map { Node(SettingsAX(element: $0)) }
    }
  }
}
