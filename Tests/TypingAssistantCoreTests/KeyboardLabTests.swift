import Foundation
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@MainActor private final class TestKeyboardSources: KeyboardSourceSystem {
  var selected: String? = KeyboardLayout.thai.rawValue
  var isRegistered = false
  var isEnabled = false
  var awaitsApproval = false
  var otherSession: Keyboard.InputMenuStatus?
  var visibleWhileInstalled: URL?
  var afterMove: Keyboard.InputMenuStatus = .disabled
  var calls: [String] = []
  var failure: KeyboardLabError?
  var fallback = KeyboardLayout.english.rawValue
  var reactivated = false

  func register(_ app: URL) throws {
    #expect(FileManager.default.fileExists(atPath: app.path))
    calls.append("register")
    isRegistered = true
  }

  func enable() throws {
    calls.append("enable")
    if failure == .enable { throw KeyboardLabError.enable }
    if !awaitsApproval { isEnabled = true }
  }

  func selectAlternative(preferred: String?) throws {
    calls.append("select")
    if failure == .restore { throw KeyboardLabError.restore }
    selected = preferred ?? fallback
  }

  func disable() throws {
    #expect(selected != Keyboard.pimInputSourceID)
    calls.append("disable")
    if failure == .disable { throw KeyboardLabError.disable }
    isEnabled = false
  }

  func menuStatus() async -> Keyboard.InputMenuStatus {
    if let visibleWhileInstalled {
      return FileManager.default.fileExists(atPath: visibleWhileInstalled.path)
        ? .enabled : afterMove
    }
    if let otherSession { return otherSession }
    if selected == Keyboard.pimInputSourceID { return .selected }
    return isEnabled ? .enabled : .disabled
  }

  func stop(_ app: URL) async throws {
    calls.append("stop")
    #expect(!isEnabled)
    if reactivated {
      isEnabled = true
      selected = Keyboard.pimInputSourceID
    }
  }
}

