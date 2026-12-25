import AppKit
import Testing
import os

@testable import TypingAssistant

// Random orders of keys, clicks and app switches against the event tap. The panels of Pim are only
// a list of facts here, no window opens and no real key is pressed.

private enum Key {
  static let a: Int64 = 0
  static let s: Int64 = 1
  static let c: Int64 = 8
  static let v: Int64 = 9
  static let enter: Int64 = 36
  static let tab: Int64 = 48
  static let space: Int64 = 49
  static let backspace: Int64 = 51
  static let escape: Int64 = 53
  static let keypadEnter: Int64 = 76
  static let f6: Int64 = 97
  static let left: Int64 = 123
  static let right: Int64 = 124
  static let down: Int64 = 125
  static let names: [Int64: String] = [
    a: "A", s: "S", c: "C", v: "V", enter: "Return", tab: "Tab", space: "Space", 2: "D",
    backspace: "Backspace", escape: "Escape", keypadEnter: "Enter", f6: "F6", left: "Left",
    right: "Right", down: "Down", 22: "6", 23: "5", 25: "9", 26: "7", 28: "8", 29: "0",
  ]
}

private let chord: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
/// ⌃D, for somebody who dictates with a key of their own.
private let dictation = Shortcut(key: 2, flags: .maskControl)
private let inResult = CGPoint(x: 50, y: 50)
private let inQuick = CGPoint(x: 250, y: 50)

private enum KeyStep: CustomStringConvertible, Sendable {
  enum Front: String { case app, appWithoutPim, pim }
  case down(Int64)
  case up(Int64)
  case again
  case modifiers(CGEventFlags)
  /// The main queue runs. The next steps with fingers happen while it works on its first items.
  case queue(overlapping: Int)
  /// What Pim waits for goes on: a selection is read, an answer arrives, a picture is taken.
  case answer(Int)
  case front(Front, panelKeepsKeyboard: Bool)
  case pause(Bool)
  case click(CGPoint)
  case drag(ends: Bool)
  case rightClick
  case tapEnds, restart
  case secure(Bool)
  case draftFocus(Bool)
  case resultFocus(Bool)
  case picker(Bool)
  case resultMenu(Bool)

  var isFinger: Bool {
    switch self {
    case .down, .up, .again, .modifiers: true
    default: false
    }
  }

  var description: String {
    func name(_ key: Int64) -> String { Key.names[key] ?? "\(key)" }
    switch self {
    case .down(let key): return "press \(name(key))"
    case .up(let key): return "release \(name(key))"
    case .again: return "the held key repeats"
    case .modifiers(let flags):
      let held = Shortcut(key: Key.a, flags: flags).label(thai: false).dropLast()
      return held.isEmpty ? "release the modifiers" : "hold \(held)"
    case .queue(0): return "the main queue runs"
    case .queue(let count): return "the main queue runs, the next \(count) steps come meanwhile"
    case .answer(let kind): return "Pim goes on (\(kind))"
    case .front(let front, let keeps):
      return "switch to \(front.rawValue)" + (keeps ? ", a panel keeps the keyboard" : "")
    case .pause(let on): return on ? "pause Pim" : "resume Pim"
    case .click(let point):
      return
        "click in \(point == inResult ? "the result" : point == inQuick ? "Quick Actions" : "the app")"
    case .drag(let ends): return ends ? "end the drag" : "start to drag"
    case .rightClick: return "right click on the overlay"
    case .tapEnds: return "macOS stops the listener and Pim starts it again"
    case .restart: return "the listener is stopped and started"
    case .secure(let on):
      return on ? "a password field takes the keys" : "the password field is left"
    case .draftFocus(let on): return on ? "click into the draft" : "leave the draft"
    case .resultFocus(let on): return on ? "click into the result" : "leave the result"
    case .picker(let on): return on ? "open a menu of the draft" : "close the menu of the draft"
    case .resultMenu(let on):
      return on ? "open a menu of the result" : "close the menu of the result"
    }
  }
}

/// The panels, the session and the capture of Pim as facts, connected as `AppDelegate` does it.
@MainActor private final class PanelFacts {
  enum Capture { case area, drag, picture, reading }
  enum Quick { case hidden, chooser, draft }
  enum Result { case hidden, working, shown }

  let input: InputMonitor
  private(set) var quick = Quick.hidden
  /// A new number for each chooser or draft that opens.
  private(set) var quickID = 0
  /// The shortcut presses that led to the panel on screen.
  var openedBy: Set<Int> = []
  private var isSetAside = false
  private(set) var picking = false
  private(set) var chooserHasKeyboard = false
  private(set) var keyboardMode: InputMonitor.QuickMode? {
    didSet { if !picking { report(keyboardMode) } }
  }
  /// The press whose selection is still being read.
  private(set) var opening: Int?
  private(set) var result = Result.hidden
  private(set) var resultHasKeyboard = false
  private(set) var resultMenu = false
  private(set) var capture: (id: UUID, action: ShortcutAction, phase: Capture)?
  var front = KeyStep.Front.app
  var paused = false
  private(set) var copies: [UUID] = []

  init(_ input: InputMonitor) { self.input = input }

