import AppKit
import ScreenCaptureKit

private final class RegionPanel: NSPanel {
  override var canBecomeKey: Bool { (contentView as? RegionOverlay)?.copiesText == true }
  override var canBecomeMain: Bool { false }

  // On macOS 27 WindowServer can ignore NSCursor.set() from a nonactivating panel.
  // This optional property belongs to Pim's own connection and only lasts for the drag.
  static func allowBackgroundCursor() -> (() -> Void)? {
    guard #available(macOS 27, *), let handle = dlopen(nil, RTLD_LAZY) else { return nil }
    defer { dlclose(handle) }
    typealias Connection = @convention(c) () -> UInt32
    typealias SetOption = @convention(c) (UInt32, UInt32, CFString, CFBoolean) -> CGError
    guard let main = dlsym(handle, "CGSMainConnectionID"),
      let setter = dlsym(handle, "CGSSetConnectionProperty")
    else { return nil }
    let id = unsafeBitCast(main, to: Connection.self)()
    let set = unsafeBitCast(setter, to: SetOption.self)
    let key = "SetsCursorInBackground" as CFString
    guard id != 0, set(id, id, key, kCFBooleanTrue) == .success else { return nil }
    return { _ = set(id, id, key, kCFBooleanFalse) }
  }
}

/// The overlay selects geometry only. No screen pixels are requested before mouse-up.
@MainActor final class ScreenshotCapture {
  struct Region: Sendable {
    let display: CGDirectDisplayID
    let source: CGRect
    let scale: CGFloat

    init?(
      display: CGDirectDisplayID, bounds: CGRect, scale: CGFloat, from a: CGPoint, to b: CGPoint
    ) {
      let box = CGRect(
        x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)
      ).integral.intersection(bounds)
      guard box.width >= 4, box.height >= 4 else { return nil }
      self.display = display
      // ScreenCaptureKit measures points down from this display's top left.
      source = CGRect(
        x: box.minX - bounds.minX, y: bounds.maxY - box.maxY, width: box.width, height: box.height)
      self.scale = min(scale, 4096 / max(box.width, box.height))
    }

