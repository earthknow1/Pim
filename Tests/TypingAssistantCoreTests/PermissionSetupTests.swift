import AppKit
import Testing

@testable import TypingAssistant

@Test @MainActor func permissionSetupOnlyGuidesTheFirstLaunch() throws {
  let suite = TestSettings.suite("Pim.permissions")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var events = [DiagnosticEvent]()
  let trace = CommandTrace { events.append($0) }
  let model = SettingsModel()
  var trusted = false
  var running = false
  var screen = false
  model.readAccess = { trusted ? .allApps : .missing }
  model.inputStatus = { (running, false) }
  model.readScreenAccess = { screen }
  model.requestAccess = { Issue.record("Unexpected Accessibility request") }
  model.openSystemSettings = { Issue.record("Unexpected Accessibility settings") }
  model.openScreenSettings = { Issue.record("Unexpected Screen Recording settings") }
  model.requestScreenAccess = { Issue.record("Unexpected Screen Recording request") }
  model.onEnable = {
    Issue.record("A status check must not start input")
    return ""
  }

  CommandTrace.$current.withValue(trace) {
    @MainActor func launch(settings: Bool = false) -> PermissionSetup.Launch {
      PermissionSetup.launch(model: model, requestedSettings: settings, defaults: defaults)
    }

    #expect(launch() == .firstRun)
    PermissionSetup.finishFirstRun(defaults: defaults)
    #expect(launch() == .settings)
    trusted = true
    #expect(launch() == .settings)
    running = true
    #expect(launch() == .background)
    #expect(launch(settings: true) == .settings)

    defaults.removePersistentDomain(forName: suite)
    #expect(launch() == .background)
    trusted = false
    running = false
    #expect(launch() == .settings)

    defaults.removePersistentDomain(forName: suite)
    screen = true
    #expect(launch(settings: true) == .settings)
    #expect(launch() == .settings)
    #expect(events.isEmpty)
  }
}

@MainActor func permissionSetupWindowReflectsLiveGrants() throws {
  for language in [AppLanguage.thai, .english] {
    let restore = overrideSettingsAppearance(language, mode: .apple)
    let restoreRequest = preserveDefaults(["requestedScreenAccess"] + featureKeys)
    defer {
      restoreRequest()
      restore()
    }
    UserDefaults.standard.removeObject(forKey: "requestedScreenAccess")
    turnOn(.voice, .captureText)
    let fixture = SettingsFixture()
    defer { fixture.window.close() }
    let setup = fixture.settings.permissionSetup
    let model = fixture.settings.model
    var trusted = false
    var screen = false
    var requests = 0
    var opens = 0
    model.readAccess = { trusted ? .allApps : .missing }
    model.readScreenAccess = { screen }
    model.requestAccess = {}
    model.openSystemSettings = { opens += 1 }
    model.openScreenSettings = { opens += 1 }
    model.requestScreenAccess = { requests += 1 }
    model.onEnable = {
      Issue.record("Setup must not override Pause")
      return ""
    }
    model.inputStatus = { (true, true) }
    var mic = VoiceAccess.Status.notDetermined
    model.readVoiceAccess = { _ in mic }
    try fixture.select(.permissions)
    let micStatus = "permission.microphone.status"
    let micButton = "permission.microphone.row.open"
    let pending = try fixture.tree()
    #expect(pending.find(micStatus)?.name == (language == .thai ? "ขอเมื่อเริ่มใช้" : "On first use"))
    #expect(pending.find(micButton) == nil)
    mic = .denied
    fixture.settings.pollPermissions()
    fixture.settle()
    let denied = try fixture.tree()
    #expect(denied.find(micStatus)?.name == S.permissionMissing.s)
    #expect(denied.find(micButton) != nil)
    mic = .authorized
    fixture.settings.pollPermissions()
    fixture.settle()
    #expect(try fixture.tree().find(micStatus)?.name == S.permissionGranted.s)
    try fixture.press("permissions.setup")
    let window = try #require(setup.window)
    let root = try #require(SettingsAX.application.windows.first { $0.id == "permissions.window" })
    func press(_ id: String) throws {
      let control = try #require(root.find(id), "Missing setup control \(id)")
      #expect(control.pressInEventLoop() == .success)
      fixture.settle()
    }
    func render(_ name: String) throws {
      guard let directory = renderDirectory else { return }
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        window.appearance = NSAppearance(named: appearance)
        fixture.settle()
        let scheme = appearance == .aqua ? "light" : "dark"
        try fixture.render(
          to: directory.appendingPathComponent("\(language)-setup-\(name)-\(scheme).png"),
          window: window)
      }
    }

    #expect(opens == 0 && requests == 0)
    #expect(root.find("setup.done")?.read(kAXEnabledAttribute) as? Bool == false)
    #expect(root.find("setup.later") != nil)
    let heading = try #require(root.find("setup.heading"))
    #expect(heading.string(kAXRoleAttribute) == "AXHeading")
    #expect(heading.name == (language == .thai ? "ตั้งค่าสิทธิ์ให้ Pim" : "Set up Pim on your Mac"))
    #expect(abs(heading.frame.midX - root.frame.midX) <= 1)
    let access = try #require(root.find("setup.accessibility"))
    #expect(heading.frame.maxY < access.frame.minY)
    let capture = try #require(root.find("setup.screen"))
    #expect(root.frame.contains(access.frame) && root.frame.contains(capture.frame))
    #expect(access.frame.maxY < capture.frame.minY)
    try render("missing")
    try press("setup.accessibility.allow")
    #expect(opens == 1 && requests == 0)
    trusted = true
    try press("setup.recheck")
    #expect(root.find("setup.accessibility.granted") != nil)
    #expect(root.find("setup.done")?.read(kAXEnabledAttribute) as? Bool == true)
    #expect(model.access == .paused)
    try render("optional")
    try press("setup.screen.allow")
    #expect(requests == 1 && opens == 1)
    try render("denied")
    try press("setup.screen.allow")
    #expect(requests == 1 && opens == 2)
    screen = true
    model.recheck()
    fixture.settle()
    #expect(root.find("setup.screen.granted") != nil)
    #expect(root.find("setup.recheck") == nil)
    try render("granted")
    try press("setup.done")
    #expect(!window.isVisible && setup.window == nil)
    #expect(fixture.settings.model.pane == .permissions && model.access == .paused)
    try fixture.press("permissions.setup")
    #expect(setup.window?.isVisible == true && requests == 1 && opens == 2)
  }
}

