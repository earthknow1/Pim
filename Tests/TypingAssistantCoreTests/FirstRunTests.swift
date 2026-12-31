import AppKit
import Carbon
import SwiftUI
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor private let shortcuts = TutorialShortcuts(
  layout: Shortcut(key: 51, flags: .maskShift), translation: .unassigned, voice: VoiceShortcuts())

@MainActor private func sourceID(_ source: TISInputSource) -> String? {
  TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map {
    Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String
  }
}

/// A Mac where the person turned on only these layouts. macOS still ships the others.
@MainActor private func withLayouts<Result>(
  _ names: [String], _ body: () throws -> Result
) rethrows -> Result {
  let system = Keyboard.listSources
  let ids = names.map { "com.apple.keylayout." + $0 }
  Keyboard.forgetLayouts()
  defer { Keyboard.forgetLayouts() }
  return try Keyboard.$listSources.withValue(
    { filter, all in
      system(filter, true).filter { source in
        all || sourceID(source).map(ids.contains) == true
      }
    }, operation: body)
}

@Test(arguments: [["ABC"], ["US"], ["Thai"], ["ABC", "Thai"], ["US", "Thai"], ["Dvorak"]])
@MainActor func bothWordsCanBeFixedWhateverKeyboardIsOn(names: [String]) {
  withLayouts(names) {
    for language in [AppLanguage.thai, .english] {
      let words = TutorialWord.inOrder(for: language)
      #expect(words.count == 2)
      for word in words {
        #expect(TutorialPhysicalKeys.fix(word.typed) == word.meant, "\(names) \(word.meant)")
      }
    }
  }
}

@Test(arguments: [["ABC"], ["US"], ["Thai"], ["ABC", "Thai"], ["US", "Thai"], ["Dvorak"]])
@MainActor func realCorrectionsUseOnlyEnabledKeyboards(names: [String]) {
  withLayouts(names) {
    // The other keyboards of the Mac stay out of real corrections.
    let works = names.contains("Thai") && names.count == 2
    #expect((Keyboard.convert("l;ylfu", from: .english) != nil) == works, "\(names)")
  }
}

@Test @MainActor func thePracticeBeginsWithAWordThatTheReaderKnows() {
  #expect(TutorialWord.inOrder(for: .thai).map(\.meant) == ["สวัสดี", "coffee"])
  #expect(TutorialWord.inOrder(for: .english).map(\.meant) == ["coffee", "สวัสดี"])
}

@Test @MainActor func thePracticeFixesWhatTheShortcutWouldFix() {
  #expect(TutorialPhysicalKeys.fix("hello l;ylfu") == "hello สวัสดี")
  #expect(TutorialPhysicalKeys.fix("") == nil)
  #expect(TutorialPhysicalKeys.fix("   ") == nil)
}

@Test(
  arguments: [
    (["ABC"], KeyboardLayout.thai), (["US"], .thai), (["Thai"], .english), (["Dvorak"], .thai),
    (["ABC", "Thai"], nil), (["US", "Thai"], nil), (["Canadian", "Thai"], nil),
  ] as [([String], KeyboardLayout?)])
@MainActor func aMissingKeyboardIsNamedAndNothingElse(names: [String], missing: KeyboardLayout?) {
  withLayouts(names) {
    #expect(Keyboard.missingLayouts.first == missing)
    let model = SettingsModel()
    model.readAccess = { .missing }
    model.recheck()
    #expect(model.missingKeyboard == nil, "Only the first run asks for it")
    model.setup = .firstRun
    model.recheck()
    #expect((model.missingKeyboard != nil) == (missing != nil))
    #expect(model.missingKeyboard?.isEmpty != true)
  }
}

@Test @MainActor func theFirstRunIsTheTwoWordsAndSkipLeavesThem() {
  var state = TutorialState(shortcuts: shortcuts, firstRun: true)
  #expect(state.lesson == .layout && !state.isLastLesson)
  state.practice()
  #expect(state.showsResult)
  state.next()
  #expect(state.lesson == .secondWord && state.step == .ready && state.isLastLesson)
  state.practice()
  state.next()
  #expect(state.step == .finished)

  for practised in [false, true] {
    var skipped = TutorialState(shortcuts: shortcuts, firstRun: true)
    if practised { skipped.practice() }
    skipped.skip()
    #expect(skipped.step == .finished)
  }
  // From the menu the same Skip goes on to the next kind of lesson.
  var menu = TutorialState(shortcuts: shortcuts)
  menu.skip()
  #expect(menu.lesson == .translation && menu.step == .ready)
}

