import AppKit
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@Test @MainActor func appleTranslationAndRewriteReportIndependentAvailability() async {
  var events: [DiagnosticEvent] = []
  let trace = CommandTrace { events.append($0) }
  await CommandTrace.$current.withValue(trace) {
    for language in [AppLanguage.thai, .english] {
      let restoreApple = overrideSettingsAppearance(language, mode: .apple)
      defer { restoreApple() }
      let model = SettingsModel()
      let apple = model.apple
      apple.inspectFoundation = { .disabled }
      apple.inspectPack = { $0.fast ? .missing : .ready }
      #expect(apple.pair(.thaiToEnglish).standard == .checking)
      await model.refreshAppleServices()
      #expect(model.summary(for: .translation).lines.first?.model == "Apple Translation")
      #expect(model.summary(for: .rewrite).lines.first?.model == SettingsModel.notReady.s)
      #expect(apple.missing?.fast == true)
      apple.inspectPack = { $0.fast && $0.from == .thai ? .ready : .missing }
      await model.refreshAppleServices()
      let split = model.summary(for: .translation).lines
      #expect(
        split.map(\.model) == ["Apple Translation", AppleServices.Pack.missing.title, "Apple"])
      apple.inspectFoundation = { .ready(thai: false, english: true) }
      apple.refreshFoundation()
      #expect(apple.pair(.englishToThai).standard == .missing)
      #expect(model.summary(for: .rewrite).lines.first?.model == "Apple Foundation Models")
      #expect(
        model.summary(for: .rewrite).note?.contains(language == .thai ? "ภาษาไทย" : "Thai") == true)
      #expect(model.summary(for: .translation).lines[1].model == "Apple Foundation Models")
      apple.inspectPack = { _ in .oldSystem }
      apple.inspectFoundation = { .oldSystem }
      await model.refreshAppleServices()
      #expect(apple.missing == nil)
      #expect(model.summary(for: .translation).lines.last?.model == SettingsModel.notReady.s)
      #expect(model.summary(for: .rewrite).note?.contains("macOS") == false)
    }
  }
  #expect(events.isEmpty)
}

@Test @MainActor func settingsAccessChecksNeverStartOrResumeInput() {
  let model = SettingsModel()
  var attempts = 0
  var paused = false
  var running = false
  var trusted = false
  model.inputStatus = { (running, paused) }
  model.readAccess = { trusted ? .allApps : .missing }
  model.onEnable = {
    attempts += 1
    return S.ready.s
  }
  model.recheck()
  #expect(model.access == .missing)
  model.revealPermissionIfNeeded()
  #expect(model.pane == .permissions && model.reveal == .permission)
  model.clearReveal()
  model.select(.shortcuts)
  trusted = true
  model.recheck()
  #expect(model.access == .stopped)
  model.revealPermissionIfNeeded()
  #expect(model.pane == .shortcuts && model.reveal == nil)
  // A state change between drawing and clicking Retry must not undo Pause.
  running = true
  paused = true
  model.recoverInput(ifStill: .stopped)
  #expect(model.access == .paused)
  model.recheck()
  trusted = false
  model.recoverInput(ifStill: .paused)
  #expect(model.access == .missing)
  #expect(attempts == 0)
}

