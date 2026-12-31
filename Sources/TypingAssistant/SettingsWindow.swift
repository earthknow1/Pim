import AppKit
import SwiftUI

enum SettingsStyle {
  static let defaultContentSize = NSSize(width: 792, height: 600)
  static let sidebarMinWidth: CGFloat = 193
  static let sidebarWidth: CGFloat = 210
  static let contentMinWidth: CGFloat = 500
  static let contentMinHeight: CGFloat = 512
  static let pageWidth: CGFloat = 760
  static let navigationHeight: CGFloat = 52
  static let sidebarTop: CGFloat = 42
  static let sidebarFooterInset: CGFloat = 16
  static let sidebarWordmarkWidth: CGFloat = 43
  static let pickerWidth: CGFloat = 176
  static let inset: CGFloat = 22
  static let sectionGap: CGFloat = 20
  static let cardInset: CGFloat = 16
  static let cardRadius: CGFloat = 16
  static let headingGap: CGFloat = 12
  static let rowGap: CGFloat = 10
  static let controlGap: CGFloat = 8
  static let iconGap: CGFloat = 6
  static let detailGap: CGFloat = 4
  static let iconSize: CGFloat = 26
  static let iconRadius: CGFloat = 6
  static let actionSize: CGFloat = 24
  static let dividerInset = iconSize + rowGap
  static let hairline: CGFloat = 0.5
  static let progressWidth: CGFloat = 68

  static let title = Font.title2.weight(.semibold)
  static let heading = Font.headline
  static let label = Font.body
  static let detail = Font.callout
  static let footnote = Font.subheadline
  static let status = Font.callout.weight(.medium)
  static let secondary = Color.primary.opacity(0.74)
  static let cherry = Color(red: 155 / 255, green: 22 / 255, blue: 71 / 255)
  static let blush = Color(red: 1, green: 227 / 255, blue: 235 / 255)
  static let tint = Color(red: 195 / 255, green: 46 / 255, blue: 100 / 255)

  enum Counts {
    static let width: CGFloat = 416
    static let column: CGFloat = 64
    static let rowHeight: CGFloat = 32
    static let visibleRows = 7
  }

