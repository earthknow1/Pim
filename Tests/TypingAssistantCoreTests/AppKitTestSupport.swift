import AppKit
import Testing

@testable import TypingAssistant

@MainActor @discardableResult
func launchTestApp() -> NSApplication {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  app.finishLaunching()
  return app
}

@MainActor func makeTestPanel() -> AIFloatingPanel {
  let panel = AIFloatingPanel()
  panel.animates = false
  return panel
}

@MainActor func topCenterTestAnchor() throws -> AIResultAnchor {
  let anchor = AIResultAnchor(
    position: .topCenter, mouse: .zero, selection: nil,
    visible: try #require(NSScreen.main?.visibleFrame))
  return anchor
}
