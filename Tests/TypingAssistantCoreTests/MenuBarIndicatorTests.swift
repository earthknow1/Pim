import AppKit
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@Test func fieldIndicatorSeparatesGlobalPauseFromAppRulesAndPermissionFailures() {
  typealias I = MenuBarIndicator
  #expect(I(field: .editable) == .editable)
  #expect(I(field: .none) == .noField)
  #expect(I(field: .unsupported) == .unsupported)
  #expect(I(field: .nothingBefore) == .nothingBefore)
  #expect(I(field: .unconfirmed) == .unconfirmed)
  #expect(I(field: .secure) == .secure)
  #expect(I.inactive(access: .allApps, running: true, paused: false, enabled: true) == nil)
  #expect(
    I.inactive(access: .allApps, running: true, paused: false, enabled: false) == .disabledInApp)
  #expect(I.inactive(access: .allApps, running: true, paused: true, enabled: false) == .paused)
  #expect(I.inactive(access: .allApps, running: false, paused: true, enabled: true) == .paused)
  #expect(I.inactive(access: .allApps, running: false, paused: false, enabled: true) == .stopped)
  #expect(
    I.inactive(access: .missing, running: false, paused: true, enabled: false)
      == .needsAccessibility)
  // A tap can count as running although it hears nothing.
  #expect(
    I.inactive(access: .someApps, running: true, paused: false, enabled: true) == .someAppsOnly)
  #expect(
    I.inactive(access: .someApps, running: false, paused: true, enabled: false) == .someAppsOnly)
}

@Test func secureInputOverridesCachedFieldDuringCooldown() {
  for previous: MenuBarIcon? in [nil, .field(.editable), .field(.unsupported)] {
    #expect(MenuBarIcon.duringCooldown(previous: previous, secureInput: true) == .field(.secure))
  }
  #expect(
    MenuBarIcon.duringCooldown(previous: .field(.editable), secureInput: false) == .field(.editable)
  )
  #expect(
    MenuBarIcon.duringCooldown(previous: .field(.unconfirmed), secureInput: false)
      == .field(.unconfirmed))
  for old in [MenuBarIndicator.nothingBefore, .paused] {
    #expect(
      MenuBarIcon.duringCooldown(previous: .field(old), secureInput: false) == .field(.noField))
  }
}

@Test @MainActor func statusMenuUsesConfiguredShortcutAndDropsObsoleteCommands() throws {
  let keys = ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" } + featureKeys
  let restore = preserveDefaults(keys + ["appLanguage"])
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  defer { restore() }
  Preferences.setLanguage(.english)
  turnOn(.ai, .captureText)
  let delegate = AppDelegate()
  let menu = delegate.makeStatusMenu()
  delegate.menuWillOpen(menu)
  // The message line has no command. The app entry can be hidden while no app is in front.
  let items = menu.items.filter { $0.action != nil }
  #expect(
    items.map { $0.action.map(NSStringFromSelector) } == [
      "openQuickActions", "startCaptureText", "translateScreenshot", "toggleAutoFix",
      "toggleSuggest", "toggleSelectionButton", "toggleAppAssistant",
      "togglePause", "showTutorial", "showSettings", "quit",
    ])
  let quick = try #require(items.first)
  for (ai, copies) in [(false, false), (false, true), (true, false), (true, true)] {
    Preferences.setAIEnabled(ai)
    Preferences.setCaptureTextEnabled(copies)
    delegate.menuWillOpen(menu)
    #expect([0, 2, 5].allSatisfy { items[$0].isHidden != ai }, "\(ai) \(copies)")
    #expect(items[1].isHidden != copies && !items[3].isHidden, "\(ai) \(copies)")
    let shown = menu.items.filter { !$0.isHidden }
    #expect(
      !zip(shown, shown.dropFirst()).contains { $0.isSeparatorItem && $1.isSeparatorItem },
      "\(ai) \(copies)")
  }
  #expect(items[3].title == "Auto" && items[4].title == "Suggest")
  #expect(items[1].title == "Capture Text to Clipboard…")
  #expect(items[1].keyEquivalent == "7")
  #expect(items[2].title == "Translate Screenshot…")
  #expect(items[2].keyEquivalent == "5")
  AppDelegate.configureCommandItem(
    quick, action: .quickActions, shortcut: ShortcutAction.quickActions.defaultShortcut)
  #expect(quick.keyEquivalent == "0")
  #expect(quick.keyEquivalentModifierMask == [.control, .option, .command])
  AppDelegate.configureCommandItem(
    quick, action: .quickActions, shortcut: .init(key: 0, flags: [.maskShift, .maskCommand]))
  #expect(quick.keyEquivalent == "a")
  #expect(quick.keyEquivalentModifierMask == [.shift, .command])
  AppDelegate.configureCommandItem(
    quick, action: .quickActions, shortcut: .init(key: 51, flags: [.maskControl]))
  #expect(quick.title == "Quick Actions…  ⌃⌫")
  #expect(quick.keyEquivalent.isEmpty)
  Preferences.setLanguage(.thai)
  AppDelegate.configureCommandItem(quick, action: .quickActions, shortcut: .unassigned)
  #expect(quick.title == "คำสั่งด่วน…")
  #expect(quick.keyEquivalent.isEmpty)
  delegate.settingsWindow.window.close()
}