@Test @MainActor func deniedScreenCaptureOpensTheGuideOnlyAfterTheSystemPrompt() {
  let restore = preserveDefaults(["requestedScreenAccess"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "requestedScreenAccess")
  var granted = false
  var log: [String] = []
  func launch() -> SettingsModel {
    let model = SettingsModel()
    model.readScreenAccess = { granted }
    model.requestScreenAccess = { log.append("prompt") }
    model.openScreenSettings = { log.append("settings") }
    model.onShowPermissionSetup = { log.append("guide") }
    return model
  }
  // The first request belongs to macOS. The guide must not cover its prompt.
  let first = launch()
  #expect(first.requestCaptureAccess() == .prompted && log == ["prompt"])
  #expect(first.requestCaptureAccess() == .guided && log == ["prompt", "guide"])
  // The guide's own button has to lead to System Settings, not to a prompt that never comes.
  first.openScreenPermission()
  #expect(log == ["prompt", "guide", "settings"])

  // A denial survives a relaunch, when macOS still answers a new request with silence.
  log = []
  let second = launch()
  #expect(second.requestCaptureAccess() == .guided && log == ["guide"])
  granted = true
  #expect(second.requestCaptureAccess() == .granted && log == ["guide"])
  granted = false
  #expect(second.requestCaptureAccess() == .guided && log == ["guide", "guide"])
}

@Test @MainActor func screenPermissionChecksNeverPromptOrResumeInput() {
  let restore = preserveDefaults(["requestedScreenAccess"] + featureKeys)
  defer { restore() }
  turnOn(.captureText)
  UserDefaults.standard.removeObject(forKey: "requestedScreenAccess")
  let model = SettingsModel()
  var granted = false
  var requests = 0
  var opens = 0
  model.readAccess = { .allApps }
  model.inputStatus = { (false, true) }
  model.onEnable = {
    Issue.record("Screen Recording actions must not resume keyboard handling")
    return ""
  }
  model.readScreenAccess = { granted }
  model.requestScreenAccess = {
    requests += 1
    granted = true
  }
  model.openScreenSettings = { opens += 1 }
  model.refreshSystem()
  model.recheck()
  model.revealPermissionIfNeeded()
  #expect(model.screenAccess == .missing && model.reveal == nil)
  #expect(requests == 0 && opens == 0)
  model.openScreenPermission()
  #expect(model.screenAccess == .granted && requests == 1 && opens == 0)
  granted = false
  model.recheck()
  #expect(model.screenAccess == .needsSettings)
  model.openScreenPermission()
  #expect(requests == 1 && opens == 1)
  granted = true
  model.recheck()
  #expect(model.screenAccess == .granted && model.access == .paused)
}

@Test @MainActor func settingsGroupsAndControlNamesAreStableInBothLanguages() {
  let restore = preserveDefaults(["appLanguage"] + featureKeys)
  defer { restore() }
  turnOn(.voice, .ai, .captureText)
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    let model = SettingsModel()
    for pane in SettingsPane.allCases {
      let groups = model.groups(for: pane)
      let rows = groups.flatMap(\.items)
      let expectedGroups =
        switch pane {
        case .permissions, .captureText: 1
        case .voice, .localModels: 2
        case .general: 3
        case .ai, .shortcuts, .labs: 4
        }
      #expect(groups.count == expectedGroups, "\(language) \(pane)")
      #expect(groups.allSatisfy { !$0.title.isEmpty && !$0.items.isEmpty })
      #expect(Set(rows.map(\.id)).count == rows.count)
      #expect(Set(rows.map(\.id.rowID)).count == rows.count)
      #expect(rows.allSatisfy { !$0.title.isEmpty && $0.detail?.isEmpty != true })
      #expect(Set(rows.map(\.title)).count == rows.count)
    }
    #expect(SettingsPane.permissions.title == S.permissionsPane.s)
    #expect(SettingsPane.permissions.symbol == "hand.raised")
    let permissions = model.groups(for: .permissions)
    #expect(permissions.count == 1 && permissions[0].title == S.macOSAccessGroup.s)
    let ids = permissions[0].items.map(\.id)
    #expect(ids.prefix(3) == [.permission, .screenPermission, .voicePermission(.microphone)])
    let general = model.groups(for: .general)
    #expect(general.count == 3 && general.last?.title == S.systemGroup.s)
    // Layout correction is the main job, so it comes before the keyboard's own setting.
    #expect(general.first?.items.map(\.id) == [.auto, .spelling, .shortcuts, .tutorial, .caps])
    #expect(
      !general.flatMap(\.items).contains {
        $0.id == .permission || $0.id == .screenPermission
      })
    let ai = model.groups(for: .ai)
    #expect(ai.first?.items.map(\.id) == [.modelMode, .ai, .manageModels, .modelName])
    #expect(ai[2].items.compactMap(\.subsection).count == 3)
    #expect(ai[2].items.last?.id == .checkEnglish && !model.checksEnglish)
    model.query = "ChindaMT"
    model.submitSearch()
    #expect(
      model.destination == .root(.localModels) && model.reveal == .model(LocalModel.chinda4.id))
    let options = model.modelOptions()
    #expect(Set(options.map(\.title)).count == options.count)
    #expect(!options.contains { $0.id == .aiModel(.rewriteThai) })
    #expect(options.contains { $0.id == .model(LocalModel.chinda4.id) })
    if LocalModel.packs.contains(.gemmaANE) {
      #expect(options.contains { $0.id == .model(LocalModel.gemmaANE.id) })
      model.query = "Gemma"
      model.submitSearch()
      #expect(
        model.destination == .root(.localModels) && model.reveal == .model(LocalModel.gemmaANE.id))
    }
    for name in ["AI & Results", "AI และหน้าต่างผล", "AI และผลลัพธ์"] {
      model.query = name
      #expect(model.matchingPanes.contains(.ai))
    }
    for term in ["แปลเป็นภาษา", "Translate to", "แปลภาษาอื่นเป็น"] {
      model.query = term
      model.submitSearch()
      #expect(model.pane == .ai && model.reveal == .translationTarget, "\(language) \(term)")
    }
    for term in ["การช่วยการเข้าถึง", "สิทธิ์", "Accessibility access", "Accessibility"] {
      model.query = term
      model.submitSearch()
      #expect(model.pane == .permissions && model.reveal == .permission, "\(language) \(term)")
    }
    for term in [S.permissionsPane.th, S.permissionsPane.en, S.macOSAccessGroup.th, "macOS access"]
    {
      model.query = term
      #expect(model.matchingPanes.contains(.permissions), "\(language) \(term)")
    }
    model.select(.general)
    for id in [SettingsItem.ID.permission, .screenPermission] {
      model.revealRow(id)
      #expect(model.pane == .permissions && model.reveal == id)
      #expect(model.destination == .root(.permissions))
      model.select(.general)
    }
  }
}

@Test @MainActor func modelLibraryAlwaysShowsRetainedModelsAndHidesRetiredFiles() throws {
  let restore = preserveDefaults(["appLanguage"] + featureKeys)
  defer { restore() }
  turnOn(.ai)
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let retiredIDs =
    LocalModel.retired.map(\.id) + ["Qwen3.5-4B", "ChindaMT-2B", "Gemma-SEA-LION-v5-E2B"]
  for id in retiredIDs {
    try Data("partial".utf8).write(to: root.appending(path: id + ".gguf"))
  }
  let model = SettingsModel(models: LocalModelStore(directory: root))
  model.select(.localModels)
  let expected = Set(([LocalModel.chinda4] + LocalModel.packs).map { SettingsItem.ID.model($0.id) })
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    for forSearch in [false, true] {
      let ids = model.modelOptions(forSearch: forSearch).map(\.id)
      #expect(ids.count == expected.count && Set(ids) == expected)
    }
    for id in retiredIDs {
      #expect(model.libraryModel(id) == nil)
    }
    for term in ["Qwen", "SEA-LION", "ChindaMT 2B"] {
      model.query = term
      #expect(model.matchingPanes.isEmpty, "\(language) \(term)")
    }
    model.query = "ChindaMT"
    model.submitSearch()
    #expect(model.pane == .localModels && model.reveal == .model(LocalModel.chinda4.id))
    if LocalModel.packs.contains(.gemmaANE) {
      model.query = "Gemma"
      model.submitSearch()
      #expect(model.pane == .localModels && model.reveal == .model(LocalModel.gemmaANE.id))
    }
  }
}

@Test(arguments: [true, false]) @MainActor
func leavingCustomModeSkipsRemovedLanguagePagesInHistory(goingBack: Bool) {
  let restore = preserveDefaults(["modelMode"] + featureKeys)
  defer { restore() }
  turnOn(.ai)
  UserDefaults.standard.set(ModelMode.custom.rawValue, forKey: "modelMode")
  let model = SettingsModel()
  model.select(.ai)
  model.navigate(to: .languages)
  model.revealRow(.modelMode)
  model.select(.shortcuts)
  model.goBack()
  if !goingBack {
    model.goBack()
    model.goBack()
  }
  model.setModelMode(.apple)
  #expect(model.destination == .root(.ai))
  model.goBack()
  #expect(model.destination == .root(.general))
  model.goForward()
  #expect(model.destination == .root(.ai))
  model.goForward()
  #expect(model.destination == .root(.shortcuts))
  #expect(!model.canGoForward)
}

