import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

// Return during a screen capture, through the connections of the app. The overlays are made but
// never shown, no screen is read and nothing is said aloud.

private let area = CGRect(x: 40, y: 60, width: 500, height: 300)

/// The document of an app, with other windows over it.
private func document(
  number: CGWindowID = 7, pid: pid_t = 100, element: pid_t = 100, frame: CGRect = area,
  hasKeyboard: Bool = true, under covers: [FrontWindow.Listed] = [],
  ignoring ignored: Set<CGWindowID>? = []
) -> FrontWindow? {
  FrontWindow(
    (pid, AXUIElementCreateApplication(element), frame), hasKeyboard: hasKeyboard,
    in: covers + [(number, pid, frame)], ignoring: ignored)
}

@Test func onlyWhatWouldBeInThePictureCoversAWindow() {
  let own = ProcessInfo.processInfo.processIdentifier
  #expect(document()?.isCovered == false)
  #expect(document(under: [(1, 200, area.offsetBy(dx: 400, dy: 200))])?.isCovered == true)
  // A panel of the same app hides the text as well.
  #expect(document(under: [(1, 100, area.insetBy(dx: 90, dy: 90))])?.isCovered == true)
  // Beside it, or one point large as the helper windows of some apps.
  #expect(document(under: [(1, 200, area.offsetBy(dx: 500, dy: 0))])?.isCovered == false)
  #expect(
    document(under: [(1, 200, CGRect(x: 50, y: 70, width: 1, height: 1))])?.isCovered == false)
  // Translation hides every window of Pim, Capture Text only the overlays.
  #expect(document(under: [(1, own, area)], ignoring: nil)?.isCovered == false)
  #expect(document(under: [(1, own, area)], ignoring: [1])?.isCovered == false)
  #expect(document(under: [(1, own, area)], ignoring: [2])?.isCovered == true)
  #expect(document(under: [(1, 200, area)], ignoring: nil)?.isCovered == true)
  // The keyboard is in a sheet.
  #expect(document(hasKeyboard: false)?.isCovered == true)

  let behind = FrontWindow(
    (100, AXUIElementCreateApplication(100), area), hasKeyboard: true,
    in: [(7, 100, area.offsetBy(dx: 0.5, dy: -0.5)), (1, 200, area)], ignoring: [])
  #expect(behind?.number == 7 && behind?.isCovered == false)
}

@Test func twoWindowsThatFitAreNoAnswer() {
  #expect(document(under: [(8, 100, area)]) == nil)
  #expect(
    FrontWindow(
      (100, AXUIElementCreateApplication(100), area), hasKeyboard: true,
      in: [(1, 200, area), (2, 100, area.offsetBy(dx: 30, dy: 30))], ignoring: []) == nil)
}

@Test func theListKeepsTheOrderAndDropsWhatHidesNothing() {
  let bundles: [pid_t: String] = [
    2: "com.apple.dock", 3: "com.apple.VoiceOver", 4: "com.apple.inputmethod.AssistiveControl",
    100: "com.apple.Notes",
  ]
  func listed(_ number: Int, pid: Int = 100, _ owner: String = "Notes", alpha: Double = 1)
    -> [CFString: Any]
  {
    [
      kCGWindowNumber: NSNumber(value: number), kCGWindowOwnerPID: NSNumber(value: pid),
      kCGWindowOwnerName: owner, kCGWindowAlpha: NSNumber(value: alpha),
      kCGWindowBounds: area.dictionaryRepresentation,
    ]
  }
  let windows = FrontWindow.visible(in: [
    listed(1, pid: 1, "Window Server"), listed(2, pid: 2), listed(3, pid: 3), listed(4, pid: 4),
    listed(5, alpha: 0), listed(6), listed(7, pid: 200), listed(8, alpha: 0.5), [:],
  ]) { bundles[$0] }
  #expect(windows.map(\.number) == [6, 7, 8] && windows.map(\.pid) == [100, 200, 100])
  #expect(windows.allSatisfy { $0.frame == area })
}

