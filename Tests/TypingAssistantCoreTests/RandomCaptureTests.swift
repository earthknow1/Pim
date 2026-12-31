import AppKit
import Testing

@testable import TypingAssistant

// Random orders around a screen capture, through the connections of the app. The overlays are made
// but never shown, no screen is read, and the clipboard is a private one.

private enum CaptureStep: CustomStringConvertible, Sendable {
  case shortcut(ShortcutAction)
  case down(CGKeyCode, CGEventFlags)
  case up(CGKeyCode)
  case again
  case queue
  /// The oldest question to the system is answered: the window in front, a picture or its text.
  case window
  case picture(fails: Bool)
  case text(fails: Bool)
  case front(CGWindowID?, covered: Bool)
  case mouseDown, mouseDragged, mouseUp, rightClick
  case switchApp(pimIsOn: Bool)
  case displaysChange
  case allowed(Bool)
  case someoneCopies

  var description: String {
    func name(_ key: CGKeyCode) -> String {
      Shortcut(key: Int64(key), flags: []).keyName ?? "key \(key)"
    }
    return switch self {
    case .shortcut(let action): "press the shortcut for \(action.rawValue)"
    case .down(let key, let flags):
      "press \(Shortcut(key: Int64(key), flags: flags).label(thai: false))"
    case .up(let key): "release \(name(key))"
    case .again: "the held key repeats"
    case .queue: "the main queue runs"
    case .window: "macOS names the window in front"
    case .picture(let fails): fails ? "the picture fails" : "the picture is taken"
    case .text(let fails): fails ? "the text cannot be read" : "the text is read"
    case .front(let window, let covered):
      window.map { "window \($0) comes to the front" + (covered ? ", covered" : "") }
        ?? "no window is in front"
    case .mouseDown: "press the mouse on the overlay"
    case .mouseDragged: "drag"
    case .mouseUp: "let the mouse go"
    case .rightClick: "right click on the overlay"
    case .switchApp(let on): on ? "switch to another app" : "switch to an app without Pim"
    case .displaysChange: "the displays change"
    case .allowed(let on): on ? "captures are allowed" : "captures are not allowed"
    case .someoneCopies: "something else is copied"
    }
  }
}

/// Answers that come when the test wants them to.
private actor Waiting<Value: Sendable> {
  private var asked: [CheckedContinuation<Value, any Error>] = []
  private var isOpen = false
  private let usual: @Sendable () -> Value

  init(_ usual: @escaping @Sendable () -> Value) { self.usual = usual }
  func ask() async throws -> Value {
    if isOpen { return usual() }
    return try await withCheckedThrowingContinuation { asked.append($0) }
  }
  func answer(fails: Bool) {
    guard !asked.isEmpty else { return }
    let first = asked.removeFirst()
    if fails {
      first.resume(throwing: QuickInput.Failure.unreadable)
    } else {
      first.resume(returning: usual())
    }
  }
  func open() {
    isOpen = true
    for question in asked { question.resume(returning: usual()) }
    asked.removeAll()
  }
}

@MainActor private final class CaptureOrders {
  private nonisolated static let text = "Quarterly report"
  private let desk: Desk
  private let windows = Waiting { () }
  private let pictures = Waiting { () }
  private let texts: Waiting<String>
  private let image: CGImage
  private let refresh: () -> Void

  private var front: (number: CGWindowID, covered: Bool)? = (7, false)
  private var chosen: FrontWindow?
  private var wasChosenByReturn: Bool { chosen != nil }
  private var fingers: [CGKeyCode: (toApp: Bool, pimWasOn: Int)] = [:]
  private var repeating: CGKeyCode?
  private var pimStops = 0
  private var pimIsOn = true
  private var isDragging = false
  private var allowed = true
  private var queued: [ShortcutAction] = []

  private var starts = 0
  private var ends = 0
  /// Captures that the user or the system ended before their picture or text.
  private var over: Set<UUID> = []
  private var pictured: [UUID] = []
  private var revision = 0
  private var broken: BrokenRule?

  init() throws {
    let texts = Waiting { Self.text }
    self.texts = texts
    desk = try Desk(voiceOver: false, recognize: { _ in try await texts.ask() })
    let context = try #require(
      CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    image = try #require(context.makeImage())
    refresh = desk.capture.onEnd
    desk.input.refreshState()
    connect()
    someoneCopies()
  }

  private func fail(_ rule: String, _ detail: String = "") {
    if broken == nil { broken = BrokenRule(rule: rule, detail: detail) }
  }

