import AppKit
import os

@testable import TypingAssistant
@testable import TypingAssistantCore

/// The app in front as the reader of the suggestion line sees it.
final class WorldApp: ReadOnlyElement, Sendable {
  typealias Focused = (status: AXError, field: PretendField?)
  private let focused: @Sendable () -> Focused

  init(focused: @escaping @Sendable () -> Focused) { self.focused = focused }

  var bundleIdentifier: String? { nil }
  func ask(_ attribute: ReadOnlyAttribute) -> (status: AXError, value: CFTypeRef?) {
    guard attribute == .focused else { return (.attributeUnsupported, nil) }
    let answer = focused()
    return (answer.status, answer.field.map { _ in "element" as CFString })
  }
  func ask(_ question: ReadOnlyQuestion, about argument: CFTypeRef) -> CFTypeRef? { nil }
  func element(_ attribute: ReadOnlyAttribute) -> (any ReadOnlyElement)? {
    attribute == .focused ? focused().field : nil
  }
  func isSame(as other: any ReadOnlyElement) -> Bool { false }
}

/// The suggestion line of a `TextWorld`: the real event tap, session, reader and engine. Only the
/// display and the apps are doubles.
@MainActor final class WorldLine {
  /// What the line needs to know of the world.
  struct View {
    var focused: @MainActor () -> WorldApp.Focused
    var front: @MainActor () -> pid_t?
    var hidesKeys: @MainActor () -> Bool
    var keyboard: @MainActor () -> String
    var select: @MainActor (String) -> Bool
    /// Runs a question of the reader on the main thread, for the command that it belongs to.
    var ask: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void
  }

  let monitor: InputMonitor
  let display = PretendDisplay()
  private(set) var labs: LabsSuggestions!
  private(set) var warnings = 0
  private let record: LabsRecord
  private let engine: LayoutEngine
  private let hidesKeys = OSAllocatedUnfairLock(initialState: false)
  private let focusMoved = OSAllocatedUnfairLock<SuggestionReader.Changed?>(initialState: nil)
  /// The clock of the line runs with the real one and can be put forward.
  private var ahead = Duration.zero
  var now: ContinuousClock.Instant { .now.advanced(by: ahead) }
  var session: SuggestionSession? { labs.session }

  // Hundreds of worlds share one process. macOS keeps each suite of settings that was ever opened,
  // and an engine takes time to load.
  private static var settings: [DetectionMode: UserDefaults] = [:]
  private static var engines: [LayoutEngine] = []

  private static func settings(for mode: DetectionMode) -> UserDefaults {
    if let known = settings[mode] { return known }
    let made = UserDefaults(suiteName: TestSettings.suite("WorldLine"))!
    Preferences.selectMode(mode == .auto ? "Auto" : "Manual", defaults: made)
    made.set(mode == .suggest, forKey: LabsRecord.switchKey)
    made.set(true, forKey: LabsRecord.webEditorsKey)
    settings[mode] = made
    return made
  }