@Test @MainActor func menuBarIconRendersWinkAndStatusDotInBothAppearances() throws {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  Preferences.setLanguage(.english)
  #expect(
    MenuBarIcon.field(.secure).tooltip
      == "Pim doesn’t read password fields or text protected by Secure Input.")
  Preferences.setLanguage(.thai)
  #expect(MenuBarIcon.field(.editable).tooltip.hasPrefix("กดปุ่มลัดแล้ว Pim จะลองแก้ให้"))
  let directory = ProcessInfo.processInfo.environment["TA_SETTINGS_RENDER_DIR"]
  for (state, name) in [
    (MenuBarIndicator.editable, "filled"), (.noField, "hollow"), (.secure, "red"),
    (.nothingBefore, "nothing-before"), (.unconfirmed, "unconfirmed"),
    (.paused, "paused"), (.disabledInApp, "disabled"), (.needsAccessibility, "permission"),
    (.someAppsOnly, "some-apps"),
    (.unsupported, "unsupported"), (.stopped, "stopped"),
  ] {
    for dark in [false, true] {
      let image = MenuBarIcon.field(state).image(dark: dark)
      #expect(image.size == NSSize(width: 26, height: 18))
      #expect(image.accessibilityDescription == "Pim")
      #expect(!image.isTemplate)
      let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
      func pixel(_ x: Int, _ y: Int) throws -> NSColor {
        try #require(bitmap.colorAt(x: x * bitmap.pixelsWide / 26, y: y * bitmap.pixelsHigh / 18))
      }
      #expect(try pixel(0, 0).alphaComponent == 0)
      #expect(try pixel(17, 9).alphaComponent == 0)
      let mark = try pixel(3, 9)
      #expect(mark.alphaComponent > 0.9)
      #expect(dark ? mark.redComponent > 0.9 : mark.redComponent < 0.25)
      let dot = try pixel(22, 9)
      let ready: [MenuBarIndicator] = [
        .editable, .nothingBefore, .unconfirmed, .noField, .secure, .unsupported,
      ]
      #expect(state.winks == ready.contains(state))
      switch state {
      case .paused:
        #expect(try pixel(19, 9).alphaComponent > 0.9)
        #expect(try pixel(21, 9).alphaComponent < 0.1)
        #expect(try pixel(23, 9).alphaComponent > 0.9)
      // The filled dot and the ring have the ink of the P, so they stand out as well as it does.
      case .editable: #expect(dot == mark)
      case .nothingBefore, .noField, .unsupported, .disabledInApp:
        #expect(dot.alphaComponent == 0)
        let edge = try pixel(19, 9)
        #expect(edge.alphaComponent > 0.9)
        #expect(abs(edge.redComponent - mark.redComponent) < 0.05)
        #expect(abs(edge.greenComponent - mark.greenComponent) < 0.05)
      case .unconfirmed:
        #expect(dot.alphaComponent > 0.9 && dot.redComponent > dot.greenComponent + 0.2)
      case .secure, .stopped, .needsAccessibility, .someAppsOnly:
        #expect(dot.alphaComponent > 0.9 && dot.redComponent > dot.greenComponent + 0.5)
      }
      if let directory {
        let file = "icon-\(name)-\(dark ? "dark" : "light").png"
        try bitmap.representation(using: .png, properties: [:])?
          .write(to: URL(fileURLWithPath: directory).appendingPathComponent(file))
      }
    }
  }
}

