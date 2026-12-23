import AppKit
import TypingAssistantCore

@MainActor final class AppKeyboardSession {
  private let paused: () -> Bool
  private let frontmost: () -> String?
  private let currentID: () -> String?
  private let select: (String) -> Void
  private var learningBundle: String?

  init(
    paused: @escaping () -> Bool,
    frontmost: @escaping () -> String? = {
      NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    },
    currentID: @escaping () -> String? = { Keyboard.currentID },
    select: @escaping (String) -> Void = { _ = Keyboard.select($0) }
  ) {
    self.paused = paused
    self.frontmost = frontmost
    self.currentID = currentID
    self.select = select
  }

  func start(in bundle: String?) {
    learningBundle = bundle
  }

  func activate(_ bundle: String?, refreshTarget: () -> String?) {
    // Assistance follows the live app even when its own activation is still queued.
    learningBundle = nil
    let target = refreshTarget()
    guard let bundle, bundle == target else { return }
    let isPaused = paused()
    let current = currentID()
    let foreground = frontmost()
    if let id = Preferences.keyboardIDOnActivation(
      of: bundle, frontmost: foreground, current: current, paused: isPaused)
    {
      select(id)
    }
    if bundle == foreground { learningBundle = bundle }
  }

  func sourceChanged(in activeBundle: String?) {
    guard let bundle = learningBundle, bundle == activeBundle, !paused() else { return }
    let current = currentID()
    guard bundle == frontmost() else { return }
    Preferences.rememberKeyboard(current, for: bundle, paused: false)
  }
}