  private func windowInFront(_ ignored: Set<CGWindowID>?) -> FrontWindow? {
    guard let front else { return nil }
    let frame = CGRect(x: 40, y: 60, width: 500, height: 300)
    let document: FrontWindow.Listed = (front.number, 100, frame)
    return FrontWindow(
      (100, AXUIElementCreateApplication(100), frame), hasKeyboard: true,
      in: front.covered ? [(1, 200, frame), document] : [document], ignoring: ignored)
  }

  private func connect() {
    let capture = desk.capture
    capture.canCapture = { [unowned self] in allowed && pimIsOn }
    desk.copy.canCopy = { [unowned self] in allowed && pimIsOn }
    capture.onEnd = { [unowned self] in
      ends += 1
      refresh()
    }
    capture.frontWindow = { [unowned self] ignored in
      // The second question comes right before the picture, when the overlay is gone.
      let isLast = !desk.capture.isSelecting
      try? await windows.ask()
      let window = windowInFront(ignored)
      if !isLast {
        chosen = window
        return window
      }
      // Without a window Pim asks ten times with a pause, which only costs time here.
      return window ?? windowInFront([])
        ?? FrontWindow(
          (101, AXUIElementCreateApplication(101), .init(x: 0, y: 0, width: 9, height: 9)),
          hasKeyboard: true, in: [(99, 101, .init(x: 0, y: 0, width: 9, height: 9))], ignoring: [])
    }
    capture.prepare = { [weak self, image] _, ignored, _ in
      let byReturn = await self?.wasChosenByReturn == true
      return { [weak self] in
        guard let self else { throw CancellationError() }
        try await take(ignored, byReturn: byReturn)
        return image
      }
    }
    desk.input.onActionAtPoint = { [unowned self] action, _, id in
      if !queued.isEmpty { queued.removeFirst() }
      run(action, id: id)
      refresh()
    }
  }

  private func take(_ ignored: Set<CGWindowID>?, byReturn: Bool) async throws {
    let id = desk.capture.activeID
    if let id {
      if pictured.contains(id) { fail("S1 one capture takes two pictures") }
      if over.contains(id) { fail("S2 a picture was taken after the end") }
      pictured.append(id)
    } else {
      fail("S2 a picture was taken without a capture")
    }
    if byReturn {
      let now = windowInFront(ignored)
      if now == nil || now != chosen || now?.isCovered == true {
        fail("S3 another window was read than the one in front", "\(String(describing: front))")
      }
    }
    try await pictures.ask()
  }

  /// `AppDelegate.runCommand` and `startScreenshot`, as far as they belong to a capture.
  private func run(_ action: ShortcutAction, id: UUID?) {
    guard pimIsOn else { return }
    stopReading()
    let capture = desk.capture
    if capture.isActive {
      let again = capture.isSelecting && action == capture.destination.action
      stop()
      if again { return }
    }
    guard action.isScreenCapture, allowed else { return }
    isDragging = false
    chosen = nil
    let trace = CommandTrace(action, stage: .region) { _ in }
    if let id { trace.event.traceID = id }
    starts += 1
    capture.start(
      trace: trace,
      destination: action == .captureText
        ? .clipboard(revision: desk.copy.revision) : .translation)
    if !capture.isSelecting { fail("S7 a capture did not start") }
  }

  private func stop() {
    if let id = desk.capture.activeID { over.insert(id) }
    desk.capture.cancel()
    isDragging = false
  }
  private func stopReading() {
    if let id = desk.copy.activeID { over.insert(id) }
    desk.copy.cancel()
  }
  private func someoneCopies() {
    desk.board.clearContents()
    desk.board.setString("mine", forType: .string)
    revision = desk.board.changeCount
  }

  private func key(
    _ type: CGEventType, _ key: CGKeyCode, _ flags: CGEventFlags, again: Bool = false
  )
    -> Bool
  {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown)!
    event.flags = flags
    if again { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    return desk.input.handle(type, event) != nil
  }