@Test @MainActor func settingsLanguageRebuildKeepsNavigationWithoutStaleSearch() {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  Preferences.setLanguage(.english)
  let previous = SettingsModel()
  previous.select(.ai)
  previous.select(.shortcuts)
  previous.goBack()
  previous.query = "Compare"
  Preferences.setLanguage(.thai)
  let next = SettingsModel()
  next.restoreNavigation(from: previous)
  #expect(next.pane == .ai && next.canGoBack && next.canGoForward)
  #expect(next.query.isEmpty)
  next.goBack()
  #expect(next.pane == .general)
  next.goForward()
  next.goForward()
  #expect(next.pane == .shortcuts)
}

@Test @MainActor func settingsMinimumContentSizeRespectsContentMinHeightAndVisibleFrame() {
  let needed = SettingsStyle.contentMinHeight
  let roomy = NSRect(x: 0, y: 0, width: 1200, height: 1000)
  let size = SettingsWindow.minimumContentSize(
    requiredHeight: needed, minimumWidth: 673, visibleFrame: roomy, frameChromeHeight: 80)
  #expect(size.height == needed)
  #expect(size.width == 673)

  let small = SettingsWindow.minimumContentSize(
    requiredHeight: needed, minimumWidth: 673,
    visibleFrame: NSRect(x: 0, y: 0, width: 640, height: 500), frameChromeHeight: 80)
  #expect(small == NSSize(width: 640, height: 420))
}

@MainActor func generalSwitchesReportModeAndAssistanceChangesSeparately() throws {
  let restore = preserveDefaults(
    [
      "appLanguage", "layoutMode", "capsNoDelay", LabsRecord.switchKey, LabsRecord.spellingKey,
      LabsRecord.englishSpellingKey,
    ] + featureKeys)
  defer { restore() }
  Preferences.setLanguage(.english)
  Preferences.selectMode("Manual")
  Preferences.setVoice(VoicePreferences())
  turnOn(.ai, .captureText)
  UserDefaults.standard.removeObject(forKey: "capsNoDelay")
  let fixture = SettingsFixture()
  defer { fixture.window.close() }
  var changes = 0
  var modeChanges = 0
  fixture.settings.model.onChange = { changes += 1 }
  fixture.settings.model.onModeChange = { modeChanges += 1 }

  #expect(Preferences.capsLockNoDelay)
  #expect(try fixture.tree().find("capsNoDelay")?.value == "1")
  let labs = fixture.settings.model.labs
  let original = labs.isOn
  defer { labs.setOn(original) }
  labs.setOn(false)
  fixture.settle()
  let initialTree = try fixture.tree()
  #expect(initialTree.find("autoFix") == nil && initialTree.find("suggestFix") == nil)
  let typingMode = try #require(initialTree.find("typingMode"))
  #expect(typingMode.role == "AXPopUpButton" && typingMode.value == "Off")
  #expect(fixture.settings.model.typingMode == .off)
  try fixture.chooseMenu("Suggest", in: "typingMode", options: ["Auto", "Suggest", "Off"])
  #expect(labs.isOn && Preferences.mode == "Manual")
  #expect(fixture.settings.model.typingMode == .suggest)
  #expect(try fixture.tree().find("typingMode")?.value == "Suggest")
  modeChanges = 0
  try fixture.chooseMenu("Auto", in: "typingMode")
  #expect(Preferences.mode == "Auto")
  #expect(!labs.isOn && fixture.settings.model.typingMode == .auto)
  #expect(changes == 0 && modeChanges == 1)
  try fixture.chooseMenu("Auto", in: "typingMode")
  #expect(Preferences.mode == "Auto" && !labs.isOn && fixture.settings.model.typingMode == .auto)
  #expect(changes == 0 && modeChanges == 1)
  try fixture.chooseMenu("Off", in: "typingMode")
  #expect(Preferences.mode == "Manual" && !labs.isOn && fixture.settings.model.typingMode == .off)
  #expect(changes == 0 && modeChanges == 2)
  #expect(fixture.settings.model.enabled(.layout) && Preferences.commandEnabled(.layout))
  let originalSpelling = labs.spellingLanguages
  defer {
    for language in SpellingLanguage.allCases {
      labs.setSpelling(language, enabled: originalSpelling.contains(language))
    }
  }
  for language in SpellingLanguage.allCases { labs.setSpelling(language, enabled: false) }
  fixture.settle()
  let spellingTree = try fixture.tree()
  #expect(spellingTree.find("spelling.enabled") == nil)
  let spellingMenu = try #require(spellingTree.find("spelling"))
  #expect(
    spellingMenu.role == "AXMenuButton" && spellingMenu.name == S.spelling.s
      && spellingMenu.value == "0 of 2 on")
  #expect(spellingTree.find("row.spelling")?.find("row.detail")?.name == S.spellingDetail.s)
  try fixture.chooseMenu("Thai", in: "spelling", options: ["Thai", "English"])
  #expect(
    labs.spellingLanguages == [.thai] && labs.spellingEnabled && !labs.isOn
      && Preferences.mode == "Manual" && fixture.settings.model.typingMode == .off)
  #expect(changes == 0 && modeChanges == 3)
  let thaiSpellingTree = try fixture.tree()
  #expect(thaiSpellingTree.find("spelling")?.value == "1 of 2 on")
  let thaiDetail = try #require(thaiSpellingTree.find("row.spelling")?.find("row.detail")?.name)
  #expect(thaiDetail.contains("Thai") && !thaiDetail.contains("English"))
  try fixture.chooseMenu("English", in: "spelling")
  #expect(
    labs.spellingLanguages == [.thai, .english] && labs.spellingEnabled && !labs.isOn
      && Preferences.mode == "Manual" && fixture.settings.model.typingMode == .off)
  #expect(changes == 0 && modeChanges == 4)
  let bothSpellingTree = try fixture.tree()
  #expect(bothSpellingTree.find("spelling")?.value == "2 of 2 on")
  let bothDetail = try #require(bothSpellingTree.find("row.spelling")?.find("row.detail")?.name)
  #expect(bothDetail.contains("Thai") && bothDetail.contains("English"))
  try fixture.chooseMenu("Thai", in: "spelling")
  #expect(labs.spellingLanguages == [.english] && labs.spellingEnabled)
  #expect(changes == 0 && modeChanges == 5)
  let englishSpellingTree = try fixture.tree()
  #expect(englishSpellingTree.find("spelling")?.value == "1 of 2 on")
  let englishDetail = try #require(
    englishSpellingTree.find("row.spelling")?.find("row.detail")?.name)
  #expect(englishDetail.contains("English") && !englishDetail.contains("Thai"))
  try fixture.chooseMenu("English", in: "spelling")
  #expect(labs.spellingLanguages.isEmpty && !labs.spellingEnabled)
  #expect(changes == 0 && modeChanges == 6)
  #expect(try fixture.tree().find("spelling")?.value == "0 of 2 on")

  #expect(try fixture.tree().find("aiEnabled") == nil)
  try fixture.select(.ai)
  #expect(try fixture.tree().find("aiEnabled")?.value == "1")
  try fixture.press("aiEnabled")
  #expect(!Preferences.aiEnabled())
  #expect(changes == 1 && modeChanges == 6)
  let inactive = try fixture.tree()
  let page = try #require(inactive.find("settings.page.ai"))
  #expect(
    page.all.filter { $0.id.hasPrefix("row.") && $0.role == "AXGroup" }.map(\.id) == ["row.ai"])
  #expect(page.find("aiEnabled")?.value == "0" && page.find("row.detail")?.name == S.aiPurpose.s)
  #expect(inactive.find(SettingsPane.localModels.sidebarID) == nil)
  try fixture.press("aiEnabled")
  #expect(try fixture.tree().find("ai.translationTarget")?.enabled == true)
  #expect(try fixture.tree().find(SettingsPane.localModels.sidebarID) != nil)
  try fixture.press("aiEnabled")
  try fixture.select(.general)
  #expect(try fixture.tree().find("notice.enabled")?.enabled == true)
  try fixture.press("general.shortcuts")
  for command in ["quickActions", "translation", "rewrite", "screenshot"] {
    #expect(try fixture.tree().find(command) == nil, "\(command)")
  }
  #expect(try fixture.tree().find("captureText")?.enabled == true)

  try fixture.select(.captureText)
  #expect(try fixture.tree().find("captureText.enabled")?.value == "1")
  try fixture.press("captureText.shortcut")
  #expect(fixture.settings.model.pane == .shortcuts)
  #expect(fixture.settings.model.reveal == .shortcut(.captureText))
  try fixture.select(.captureText)
  try fixture.press("captureText.enabled")
  #expect(!Preferences.commandEnabled(.captureText))
  #expect(try fixture.tree().find("captureText.shortcut") == nil)
  try fixture.select(.shortcuts)
  #expect(try fixture.tree().find("captureText") == nil)
  #expect(try fixture.tree().find("layout")?.enabled == true)
}