  var quickIsVisible: Bool { quick != .hidden && !isSetAside }
  var canEscape: Bool {
    opening != nil || result != .hidden || quickIsVisible || capture != nil
  }
  var isActive: Bool { !paused && front != .appWithoutPim }
  var ownsKeyboard: Bool {
    keyboardMode == .editor && !picking && quickIsVisible || resultHasKeyboard && !resultMenu
  }

  private func report(_ mode: InputMonitor.QuickMode?) {
    input.quickMode = mode
    refreshRouting()
  }
  func refreshRouting() {
    if input.quickMode == .opening && opening == nil { input.quickMode = nil }
    input.trackScreenCapture(capture?.id, copiesText: capture?.action == .captureText)
    input.dismissesAIOnEscape = canEscape
  }
  private func workChanged() {
    input.hasActiveSessionWork = opening != nil || result == .working
    refreshRouting()
  }

  // MARK: Quick Actions

  private func show(chooser: Bool, for press: Int?) {
    if quickIsVisible, quick == .draft, chooser {
      // A chooser never replaces a draft in use.
      if keyboardMode == .editor { return }
    }
    if quickIsVisible, quick == .draft, !chooser {
      if let press { openedBy.insert(press) }
      keyboardMode = .editor
      return
    }
    quick = chooser ? .chooser : .draft
    quickID += 1
    openedBy = press.map { [$0] } ?? []
    isSetAside = false
    chooserHasKeyboard = false
    keyboardMode = chooser ? .menu : .editor
  }
  func hideQuick() {
    guard quick != .hidden else { return }
    quick = .hidden
    isSetAside = false
    chooserHasKeyboard = false
    picking = false
    keyboardMode = nil
  }
  func releaseChooserKeys() { if keyboardMode == .menu { keyboardMode = nil } }
  private func setAside() {
    guard !isSetAside else { return }
    guard quick == .draft else { return hideQuick() }
    isSetAside = true
    picking = false
    keyboardMode = nil
  }
  private func bringBack() { isSetAside = false }
  private func targetChanged(panelKeepsKeyboard: Bool) {
    guard quickIsVisible else { return }
    keyboardMode = panelKeepsKeyboard && (quick == .draft || chooserHasKeyboard) ? .editor : nil
  }
  private func quickTakes(_ action: ShortcutAction, press: Int) -> Bool {
    guard quickIsVisible, action == .quickActions || keyboardMode != nil else { return false }
    openedBy.insert(press)
    if action == .quickActions {
      if quick == .chooser {
        if !(chooserHasKeyboard && keyboardMode == .editor) { keyboardMode = .menu }
      } else {
        keyboardMode = .editor
      }
    } else if quick == .chooser {
      choose()
    }
    return true
  }
  private func choose() {
    hideQuick()
    setResult(.working)
  }
  func take(_ key: InputMonitor.QuickKey) {
    guard quickIsVisible, isActive else { return }
    switch key {
    case .paste:
      if quick == .chooser { quick = .draft }
      keyboardMode = .editor
    case .enter:
      guard quick == .chooser else { return }
      chooserHasKeyboard = true
      keyboardMode = .editor
    case .confirm: if quick == .chooser { choose() }
    case .left, .right: break
    }
  }
  func setDraftFocus(_ inside: Bool) {
    guard quickIsVisible, !picking else { return }
    if inside {
      if quick == .chooser { chooserHasKeyboard = true }
      keyboardMode = .editor
      setResultFocus(false)
    } else if keyboardMode == .editor {
      keyboardMode = nil
    }
  }
  func setPicking(_ open: Bool) {
    guard quickIsVisible, open != picking, !open || keyboardMode == .editor else { return }
    picking = open
    report(open ? .picking : keyboardMode)
  }

  // MARK: The result