    /// Finds out everything a picture needs. Nothing is read until the answer is called.
    @Sendable static func prepare(
      _ region: Region, excludingPanels: Set<CGWindowID>?, excludingAssistive: Bool
    ) async throws -> sending () async throws -> CGImage {
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      try Task.checkCancellation()
      guard let screen = content.displays.first(where: { $0.displayID == region.display }) else {
        throw QuickInput.Failure.unreadable
      }
      let hidden = content.windows.filter { window in
        if excludingAssistive, let owner = window.owningApplication?.bundleIdentifier,
          FrontWindow.assistive.contains(owner)
        {
          return true
        }
        if let excludingPanels { return excludingPanels.contains(window.windowID) }
        return window.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
      }
      let filter = SCContentFilter(display: screen, excludingWindows: hidden)
      let config = SCStreamConfiguration()
      config.showsCursor = false
      config.sourceRect = region.source
      config.width = Int((region.source.width * region.scale).rounded())
      config.height = Int((region.source.height * region.scale).rounded())
      return {
        try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
      }
    }
  }

  enum Destination {
    case translation
    case clipboard(revision: Int)

    var action: ShortcutAction {
      switch self {
      case .translation: .screenshot
      case .clipboard: .captureText
      }
    }

    var copiesText: Bool { action == .captureText }
  }

  private(set) var destination: Destination = .translation
  private var panels: [NSPanel] = []
  private var search: Task<Void, Never>?
  private var pending: Task<Void, Never>?
  private var trace: CommandTrace?
  private var restoreCursor: (() -> Void)?
  private var displayObserver: NotificationObservers?
  var isActive: Bool { trace != nil }
  var isSelecting: Bool { !panels.isEmpty }
  var activeID: UUID? { trace?.event.traceID }
  var isPanning: () -> Bool = { false }
  var onSelectingText: (Bool) -> Void = { _ in }
  /// True while Return can choose the window in front.
  var onAwaitingRegion: (Bool) -> Void = { _ in }
  /// Gets the windows of Pim that stay out of the picture, or nil for all of them.
  var frontWindow: @MainActor (Set<CGWindowID>?) async -> FrontWindow? = { _ in nil }
  var prepare = Region.prepare
  var onNoWindow: (String) -> Void = { _ in }
  var onAbandon: () -> Void = {}
  var onEnd: () -> Void = {}
  var onImage: (CGImage, AIResultAnchor) -> Void = { _, _ in }
  var onTextImage: (CGImage, Int, CommandTrace) -> Void = { _, _, _ in }
  var onError: (_ windowChanged: Bool) -> Void = { _ in }
  var canCapture: () -> Bool = { false }
  private let show: (NSPanel) -> Void
  var overlays: [RegionOverlay] { panels.compactMap { $0.contentView as? RegionOverlay } }

  init(show: @escaping (NSPanel) -> Void = { $0.orderFrontRegardless() }) { self.show = show }

  func start(trace: CommandTrace, destination: Destination = .translation) {
    guard !isActive else {
      trace.end(.busy)
      return
    }
    self.destination = destination
    self.trace = trace
    for screen in NSScreen.screens where Self.displayID(screen) != nil {
      let panel = RegionPanel(
        contentRect: screen.frame, styleMask: [.nonactivatingPanel, .borderless],
        backing: .buffered, defer: false)
      panel.animationBehavior = .none
      panel.level = .screenSaver
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      panel.isOpaque = false
      // WindowServer passes clicks through a fully transparent panel.
      panel.backgroundColor = destination.copiesText ? .black.withAlphaComponent(0.001) : .clear
      panel.hasShadow = false
      panel.hidesOnDeactivate = false
      panel.isMovable = false
      panel.setAccessibilityIdentifier(
        destination.copiesText ? "captureText.overlay" : "ai.screenshot.overlay")
      panel.acceptsMouseMovedEvents = true
      let overlay = RegionOverlay(frame: CGRect(origin: .zero, size: screen.frame.size))
      overlay.copiesText = destination.copiesText
      overlay.isPanning = isPanning
      overlay.onDrag = { [weak self] in self?.stopAwaitingRegion() }
      overlay.finish = { [weak self] start, end in
        guard let self, let start, let end else {
          self?.cancel()
          return
        }
        capture(from: start, to: end, on: screen)
      }
      panel.contentView = overlay
      show(panel)
      panels.append(panel)
    }
    guard !panels.isEmpty else {
      trace.end(.noDisplay)
      self.trace = nil
      onError(false)
      return
    }
    if destination.copiesText {
      if panels.contains(where: \.isVisible) { showCrosshair() }
      onSelectingText(true)
    }
    onAwaitingRegion(true)
    displayObserver = NotificationObservers(
      [NSApplication.didChangeScreenParametersNotification], in: .default
    ) { [weak self] _ in MainActor.assumeIsolated { self?.cancel() } }
  }

  private func showCrosshair() {
    restoreCursor = RegionPanel.allowBackgroundCursor()
    let underPointer = panels.first { $0.frame.contains(NSEvent.mouseLocation) }
    underPointer?.makeKey()
    NSCursor.crosshair.set()
    // On macOS 27 WindowServer can restore the arrow after the first cursor update
    // even while AppKit still reports a crosshair. Never override a drag on another display.
    let delays = if #available(macOS 27, *) { [32, 96, 160] } else { [32] }
    for delay in delays {
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) {
        [weak self, weak underPointer] in
        guard let self, let panel = underPointer, panel.isVisible,
          !overlays.contains(where: { $0.selectionRect != nil })
        else { return }
        if delay == 32 || NSCursor.currentSystem?.hotSpot != NSCursor.crosshair.hotSpot {
          NSCursor.crosshair.set()
        }
      }
    }
  }

  /// Takes the visible part of the window in front, like a drag over its frame. When something else
  /// would be in the picture, nothing is read and the overlay says what to do.
  func captureFrontWindow() {
    guard isSelecting, !overlays.contains(where: { $0.selectionRect != nil }) else { return }
    search?.cancel()
    search = Task { [weak self, frontWindow, excludedPanels] in
      let window = await frontWindow(excludedPanels)
      guard let self, !Task.isCancelled else { return }
      search = nil
      let screens = NSScreen.screens
      guard let window, !window.isCovered, let drag = window.drag(on: screens.map(\.frame)) else {
        // Every try is an event of its own.
        trace?.end(.unavailable)
        trace = trace?.next(.region)
        let problem = Announcement.noCapture(isCovered: window?.isCovered == true)
        for overlay in overlays { overlay.problem = problem }
        onNoWindow(problem)
        return
      }
      capture(from: drag.from, to: drag.to, on: screens[drag.display], of: window)
    }
  }

  private func stopAwaitingRegion() {
    search?.cancel()
    search = nil
    onAwaitingRegion(false)
  }

  private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
    screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID
  }

  /// Translation hides every window of Pim, Capture Text only the overlays.
  private var excludedPanels: Set<CGWindowID>? {
    destination.copiesText ? Set(panels.map { CGWindowID($0.windowNumber) }) : nil
  }

  private func capture(
    from start: CGPoint, to end: CGPoint, on screen: NSScreen, of window: FrontWindow? = nil
  ) {
    guard !panels.isEmpty, let selection = trace else { return }
    guard let id = Self.displayID(screen),
      let region = Region(
        display: id, bounds: CGRect(origin: .zero, size: screen.frame.size),
        scale: screen.backingScaleFactor, from: start, to: end)
    else {
      cancel(.invalidRegion)
      return
    }
    let source = region.source
    let bounds = CGRect(
      x: screen.frame.minX + source.minX, y: screen.frame.maxY - source.maxY,
      width: source.width, height: source.height)
    let anchor = AIResultAnchor(
      position: Preferences.resultPosition(), mouse: NSEvent.mouseLocation, selection: bounds,
      visible: screen.visibleFrame)
    let excluded = excludedPanels
    closePanels()
    guard canCapture() else {
      cancel(.blocked)
      return
    }
    selection.end(.selected)
    let capture = selection.next(.capture)
    trace = capture
    pending = Task { [weak self, prepare, frontWindow] in
      do {
        let shoot = try await prepare(region, excluded, window != nil)
        if let window {
          // The overlay just gave the keyboard back, and the app can need a moment to answer.
          var latest = await frontWindow(excluded)
          for _ in 0..<10 where latest == nil {
            try await Task.sleep(for: .milliseconds(50))
            latest = await frontWindow(excluded)
          }
          guard latest == window else { throw QuickInput.Failure.changed }
        }
        try Task.checkCancellation()
        let image = try await shoot()
        guard let self, !Task.isCancelled else { return }
        pending = nil
        trace = nil
        if canCapture() {
          capture.end(.captured)
          switch destination {
          case .translation:
            CommandTrace.$current.withValue(capture) { onImage(image, anchor) }
          case .clipboard(let revision):
            onTextImage(image, revision, capture)
          }
        } else {
          onAbandon()
          capture.end(.blocked)
        }
        onEnd()
      } catch {
        guard let self, !Task.isCancelled else { return }
        pending = nil
        let outcome: CommandTrace.Outcome =
          switch error {
          case is CancellationError: .cancelled
          case QuickInput.Failure.changed: .changed
          default: .captureFailed
          }
        trace?.end(outcome, error: error)
        trace = nil
        onAbandon()
        onEnd()
        onError(outcome == .changed)
      }
      self?.displayObserver = nil
    }
  }

  private func closePanels() {
    guard !panels.isEmpty else { return }
    let heldKeyboard = panels.contains(where: \.isKeyWindow)
    for panel in panels { panel.orderOut(nil) }
    panels.removeAll()
    stopAwaitingRegion()
    if destination.copiesText {
      if heldKeyboard { NSApp.returnKeyboard() }
      NSCursor.arrow.set()
      restoreCursor?()
      restoreCursor = nil
      onSelectingText(false)
    }
  }

  func cancel(_ reason: CommandTrace.Outcome = .cancelled) {
    guard isActive else { return }
    trace?.end(reason)
    trace = nil
    pending?.cancel()
    pending = nil
    displayObserver = nil
    closePanels()
    onAbandon()
    onEnd()
  }
}