@Test @MainActor func menuBarShowsVoicePhaseWithoutGrowingOrNamingTheModelByDefault() throws {
  let restore = preserveDefaults(["appLanguage", Preferences.voiceModelNameKey])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: Preferences.voiceModelNameKey)
  _ = NSApplication.shared
  let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  defer { NSStatusBar.system.removeStatusItem(item) }
  let button = try #require(item.button)
  let directory = ProcessInfo.processInfo.environment["TA_SETTINGS_RENDER_DIR"]
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    for dark in [false, true] {
      for engine in VoiceEngine.allCases {
        for (phase, name, th, en) in [
          (VoiceStatus.Phase.preparing, "preparing", "กำลังเตรียม", "preparing"),
          (.listening, "listening", "กำลังฟัง", "listening"),
          (.finishing, "finishing", "กำลังถอดเสียง", "transcribing"),
        ] {
          MenuBarIcon.voice(VoiceStatus(engine: engine, phase: phase)).apply(to: button, dark: dark)
          #expect(button.title.isEmpty)
          #expect(button.imagePosition == .imageOnly)
          let label = try #require(button.toolTip)
          #expect(label.contains("Pim") && !label.contains(engine.title))
          #expect(label.localizedCaseInsensitiveContains(language == .thai ? th : en))
          #expect(button.accessibilityLabel() == label)
          #expect(button.accessibilityHelp() == label)
          let image = try #require(button.image)
          #expect(image.size == NSSize(width: 26, height: 18))
          #expect(image.accessibilityDescription == "Pim")
          #expect(!image.isTemplate)
          let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
          #expect(bitmap.pixelsWide * 18 == bitmap.pixelsHigh * 26)
          func pixel(_ x: Int, _ y: Int) throws -> NSColor {
            try #require(
              bitmap.colorAt(x: x * bitmap.pixelsWide / 26, y: y * bitmap.pixelsHigh / 18))
          }
          let mark = try pixel(3, 9)
          #expect(mark.alphaComponent > 0.9)
          if phase == .listening {
            #expect(
              label.contains(language == .thai ? "หยุดและเก็บข้อความ" : "stop and keep the text"))
            #expect(mark.redComponent - mark.greenComponent > (dark ? 0.06 : 0.4))
            #expect(dark ? mark.blueComponent > 0.85 : mark.blueComponent < 0.35)
          } else {
            #expect(dark ? mark.redComponent > 0.9 : mark.redComponent < 0.25)
          }
          switch phase {
          case .preparing:
            let dot = try pixel(22, 9)
            #expect(dot.alphaComponent > 0.6)
            #expect(dot.redComponent - dot.blueComponent < 0.2)
            #expect(try pixel(20, 9).alphaComponent < 0.1)
          case .listening:
            let mic = try pixel(22, 5)
            #expect(mic.alphaComponent > 0.9)
            #expect(mic.redComponent - mic.blueComponent > 0.4)
          case .finishing:
            let line = try pixel(22, 9)
            #expect(line.alphaComponent > 0.85)
            #expect(line.redComponent - line.blueComponent < 0.2)
          }
          if let directory {
            let file = "icon-voice-\(name)-\(engine.rawValue)-\(dark ? "dark" : "light").png"
            try bitmap.representation(using: .png, properties: [:])?
              .write(to: URL(fileURLWithPath: directory).appendingPathComponent(file))
          }
        }
        MenuBarIcon.field(.paused).apply(to: button, dark: dark)
        #expect(button.title.isEmpty)
        #expect(button.imagePosition == .imageOnly)
        #expect(button.accessibilityLabel() == "Pim")
        #expect(button.toolTip == S.paused.s)
        #expect(button.image?.size == NSSize(width: 26, height: 18))
      }
    }
  }
}