  func setResultFocus(_ inside: Bool) {
    guard result == .shown || !inside, inside != resultHasKeyboard else { return }
    if inside { setDraftFocus(false) }
    resultHasKeyboard = inside
    input.resultHasKeyboard = inside
  }
  func setResultMenu(_ open: Bool) {
    guard result == .shown || !open, open != resultMenu else { return }
    resultMenu = open
    input.resultMenuTracking = open
  }
  private func setResult(_ next: Result) {
    if next != .shown {
      setResultMenu(false)
      setResultFocus(false)
    }
    result = next
    var targets = InputMonitor.ScrollTargets()
    if next != .hidden {
      targets.result = .init(id: UUID(), bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
    }
    input.scrollTargets = targets
    workChanged()
  }

  // MARK: Screen capture

  private func closeOverlay() {
    input.awaitsRegion = false
    input.selectingScreenText = false
  }
  func cancelCapture() {
    guard let old = capture else { return }
    capture = nil
    if old.phase != .reading {
      closeOverlay()
      if old.action == .screenshot { bringBack() }
    }
    refreshRouting()
  }
  func startDrag() {
    guard capture?.phase == .area else { return }
    capture?.phase = .drag
    input.awaitsRegion = false
  }
  func finishDrag(valid: Bool) {
    guard capture?.phase == .drag || capture?.phase == .area else { return }
    guard valid else { return cancelCapture() }
    capture?.phase = .picture
    closeOverlay()
  }

  // MARK: What `AppDelegate` does

  /// The app in front heard a key, a click or a move that ends what Pim prepared.
  func inputArrived(outside: Bool = true) {
    if outside { releaseChooserKeys() }
    if opening != nil { opening = nil }
    workChanged()
  }
  func run(_ action: ShortcutAction, press: Int, id: UUID?) {
    defer { if action.isAI || action.isScreenCapture { refreshRouting() } }
    guard isActive else { return }
    if capture?.phase == .reading { cancelCapture() }
    if let active = capture {
      let again = active.action == action && (active.phase == .area || active.phase == .drag)
      cancelCapture()
      if again { return }
    }
    if action.isScreenCapture {
      guard front == .app else { return }
      opening = nil
      setResult(.hidden)
      if action == .captureText { releaseChooserKeys() } else { setAside() }
      capture = (id ?? UUID(), action, .area)
      if action == .captureText { input.selectingScreenText = true }
      input.awaitsRegion = true
      refreshRouting()
      return
    }
    if action.isAI, quickTakes(action, press: press) { return }
    guard front == .app else { return }
    if resultHasKeyboard { setResultFocus(false) }
    if !action.isAI {
      releaseChooserKeys()
      opening = nil
      if result == .working { setResult(.hidden) }
      workChanged()
      return
    }
    if result == .working { setResult(.hidden) }
    opening = press
    workChanged()
  }
  func goOn(_ kind: Int) {
    if let current = capture {
      switch current.phase {
      case .area, .drag: return
      case .picture:
        if current.action == .captureText {
          capture?.phase = .reading
        } else {
          capture = nil
          hideQuick()
          show(chooser: false, for: nil)
        }
      case .reading:
        if input.allowsScreenCopy(current.id) { copies.append(current.id) }
        capture = nil
      }
      refreshRouting()
      return
    }
    if let press = opening {
      opening = nil
      // The session tells about its work before the panel appears.
      switch kind % 4 {
      case 0:
        setResult(.hidden)
        show(chooser: true, for: press)
      case 1:
        setResult(.hidden)
        show(chooser: false, for: press)
      case 2: setResult(.working)
      default: break
      }
      workChanged()
      return
    }
    guard result == .working else { return }
    switch kind % 4 {
    case 0, 1: setResult(.shown)
    case 2:
      // Pim could not tell the language and asks.
      setResult(.hidden)
      show(chooser: true, for: nil)
    default: setResult(.hidden)
    }
  }
  func escape() {
    defer { refreshRouting() }
    if capture != nil { return cancelCapture() }
    if quickIsVisible, !(opening != nil || result != .hidden) || keyboardMode != nil {
      return hideQuick()
    }
    opening = nil
    setResult(.hidden)
  }
  func bring(_ next: KeyStep.Front, panelKeepsKeyboard: Bool) {
    front = next
    // macOS closes an open menu when another app comes to the front.
    picking = false
    setResultMenu(false)
    setResultFocus(false)
    input.activateApp(enabled: next != .appWithoutPim, bundle: "test.\(next.rawValue)")
    cancelCapture()
    if next == .appWithoutPim {
      setAside()
    } else {
      bringBack()
      targetChanged(panelKeepsKeyboard: panelKeepsKeyboard)
    }
    opening = nil
    if result == .working || next == .appWithoutPim { setResult(.hidden) }
    workChanged()
  }
  func pause(_ on: Bool) {
    guard on != paused else { return }
    paused = on
    if on {
      cancelCapture()
      input.paused = true
      hideQuick()
      opening = nil
      if result == .working { setResult(.hidden) }
      workChanged()
    } else {
      input.activateApp(enabled: front != .appWithoutPim, bundle: "test.\(front.rawValue)")
      input.paused = false
      targetChanged(panelKeepsKeyboard: false)
      if quick == .chooser { hideQuick() }
      workChanged()
    }
  }
  func restart() {
    input.stop()
    targetChanged(panelKeepsKeyboard: false)
    if quick == .chooser { hideQuick() }
    cancelCapture()
    workChanged()
  }
}

@MainActor private final class KeyDesk {
  private enum Receiver { case app, panel }
  private enum Heard: Equatable {
    case typed(String)
    case moved
  }
  private struct Press {
    let receiver: Receiver
    /// A window of Pim itself, such as Settings, gets its keys as in any app.
    let inPanel: Bool
    let taken: Bool
    var isDictation = false
    /// The app in front when it was pressed.
    let visit: Int
    /// Pim took a repeat of a press that the app got.
    var lostRepeat = false
    /// A panel of Pim got a repeat of a press that the app got.
    var repeatedInPanel = false
    /// Pim lost or gave up the keyboard since then.
    let listener: Int
  }

  private let steps: [KeyStep]
  private var next = 0
  private var overlapping = 0
  private let ownFront = OSAllocatedUnfairLock(initialState: false)
  let input: InputMonitor
  let facts: PanelFacts
  private var fingers: [Int64: Press] = [:]
  private var repeating: Int64?
  private var modifiers: CGEventFlags = []
  private var secure = false
  private var listener = 0
  private var visit = 0
  private var lostDictationRelease = false
  private var now = ContinuousClock.now

