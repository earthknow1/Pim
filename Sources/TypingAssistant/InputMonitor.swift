import AppKit
import Carbon
import CoreMedia
import TypingAssistantCore
import os

extension ShortcutAction {
  fileprivate var correctsTyping: Bool { self == .layout || self == .undo }
}

@MainActor final class InputMonitor {
  enum QuickMode: Sendable { case opening, menu, editor, picking }
  enum QuickKey: Sendable { case left, right, confirm, paste, enter }

  private enum CapsShortcut: Sendable {
    case idle, held, restoring, released
  }

  private enum KeyCapture: Sendable { case command, pan, busy }

  struct SelectionDrag: Equatable, Sendable {
    let start: CGPoint
    let end: CGPoint
  }

  private struct SelectionPointer: Sendable {
    let start: CGPoint
    var sawDrag = false

    func reached(_ point: CGPoint) -> Bool {
      // Ignore incidental motion on a click, but allow selections of narrow glyphs.
      hypot(point.x - start.x, point.y - start.y) >= 3
    }
  }

  struct ResultScrollTarget: Sendable {
    var id: UUID
    var bounds: CGRect  // Quartz global coordinates, top-left origin.
  }

  enum ScrollOwner: Sendable {
    case quickActions
    case result(UUID)
  }

  struct ScrollTargets: Sendable {
    var result: ResultScrollTarget?
    var quickBounds: CGRect?
    var quickInFront = false

    func owner(at point: CGPoint) -> ScrollOwner? {
      let hitsQuick = quickBounds?.contains(point) == true
      if let result, result.bounds.contains(point), !hitsQuick || !quickInFront {
        return .result(result.id)
      }
      return hitsQuick ? .quickActions : nil
    }
  }

  /// What happened to the text that somebody types, without a word about which keys it was.
  struct KeyNews: Equatable, Sendable {
    var keys = 0
    /// Letters typed less letters deleted.
    var letters = 0
    var isInterrupted = false
    var hasScrolled = false
  }

  private enum QuickOpening: Sendable {
    case queued, delivering, deferredClear, accepted
  }

  private struct TapState: Sendable {
    var paused = false
    var ownAppFrontmost = false
    var pimKeyboardIsOn = false
    var mode = "Manual"
    var shortcuts: [(action: ShortcutAction, shortcut: Shortcut)] = []
    var voice = VoiceKeyInput()
    var voiceTargetID: Int?
    var voiceEditTime: CMTime?
    var capsLocked = false
    var capsShortcut: CapsShortcut = .idle
    var suppressCapsLockBounceUntil: ContinuousClock.Instant?
    var hasActiveSessionWork = false
    var dismissesAIOnEscape = false
    var selectingScreenText = false
    /// An overlay is up and nobody has started to drag, so Return can choose the front window.
    var awaitsRegion = false
    var queuedAction: (id: UUID, action: ShortcutAction, opening: QuickOpening?)?
    var screenCapture: (id: UUID, copiesText: Bool, cancelled: Bool)?
    var capturedEscape = false
    // Menu and editor share a keyboard owner when Paste switches the panel to explicit input.
    var quickMode: QuickMode? {
      didSet {
        if quickMode == .menu || quickMode == .editor {
          if quickOwner == nil { quickOwner = UUID() }
        } else {
          quickOwner = nil
          pasteShortcut = nil
        }
      }
    }
    /// The command that `quickMode` is opening for.
    var openingAction: ShortcutAction?
    var quickOwner: UUID?
    var menuOwner: UUID?
    var pasteShortcut: UUID?
    var pendingQuickPaste = false
    var capturedKeys: [Int64: KeyCapture] = [:]
    var resultMenuTracking = false
    var resultHasKeyboard = false
    /// Pressed inside a panel of Pim and not released yet.
    var panelKeys: Set<Int64> = []
    var panelHasKeyboard: Bool { quickMode == .editor || resultHasKeyboard }
    var scrollTargets = ScrollTargets()
    var scrollGesture: ScrollOwner?
    var suggestionBox: CGRect?
    var spellingBox: CGRect?
    var panelClick: (point: CGPoint, until: ContinuousClock.Instant)?
    var suppressPanelMouseUp = false
    var selectionPointer: SelectionPointer?
    var awaitsScrollAfterDrag = false
    var mayHaveSelectedText = false
    // An earlier invalidation must not clear a later one queued after typing or a shortcut.
    var lastDeliveryID = 0
    var discardThroughDeliveryID = 0
    var queuedInvalidationID: Int?
    var queuedScrollID: Int?
    var pendingAutoInterruptionID: Int?
    var pendingTypingUnits = 0

    var capturesTyping: Bool { !paused && !ownAppFrontmost && !selectingScreenText }
    var awaitingQuickAction: Bool { queuedAction?.opening != nil || quickMode == .opening }
    /// Translate and Rewrite open no chooser, so Tab right after them stays with the app.
    var opensChooser: Bool {
      if quickMode == .menu { return true }
      let opening = quickMode == .opening ? openingAction : nil
      return (queuedAction?.action ?? opening) == .quickActions
    }
    var acceptsVoice: Bool {
      capturesTyping && quickMode == nil && !awaitingQuickAction && !dismissesAIOnEscape
    }
  }

  private enum Decision {
    case pass, suppress, invalidate, scroll, dismissAI
    case cancelScreenCapture(UUID)
    case quickKey(QuickKey, owner: UUID)
    case shortcutPaste(UUID, owner: UUID?)
    case resultScroll(UUID)
    case enterResult
    case captureWindow
    case typing(mode: String)
    case action(ShortcutAction, restoreCapsLock: Bool? = nil)
  }

  private struct TapResources: @unchecked Sendable {
    let runLoop: CFRunLoop
    let tap: CFMachPort
    let source: CFRunLoopSource
    let exited: DispatchSemaphore
  }

  private final class WeakTapContext: @unchecked Sendable {
    weak var monitor: InputMonitor?
    init(_ monitor: InputMonitor) { self.monitor = monitor }
  }

  private struct SendableCGEvent: @unchecked Sendable {
    let event: CGEvent
  }

  var onBusyNotice: @MainActor (ContinuousClock.Instant?) -> Void = { _ in }
  var onAction: @MainActor (ShortcutAction) -> Void = { _ in }
  var voiceFieldContains: @MainActor (CGPoint) -> Bool = { _ in false }
  var onVoice: @MainActor (VoiceInputAction) -> Void = { _ in }
  private var deliveredVoice: Int?
  var voiceIsActive: Bool {
    guard let deliveredVoice else { return false }
    return stateLock.withLock { $0.voice.active && $0.voice.pressID == deliveredVoice }
  }

  var voiceEditTime: CMTime? {
    guard let deliveredVoice else { return nil }
    return stateLock.withLock { $0.voiceTargetID == deliveredVoice ? $0.voiceEditTime : nil }
  }

  func resetVoice() {
    guard let id = deliveredVoice else { return }
    deliveredVoice = nil
    stateLock.withLock { state in
      if state.voice.pressID == id { state.voice.reset() }
    }
  }

  private func interruptVoice() {
    let notify = deliveredVoice != nil
    stateLock.withLock { $0.voice.reset() }
    deliveredVoice = nil
    if notify { onVoice(.interrupt) }
  }

