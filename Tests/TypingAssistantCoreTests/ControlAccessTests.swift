import AppKit
import SwiftUI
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
    ControlAccessCheck.constant("kAXTrustedCheckOptionPrompt") as String?
      == "AXTrustedCheckOptionPrompt")
  #expect(ControlAccessCheck.constant("kAXPimHasNoSuchConstant") == nil)

  let known = [
    "kAXTrustedCheckOptionTargetBundleIdentifier": "target",
    "kAXTrustedCheckTargetAllApplications": "all",
  ]
  func question(canBePartial: Bool, without missing: String? = nil) -> (@Sendable () -> Bool)? {
    ControlAccessCheck.allAppsQuestion(canBePartial: canBePartial) {
      $0 == missing ? nil : known[$0] as CFString?
    }
  }
  #expect(question(canBePartial: true) != nil)
  // An older macOS keeps the old answer even if it should have both names.
  #expect(question(canBePartial: false) == nil)
  for missing in known.keys {
    #expect(question(canBePartial: true, without: missing) == nil)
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
    // The answer decides before Pim tries a tap. The count shows that these places ask.
    #expect(!InputMonitor.mayRunActiveTap())
    #expect(asked.withLock { $0 } == 1)
    #expect(!ReplacementEnvironment().processTrusted())
    #expect(asked.withLock { $0 } == 2)
    #expect(SettingsModel().access == .someApps)
    #expect(asked.withLock { $0 } == 3)
    #expect(AccessibilityText().focusedWindowFrame == nil)
    #expect(asked.withLock { $0 } == 4)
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
  let suite = TestSettings.suite("Pim.access")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let model = SettingsModel()
  var access = ControlAccess.missing
  var guides = 0
  model.readAccess = { access }
  model.readScreenAccess = { false }
  model.inputStatus = { (true, false) }
  model.requestAccess = {}
  model.openSystemSettings = {}
  model.onPermissionGuide = { _ in guides += 1 }

  model.openPermission()
  access = .someApps
  model.recheck()
  #expect(model.access == .someApps && !model.trusted)
  #expect(model.awaitingPermission && guides == 1)
  model.revealPermissionIfNeeded()
  #expect(model.pane == .permissions && model.reveal == .permission)
  for expected in [PermissionSetup.Launch.firstRun, .settings] {
    #expect(
      PermissionSetup.launch(model: model, requestedSettings: false, defaults: defaults)
        == expected)
    PermissionSetup.finishFirstRun(defaults: defaults)
  }

  access = .allApps
  model.recheck()
  #expect(model.access == .granted && model.trusted && !model.awaitingPermission)
}

private let newPage = "System & App Protection Override"

@Test func accessTextsNameThePageOfTheRunningMacOS() {
  func texts() -> [Localized] {
    [S.needsAccessibility, S.openPermissionMenu, S.permissionGroup]
  }
  S.$accessMoved.withValue(false) {
    for text in texts() {
      #expect(text.en.contains("Accessibility") && text.th.contains("การช่วยการเข้าถึง"))
      #expect(!text.en.contains(newPage) && !text.th.contains(newPage))
    }
    #expect(S.permissionDetail.en == "Use shortcuts and read and edit text in other apps.")
  }
  S.$accessMoved.withValue(true) {
    for text in texts() {
      #expect(text.en.contains(newPage) && text.th.contains(newPage))
    }
    // The page asks for a lot, so Pim says what the person allows and why.
    let detail = S.permissionDetail
    #expect(detail.en.contains("whole Mac") && detail.en.contains("Pim needs this"))
    #expect(detail.th.contains("ทั้งเครื่อง") && detail.th.contains("Pim ต้องใช้"))
  }
}

@Test(arguments: [false, true]) @MainActor
func openingAccessSettingsListsPimFirstWhereMacOSHasAList(
  moved: Bool
) {
  S.$accessMoved.withValue(moved) {
    for access in [ControlAccess.missing, .someApps, .allApps] {
      let model = SettingsModel()
      var steps = [String]()
      model.readAccess = { access }
      model.requestAccess = { steps.append("list") }
      model.openSystemSettings = { steps.append("open") }
      model.onPermissionGuide = { _ in steps.append("guide") }
      model.openPermission()
      #expect(
        steps == (moved && access == .missing ? ["list"] : []) + ["open"]
          + (access == .allApps ? [] : ["guide"]))
    }
  }
}

@Test @MainActor func accessGuideShowsTheStepsThatAreLeft() {
  let add = PermissionGuide.steps(someApps: false)
  let again = PermissionGuide.steps(someApps: true)
  #expect(add.count == 3 && again.count == 4)
  #expect(again.dropFirst().map(\.en) == add.map(\.en))
  // After Pim was removed macOS can answer the same for a while, and then no entry is left.
  for text in [again[0], S.addPimAgain, S.someAppsOnly] {
    #expect(text.en.contains("−") && text.en.contains(/if .*list/.ignoresCase()))
    #expect(text.th.contains("−") && text.th.contains("ถ้ามี Pim ในรายการ"))
  }
  for text in [add[1].en, add[1].th] {
    #expect(text.contains("Override System Protections") && text.contains("Choose Apps"))
  }

  func guide(moved: Bool, access: PermissionGuide.Access = .accessibility) -> PermissionGuide {
    S.$accessMoved.withValue(moved) {
      PermissionGuide(access: access, appURL: Bundle.main.bundleURL) { _ in }
    }
  }
  // A password window can hide System Settings for longer than the guide waits for it to open.
  let deadline = ContinuousClock.now.advanced(by: .seconds(60))
  let steps = guide(moved: true)
  #expect(steps.update(granted: false, settingsFrame: nil, settingsIsOpen: true, now: deadline))
  #expect(!steps.update(granted: false, settingsFrame: nil, settingsIsOpen: false, now: deadline))
  #expect(
    !steps.update(
      granted: false, settingsFrame: nil, settingsIsOpen: true,
      now: deadline.advanced(by: .seconds(120))))
  #expect(!steps.update(granted: true, settingsFrame: nil, settingsIsOpen: true, now: deadline))
  for drag in [guide(moved: false), guide(moved: true, access: .screen)] {
    #expect(drag.update(granted: false, settingsFrame: nil, settingsIsOpen: true))
    #expect(!drag.update(granted: false, settingsFrame: nil, settingsIsOpen: true, now: deadline))
  }
}