@Test @MainActor func captureTextFeedbackRestoresTheFieldIndicatorAndMenu() throws {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  _ = NSApplication.shared
  let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  defer { NSStatusBar.system.removeStatusItem(item) }
  let button = try #require(item.button)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let copy = CaptureText(pasteboard: board)
  let delegate = AppDelegate(captureText: copy)
  defer { delegate.settingsWindow.window.close() }
  let menu = delegate.makeStatusMenu()
  let entry = try #require(
    menu.items.first { $0.action == NSSelectorFromString("startCaptureText") })
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    for dark in [true, false] {
      let idle = MenuBarIcon.field(.editable)
      idle.apply(to: button, dark: dark)
      for (status, thai, english) in [
        (CaptureText.Status.reading, "กำลังอ่าน…", "Reading…"),
        (.noText, "ไม่พบข้อความ", "No text found"),
        (.copied, "คัดลอกแล้ว", "Copied"),
      ] {
        let icon = MenuBarIcon.captureText(status)
        icon.apply(to: button, dark: dark)
        #expect(button.title == (language == .thai ? thai : english))
        #expect(button.imagePosition == .imageLeading)
        #expect(button.image?.size == NSSize(width: 26, height: 18))
        #expect(button.toolTip == icon.tooltip && button.accessibilityLabel() == icon.tooltip)
      }
      idle.apply(to: button, dark: dark)
      #expect(button.title.isEmpty)
      #expect(button.imagePosition == .imageOnly)
      #expect(button.accessibilityLabel() == "Pim" && button.toolTip == idle.tooltip)
    }
    copy.show(.copied)
    delegate.menuWillOpen(menu)
    #expect(
      entry.title == (language == .thai ? "คัดลอกข้อความจากหน้าจอ…" : "Capture Text to Clipboard…"))
    copy.cancel()
  }
}

@Test @MainActor func statusMenuStartsWithTheCurrentStateInWords() throws {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  let input = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  let delegate = AppDelegate(input: input)
  defer { delegate.settingsWindow.window.close() }
  let menu = delegate.makeStatusMenu()
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    // Without a running tap, the state depends only on Accessibility and Pause.
    for paused in [false, true] {
      input.paused = paused
      let state = try #require(
        MenuBarIndicator.inactive(
          access: ControlAccess.current, running: false, paused: paused, enabled: !paused))
      delegate.menuWillOpen(menu)
      let shown = try #require(menu.items.first?.attributedTitle?.string)
      #expect(shown.replacing("\n", with: "") == MenuBarIcon.field(state).tooltip)
      #expect(menu.items.first?.isEnabled == true && menu.items.first?.action == nil)
    }
  }
}

@Test @MainActor func secureFieldHasItsOwnShapeInTheMenuBar() throws {
  // Compare silhouettes, so the result holds for anyone who cannot tell the colors apart.
  func silhouette(_ state: MenuBarIndicator, dark: Bool) throws -> [Bool] {
    let image = MenuBarIcon.field(state).image(dark: dark)
    let map = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    return (0..<map.pixelsHigh).flatMap { y in
      (0..<map.pixelsWide).map { x in (map.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
    }
  }
  func difference(_ a: [Bool], _ b: [Bool]) -> Double {
    Double(zip(a, b).count { $0 != $1 }) / Double(max(1, a.count { $0 }))
  }
  for dark in [false, true] {
    let secure = try silhouette(.secure, dark: dark)
    let editable = try silhouette(.editable, dark: dark)
    #expect(difference(secure, editable) > 0.05)
    #expect(difference(editable, try silhouette(.noField, dark: dark)) > 0)
  }
}

@Test @MainActor func statusMenuKeepsTheLatestProblemAndVoiceOverHearsEveryMessage() throws {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  launchTestApp()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let capture = CaptureText(pasteboard: board)
  var spoken: [String] = []
  let delegate = AppDelegate(
    captureText: capture, messages: MessageLog(announce: { text, _ in spoken.append(text) }))
  defer {
    delegate.present(.hideNotice)
    delegate.settingsWindow.window.close()
  }
  let menu = delegate.makeStatusMenu()
  let anchor = try topCenterTestAnchor()
  func latest() -> String? {
    delegate.menuWillOpen(menu)
    let entry = menu.items[1]
    // Line breaks only fit the text to the menu. They are not part of the message.
    return entry.isHidden
      ? nil
      : entry.attributedTitle?.string.split(separator: "\n").dropFirst().joined()
  }
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    spoken = []
    #expect(latest() == nil)
    let problem = CommandStatus.unverified.message
    delegate.present(.showNotice(problem, .problem, anchor: anchor))
    delegate.present(.hideNotice)
    #expect(latest() == problem && spoken == [problem])
    #expect(
      menu.items[1].attributedTitle?.string.hasPrefix(
        language == .thai ? "ข้อความล่าสุด · " : "Latest message · ") == true)

    capture.show(.noText)
    #expect(latest() == CaptureText.Status.noText.help)
    capture.cancel()
    #expect(latest() == CaptureText.Status.noText.help)

    delegate.present(.showNotice("Replaced", .undoable, anchor: anchor))
    #expect(latest() == nil)
    #expect(spoken == [problem, CaptureText.Status.noText.help, "Replaced"])
  }
}

