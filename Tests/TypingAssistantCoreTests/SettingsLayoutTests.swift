import AppKit
import ApplicationServices
import ServiceManagement
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@MainActor func settingsPanesFitWithoutOverlapAtDefaultAndMinimumSizes(legacyScroller: Bool) throws
{
  let shortcuts = ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
  let restore = preserveDefaults(
    ["perAppKeyboards", "automaticModels"] + featureKeys + shortcuts)
  defer { restore() }
  for key in shortcuts { UserDefaults.standard.removeObject(forKey: key) }
  Preferences.setVoice(VoicePreferences())
  turnOn(.voice, .ai, .captureText)
  Preferences.setPerAppKeyboard(.english, for: "com.example.LongAppIdentifierForLayout")
  for language in [AppLanguage.thai, .english] {
    let restoreAppearance = overrideSettingsAppearance(language, mode: .recommended)
    defer { restoreAppearance() }
    let fixture = SettingsFixture()
    defer { fixture.window.close() }
    let window = fixture.window
    let minimum = window.contentMinSize
    #expect(minimum.height >= SettingsStyle.contentMinHeight)
    var dropdownInsets: [CGFloat: CGFloat] = [:]
    var dropdownHeight: CGFloat?
    for pane in SettingsPane.allCases {
      fixture.settings.restore(pane: pane)
      if pane == .ai {
        fixture.settle()
        #expect(try fixture.tree().find("ai.models.mode") != nil)
        #expect(try fixture.tree().find("ai.model.translation.th") == nil)
        #expect(try fixture.tree().find("ai.task.translation") == nil)
        #expect(try fixture.tree().find("models.apple.translation") == nil)
      }
      for size in [fixture.settings.defaultContentSize, minimum] {
        let context = "\(language) \(pane) \(size) legacyScroller=\(legacyScroller)"
        window.setContentSize(size)
        fixture.settle()
        for scroll in fixture.scrollViews {
          scroll.scrollerStyle = legacyScroller ? .legacy : .overlay
        }
        fixture.settle()
        let root = try fixture.tree()
        let sidebar = try #require(root.find("sidebar"))
        let page = try #require(root.find("settings.page.\(pane.rawValue)"))
        #expect(root.frame.size == size, "\(context) window \(root.frame)")
        #expect(root.title == pane.title)
        let expectedWidth =
          size == minimum ? SettingsStyle.sidebarMinWidth : SettingsStyle.sidebarWidth
        #expect(abs(sidebar.frame.width - expectedWidth) <= 1, "\(context) \(sidebar.frame)")
        let search = try #require(root.find("sidebar.search"))
        #expect(!search.name.isEmpty)
        #expect(search.frame.maxX < sidebar.frame.maxX)
        #expect(sidebar.frame.maxX <= page.frame.minX + 1)
        #expect(page.frame.width >= SettingsStyle.contentMinWidth - 1)
        let title = try #require(root.find("settings.title"))
        #expect(title.role == "AXHeading" && title.name == pane.title)
        #expect(root.all.filter { $0.id == "settings.title" }.count == 1)
        #expect(title.frame.maxY <= page.frame.minY + 1)
        #expect(abs(page.frame.minY - root.frame.minY - SettingsStyle.navigationHeight) <= 1)
        for row in page.all where row.id.hasPrefix("row.") && row.role == "AXGroup" {
          let labels = row.all.filter { ["row.title", "row.detail"].contains($0.id) }
          if row.id.hasPrefix("row.comparison.") {
            #expect(row.find("row.detail")?.name.isEmpty == false, "\(context) \(row.id)")
          }
          for child in row.all.dropFirst() where !child.frame.isEmpty {
            #expect(row.frame.insetBy(dx: -1, dy: -1).contains(child.frame), "\(context) \(child)")
            #expect(child.frame.minX >= page.frame.minX && child.frame.maxX <= page.frame.maxX + 1)
            if child.isControl {
              #expect(
                labels.allSatisfy { !$0.frame.intersects(child.frame) }, "\(context) \(child)")
              #expect(!child.name.isEmpty, "\(context) unnamed \(child.id)")
            }
          }
        }
        let version = try #require(root.find("version"))
        #expect(root.all.filter { $0.id == "version" }.count == 1)
        #expect(page.find("version") == nil)
        #expect(version.role == "AXButton")
        #expect(version.name == "Pim \(AppVersion.display)")
        #expect(version.help == S.copyVersion.s)
        #expect(abs(version.frame.minX - root.frame.minX - 16) <= 1, "\(context) \(version.frame)")
        #expect(
          abs(root.frame.maxY - version.frame.maxY - 16) <= 1, "\(context) \(version.frame)")
        #expect(version.frame.maxX <= sidebar.frame.maxX, "\(context) \(version.frame)")
        #expect(version.frame.minY >= sidebar.frame.maxY - 1, "\(context) \(version.frame)")
        if pane == .localModels {
          #expect(page.find("models.apple.translation") != nil)
          #expect(page.find("models.apple.foundation") != nil)
          #expect(page.find("models.apple.speech") != nil)
          #expect(page.find("models.refresh") != nil)
          if let directory = renderDirectory, !legacyScroller {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
              fixture.window.appearance = NSAppearance(named: appearance)
              fixture.settle()
              let label = size == minimum ? "min" : "default"
              let scheme = appearance == .aqua ? "light" : "dark"
              try fixture.render(
                to: directory.appendingPathComponent(
                  "\(language)-local-models-\(label)-\(scheme).png"))
            }
            fixture.window.appearance = nil
          }
          #expect(page.find("ai.models.mode") == nil)
          continue
        }
        let groups = fixture.settings.model.groups(for: pane)
        let headings = page.all.filter { $0.id.hasPrefix("settings.section.") }
        #expect(headings.map(\.name) == groups.map(\.title))
        if pane == .permissions {
          let setup = try #require(page.find("permissions.setup"))
          #expect(setup.role == "AXButton" && setup.name == S.openPermissionSetup.s)
          #expect(page.frame.contains(setup.frame))
        } else {
          #expect(page.find("permissions.setup") == nil)
        }
        for item in groups.flatMap(\.items) {
          if item.id == .modelMode || item.id == .manageModels { continue }
          let row = try #require(page.find(item.id.rowID), "\(context) \(item.title)")
          let label = try #require(row.find("row.title"))
          #expect(
            abs(label.frame.minX - row.frame.minX - SettingsStyle.dividerInset) <= 1,
            "\(context) \(item.id) \(row.frame) \(label.frame)")
          if let detail = row.find("row.detail") {
            #expect(detail.frame.minY >= label.frame.maxY + SettingsStyle.detailGap - 1)
            #expect(abs(detail.frame.minX - label.frame.minX) <= 1)
          }
        }
        if pane == .shortcuts {
          #expect(headings.first?.name == S.voicePane.s)
          #expect(headings[1].name == S.layoutGroup.s)
          #expect(headings[2].name == S.aiShortcutsGroup.s)
          #expect(groups[1].items.map(\.id) == [.shortcut(.layout), .shortcut(.undo)])
          #expect(
            groups[2].items.map(\.id) == [
              .shortcut(.screenshot), .shortcut(.captureText), .shortcut(.translation),
              .shortcut(.rewrite), .shortcut(.quickActions),
            ])
          #expect(page.find("undo")?.value == "⌃⌥⌘6")
          #expect(page.find("screenshot")?.value == "⌃⌥⌘5")
          #expect(page.find("captureText")?.value == "⌃⌥⌘7")
          #expect(page.find("translation")?.value == "⌃⌥⌘8")
          #expect(page.find("rewrite")?.value == "⌃⌥⌘9")
          #expect(page.find("quickActions")?.value == "⌃⌥⌘0")
          fixture.settings.model.revealRow(.shortcut(.captureText))
          fixture.settle()
          fixture.settings.model.clearReveal()
          fixture.settle()
          let revealed = try fixture.tree()
          for command in ["screenshot", "captureText"] {
            let button = try #require(revealed.find(command))
            #expect(page.frame.contains(button.frame), "\(context) \(command) is clipped")
          }
        }
        func checkFormDropdowns(_ ids: [String], menuIDs: Set<String> = []) throws {
          var pageInset: CGFloat?
          for id in ids {
            let picker = try #require(page.find(id), "\(context) missing \(id)")
            let expectedRole = menuIDs.contains(id) ? "AXMenuButton" : "AXPopUpButton"
            #expect(picker.role == expectedRole, "\(context) \(id) role \(picker.role)")
            #expect(!picker.name.isEmpty, "\(context) unnamed \(id)")
            let frame = picker.frame
            if #available(macOS 26, *) {
              #expect(
                abs(frame.width - SettingsStyle.pickerWidth) <= 1, "\(context) \(id) \(frame)")
            }
            if let height = dropdownHeight {
              #expect(abs(frame.height - height) <= 1, "\(context) \(id) \(frame)")
            } else {
              dropdownHeight = frame.height
            }
            let inset = page.frame.maxX - frame.maxX
            if let expected = legacyScroller ? pageInset : dropdownInsets[size.width] {
              #expect(abs(inset - expected) <= 1, "\(context) \(id) inset \(inset) vs \(expected)")
            } else {
              pageInset = inset
              dropdownInsets[size.width] = inset
            }
          }
        }
        if pane == .general {
          #expect(page.find("autoFix") == nil && page.find("suggestFix") == nil)
          #expect(page.find("spelling.enabled") == nil)
          try checkFormDropdowns(["typingMode", "spelling", "language"], menuIDs: ["spelling"])
        }
        if pane == .voice {
          try checkFormDropdowns(["voice.engine", "voice.language", "voice.microphone"])
        }
        if pane == .ai {
          #expect(page.all.filter { $0.id.hasPrefix("settings.subsection.") }.count == 3)
          let mode = try #require(page.find("ai.models.mode"))
          #expect(mode.role == "AXPopUpButton" && mode.value == ModelMode.recommended.title)
          #expect(page.frame.contains(mode.frame) && !mode.name.isEmpty)
          #expect(try #require(headings.first).frame.maxX < mode.frame.minX)
          let translate = try #require(page.find("models.summary.translation"))
          #expect(mode.frame.maxY < translate.frame.minY)
          let rewrite = try #require(page.find("models.summary.rewrite"))
          let manage = try #require(page.find("ai.models.manage"))
          #expect(page.frame.contains(translate.frame) && page.frame.contains(rewrite.frame))
          #expect(
            translate.frame.maxY < rewrite.frame.minY && rewrite.frame.maxY < manage.frame.minY)
          #expect(page.frame.contains(manage.frame), "\(context) \(page.frame) \(manage.frame)")
          try checkFormDropdowns([
            "ai.models.mode",
            "ai.resultPosition",
            "ai.resultMode.rewrite",
            "ai.comparison.translation", "ai.comparison.rewrite",
            "ai.rewriteTone", "ai.translationTarget",
          ])
        }
        for header in page.all where header.id.hasPrefix("settings.section.") {
          #expect(header.role == "AXHeading")
          if size == fixture.settings.defaultContentSize {
            #expect(header.frame.height <= 23, "\(context) \(header.name) wraps")
          }
        }
        if let directory = renderDirectory, !legacyScroller {
          for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            fixture.settle()
            let name =
              "\(language)-\(pane.rawValue)-\(size == minimum ? "min" : "default")"
              + "-\(appearance == .aqua ? "light" : "dark")"
            try fixture.render(to: directory.appendingPathComponent(name + ".png"))
          }
        }
      }
    }
    if language == .thai, let directory = renderDirectory {
      let sizes = [("default", fixture.settings.defaultContentSize), ("min", minimum)]
      let lines = sizes.map { name, size in
        let frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        return "\(name)=\(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))"
      }
      try (lines.joined(separator: "\n") + "\n").write(
        to: directory.appendingPathComponent("sizes.txt"), atomically: true, encoding: .utf8)
    }
  }
}