  private func press(_ key: CGKeyCode, _ flags: CGEventFlags) {
    guard fingers[key] == nil else { return }
    let isReturn = key == 36 || key == 76
    let selecting = desk.capture.isSelecting
    let waits = selecting && !isDragging
    let shot = queued.last?.isScreenCapture == true
    let escapes = [desk.capture.activeID, desk.copy.activeID].compactMap { $0 }
    let copying = desk.capture.destination.copiesText || desk.copy.isReading
    let passed = self.key(.keyDown, key, flags)
    fingers[key] = (passed, pimStops)
    repeating = key
    if isReturn, pimIsOn {
      if passed, waits || shot { fail("S5 Return reached the app while Pim waits for an area") }
      if !passed, !waits, !queued.contains(where: \.isScreenCapture) {
        fail("S5 Return was taken although no overlay waits", "dragging \(isDragging)")
      }
    }
    if key == 53, !passed, queued.isEmpty {
      // Escape counts from the moment it is pressed, not when main gets to it.
      if copying { over.formUnion(escapes) }
    }
    if key == 53, passed, flags.isEmpty, pimIsOn, !escapes.isEmpty {
      fail("S2 Escape went past a capture")
    }
  }
  private func release(_ key: CGKeyCode) {
    guard let press = fingers.removeValue(forKey: key) else { return }
    if repeating == key { repeating = nil }
    let passed = self.key(.keyUp, key, [])
    if press.toApp, !passed {
      fail("T1 the app got the press but not the release", "key \(key)")
    }
    if !press.toApp, passed, press.pimWasOn == pimStops {
      fail("T1 the app got the release of a key that Pim took", "key \(key)")
    }
  }

  private func settle() async {
    for _ in 0..<3 {
      await drainInputQueue()
      for _ in 0..<12 { await Task.yield() }
    }
  }

  private func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws {
    guard let overlay = desk.capture.overlays.first else { return }
    let event = try #require(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: x), modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    switch type {
    case .leftMouseDown:
      isDragging = true
      chosen = nil
      overlay.mouseDown(with: event)
    case .leftMouseDragged where isDragging: overlay.mouseDragged(with: event)
    case .leftMouseUp where isDragging:
      overlay.mouseUp(with: event)
      isDragging = false
    case .rightMouseDown:
      if let id = desk.capture.activeID { over.insert(id) }
      overlay.rightMouseDown(with: event)
      isDragging = false
    default: break
    }
  }

  private func perform(_ step: CaptureStep) async throws {
    switch step {
    case .shortcut(let action):
      let shortcut = action.defaultShortcut
      let code = CGKeyCode(shortcut.key)
      guard fingers[code] == nil else { return }
      let passed = key(.keyDown, code, CGEventFlags(rawValue: shortcut.modifiers))
      fingers[code] = (passed, pimStops)
      if passed == pimIsOn { fail("T6 the shortcut went the wrong way", action.rawValue) }
      if !passed { queued.append(action) }
      release(code)
    case .down(let key, let flags): press(key, flags)
    case .up(let key): release(key)
    case .again:
      guard let repeating, let press = fingers[repeating] else { return }
      if key(.keyDown, repeating, [], again: true), !press.toApp, press.pimWasOn == pimStops {
        fail("T3 a repeat of a key that Pim took reached the app", "key \(repeating)")
      }
    case .queue: await settle()
    case .window:
      await windows.answer(fails: false)
      await settle()
    case .picture(let fails):
      await pictures.answer(fails: fails)
      await settle()
    case .text(let fails):
      await texts.answer(fails: fails)
      await settle()
    case .front(let number, let covered): front = number.map { ($0, covered) }
    case .mouseDown: try mouse(.leftMouseDown, 50)
    case .mouseDragged: try mouse(.leftMouseDragged, 90)
    case .mouseUp: try mouse(.leftMouseUp, 120)
    case .rightClick: try mouse(.rightMouseDown, 50)
    case .switchApp(let on):
      if !on || !pimIsOn { pimStops += 1 }
      pimIsOn = on
      queued.removeAll()
      desk.input.activateApp(enabled: on, bundle: on ? "test.app" : "test.off")
      stop()
      stopReading()
      refresh()
    case .displaysChange:
      if let id = desk.capture.activeID { over.insert(id) }
      isDragging = false
      NotificationCenter.default.post(
        name: NSApplication.didChangeScreenParametersNotification, object: nil)
    case .allowed(let on): allowed = on
    case .someoneCopies: someoneCopies()
    }
  }

  private func check() throws {
    if let broken { throw broken }
    let input = desk.input
    let capture = desk.capture
    guard capture.isSelecting == !capture.overlays.isEmpty else {
      throw BrokenRule(rule: "S4 an overlay is left")
    }
    guard input.awaitsRegion == (capture.isSelecting && !isDragging) else {
      throw BrokenRule(
        rule: "S5 Pim is wrong about waiting for an area", detail: "waits \(input.awaitsRegion)")
    }
    guard input.selectingScreenText == (capture.isSelecting && capture.destination.copiesText)
    else { throw BrokenRule(rule: "S4 Space belongs to an overlay that is gone") }
    if desk.board.changeCount != revision {
      guard desk.copy.status == .copied, let last = pictured.last, !over.contains(last),
        desk.board.string(forType: .string) == Self.text
      else { throw BrokenRule(rule: "S6 the clipboard changed without a finished copy") }
      revision = desk.board.changeCount
    }
    if ends > starts { throw BrokenRule(rule: "S7 a capture ended twice") }
    if desk.translated.count > pictured.count {
      throw BrokenRule(rule: "S1 one picture was translated twice")
    }
  }

  func run(_ steps: [CaptureStep]) async throws {
    do {
      for step in steps {
        try await perform(step)
        try check()
      }
      try await rest()
    } catch {
      await close()
      throw error
    }
    await close()
  }

  private func close() async {
    await windows.open()
    await pictures.open()
    await texts.open()
    desk.close()
    await settle()
  }

  private func rest() async throws {
    for key in fingers.keys.sorted() { release(key) }
    try check()
    await settle()
    if desk.capture.isSelecting {
      // The user gives up.
      if !pimIsOn { try await perform(.switchApp(pimIsOn: true)) }
      press(53, [])
      release(53)
      await settle()
      try check()
    }
    await windows.open()
    await pictures.open()
    await texts.open()
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while desk.capture.isActive || desk.copy.isReading, ContinuousClock.now < deadline {
      await settle()
    }
    try check()
    guard !desk.capture.isActive, !desk.copy.isReading, ends == starts else {
      throw BrokenRule(rule: "S7 a capture never ended", detail: "\(starts) started, \(ends) ended")
    }
    // The word about the copy stays for a moment, and Escape does not wait for it.
    let input = desk.input
    let open = [
      ("awaitsRegion", input.awaitsRegion), ("selectingScreenText", input.selectingScreenText),
      ("dismissesAIOnEscape", input.dismissesAIOnEscape),
      ("screenCaptureID", input.screenCaptureID != nil), ("quickMode", input.quickMode != nil),
      ("pending input", input.hasPendingInput),
    ].filter(\.1).map(\.0)
    if !open.isEmpty { throw BrokenRule(rule: "S4 Pim still waits at the end", detail: "\(open)") }
    if !pimIsOn { try await perform(.switchApp(pimIsOn: true)) }
    for key: CGKeyCode in [36, 76, 53, 49, 123] {
      press(key, [])
      if fingers[key]?.toApp == false {
        throw BrokenRule(rule: "S4 Pim still takes keys at the end", detail: "key \(key)")
      }
      release(key)
    }
    await settle()
    try check()
  }
}