@MainActor private final class MenuCloser {
  let menu: NSMenu
  init(menu: NSMenu) { self.menu = menu }
}

// Opens the real menu on this display. Run it alone, like the other native checks.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_QUICK_NATIVE"] == "1"))
@MainActor func nativeStatusMenuRendersInBothLanguagesAndAppearances() throws {
  let directory = try #require(renderDirectory)
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  let app = launchTestApp()
  let appearance = app.appearance
  defer { app.appearance = appearance }
  let screen = try #require(NSScreen.screens.first).frame
  // Keep whatever else is on this display out of the image.
  let area = NSRect(x: 200, y: screen.maxY - 660, width: 460, height: 560)
  let backdrop = NSWindow(
    contentRect: area, styleMask: [.borderless], backing: .buffered, defer: false)
  backdrop.isReleasedWhenClosed = false
  backdrop.level = .floating
  backdrop.orderFrontRegardless()
  defer { backdrop.close() }
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    let delegate = AppDelegate()
    defer { delegate.settingsWindow.window.close() }
    let menu = delegate.makeStatusMenu()
    delegate.present(
      .showNotice(
        CommandStatus.unverified.message, .problem, anchor: try topCenterTestAnchor()))
    delegate.present(.hideNotice)
    for dark in [false, true] {
      app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      let file = "menu-\(language)-\(dark ? "dark" : "light").png"
      let close = MenuCloser(menu: menu)
      RunLoop.main.run(until: Date().addingTimeInterval(0.4))
      let timer = Timer(timeInterval: 1, repeats: false) { _ in
        MainActor.assumeIsolated {
          let capture = Process()
          capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
          capture.arguments = [
            "-x", "-R", "200,100,460,560", directory.appendingPathComponent(file).path,
          ]
          try? capture.run()
          capture.waitUntilExit()
          close.menu.cancelTracking()
        }
      }
      RunLoop.main.add(timer, forMode: .common)
      menu.popUp(positioning: nil, at: NSPoint(x: 220, y: screen.maxY - 120), in: nil)
      #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path))
    }
  }
}

@Test @MainActor func quickDraftSurvivesAnAppWithAssistanceOff() async throws {
  let restore = preserveDefaults(["aiEnabled", "appOverrides"])
  defer { restore() }
  launchTestApp()
  Preferences.setAIEnabled(true)
  for app in ["test.off.one", "test.off.two"] { Preferences.setAssistantEnabled(false, for: app) }
  let delegate = AppDelegate(
    input: InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false }))
  defer {
    Preferences.setAIEnabled(false)
    delegate.refreshTarget(bundle: "test.on")
  }
  delegate.present(
    .showQuickActions(.quickActions, selection: nil, anchor: try topCenterTestAnchor()))
  let panel = try #require(
    NSApp.windows.first { $0.isVisible && $0.accessibilityIdentifier() == "ai.quick.window" })
  let editor = try #require(panel.firstResponder as? NSTextView)
  editor.insertText("Keep this draft", replacementRange: editor.selectedRange())
  for app in ["test.off.one", "test.off.two"] {
    delegate.refreshTarget(bundle: app)
    #expect(!panel.isVisible)
  }
  delegate.refreshTarget(bundle: "test.on")
  try await waitForQuickInput { panel.isVisible }
  let kept = viewWithID("ai.quick.input", in: panel.contentView) as? NSTextView
  #expect(kept?.string == "Keep this draft")
}