@MainActor func settingsSearchRevealsRowsAndHistoryRestoresPanes() throws {
  let restore = preserveDefaults(["appLanguage"] + modelPreferenceKeys + featureKeys)
  defer { restore() }
  turnOn(.ai)
  Preferences.setLanguage(.english)
  let fixture = SettingsFixture()
  defer { fixture.window.close() }
  #expect(try fixture.tree().title == "General")
  #expect(fixture.window.firstResponder is NSTableView)
  try fixture.select(.shortcuts)
  #expect(try fixture.tree().title == "Shortcuts")
  try fixture.press("navigation.back")
  #expect(try fixture.tree().title == "General")
  try fixture.press("navigation.forward")
  #expect(try fixture.tree().title == "Shortcuts")

  try fixture.search("  caps  ", submit: false)
  var root = try fixture.tree()
  #expect(root.title == "Shortcuts")
  #expect(root.find("sidebar.row.general") != nil)
  #expect(root.find("sidebar.row.shortcuts") == nil)
  try fixture.search("   ", submit: true)
  #expect(try fixture.tree().find("sidebar.row.shortcuts") != nil)
  try fixture.search("  caps  ", submit: true)
  root = try fixture.tree()
  #expect(root.title == "General")
  #expect(root.find("sidebar.row.shortcuts") == nil)
  let caps = try #require(root.find("capsNoDelay"))
  let page = try #require(root.find("settings.page.general"))
  #expect(page.frame.contains(caps.frame))

  try fixture.search("Apple services")
  #expect(try fixture.tree().title == SettingsPane.localModels.title)
  try fixture.press("navigation.back")
  #expect(try fixture.tree().title == SettingsPane.general.title)

  fixture.settings.model.setModelMode(.custom)
  for route in ModelTask.allCases.flatMap(\.routes) {
    try fixture.search(route.title)
    let page = try #require(try fixture.tree().find("settings.page.ai"))
    let picker = try #require(page.find("ai.model.\(route.rawValue)"))
    #expect(page.frame.contains(picker.frame))
    #expect(!picker.name.isEmpty)
  }
  #expect(try fixture.tree().find("ai.model.\(ModelRoute.otherTranslation.rawValue)") == nil)

  try fixture.search("ChindaMT", submit: true)
  root = try fixture.tree()
  #expect(root.title == "Local Models")
  #expect(root.find("sidebar.row.localModels") != nil)
  let library = try #require(root.find("settings.page.localModels"))
  let model = try #require(library.find("row.model.\(LocalModel.chinda4.id)"))
  #expect(library.frame.contains(model.frame))
  #expect(library.find("row.recommendedModels") == nil)
  #expect(library.find("ai.models.packs") == nil)
  for retired in [
    "Qwen3-0.6B", "Qwen3-1.7B", "Qwen3.5-4B", "ChindaMT-2B", "Gemma-SEA-LION-v5-E2B",
  ] {
    #expect(library.find("row.model.\(retired)") == nil)
  }

  try fixture.search("AI Mode")
  try fixture.search("", submit: false)
  #expect(try fixture.tree().title == SettingsPane.ai.title)
  fixture.settings.focusSidebar()
  fixture.key(125, characters: "\u{f701}", modifiers: [.function, .numericPad])
  #expect(try fixture.tree().title == SettingsPane.captureText.title)
  fixture.key(126, characters: "\u{f700}", modifiers: [.function, .numericPad])
  #expect(try fixture.tree().title == SettingsPane.ai.title)

  let rebuilt = SettingsFixture()
  defer { rebuilt.window.close() }
  rebuilt.settings.restore(pane: .shortcuts)
  rebuilt.settle()
  let restored = try rebuilt.tree()
  #expect(restored.title == "Shortcuts")
  #expect(restored.find("navigation.back")?.enabled == false)
  #expect(restored.find("navigation.forward")?.enabled == false)
  #expect(restored.find("sidebar.row.general") != nil)
}