  private nonisolated func invalidateVoiceFromTap() {
    let id = stateLock.withLock { state in
      defer { state.voice.reset() }
      return state.voice.active ? state.voice.pressID : nil
    }
    if let id { enqueue { $0.deliverVoice(.interrupt, id: id) } }
  }

  // Return or a focus change can invalidate a gesture before its queued start reaches main.
  private func deliverVoice(_ action: VoiceInputAction, id: Int) {
    switch action {
    case .start, .startHold:
      guard stateLock.withLock({ $0.voice.pressID == id && $0.voice.active }) else { return }
      deliveredVoice = id
      guard !secureInputEnabled(), !Preferences.isRecording else {
        resetVoice()
        return
      }
    case .stop, .edit:
      guard deliveredVoice == id,
        stateLock.withLock({ $0.voice.pressID == id && $0.voice.active })
      else { return }
    case .interrupt, .cancel:
      guard deliveredVoice == id else { return }
      deliveredVoice = nil
    }
    onVoice(action)
    if action.startsSession, deliveredVoice == id {
      stateLock.withLock {
        $0.voiceTargetID = id
        $0.voiceEditTime = nil
      }
    }
  }

  var onActionAtPoint: @MainActor (ShortcutAction, CGPoint, UUID?) -> Void = { _, _, _ in }
  var onSelectionDragEnded: @MainActor (SelectionDrag) -> Void = { _ in }
  var onScrollAfterDrag: @MainActor () -> Void = {}
  var onDismissAI: @MainActor () -> Void = {}
  var onQuickKey: @MainActor (QuickKey) -> Void = { _ in }
  var selectingScreenText: Bool {
    get { stateLock.withLock { $0.selectingScreenText } }
    set { stateLock.withLock { $0.selectingScreenText = newValue } }
  }
  var awaitsRegion: Bool {
    get { stateLock.withLock { $0.awaitsRegion } }
    set { stateLock.withLock { $0.awaitsRegion = newValue } }
  }
  var onCaptureWindow: @MainActor () -> Void = {}
  var panningScreenText: Bool {
    stateLock.withLock { $0.selectingScreenText && $0.capturedKeys[49] == .pan }
  }
  var screenCaptureID: UUID? { stateLock.withLock { $0.screenCapture?.id } }

  func trackScreenCapture(_ id: UUID?, copiesText: Bool) {
    stateLock.withLock {
      if $0.screenCapture?.id != id { $0.screenCapture = id.map { ($0, copiesText, false) } }
    }
  }

  func allowsScreenCopy(_ id: UUID) -> Bool {
    stateLock.withLock {
      guard let capture = $0.screenCapture else { return false }
      return capture.id == id && capture.copiesText && !capture.cancelled
    }
  }
  private var refocusingQuickActions = false
  var quickMode: QuickMode? {
    get { stateLock.withLock { $0.quickMode } }
    set {
      let paste = stateLock.withLock { [refocusingQuickActions] state -> Bool in
        if state.quickMode == .opening, newValue == nil,
          let opening = state.queuedAction?.opening, opening != .queued
        {
          // Cancelling a selector can report idle before CommandSession accepts the shortcut.
          if opening != .accepted { state.queuedAction?.opening = .deferredClear }
          return false
        }
        if newValue == .menu {
          // Only refocusing an existing chooser publishes its mode synchronously during 0.
          // A new selection arrives later, even when its text matches the previous selection.
          if !refocusingQuickActions || state.menuOwner == nil { state.menuOwner = UUID() }
          state.quickOwner = state.menuOwner
        } else if newValue == .editor {
          state.menuOwner = nil
        } else if newValue == .opening {
          state.openingAction = .quickActions
        }
        state.quickMode = newValue
        defer { state.pendingQuickPaste = false }
        return state.quickOwner != nil && state.pendingQuickPaste
      }
      if newValue != nil { interruptVoice() }
      if paste { onQuickKey(.paste) }
    }
  }
  var resultMenuTracking: Bool {
    get { stateLock.withLock { $0.resultMenuTracking } }
    set { stateLock.withLock { $0.resultMenuTracking = newValue } }
  }
  /// The user moved the keyboard into the result panel, so its keys are not typing.
  var resultHasKeyboard: Bool {
    get { stateLock.withLock { $0.resultHasKeyboard } }
    set { stateLock.withLock { $0.resultHasKeyboard = newValue } }
  }
  var onEnterResult: @MainActor () -> Void = {}
  var onResultScroll: @MainActor (CGEvent, UUID) -> Void = { _, _ in }
  var scrollTargets: ScrollTargets {
    get { stateLock.withLock { $0.scrollTargets } }
    set { stateLock.withLock { $0.scrollTargets = newValue } }
  }
  /// Where the suggestion line stands, in the coordinates of `ResultScrollTarget`. A click there
  /// belongs to the line and not to the text.
  var suggestionBox: CGRect? {
    get { stateLock.withLock { $0.suggestionBox } }
    set { stateLock.withLock { $0.suggestionBox = newValue } }
  }
  var spellingBox: CGRect? {
    get { stateLock.withLock { $0.spellingBox } }
    set { stateLock.withLock { $0.spellingBox = newValue } }
  }
  var dismissesAIOnEscape: Bool {
    get { stateLock.withLock { $0.dismissesAIOnEscape } }
    set {
      stateLock.withLock { $0.dismissesAIOnEscape = newValue }
      if newValue { interruptVoice() }
    }
  }
  var paused = false {
    didSet { refreshState(resetCapsLock: oldValue && !paused) }
  }
  var onTyping: @MainActor (String, KeyboardLayout, String) -> Void = { _, _, _ in }
  private var onTypingQueueDrained: () -> Void = {}
  private var appDisabled = false
  private(set) var activeBundle: String?
  var suspended: Bool { paused || appDisabled }

  func allowsCommand(_ action: ShortcutAction) -> Bool {
    !suspended && Preferences.commandEnabled(action)
  }

  func activateApp(enabled: Bool, bundle: String? = nil) {
    let keepHeldKeys = enabled && !suspended
    appDisabled = !enabled
    activeBundle = bundle
    // Queued key events belong to the previous target.
    resetDeliveries(keepHeldKeys: keepHeldKeys)
    refreshState()
  }
  var hasActiveSessionWork: Bool {
    get { stateLock.withLock { $0.hasActiveSessionWork } }
    set {
      stateLock.withLock { state in
        state.hasActiveSessionWork = newValue
        if newValue, let opening = state.queuedAction?.opening, opening != .queued {
          state.queuedAction?.opening = .accepted
        }
      }
    }
  }
  var onInvalidate: @MainActor () -> Void = {}
  var onPimKeyboardChange: @MainActor () -> Void = {}
  var onAccessLost: @MainActor () -> Void = {}
  var isWriting: @MainActor () -> Bool = { false }

