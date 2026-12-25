import AppKit
import Testing
import os

@testable import TypingAssistant
@testable import TypingAssistantCore

/// What a Mac answers. `allApps` is nil before macOS 27.3, which has no such question.
private func answers(
  trusted: Bool, allApps: Bool?, mayPost: Bool = false
) -> ControlAccessCheck {
  var question: (@Sendable () -> Bool)?
  if let allApps { question = { allApps } }
  return ControlAccessCheck(
    trusted: { trusted }, trustedForAllApps: question, mayPostEvents: { mayPost })
}

private let someApps = answers(trusted: true, allApps: false)

@Test func controlAccessSeparatesAllAppsFromSomeApps() {
  #expect(answers(trusted: true, allApps: true).answer == .allApps)
  #expect(someApps.answer == .someApps)
  #expect(answers(trusted: false, allApps: false).answer == .missing)
}

@Test(arguments: [false, true]) func controlAccessKeepsTheOldAnswerWithoutTheNewQuestion(
  trusted: Bool
) {
  for mayPost in [false, true] {
    let check = answers(trusted: trusted, allApps: nil, mayPost: mayPost)
    #expect(check.answer == (trusted ? .allApps : .missing))
  }
}

@Test func controlAccessKeepsTheOldAnswerWhenTheNewOneContradictsTheRest() {
  #expect(answers(trusted: false, allApps: true, mayPost: true).answer == .missing)
  #expect(answers(trusted: true, allApps: false, mayPost: true).answer == .allApps)
}

@Test func controlAccessBelievesANoAfterTheNewQuestionHasSaidYes() {
  // macOS keeps the first answer about posting for as long as the app runs.
  let allApps = OSAllocatedUnfairLock(initialState: true)
  let check = ControlAccessCheck(
    trusted: { true }, trustedForAllApps: { allApps.withLock { $0 } }, mayPostEvents: { true })
  #expect(check.answer == .allApps)
  allApps.withLock { $0 = false }
  #expect(check.answer == .someApps)
  allApps.withLock { $0 = true }
  #expect(check.answer == .allApps)
}

@Test func controlAccessLooksUpTheNewConstantsByName() {
  // An old constant shows that the lookup reads a real one.
  #expect(
    ControlAccessCheck.constant("kAXTrustedCheckOptionPrompt") == "AXTrustedCheckOptionPrompt")
  #expect(ControlAccessCheck.constant("kAXPimHasNoSuchConstant") == nil)

  let known = [
    "kAXTrustedCheckOptionTargetBundleIdentifier": "target",
    "kAXTrustedCheckTargetAllApplications": "all",
  ]
  #expect(ControlAccessCheck.allAppsQuestion { known[$0] } != nil)
  for missing in known.keys {
    #expect(ControlAccessCheck.allAppsQuestion { $0 == missing ? nil : known[$0] } == nil)
  }
}

@Test @MainActor func accessToSomeAppsNeverCountsAsReady() {
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  var recovery = InputRecovery()
  var access = ControlAccess.someApps
  var running = false
  var starts = 0
  var stops = 0
  func recover(_ trigger: InputRecovery.Trigger) -> String? {
    recovery.enable(monitor, on: trigger, access: access, running: running, bundle: nil) {
      starts += 1
      running = true
      return true
    } stop: {
      stops += 1
      running = false
    }
  }

  #expect(recover(.request) == S.someAppsOnly.s)
  #expect(recover(.poll) == nil)
  #expect(starts == 0 && !running)

  // The change to all apps gets a new tap, because the old one could stay silent.
  access = .allApps
  #expect(recover(.poll) == S.ready.s)
  #expect(starts == 1 && running)

  access = .someApps
  #expect(recover(.poll) == S.someAppsOnly.s)
  #expect((0..<5).allSatisfy { _ in recover(.poll) == nil })
  #expect(starts == 1 && stops == 1 && !running)

  access = .allApps
  #expect(recover(.poll) == S.ready.s)
  #expect(starts == 2 && running)
}

@Test @MainActor func accessToSomeAppsBlocksTheTapAndCommands() {
  let asked = OSAllocatedUnfairLock(initialState: 0)
  let check = ControlAccessCheck(
    trusted: {
      asked.withLock { $0 += 1 }
      return true
    }, trustedForAllApps: { false }, mayPostEvents: { false })
  ControlAccess.$check.withValue(check) {
    // The answer decides before Pim tries a tap. The count shows that each place asks.
    #expect(!InputMonitor.mayRunActiveTap())
    #expect(asked.withLock { $0 } == 1)
    #expect(!ReplacementEnvironment().processTrusted())
    #expect(asked.withLock { $0 } == 2)
    #expect(SettingsModel().access == .someApps)
    #expect(asked.withLock { $0 } == 3)
  }
}

@Test @MainActor func statusMenuExplainsAccessToSomeApps() throws {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  let delegate = AppDelegate(
    input: InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false }))
  defer { delegate.settingsWindow.window.close() }
  let menu = delegate.makeStatusMenu()
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    try ControlAccess.$check.withValue(someApps) {
      delegate.menuWillOpen(menu)
      let shown = try #require(menu.items.first?.attributedTitle?.string)
      #expect(shown.replacing("\n", with: "") == S.someAppsOnly.s)
      #expect(menu.items.contains { $0.title == S.openPermissionMenu.s })
    }
  }
}

@Test @MainActor func settingsShowAccessToSomeAppsAsNotGranted() throws {
  let suite = "Pim.access.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let model = SettingsModel()
  var access = ControlAccess.missing
  var guides = 0
  model.readAccess = { access }
  model.readScreenAccess = { false }
  model.inputStatus = { (true, false) }
  model.openSystemSettings = {}
  model.onPermissionGuide = { _ in guides += 1 }

  model.openPermission()
  access = .someApps
  model.recheck()
  #expect(model.access == .someApps && !model.trusted)
  #expect(model.awaitingPermission && guides == 1)
  model.revealPermissionIfNeeded()
  #expect(model.pane == .permissions && model.reveal == .permission)
  for expected in [PermissionSetup.Launch.setup, .settings] {
    #expect(
      PermissionSetup.launch(model: model, requestedSettings: false, defaults: defaults)
        == expected)
  }

  access = .allApps
  model.recheck()
  #expect(model.access == .granted && model.trusted && !model.awaitingPermission)
}