  /// Shortcuts that Pim took and main has not carried out.
  private var queued: [(action: ShortcutAction, press: Int, escaped: Bool)] = []
  private var presses = 0
  private var heard: [Heard] = []
  private var lastHeard: Heard?
  private var quickKeys: [(key: InputMonitor.QuickKey, panel: Int?, press: Int?)] = []
  private var stoppedCopies: Set<UUID> = []
  private var broken: BrokenRule?
  private let dictates: Bool
  private var dictating = false

  init(_ steps: [KeyStep], dictates: Bool) {
    self.steps = steps
    self.dictates = dictates
    input = InputMonitor(
      secureInputEnabled: { false },
      isOwnAppFrontmost: { [ownFront] in ownFront.withLock { $0 } },
      voiceShortcuts: {
        dictates
          ? VoiceShortcuts(hold: .fn, twice: .fn, single: dictation, followsHold: false) : nil
      },
      readCapsLock: { false }, keyboardID: { "com.apple.keylayout.ABC" },
      mayRunTap: { true }, restoreCapsLock: { _ in })
    facts = PanelFacts(input)
    connect()
  }

  /// Written down one by one in KeyReleaseTests.swift. A line goes when its fault is repaired.
  private static let known: Set<String> = [
    "T1 the app got the press of Escape but not its release",
    "T1 a repeat that Pim took kept the release from the app",
    "T1 a repeat in a panel of Pim kept the release from the app",
    "T1 the app got the release of a dictation key that Pim took",
    "T3 a repeat of a dictation key that Pim took reached the app",
    "T1 a dictation key that is not known to be up took the next release",
    "T1 the app got the release of an Escape from before the switch that Pim took",
    "T3 a repeat of an Escape from before the switch that Pim took reached the app",
  ]

  private func fail(_ rule: String, _ detail: String = "") {
    guard broken == nil, !Self.known.contains(rule) else { return }
    broken = BrokenRule(rule: rule, detail: detail)
  }

  // MARK: Main

  private func connect() {
    var press = 0
    input.onAction = { [unowned self] action in
      overlap()
      guard let first = queued.first, first.action == action else {
        return fail("T6 an action that nobody asked for", "\(action), waiting \(queued)")
      }
      press = first.press
    }
    input.onActionAtPoint = { [unowned self] action, _, id in
      facts.run(action, press: press, id: id)
      overlap()
      // Until here the tap still counts the shortcut as one that main carries out.
      guard !queued.isEmpty else { return }
      if queued.removeFirst().escaped, action == .captureText, let id { stoppedCopies.insert(id) }
    }
    input.onTyping = { [unowned self] text, _, _ in
      overlap()
      hear(.typed(text))
      if input.quickMode != .editor {
        facts.releaseChooserKeys()
        facts.inputArrived()
      }
      overlap()
    }
    input.onInvalidate = { [unowned self] in
      overlap()
      hear(.moved)
      facts.inputArrived()
      overlap()
    }
    input.onDismissAI = { [unowned self] in
      overlap()
      facts.escape()
      overlap()
    }
    input.onCaptureWindow = { [unowned self] in
      overlap()
      if facts.capture?.phase == .area { facts.finishDrag(valid: true) }
      overlap()
    }
    input.onEnterResult = { [unowned self] in
      overlap()
      facts.setResultFocus(true)
      overlap()
    }
    input.onQuickKey = { [unowned self] key in
      deliver(key)
      facts.take(key)
      overlap()
    }
    input.onVoice = { [unowned self] action in
      if action.startsSession {
        guard facts.isActive, facts.front == .app, facts.opening == nil else {
          return input.resetVoice()
        }
        dictating = true
      } else if action != .edit {
        dictating = false
        input.resetVoice()
      }
    }
  }

  /// Fingers do not wait for main.
  private func overlap() {
    guard overlapping > 0, next < steps.count, steps[next].isFinger else { return }
    overlapping -= 1
    next += 1
    finger(steps[next - 1])
  }

  private func expect(_ event: Heard) {
    if event == .moved, heard.last == .moved { return }
    heard.append(event)
  }
  private func hear(_ event: Heard) {
    if event == .moved {
      if heard.first == .moved {
        heard.removeFirst()
      } else if lastHeard != .moved {
        fail("T5 Pim heard a move that nobody made", "still waiting for \(heard)")
      }
    } else {
      if heard.first == event {
        heard.removeFirst()
      } else {
        fail("T5 Pim heard the letters in another order", "\(event) before \(heard)")
      }
    }
    lastHeard = event
  }

  private func deliver(_ key: InputMonitor.QuickKey) {
    let pressed = quickKeys.filter { $0.key == key }
    guard !pressed.isEmpty else {
      return fail("T10 a panel got a key that nobody pressed", "\(key)")
    }
    // Pim drops a key whose panel is gone, so this can be a later one.
    let index = quickKeys.firstIndex { item in
      guard item.key == key else { return false }
      guard facts.quickIsVisible, key != .enter else { return true }
      return item.panel == facts.quickID
        || key == .paste && item.press.map(facts.openedBy.contains) == true
    }
    guard let index else {
      return fail(
        "T10 \(key) went to a panel that was not there when it was pressed",
        "panel \(facts.quickID), pressed at \(pressed.map(\.panel))")
    }
    quickKeys.remove(at: index)
  }