@Test @MainActor func theFirstRunComesBackUntilItWasSeenAndNeverForOthers() throws {
  let suite = TestSettings.suite("Pim.firstRun")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let model = SettingsModel()
  var access = ControlAccess.missing
  model.readAccess = { access }
  model.inputStatus = { (access == .allApps, false) }
  func launch() -> PermissionSetup.Launch {
    PermissionSetup.launch(model: model, requestedSettings: false, defaults: defaults)
  }
  // Pim was quit in the middle, so nobody has seen it to the end.
  #expect(launch() == .firstRun && launch() == .firstRun)
  PermissionSetup.finishFirstRun(defaults: defaults)
  #expect(launch() == .settings)

  // Somebody who gave the permission before, also when macOS takes it away later.
  defaults.removePersistentDomain(forName: suite)
  access = .allApps
  #expect(launch() == .background)
  access = .missing
  #expect(launch() == .settings)
}

@Test @MainActor func aRefusalIsAnsweredOnceAndNeverHoldsTheWindow() {
  let restore = preserveDefaults(["hasSeenPermissionSetup"])
  defer { restore() }
  for access in [ControlAccess.missing, .someApps, .allApps] {
    UserDefaults.standard.removeObject(forKey: "hasSeenPermissionSetup")
    let model = SettingsModel()
    model.readAccess = { access }
    model.inputStatus = { (true, false) }
    model.recheck()
    let setup = PermissionSetup(model: model)
    let window = NSWindow()
    model.setup = .firstRun
    #expect(setup.windowShouldClose(window) == (access == .allApps))
    #expect(model.setup == (access == .allApps ? .firstRun : .declined))
    // Quitting while the answer is on screen must not begin everything again.
    #expect(PermissionSetup.firstLaunch() == (access == .allApps))
    #expect(setup.windowShouldClose(window))
    // Opened from Settings, the window closes as before.
    model.setup = .all
    #expect(setup.windowShouldClose(window) && model.setup == .all)
  }
}

@Test(arguments: [AppLanguage.thai, .english]) @MainActor
func theRefusalNamesWhatWorksAndTheWayBack(language: AppLanguage) throws {
  let restore = overrideSettingsAppearance(language, mode: .apple)
  defer { restore() }
  for moved in [false, true] {
    try S.$accessMoved.withValue(moved) {
      let model = SettingsModel()
      model.readAccess = { .missing }
      model.readMissingKeyboard = { nil }
      model.setup = .declined
      model.recheck()
      let view = PermissionSetupView(model: model) {}
      #expect(view.stillWorks.first?.contains(Tutorial.windowTitle.s) == true)
      #expect(view.wayBack.contains(S.openPermissionMenu.s))
      #expect(view.spoken.contains(view.wayBack) && !view.spoken.contains("Arrow"))
      model.readMissingKeyboard = { .thai }
      model.recheck()
      let keyboard = try #require(model.missingKeyboard)
      #expect(view.spoken.contains(keyboard))
    }
  }
}

@Test(arguments: [AppLanguage.thai, .english]) @MainActor
func thePermissionStepSaysWhatIsLeft(language: AppLanguage) {
  let restore = overrideSettingsAppearance(language, mode: .apple)
  defer { restore() }
  let model = SettingsModel()
  var access = ControlAccess.missing
  var running = false
  var keyboard: KeyboardLayout? = .thai
  model.readAccess = { access }
  model.inputStatus = { (running, false) }
  model.readMissingKeyboard = { keyboard }
  model.setup = .firstRun
  let view = PermissionSetupView(model: model) {}
  func step() -> String {
    model.recheck()
    return view.spoken
  }
  var steps = [step()]
  access = .someApps
  steps.append(step())
  access = .allApps
  steps.append(step())
  #expect(steps[2].contains(S.stopped.s))
  running = true
  steps.append(step())
  keyboard = nil
  steps.append(step())
  // VoiceOver hears a change only when the text differs.
  #expect(Set(steps).count == steps.count)
  let ready = Localized("Pim พร้อมใช้แล้ว", "Pim is ready").s
  #expect(steps.map { $0.hasPrefix(ready) } == [false, false, false, false, true])
  running = false
  #expect(!step().hasPrefix(ready), "The permission alone does not make the shortcut work")
}