@Test @MainActor func accessGuideChangesItsStepsWithTheAccess() throws {
  let settings = SettingsWindow()
  defer { settings.window.close() }
  var access = ControlAccess.missing
  settings.model.readAccess = { access }
  settings.model.readScreenAccess = { false }
  try S.$accessMoved.withValue(true) {
    settings.model.onPermissionGuide(.accessibility)
    for next in [ControlAccess.someApps, .missing] {
      access = next
      settings.pollPermissions()
      let guide = try #require(settings.guide)
      #expect(guide.someApps == (next == .someApps))
      settings.pollPermissions()
      #expect(settings.guide === guide)
    }
    access = .allApps
    settings.pollPermissions()
    #expect(settings.guide == nil)
  }
}

@Test @MainActor func accessGuideStaysBesideSystemSettings() {
  let screen = NSRect(x: 0, y: 0, width: 1512, height: 944)
  let guide = NSSize(width: 340, height: 260)
  func place(_ settings: NSRect) -> NSRect {
    NSRect(origin: PermissionGuide.origin(for: guide, beside: settings, in: screen), size: guide)
  }
  for x in [0.0, 390, 700] {
    let settings = NSRect(x: x, y: 200, width: 730, height: 600)
    let frame = place(settings)
    #expect(screen.contains(frame) && !frame.intersects(settings))
    #expect(frame.maxY == settings.maxY)
  }
  // Without room beside it the guide still stays on the screen.
  #expect(screen.contains(place(NSRect(x: 100, y: 0, width: 1300, height: 900))))
  #expect(screen.contains(place(NSRect(x: 0, y: -300, width: 730, height: 400))))
}

@Test @MainActor func setupHintFollowsThePageOpenedLast() {
  let restore = preserveDefaults(["requestedScreenAccess"] + featureKeys)
  defer { restore() }
  turnOn(.captureText)
  for (access, steps) in [(ControlAccess.missing, S.addPim), (.someApps, S.addPimAgain)] {
    UserDefaults.standard.removeObject(forKey: "requestedScreenAccess")
    let model = SettingsModel()
    var screen = false
    model.readAccess = { access }
    model.readScreenAccess = { screen }
    model.requestAccess = {}
    model.requestScreenAccess = {}
    model.openSystemSettings = {}
    model.openScreenSettings = {}
    model.recheck()
    let setup = PermissionSetupView(model: model) {}
    S.$accessMoved.withValue(true) {
      model.openPermission()
      #expect(setup.settingsHint == steps.s)
      // The first request is denied, and the setup for the other permission is still open.
      for _ in 0..<2 {
        model.openScreenPermission()
        #expect(model.awaitingPermission && model.screenAccess == .needsSettings)
        #expect(!setup.settingsHint.contains("Override"))
      }
      model.openPermission()
      #expect(setup.settingsHint == steps.s)
      // With Screen Recording allowed, only the other permission is left.
      model.openScreenPermission()
      screen = true
      model.recheck()
      #expect(setup.settingsHint == steps.s)
    }
  }
}

/// Lays the 27.3 views out without a window. Set TA_SETTINGS_RENDER_DIR to look at them.
@Test @MainActor func accessViewsFitTheNewTexts() throws {
  for language in [AppLanguage.thai, .english] {
    let restore = overrideSettingsAppearance(language, mode: .apple)
    defer { restore() }
    try S.$accessMoved.withValue(true) {
      for access in [ControlAccess.missing, .someApps] {
        let model = SettingsModel()
        model.readAccess = { access }
        model.readScreenAccess = { false }
        model.requestAccess = {}
        model.openSystemSettings = {}
        model.openPermission()
        model.recheck()
        let guide = PermissionGuide(
          access: .accessibility, someApps: access == .someApps, appURL: Bundle.main.bundleURL
        ) { _ in }
        let natural = NSHostingView(rootView: PermissionSetupView(model: model, height: nil) {})
        #expect(natural.fittingSize.height <= SettingsStyle.Setup.size.height)
        let setup = NSHostingView(rootView: PermissionSetupView(model: model) {})
        setup.frame.size = SettingsStyle.Setup.size
        for (name, view) in [("setup", setup), ("guide", try #require(guide.contentView))] {
          view.layoutSubtreeIfNeeded()
          guard let directory = renderDirectory else { continue }
          let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
          view.cacheDisplay(in: view.bounds, to: image)
          try image.representation(using: .png, properties: [:])?.write(
            to: directory.appendingPathComponent("\(language)-27-3-\(name)-\(access).png"))
        }
      }
    }
  }
}