@Test func aWindowIsReadOnTheDisplayThatShowsMostOfIt() throws {
  // The second display stands to the right and 100 points higher.
  let displays = [
    CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 100, width: 1200, height: 900),
  ]
  func drag(_ frame: CGRect) throws -> (display: Int, from: CGPoint, to: CGPoint)? {
    try #require(document(frame: frame)).drag(on: displays)
  }
  let left = try #require(try drag(CGRect(x: 700, y: 100, width: 500, height: 300)))
  #expect(left == (0, CGPoint(x: 700, y: 400), CGPoint(x: 1000, y: 700)))
  let right = try #require(try drag(CGRect(x: 900, y: 100, width: 500, height: 300)))
  #expect(right == (1, CGPoint(x: 0, y: 300), CGPoint(x: 400, y: 600)))
  // Over the edge of the screen only the rest can be seen.
  let low = try #require(try drag(CGRect(x: 100, y: 700, width: 500, height: 300)))
  #expect(low == (0, CGPoint(x: 100, y: 0), CGPoint(x: 600, y: 100)))
  #expect(try drag(CGRect(x: 100, y: 2000, width: 500, height: 300)) == nil)
}

/// What Pim hands to VoiceOver instead of saying it.
@MainActor final class Posted {
  private(set) var texts: [String] = []
  func add(_ text: String) { texts.append(text) }
}

@MainActor final class Desk {
  let input = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, keyTable: testKeyTable)
  let room = SpokenRoom()
  let board = NSPasteboard.withUniqueName()
  let capture = ScreenshotCapture(show: { _ in })
  let copy: CaptureText
  let posted = Posted()
  let delegate: AppDelegate
  /// What the app in front answers each time, the last one for good.
  var answers: [FrontWindow?] = [document()]
  /// Holds the answers back while it is set.
  var isSlow = false
  private(set) var questions = 0
  /// The windows of Pim that the app was told to ignore, for every question and picture.
  private(set) var ignored: [Set<CGWindowID>?] = []
  private(set) var hidesAssistive: [Bool] = []
  private(set) var regions: [ScreenshotCapture.Region] = []
  private(set) var pictures = 0
  private(set) var translated: [AIResultAnchor] = []
  private(set) var failures = 0
  private(set) var changes = 0
  private(set) var events: [DiagnosticEvent] = []

  init(
    voiceOver: Bool = true,
    recognize: @escaping @Sendable (CGImage) async throws -> String = { _ in "Quarterly report" }
  ) throws {
    _ = NSApplication.shared
    room.voiceOverIsOn = voiceOver
    copy = CaptureText(pasteboard: board, recognize: recognize)
    delegate = AppDelegate(
      input: input, captureText: copy,
      messages: MessageLog(announce: { [posted] text, _ in posted.add(text) }),
      spokenResult: room.spoken, screenshot: capture)
    // The rights of the Mac that runs the test must not decide it.
    room.spoken.maySpeak = { true }
    copy.canCopy = { true }
    capture.canCapture = { true }
    capture.onImage = { [unowned self] _, anchor in translated.append(anchor) }
    let report = capture.onError
    capture.onError = { [unowned self] windowChanged in
      failures += 1
      changes += windowChanged ? 1 : 0
      // A failed translation shows its notice in a window.
      if capture.destination.copiesText { report(windowChanged) }
    }
    capture.frontWindow = { [unowned self] in await answer($0) }
    let context = try #require(
      CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try #require(context.makeImage())
    capture.prepare = { [weak self] region, ignored, hidesAssistive in
      await self?.note(region, ignored, hidesAssistive)
      return { [weak self] in
        await self?.notePicture()
        return image
      }
    }
  }
  private func answer(_ ignored: Set<CGWindowID>?) async -> FrontWindow? {
    questions += 1
    self.ignored.append(ignored)
    let answer = answers.count > 1 ? answers.removeFirst() : answers[0]
    while isSlow { await Task.yield() }
    return answer
  }
  private func note(
    _ region: ScreenshotCapture.Region, _ ignored: Set<CGWindowID>?, _ hidesAssistive: Bool
  ) {
    regions.append(region)
    self.ignored.append(ignored)
    self.hidesAssistive.append(hidesAssistive)
  }
  private func notePicture() { pictures += 1 }
  func close() {
    isSlow = false
    capture.cancel()
    copy.cancel()
    board.releaseGlobally()
  }

  func start(copying: Bool) {
    capture.start(
      trace: CommandTrace(copying ? .captureText : .screenshot, stage: .region) {
        [unowned self] in events.append($0)
      },
      destination: copying ? .clipboard(revision: copy.revision) : .translation)
  }
  /// True when the app in front gets the key.
  func key(
    _ key: CGKeyCode = 36, _ flags: CGEventFlags = [], down: Bool = true, repeats: Bool = false
  ) throws -> Bool {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down))
    event.flags = flags
    event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
    return input.handle(down ? .keyDown : .keyUp, event) != nil
  }
  func press(_ key: CGKeyCode = 36, _ flags: CGEventFlags = []) throws {
    #expect(try !self.key(key, flags))
    #expect(try !self.key(key, down: false))
  }
  func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
    // The click itself reaches Pim first and only moves the sentence.
    room.spoken.inputArrived()
    return try #require(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: x), modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
  }
  func until(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition())
  }
  /// Gives a late answer the time to do harm.
  func settle() async {
    await drainInputQueue()
    for _ in 0..<50 { await Task.yield() }
  }
  var recorded: [String] { events.map { "\($0.stage) \($0.status ?? "")" } }
}