  // MARK: Fingers

  private func shortcut(_ key: Int64, _ flags: CGEventFlags) -> ShortcutAction? {
    let pressed = Shortcut(key: key, flags: flags)
    return ShortcutAction.allCases.first { $0.defaultShortcut == pressed }
  }
  private var receiver: Receiver {
    facts.ownsKeyboard || facts.picking || facts.resultMenu || facts.front == .pim ? .panel : .app
  }
  private var listens: Bool {
    facts.isActive && !facts.picking && !facts.resultMenu && !secure
  }

  /// Whether something that the user started still waits for this key.
  private func waits(for key: Int64) -> Bool {
    let asked = queued.contains { $0.action.isAI }
    let chooser = asked || facts.opening != nil || facts.keyboardMode == .menu
    switch key {
    case Key.escape: return !queued.isEmpty || facts.canEscape || dictates
    case Key.enter, Key.keypadEnter:
      return chooser || facts.capture?.phase == .area
        || queued.contains { $0.action.isScreenCapture }
    case Key.left, Key.right, Key.tab: return chooser && modifiers.isEmpty
    case Key.v: return chooser && modifiers == .maskCommand
    case Key.f6: return modifiers == .maskControl && (chooser || facts.result != .hidden)
    case Key.space: return facts.capture?.action == .captureText
    default: return false
    }
  }

  /// Whether the app would lose its selection or send a message with this key.
  private func wouldHarm(_ key: Int64) -> Bool {
    let last = queued.last
    let isReturn = key == Key.enter || key == Key.keypadEnter
    if isReturn {
      if facts.capture?.phase == .area, queued.isEmpty { return true }
      if let last, last.action.isScreenCapture, !last.escaped { return true }
    }
    let isChoice =
      isReturn && modifiers.isEmpty || (key == Key.left || key == Key.right) && modifiers.isEmpty
      || key == Key.v && modifiers == .maskCommand
    guard isChoice else { return false }
    if let last { return last.action.isAI && !last.action.isScreenCapture && !last.escaped }
    return facts.keyboardMode == .menu || facts.opening != nil && input.quickMode == .opening
  }

  private func event(_ type: CGEventType, _ key: Int64, repeats: Bool = false) -> Bool {
    let event = CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: type == .keyDown)!
    event.flags = modifiers
    if type == .flagsChanged { event.type = .flagsChanged }
    if repeats { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    now = now.advanced(by: .milliseconds(20))
    let before = (event.flags, event.getIntegerValueField(.keyboardEventKeycode), event.type)
    let passed = input.handle(type, event, now: now) != nil
    let after = (event.flags, event.getIntegerValueField(.keyboardEventKeycode), event.type)
    if before != after { fail("T5 an event was changed on its way", "\(before) \(after)") }
    return passed
  }

  private func letter(_ key: Int64) -> String? {
    guard modifiers.isSubset(of: .maskShift) else { return nil }
    let upper = modifiers.contains(.maskShift)
    switch key {
    case Key.a: return upper ? "A" : "a"
    case Key.s: return upper ? "S" : "s"
    case 2: return upper ? "D" : "d"
    case Key.c: return upper ? "C" : "c"
    case Key.v: return upper ? "V" : "v"
    case 22: return upper ? "^" : "6"
    case 23: return upper ? "%" : "5"
    case 25: return upper ? "(" : "9"
    case 26: return upper ? "&" : "7"
    case 28: return upper ? "*" : "8"
    case 29: return upper ? ")" : "0"
    case Key.space: return " "
    default: return nil
    }
  }

  /// What main has to hear about a key that the app got.
  private func note(_ key: Int64) {
    guard receiver == .app || facts.front == .pim, !facts.ownsKeyboard else { return }
    if let letter = letter(key), facts.front == .app, !input.selectingScreenText {
      expect(.typed(letter))
    } else {
      expect(.moved)
    }
  }

  private func finger(_ step: KeyStep) {
    switch step {
    case .down(let key): press(key)
    case .up(let key): release(key)
    case .again: repeatKey()
    case .modifiers(let flags):
      for (flag, key): (CGEventFlags, Int64) in [
        (.maskControl, 59), (.maskAlternate, 58), (.maskShift, 56), (.maskCommand, 55),
      ] where modifiers.contains(flag) != flags.contains(flag) {
        if flags.contains(flag) { modifiers.insert(flag) } else { modifiers.remove(flag) }
        if secure { continue }
        if !event(.flagsChanged, key) { fail("T4 a modifier was taken", "\(key)") }
      }
    default: break
    }
  }