@MainActor private func loginApprovalIsVisibleUntilSettingsRegainsFocus() throws {
  for language in [AppLanguage.thai, .english] {
    let restore = overrideSettingsAppearance(language, mode: .apple)
    defer { restore() }
    let fixture = SettingsFixture()
    defer { fixture.window.close() }
    let model = fixture.settings.model
    model.readLoginStatus = { .requiresApproval }
    model.refreshLogin()
    for size in [fixture.settings.defaultContentSize, fixture.window.contentMinSize] {
      fixture.window.setContentSize(size)
      try fixture.search(S.loginItem.s)
      let page = try #require(try fixture.tree().find("settings.page.general"))
      let row = try #require(page.find("row.login"))
      #expect(row.find("login")?.value == "0")
      #expect(row.find("row.detail")?.name == S.loginApproval.s)
      #expect(page.frame.contains(row.frame))
      if let directory = renderDirectory {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
          fixture.window.appearance = NSAppearance(named: appearance)
          fixture.settle()
          let label = size == fixture.window.contentMinSize ? "min" : "default"
          let scheme = appearance == .aqua ? "light" : "dark"
          let name = "\(language)-login-\(label)-\(scheme).png"
          try fixture.render(to: directory.appendingPathComponent(name))
        }
      }
    }
    model.readLoginStatus = { .enabled }
    fixture.settings.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
    fixture.settle()
    let row = try #require(try fixture.tree().find("row.login"))
    #expect(row.find("login")?.value == "1" && row.find("row.detail") == nil)
  }
}