@Test(arguments: [false, true]) @MainActor
func returnReadsWhatADragOverTheFrontWindowWouldRead(copying: Bool) async throws {
  let desk = try Desk()
  defer { desk.close() }
  desk.start(copying: copying)
  #expect(desk.capture.isSelecting && desk.input.awaitsRegion)
  let overlays = Set(
    desk.capture.overlays.compactMap { $0.window.map { CGWindowID($0.windowNumber) } })
  #expect(try !desk.key())
  try await desk.until { desk.pictures == 1 }
  #expect(!desk.capture.isSelecting && !desk.input.awaitsRegion)
  // Return is still held. The rest of the press would replace the selected text.
  #expect(try !desk.key(repeats: true))
  #expect(try !desk.key(down: false))
  #expect(try desk.key())
  #expect(try desk.key(down: false))
  if copying {
    try await desk.until { desk.copy.status == .copied }
    #expect(desk.board.string(forType: .string) == "Quarterly report" && desk.translated.isEmpty)
  } else {
    try await desk.until { !desk.translated.isEmpty }
    #expect(desk.copy.status == nil && desk.translated.first?.selection?.size == area.size)
  }
  // ScreenCaptureKit counts down from the top left as well.
  #expect(desk.regions.map(\.source) == [area] && desk.questions == 2)
  // Translation hides every window of Pim, Capture Text only the overlays.
  #expect(!overlays.isEmpty && desk.ignored == Array(repeating: copying ? overlays : nil, count: 3))
  #expect(desk.hidesAssistive == [true])
  #expect(desk.recorded.prefix(2) == ["region selected", "capture captured"])
}

/// VoiceOver and Voice Control press the menu command without a key, so only the capture itself can
/// send the suggestion line away before the picture.
@Test(arguments: [false, true]) @MainActor
func aCaptureWithoutAKeyEndsTheSuggestion(copying: Bool) throws {
  let desk = try Desk()
  defer { desk.close() }
  func count() -> Int? { desk.input.keyHistory.withLock { $0?.count } }
  desk.input.note(.layout(.english))
  let generation = try #require(desk.input.keyHistory.withLock { $0?.generation })
  #expect(desk.input.keyHistory.withLock { $0?.open(since: generation) } == true)
  // A key that this process posts would end the history, only a real one is noted.
  desk.input.note(.key(4, shift: false, capsLock: false, isRepeat: false))
  #expect(count() == 1)
  desk.start(copying: copying)
  #expect(desk.input.awaitsRegion && count() == 0)
}

