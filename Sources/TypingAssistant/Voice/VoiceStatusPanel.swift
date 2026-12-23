import AppKit

extension VoiceStatus {
  @MainActor var activity: String {
    switch phase {
    case .preparing: Localized("Pim กำลังเตรียมไมค์", "Pim · Preparing").s
    case .listening: Localized("Pim กำลังฟัง", "Pim · Listening").s
    case .finishing: Localized("Pim กำลังถอดเสียง", "Pim · Transcribing").s
    }
  }

  @MainActor func modelLabel(defaults: UserDefaults = .standard) -> String? {
    Preferences.showsVoiceModelName(defaults: defaults) ? "\(activity) · \(engine.title)" : nil
  }
}

@MainActor final class VoiceStatusPanel: NSPanel {
  private var anchor: AIResultAnchor?

  init() {
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    level = .floating
    hidesOnDeactivate = false
    ignoresMouseEvents = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    isOpaque = false
    hasShadow = true
    backgroundColor = .clear
    animationBehavior = .none
    setAccessibilityIdentifier("voice.status")
  }

  func update(_ status: VoiceStatus?, sourceWindow: @autoclosure () -> CGRect?) {
    guard let label = status?.modelLabel() else {
      if isVisible { orderOut(nil) }
      anchor = nil
      return
    }
    if anchor == nil {
      anchor = AIResultAnchor.capture(
        position: .topCenter, mouse: NSEvent.mouseLocation, selection: nil,
        sourceWindow: sourceWindow())
    }
    guard let anchor else { return }
    let pill = NoticeGeometry.view(for: label)
    setFrame(anchor.place(pill.frame.size, pointsToSelection: false).frame, display: false)
    contentView = pill
    setAccessibilityLabel(label)
    if !isVisible { orderFrontRegardless() }
  }
}

@MainActor final class VoiceUnderline: NSPanel {
  init() {
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    level = .floating
    hidesOnDeactivate = false
    ignoresMouseEvents = true
    collectionBehavior = [.fullScreenAuxiliary, .transient]
    isOpaque = false
    hasShadow = false
    backgroundColor = NSColor(srgbRed: 0.84, green: 0.19, blue: 0.43, alpha: 0.82)
    animationBehavior = .none
    setAccessibilityElement(false)
  }

  func update(_ word: CGRect?) {
    guard let word, !word.isEmpty, let top = NSScreen.screens.first?.frame.maxY else {
      if isVisible { orderOut(nil) }
      return
    }
    let line = CGRect(x: word.minX, y: top - word.maxY, width: word.width, height: 2)
    if frame != line { setFrame(line, display: true) }
    if !isVisible { orderFrontRegardless() }
  }
}