@Test(arguments: [
  (SettingsPane.general, SettingsItem.ID.auto, "auto-correct"),
  (.general, .auto, "แก้คำที่พิมพ์ผิดแป้นอัตโนมัติ"),
  (.general, .auto, "Manual"), (.general, .auto, "Suggest"), (.general, .auto, "แนะนำ"),
  (.general, .auto, "Off"), (.general, .auto, "ปิด"), (.general, .auto, "แก้อัตโนมัติ"),
  (.general, .spelling, "ตรวจคำสะกดไทย"), (.general, .spelling, "Check Thai spelling"),
  (.general, .spelling, "ตรวจคำสะกดอังกฤษ"), (.general, .spelling, "Check English spelling"),
  (.general, .spelling, "ตรวจคำสะกด"), (.general, .spelling, "Check spelling"),
  (.general, .language, "App language"), (.general, .language, "ภาษาของแอป"),
  (.general, .language, "Follow macOS"), (.general, .language, "ตาม macOS"),
  (.general, .language, "Thai"), (.general, .language, "ไทย"),
  (.general, .language, "English"), (.general, .language, "อังกฤษ"),
  (.general, .apps, "ผู้ช่วย"), (.general, .apps, "Assistant"), (.general, .apps, "assistance"),
  (.ai, .modelMode, "Default (Apple)"), (.ai, .modelMode, "ค่าเริ่มต้น (Apple)"),
  (.ai, .modelMode, "Recommended"), (.ai, .modelMode, "แนะนำ"),
])
@MainActor func settingsSearchFindsItemsByTheirOldNames(
  pane: SettingsPane, item: SettingsItem.ID, name: String
) {
  let restoreFeatures = preserveDefaults(featureKeys)
  defer { restoreFeatures() }
  turnOn(.ai)
  for language in [AppLanguage.thai, .english] {
    let restoreAppearance = overrideSettingsAppearance(language, mode: .apple)
    defer { restoreAppearance() }
    let items = SettingsModel().groups(for: pane, forSearch: true).flatMap(\.items)
    #expect(items.filter { $0.matches(name) }.map(\.id).contains(item))
  }
}

@Test @MainActor func settingsNamesTheScreenCaptureShortcuts() throws {
  let keys = featureKeys + ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(keys)
  defer { restore() }
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  turnOn(.voice, .ai, .captureText)
  for language in [AppLanguage.thai, .english] {
    let restoreAppearance = overrideSettingsAppearance(language, mode: .apple)
    defer { restoreAppearance() }
    let model = SettingsModel()
    let groups = model.groups(for: .shortcuts)
    #expect(groups.count == 4)
    #expect(groups[2].title == Localized("AI และการจับภาพหน้าจอ", "AI & screen capture").s)
    let items = groups[2].items
    #expect(
      items.map(\.id) == [
        .shortcut(.screenshot), .shortcut(.captureText), .shortcut(.translation),
        .shortcut(.rewrite), .shortcut(.quickActions),
      ])
    let capture = try #require(items.first { $0.id == .shortcut(.captureText) })
    let screenshot = try #require(items.first { $0.id == .shortcut(.screenshot) })
    #expect(
      capture.title
        == (language == .thai ? "คัดลอกข้อความจากหน้าจอ" : "Capture Text to Clipboard"))
    #expect(
      screenshot.title == (language == .thai ? "แปลจากหน้าจอ" : "Translate Screenshot"))
    #expect(capture.help.contains(language == .thai ? "บันทึกหน้าจอ" : "Screen Recording"))
    #expect(screenshot.help.contains(language == .thai ? "บันทึกหน้าจอ" : "Screen Recording"))
    #expect(capture.id.systemSymbol == "text.viewfinder")
    #expect(screenshot.id.systemSymbol == "viewfinder")
    #expect(capture.keywords.contains("⌃⌥⌘7"))
    #expect(screenshot.keywords.contains("⌃⌥⌘5"))
    #expect(S.screenPermissionDetail.s.contains(language == .thai ? "คัดลอกข้อความ" : "copy text"))
  }
}