/// A person who knows the shortcut presses Return before the overlay is up, and in a chat that Return
/// would send the unfinished message.
@Test(arguments: [false, true]) @MainActor
func returnRightAfterTheShortcutWaitsForTheOverlay(copying: Bool) async throws {
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  turnOn(copying ? .captureText : .ai)
  let desk = try Desk()
  defer { desk.close() }
  desk.input.onActionAtPoint = { [unowned desk] action, _, _ in
    desk.start(copying: action == .captureText)
  }
  desk.input.refreshState()
  let action = copying ? ShortcutAction.captureText : .screenshot
  let shortcut = Preferences.shortcut(action)
  let key = try #require(CGKeyCode(exactly: shortcut.key))
  try desk.press(key, CGEventFlags(rawValue: shortcut.modifiers))
  #expect(!desk.capture.isSelecting)
  #expect(try !desk.key())
  #expect(try !desk.key(repeats: true))
  #expect(try !desk.key(down: false))
  try await desk.until { desk.pictures == 1 }
  #expect(desk.regions.map(\.source) == [area])
  // The next Return is for the app again.
  #expect(try desk.key())
  #expect(try desk.key(down: false))
}

@Test(arguments: [false, true], [false, true]) @MainActor
func withoutAClearWindowPimSaysWhatToDoAndWaitsForAnotherTry(copying: Bool, voiceOver: Bool)
  async throws
{
  let desk = try Desk(voiceOver: voiceOver)
  defer { desk.close() }
  let covered = document(under: [(1, 200, area)])
  try #require(covered != nil)
  desk.answers = [covered, nil, document()]
  desk.start(copying: copying)
  for (tries, isCovered) in [true, false].enumerated() {
    let problem = Announcement.noCapture(isCovered: isCovered)
    try desk.press()
    try await desk.until { desk.events.count == tries + 1 }
    #expect(desk.capture.isSelecting && desk.input.awaitsRegion && !desk.capture.overlays.isEmpty)
    #expect(desk.capture.overlays.allSatisfy { $0.problem == problem })
    await desk.room.pause()
    #expect(desk.room.voice.said.last == (voiceOver ? problem : nil))
    #expect(voiceOver || desk.posted.texts.last == problem)
  }
  #expect(desk.regions.isEmpty && desk.pictures == 0 && desk.failures == 0)
  #expect(desk.recorded == ["region unavailable", "region unavailable"])
  // The keypad works too, and so does Return while the keys of the shortcut are still held.
  try desk.press(76, copying ? [] : [.maskCommand, .maskAlternate, .maskControl])
  try await desk.until { desk.pictures == 1 }
  try await desk.until { copying ? desk.copy.status == .copied : desk.translated.count == 1 }
  #expect(Set(desk.events.map(\.traceID)).count == 1)
}

@Test(arguments: 0..<7, [false, true]) @MainActor
func aWindowThatChangedBeforeThePictureIsNotRead(change: Int, copying: Bool) async throws {
  let desk = try Desk()
  defer { desk.close() }
  let changed: [FrontWindow?] = [
    document(number: 8), document(pid: 101), document(element: 101),
    document(frame: area.offsetBy(dx: 1, dy: 0)), document(hasKeyboard: false),
    document(under: [(1, 200, area)]), nil,
  ]
  desk.answers = [document(), changed[change]]
  desk.start(copying: copying)
  try desk.press()
  try await desk.until { desk.failures == 1 }
  #expect(desk.regions.count == 1 && desk.pictures == 0 && desk.changes == 1)
  // Neither the permission nor the size of the area is the reason.
  #expect(desk.copy.status == (copying ? .windowChanged : nil))
  #expect(desk.recorded == ["region selected", "capture changed"])
}

@Test @MainActor func anAppMayAnswerLateAfterTheOverlay() async throws {
  let desk = try Desk()
  defer { desk.close() }
  desk.answers = [document(), nil, nil, document()]
  desk.start(copying: true)
  try desk.press()
  try await desk.until { desk.pictures == 1 }
  #expect(desk.questions == 4 && desk.failures == 0)
}

private enum Interruption: CaseIterable { case escape, drag, rightClick, secondReturn }