  private func press(_ key: Int64) {
    guard fingers[key] == nil else { return }
    repeating = key
    let to = receiver
    guard !secure else {
      fingers[key] = Press(
        receiver: to, inPanel: to == .panel && facts.front != .pim, taken: false, visit: visit,
        listener: listener)
      return
    }
    let listened = listens
    let action = shortcut(key, modifiers)
    let isDictation = dictates && Shortcut(key: key, flags: modifiers) == dictation
    let owned = facts.ownsKeyboard && action?.isAI != true && action != .captureText
    let acts = action != nil && listened && facts.front != .pim && !owned
    let waiting = waits(for: key)
    let harms = wouldHarm(key)
    let onScreen =
      facts.quickIsVisible && (facts.quick == .chooser || key == Key.v) ? facts.quickID : nil
    let asked = queued.last { $0.action.isAI && !$0.escaped }?.press ?? facts.opening
    let passed = event(.keyDown, key)
    fingers[key] = Press(
      receiver: to, inPanel: to == .panel && facts.front != .pim, taken: !passed,
      isDictation: isDictation && !passed, visit: visit, listener: listener)
    let name = "\(Shortcut(key: key, flags: modifiers).label(thai: false))"
    if passed {
      if acts { fail("T6 a shortcut went past Pim", name) }
      if listened, to == .app, harms { fail("T9 \(name) reached the app", "") }
      if listened { note(key) }
      return
    }
    if !listened { return fail("T12 a key was taken while Pim is off", name) }
    if acts, let action {
      presses += 1
      queued.append((action, presses, false))
      return
    }
    if isDictation { return }
    // A capture started inside a panel waits for Return and Space as well.
    let forCapture =
      [Key.enter, Key.keypadEnter, Key.space].contains(key)
      && (facts.capture != nil || queued.contains { $0.action.isScreenCapture })
    if !waiting || to == .panel && ![Key.escape, Key.v, Key.f6].contains(key) && !forCapture {
      return fail("T4 \(name) was taken although nothing waits for it", "receiver \(to)")
    }
    switch key {
    case Key.escape:
      if queued.isEmpty {
        if let capture = facts.capture, capture.action == .captureText {
          stoppedCopies.insert(capture.id)
        }
      } else {
        queued[queued.count - 1].escaped = true
      }
    case Key.enter, Key.keypadEnter: quickKeys.append((.confirm, onScreen, asked))
    case Key.left: quickKeys.append((.left, onScreen, asked))
    case Key.right: quickKeys.append((.right, onScreen, asked))
    case Key.v: quickKeys.append((.paste, onScreen, asked))
    case Key.tab, Key.f6: quickKeys.append((.enter, onScreen, asked))
    default: break
    }
  }

  private func repeatKey() {
    guard let key = repeating, let press = fingers[key], !secure else { return }
    let to = receiver
    let listened = listens
    let passed = event(.keyDown, key, repeats: true)
    let same = press.listener == listener
    guard passed else {
      if !press.taken { fingers[key]?.lostRepeat = true }
      return
    }
    if press.receiver == .app, !press.taken, to == .panel { fingers[key]?.repeatedInPanel = true }
    if press.taken, same, listened, to == .app {
      fail("T3 a repeat of \(name(key, press)) that Pim took reached the app")
    }
    if press.inPanel, !press.taken, to == .app, same, listened {
      fail("T7 a key held in a panel repeated in the app", "\(key)")
    }
    if listened { note(key) }
  }

  private func name(_ key: Int64, _ press: Press) -> String {
    if press.isDictation { return "a dictation key" }
    if key == Key.escape, press.visit != visit { return "an Escape from before the switch" }
    return Key.names[key] ?? "a key"
  }

  private func release(_ key: Int64) {
    guard let press = fingers.removeValue(forKey: key) else { return }
    if repeating == key { repeating = nil }
    guard !secure else { return }
    let to = receiver
    let listened = listens
    let passed = event(.keyUp, key)
    if press.receiver == .app, !press.taken, !passed {
      return fail(
        press.lostRepeat
          ? "T1 a repeat that Pim took kept the release from the app"
          : press.repeatedInPanel
            ? "T1 a repeat in a panel of Pim kept the release from the app"
            : lostDictationRelease && key == dictation.key
              ? "T1 a dictation key that is not known to be up took the next release"
              : "T1 the app got the press of \(Key.names[key] ?? "a key") but not its release")
    }
    guard press.listener == listener, listened, to == .app, passed else { return }
    if press.taken {
      if press.isDictation { lostDictationRelease = true }
      return fail("T1 the app got the release of \(name(key, press)) that Pim took")
    }
    if press.inPanel {
      fail("T7 the app got the release of a key pressed in a panel", "\(key)")
    }
  }

  // MARK: The other steps

  private func mouse(_ point: CGPoint) {
    let event = CGEvent(
      mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point,
      mouseButton: .left)!
    event.flags = modifiers
    let listened = facts.isActive && !facts.picking && !facts.resultMenu
    if input.handle(.leftMouseDown, event, now: now) == nil { fail("T4 a click was taken") }
    event.type = .leftMouseUp
    if input.handle(.leftMouseUp, event, now: now) == nil { fail("T4 a click was taken") }
    if listened, !(point == inResult && facts.result != .hidden) { expect(.moved) }
  }

  /// Everything that was on its way belongs to the app before.
  private func forgetQueue() {
    queued.removeAll()
    heard.removeAll()
    quickKeys.removeAll()
    lastHeard = .moved
  }