@MainActor func permissionRowSeparatesAccessFromInputRecovery() throws {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    let fixture = SettingsFixture()
    defer { fixture.window.close() }
    let model = fixture.settings.model
    var enables = 0
    var opened = 0
    var setups = 0
    var trusted = false
    var running = false
    var paused = false
    model.readAccess = { trusted ? .allApps : .missing }
    model.inputStatus = { (running, paused) }
    model.requestAccess = {}
    model.openSystemSettings = { opened += 1 }
    model.onShowPermissionSetup = { setups += 1 }
    model.onEnable = {
      enables += 1
      paused = false
      running = true
      return S.ready.s
    }
    fixture.window.setContentSize(fixture.window.contentMinSize)
    model.recheck()
    model.revealPermissionIfNeeded()
    fixture.settle(0.25)
    #expect(model.pane == .permissions && model.reveal == .permission)
    model.clearReveal()

    func checkRow(_ name: String, granted: Bool) throws {
      fixture.settle()
      let root = try fixture.tree()
      let page = try #require(root.find("settings.page.permissions"))
      let row = try #require(page.find("row.permission"))
      let title = try #require(row.find("row.title"))
      let detail = try #require(row.find("row.detail"))
      let status = try #require(row.find("permission.status"))
      let open = try #require(row.find("permission.row.open"))
      #expect(root.all.filter { $0.id == "row.permission" }.count == 1)
      #expect(!root.all.contains { $0.id.hasPrefix("permission.header") })
      #expect(title.name == S.permissionGroup.s && detail.name == S.permissionDetail.s)
      #expect(status.name == (granted ? S.permissionGranted.s : S.permissionMissing.s))
      #expect(!title.frame.intersects(status.frame) && !status.frame.intersects(open.frame))
      #expect(!detail.frame.intersects(open.frame) && !detail.frame.intersects(status.frame))
      #expect(row.frame.insetBy(dx: -1, dy: -1).contains(open.frame))
      #expect(
        page.frame.insetBy(dx: -1, dy: -1).contains(row.frame), "\(name) \(row.frame) \(page.frame)"
      )
      if let directory = renderDirectory {
        try fixture.render(
          to: directory.appendingPathComponent("\(language)-permission-\(name).png"))
      }
    }

    try checkRow("missing", granted: false)
    try fixture.press("permissions.setup")
    #expect(setups == 1 && opened == 0 && enables == 0)
    #expect(try fixture.tree().find("permission.row.recheck") == nil)
    try fixture.press("permission.row.open")
    #expect(opened == 1 && enables == 0)
    try fixture.press("permission.row.recheck")
    #expect(enables == 0 && model.access == .missing)
    trusted = true
    paused = true
    running = true
    model.recheck()
    try checkRow("paused", granted: true)
    #expect(try fixture.tree().find("permission.row.recheck") == nil)
    try fixture.press("permission.row.open")
    model.recheck()
    #expect(opened == 2 && enables == 0 && paused)
    try fixture.press("permission.resume")
    #expect(enables == 1 && !paused && model.access == .granted)
    try checkRow("granted", granted: true)
    running = false
    model.recheck()
    try checkRow("stopped", granted: true)
    try fixture.press("permission.retry")
    #expect(enables == 2 && running && model.access == .granted)
    for search in ["Accessibility", "การช่วยการเข้าถึง", "สิทธิ์"] {
      try fixture.search(search)
      #expect(model.pane == .permissions && model.reveal == .permission)
    }
    try fixture.press("sidebar.clear")
    try fixture.select(.general)
    #expect(try fixture.tree().find("permissions.setup") == nil)
    #expect(try fixture.tree().find("row.permission") == nil)
  }
}

@MainActor private func screenPermissionRowRecoversAfterDenial() throws {
  let restore = preserveDefaults(["appLanguage", "requestedScreenAccess"] + featureKeys)
  defer { restore() }
  turnOn(.ai, .captureText)
  for language in [AppLanguage.thai, .english] {
    UserDefaults.standard.removeObject(forKey: "requestedScreenAccess")
    Preferences.setLanguage(language)
    let settings = SettingsWindow()
    let model = settings.model
    var granted = false
    var requests = 0
    var opens = 0
    model.readAccess = { .allApps }
    model.readScreenAccess = { granted }
    model.requestScreenAccess = { requests += 1 }
    model.openScreenSettings = { opens += 1 }
    let fixture = SettingsFixture(settings: settings)
    defer { fixture.window.close() }
    fixture.window.setContentSize(fixture.window.contentMinSize)
    for term in [S.screenPermission.th, S.screenPermission.en] {
      try fixture.search(term)
      #expect(model.pane == .permissions && model.reveal == .screenPermission)
    }
    try fixture.press("sidebar.clear")
    try fixture.select(.shortcuts)
    model.revealRow(.screenPermission)
    #expect(model.pane == .permissions && model.reveal == .screenPermission)
    model.clearReveal()
    func checkRow(_ name: String) throws {
      model.revealRow(.screenPermission)
      fixture.settle(0.25)
      model.clearReveal()
      fixture.settle()
      let page = try #require(try fixture.tree().find("settings.page.permissions"))
      let row = try #require(page.find("row.screenPermission"))
      #expect(page.frame.contains(row.frame))
      #expect(row.find("row.title")?.name == S.screenPermission.s)
      #expect(row.find("row.detail")?.name == S.screenPermissionDetail.s)
      let status = try #require(row.find("screenPermission.status"))
      let open = try #require(row.find("screenPermission.row.open"))
      #expect(status.name == (granted ? S.permissionGranted.s : S.permissionMissing.s))
      #expect(!status.frame.intersects(open.frame))
      if let directory = renderDirectory {
        try fixture.render(
          to: directory.appendingPathComponent("\(language)-screen-permission-\(name).png"))
      }
    }
    try checkRow("missing")
    #expect(requests == 0 && opens == 0)
    try fixture.press("screenPermission.row.open")
    #expect(requests == 1 && opens == 0 && model.screenAccess == .needsSettings)
    try checkRow("denied")
    try fixture.press("screenPermission.row.open")
    #expect(requests == 1 && opens == 1)
    granted = true
    try fixture.press("screenPermission.row.recheck")
    #expect(model.screenAccess == .granted)
    try checkRow("granted")
    #expect(try fixture.tree().find("screenPermission.row.recheck") == nil)
    try fixture.press("screenPermission.row.open")
    #expect(requests == 1 && opens == 2)
  }
}

@MainActor func settingsKeyboardRulesInThai() throws {
  try verifyKeyboardRules(.thai)
}

@MainActor func settingsKeyboardRulesInEnglish() throws {
  try verifyKeyboardRules(.english)
}