  private nonisolated let stateLock: OSAllocatedUnfairLock<TapState>
  private nonisolated let doubleClickInterval = Duration.seconds(NSEvent.doubleClickInterval)
  private nonisolated let tapLock = OSAllocatedUnfairLock<TapResources?>(initialState: nil)
  private let isOwnAppFrontmost: @MainActor () -> Bool
  private let voiceShortcuts: @MainActor () -> VoiceShortcuts?
  private nonisolated let secureInputEnabled: @Sendable () -> Bool
  private nonisolated let mayRunTap: @Sendable () -> Bool
  private let readCapsLock: @MainActor () -> Bool
  private let keyboardID: @MainActor () -> String?
  /// After ⌥E the field gets é and not the key that was pressed, and ⌥S types ß. Pim cannot
  /// follow a word with such a letter.
  private enum AccentedWord { case awaitsLetter, open }
  private var accentedWord: AccentedWord?
  private nonisolated let restoreCapsLock: @Sendable (Bool) -> Void
  /// The keys of the text being typed, for the Auto and Suggest engine. There is none while Labs is
  /// off, and then nothing is ever noted.
  nonisolated let keyHistory: OSAllocatedUnfairLock<KeyHistory?>
  struct EditTicket: Sendable {
    let id = UUID()
    let revision: Int
    let undo: Bool
    let acceptsLayout: Bool
    let spellingUndoID: UUID?

    func command(for action: ShortcutAction) -> UUID? {
      switch action {
      case .layout: acceptsLayout ? id : nil
      case .undo: undo ? id : spellingUndoID
      default: nil
      }
    }
  }
  nonisolated let editTicket = OSAllocatedUnfairLock<EditTicket?>(initialState: nil)
  var onSentenceCommand: @MainActor (UUID) -> Void = { _ in }
  /// A fix of the last word that Auto keeps ready for Return, for exactly this state of the text.
  struct ReturnTicket: Sendable {
    let id = UUID()
    let revision: Int
  }
  nonisolated let returnTicket = OSAllocatedUnfairLock<ReturnTicket?>(initialState: nil)
  /// Main writes the fix and then says so. Return waits for that in the event tap.
  var onReturn: @MainActor (UUID, @escaping @Sendable () -> Void) -> Void = { _, done in done() }
  /// macOS turns a tap off that keeps it waiting for about a second.
  nonisolated static let longestReturnWait = Duration.milliseconds(250)
  private nonisolated let keyNews = OSAllocatedUnfairLock(initialState: (KeyNews(), isSent: true))
  var onKeyNews: @MainActor (KeyNews) -> Void = { _ in }
  private var appObservers: NotificationObservers?

  var capsLocked: Bool {
    get { stateLock.withLock { $0.capsLocked } }
    set { stateLock.withLock { $0.capsLocked = newValue } }
  }

  var pendingTypingUnits: Int {
    stateLock.withLock { $0.pendingTypingUnits }
  }

  var hasPendingInput: Bool {
    stateLock.withLock {
      $0.pendingTypingUnits > 0 || $0.queuedInvalidationID != nil || $0.queuedScrollID != nil
    }
  }

  /// A letter, arrow, shortcut or click that the app may already have and main has not handled.
  /// Handled, each one ends the command that runs. A scroll moves no caret and does not count.
  var hasPendingKeyOrClick: Bool {
    stateLock.withLock { $0.pendingTypingUnits > 0 || $0.queuedInvalidationID != nil }
  }

  /// Whether the latest click or key can have selected text: a drag, a double or ⇧ click, ⇧ with an
  /// arrow key, or ⌘A. Without it a command must not press Copy: that beeps, takes the whole line
  /// in a code editor, and holds up a window that somebody opens to type in.
  var mayHaveSelectedText: Bool { stateLock.withLock { $0.mayHaveSelectedText } }

  func trackPendingInput(for commands: CommandController) {
    onTypingQueueDrained = { [weak commands] in commands?.typingQueueDrained() }
    commands.pendingTypingUnits = { [weak self] in self?.pendingTypingUnits ?? 0 }
    commands.hasPendingKeyOrClick = { [weak self] in self?.hasPendingKeyOrClick ?? false }
    commands.hasPendingAutoInterruption = { [weak self] in
      self?.stateLock.withLock { $0.pendingAutoInterruptionID != nil } ?? false
    }
  }

  var isRunning: Bool {
    tapLock.withLock { resources in
      resources.map { CGEvent.tapIsEnabled(tap: $0.tap) } ?? false
    }
  }

  /// Only speak when a key from the user can stop the sentence.
  var canInterruptSpeech: Bool { isRunning && !paused && !secureInputEnabled() }

  init(
    secureInputEnabled: @escaping @Sendable () -> Bool = { IsSecureEventInputEnabled() },
    isOwnAppFrontmost: @escaping @MainActor () -> Bool = {
      NSApp?.isActiveInFront == true
        || NSWorkspace.shared.frontmostApplication?.processIdentifier
          == ProcessInfo.processInfo.processIdentifier
    },
    voiceShortcuts: @escaping @MainActor () -> VoiceShortcuts? = {
      let voice = Preferences.voice()
      return voice.enabled ? voice.shortcuts : nil
    },
    readCapsLock: @escaping @MainActor () -> Bool = {
      CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
    },
    keyboardID: @escaping @MainActor () -> String? = { Keyboard.currentID },
    mayRunTap: @escaping @Sendable () -> Bool = { InputMonitor.mayRunActiveTap() },
    restoreCapsLock: @escaping @Sendable (Bool) -> Void = { enabled in
      DispatchQueue.global(qos: .userInteractive).async { CapsLockDelay.restoreLock(enabled) }
    },
    keyTable: KeyTable? = nil
  ) {
    self.secureInputEnabled = secureInputEnabled
    self.isOwnAppFrontmost = isOwnAppFrontmost
    self.voiceShortcuts = voiceShortcuts
    self.readCapsLock = readCapsLock
    self.keyboardID = keyboardID
    self.mayRunTap = mayRunTap
    self.restoreCapsLock = restoreCapsLock
    keyHistory = OSAllocatedUnfairLock(
      initialState: keyTable.map {
        KeyHistory(table: $0, layout: Keyboard.currentID.flatMap(KeyboardLayout.init(sourceID:)))
      })
    stateLock = OSAllocatedUnfairLock(initialState: TapState())
    refreshState(resetCapsLock: true)
    appObservers = NotificationObservers(
      [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification],
      in: .default
    ) { [weak self] _ in MainActor.assumeIsolated { self?.refreshState() } }
  }

  deinit {
    Self.teardownTap(tapLock: tapLock)
  }

  private nonisolated static func teardownTap(tapLock: OSAllocatedUnfairLock<TapResources?>) {
    let resources = tapLock.withLock { state in
      let old = state
      state = nil
      return old
    }
    guard let resources else { return }
    CGEvent.tapEnable(tap: resources.tap, enable: false)
    CFMachPortInvalidate(resources.tap)
    CFRunLoopRemoveSource(resources.runLoop, resources.source, .commonModes)
    CFRunLoopStop(resources.runLoop)
    if resources.runLoop !== CFRunLoopGetCurrent() {
      _ = resources.exited.wait(timeout: .now() + .milliseconds(500))
    }
  }

  @discardableResult func keyboardChanged() -> Bool {
    guard let source = keyboardID() else { return false }
    let isOn = source == Keyboard.pimInputSourceID
    if isOn != stateLock.withLock({ $0.pimKeyboardIsOn }) { refreshState() }
    return true
  }

  // A source change can beat its notification. Ask TIS on main only for a new correction
  // shortcut, without a tap lock. A busy main queue must not hold up the user's keystrokes.
  private nonisolated func checkKeyboard() -> Bool? {
    if Thread.isMainThread { return MainActor.assumeIsolated { keyboardChanged() } }
    let reply = DispatchSemaphore(value: 0)
    let known = OSAllocatedUnfairLock(initialState: false)
    DispatchQueue.main.async { [weak self] in
      if self?.keyboardChanged() == true { known.withLock { $0 = true } }
      reply.signal()
    }
    return reply.wait(timeout: .now() + .milliseconds(16)) == .success ? known.withLock { $0 } : nil
  }