@Test(arguments: Interruption.allCases, [false, true]) @MainActor
private func aLateAnswerDoesNothing(after interruption: Interruption, copying: Bool) async throws {
  let desk = try Desk()
  defer { desk.close() }
  desk.answers = [nil, document()]
  desk.isSlow = true
  desk.start(copying: copying)
  try desk.press()
  try await desk.until { desk.questions == 1 }
  let overlay = try #require(desk.capture.overlays.first)
  switch interruption {
  case .escape: try desk.press(53)
  case .drag: overlay.mouseDown(with: try desk.mouse(.leftMouseDown, 50))
  case .rightClick: overlay.rightMouseDown(with: try desk.mouse(.rightMouseDown, 50))
  case .secondReturn:
    try desk.press()
    try await desk.until { desk.questions == 2 }
  }
  await drainInputQueue()
  desk.isSlow = false
  if interruption == .secondReturn {
    // Only the newer answer counts.
    try await desk.until { desk.pictures == 1 }
    #expect(!desk.recorded.contains("region unavailable"))
    return
  }
  await desk.settle()
  #expect(overlay.problem == nil && desk.regions.isEmpty && desk.failures == 0)
  #expect(desk.capture.isSelecting == (interruption == .drag))
  #expect(desk.capture.isActive == (interruption == .drag) && !desk.input.awaitsRegion)
  #expect(desk.recorded == (interruption == .drag ? [] : ["region cancelled"]))
}

@Test(arguments: [false, true]) @MainActor
func returnBelongsToTheAppWithoutAnOverlayAndDuringADrag(copying: Bool) async throws {
  let desk = try Desk()
  defer { desk.close() }
  #expect(try desk.key())
  desk.start(copying: copying)
  // The app got the press, so it also gets the release. The repeats would come after the overlay.
  #expect(try !desk.key(repeats: true))
  #expect(try desk.key(down: false))
  let overlay = try #require(desk.capture.overlays.first)
  overlay.mouseDown(with: try desk.mouse(.leftMouseDown, 50))
  overlay.mouseDragged(with: try desk.mouse(.leftMouseDragged, 90))
  #expect(try desk.key())
  #expect(try desk.key(down: false))
  overlay.mouseUp(with: try desk.mouse(.leftMouseUp, 90))
  #expect(try desk.key())
  #expect(try desk.key(down: false))
  try await desk.until { desk.pictures == 1 }
  #expect(desk.questions == 0 && desk.regions.count == 1 && desk.hidesAssistive == [false])
}

private enum End: CaseIterable { case none, rightClick, drag, escape }

@Test(arguments: End.allCases, [false, true]) @MainActor
private func theInstructionIsSaidOnlyWhileItsKeysWork(end: End, copying: Bool) async throws {
  let desk = try Desk()
  defer { desk.close() }
  desk.start(copying: copying)
  let overlay = try #require(desk.capture.overlays.first)
  switch end {
  case .none: break
  case .rightClick: overlay.rightMouseDown(with: try desk.mouse(.rightMouseDown, 50))
  case .drag: overlay.mouseDown(with: try desk.mouse(.leftMouseDown, 50))
  case .escape: try desk.press(53)
  }
  await drainInputQueue()
  #expect(desk.capture.isActive == (end == .none || end == .drag))
  await desk.room.pause()
  #expect(
    desk.room.voice.said == (end == .none ? [Announcement.capture(copying: copying)] : []))
}

@Test @MainActor func aDragTakesTheProblemOffTheOverlay() throws {
  let desk = try Desk()
  defer { desk.close() }
  let overlay = RegionOverlay(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
  overlay.problem = Announcement.noCapture(isCovered: true)
  overlay.mouseDown(with: try desk.mouse(.leftMouseDown, 10))
  #expect(overlay.problem == nil)
}

@Test(arguments: [false, true]) @MainActor
func everyOutcomeOfCopyingIsSaidWithVoiceOver(voiceOver: Bool) async throws {
  let desk = try Desk(voiceOver: voiceOver)
  defer { desk.close() }
  let outcomes: [CaptureText.Status] = [
    .copied, .noText, .readFailed, .windowChanged, .permissionDenied, .busy, .changed, .copyFailed,
  ]
  for outcome in outcomes {
    desk.copy.show(outcome)
    await desk.room.pause()
    desk.room.voice.end()
  }
  let texts = outcomes.map { Announcement.spoken($0.help) }
  #expect(Set(texts).count == outcomes.count)
  #expect(desk.room.voice.said == (voiceOver ? texts : []))
  #expect(desk.posted.texts == (voiceOver ? [] : texts))
}

@Test @MainActor func theAppDoesNotKeepItsScreenCopyAlive() {
  weak var copy: CaptureText?
  do {
    let mine = CaptureText()
    copy = mine
    _ = AppDelegate(captureText: mine)
  }
  #expect(copy == nil)
}