  private func perform(_ step: KeyStep) async {
    switch step {
    case .down, .up, .again, .modifiers: finger(step)
    case .queue(let count):
      overlapping = count
      await drainInputQueue()
      overlapping = 0
    case .answer(let kind): facts.goOn(kind)
    case .front(let front, let keeps):
      if facts.paused { return }
      ownFront.withLock { $0 = front == .pim }
      visit += 1
      if front == .appWithoutPim || !facts.isActive { listener += 1 }
      forgetQueue()
      facts.bring(front, panelKeepsKeyboard: keeps && front != .appWithoutPim)
    case .pause(let on):
      guard on != facts.paused else { return }
      listener += 1
      if !on { forgetQueue() }
      facts.pause(on)
    case .click(let point): mouse(point)
    case .drag(let ends): if ends { facts.finishDrag(valid: true) } else { facts.startDrag() }
    case .rightClick:
      if facts.capture?.phase == .area || facts.capture?.phase == .drag { facts.cancelCapture() }
    case .tapEnds:
      listener += 1
      let event = CGEvent(source: nil)!
      _ = input.handle(.tapDisabledByTimeout, event, now: now)
      expect(.moved)
    case .restart:
      listener += 1
      forgetQueue()
      facts.restart()
    case .secure(let on):
      if on != secure { listener += 1 }
      secure = on
    case .draftFocus(let inside): facts.setDraftFocus(inside)
    case .resultFocus(let inside): facts.setResultFocus(inside)
    case .picker(let open): facts.setPicking(open)
    case .resultMenu(let open): facts.setResultMenu(open)
    }
  }

  func run() async throws {
    while next < steps.count, broken == nil {
      next += 1
      await perform(steps[next - 1])
      try check()
    }
    try await rest()
  }

  private func check() throws {
    if let broken { throw broken }
    if let copy = facts.copies.first(where: stoppedCopies.contains) {
      throw BrokenRule(rule: "T11 a copy went on after Escape", detail: "\(copy)")
    }
  }

  private func tap(_ key: Int64, _ flags: CGEventFlags = []) {
    finger(.modifiers(flags))
    press(key)
    release(key)
    finger(.modifiers([]))
  }