  func refreshState(resetCapsLock: Bool = false) {
    let mode = Preferences.mode(in: activeBundle)
    let pimKeyboardIsOn = keyboardID() == Keyboard.pimInputSourceID
    let shortcuts = ShortcutAction.allCases.compactMap { action -> (ShortcutAction, Shortcut)? in
      guard Preferences.commandEnabled(action) else { return nil }
      let shortcut = Preferences.shortcut(action)
      return shortcut == .unassigned ? nil : (action, shortcut)
    }
    let pausedNow = suspended
    let ownFrontmost = isOwnAppFrontmost()
    let voiceKeys = voiceShortcuts()
    let currentLock = resetCapsLock ? readCapsLock() : nil
    let handsOver = stateLock.withLock { state in
      if let currentLock {
        state.capsLocked = currentLock
        state.capsShortcut = .idle
        state.suppressCapsLockBounceUntil = nil
      }
      state.paused = pausedNow
      state.ownAppFrontmost = ownFrontmost
      state.mode = mode
      state.shortcuts = shortcuts
      state.voice.shortcuts = voiceKeys
      let isNew = state.pimKeyboardIsOn != pimKeyboardIsOn
      state.pimKeyboardIsOn = pimKeyboardIsOn
      if isNew, !shortcuts.contains(where: { $0.1.key == 57 && !$0.0.correctsTyping }) {
        state.capsShortcut = .idle
        state.suppressCapsLockBounceUntil = nil
      }
      return isNew
    }
    if pausedNow || ownFrontmost || voiceKeys == nil { interruptVoice() }
    note(.interruption)
    if handsOver {
      accentedWord = nil
      onPimKeyboardChange()
    }
  }