@MainActor private func verifyKeyboardRules(_ language: AppLanguage) throws {
  let keys = [
    "appLanguage", "perAppKeyboards", "appOverrides", "appModes", "lastUsedKeyboards", "appAI",
  ]
  let restore = preserveDefaults(keys + featureKeys)
  defer { restore() }
  turnOn(.ai)
  Preferences.setLanguage(language)
  for key in keys.dropFirst() { UserDefaults.standard.removeObject(forKey: key) }
  let fixture = SettingsFixture()
  defer { fixture.window.close() }
  let terminal =
    ProcessInfo.processInfo.environment["TA_SETTINGS_TEST_APP"].map {
      URL(fileURLWithPath: $0)
    } ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
  let bundle = try #require(Bundle(url: terminal)?.bundleIdentifier)
  let picker = "perAppKeyboard.\(bundle)"
  let assistant = "perAppAssistant.\(bundle)"
  fixture.settings.model.chooseApp = { complete in complete(terminal) }
  #expect(try fixture.tree().find("perAppKeyboard.add") == nil)
  try fixture.press("perApp.manage")
  let empty = try fixture.waitForControl("perAppKeyboard.empty")
  #expect(fixture.window.attachedSheet != nil)
  #expect(empty.name == S.perAppKeyboardEmpty.s)
  try fixture.press("perAppKeyboard.add")
  _ = try fixture.waitForControl(picker)
  #expect(Preferences.perAppKeyboards().isEmpty)
  #expect(try fixture.tree().find(picker)?.value == S.keyboardDefault.s)
  #expect(try fixture.tree().find("perAppKeyboard.empty") == nil)
  let mode = "perAppMode.\(bundle)"
  #expect(try fixture.tree().find(mode)?.value == S.keyboardDefault.s)
  try fixture.chooseMenu("Thai", in: picker)
  try fixture.press("perAppKeyboard.add")
  #expect(Preferences.perAppKeyboards() == [bundle: .thai])
  let root = try fixture.tree()
  #expect(root.find(picker)?.value == "Thai")
  let app = try #require(root.find("row.app.\(bundle)"))
  let title = try #require(app.find("row.title"))
  #expect(!title.name.hasSuffix(".app"))
  let switchControl = try #require(app.find(assistant))
  let modeControl = try #require(app.find(mode))
  let languageControl = try #require(app.find(picker))
  let aiControl = try #require(app.find("perAppAI.\(bundle)"))
  #expect(languageControl.frame.maxX <= aiControl.frame.minX)
  #expect(switchControl.name == "\(S.perAppAssistant.s) · \(title.name)")
  #expect(switchControl.frame.maxX <= modeControl.frame.minX)
  #expect(modeControl.frame.maxX <= languageControl.frame.minX)
  try fixture.chooseMenu("Auto", in: mode)
  #expect(Preferences.appModes()[bundle] == .auto)
  if let directory = renderDirectory {
    try fixture.render(to: directory.appendingPathComponent("\(language)-apps.png"))
  }
  try fixture.press(assistant)
  #expect(!Preferences.assistantEnabled(in: bundle))
  #expect(try fixture.tree().find(mode)?.enabled == false)
  #expect(Preferences.perAppKeyboards()[bundle] == .thai)
  try fixture.chooseMenu(AppKeyboard.lastUsed.title, in: picker)
  #expect(fixture.settings.model.keyboard(for: bundle) == .lastUsed)
  try fixture.chooseMenu(S.keyboardDefault.s, in: picker)
  #expect(Preferences.perAppKeyboards().isEmpty)
  #expect(!Preferences.assistantEnabled(in: bundle))
  try fixture.fill("perApp.search", with: "not-an-app-zz")
  #expect(try fixture.tree().find(picker) == nil)
  #expect(
    try fixture.tree().find("perAppKeyboard.empty")?.name
      == (language == .thai ? "ไม่พบแอปที่ตรงกับคำค้น" : "No matching apps."))
  try fixture.fill("perApp.search", with: bundle)
  #expect(try fixture.tree().find(picker) != nil)
  try fixture.press("perApp.done")
  fixture.settle(0.3)
  for query in [bundle, S.perAppAssistant.s, "ABC"] {
    try fixture.search(query)
    fixture.settle(0.25)
    #expect(fixture.settings.model.reveal == .apps)
    let tree = try fixture.tree()
    let field = try #require(tree.find("perApp.manage"))
    let page = try #require(tree.find("settings.page.general"))
    #expect(page.frame.contains(field.frame), "\(language) \(query)")
    #expect(tree.find(picker) == nil)
  }
  try fixture.press("perApp.manage")
  fixture.settle(0.3)
  try fixture.press("perAppKeyboardRemove.\(bundle)")
  #expect(Preferences.perAppKeyboards().isEmpty)
  #expect(Preferences.appOverrides().isEmpty)
  #expect(Preferences.appModes().isEmpty)
  #expect(try fixture.tree().find(picker) == nil)

  // Adding an app outside the current search must reveal its row even in a long list.
  for index in 0..<20 {
    fixture.settings.model.setAssistant(true, for: "aaa.fixture.\(index)")
  }
  fixture.settle()
  try fixture.fill("perApp.search", with: "fixture.12")
  try fixture.press("perAppKeyboard.add")
  let added = try fixture.waitForControl(picker)
  let footer = try fixture.waitForControl("perApp.done")
  #expect(added.frame.maxY <= footer.frame.minY)
  #expect(try fixture.tree().find("perApp.search")?.value == "")
  try fixture.press("perAppKeyboardRemove.\(bundle)")
  try fixture.press("perApp.done")
  fixture.settle(0.3)
  for query in [bundle, "Backspace", "zzzzqq"] {
    try fixture.search(query)
    #expect(try fixture.tree().find("sidebar.empty")?.name == S.searchNoResults.s)
  }
  for query in ["terminal", "keyboard", "Apple Intelligence", ""] {
    try fixture.search(query)
    let expectedPane: SettingsPane = query == "Apple Intelligence" ? .ai : .general
    #expect(try fixture.tree().find(expectedPane.sidebarID) != nil)
    #expect(try fixture.tree().find("sidebar.empty") == nil)
  }
}