@Test @MainActor func aKeyHeldSinceThePracticeDoesNotAnswerForThePermission() throws {
  let window = PermissionSetupWindow(
    contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
    backing: .buffered, defer: true)
  window.isReleasedWhenClosed = false
  let button = NSButton(title: "Allow", target: nil, action: nil)
  button.keyEquivalent = "\r"
  window.contentView?.addSubview(button)
  final class Presses: NSObject {
    var count = 0
    @objc func press() { count += 1 }
  }
  let presses = Presses()
  button.target = presses
  button.action = #selector(Presses.press)
  for repeated in [true, false] {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36))
    #expect(window.performKeyEquivalent(with: event))
    #expect(presses.count == (repeated ? 0 : 1))
  }
}

@Test(arguments: [AppLanguage.thai, .english]) @MainActor
func voiceOverHearsTheWordTheResultAndTheKeys(language: AppLanguage) {
  let restore = overrideSettingsAppearance(language, mode: .apple)
  defer { restore() }
  let word = TutorialWord.inOrder(for: language)[0]
  var state = TutorialState(shortcuts: shortcuts, firstRun: true)
  let task = TutorialView(state: state).spoken
  #expect(task.contains(word.meant) && task.contains("Shift Delete"))
  state.practice()
  let result = TutorialView(state: state).spoken
  #expect(result.hasPrefix(word.meant) && result.contains("Return"))
  #expect(!task.contains("⇧") && !result.contains("⌫"))
}

@MainActor private final class NextControl: NSView {
  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { true }
}

@Test @MainActor func tabLeavesThePracticeField() {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
    backing: .buffered, defer: true)
  window.isReleasedWhenClosed = false
  let editor = TutorialTextView(frame: NSRect(x: 0, y: 50, width: 200, height: 50))
  let next = NextControl(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
  window.contentView?.addSubview(editor)
  window.contentView?.addSubview(next)
  editor.nextKeyView = next
  next.nextKeyView = editor
  editor.string = "l;ylfu"
  window.makeFirstResponder(editor)
  editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
  #expect(window.firstResponder === next && editor.string == "l;ylfu")
  window.makeFirstResponder(editor)
  editor.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
  #expect(window.firstResponder === next && editor.string == "l;ylfu")
}

@Test @MainActor func settingsLeadBackToThePractice() {
  let model = SettingsModel()
  #expect(model.groups(for: .general).flatMap(\.items).contains { $0.id == .tutorial })
  for query in ["tutorial", "ฝึก", "first run"] {
    model.query = query
    model.submitSearch()
    #expect(model.pane == .general && model.reveal == .tutorial, "\(query)")
  }
}

@MainActor private func drawFirstRunStep(
  _ view: NSView, _ name: String, afterLayout: (NSView) -> Void = { _ in }
) throws {
  for (scheme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
    view.appearance = NSAppearance(named: appearance)
    view.layoutSubtreeIfNeeded()
    afterLayout(view)
    guard let directory = renderDirectory else { continue }
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    try image.representation(using: .png, properties: [:])?.write(
      to: directory.appendingPathComponent("native-\(name)-\(scheme).png"))
  }
}

/// Lays every practice step of the first run out without a window. Set TA_SETTINGS_RENDER_DIR to look.
@Test @MainActor func tutorialFirstRunStepsFit() throws {
  func editor(in view: NSView) -> TutorialTextView? {
    view as? TutorialTextView ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
  }
  for language in [AppLanguage.thai, .english] {
    let restore = overrideSettingsAppearance(language, mode: .apple)
    defer { restore() }
    var state = TutorialState(shortcuts: shortcuts, firstRun: true)
    for step in ["1-word", "2-fixed", "3-second-word", "4-second-fixed"] {
      let view = NSHostingView(rootView: TutorialView(state: state))
      view.frame.size = TutorialStyle.size
      try drawFirstRunStep(view, "\(language)-\(step)") { editor(in: $0)?.finishReveal() }
      if state.showsResult { state.next() } else { state.practice() }
    }
  }
}