  func start() -> Bool {
    stop()
    refreshState(resetCapsLock: true)

    let types: [CGEventType] = [
      .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
      .leftMouseDragged, .leftMouseUp, .scrollWheel,
    ]
    let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    let ready = DispatchSemaphore(value: 0)
    let exited = DispatchSemaphore(value: 0)
    let context = WeakTapContext(self)
    let thread = Thread { [tapLock] in
      defer { exited.signal() }
      let contextPointer = Unmanaged.passUnretained(context).toOpaque()
      defer { withExtendedLifetime(context) {} }
      let callback: CGEventTapCallBack = { _, type, event, context in
        guard let context,
          let monitor = Unmanaged<WeakTapContext>.fromOpaque(context).takeUnretainedValue().monitor
        else { return Unmanaged.passUnretained(event) }
        // A trackpad sequence can carry the location where scrolling started. Route the
        // visible result by the live pointer, not a stale location from that sequence.
        var pointer: CGPoint?
        if type == .scrollWheel, monitor.stateLock.withLock({ $0.scrollTargets.result != nil }) {
          let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
          let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
          let isContinuation =
            phase == CGScrollPhase.changed.rawValue || phase == CGScrollPhase.ended.rawValue
            || phase == CGScrollPhase.cancelled.rawValue || momentum != 0
          if isContinuation { pointer = CGEvent(source: nil)?.location }
        }
        return monitor.handle(type, event, scrollPointer: pointer)
      }
      guard
        let tap = CGEvent.tapCreate(
          tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
          eventsOfInterest: mask, callback: callback, userInfo: contextPointer),
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0),
        let runLoop = CFRunLoopGetCurrent()
      else {
        ready.signal()
        return
      }
      CFRunLoopAddSource(runLoop, source, .commonModes)
      let resources = TapResources(runLoop: runLoop, tap: tap, source: source, exited: exited)
      tapLock.withLock { $0 = resources }
      CGEvent.tapEnable(tap: tap, enable: true)
      // Publish readiness on the running loop so an immediate stop can always wake it.
      CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { ready.signal() }
      CFRunLoopRun()
      CGEvent.tapEnable(tap: tap, enable: false)
      CFMachPortInvalidate(tap)
    }
    thread.name = "dev.earthknow.TypingAssistant.EventTap"
    thread.qualityOfService = .userInteractive
    thread.start()
    ready.wait()
    let started = tapLock.withLock { $0 != nil }
    if !started { stop() }
    return started
  }

  /// With access to some apps only, macOS can still create a tap, but one that hears nothing.
  /// The window server knows about a revoke while `AXIsProcessTrusted` can still say yes.
  /// The probe matches no real event and is removed at once.
  nonisolated static func mayRunActiveTap() -> Bool {
    guard ControlAccess.isFull,
      let probe = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
        eventsOfInterest: 1 << CGEventType.null.rawValue,
        callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil)
    else { return false }
    CFMachPortInvalidate(probe)
    return true
  }

  func stop() {
    Self.teardownTap(tapLock: tapLock)
    resetDeliveries()
    onInvalidate()
  }

  private func resetDeliveries(keepHeldKeys: Bool = false) {
    interruptVoice()
    accentedWord = nil
    note(.interruption)
    stateLock.withLock {
      $0.discardThroughDeliveryID = $0.lastDeliveryID
      $0.queuedInvalidationID = nil
      $0.queuedScrollID = nil
      $0.pendingAutoInterruptionID = nil
      $0.pendingTypingUnits = 0
      $0.scrollGesture = nil
      $0.selectionPointer = nil
      $0.awaitsScrollAfterDrag = false
      $0.mayHaveSelectedText = false
      if !keepHeldKeys { $0.capturedEscape = false }
      $0.selectingScreenText = false
      $0.awaitsRegion = false
      $0.queuedAction = nil
      $0.screenCapture = nil
      $0.pasteShortcut = nil
      if keepHeldKeys {
        $0.capturedKeys = $0.capturedKeys.mapValues { $0 == .pan ? .command : $0 }
      } else {
        $0.capturedKeys = $0.capturedKeys.filter { $0.value == .busy }
        $0.panelKeys.removeAll()
      }
      $0.quickMode = nil
      $0.pendingQuickPaste = false
    }
  }

  nonisolated func handle(
    _ type: CGEventType, _ event: CGEvent, now: ContinuousClock.Instant = .now,
    scrollPointer: CGPoint? = nil
  ) -> Unmanaged<CGEvent>? {
    let pass = Unmanaged.passUnretained(event)
    if event.getIntegerValueField(.eventSourceUserData) == KeyboardReplacement.eventMarker {
      note(.interruption)
      return pass
    }
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      invalidateVoiceFromTap()
      note(.interruption)
      stateLock.withLock {
        $0.selectionPointer = nil
        $0.panelClick = nil
        $0.suppressPanelMouseUp = false
        $0.capturedEscape = false
        $0.capturedKeys.removeAll()
        $0.pasteShortcut = nil
        $0.pendingQuickPaste = false
      }
      enqueue(coalescing: \TapState.queuedInvalidationID) { $0.onInvalidate() }
      guard mayRunTap() else {
        DispatchQueue.main.async { [weak self] in self?.onAccessLost() }
        return pass
      }
      tapLock.withLock { resources in
        if let resources { CGEvent.tapEnable(tap: resources.tap, enable: true) }
      }
      return pass
    }
    if Preferences.isRecording {
      invalidateVoiceFromTap()
      note(.interruption)
      return pass
    }

    // Native popup menus own their mouse events and Return, Escape, arrows and type-ahead.
    if stateLock.withLock({ $0.paused || $0.quickMode == .picking || $0.resultMenuTracking }) {
      guard type == .keyDown || type == .keyUp else { return pass }
      let key = event.getIntegerValueField(.keyboardEventKeycode)
      if stateLock.withLock({ $0.capturedKeys[key] != .busy }) { return pass }
    }

    if type == .leftMouseDown || type == .leftMouseUp {
      let point = event.location
      let repeated = event.getIntegerValueField(.mouseEventClickState) > 1
      let consume = stateLock.withLock { state in
        if type == .leftMouseUp {
          defer { state.suppressPanelMouseUp = false }
          return state.suppressPanelMouseUp
        }
        state.suppressPanelMouseUp = false
        if repeated, let click = state.panelClick, now <= click.until,
          abs(point.x - click.point.x) <= 4, abs(point.y - click.point.y) <= 4
        {
          state.suppressPanelMouseUp = true
          return true
        }
        state.panelClick =
          state.suggestionBox?.contains(point) == true || state.spellingBox?.contains(point) == true
          ? (point, now.advanced(by: doubleClickInterval)) : nil
        return false
      }
      if consume { return nil }
    }
    if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
      let point = event.location
      let plainClick =
        type == .leftMouseDown && event.getIntegerValueField(.mouseEventClickState) <= 1
        && event.flags.intersection(Shortcut.modifierMask).isEmpty && !secureInputEnabled()
      let selects =
        event.getIntegerValueField(.mouseEventClickState) > 1 || event.flags.contains(.maskShift)
      let (inResult, editID) = stateLock.withLock { state -> (Bool, Int?) in
        let hit =
          state.scrollTargets.result?.bounds.contains(point) == true
          || state.suggestionBox?.contains(point) == true
          || state.spellingBox?.contains(point) == true
        if type == .leftMouseDown {
          state.selectionPointer = state.paused || hit ? nil : .init(start: point)
          if !hit { state.mayHaveSelectedText = selects }
        }
        // Until start has sampled the field, the click could establish a different target.
        guard plainClick, !hit, state.acceptsVoice, state.voice.listening,
          state.voiceTargetID == state.voice.pressID
        else { return (hit, nil) }
        state.voiceEditTime = CMClockGetTime(CMClockGetHostTimeClock())
        return (hit, state.voice.pressID)
      }
      if let editID {
        enqueue { monitor in
          guard monitor.deliveredVoice == editID else { return }
          if monitor.voiceFieldContains(point) {
            monitor.deliverVoice(.edit, id: editID)
          } else if monitor.deliveredVoice == editID {
            monitor.resetVoice()
            monitor.onVoice(.interrupt)
          }
        }
      } else {
        invalidateVoiceFromTap()
      }
      // Close and other result controls belong to the panel, even if it hides before delivery.
      if inResult { return pass }
    } else if type == .leftMouseDragged {
      let point = event.location
      let dragged = stateLock.withLock { state in
        state.selectionPointer?.sawDrag = true
        return state.voice.listening && state.selectionPointer?.reached(point) == true
      }
      if dragged { invalidateVoiceFromTap() }
      return pass
    } else if type == .leftMouseUp {
      let point = event.location
      let drag: SelectionDrag? = stateLock.withLock { state in
        defer { state.selectionPointer = nil }
        guard !state.paused, let pointer = state.selectionPointer, pointer.sawDrag,
          pointer.reached(point)
        else { return nil }
        return .init(start: pointer.start, end: point)
      }
      if let drag, !secureInputEnabled() {
        // Arm on the tap thread so a scroll arriving before main handles mouse-up still wins.
        stateLock.withLock {
          $0.awaitsScrollAfterDrag = true
          $0.mayHaveSelectedText = true
        }
        enqueue { $0.onSelectionDragEnded(drag) }
      }
      return pass
    }

    let decision: Decision
    let secureInput = secureInputEnabled()
    if secureInput { invalidateVoiceFromTap() }
    if type == .scrollWheel {
      let eventPoint = event.location
      let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
      let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
      let moved =
        event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) != 0
        || event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) != 0
        || event.getIntegerValueField(.scrollWheelEventDeltaAxis1) != 0
        || event.getIntegerValueField(.scrollWheelEventDeltaAxis2) != 0
      let dismissSelection: Bool
      if moved, !secureInput {
        let (line, spelling) = stateLock.withLock { ($0.suggestionBox, $0.spellingBox) }
        if spelling?.contains(scrollPointer ?? eventPoint) == true { return pass }
        if line != nil || spelling != nil { tell { $0.hasScrolled = true } }
      }
      (decision, dismissSelection) = stateLock.withLock { state in
        let hit =
          scrollPointer.flatMap { state.scrollTargets.owner(at: $0) }
          ?? state.scrollTargets.owner(at: eventPoint)
        switch Self.scrollOwner(hit: hit, phase: phase, momentum: momentum, state: &state) {
        case .quickActions: return (.pass, false)
        case .result(let id): return (.resultScroll(id), false)
        case nil: break
        }
        let dismiss = moved && state.awaitsScrollAfterDrag
        if dismiss { state.awaitsScrollAfterDrag = false }
        if secureInput { return (.invalidate, dismiss) }
        let matters = state.hasActiveSessionWork || state.pendingTypingUnits > 0
        return (matters ? .scroll : .pass, dismiss)
      }
      if dismissSelection { enqueue { $0.onScrollAfterDrag() } }
    } else if !secureInput && (type == .keyDown || type == .keyUp || type == .flagsChanged) {
      let key = event.getIntegerValueField(.keyboardEventKeycode)
      let flags = event.flags
      let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
      let voice: (effect: VoiceKeyInput.Effect?, suppress: Bool, id: Int) = stateLock.withLock {
        state in
        guard state.acceptsVoice else {
          return (nil, state.voice.ownsRest(of: key, type, isRepeat: isRepeat), 0)
        }
        let reply = state.voice.receive(type, key: key, flags: flags, isRepeat: isRepeat, now: now)
        if case .send(.edit) = reply.effect {
          state.voiceEditTime = CMClockGetTime(CMClockGetHostTimeClock())
        }
        return (reply.effect, reply.suppress, state.voice.pressID)
      }
      if let effect = voice.effect {
        switch effect {
        case .arm(let id):
          DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(260)) { [weak self] in
            guard let self else { return }
            guard stateLock.withLock({ $0.acceptsVoice && $0.voice.startHold(id) }) else { return }
            deliverVoice(.startHold, id: id)
          }
        case .send(let action):
          let id = voice.id
          enqueue { $0.deliverVoice(action, id: id) }
          if action == .cancel {
            stateLock.withLock { $0.capturedEscape = true }
          }
        }
      }
      if voice.effect != nil || voice.suppress { note(.interruption) }
      if voice.suppress { return nil }
      var known: Bool? = true
      if !isRepeat, type == .keyDown || (key == 57 && type == .flagsChanged) {
        let keyPress = Shortcut(key: key, flags: flags)
        let corrects = stateLock.withLock { state in
          state.shortcuts.contains { $0.action.correctsTyping && $0.shortcut == keyPress }
        }
        if corrects { known = checkKeyboard() }
        if known == false { return pass }
      }
      decision = stateLock.withLock { state in
        let decision = Self.decideKey(
          type, key: key, flags: flags, isRepeat: isRepeat, now: now, state: &state)
        if type == .keyDown {
          // Home, End and the page keys count as typing here.
          switch decision {
          case .typing, .invalidate:
            if let selects = Self.selectsText(key, flags) { state.mayHaveSelectedText = selects }
          default: break
          }
        }
        return decision
      }
      if known == nil, case .action(let action, let lock) = decision, action.correctsTyping {
        if let lock { restoreCapsLock(lock) }
        if key != 57 { stateLock.withLock { $0.capturedKeys[key] = .busy } }
        let target = pid_t(exactly: event.getIntegerValueField(.eventTargetUnixProcessID))
        enqueue { monitor in
          let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
          if let target, target > 0, target != front { return }
          if !monitor.hasPendingKeyOrClick { monitor.onBusyNotice(now) }
        }
        return nil
      }
    } else {
      decision = .invalidate
    }
    let ticket: UUID?
    if case .action(let action, _) = decision, !secureInput, action.correctsTyping {
      ticket = editTicket.withLock { offer in
        guard let current = offer, let id = current.command(for: action),
          keyHistory.withLock({ $0?.revision }) == current.revision
        else { return nil }
        offer = nil
        return id
      }
    } else {
      ticket = nil
    }
    if case .invalidate = decision, type == .keyDown, !secureInput { fixBeforeReturn(event) }
    if ticket == nil, keyHistory.withLock({ $0 != nil }),
      let noted = Self.noted(type, event, decision, secureInput: secureInput)
    {
      // Under this lock Pause either comes first or forgets the key again.
      stateLock.withLock { if !$0.paused { note(noted, at: now) } }
    }
    switch decision {
    case .pass:
      break
    case .suppress:
      return nil
    case .invalidate:
      enqueue(coalescing: \TapState.queuedInvalidationID) {
        $0.accentedWord = nil
        $0.onInvalidate()
      }
      let flags = event.flags
      if type == .keyDown, !secureInput,
        flags.intersection([.maskAlternate, .maskControl, .maskCommand]) == .maskAlternate
      {
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        enqueue { $0.deliverOptionKey(key, flags: flags) }
      }
    case .scroll:
      // Its own queue entry, so a scroll can never stand in for a click or key behind it.
      enqueue(coalescing: \TapState.queuedScrollID) { if !$0.isWriting() { $0.onInvalidate() } }
    case .dismissAI:
      enqueue { monitor in
        monitor.onDismissAI()
        // A cancelled rewrite keeps its editor, but queued re-entry belongs to the next shortcut.
        monitor.stateLock.withLock { state in
          if state.quickOwner != nil { state.quickOwner = UUID() }
        }
      }
      return nil
    case .cancelScreenCapture(let id):
      enqueue { monitor in
        if monitor.screenCaptureID == id { monitor.onDismissAI() }
      }
      return nil
    case .quickKey(let key, let owner):
      enqueue { monitor in
        guard monitor.stateLock.withLock({ $0.quickOwner == owner && !$0.resultMenuTracking })
        else { return }
        monitor.onQuickKey(key)
      }
      return nil
    case .shortcutPaste(let id, let owner):
      enqueue { monitor in
        let paste = monitor.stateLock.withLock { state in
          if state.pasteShortcut == id && state.quickMode == .opening {
            state.pendingQuickPaste = true
            return false
          }
          return state.quickOwner != nil && (state.quickOwner == owner || state.pasteShortcut == id)
        }
        if paste { monitor.onQuickKey(.paste) }
      }
      return nil
    case .resultScroll(let id):
      if let copy = event.copy() {
        let boxed = SendableCGEvent(event: copy)
        enqueue { $0.onResultScroll(boxed.event, id) }
      }
      // Do not let the same gesture scroll the app behind the non-activating panel.
      return nil
    case .enterResult:
      enqueue { $0.onEnterResult() }
      return nil
    case .captureWindow:
      enqueue { $0.onCaptureWindow() }
      return nil
    case .action(let action, let lock):
      let id = action.isScreenCapture || action.isAI ? UUID() : nil
      stateLock.withLock { state in
        state.screenCapture?.cancelled = true
        if state.quickMode == .opening { state.pasteShortcut = nil }
        state.pendingQuickPaste = false
        state.queuedAction = id.map { ($0, action, nil) }
        if action.isScreenCapture {
          state.dismissesAIOnEscape = true
        } else if action.isAI {
          // Keep routing typing to the current owner until the shortcut reaches main.
          state.queuedAction?.opening = .queued
        }
      }
      if let lock { restoreCapsLock(lock) }
      let point = event.location
      enqueue(shortcut: true) { monitor in
        if action.correctsTyping {
          guard monitor.keyboardChanged(), !monitor.stateLock.withLock({ $0.pimKeyboardIsOn })
          else { return }
          monitor.onBusyNotice(nil)
        }
        if let ticket { return monitor.onSentenceCommand(ticket) }
        if let id {
          monitor.stateLock.withLock { state in
            if state.queuedAction?.id == id, state.queuedAction?.opening == .queued {
              state.queuedAction?.opening = .delivering
              state.openingAction = action
              if state.quickMode == nil { state.quickMode = .opening }
            }
          }
        }
        monitor.onAction(action)
        monitor.refocusingQuickActions = action == .quickActions
        monitor.onActionAtPoint(action, point, action.isScreenCapture ? id : nil)
        monitor.refocusingQuickActions = false
        if let id {
          monitor.stateLock.withLock { state in
            // Refocusing a retained panel is already effective, even with another action queued.
            let refocused = action == .quickActions && state.quickOwner != nil
            let current = state.queuedAction?.id == id
            let opening = current && state.queuedAction?.opening != nil && state.quickMode != nil
            if refocused || opening { state.pasteShortcut = id }
            guard current else { return }
            if state.queuedAction?.opening == .deferredClear && state.quickMode == .opening {
              state.quickMode = nil
            }
            state.queuedAction = nil
          }
        }
      }
      return nil
    case .typing(let mode):
      guard let copy = event.copy() else { return pass }
      var actualLength = 0
      var unicode = [UniChar](repeating: 0, count: 8)
      event.keyboardGetUnicodeString(
        maxStringLength: unicode.count, actualStringLength: &actualLength, unicodeString: &unicode)
      let boxed = SendableCGEvent(event: copy)
      enqueue(typingUnits: max(actualLength, 1)) { $0.deliverTyping(boxed.event, mode: mode) }
    }
    return pass
  }

  /// In a chat Return sends the text, so a fix that is ready goes first. The keys behind it wait in
  /// macOS and keep their order. Every other Return passes at once.
  private nonisolated func fixBeforeReturn(_ event: CGEvent) {
    let key = event.getIntegerValueField(.keyboardEventKeycode)
    guard key == 36 || key == 76, !Thread.isMainThread,
      event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
      event.getIntegerValueField(.eventSourceUnixProcessID) == 0,
      event.flags.intersection(Shortcut.modifierMask).subtracting(.maskShift).isEmpty,
      let ticket = returnTicket.withLock({ ticket in
        defer { ticket = nil }
        return ticket
      }),
      keyHistory.withLock({ $0?.isOpen == true && $0?.revision == ticket.revision })
    else { return }
    let written = DispatchSemaphore(value: 0)
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        written.signal()
        return
      }
      onReturn(ticket.id) { written.signal() }
    }
    let (seconds, attoseconds) = Self.longestReturnWait.components
    _ = written.wait(
      timeout: .now() + .milliseconds(Int(seconds * 1000 + attoseconds / 1_000_000_000_000_000)))
  }

  nonisolated func note(_ event: KeyHistory.Event, at now: ContinuousClock.Instant = .now) {
    guard
      keyHistory.withLock({ history in
        history?.note(event, at: now)
        return history != nil
      })
    else { return }
    switch event {
    case .key(let key, _, _, _):
      tell {
        $0.keys += 1
        $0.letters += key == KeyHistory.backspace ? -1 : 1
      }
    case .interruption: tell { $0 = KeyNews(isInterrupted: true) }
    case .layout: break
    }
  }

  /// One visit to the main thread for all the news until it gets there.
  private nonisolated func tell(_ change: @Sendable (inout KeyNews) -> Void) {
    let isFirst = keyNews.withLock { news in
      change(&news.0)
      defer { news.isSent = false }
      return news.isSent
    }
    guard isFirst else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      let news = keyNews.withLock { news in
        defer { news = (KeyNews(), true) }
        return news.0
      }
      onKeyNews(news)
    }
  }

  /// What the key history learns from an event, nil when the event does not concern the text.
  private nonisolated static func noted(
    _ type: CGEventType, _ event: CGEvent, _ decision: Decision, secureInput: Bool
  ) -> KeyHistory.Event? {
    let backspace: Int64 = 51
    let key = event.getIntegerValueField(.keyboardEventKeycode)
    let flags = event.flags
    switch decision {
    case .typing: break
    case .invalidate
    where type == .keyDown && key == backspace && !secureInput
      && flags.intersection(Shortcut.modifierMask).isEmpty:
      break
    case .invalidate where type != .scrollWheel: return .interruption
    case .action, .captureWindow: return .interruption
    default: return nil
    }
    // Globe shortcuts type nothing. What another program posts, nobody typed, and it can be a whole
    // word as one key.
    var length = 0
    event.keyboardGetUnicodeString(
      maxStringLength: 0, actualStringLength: &length, unicodeString: nil)
    guard !flags.contains(.maskSecondaryFn), length <= 1,
      event.getIntegerValueField(.eventSourceUnixProcessID) == 0
    else { return .interruption }
    return .key(
      UInt16(truncatingIfNeeded: key), shift: flags.contains(.maskShift),
      capsLock: flags.contains(.maskAlphaShift),
      isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
  }

  private nonisolated static func scrollOwner(
    hit: ScrollOwner?, phase: Int64, momentum: Int64, state: inout TapState
  ) -> ScrollOwner? {
    // Wheel notches are independent of a trackpad's ongoing momentum.
    if phase == 0 && momentum == 0 { return hit }

    // A gesture may enter from outside. Once either panel takes it, keep that owner
    // through momentum, even if the panels reorder or the displayed answer changes.
    let startsGesture =
      phase == CGScrollPhase.began.rawValue || phase == CGScrollPhase.mayBegin.rawValue
    let owner = startsGesture ? hit : state.scrollGesture ?? hit
    state.scrollGesture =
      phase == CGScrollPhase.cancelled.rawValue || momentum == CGMomentumScrollPhase.end.rawValue
      ? nil : owner
    return owner
  }

  /// Nil for ⌘C, which leaves the selection as it is.
  private nonisolated static func selectsText(_ key: Int64, _ flags: CGEventFlags) -> Bool? {
    let modifiers = flags.intersection(Shortcut.modifierMask)
    return switch key {
    case 115, 116, 119, 121, 123...126: modifiers.contains(.maskShift)
    case 0 where modifiers == .maskCommand: true
    case 8 where modifiers == .maskCommand: nil
    default: false
    }
  }

  private nonisolated static func decideKey(
    _ type: CGEventType, key: Int64, flags: CGEventFlags, isRepeat: Bool,
    now: ContinuousClock.Instant, state: inout TapState
  ) -> Decision {
    let modifiers = flags.intersection(Shortcut.modifierMask)
    let reportedLock = flags.contains(.maskAlphaShift)
    let inBounceWindow = state.suppressCapsLockBounceUntil.map { now < $0 } ?? false
    if key != 57 {
      if type == .keyDown && ![.restoring, .released].contains(state.capsShortcut) {
        state.suppressCapsLockBounceUntil = nil
      }
      if state.capsShortcut != .idle,
        !state.shortcuts.contains(where: {
          $0.shortcut.key == 57 && modifiers.contains(CGEventFlags(rawValue: $0.shortcut.modifiers))
        })
      {
        state.capsShortcut = .idle
      }
      if !inBounceWindow { state.capsLocked = reportedLock }
    }

    // A captured press owns repeats and release even after modifiers lift or the chooser closes.
    if type == .keyUp, state.capturedKeys.removeValue(forKey: key) != nil { return .suppress }
    if type == .keyDown {
      if isRepeat, state.capturedKeys[key] != nil { return .suppress }
      state.capturedKeys[key] = nil
    }
    // Return can close its panel while it is held. The rest of the press is not for the app that
    // gets the keyboard back, where it would replace the selected text.
    if state.panelHasKeyboard {
      if type == .keyDown, !isRepeat { state.panelKeys.insert(key) }
      if type == .keyUp { state.panelKeys.remove(key) }
    } else if state.panelKeys.contains(key) {
      if type == .keyUp || !isRepeat { state.panelKeys.remove(key) }
      if type == .keyUp || isRepeat { return .suppress }
    }
    if type == .keyDown {
      // The keys of the shortcut can still be held, and ⌘Return would send a message in the app.
      // Return right after the shortcut waits for the overlay behind it in the queue.
      if key == 36 || key == 76,
        state.awaitsRegion || state.queuedAction?.action.isScreenCapture == true
      {
        // The app already got this press, and gets its release as well.
        if isRepeat { return .suppress }
        state.capturedKeys[key] = .command
        return .captureWindow
      }
      if key == 49, state.selectingScreenText,
        modifiers.intersection([.maskControl, .maskCommand]).isEmpty
      {
        if !isRepeat { state.capturedKeys[key] = .pan }
        return .suppress
      }
      if (state.quickMode == .menu || state.awaitingQuickAction) && !state.paused
        && !state.ownAppFrontmost && state.queuedAction?.action.isScreenCapture != true
      {
        let choice: QuickKey? =
          switch key {
          case 123 where modifiers.isEmpty: .left
          case 124 where modifiers.isEmpty: .right
          case 36, 76: modifiers.isEmpty ? .confirm : nil
          case 9 where modifiers == .maskCommand: .paste
          case 48 where modifiers.isEmpty && state.opensChooser: .enter
          case 97 where modifiers == .maskControl && state.opensChooser: .enter
          default: nil
          }
        if let choice {
          if state.quickMode == .editor && choice != .paste { return .pass }
          // The app already got this press, and gets its release as well.
          guard !isRepeat else { return .suppress }
          state.capturedKeys[key] = .command
          if choice == .paste, let queued = state.queuedAction, queued.opening != nil {
            // Keep Paste in key order. Only a new opening needs a supersedable reservation.
            return .shortcutPaste(queued.id, owner: state.quickOwner)
          }
          if let owner = state.menuOwner,
            state.quickMode == .menu || state.queuedAction?.action == .quickActions
          {
            return .quickKey(choice, owner: owner)
          }
          if choice == .paste { state.pendingQuickPaste = true }
          return .suppress
        }
      }
    }
    if key == 53 {
      // A shortcut can supersede a capture before the main queue has retired its ID.
      let captureID: UUID?
      if let queued = state.queuedAction {
        captureID = queued.action.isScreenCapture ? queued.id : nil
      } else {
        // Once translation starts, Escape follows its handoff to Quick Actions.
        captureID = state.screenCapture?.copiesText == true ? state.screenCapture?.id : nil
      }
      let dismisses =
        captureID != nil
        ? modifiers.isSubset(of: [.maskAlternate, .maskShift])
        : modifiers.isEmpty && !state.ownAppFrontmost
          && (state.dismissesAIOnEscape || state.awaitingQuickAction)
      // Dismissal hides the panel before key-up. Its repeats must not cancel a pending write.
      if type == .keyDown && !isRepeat {
        state.capturedEscape = dismisses
        if dismisses, let id = captureID {
          state.screenCapture?.cancelled = true
          return .cancelScreenCapture(id)
        }
        if dismisses {
          if state.quickMode == .opening { state.quickMode = nil }
          state.pendingQuickPaste = false
          state.queuedAction?.opening = nil
          return .dismissAI
        }
      } else if state.capturedEscape || (dismisses && type == .keyDown) {
        if type == .keyUp { state.capturedEscape = false }
        return .suppress
      }
    }
    let capsFlagsChanged = key == 57 && type == .flagsChanged
    let shortcut = Shortcut(key: key, flags: modifiers)
    let matched = state.shortcuts.first {
      $0.shortcut == shortcut && (!state.pimKeyboardIsOn || !$0.action.correctsTyping)
    }
    // ⌃F6 is the macOS shortcut for the floating window. An app cannot offer it for a panel of Pim,
    // and a draft of Pim does not lead to its result either.
    if key == 97, modifiers == .maskControl, type == .keyDown, matched == nil, !state.paused,
      !state.ownAppFrontmost, !state.resultHasKeyboard, state.scrollTargets.result != nil
    {
      guard !isRepeat else { return .suppress }
      state.capturedKeys[key] = .command
      return .enterResult
    }
    // The editor owns its keystrokes. Do not feed its contents to Auto, Retype or Undo.
    if state.panelHasKeyboard, matched?.action.isAI != true, matched?.action != .captureText {
      return .pass
    }
    if let matched, !state.paused,
      !state.ownAppFrontmost || (state.selectingScreenText && matched.action.isScreenCapture)
    {
      guard !isRepeat else { return .suppress }
      if capsFlagsChanged {
        let targetLock = state.capsLocked
        if state.capsShortcut != .idle || (inBounceWindow && reportedLock == targetLock) {
          if reportedLock == targetLock {
            // A restoration echo can arrive before the physical key is released.
            state.capsShortcut = inBounceWindow && state.capsShortcut == .restoring ? .held : .idle
          } else if state.capsShortcut == .restoring {
            // The finger went up before macOS put the lock back.
            state.capsShortcut = .released
          }
          return .suppress
        }
        state.capsShortcut = reportedLock == targetLock ? .held : .restoring
        state.suppressCapsLockBounceUntil = now.advanced(by: .milliseconds(250))
        return .action(
          matched.action, restoreCapsLock: reportedLock != targetLock ? targetLock : nil)
      }
      guard key != 57 else { return .suppress }
      guard type == .keyDown else { return .pass }
      state.capturedKeys[key] = .command
      return .action(matched.action)
    }

    if capsFlagsChanged && !inBounceWindow {
      state.capsLocked = reportedLock
      state.capsShortcut = .idle
    }
    guard matched == nil, !state.paused, type == .keyDown else { return .pass }
    if state.capturesTyping, !state.pimKeyboardIsOn,
      modifiers.intersection([.maskControl, .maskAlternate, .maskCommand]).isEmpty,
      ![36, 48, 51, 53, 76, 117, 123, 124, 125, 126].contains(key)
    {
      return .typing(mode: state.mode)
    }
    return .invalidate
  }

  private func deliverOptionKey(_ key: Int64, flags: CGEventFlags) {
    guard (0...127).contains(key), let id = keyboardID(),
      let typed = Keyboard.withOption(
        keyCode: UInt16(key), shift: flags.contains(.maskShift),
        capsLock: flags.contains(.maskAlphaShift), in: id)
    else { return }
    if typed.isDead {
      accentedWord = .awaitsLetter
    } else if typed.text.unicodeScalars.contains(where: InsertionPointText.isOptionLetter) {
      accentedWord = .open
    }
  }

  private func deliverTyping(_ event: CGEvent, mode: String) {
    // Unsupported layouts and empty translations still consume their place in the queue.
    defer { if pendingTypingUnits == 0 { onTypingQueueDrained() } }
    guard let layout = keyboardID().flatMap(KeyboardLayout.init(sourceID:)) else {
      // Text that Pim cannot follow now sits after the Typing run.
      onInvalidate()
      return
    }
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
    let flags = event.flags
    let translated =
      (0...127).contains(keyCode)
      ? Keyboard.character(
        keyCode: UInt16(keyCode),
        shift: flags.contains(.maskShift),
        capsLock: flags.contains(.maskAlphaShift),
        in: layout)
      : nil
    guard let text = translated ?? NSEvent(cgEvent: event)?.characters, !text.isEmpty
    else { return }
    // The accent takes the next key whatever it is, also Space. The word ends at the Space after it.
    let composes = accentedWord == .awaitsLetter
    let ends = layout != .english || text.allSatisfy(\.isWhitespace)
    accentedWord = composes || accentedWord == .open && !ends ? .open : nil
    guard accentedWord == nil else {
      onInvalidate()
      return
    }
    // Home, End, Page Up and function keys produce only control codes and insert no text.
    if text.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .control }) {
      onInvalidate()
    } else {
      onTyping(text, layout, mode)
    }
  }

  private nonisolated func enqueue(
    typingUnits: Int = 0, coalescing queued: (WritableKeyPath<TapState, Int?> & Sendable)? = nil,
    shortcut: Bool = false,
    _ deliver: @escaping @MainActor @Sendable (InputMonitor) -> Void
  ) {
    let deliveryID = stateLock.withLock { state -> Int? in
      // A shortcut breaks coalescing, but the earlier movement still awaits delivery.
      if let queued, state[keyPath: queued] == state.lastDeliveryID { return nil }
      state.lastDeliveryID += 1
      if let queued { state[keyPath: queued] = state.lastDeliveryID }
      if queued != nil || shortcut { state.pendingAutoInterruptionID = state.lastDeliveryID }
      state.pendingTypingUnits += typingUnits
      return state.lastDeliveryID
    }
    guard let deliveryID else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self,
        self.stateLock.withLock({ state in
          guard deliveryID > state.discardThroughDeliveryID else { return false }
          if let queued, state[keyPath: queued] == deliveryID { state[keyPath: queued] = nil }
          if state.pendingAutoInterruptionID == deliveryID { state.pendingAutoInterruptionID = nil }
          state.pendingTypingUnits -= typingUnits
          return true
        })
      else { return }
      deliver(self)
    }
  }
}