@MainActor func settingsLanguagePickerSetsLanguageAndNotifiesOwner() throws {
  let restore = preserveDefaults([
    "appLanguage", "layoutMode", LabsRecord.switchKey, LabsRecord.spellingKey,
    LabsRecord.englishSpellingKey,
  ])
  defer { restore() }
  Preferences.setLanguage(.english)
  Preferences.selectMode("Manual")
  let fixture = SettingsFixture()
  defer { fixture.window.close() }
  let labs = fixture.settings.model.labs
  let original = labs.isOn
  defer { labs.setOn(original) }
  labs.setOn(false)
  var changes = 0
  var languageChanges = 0
  fixture.settings.model.onChange = { changes += 1 }
  fixture.settings.model.onLanguageChange = { languageChanges += 1 }

  try fixture.search("Follow macOS")
  #expect(fixture.settings.model.pane == .general && fixture.settings.model.reveal == .language)
  fixture.settle(0.25)
  let englishLanguage = try #require(try fixture.tree().find("language"))
  #expect(englishLanguage.role == "AXPopUpButton" && englishLanguage.value == "English")
  try fixture.chooseMenu("Thai", in: "language", options: ["Follow macOS", "Thai", "English"])
  #expect(Preferences.language == .thai)
  #expect(changes == 1 && languageChanges == 1)

  let thai = SettingsFixture()
  defer { thai.window.close() }
  try thai.search("ปิด")
  #expect(thai.settings.model.pane == .general && thai.settings.model.reveal == .auto)
  thai.settle(0.25)
  let thaiMode = try #require(try thai.tree().find("typingMode"))
  #expect(thaiMode.role == "AXPopUpButton" && thaiMode.value == "ปิด")
  try thai.chooseMenu("แนะนำ", in: "typingMode", options: ["แก้อัตโนมัติ", "แนะนำ", "ปิด"])
  #expect(thai.settings.model.typingMode == .suggest)
  #expect(try thai.tree().find("typingMode")?.value == "แนะนำ")
  try thai.chooseMenu("ปิด", in: "typingMode")
  #expect(thai.settings.model.typingMode == .off)

  let thaiLabs = thai.settings.model.labs
  let originalSpelling = thaiLabs.spellingLanguages
  defer {
    for language in SpellingLanguage.allCases {
      thaiLabs.setSpelling(language, enabled: originalSpelling.contains(language))
    }
  }
  for language in SpellingLanguage.allCases { thaiLabs.setSpelling(language, enabled: false) }
  thai.settle()
  let thaiSpelling = try #require(try thai.tree().find("spelling"))
  #expect(thaiSpelling.role == "AXMenuButton" && thaiSpelling.value == "เปิด 0 จาก 2")
  try thai.chooseMenu("ไทย", in: "spelling", options: ["ไทย", "อังกฤษ"])
  #expect(thaiLabs.spellingLanguages == [.thai])
  #expect(try thai.tree().find("spelling")?.value == "เปิด 1 จาก 2")
  try thai.chooseMenu("อังกฤษ", in: "spelling")
  #expect(thaiLabs.spellingLanguages == [.thai, .english])
  #expect(try thai.tree().find("spelling")?.value == "เปิด 2 จาก 2")
  try thai.chooseMenu("ไทย", in: "spelling")
  #expect(thaiLabs.spellingLanguages == [.english])
  #expect(try thai.tree().find("spelling")?.value == "เปิด 1 จาก 2")
  try thai.chooseMenu("อังกฤษ", in: "spelling")
  #expect(thaiLabs.spellingLanguages.isEmpty)
  #expect(try thai.tree().find("spelling")?.value == "เปิด 0 จาก 2")

  try thai.search("ตาม macOS")
  #expect(thai.settings.model.pane == .general && thai.settings.model.reveal == .language)
  thai.settle(0.25)
  let thaiLanguage = try #require(try thai.tree().find("language"))
  #expect(thaiLanguage.role == "AXPopUpButton" && thaiLanguage.value == "ไทย")
  try thai.chooseMenu("อังกฤษ", in: "language", options: ["ตาม macOS", "ไทย", "อังกฤษ"])
  #expect(Preferences.language == .english)
}

/// VoiceOver reads words where the button shows a dash.
@MainActor private func spokenTitle(_ shortcut: Shortcut) -> String {
  shortcut == .unassigned ? "Not set" : shortcut.title
}