@Test @MainActor func voicePermissionsFollowTheSelectedRecognizerWithoutRecording() {
  let restore = preserveDefaults(["voice"])
  defer { restore() }
  Preferences.setVoice(VoicePreferences(enabled: true, engine: .apple))
  let model = SettingsModel()
  var status = VoiceAccess.Status.notDetermined
  model.readVoiceAccess = { _ in status }
  model.refreshVoiceAccess()
  if #available(macOS 26, *) {
    #expect(model.voicePermissions == [.microphone])
  } else {
    #expect(model.voicePermissions == [.microphone, .speech])
  }
  #expect(model.deniedVoiceAccess == nil)
  model.select(.voice)
  model.editVoice { $0.engine = .lomasub }
  #expect(model.voicePermissions == [.microphone])
  #expect(model.voiceAccess == [.microphone: .notDetermined])
  for current in [VoiceAccess.Status.denied, .restricted, .authorized] {
    status = current
    model.refreshVoiceAccess()
    #expect(model.voiceAccess[.microphone] == current)
    #expect(model.deniedVoiceAccess == (current == .authorized ? nil : .microphone))
  }
  let restoreLanguage = overrideSettingsAppearance(.thai, mode: .apple)
  defer { restoreLanguage() }
  status = .denied
  model.refreshVoiceAccess()
  model.query = "สิทธิ์"
  model.submitSearch()
  #expect(model.pane == .permissions && model.reveal == .permission)
  model.query = "Microphone permission"
  model.submitSearch()
  #expect(model.pane == .permissions && model.reveal == .voicePermission(.microphone))
}

@MainActor func permissionDragGuideFollowsSystemSettings() throws {
  let fixture = SettingsFixture()
  defer { fixture.window.close() }
  let parent = fixture.window.frame
  for language in [AppLanguage.thai, .english] {
    let restore = overrideSettingsAppearance(language, mode: .apple)
    defer { restore() }
    let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Preferences.ownBundle)
    let guide = PermissionGuide(access: .screen, appURL: app ?? Bundle.main.bundleURL) { _ in }
    defer { guide.close() }
    #expect(guide.update(granted: false, settingsFrame: nil))
    #expect(!guide.isVisible)
    #expect(guide.update(granted: false, settingsFrame: parent))
    fixture.settle()
    #expect(guide.isVisible && !guide.isKeyWindow)
    #expect(parent.contains(guide.frame))
    let moved = parent.offsetBy(dx: 10, dy: 20)
    let previous = guide.frame
    #expect(guide.update(granted: false, settingsFrame: moved))
    #expect(guide.frame == previous.offsetBy(dx: 10, dy: 20))
    if let directory = renderDirectory {
      try fixture.render(
        to: directory.appendingPathComponent("\(language)-permission-guide.png"), window: guide)
    }
    #expect(!guide.update(granted: true, settingsFrame: moved))
    #expect(!guide.update(granted: false, settingsFrame: nil))
  }
}