@Suite @MainActor struct KeyboardLabTests {
  private func withLab(
    _ test:
      @MainActor (KeyboardLab, TestKeyboardSources, KeyboardInstallation, UserDefaults) async throws
      ->
      Void
  ) async throws {
    let name = TestSettings.suite("PimKeyboardLab")
    let base = FileManager.default.temporaryDirectory.appending(path: name)
    let defaults = try #require(UserDefaults(suiteName: name))
    defer {
      try? FileManager.default.removeItem(at: base)
      defaults.removePersistentDomain(forName: name)
    }
    let install = KeyboardInstallation(
      payload: base.appending(path: "Helper.app"), folder: base.appending(path: "Input Methods"),
      storage: base.appending(path: "Store")
    ) { app in
      guard FileManager.default.fileExists(atPath: app.appending(path: "test-signature").path)
      else { throw KeyboardLabError.signature }
    }
    let contents = install.payload.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist = [
      "CFBundleIdentifier": Keyboard.pimInputSourceID,
      "CFBundleShortVersionString": "0.33.0", "CFBundleVersion": "12", "TACommitHash": "abc",
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      .write(to: contents.appending(path: "Info.plist"))
    try Data().write(to: install.payload.appending(path: "test-signature"))
    let sources = TestKeyboardSources()
    let lab = KeyboardLab(sources: sources, installation: install, restore: .init(defaults))
    try await test(lab, sources, install, defaults)
  }

  @Test func startsOffAndRestoresThePreviousKeyboardBeforeRemoval() async throws {
    try await withLab { lab, sources, install, defaults in
      #expect(!lab.isEnabled && !lab.isBusy)
      #expect(sources.calls.isEmpty)
      #expect(!FileManager.default.fileExists(atPath: install.installed.path))
      lab.setEnabled(true)
      lab.setEnabled(false)
      #expect(lab.isBusy)
      await lab.operation?.value
      #expect(lab.isEnabled && !lab.isBusy && lab.errorMessage == nil)
      #expect(sources.calls == ["register", "enable"])
      #expect(sources.selected == KeyboardLayout.thai.rawValue)
      sources.selected = Keyboard.pimInputSourceID
      lab.refresh()
      let reopened = KeyboardLab(sources: sources, installation: install, restore: .init(defaults))
      reopened.setEnabled(false)
      await reopened.operation?.value
      #expect(sources.calls == ["register", "enable", "select", "disable", "stop"])
      #expect(!reopened.isEnabled && reopened.errorMessage == nil)
      #expect(sources.selected == KeyboardLayout.thai.rawValue)
      #expect(!FileManager.default.fileExists(atPath: install.installed.path))
      #expect(FileManager.default.fileExists(atPath: install.disabled.path))
    }
  }

  @Test func enablingAndDisablingTwiceReusesTheCopyAndNeverChangesAnUnrelatedSource() async throws {
    try await withLab { lab, sources, install, _ in
      for _ in 0..<2 {
        lab.setEnabled(true)
        await lab.operation?.value
        #expect(lab.isEnabled && lab.errorMessage == nil)
        #expect(FileManager.default.fileExists(atPath: install.installed.path))
        #expect(!FileManager.default.fileExists(atPath: install.disabled.path))
        sources.selected = "other.keyboard"
        lab.setEnabled(false)
        await lab.operation?.value
        #expect(!lab.isEnabled && lab.errorMessage == nil)
        #expect(sources.selected == "other.keyboard")
        #expect(!FileManager.default.fileExists(atPath: install.installed.path))
        let copies = try FileManager.default.contentsOfDirectory(atPath: install.storage.path)
        #expect(copies == ["Pim Keyboard.archived"])
      }
      #expect(!sources.calls.contains("select"))
    }
  }

  @Test(arguments: [KeyboardLabError.restore, .disable])
  func aRefusalLeavesTheEnabledKeyboardInstalled(problem: KeyboardLabError) async throws {
    try await withLab { lab, sources, install, _ in
      lab.setEnabled(true)
      await lab.operation?.value
      sources.selected = Keyboard.pimInputSourceID
      sources.failure = problem
      lab.setEnabled(false)
      await lab.operation?.value
      #expect(lab.isEnabled)
      #expect(lab.errorMessage != nil && !lab.isBusy)
      #expect(!sources.calls.contains("stop"))
      #expect(FileManager.default.fileExists(atPath: install.installed.path))
      #expect(!FileManager.default.fileExists(atPath: install.disabled.path))
    }
  }

  @Test func aFailedEnableLeavesNoPartialInstallationAndCanRetry() async throws {
    try await withLab { lab, sources, install, _ in
      sources.failure = .enable
      lab.setEnabled(true)
      await lab.operation?.value
      #expect(!lab.isEnabled && !lab.isBusy && lab.errorMessage != nil)
      #expect(!FileManager.default.fileExists(atPath: install.installed.path))
      sources.failure = nil
      lab.setEnabled(true)
      await lab.operation?.value
      #expect(lab.isEnabled && lab.errorMessage == nil)
    }
  }

  @Test(arguments: [true, false])
  func canRemoveTheKeyboardBeforeOrAfterMacOSApproval(allow: Bool) async throws {
    try await withLab { lab, sources, install, defaults in
      sources.awaitsApproval = true
      lab.setEnabled(true)
      await lab.operation?.value
      #expect(sources.calls == ["register", "enable"])
      #expect(!sources.isEnabled)
      #expect(lab.isEnabled && !lab.isBusy && lab.errorMessage == nil)
      #expect(FileManager.default.fileExists(atPath: install.installed.path))

      let reopened = KeyboardLab(sources: sources, installation: install, restore: .init(defaults))
      #expect(reopened.isEnabled)
      if allow {
        sources.isEnabled = true
        sources.selected = Keyboard.pimInputSourceID
        reopened.refresh()
      }
      reopened.setEnabled(false)
      await reopened.operation?.value
      #expect(!reopened.isEnabled && reopened.errorMessage == nil)
      #expect(sources.selected == KeyboardLayout.thai.rawValue)
      #expect(!FileManager.default.fileExists(atPath: install.installed.path))
      #expect(FileManager.default.fileExists(atPath: install.disabled.path))
      #expect(sources.calls.contains("select") == allow)
    }
  }

  @Test func changedSourceDuringShutdownDoesNotMoveAnActiveKeyboard() async throws {
    try await withLab { lab, sources, install, _ in
      lab.setEnabled(true)
      await lab.operation?.value
      sources.reactivated = true
      lab.setEnabled(false)
      await lab.operation?.value
      #expect(lab.isEnabled && lab.errorMessage != nil)
      #expect(FileManager.default.fileExists(atPath: install.installed.path))
    }
  }

  @Test func macOSKeepsAnInactiveSourceVisibleUntilItsBundleLeavesInputMethods() async throws {
    try await withLab { lab, sources, install, _ in
      lab.setEnabled(true)
      await lab.operation?.value
      sources.selected = Keyboard.pimInputSourceID
      sources.visibleWhileInstalled = install.installed
      lab.setEnabled(false)
      await lab.operation?.value
      #expect(lab.errorMessage == nil)
      #expect(!lab.isEnabled && !install.isInstalled)
      #expect(sources.selected == KeyboardLayout.thai.rawValue)
      #expect(FileManager.default.fileExists(atPath: install.disabled.path))
    }
  }

  @Test(arguments: [Keyboard.InputMenuStatus.selected, .unavailable])
  func aCachedDisabledFlagCannotAuthorizeRemoval(live: Keyboard.InputMenuStatus) async throws {
    try await withLab { lab, sources, install, _ in
      lab.setEnabled(true)
      await lab.operation?.value
      sources.isEnabled = false
      sources.otherSession = live
      lab.setEnabled(false)
      await lab.operation?.value
      #expect(lab.errorMessage != nil)
      #expect(!sources.calls.contains("stop"))
      #expect(install.isInstalled)
      #expect(lab.isEnabled)

      sources.otherSession = .disabled
      lab.setEnabled(false)
      await lab.operation?.value
      #expect(!lab.isEnabled && lab.errorMessage == nil)
      #expect(!install.isInstalled)
    }
  }

  @Test(arguments: [Keyboard.InputMenuStatus.selected, .unavailable, .enabled])
  func unconfirmedRemovalReturnsTheExactOriginalCopy(status: Keyboard.InputMenuStatus) async throws
  {
    try await withLab { lab, sources, install, _ in
      lab.setEnabled(true)
      await lab.operation?.value
      let marker = install.installed.appending(path: "original")
      try Data("original".utf8).write(to: marker)
      sources.visibleWhileInstalled = install.installed
      sources.afterMove = status
      lab.setEnabled(false)
      await lab.operation?.value
      #expect(sources.calls.contains("stop"))
      #expect(lab.errorMessage != nil && lab.isEnabled)
      #expect(try Data(contentsOf: marker) == Data("original".utf8))
      #expect(!FileManager.default.fileExists(atPath: install.disabled.path))
      sources.afterMove = .disabled
      lab.setEnabled(false)
      await lab.operation?.value
      #expect(!lab.isEnabled && lab.errorMessage == nil && !install.isInstalled)
    }
  }

  @Test func systemRemovalKeepsAnInstalledCopyRemovableAndExplainsHowToRetry() async throws {
    try await withLab { lab, sources, install, _ in
      lab.setEnabled(true)
      await lab.operation?.value
      #expect(install.isInstalled)
      sources.isEnabled = false
      lab.refresh(checkMenu: true)
      await lab.inspection?.value
      #expect(lab.isEnabled && lab.needsApproval)
      let model = SettingsModel(keyboardLab: lab)
      let detail = try #require(model.labsGroups.first?.items.first?.detail)
      #expect(detail.contains("ติดตั้งแล้ว") || detail.contains("Installed"))

      sources.otherSession = .enabled
      lab.refresh(checkMenu: true)
      await lab.inspection?.value
      #expect(lab.isEnabled && !lab.needsApproval)
      #expect(install.isInstalled)
      sources.otherSession = .disabled
      lab.setEnabled(false)
      await lab.operation?.value
      #expect(!lab.isEnabled && !lab.needsApproval && !install.isInstalled)
    }
  }

  @Test func aSourceWithoutALocalCopyTracksSystemSettings() async throws {
    try await withLab { lab, sources, _, _ in
      sources.isRegistered = true
      sources.isEnabled = true
      lab.refresh()
      #expect(lab.isEnabled)
      sources.isEnabled = false
      lab.refresh()
      #expect(!lab.isEnabled)
      #expect(sources.calls.isEmpty)
    }
  }

  @Test(arguments: [true, false])
  func neverMovesAnotherAppOrASymbolicLink(atLink: Bool) async throws {
    try await withLab { lab, sources, install, _ in
      let files = FileManager.default
      try files.createDirectory(at: install.folder, withIntermediateDirectories: true)
      if atLink {
        try files.createSymbolicLink(at: install.installed, withDestinationURL: install.payload)
      } else {
        try files.createDirectory(at: install.installed, withIntermediateDirectories: true)
      }
      lab.setEnabled(true)
      await lab.operation?.value
      #expect(!lab.isEnabled && lab.errorMessage != nil)
      sources.isEnabled = true
      lab.refresh()
      lab.setEnabled(false)
      await lab.operation?.value
      #expect(lab.isEnabled && lab.errorMessage != nil)
      #expect(sources.calls.isEmpty)
      #expect(files.fileExists(atPath: install.installed.path))
      #expect(files.fileExists(atPath: install.payload.path))
    }
  }
}