@Test @MainActor func disablingAssistancePrecedesSynchronousCaptureFeedback() throws {
  let restore = preserveDefaults(["appOverrides", "shortcut.layout"])
  defer { restore() }
  let destination = "test.disabled.editor"
  Preferences.setAssistantEnabled(false, for: destination)
  UserDefaults.standard.removeObject(forKey: "shortcut.layout")
  let input = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, restoreCapsLock: { _ in })
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let capture = CaptureText(pasteboard: board)
  let delegate = AppDelegate(input: input, captureText: capture)
  input.activateApp(enabled: true, bundle: "test.enabled.editor")
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true))
  key.flags = .maskShift
  capture.show(.copied)
  var passedThrough: Bool?
  capture.onChange = { passedThrough = input.handle(.keyDown, key) != nil }
  delegate.refreshTarget(bundle: destination)
  #expect(passedThrough == true)
  #expect(capture.status == nil)
  #expect(input.activeBundle == destination && input.suspended)
}

@Test @MainActor func menuBarStatesDifferByShapeWithoutColor() throws {
  func silhouette(_ state: MenuBarIndicator, shapes: Bool) throws -> [Bool] {
    let image = MenuBarIcon.field(state).image(dark: false, shapes: shapes)
    let map = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    return (0..<map.pixelsHigh).flatMap { y in
      // The dot only. The letter winks in some states, but that is a few pixels.
      (map.pixelsWide * 17 / 26..<map.pixelsWide).map { x in
        (map.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5
      }
    }
  }
  let states = [MenuBarIndicator.editable, .nothingBefore, .unconfirmed, .secure, .paused]
  let plain = try states.map { try silhouette($0, shapes: false) }
  #expect(Set(plain).count == states.count)
  // Only the red dot still needs the setting of the Mac.
  #expect(try silhouette(.stopped, shapes: false) == plain[0])
  let cross = try silhouette(.stopped, shapes: true)
  #expect(!plain.contains(cross))
}

@Test @MainActor func voiceOverHearsWhatTheFieldMarkMeans() throws {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  let button = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 26, height: 18))
  let states = [MenuBarIndicator.editable, .nothingBefore, .unconfirmed, .noField, .unsupported]
  for language in [AppLanguage.thai, .english] {
    Preferences.setLanguage(language)
    var heard: Set<String> = []
    for state in states {
      MenuBarIcon.field(state).apply(to: button, dark: false)
      #expect(button.accessibilityLabel() == "Pim")
      let help = try #require(button.accessibilityHelp())
      #expect(help == button.toolTip && help.contains("Pim"))
      heard.insert(help)
    }
    #expect(heard.count == states.count)
  }
  // A person can have typed here and sent it, or gone back to the start of the text. So the ring
  // may not conclude from the typing that Pim cannot help here.
  #expect(!MenuBarIcon.field(.nothingBefore).tooltip.contains("typed"))
}

@Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) @MainActor
func increasedContrastEdgesStandOutThreeToOne(name: NSAppearance.Name) throws {
  func luminance(_ color: NSColor) -> Double {
    func linear(_ value: CGFloat) -> Double {
      value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
      + 0.0722 * linear(color.blueComponent)
  }
  var contrast = 0.0
  try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
    guard let back = NSColor.windowBackgroundColor.usingColorSpace(.sRGB),
      let ink = NSColor.labelColor.usingColorSpace(.sRGB),
      let edge = back.blended(
        withFraction: ink.alphaComponent * PanelContrast.edge, of: ink.withAlphaComponent(1))
    else { return }
    let levels = [luminance(back), luminance(edge)].sorted()
    contrast = (levels[1] + 0.05) / (levels[0] + 0.05)
  }
  #expect(contrast >= 3)
}
