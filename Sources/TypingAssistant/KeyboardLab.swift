import AppKit
import Carbon
import Observation
import TypingAssistantCore

enum KeyboardLabError: Error {
  case signature, install, enable, restore, disable, remove

  @MainActor var message: String {
    switch self {
    case .signature:
      Localized(
        "ตรวจสอบไฟล์ Pim Keyboard ไม่ได้ จึงยังไม่ย้ายไฟล์",
        "Pim couldn’t verify the keyboard. No unverified files were moved."
      ).s
    case .install:
      Localized(
        "ติดตั้ง Pim Keyboard ไม่สำเร็จ ตรวจสอบว่าเขียนลงโฟลเดอร์ Input Methods ได้",
        "Couldn’t install Pim Keyboard. Check access to the Input Methods folder."
      ).s
    case .enable:
      Localized(
        "macOS ยังไม่ได้เพิ่ม Pim Keyboard ลองอีกครั้งหรือดูที่การตั้งค่าระบบ > แป้นพิมพ์",
        "macOS didn’t enable Pim Keyboard. Try again or check System Settings > Keyboard."
      ).s
    case .restore:
      Localized(
        "เลือกแป้นพิมพ์อื่นจากเมนูภาษาก่อน แล้วลองปิดอีกครั้ง",
        "Select another keyboard in the Input menu, then try turning this off again."
      ).s
    case .disable:
      Localized(
        "macOS ยังไม่ได้เอา Pim Keyboard ออกจากเมนูภาษา ลองปิดอีกครั้ง",
        "macOS hasn’t removed Pim Keyboard from the Input menu. Try turning it off again."
      ).s
    case .remove:
      Localized(
        "ยังเอา Pim Keyboard ออกจาก Input Methods ไม่สำเร็จ ลองปิดอีกครั้ง",
        "Couldn’t remove Pim Keyboard from Input Methods. Try turning it off again."
      ).s
    }
  }
}

@MainActor protocol KeyboardSourceSystem {
  var selected: String? { get }
  var isEnabled: Bool { get }
  var isRegistered: Bool { get }
  func menuStatus() async -> Keyboard.InputMenuStatus
  func register(_ app: URL) throws
  func enable() throws
  func selectAlternative(preferred: String?) throws
  func disable() throws
  func stop(_ app: URL) async throws
}

@MainActor @Observable final class KeyboardLab {
  private(set) var isEnabled = false
  private(set) var needsApproval = false
  private(set) var isBusy = false
  private var error: KeyboardLabError?
  var errorMessage: String? { error?.message }

  @ObservationIgnored private var observers: NotificationObservers?
  @ObservationIgnored private(set) var operation: Task<Void, Never>?
  @ObservationIgnored private var previous: String?
  @ObservationIgnored private(set) var inspection: Task<Void, Never>?
  private let sources: any KeyboardSourceSystem
  private let installation: KeyboardInstallation
  private let restore: Preferences.KeyboardRestore