@MainActor private func renderModelSettings(apple: AppleServices) throws {
  guard let directory = renderDirectory else { return }
  let restore = preserveDefaults(modelPreferenceKeys + ["appLanguage", "aiEnabled"])
  Preferences.setAIEnabled(true)
  defer { restore() }
  let env = ProcessInfo.processInfo.environment
  let store: LocalModelStore
  if let folder = env["TA_LOCAL_MODEL_DIRECTORY"], let helper = env["TA_LOCAL_MODEL_HELPER"] {
    store = LocalModelStore(
      directory: URL(fileURLWithPath: folder), helperURL: URL(fileURLWithPath: helper))
  } else {
    store = LocalModelStore()
  }
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    let fixture = SettingsFixture(settings: SettingsWindow(models: store, apple: apple))
    defer { fixture.window.close() }
    let model = fixture.settings.model
    try fixture.select(.ai)
    model.setModelMode(.recommended)
    fixture.settle()
    let window = fixture.window
    for (size, label) in [
      (fixture.settings.defaultContentSize, "default"), (window.contentMinSize, "min"),
    ] {
      window.setContentSize(size)
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        window.appearance = NSAppearance(named: appearance)
        fixture.settle()
        let file = "\(language)-automatic-\(label)-\(appearance == .aqua ? "light" : "dark").png"
        try fixture.render(to: directory.appendingPathComponent(file))
        let page = try #require(try fixture.tree().find("settings.page.ai"))
        for id in ["ai.models.mode", "ai.models.manage"] {
          let control = try #require(page.find(id))
          #expect(page.frame.contains(control.frame))
        }
      }
    }
    // Render the download state without touching the installed library or the network.
    let empty = LocalModelStore(
      directory: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString),
      helperURL: URL(fileURLWithPath: "/usr/bin/true"))
    let missing = SettingsFixture(settings: SettingsWindow(models: empty, apple: apple))
    try missing.select(.ai)
    for (size, label) in [
      (missing.settings.defaultContentSize, "default"), (missing.window.contentMinSize, "min"),
    ] {
      missing.window.setContentSize(size)
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        missing.window.appearance = NSAppearance(named: appearance)
        missing.settle()
        let page = try #require(try missing.tree().find("settings.page.ai"))
        let button = try #require(page.find("models.download.\(LocalModel.chinda4.id)"))
        #expect(page.frame.contains(button.frame))
        let file = "\(language)-missing-\(label)-\(appearance == .aqua ? "light" : "dark").png"
        try missing.render(to: directory.appendingPathComponent(file))
      }
    }
    missing.window.close()
    window.makeKeyAndOrderFront(nil)
    fixture.settle()
    try fixture.chooseMenu(ModelMode.apple.title, in: "ai.models.mode")
    #expect(model.modelMode == .apple)
    try fixture.render(to: directory.appendingPathComponent("\(language)-apple.png"))
    try fixture.press("ai.models.manage")
    #expect(model.destination == .root(.localModels))
    try fixture.render(to: directory.appendingPathComponent("\(language)-management.png"))
    try fixture.press("navigation.back")
    try fixture.chooseMenu(ModelMode.custom.title, in: "ai.models.mode")
    #expect(model.modelMode == .custom)
    try fixture.render(to: directory.appendingPathComponent("\(language)-custom.png"))
    try fixture.press("ai.models.languages")
    #expect(model.destination == .languages)
    try fixture.press("ai.models.done")
    for (size, label) in [
      (fixture.settings.defaultContentSize, "default"), (window.contentMinSize, "min"),
    ] {
      window.setContentSize(size)
      for (id, section) in [
        (SettingsItem.ID.aiModel(.rewriteThai), "active"),
        (.model(LocalModel.chinda4.id), "translator"),
        (.model(LocalModel.gemmaANE.id), "ane"),
      ] {
        if section == "ane" && LocalModel.packs.isEmpty { continue }
        model.revealRow(id)
        fixture.settle(0.3)
        model.clearReveal()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
          window.appearance = NSAppearance(named: appearance)
          fixture.settle()
          let file = "\(language)-\(section)-\(label)-\(appearance == .aqua ? "light" : "dark").png"
          try fixture.render(to: directory.appendingPathComponent(file))
        }
      }
    }
  }
}

// Keep the fixture windows in one Swift Testing invocation on the AppKit main run loop.
@Test @MainActor func settingsNativeWindowPreservesLayoutAndInteraction() async throws {
  // Await the read-only probe before entering AppKit’s nested run loop. A menu or
  // sheet can stop that loop before Swift Testing resumes an asynchronous task.
  let apple = AppleServices()
  if renderDirectory != nil { await apple.refreshTranslation() }
  try exerciseNativeWindow(apple: apple)
}

@MainActor private func exerciseNativeWindow(apple: AppleServices) throws {
  // A sheet can end the innermost AppKit loop. Do not let it end the test runner's loop.
  var outcome: Result<Void, Error>?
  CFRunLoopPerformBlock(CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue) {
    MainActor.assumeIsolated { outcome = Result { try exerciseSettings(apple: apple) } }
  }
  CFRunLoopRunInMode(.defaultMode, 0.2, false)
  try #require(outcome).get()
}

@MainActor private func exerciseSettings(apple: AppleServices) throws {
  try permissionSetupWindowReflectsLiveGrants()
  try permissionDragGuideFollowsSystemSettings()
  try voiceKeysCanBeRecordedWithoutChangingOrdinaryShortcuts()
  try voiceChoicesStayIndependentOfWriting()
  try renderModelSettings(apple: apple)
  try settingsPanesFitWithoutOverlapAtDefaultAndMinimumSizes(legacyScroller: false)
  try settingsPanesFitWithoutOverlapAtDefaultAndMinimumSizes(legacyScroller: true)
  try generalSwitchesReportModeAndAssistanceChangesSeparately()
  try settingsLanguagePickerSetsLanguageAndNotifiesOwner()
  try shortcutsRecordRejectCancelAndResetThroughTheirVisibleButtons()
  try modelPagesSupportNavigationAndTaskPickers()
  try settingsSearchRevealsRowsAndHistoryRestoresPanes()
  try loginApprovalIsVisibleUntilSettingsRegainsFocus()
  try permissionRowSeparatesAccessFromInputRecovery()
  try screenPermissionRowRecoversAfterDenial()
  try settingsManageAppsInASearchableSheet()
  try statisticsShowCommandAndApplicationTotalsBeforeConfirmingReset()
  try hiddenSmartFixAndExceptionsWithoutAIMode()
  try statusMenuAndSettingsToggleTheSameSelectionButton()
  try aiDefaultsAreEditableInSettingsWithoutOverridingPerCommandComparison()
  try glossarySheetAcceptsAndRemovesTerms()
}