  enum Sheet {
    static let apps = CGSize(width: 648, height: 424)
    static let exceptions = CGSize(width: 544, height: 422)
    static let usage = CGSize(width: 570, height: 456)
    static let mistakes = CGSize(width: 430, height: 300)
    static let searchWidth: CGFloat = 205
    static let assistantWidth: CGFloat = 70
    static let modeWidth: CGFloat = 105
    static let keyboardWidth: CGFloat = 127
    static let commandsWidth: CGFloat = 210
    static let wordWidth: CGFloat = 144
    static let wordHeight: CGFloat = 32
    static let appHeight: CGFloat = 46
    static let radius: CGFloat = 12
  }
}

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate {
  let window: NSWindow
  let model: SettingsModel
  let permissionSetup: PermissionSetup
  private(set) var guide: PermissionGuide? {
    willSet { guide?.close() }
  }
  var onClose: (() -> Void)?
  private static let frameName = "TypingAssistantSettings"

  init(models: LocalModelStore = LocalModelStore(), apple: AppleServices = AppleServices()) {
    model = SettingsModel(models: models, apple: apple)
    permissionSetup = PermissionSetup(model: model)
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: SettingsStyle.defaultContentSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    super.init()
    model.onShowPermissionSetup = { [weak permissionSetup] in permissionSetup?.show() }
    model.onPermissionGuide = { [weak self] access in
      self?.guide = PermissionGuide(
        access: access, someApps: self?.model.access == .someApps, appURL: Bundle.main.bundleURL
      ) { [weak self] action in
        guard let self else { return }
        guide = nil
        guard action == .back else { return }
        if !permissionSetup.bringBack() { show() }
      }
    }
    let host = NSHostingView(rootView: SettingsView(model: model, window: window))
    window.delegate = self
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.title = model.destination.title
    // Keep the window's minimum size independent of SwiftUI's ideal size.
    let container = NSView(frame: NSRect(origin: .zero, size: SettingsStyle.defaultContentSize))
    host.frame = container.bounds
    host.autoresizingMask = [.width, .height]
    container.addSubview(host)
    window.contentView = container
    window.contentMinSize = contentMinimumSize()
    window.center()
  }

  var defaultContentSize: NSSize { SettingsStyle.defaultContentSize }

  func show() {
    let opening = !window.isVisible
    if window.frameAutosaveName.isEmpty {
      window.setFrameUsingName(Self.frameName)
      window.setFrameAutosaveName(Self.frameName)
    }
    window.contentMinSize = contentMinimumSize()
    fitRestoredFrame()
    model.refreshSystem()
    refreshAssistance()
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    focusSidebar()
    if opening { model.revealPermissionIfNeeded() }
  }

  func pollPermissions() {
    guard window.isVisible || permissionSetup.window != nil || guide != nil else { return }
    let waited = model.awaitingPermission
    model.recheck()
    if waited, model.trusted { permissionSetup.bringBack() }
    // Removing Pim, or choosing single apps, changes the steps that are left.
    if let guide, guide.access == .accessibility, !model.trusted,
      guide.someApps != (model.access == .someApps)
    {
      model.onPermissionGuide(.accessibility)
    }
    if let guide {
      let granted = guide.access == .accessibility ? model.trusted : model.screenAccess == .granted
      if !guide.update(
        granted: granted, settingsFrame: PermissionGuide.settingsFrame(),
        settingsIsOpen: PermissionGuide.settingsIsOpen)
      {
        self.guide = nil
      }
    }
  }

  func focusSidebar() {
    // The standalone hosting window needs a first responder for arrow-key navigation.
    func table(in view: NSView) -> NSTableView? {
      if let table = view as? NSTableView { return table }
      return view.subviews.lazy.compactMap { table(in: $0) }.first
    }
    window.contentView?.layoutSubtreeIfNeeded()
    guard let sidebar = window.contentView.flatMap({ table(in: $0) }) else { return }
    window.initialFirstResponder = sidebar
    window.makeFirstResponder(sidebar)
  }

  func refreshAssistance() { model.refreshAssistance() }
  func restore(pane: SettingsPane) {
    model.restore(pane)
    window.title = model.destination.title
  }

  func restoreNavigation(from previous: SettingsWindow) {
    model.restoreNavigation(from: previous.model)
    window.title = model.destination.title
  }

  static func minimumContentSize(
    requiredHeight: CGFloat, minimumWidth: CGFloat, visibleFrame: NSRect,
    frameChromeHeight: CGFloat = 0
  ) -> NSSize {
    NSSize(
      width: min(max(minimumWidth, 0), visibleFrame.width),
      height: min(max(requiredHeight, 0), max(visibleFrame.height - frameChromeHeight, 0)))
  }

  private func contentMinimumSize() -> NSSize {
    let visible =
      (window.screen ?? NSScreen.main)?.visibleFrame
      ?? NSRect(origin: .zero, size: defaultContentSize)
    return Self.minimumContentSize(
      requiredHeight: SettingsStyle.contentMinHeight,
      minimumWidth: SettingsStyle.sidebarMinWidth + SettingsStyle.contentMinWidth,
      visibleFrame: visible,
      frameChromeHeight: window.frame.height - window.contentRect(forFrameRect: window.frame).height
    )
  }

  private func fitRestoredFrame() {
    guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
    let frame = window.frame
    let minimum = window.frameRect(
      forContentRect: NSRect(origin: .zero, size: window.contentMinSize))
    let width = min(max(frame.width, minimum.width), visible.width)
    let height = min(max(frame.height, minimum.height), visible.height)
    let x = min(max(frame.minX, visible.minX), visible.maxX - width)
    let y = min(max(frame.minY, visible.minY), visible.maxY - height)
    window.setFrame(NSRect(x: x, y: y, width: width, height: height), display: false)
  }

  func windowWillClose(_ notification: Notification) {
    guide = nil
    permissionSetup.window?.close()
    model.stopRecording()
    onClose?()
  }
  func windowDidResignKey(_ notification: Notification) { model.stopRecording() }
  func windowDidBecomeKey(_ notification: Notification) {
    model.refreshLogin()
    model.recheck()
    model.appleDictationUsesDoubleFn = VoiceShortcuts.appleDictationUsesDoubleFn
    if model.pane == .ai, model.ai { Task { await model.refreshAppleServices() } }
    if model.pane == .voice, model.voice.enabled { model.refreshVoice() }
    if model.pane == .localModels { Task { await model.refreshModelLibrary() } }
    if model.pane == .labs { model.keyboardLab.refresh(checkMenu: true) }
  }
}