  convenience init() {
    self.init(sources: MacKeyboardSources(), installation: .current(), restore: .init())
    observers = NotificationObservers(
      [
        .init(kTISNotifySelectedKeyboardInputSourceChanged as String),
        .init(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
      ], in: DistributedNotificationCenter.default()
    ) { [weak self] event in
      let changed = event.name.rawValue == kTISNotifyEnabledKeyboardInputSourcesChanged as String
      MainActor.assumeIsolated { self?.refresh(checkMenu: changed) }
    }
  }

  init(
    sources: any KeyboardSourceSystem, installation: KeyboardInstallation,
    restore: Preferences.KeyboardRestore
  ) {
    self.sources = sources
    self.installation = installation
    self.restore = restore
    previous = restore.sourceID
    refresh()
  }

  func refresh(checkMenu: Bool = false) {
    guard !isBusy else { return }
    let selected = sources.selected
    // The switch also removes an installed keyboard while macOS is waiting for approval.
    let enabled =
      selected == Keyboard.pimInputSourceID || sources.isEnabled || installation.isInstalled
    if enabled != isEnabled {
      isEnabled = enabled
      error = nil
    }
    if !enabled || selected == Keyboard.pimInputSourceID {
      inspection?.cancel()
      needsApproval = false
    } else if checkMenu {
      inspection?.cancel()
      inspection = Task { [weak self, sources] in
        let status = await sources.menuStatus()
        guard !Task.isCancelled, let self, !isBusy else { return }
        if status == .disabled { isEnabled = installation.isInstalled }
        needsApproval = isEnabled && status == .disabled
      }
    }
    if let selected, selected != Keyboard.pimInputSourceID {
      previous = selected
    } else if selected == Keyboard.pimInputSourceID, let previous,
      restore.sourceID != previous
    {
      restore.sourceID = previous
    }
  }

  func setEnabled(_ enabled: Bool) {
    guard !isBusy else { return }
    refresh()
    guard enabled != isEnabled || error != nil else { return }
    inspection?.cancel()
    isBusy = true
    error = nil
    operation = Task { [self] in
      var failure: KeyboardLabError?
      do {
        if enabled { try await turnOn() } else { try await turnOff() }
      } catch {
        failure = error as? KeyboardLabError ?? (enabled ? .install : .remove)
      }
      isBusy = false
      refresh(checkMenu: true)
      self.error = failure
      operation = nil
    }
  }

  private func turnOn() async throws {
    let added = try await installation.install()
    do {
      if added || !sources.isRegistered {
        try sources.register(installation.installed)
        try await confirm(.enable) { sources.isRegistered }
      }
      // TIS can keep reporting disabled in the installer after accepting the request.
      // Leave the verified bundle in place so the user can approve it in their own time.
      if !sources.isEnabled { try sources.enable() }
    } catch {
      if added, !sources.isEnabled, await sources.menuStatus() == .disabled,
        sources.selected != Keyboard.pimInputSourceID
      {
        try await installation.remove()
      }
      throw error
    }
  }

  private func turnOff() async throws {
    try await installation.validateInstalled()
    guard let current = sources.selected else { throw KeyboardLabError.restore }
    if current == Keyboard.pimInputSourceID {
      try sources.selectAlternative(preferred: previous)
      try await confirm(.restore) {
        guard let selected = sources.selected else { return false }
        return selected != Keyboard.pimInputSourceID
      }
    }
    if sources.isEnabled || sources.isRegistered {
      try sources.disable()
      try await confirm(.disable) { !sources.isEnabled }
    }
    try await requireInactive()
    try await sources.stop(installation.installed)
    try await requireInactive()

    // A fresh process can still list the deselected keyboard until the bundle leaves
    // Input Methods. Verify the menu after this reversible move, restoring the same build on failure.
    let archived = try await installation.remove()
    do {
      for delay in [0, 100, 300, 700] {
        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        if try await requireInactive() == .disabled { return }
      }
      throw KeyboardLabError.disable
    } catch {
      if let archived { try await installation.restoreArchivedCopy(archived) }
      throw error
    }
  }

  @discardableResult private func requireInactive() async throws -> Keyboard.InputMenuStatus {
    let status = await sources.menuStatus()
    guard status == .disabled || status == .enabled,
      let current = sources.selected, current != Keyboard.pimInputSourceID, !sources.isEnabled
    else { throw KeyboardLabError.disable }
    return status
  }

  // The Text Input Sources API can return success before the menu changes.
  private func confirm(_ failure: KeyboardLabError, _ done: () -> Bool) async throws {
    for _ in 0..<60 {
      if done() { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    if !done() { throw failure }
  }
}

@MainActor private struct MacKeyboardSources: KeyboardSourceSystem {
  private var keyboard: TISInputSource? { Keyboard.pimInputSource }

  private func property<T>(_ source: TISInputSource, _ key: CFString) -> T? {
    guard let value = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(value).takeUnretainedValue() as? T
  }

  var selected: String? { Keyboard.currentID }
  var isEnabled: Bool {
    guard let keyboard else { return false }
    return property(keyboard, kTISPropertyInputSourceIsEnabled) == true
  }
  var isRegistered: Bool { keyboard != nil }

  func menuStatus() async -> Keyboard.InputMenuStatus {
    await BundledHelper.keyboardStatus()
  }

  func register(_ app: URL) throws {
    guard TISRegisterInputSource(app as CFURL) == noErr else { throw KeyboardLabError.enable }
  }

  func enable() throws {
    guard let keyboard, TISEnableInputSource(keyboard) == noErr else {
      throw KeyboardLabError.enable
    }
  }

  func selectAlternative(preferred: String?) throws {
    let filter = [
      kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String
    ]
    let list =
      TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue()
      as? [TISInputSource] ?? []
    let candidates = list.filter { source in
      guard let id: String = property(source, kTISPropertyInputSourceID) else { return false }
      return id != Keyboard.pimInputSourceID
        && property(source, kTISPropertyInputSourceIsSelectCapable) == true
    }
    let ids = [preferred, KeyboardLayout.english.rawValue, KeyboardLayout.thai.rawValue].compactMap
    { $0 }
    for id in ids {
      if let candidate = candidates.first(where: { property($0, kTISPropertyInputSourceID) == id }),
        TISSelectInputSource(candidate) == noErr
      {
        return
      }
    }
    guard let candidate = candidates.first, TISSelectInputSource(candidate) == noErr else {
      throw KeyboardLabError.restore
    }
  }

  func disable() throws {
    guard let keyboard, selected != Keyboard.pimInputSourceID,
      TISDisableInputSource(keyboard) == noErr
    else { throw KeyboardLabError.disable }
  }

  func stop(_ app: URL) async throws {
    let running = NSRunningApplication.runningApplications(
      withBundleIdentifier: Keyboard.pimInputSourceID)
    for process in running
    where process.bundleURL?.standardizedFileURL.path == app.standardizedFileURL.path {
      guard process.isTerminated || process.terminate() else { throw KeyboardLabError.remove }
      for _ in 0..<40 where !process.isTerminated { try await Task.sleep(for: .milliseconds(50)) }
      guard process.isTerminated else { throw KeyboardLabError.remove }
    }
  }
}