@MainActor func shortcutsRecordRejectCancelAndResetThroughTheirVisibleButtons()
  throws
{
  let keys =
    ["appLanguage"] + featureKeys
    + ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(keys)
  defer { restore() }
  Preferences.setLanguage(.english)
  for key in keys.dropFirst() { UserDefaults.standard.removeObject(forKey: key) }
  turnOn(.voice, .ai, .captureText, .check)
  let defaults = ShortcutAction.allCases.map(\.defaultShortcut)
  let fixture = SettingsFixture()
  defer { fixture.window.close() }
  for action in ShortcutAction.allCases {
    #expect(try fixture.tree().find(action.rawValue) == nil)
  }
  try fixture.press("general.shortcuts")
  let root = try fixture.tree()
  for action in ShortcutAction.allCases {
    let buttons = root.all.filter { $0.id == action.rawValue }
    #expect(buttons.count == 1)
    #expect(buttons.first?.value == spokenTitle(Preferences.shortcut(action)))
  }
  try fixture.press("layout")
  #expect(Preferences.isRecording)
  #expect(try fixture.tree().find("layout")?.value == S.recording.s)
  fixture.key(40)
  #expect(Preferences.isRecording)
  #expect(try fixture.tree().find("layout")?.value == S.shortcutRejected.s)
  #expect(try fixture.tree().find("layout")?.help == S.shortcutRejectedHelp.s)
  #expect(
    try fixture.tree().find("shortcut.error")?.name == "Include Control, Option, Shift, or Command."
  )
  fixture.key(40, modifiers: .shift, repeated: true)
  #expect(Preferences.isRecording)
  #expect(Preferences.shortcut(.layout) == .init(key: 51, flags: .maskShift))
  fixture.key(53)
  #expect(!Preferences.isRecording)

  try fixture.press("layout")
  fixture.key(40, modifiers: [.control, .shift])
  #expect(!Preferences.isRecording)
  #expect(Preferences.shortcut(.layout) == .init(key: 40, flags: [.maskControl, .maskShift]))
  #expect(try fixture.tree().find("layout")?.value == Preferences.shortcut(.layout).title)
  try fixture.press("undo")
  fixture.key(40, modifiers: [.control, .shift])
  #expect(try fixture.tree().find("undo")?.value == S.shortcutRejected.s)
  #expect(
    try fixture.tree().find("shortcut.error")?.name
      == "“Fix keyboard layout mistakes” already uses this shortcut. Choose another one or turn that one off first."
  )
  #expect(Preferences.isRecording)
  fixture.key(53)
  #expect(!Preferences.isRecording)
  #expect(try fixture.tree().find("undo")?.value == Preferences.shortcut(.undo).title)

  try fixture.press("undo")
  try fixture.press("navigation.back")
  #expect(!Preferences.isRecording)
  try fixture.press("general.shortcuts")
  try fixture.press("undo")
  fixture.key(37, modifiers: [.control, .shift])
  #expect(Preferences.shortcut(.undo) == .init(key: 37, flags: [.maskControl, .maskShift]))

  // Off appears only while a shortcut is being changed, and frees its keys for another command.
  #expect(try fixture.tree().find("layout.off") == nil)
  try fixture.press("layout")
  #expect(try fixture.tree().find("layout.off")?.name == "Turn Off")
  if let directory = renderDirectory {
    try fixture.render(to: directory.appendingPathComponent("english-shortcut-recording.png"))
  }
  try fixture.press("layout.off")
  #expect(!Preferences.isRecording && Preferences.shortcut(.layout) == .unassigned)
  #expect(try fixture.tree().find("layout")?.value == "Off")
  try fixture.press("layout")
  #expect(try fixture.tree().find("layout.off") == nil)
  fixture.key(53)
  try fixture.press("undo")
  fixture.key(40, modifiers: [.control, .shift])
  #expect(Preferences.shortcut(.undo) == .init(key: 40, flags: [.maskControl, .maskShift]))

  // Voice keys are named too, and reset waits for an answer because it cannot be undone.
  let voice = VoiceShortcuts(
    hold: .rightOption, twice: .rightOption, single: .init(key: 2, flags: .maskControl))
  fixture.settings.model.editVoice { $0.shortcuts = voice }
  try fixture.press("undo")
  fixture.key(2, modifiers: .control)
  #expect(
    try fixture.tree().find("shortcut.error")?.name.contains("“Single-tap to start or stop”")
      == true)
  fixture.key(53)
  func answerReset(_ title: String) throws {
    try fixture.press("shortcuts.reset")
    let alert = try #require(fixture.window.attachedSheet)
    func button(_ view: NSView?) -> NSButton? {
      if let button = view as? NSButton, button.title == title { return button }
      return view?.subviews.lazy.compactMap { button($0) }.first
    }
    try #require(button(alert.contentView)).performClick(nil)
    fixture.settle(0.3)
    #expect(fixture.window.attachedSheet == nil)
  }
  try answerReset("Cancel")
  #expect(Preferences.shortcut(.layout) == .unassigned && Preferences.voice().shortcuts == voice)
  try answerReset("Reset")
  #expect(Preferences.voice().shortcuts == VoiceShortcuts())
  for (action, expected) in zip(ShortcutAction.allCases, defaults) {
    #expect(Preferences.shortcut(action) == expected)
    #expect(try fixture.tree().find(action.rawValue)?.value == spokenTitle(expected))
  }
  try fixture.press("layout")
  fixture.window.close()
  #expect(!Preferences.isRecording)
}

@MainActor func statusMenuAndSettingsToggleTheSameSelectionButton() throws {
  let restore = preserveDefaults([
    "aiEnabled", "showsSelectionButton", "noticesEnabled", Preferences.showModelNameKey,
    "appLanguage",
  ])
  UserDefaults.standard.removeObject(forKey: Preferences.showModelNameKey)
  defer { restore() }
  Preferences.setLanguage(.english)
  Preferences.setAIEnabled(true)
  Preferences.setShowsSelectionButton(true)
  Preferences.setNoticesEnabled(true)
  let delegate = AppDelegate()
  let menu = delegate.makeStatusMenu()
  let fixture = SettingsFixture(settings: delegate.settingsWindow)
  defer { fixture.window.close() }
  try fixture.select(.ai)
  let toggle = try #require(
    menu.items.first { $0.action == NSSelectorFromString("toggleSelectionButton") })
  #expect(toggle.state == .on)
  menu.performActionForItem(at: menu.index(of: toggle))
  fixture.settle()
  #expect(toggle.state == .off)
  #expect(!Preferences.showsSelectionButton())
  #expect(try fixture.tree().find("ai.selectionButton")?.value == "0")
  try fixture.press("ai.selectionButton")
  #expect(toggle.state == .on)
  #expect(Preferences.showsSelectionButton())

  #expect(try fixture.tree().find("ai.modelName")?.value == "1")
  try fixture.press("ai.modelName")
  #expect(!Preferences.showsModelName())
  try fixture.press("ai.modelName")
  #expect(Preferences.showsModelName())

  // Typing commands have their switches in General. AI commands keep theirs with AI, and
  // point back to the shared switch only while it holds them off.
  func switches() throws -> [String] {
    try fixture.tree().all.map(\.id).filter { $0.hasPrefix("notice.") }
  }
  let hint = "Turn on Show status messages in General first."
  #expect(try switches() == ["notice.translation", "notice.rewrite"])
  #expect(try !fixture.tree().all.contains { $0.name == hint })
  try fixture.select(.general)
  #expect(try switches() == ["notice.enabled", "notice.layout", "notice.undo"])
  #expect(try fixture.tree().find("notice.enabled")?.value == "1")
  try fixture.press("notice.enabled")
  #expect(!Preferences.noticesEnabled())
  #expect(!Preferences.showsNotice(.layout))
  #expect(try fixture.tree().find("notice.layout")?.enabled == false)
  try fixture.select(.ai)
  #expect(try fixture.tree().find("notice.translation")?.enabled == false)
  #expect(try fixture.tree().all.count { $0.name == hint } == 2)
  try fixture.select(.general)
  try fixture.press("notice.enabled")
  #expect(Preferences.noticesEnabled())
  #expect(try fixture.tree().find("notice.layout")?.enabled == true)
  withExtendedLifetime(delegate) {}
}