  init(
    _ mode: DetectionMode, view: View, commands: CommandController,
    outcome: @escaping @MainActor (SuggestionOutcome) -> Void
  ) {
    engine = Self.engines.popLast() ?? LayoutEngine.shipped()!
    record = LabsRecord(
      defaults: Self.settings(for: mode),
      folder: FileManager.default.temporaryDirectory.appending(path: "WorldLine"))
    monitor = InputMonitor(
      secureInputEnabled: { [hidesKeys] in hidesKeys.withLock { $0 } },
      isOwnAppFrontmost: { false }, voiceShortcuts: { nil }, readCapsLock: { false },
      keyboardID: { view.keyboard() })
    var parts = SuggestionSession.Parts()
    parts.loadEngine = { [engine] in engine }
    parts.makeReader = { [focusMoved] in
      SuggestionReader(
        app: { _ in
          WorldApp {
            let answer = OSAllocatedUnfairLock<WorldApp.Focused>(initialState: (.failure, nil))
            view.ask {
              let focused = view.focused()
              answer.withLock { $0 = focused }
            }
            return answer.withLock { $0 }
          }
        },
        watch: { _, changed in
          focusMoved.withLock { $0 = changed }
          return NSObject()
        })
    }
    parts.makeDisplay = { [display] in display }
    parts.makeSpellingDisplay = { PretendSpellingDisplay() }
    parts.keyTable = { testKeyTable }
    parts.layout = { KeyboardLayout(sourceID: view.keyboard()) }
    parts.select = { view.select($0.rawValue) }
    parts.uncertain = { [weak self] in self?.warnings += 1 }
    parts.commands = commands
    parts.beginAcceptance = { outcome }
    parts.bundle = { "test.app.\($0)" }
    parts.secureInput = { view.hidesKeys() }
    parts.front = { view.front().map { ($0, "app") } }
    parts.coverage = { _, _ in .extended }
    parts.prepareFocus = { _ in }
    parts.screens = {
      let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)
      return [.init(whole: screen, usable: screen)]
    }
    parts.now = { [weak self] in self?.now ?? .now }
    parts.pause = { _ in try? await Task.sleep(for: .milliseconds(1)) }
    (parts.system, parts.workspace) = (NotificationCenter(), NotificationCenter())
    labs = LabsSuggestions(input: monitor, record: record, parts: parts)
  }

  func open() async {
    labs.update()
    while labs.session == nil { await Task.yield() }
    await settle()
  }

  func close() {
    labs.stop()
    let engine = engine
    Task {
      await engine.reset()
      Self.engines.append(engine)
    }
  }

  /// Everything that the line has begun is over.
  func settle() async {
    await session?.look?.value
    await session?.work?.value
  }

  func moveFocus() { focusMoved.withLock { $0 }?() }
  func setHidesKeys(_ hides: Bool) { hidesKeys.withLock { $0 = hides } }
  func skip(_ time: Duration) { ahead += time }
  func pass(_ time: Duration) {
    skip(time)
    session?.tick()
  }

  // MARK: What the event tap hears

  private func handle(_ type: CGEventType, _ event: CGEvent) {
    // As a real key has it.
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    _ = monitor.handle(type, event, now: now)
  }

  func key(_ code: UInt16, _ flags: CGEventFlags = []) {
    for isDown in [true, false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: isDown)!
      event.flags = flags
      handle(isDown ? .keyDown : .keyUp, event)
    }
  }

  func click() {
    let place = CGPoint(x: 900, y: 700)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
      handle(
        type,
        CGEvent(
          mouseEventSource: nil, mouseType: type, mouseCursorPosition: place, mouseButton: .left)!)
    }
  }

  func scroll() {
    let event = CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0)!
    event.location = CGPoint(x: 900, y: 700)
    handle(.scrollWheel, event)
  }

  func press(_ action: ShortcutAction) {
    let shortcut = Preferences.shortcut(action)
    key(UInt16(shortcut.key), CGEventFlags(rawValue: shortcut.modifiers))
  }

  /// A letter that a person types. What no key gives is news from elsewhere to the line.
  func type(_ unit: UInt16, in layout: KeyboardLayout?) {
    guard let layout, let key = Self.keys[layout]?[unit] else { return monitor.note(.interruption) }
    self.key(key.code, key.shift ? .maskShift : [])
  }

  // MARK: The two layouts

  private static let keys: [KeyboardLayout: [UInt16: (code: UInt16, shift: Bool)]] = {
    var keys: [KeyboardLayout: [UInt16: (code: UInt16, shift: Bool)]] = [:]
    for layout in [KeyboardLayout.english, .thai] {
      for shift in [true, false] {
        for code in 0..<UInt16(128) {
          let unit = testKeyTable.unit(code, shift: shift, layout: layout)
          if unit != 0 { keys[layout, default: [:]][unit] = (code, shift) }
        }
      }
    }
    return keys
  }()

  /// What the keys with these English letters type in a layout.
  static func text(ofKeys letters: String, in layout: KeyboardLayout?) -> String {
    guard let layout else { return letters }
    let units = letters.utf16.map { unit in
      keys[.english]?[unit].map { testKeyTable.unit($0.code, shift: $0.shift, layout: layout) }
        ?? unit
    }
    return String(decoding: units, as: UTF16.self)
  }

  /// The same key gives both, each in one of the two layouts.
  static func isSameKey(_ first: UInt16, _ second: UInt16) -> Bool {
    [KeyboardLayout.english, .thai].contains { layout in
      keys[layout]?[first].map {
        testKeyTable.unit($0.code, shift: $0.shift, layout: layout.opposite) == second
      } == true
    }
  }
}
