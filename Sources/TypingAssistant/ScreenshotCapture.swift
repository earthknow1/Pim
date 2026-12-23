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

    func capture(excludingPanels: Set<CGWindowID>?) async throws -> CGImage {
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      try Task.checkCancellation()
      guard let screen = content.displays.first(where: { $0.displayID == display }) else {
        throw QuickInput.Failure.unreadable
      }
      let hidden = content.windows.filter { window in
        if let excludingPanels { return excludingPanels.contains(window.windowID) }
        return window.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
      }
      let filter = SCContentFilter(display: screen, excludingWindows: hidden)
      let config = SCStreamConfiguration()
      config.showsCursor = false
      config.sourceRect = source
      config.width = Int((source.width * scale).rounded())
      config.height = Int((source.height * scale).rounded())
      return try await SCScreenshotManager.captureImage(
        contentFilter: filter, configuration: config)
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
  private var pending: Task<Void, Never>?
  private var trace: CommandTrace?
  private var restoreCursor: (() -> Void)?
  private var displayObserver: NotificationObservers?
  var isActive: Bool { trace != nil }
  var isSelecting: Bool { !panels.isEmpty }
  var activeID: UUID? { trace?.event.traceID }
  var isPanning: () -> Bool = { false }
  var onSelectingText: (Bool) -> Void = { _ in }
  var onAbandon: () -> Void = {}
  var onEnd: () -> Void = {}
  var onImage: (CGImage, AIResultAnchor) -> Void = { _, _ in }
  var onTextImage: (CGImage, Int, CommandTrace) -> Void = { _, _, _ in }
  var onError: () -> Void = {}
  var canCapture: () -> Bool = { false }

  func start(trace: CommandTrace, destination: Destination = .translation) {
    guard !isActive else {
      trace.end(.busy)
      return
    }
    self.destination = destination
    self.trace = trace
    for screen in NSScreen.screens {
      guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID
      else { continue }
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
      overlay.finish = { [weak self] start, end in
        guard let self, let start, let end else {
          self?.cancel()
          return
        }
        guard
          let region = Region(
            display: id, bounds: CGRect(origin: .zero, size: screen.frame.size),
            scale: screen.backingScaleFactor, from: start, to: end)
        else {
          cancel(.invalidRegion)
          return
        }
        capture(region, on: screen)
      }
      panel.contentView = overlay
      panel.orderFrontRegardless()
      panels.append(panel)
    }
    guard !panels.isEmpty else {
      trace.end(.noDisplay)
      self.trace = nil
      onError()
      return
    }
    if destination.copiesText {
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
            !panels.contains(where: { ($0.contentView as? RegionOverlay)?.selectionRect != nil })
          else { return }
          if delay == 32 || NSCursor.currentSystem?.hotSpot != NSCursor.crosshair.hotSpot {
            NSCursor.crosshair.set()
          }
        }
      }
      onSelectingText(true)
    }
    displayObserver = NotificationObservers(
      [NSApplication.didChangeScreenParametersNotification], in: .default
    ) { [weak self] _ in MainActor.assumeIsolated { self?.cancel() } }
  }

  private func capture(_ region: Region, on screen: NSScreen) {
    guard !panels.isEmpty, let selection = trace else { return }
    let source = region.source
    let bounds = CGRect(
      x: screen.frame.minX + source.minX, y: screen.frame.maxY - source.maxY,
      width: source.width, height: source.height)
    let anchor = AIResultAnchor(
      position: Preferences.resultPosition(), mouse: NSEvent.mouseLocation, selection: bounds,
      visible: screen.visibleFrame)
    let excluded = destination.copiesText ? Set(panels.map { CGWindowID($0.windowNumber) }) : nil
    closePanels()
    guard canCapture() else {
      cancel(.blocked)
      return
    }
    selection.end(.selected)
    let capture = selection.next(.capture)
    trace = capture
    pending = Task { [weak self] in
      do {
        let image = try await region.capture(excludingPanels: excluded)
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
        trace?.end(error is CancellationError ? .cancelled : .captureFailed, error: error)
        trace = nil
        onAbandon()
        onEnd()
        onError()
      }
      self?.displayObserver = nil
    }
  }

  private func closePanels() {
    guard !panels.isEmpty else { return }
    let heldKeyboard = panels.contains(where: \.isKeyWindow)
    for panel in panels { panel.orderOut(nil) }
    panels.removeAll()
    if destination.copiesText {
      // AppKit can give the key window back to an idle draft even while another app is frontmost.
      if heldKeyboard, NSApp.isActive,
        NSWorkspace.shared.frontmostApplication?.processIdentifier
          != ProcessInfo.processInfo.processIdentifier
      {
        NSApp.deactivate()
      }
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