@Test @MainActor func modelSettingsSeparateActionsAndPreserveLanguageChoices() async throws {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let restore = preserveDefaults(modelPreferenceKeys)
  defer {
    restore()
    try? FileManager.default.removeItem(at: root)
  }
  for key in modelPreferenceKeys { UserDefaults.standard.removeObject(forKey: key) }
  let store = LocalModelStore(
    directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"),
    chinda4Fingerprint: (4, "fixture"))
  let settings = SettingsModel(models: store)
  let apple = settings.apple
  var events: [DiagnosticEvent] = []
  let trace = CommandTrace { events.append($0) }
  try await CommandTrace.$current.withValue(trace) {
    apple.inspectPack = { _ in .ready }
    apple.inspectFoundation = { .ready(thai: false, english: true) }
    await settings.refreshAppleServices()
    settings.setModelMode(.recommended)
    #expect(settings.summary(for: .translation).lines.first?.model == "Apple Translation")
    #expect(settings.summary(for: .rewrite).lines.first?.model == "Apple Foundation Models")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("GGUF".utf8).write(to: root.appendingPathComponent("ChindaMT-4B.gguf"))
    #expect(
      settings.summary(for: .translation).lines.map(\.model) == [
        "Apple Translation", "ChindaMT 4B", "Apple",
      ])
    #expect(settings.summary(for: .rewrite).lines.map(\.model) == ["ChindaMT 4B"])
    apple.inspectPack = { $0.fast ? .missing : .ready }
    await settings.refreshAppleServices()
    #expect(settings.summary(for: .translation).lines.map(\.model) == ["ChindaMT 4B", "Apple"])
    apple.inspectPack = { $0.fast && $0.from == .english ? .missing : .ready }
    await settings.refreshAppleServices()
    #expect(
      settings.summary(for: .translation).lines.map(\.model) == [
        "Apple Translation", "ChindaMT 4B", "ChindaMT 4B", "Apple",
      ])
    settings.setModelMode(.custom)
    #expect(settings.summary(for: .translation).lines.map(\.model) == ["Apple"])
    settings.setModelID(LocalModel.appleID, for: .englishToThai)
    settings.setTaskModel(LocalModel.appleID, for: .translation)
    settings.setTaskModel(LocalModel.chinda4.id, for: .translation)
    settings.setTaskModel(LocalModel.appleID, for: .rewrite)
    settings.setModelMode(.apple)
    settings.setTaskModel(LocalModel.appleID, for: .translation)
    settings.setModelMode(.custom)
    let restored = SettingsModel(models: store)
    #expect(restored.modelID(for: .thaiToEnglish) == LocalModel.chinda4.id)
    #expect(restored.modelID(for: .englishToThai) == LocalModel.appleID)
    #expect(restored.modelID(for: .otherTranslation) == LocalModel.appleID)
    #expect(restored.modelID(for: .rewriteThai) == LocalModel.appleID)
    #expect(restored.modelID(for: .rewriteEnglish) == LocalModel.appleID)
    restored.resetOverrides()
    #expect(restored.modelID(for: .englishToThai) == LocalModel.chinda4.id)
    #expect(!restored.hasOverrides)
    Preferences.clearModelID(LocalModel.chinda4.id)
    #expect(restored.modelID(for: .thaiToEnglish) == LocalModel.appleID)
  }
  #expect(events.isEmpty)
}