@MainActor private func glossarySheetAcceptsAndRemovesTerms() throws {
  let restore = preserveDefaults(["appLanguage", "personalGlossary"] + featureKeys)
  defer { restore() }
  turnOn(.ai)
  for language in [AppLanguage.thai, .english] {
    let entry = GlossaryEntry("Orchid Team", "ทีมกล้วยไม้")
    try #require(!PersonalGlossary.shared.overlaps(entry))
    defer { PersonalGlossary.shared.remove(entry) }
    Preferences.setLanguage(language)
    let fixture = SettingsFixture()
    defer { fixture.window.close() }
    try fixture.select(.ai)
    fixture.settings.model.revealRow(.glossary)
    fixture.settle(0.35)
    try fixture.press("glossary.open")
    fixture.settle(0.3)
    try fixture.fill("glossary.term", with: entry.term)
    try fixture.fill("glossary.translation", with: entry.translation)
    try fixture.press("glossary.add")
    #expect(PersonalGlossary.shared.entries.contains(entry))
    if let directory = renderDirectory {
      try fixture.render(to: directory.appendingPathComponent("\(language)-glossary.png"))
    }
    try fixture.press("glossary.remove.\(entry.term)")
    #expect(!PersonalGlossary.shared.entries.contains(entry))
    try fixture.press("glossary.done")
    fixture.settle(0.3)
    #expect(fixture.window.attachedSheet == nil)
  }
}

@MainActor private func settingsManageAppsInASearchableSheet() throws {
  try settingsKeyboardRulesInThai()
  try settingsKeyboardRulesInEnglish()
}

@MainActor private func statisticsShowCommandAndApplicationTotalsBeforeConfirmingReset() throws {
  let restore = preserveDefaults([UsageCount.countsKey, UsageCount.sinceKey, "appLanguage"])
  defer { restore() }
  for language in [AppLanguage.english, .thai] {
    Preferences.setLanguage(language)
    UsageCount.reset()
    for status in [CommandStatus.replaced, .unverified] {
      UsageCount.record(action: .layout, method: .keyboard, bundle: "test.chat", status: status)
    }
    UsageCount.record(
      action: .translation, method: .clipboardFree, bundle: Preferences.ownBundle,
      status: .resultReady)
    UsageCount.record(
      action: .quickActions, method: .keyboard, bundle: "test.other", status: .noInsertionPoint)
    var counts = UserDefaults.standard.dictionary(forKey: UsageCount.countsKey) ?? [:]
    counts["createPrompt|keyboard|test.old|replaced"] = 3
    UserDefaults.standard.set(counts, forKey: UsageCount.countsKey)
    let fixture = SettingsFixture()
    defer { fixture.window.close() }
    try fixture.search("Usage Statistics")
    try fixture.press("usage.open")
    fixture.settle(0.3)
    let sheet = try fixture.tree()
    let export = try #require(sheet.find("usage.export"))
    #expect(export.enabled)
    #expect(export.frame.maxX <= (sheet.find("usage.done")?.frame.minX ?? 0))
    #expect(try #require(sheet.find("usage.log")).frame.maxY <= export.frame.minY)
    #expect(sheet.find("usage.layout")?.value == "2")
    #expect(sheet.find("usage.failed")?.value == "2")
    #expect(sheet.find("usage.quickActions")?.value == "1")
    #expect(sheet.find("usage.other")?.value == "3")
    let names = sheet.all.map(\.name)
    #expect(names.contains(ShortcutAction.translation.title))
    #expect(names.contains(ShortcutAction.rewrite.title))
    #expect(names.filter { $0 == ShortcutAction.quickActions.title }.count == 2)
    #expect(sheet.find("usage.app.test.chat")?.value == "2")
    if let directory = renderDirectory {
      try fixture.render(to: directory.appendingPathComponent("\(language)-usage.png"))
    }
    try fixture.press("usage.reset")
    let dialog = try fixture.tree()
    let warning = try #require(dialog.find("usage.resetWarning"))
    let cancel = try #require(dialog.find("usage.cancelReset"))
    let clear = try #require(dialog.find("usage.confirmReset"))
    #expect(warning.frame.maxX <= cancel.frame.minX && cancel.frame.maxX <= clear.frame.minX)
    if let directory = renderDirectory {
      try fixture.render(to: directory.appendingPathComponent("\(language)-usage-confirm.png"))
    }
    try fixture.press("usage.cancelReset")
    #expect(try fixture.tree().find("usage.layout")?.value == "2")
    try fixture.press("usage.reset")
    #expect(UsageCount.summary().commands[.layout] == 2)
    try fixture.press("usage.confirmReset")
    #expect(UsageCount.summary().commands.isEmpty)
    #expect(try fixture.tree().find("usage.reset")?.enabled == false)
    try fixture.press("usage.done")
    fixture.settle(0.3)
  }
}

@MainActor private func hiddenSmartFixAndExceptionsWithoutAIMode() throws {
  let keys = ["smartFix", "layoutExceptions", "appLanguage", "aiEnabled"]
  let restore = preserveDefaults(keys)
  defer { restore() }
  for language in [AppLanguage.thai, .english] {
    UserDefaults.standard.set(true, forKey: "smartFix")
    UserDefaults.standard.removeObject(forKey: "layoutExceptions")
    Preferences.setLanguage(language)
    Preferences.setAIEnabled(false)
    let fixture = SettingsFixture()
    defer { fixture.window.close() }
    try fixture.search("Smart Fix")
    #expect(try fixture.tree().find("smartFix") == nil)
    #expect(Preferences.layoutSettings().smartFix)
    try fixture.press("exceptions.open")
    fixture.settle(0.3)
    try fixture.fill("exceptions.word", with: "multiple words")
    #expect(
      try fixture.tree().find("exceptions.empty")?.name
        == (language == .thai ? "เพิ่มได้ครั้งละหนึ่งคำ" : "Enter one word at a time."))
    try fixture.fill("exceptions.word", with: "KORY")
    #expect(
      try fixture.tree().find("exceptions.empty")?.name
        == (language == .thai ? "ไม่พบคำนี้ในรายการ" : "No matching words."))
    try fixture.press("exceptions.add")
    #expect(Preferences.layoutSettings().exceptions.words.contains("kory"))
    if let directory = renderDirectory {
      try fixture.render(to: directory.appendingPathComponent("\(language)-exceptions.png"))
    }
    try fixture.fill("exceptions.word", with: "df")
    #expect(try fixture.tree().find("exceptions.add")?.enabled == false)
    #expect(try fixture.tree().find("exceptions.duplicate") != nil)
    try fixture.press("exceptions.remove.df")
    #expect(!Preferences.layoutSettings().exceptions.words.contains("df"))
    try fixture.press("exceptions.done")
    fixture.settle(0.3)
  }
}