private func captureOrder(_ dice: inout SeededDice) -> [CaptureStep] {
  var steps: [CaptureStep] = []
  let returns: [CGKeyCode] = [36, 36, 36, 76]
  for _ in 0..<dice.number(3...16) {
    let kind = dice.weighted([
      (20, 0), (22, 1), (8, 2), (14, 3), (12, 4), (12, 5), (8, 6), (12, 7), (3, 8), (2, 9), (3, 10),
      (2, 11), (3, 12),
    ])
    switch kind {
    case 0:
      steps.append(
        .shortcut(
          dice.weighted([(9, .captureText), (7, .screenshot), (2, .undo), (1, .layout)])))
    case 1:
      let key = dice.one(of: returns)
      let flags: CGEventFlags = dice.weighted([(6, []), (1, .maskCommand)])
      steps.append(.down(key, flags))
      if dice.chance(25) { steps.append(.again) }
      if dice.chance(85) { steps.append(.up(key)) }
    case 2: steps += [.down(53, []), .up(53)]
    case 3: steps.append(.window)
    case 4: steps.append(.picture(fails: dice.chance(12)))
    case 5: steps.append(.text(fails: dice.chance(15)))
    case 6:
      steps.append(
        dice.weighted([
          (6, .front(7, covered: false)), (3, .front(8, covered: false)),
          (3, .front(7, covered: true)),
          (1, .front(nil, covered: false)),
        ]))
    case 7:
      steps.append(.mouseDown)
      if dice.chance(75) { steps.append(.mouseDragged) }
      if dice.chance(30) { steps.append(.down(dice.one(of: returns), [])) }
      if dice.chance(80) { steps.append(.mouseUp) }
    case 8: steps.append(.switchApp(pimIsOn: dice.chance(70)))
    case 9: steps.append(.displaysChange)
    case 10: steps.append(.allowed(dice.chance(60)))
    case 11: steps.append(.someoneCopies)
    default: steps.append(.rightClick)
    }
    if dice.chance(55) { steps.append(.queue) }
  }
  return steps
}

@Test @MainActor func aCaptureEndsCleanlyInEveryOrder() async {
  let keys = ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" } + featureKeys
  let restore = preserveDefaults(keys)
  defer { restore() }
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  turnOn(.ai, .captureText)
  await RandomOrders.check("screen capture", sequences: 1, make: captureOrder) { steps in
    try await CaptureOrders().run(steps)
  }
}