@Test @MainActor func applePreparationRequiresExplicitMissingPackAndRechecksOnlyTranslation()
  async throws
{
  let apple = AppleServices()
  var prepared: [AppleServices.Request] = []
  apple.inspectPack = { $0.fast && $0.from == .english && prepared.isEmpty ? .missing : .ready }
  apple.preparePack = { prepared.append($0) }
  apple.inspectFoundation = { .preparing }
  apple.refreshFoundation()
  await apple.refreshTranslation()
  #expect(prepared.isEmpty)
  let request = try #require(apple.missing)
  #expect(request.route == .englishToThai && request.fast)
  await apple.prepare(request)
  await apple.prepare(request)
  #expect(prepared == [request] && apple.missing == nil)
  #expect(apple.foundation == .preparing)
  apple.inspectPack = { _ in .missing }
  apple.preparePack = { _ in throw CancellationError() }
  await apple.refreshTranslation()
  await apple.prepare(try #require(apple.missing))
  #expect(!apple.preparationFailed && apple.preparing == nil)
  apple.preparePack = { _ in throw CocoaError(.fileReadUnknown) }
  await apple.prepare(try #require(apple.missing))
  #expect(apple.preparationFailed && apple.preparing == nil)
}

@Test @MainActor func editingTaskModelKeepsDifferentLegacyRoutesAfterReopen() throws {
  let suite = TestSettings.suite("task-models")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let rewriteLegacy =
    LocalModel.packs.contains(.gemmaANE) ? LocalModel.gemmaANE.id : LocalModel.chinda4.id
  defaults.set(LocalModel.chinda4.id, forKey: "aiModel.translation")
  defaults.set(rewriteLegacy, forKey: "aiModel.rewrite")
  Preferences.setModelID(LocalModel.appleID, for: .englishToThai, defaults: defaults)
  Preferences.setModelID(LocalModel.appleID, for: .rewriteEnglish, defaults: defaults)
  #expect(Preferences.taskModel(.translation, defaults: defaults) == LocalModel.chinda4.id)
  #expect(!Preferences.followsTask(.englishToThai, defaults: defaults))
  #expect(defaults.object(forKey: ModelTask.translation.key) == nil)
  Preferences.setTaskModel(LocalModel.appleID, for: .translation, defaults: defaults)
  Preferences.setTaskModel(LocalModel.chinda4.id, for: .translation, defaults: defaults)
  Preferences.setTaskModel(LocalModel.chinda4.id, for: .rewrite, defaults: defaults)
  let reopened = try #require(UserDefaults(suiteName: suite))
  #expect(
    ModelRoute.allCases.map { Preferences.modelID($0, defaults: reopened) } == [
      LocalModel.chinda4.id, LocalModel.appleID, LocalModel.appleID, LocalModel.chinda4.id,
      LocalModel.appleID,
    ])
  Preferences.setOverride(nil, for: .englishToThai, defaults: reopened)
  #expect(Preferences.modelID(.englishToThai, defaults: reopened) == LocalModel.chinda4.id)
  Preferences.clearModelID(LocalModel.chinda4.id, defaults: reopened)
  #expect(Preferences.taskModel(.translation, defaults: reopened) == LocalModel.appleID)
  #expect(Preferences.modelID(.rewriteThai, defaults: reopened) == LocalModel.appleID)
  #expect(Preferences.modelID(.otherTranslation, defaults: reopened) == LocalModel.appleID)
}

@Test @MainActor func recheckingAppleDiscardsOlderLanguageResults() async {
  let apple = AppleServices()
  var outdated = true
  apple.inspectPack = { [weak apple] _ in
    if outdated {
      outdated = false
      await apple?.refreshTranslation()
      return .missing
    }
    return .ready
  }
  await apple.refreshTranslation()
  #expect(!apple.checking && apple.missing == nil)
  #expect(apple.pair(.thaiToEnglish) == AppleServices.Pair(standard: .ready, fast: .ready))
  for status in [AppleServices.FoundationStatus.ineligible, .disabled, .preparing, .unknown] {
    apple.inspectFoundation = { status }
    apple.refreshFoundation()
    #expect(!apple.foundation.available && !apple.foundation.detail.isEmpty)
    #expect(apple.pair(.englishToThai).available)
  }
}

@Test @MainActor func localModelsSearchRevealsModelsByLocalizedStatus() throws {
  let root = try makeTemporaryDirectory()
  let restore = preserveDefaults(modelPreferenceKeys + ["appLanguage"] + featureKeys)
  defer {
    restore()
    try? FileManager.default.removeItem(at: root)
  }
  turnOn(.ai)
  let partial = root.appending(path: "\(LocalModel.chinda4.id).gguf")
  try Data("GG".utf8).write(to: partial)
  let model = SettingsModel(models: LocalModelStore(directory: root))
  model.setModelMode(.apple)
  let savedID: String
  if LocalModel.packs.contains(.gemmaANE) {
    savedID = LocalModel.gemmaANE.id
    Preferences.setOverride(savedID, for: .rewriteThai)
  } else {
    savedID = LocalModel.chinda4.id
    Preferences.setOverride(savedID, for: .englishToThai)
  }
  for language in [AppLanguage.english, .thai] {
    Preferences.setLanguage(language)
    if !FileManager.default.fileExists(atPath: partial.path) {
      try Data("GG".utf8).write(to: partial)
      model.models.refreshInventory()
    }
    model.query = language == .thai ? "ไฟล์ไม่ครบหรือยังไม่ผ่านการตรวจสอบ" : "Incomplete or unverified"
    model.submitSearch()
    #expect(model.pane == .localModels && model.reveal == .model(LocalModel.chinda4.id))
    if savedID == LocalModel.chinda4.id {
      try FileManager.default.removeItem(at: partial)
      model.models.refreshInventory()
    }
    model.query = language == .thai ? "บันทึกไว้สำหรับโหมดกำหนดเอง" : "Saved for Custom"
    model.submitSearch()
    #expect(model.reveal == .model(savedID))
  }
}

@Test @MainActor func localModelsSearchFindsVisibleSpeechDescriptions() {
  let restore = preserveDefaults(["appLanguage"] + featureKeys)
  defer { restore() }
  turnOn(.voice)
  for language in [AppLanguage.english, .thai] {
    Preferences.setLanguage(language)
    let model = SettingsModel()
    model.query = language == .thai ? "macOS จัดการไฟล์" : "macOS manages the assets"
    model.submitSearch()
    #expect(model.pane == .localModels && model.reveal == .appleModelInfo)
    model.query = language == .thai ? "ถอดเสียงภาษาไทย ·" : "Thai dictation ·"
    model.submitSearch()
    #expect(model.pane == .localModels && model.reveal == .lomasubModel)
  }
}

@Test @MainActor func localModelsIsASearchableSidebarDestination() {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let restore = preserveDefaults(["appLanguage"] + featureKeys)
  defer { restore() }
  turnOn(.ai)
  for (language, title) in [(AppLanguage.english, "Local Models"), (.thai, "โมเดลในเครื่อง")] {
    Preferences.setLanguage(language)
    let model = SettingsModel(models: LocalModelStore(directory: root))
    var events = [DiagnosticEvent]()
    let trace = CommandTrace { events.append($0) }
    CommandTrace.$current.withValue(trace) {
      #expect(
        SettingsPane.allCases.map(\.rawValue) == [
          "general", "voice", "ai", "captureText", "localModels", "shortcuts", "permissions",
          "labs",
        ])
      model.select(.ai)
      model.revealRow(.model(LocalModel.chinda4.id))
      #expect(model.pane.rawValue == "localModels" && model.destination.title == title)
      model.goBack()
      #expect(model.pane == .ai && model.canGoForward)
      model.goForward()
      #expect(model.pane.rawValue == "localModels")
      model.select(.voice)
      model.query = "ChindaMT"
      #expect(model.matchingPanes.map(\.rawValue) == ["localModels"])
      model.submitSearch()
      #expect(model.reveal == .model(LocalModel.chinda4.id) && model.pane.rawValue == "localModels")
      #expect(events.isEmpty)
    }
  }
}