  /// The user lets go, waits, closes everything of Pim and goes on typing.
  private func rest() async throws {
    overlapping = 0
    secure = false
    for key in fingers.keys.sorted() { release(key) }
    finger(.modifiers([]))
    try check()
    facts.setPicking(false)
    facts.setResultMenu(false)
    if facts.paused { await perform(.pause(false)) }
    if facts.front != .app { await perform(.front(.app, panelKeepsKeyboard: false)) }
    for kind in 0..<3 {
      await drainInputQueue()
      if facts.capture?.phase == .drag { facts.finishDrag(valid: true) }
      facts.goOn(kind == 0 ? 2 : 0)
    }
    await drainInputQueue()
    try check()
    for _ in 0..<8 where facts.canEscape {
      tap(Key.escape)
      await drainInputQueue()
    }
    try check()
    if facts.canEscape { throw BrokenRule(rule: "T8 Escape does not close everything") }
    let open = [
      ("quickMode", input.quickMode != nil), ("awaitsRegion", input.awaitsRegion),
      ("selectingScreenText", input.selectingScreenText),
      ("dismissesAIOnEscape", input.dismissesAIOnEscape),
      ("screenCaptureID", input.screenCaptureID != nil),
      ("pending letters", input.pendingTypingUnits != 0),
      ("pending input", input.hasPendingInput),
      ("a queued shortcut", !queued.isEmpty), ("a letter or a move", !heard.isEmpty),
    ].filter(\.1).map(\.0)
    if !open.isEmpty { throw BrokenRule(rule: "T8 Pim still waits at the end", detail: "\(open)") }
    quickKeys.removeAll()
    let probes: [(Int64, CGEventFlags)] = [
      (Key.enter, []), (Key.enter, .maskCommand), (Key.keypadEnter, []), (Key.tab, []),
      (Key.escape, []), (Key.left, []), (Key.right, []), (Key.v, .maskCommand),
      (Key.f6, .maskControl), (Key.space, []), (Key.a, []), (Key.backspace, []),
    ]
    // Dictation listens for Escape by itself.
    for (key, flags) in probes where !(dictates && key == Key.escape) { tap(key, flags) }
    await drainInputQueue()
    try check()
    if !heard.isEmpty {
      throw BrokenRule(rule: "T5 a letter or a move got lost", detail: "\(heard)")
    }
  }
}

// MARK: Orders

/// Mostly what people do, often too early, sometimes too late or twice.
private func keyOrder(_ dice: inout SeededDice) -> [KeyStep] {
  var steps: [KeyStep] = []
  let actions = ShortcutAction.allCases
  let quickKeys = [
    Key.enter, Key.enter, Key.keypadEnter, Key.left, Key.right, Key.tab, Key.escape, Key.escape,
  ]
  func settle(_ dice: inout SeededDice) {
    if dice.chance(55) {
      steps.append(.queue(overlapping: dice.chance(40) ? dice.number(1...4) : 0))
    }
  }
  func press(_ key: Int64, _ flags: CGEventFlags, _ dice: inout SeededDice) {
    if !flags.isEmpty { steps.append(.modifiers(flags)) }
    steps.append(.down(key))
    if dice.chance(20) { steps.append(.queue(overlapping: 0)) }
    if dice.chance(20) { for _ in 0..<dice.number(1...2) { steps.append(.again) } }
    let lateRelease = dice.chance(15)
    let modifiersFirst = !flags.isEmpty && dice.chance(40)
    if modifiersFirst { steps.append(.modifiers([])) }
    if modifiersFirst, dice.chance(25) { steps.append(.again) }
    if !lateRelease { steps.append(.up(key)) }
    if !flags.isEmpty, !modifiersFirst { steps.append(.modifiers([])) }
  }
  let count = dice.number(3...12)
  for _ in 0..<count {
    let kind = dice.weighted([
      (26, 0), (20, 1), (14, 2), (16, 3), (6, 4), (5, 5), (3, 6), (2, 7), (2, 8), (6, 9), (4, 10),
      (3, 11),
    ])
    switch kind {
    case 0:
      let action = dice.one(of: actions)
      let shortcut = action.defaultShortcut
      press(shortcut.key, CGEventFlags(rawValue: shortcut.modifiers), &dice)
    case 1:
      let key = dice.one(of: quickKeys)
      // The keys of the shortcut can still be held.
      let flags: CGEventFlags = dice.weighted([
        (80, []), (8, .maskCommand), (6, chord), (6, .maskShift),
      ])
      press(key, flags, &dice)
    case 2: press(Key.v, .maskCommand, &dice)
    case 3: steps.append(.answer(dice.number(0...3)))
    case 4: press(dice.one(of: [Key.a, Key.s, Key.space, Key.space, Key.down]), [], &dice)
    case 5:
      steps.append(.click(dice.one(of: [inResult, inQuick, CGPoint(x: 500, y: 500)])))
    case 6:
      steps.append(
        .front(
          dice.weighted([(60, .app), (20, .appWithoutPim), (20, .pim)]),
          panelKeepsKeyboard: dice.chance(40)))
    case 7:
      steps.append(.pause(true))
      if dice.chance(60) { steps.append(.queue(overlapping: 0)) }
      steps.append(.pause(false))
    case 8: steps.append(dice.one(of: [.tapEnds, .restart, .secure(true), .secure(false)]))
    case 9:
      steps.append(
        dice.one(of: [
          .drag(ends: false), .drag(ends: true), .rightClick, .draftFocus(true),
          .draftFocus(false), .resultFocus(true), .resultFocus(false), .picker(true),
          .picker(false), .resultMenu(true), .resultMenu(false),
        ]))
    case 10: press(Key.f6, .maskControl, &dice)
    default: press(dictation.key, .maskControl, &dice)
    }
    settle(&dice)
    // A key can stay down while something of Pim opens or closes.
    if dice.chance(15) { steps.append(.again) }
    if dice.chance(12) { steps.append(.up(dice.one(of: quickKeys + [Key.v, Key.space]))) }
  }
  return steps
}

/// Only letters, moves and clicks. Pim must be as good as absent.
private func plainOrder(_ dice: inout SeededDice) -> [KeyStep] {
  var steps: [KeyStep] = []
  let keys = [
    Key.a, Key.s, Key.c, Key.space, Key.enter, Key.tab, Key.escape, Key.left, Key.down,
    Key.keypadEnter, Key.f6, Key.backspace, Key.v,
  ]
  for _ in 0..<dice.number(5...25) {
    let step: KeyStep = dice.weighted([
      (40, .down(dice.one(of: keys))), (30, .up(dice.one(of: keys))), (8, .again),
      (6, .modifiers([])), (4, .modifiers(.maskCommand)),
      (4, .modifiers([.maskAlternate, .maskCommand])),
      (10, .queue(overlapping: dice.number(0...5))), (4, .click(CGPoint(x: 500, y: 500))),
      (2, .click(inResult)), (1, .front(.app, panelKeepsKeyboard: false)),
    ])
    steps.append(step)
  }
  return steps
}

@MainActor private func preserveKeySettings() -> @MainActor () -> Void {
  let keys = ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" } + ["aiEnabled", "voice"]
  let restore = preserveDefaults(keys)
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  return restore
}

@Test @MainActor func noOrderOfKeysTearsAPressApartOrLeavesPimWaiting() async {
  let restore = preserveKeySettings()
  defer { restore() }
  await RandomOrders.check("keys", sequences: 150, make: keyOrder) { steps in
    try await KeyDesk(steps, dictates: false).run()
  }
}

@Test @MainActor func dictationKeysKeepTheSameRules() async {
  let restore = preserveKeySettings()
  defer { restore() }
  await RandomOrders.check("dictation keys", sequences: 30, make: keyOrder) { steps in
    try await KeyDesk(steps, dictates: true).run()
  }
}

@Test @MainActor func withoutAShortcutEveryKeyPassesInOrder() async {
  let restore = preserveKeySettings()
  defer { restore() }
  await RandomOrders.check("plain typing", sequences: 50, make: plainOrder) { steps in
    try await KeyDesk(steps, dictates: false).run()
  }
}