/// Lays every permission step of the first run out without a window. Set TA_SETTINGS_RENDER_DIR to look.
@Test @MainActor func permissionSetupStepsFit() throws {
  for language in [AppLanguage.thai, .english] {
    let restore = overrideSettingsAppearance(language, mode: .apple)
    defer { restore() }
    for moved in [false, true] {
      try S.$accessMoved.withValue(moved) {
        for (step, access, setup, keyboard) in [
          ("5-ask", .missing, .firstRun, nil), ("5-ask-keyboard", .missing, .firstRun, .thai),
          ("5-ask-some-apps", .someApps, .firstRun, .thai),
          ("6-declined", .missing, .declined, nil),
          ("6-declined-keyboard", .missing, .declined, .thai),
          ("7-ready", .allApps, .firstRun, nil),
          ("7-ready-keyboard", .allApps, .firstRun, .thai),
        ] as [(String, ControlAccess, SettingsModel.SetupStage, KeyboardLayout?)]
        where moved || access != .someApps {
          for waiting in access == .missing && setup == .firstRun ? [false, true] : [false] {
            let model = SettingsModel()
            model.readAccess = { waiting ? .missing : access }
            model.readScreenAccess = { false }
            model.readMissingKeyboard = { keyboard }
            model.requestAccess = {}
            model.openSystemSettings = {}
            model.setup = setup
            if waiting { model.openPermission() }
            model.recheck()
            let natural = NSHostingView(rootView: PermissionSetupView(model: model, height: nil) {})
            let size = SettingsStyle.Setup.size
            #expect(
              natural.fittingSize.height <= size.height,
              "\(language) \(step) moved \(moved) \(natural.fittingSize)")
            let view = NSHostingView(rootView: PermissionSetupView(model: model) {})
            view.frame.size = size
            let name = "\(language)-\(step)\(waiting ? "-waiting" : "")\(moved ? "-27-3" : "")"
            try drawFirstRunStep(view, name)
          }
        }
      }
    }
  }
}

/// These need a real window, so they run on an isolated Mac only.
/// They never ask macOS to put the test process in front. It has no event loop to read the answer,
/// and until then none of its windows gets the keyboard, also in the tests that follow.
@Test @MainActor func theFirstRunWorksWithTheKeyboardAlone() async throws {
  launchTestApp()
  let restore = overrideSettingsAppearance(.english, mode: .apple)
  let restoreShortcut = preserveDefaults(["shortcut.layout"])
  defer {
    restoreShortcut()
    restore()
  }
  UserDefaults.standard.removeObject(forKey: "shortcut.layout")
  let tutorial = Tutorial(ai: AIService())
  tutorial.activate = {}
  var ended = 0
  tutorial.show(firstRun: true) { ended += 1 }
  let window = try #require(tutorial.window)
  defer { window.close() }
  try await waitForQuickInput { window.firstResponder is TutorialTextView }
  let editor = try #require(window.firstResponder as? TutorialTextView)
  // The window asks the editor first, but only once it is key. A window of an app that is not in
  // front never is, so the test asks the editor itself then.
  func press(
    _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ characters: String = ""
  ) throws {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = try #require(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
      if !window.isKeyWindow, window.firstResponder === editor, editor.handle(event) { continue }
      window.sendEvent(event)
    }
  }
  let words = TutorialWord.inOrder(for: .english)
  #expect(editor.string == words[0].typed)
  // Tab goes round the buttons and comes back, also where macOS keeps it to text fields.
  for step in 0..<12 where step == 0 || window.firstResponder !== editor {
    try press(48, [], "\t")
  }
  #expect(window.firstResponder === editor && editor.string == words[0].typed)
  try press(51, .shift)
  try await waitForQuickInput { editor.string == words[0].meant }
  try press(51, .shift)
  try await waitForQuickInput { editor.string == words[0].typed }
  try press(51, .shift)
  try await waitForQuickInput { editor.string == words[0].meant }
  try press(36)
  try await waitForQuickInput { editor.string == words[1].typed }
  #expect(ended == 0)
  try press(53)
  try await waitForQuickInput { ended == 1 && tutorial.window == nil }
}

@Test @MainActor func settingsOrQuittingEndThePracticeWithoutAskingForThePermission() {
  launchTestApp()
  let tutorial = Tutorial(ai: AIService())
  tutorial.activate = {}
  tutorial.show(firstRun: true) { Issue.record("The permission window must not open") }
  #expect(tutorial.dismiss() && tutorial.window == nil)
  tutorial.show()
  #expect(!tutorial.dismiss(), "The practice from the menu is no first run")
}

@Test @MainActor func thePermissionWindowComesBackOnceMacOSAllowsPim() throws {
  launchTestApp()
  let settings = SettingsWindow()
  defer { settings.window.close() }
  var access = ControlAccess.missing
  settings.model.readAccess = { access }
  settings.model.readScreenAccess = { false }
  settings.model.requestAccess = {}
  settings.model.openSystemSettings = {}
  settings.permissionSetup.activate = {}
  settings.permissionSetup.show(firstRun: true)
  let window = try #require(settings.permissionSetup.window)
  settings.model.openPermission()
  window.orderOut(nil)
  settings.pollPermissions()
  #expect(!window.isVisible)
  access = .allApps
  settings.pollPermissions()
  #expect(window.isVisible && settings.guide == nil)
}