@MainActor private func aiDefaultsAreEditableInSettingsWithoutOverridingPerCommandComparison()
  throws
{
  let restore = preserveDefaults(
    [
      "appLanguage", "rewriteTone", "translationTarget",
      "comparison.rewrite", "comparison.translation",
    ] + featureKeys)
  defer { restore() }
  turnOn(.ai)
  UserDefaults.standard.set("fr", forKey: "translationTarget")
  Preferences.setLanguage(.english)
  let fixture = SettingsFixture()
  defer { fixture.window.close() }
  try fixture.select(.ai)
  #expect(try fixture.tree().find("ai.translationTarget")?.value == "Thai")
  // macOS can ignore AXPress on a picker outside the scroll view's visible bounds.
  func choose(
    _ window: SettingsFixture, row: SettingsItem.ID, picker: String, value: String,
    options: [String]? = nil
  ) throws {
    window.settings.model.revealRow(row)
    window.settle(0.25)
    let page = try #require(try window.tree().find("settings.page.ai"))
    let control = try #require(page.find(picker))
    try #require(page.frame.contains(control.frame))
    try window.chooseMenu(value, in: picker, options: options)
  }
  try choose(
    fixture, row: .translationTarget, picker: "ai.translationTarget", value: "English",
    options: ["Thai", "English"])
  try choose(fixture, row: .tone, picker: "ai.rewriteTone", value: "Professional")
  try choose(
    fixture, row: .comparison(.translation), picker: "ai.comparison.translation", value: "Always")
  try choose(fixture, row: .comparison(.rewrite), picker: "ai.comparison.rewrite", value: "Off")
  let options = Preferences.aiOptions()
  #expect(
    options.tone == .professional && options.target == nil && options.preferredTarget == .english)
  #expect(Preferences.comparison(.translation) == .always)
  #expect(Preferences.comparison(.rewrite) == .off)
  if let dir = renderDirectory {
    fixture.settings.model.revealRow(.comparison(.translation))
    fixture.settle(0.4)
    fixture.settings.model.clearReveal()
    fixture.settle()
    try fixture.render(to: dir.appendingPathComponent("ai-options.png"))
  }
  Preferences.setLanguage(.thai)
  let thai = SettingsFixture()
  defer { thai.window.close() }
  try thai.select(.ai)
  #expect(try thai.tree().find("ai.translationTarget")?.value == "อังกฤษ")
  try choose(
    thai, row: .translationTarget, picker: "ai.translationTarget", value: "ไทย",
    options: ["ไทย", "อังกฤษ"])
  #expect(Preferences.aiOptions().preferredTarget == .thai)
}

@MainActor private func modelPagesSupportNavigationAndTaskPickers() throws {
  let restore = preserveDefaults(modelPreferenceKeys + ["appLanguage", "aiEnabled"])
  defer { restore() }
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try Data("GGUF".utf8).write(to: root.appendingPathComponent("ChindaMT-4B.gguf"))
  let store = LocalModelStore(
    directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"),
    chinda4Fingerprint: (4, "fixture"))
  Preferences.setAIEnabled(true)
  for language in [AppLanguage.thai, .english] {
    for key in modelPreferenceKeys { UserDefaults.standard.removeObject(forKey: key) }
    Preferences.setLanguage(language)
    store.setMode(.recommended)
    let fixture = SettingsFixture(settings: SettingsWindow(models: store))
    defer { fixture.window.close() }
    let model = fixture.settings.model
    model.apple.inspectPack = { _ in .ready }
    model.apple.inspectFoundation = { .ready(thai: false, english: true) }
    try fixture.select(.ai)
    try fixture.chooseMenu(
      ModelMode.custom.title, in: "ai.models.mode", options: ModelMode.allCases.map(\.title))
    #expect(model.modelMode == .custom)
    try fixture.chooseMenu("Apple Foundation Models", in: "ai.task.rewrite")
    #expect(model.modelID(for: .rewriteThai) == LocalModel.appleID)
    #expect(model.modelID(for: .rewriteEnglish) == LocalModel.appleID)
    #expect(model.modelID(for: .thaiToEnglish) == LocalModel.chinda4.id)
    for size in [fixture.settings.defaultContentSize, fixture.window.contentMinSize] {
      fixture.window.setContentSize(size)
      fixture.settle()
      try fixture.press("ai.models.languages")
      #expect(model.destination == .languages)
      let page = try #require(try fixture.tree().find("settings.page.ai"))
      for route in ModelTask.allCases.flatMap(\.routes) {
        let control = try #require(page.find("ai.model.\(route.rawValue)"))
        #expect(page.frame.contains(control.frame) && !control.name.isEmpty)
        let first = try #require(page.find("ai.model.translation.th"))
        #expect(abs(first.frame.maxX - control.frame.maxX) <= 1)
      }
      #expect(page.find("ai.model.\(ModelRoute.otherTranslation.rawValue)") == nil)
      try fixture.press("ai.models.done")
      try fixture.press("ai.models.manage")
      #expect(model.destination == .root(.localModels))
      let library = try #require(try fixture.tree().find("settings.page.localModels"))
      #expect(library.find("models.apple.translation") != nil)
      #expect(library.find("models.apple.foundation") != nil)
      #expect(library.find("ai.models.mode") == nil && library.find("ai.task.rewrite") == nil)
      #expect(library.find("ai.models.packs") == nil)
      #expect(library.find("row.recommendedModels") == nil)
      if LocalModel.packs.contains(.gemmaANE) {
        #expect(library.find("models.import.\(LocalModel.gemmaANE.id)") != nil)
      } else {
        #expect(library.find("models.import.\(LocalModel.gemmaANE.id)") == nil)
      }
      try fixture.press("navigation.back")
      #expect(model.destination == .root(.ai))
      try fixture.press("navigation.forward")
      #expect(model.destination == .root(.localModels))
      try fixture.press("navigation.back")
    }
    try fixture.chooseMenu(ModelMode.apple.title, in: "ai.models.mode")
    #expect(model.modelMode == .apple)
    #expect(try fixture.tree().find("ai.task.rewrite") == nil)
    try fixture.chooseMenu(ModelMode.recommended.title, in: "ai.models.mode")
    #expect(model.modelMode == .recommended)
    #expect(try fixture.tree().find("ai.models.mode")?.value == ModelMode.recommended.title)
    #expect(try fixture.tree().find("ai.task.rewrite") == nil)
  }
}
