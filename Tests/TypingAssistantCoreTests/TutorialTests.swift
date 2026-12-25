import AppKit
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@MainActor private let tutorialTestShortcuts = TutorialShortcuts(
  layout: Shortcut(key: 0, flags: .maskCommand),
  translation: Shortcut(key: 1, flags: [.maskCommand, .maskShift]),
  voice: VoiceShortcuts(hold: .rightOption, twice: .rightOption, single: .unassigned)
)

@Test @MainActor func tutorialMessageMatchesKeyboardConversion() {
  #expect(
    Keyboard.convert(TutorialMessage.mistyped, from: .english, preservingSelectionLiterals: true)
      == TutorialMessage.corrected)
}

@Test @MainActor func tutorialKeyboardUsesConfiguredKeys() {
  var events = [DiagnosticEvent]()
  CommandTrace.$current.withValue(CommandTrace { events.append($0) }) {
    let shortcuts = tutorialTestShortcuts
    #expect(shortcuts.keyCodes(for: .layout) == [55, 0])
    #expect(shortcuts.keyCodes(for: .dictation) == [61])
    let keys = shortcuts.keyCodes(for: .translation)
    #expect(keys == [56, 55, 1])
    var chord = TutorialChord()
    let clicks: [Int64] = [0, 1, 1, 56, 55, 55]
    let results = clicks.map { chord.press($0, targets: keys) }
    #expect(results == [false, false, false, false, true, false])
  }
  #expect(events.isEmpty)
}

@Test @MainActor func tutorialPracticeStaysLocal() {
  var events = [DiagnosticEvent]()
  let trace = CommandTrace { events.append($0) }
  CommandTrace.$current.withValue(trace) {
    var state = TutorialState(shortcuts: tutorialTestShortcuts)
    #expect(state.lesson == .layout)
    #expect(state.step == .ready)
    #expect(state.completed.isEmpty)
    #expect(state.position == 1 && state.total == 3)
    #expect(!state.canGoBack && !state.showsResult && !state.isLastLesson)

    // Replaying an unfinished lesson or stepping back before the first are no-ops.
    state.retry()
    state.next()
    state.back()
    #expect(state.lesson == .layout && state.step == .ready)

    state.practice()
    #expect(state.lesson == .layout && state.step == .practiced)
    #expect(state.completed == [.layout])
    #expect(state.showsResult && !state.canGoBack)
    // Practice is idempotent and retry replays the current lesson without losing completion.
    state.practice()
    state.retry()
    #expect(state.lesson == .layout && state.step == .ready)
    #expect(state.completed == [.layout])
    state.skip()
    state.back()
    #expect(state.lesson == .layout && state.step == .ready)

    state.practice()
    state.next()
    #expect(state.lesson == .translation && state.step == .ready)
    #expect(state.position == 2 && state.canGoBack)

    state.practice()
    #expect(state.completed == [.layout, .translation])
    state.back()
    #expect(state.lesson == .layout && state.step == .practiced)
    state.skip()
    #expect(state.lesson == .translation && state.step == .practiced)

    state.next()
    #expect(state.lesson == .dictation && state.step == .ready)
    #expect(state.isLastLesson)
    state.practice()
    #expect(state.completed == Set(TutorialLesson.allCases))
    state.finish()
    #expect(state.lesson == .dictation && state.step == .finished)
    #expect(state.showsResult && state.canGoBack)
    state.back()
    #expect(state.lesson == .dictation && state.step == .practiced)
    state.finish()

    state.replay()
    #expect(state.lesson == .layout && state.step == .ready)
    #expect(state.completed.isEmpty)

    // Skipping advances without completing; skipping the last lesson finishes the tour.
    state.skip()
    #expect(state.lesson == .translation && state.step == .ready)
    state.skip()
    #expect(state.lesson == .dictation && state.step == .ready)
    state.skip()
    #expect(state.step == .finished)
    #expect(state.completed.isEmpty)

    state.replay()
    state.practice()
    state.next()
    state.practice()
    state.next()
    state.practice()
    state.next()
    #expect(state.step == .finished)
    #expect(state.completed == Set(TutorialLesson.allCases))

    // The view is inert until a sample or button is pressed; building one dispatches nothing.
    _ = TutorialView(state: state)
    #expect(events.isEmpty)
  }
  #expect(events.isEmpty)
}

@Test @MainActor func tutorialShowsConfiguredShortcutsAndMissingBindings() {
  let shortcuts = tutorialTestShortcuts
  #expect(
    shortcuts.hint(for: .layout, language: .thai)
      == TutorialShortcutHint(key: "⌘A", caption: "ปุ่มลัดแก้ข้อความ", isConfigured: true))
  #expect(
    shortcuts.hint(for: .layout, language: .english)
      == TutorialShortcutHint(key: "⌘A", caption: "Fix shortcut", isConfigured: true))
  #expect(
    shortcuts.hint(for: .translation, language: .thai)
      == TutorialShortcutHint(key: "⇧⌘S", caption: "ปุ่มลัดแปลภาษา", isConfigured: true))
  #expect(
    shortcuts.hint(for: .dictation, language: .english)
      == TutorialShortcutHint(key: "Right Option", caption: "Hold to talk", isConfigured: true))
  #expect(
    shortcuts.hint(for: .dictation, language: .thai)
      == TutorialShortcutHint(key: "Option ขวา", caption: "กดค้างเพื่อพูด", isConfigured: true))

  let twice = TutorialShortcuts(
    layout: .unassigned, translation: .unassigned,
    voice: VoiceShortcuts(
      hold: .unassigned, twice: .fn, single: .rightControl, followsHold: false))
  #expect(
    twice.hint(for: .layout, language: .english)
      == TutorialShortcutHint(key: "—", caption: "No shortcut set", isConfigured: false))
  #expect(
    twice.hint(for: .translation, language: .thai)
      == TutorialShortcutHint(key: "—", caption: "ยังไม่ได้ตั้งปุ่มลัด", isConfigured: false))
  #expect(
    twice.hint(for: .dictation, language: .english)
      == TutorialShortcutHint(key: "Fn", caption: "Double-tap to talk", isConfigured: true))

  let single = TutorialShortcuts(
    layout: Shortcut(key: 51, flags: .maskShift),
    translation: Shortcut(key: 28, flags: [.maskControl, .maskAlternate, .maskCommand]),
    voice: VoiceShortcuts(
      hold: .unassigned, twice: .unassigned, single: .rightControl, followsHold: false))
  #expect(twice.keyCodes(for: .layout).isEmpty)
  #expect(twice.keyCodes(for: .dictation) == [63])
  #expect(single.keyCodes(for: .layout) == [56, 51])
  #expect(single.keyCodes(for: .translation) == [59, 58, 55, 28])
  #expect(single.keyCodes(for: .dictation) == [62])
  #expect(
    single.hint(for: .layout, language: .thai)
      == TutorialShortcutHint(key: "⇧⌫", caption: "ปุ่มลัดแก้ข้อความ", isConfigured: true))
  #expect(
    single.hint(for: .translation, language: .english)
      == TutorialShortcutHint(key: "⌃⌥⌘8", caption: "Translate shortcut", isConfigured: true))
  #expect(
    single.hint(for: .dictation, language: .thai)
      == TutorialShortcutHint(key: "Control ขวา", caption: "แตะเพื่อเริ่มหรือจบ", isConfigured: true))

  let unsetVoice = TutorialShortcuts(
    layout: .unassigned, translation: .unassigned,
    voice: VoiceShortcuts(
      hold: .unassigned, twice: .unassigned, single: .unassigned, followsHold: false))
  #expect(
    unsetVoice.hint(for: .dictation, language: .english)
      == TutorialShortcutHint(key: "—", caption: "No shortcut set", isConfigured: false))
}

@Test @MainActor func tutorialRoutesFirstLaunchAndPreservesExistingLaunchBehavior() throws {
  let suite = "Pim.tutorial.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var events = [DiagnosticEvent]()
  let trace = CommandTrace { events.append($0) }
  let model = SettingsModel()
  var trusted = false
  var running = false
  model.readAccess = { trusted ? .allApps : .missing }
  model.inputStatus = { (running, false) }
  model.readScreenAccess = { false }
  model.openSystemSettings = { Issue.record("Unexpected Accessibility settings") }
  model.openScreenSettings = { Issue.record("Unexpected Screen Recording settings") }
  model.requestScreenAccess = { Issue.record("Unexpected Screen Recording request") }
  model.onEnable = {
    Issue.record("A status check must not start input")
    return ""
  }

  CommandTrace.$current.withValue(trace) {
    @MainActor func route(settings: Bool = false) -> Tutorial.Route {
      Tutorial.launchRoute(model: model, requestedSettings: settings, defaults: defaults)
    }

    // First launch without access follows the permission guide, then shows the tutorial once.
    #expect(route() == .permissionSetup(thenTutorial: true))
    #expect(!PermissionSetup.firstLaunch(defaults: defaults))
    #expect(route() == .settings)
    trusted = true
    #expect(route() == .settings)
    running = true
    #expect(route() == .background)
    #expect(route(settings: true) == .settings)

    // First launch with access already granted goes straight to the tutorial.
    for ready in [true, false] {
      defaults.removePersistentDomain(forName: suite)
      trusted = true
      running = ready
      #expect(route() == .tutorial)
      #expect(route() == (ready ? .background : .settings))
    }

    // --settings wins on first launch and consumes the one-shot first-launch decision.
    defaults.removePersistentDomain(forName: suite)
    trusted = true
    running = true
    #expect(route(settings: true) == .settings)
    #expect(route() == .background)

    defaults.removePersistentDomain(forName: suite)
    trusted = false
    running = false
    #expect(route(settings: true) == .settings)
    #expect(route() == .settings)
    #expect(route() == .settings)

    // Returning users keep their existing behavior.
    trusted = true
    running = true
    #expect(route() == .background)
    running = false
    #expect(route() == .settings)
    #expect(route(settings: true) == .settings)

    // Direct routing agrees on first launch even if PermissionSetup.launch ran separately.
    defaults.removePersistentDomain(forName: suite)
    trusted = false
    running = false
    let first = PermissionSetup.firstLaunch(defaults: defaults)
    let launch = PermissionSetup.launch(
      model: model, requestedSettings: false, defaults: defaults)
    #expect(first && launch == .setup)
    #expect(
      Tutorial.route(firstLaunch: first, launch: launch, requestedSettings: false)
        == .permissionSetup(thenTutorial: true))
    #expect(events.isEmpty)
  }
  #expect(events.isEmpty)
}

@Test @MainActor func tutorialPracticeButtonCorrectsTheSampleAndAdvances() async throws {
  launchTestApp()
  let window = Tutorial.makeWindow(rootView: TutorialView())
  defer { window.close() }
  window.makeKeyAndOrderFront(nil)
  let ui = try #require(SettingsAX.application.windows.first { $0.id == "tutorial.window" })
  try await waitForQuickInput {
    ui.find("tutorial.practice") != nil && window.firstResponder is TutorialTextView
  }
  let editor = try #require(window.firstResponder as? NSTextView)
  #expect(editor.string == TutorialMessage.mistyped)
  try #require(ui.find("tutorial.practice")).click(in: window)
  try await waitForQuickInput {
    ui.find("tutorial.next") != nil && editor.string == TutorialMessage.corrected
  }
  try #require(ui.find("tutorial.next")).click(in: window)
  try await waitForQuickInput { ui.find("tutorial.sample.translation") != nil }
  #expect(ui.find("tutorial.practice") != nil && ui.find("tutorial.back") != nil)
}

@Test @MainActor func tutorialRendersEveryLessonForInspection() async throws {
  guard let directory = renderDirectory else { return }
  launchTestApp()
  let states: [(String, TutorialState)] = [
    ("layout-ready", TutorialState(lesson: .layout, step: .ready)),
    ("layout-practiced", TutorialState(lesson: .layout, step: .practiced, completed: [.layout])),
    (
      "translation-ready",
      TutorialState(
        lesson: .translation, step: .ready, completed: [.layout])
    ),
    (
      "translation-practiced",
      TutorialState(
        lesson: .translation, step: .practiced, completed: [.layout, .translation])
    ),
    (
      "dictation-ready",
      TutorialState(
        lesson: .dictation, step: .ready, completed: [.layout, .translation])
    ),
    (
      "dictation-practiced",
      TutorialState(
        lesson: .dictation, step: .practiced,
        completed: Set(TutorialLesson.allCases))
    ),
    (
      "finished",
      TutorialState(lesson: .dictation, step: .finished, completed: Set(TutorialLesson.allCases))
    ),
  ]
  for language in [AppLanguage.thai, .english] {
    let restore = overrideSettingsAppearance(language, mode: .apple)
    defer { restore() }
    for (name, state) in states {
      let window = Tutorial.makeWindow(rootView: TutorialView(state: state))
      NSApp.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
      try await Task.sleep(for: .milliseconds(1150))
      let capture = Process()
      capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      capture.arguments = [
        "-x", "-o", "-l", String(window.windowNumber),
        directory.appendingPathComponent("tutorial-\(language.rawValue)-\(name).png").path,
      ]
      try capture.run()
      capture.waitUntilExit()
      try #require(capture.terminationStatus == 0)
      window.close()
      try await Task.sleep(for: .milliseconds(30))
    }
  }
}

@Test @MainActor func tutorialRestoresPendingPractice() async throws {
  launchTestApp()
  let window = Tutorial.makeWindow(
    rootView: TutorialView(state: TutorialState(shortcuts: tutorialTestShortcuts)))
  defer { window.close() }
  window.makeKeyAndOrderFront(nil)
  let ui = try #require(SettingsAX.application.windows.first { $0.id == "tutorial.window" })
  try await waitForQuickInput {
    window.firstResponder is TutorialTextView && ui.find("tutorial.practice") != nil
  }
  let editor = try #require(window.firstResponder as? TutorialTextView)
  try #require(ui.find("tutorial.key.55")).click(in: window)
  try #require(ui.find("tutorial.key.0")).click(in: window)
  try await waitForQuickInput { ui.find("tutorial.retry") != nil }
  editor.insertText(
    "hello", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  try await waitForQuickInput { ui.find("tutorial.skip") != nil }
  try #require(ui.find("tutorial.skip")).click(in: window)
  try await waitForQuickInput { ui.find("tutorial.sample.translation") != nil }
  try #require(ui.find("tutorial.back")).click(in: window)
  try await waitForQuickInput {
    ui.find("tutorial.sample.layout") != nil && editor.string == "hello"
  }
  #expect(ui.find("tutorial.practice") != nil)
  #expect(ui.find("tutorial.next") == nil)
}

@Test @MainActor func tutorialReturnDoesNotStartDictation() async throws {
  let restore = try overrideTutorialVoiceDefaults(VoicePreferences(enabled: false))
  defer { restore() }
  try #require(!Preferences.voice().enabled)

  launchTestApp()
  let view = TutorialView(
    state: TutorialState(lesson: .dictation, shortcuts: tutorialTestShortcuts))
  let window = Tutorial.makeWindow(rootView: view)
  defer { window.close() }
  window.makeKeyAndOrderFront(nil)
  try await waitForQuickInput { window.firstResponder is TutorialTextView }
  let editor = try #require(window.firstResponder as? TutorialTextView)
  let event = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\r",
      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
  #expect(editor.handle(event))
  #expect(view.live.phase == .idle)
}

@MainActor private final class TutorialSyntheticDecoder: VoiceDecoder {
  var lastSample: Float?
  func append(_ samples: [Float]) { lastSample = samples.last }
  func finish() {}
  func cancel() {}
}

@MainActor private final class TutorialVoiceFeed {
  var captures = 0
  var continuation: VoiceSpeechSession.Audio.Continuation?
}

@MainActor private final class TutorialVoiceCallbacks {
  var list: [@MainActor (VoiceSpeechEvent) -> Void] = []
}

@MainActor private final class TutorialVoiceFixture {
  let live: TutorialLive
  let decoder = TutorialSyntheticDecoder()
  let feed = TutorialVoiceFeed()
  let callbacks = TutorialVoiceCallbacks()

  init() {
    let feed = self.feed
    let callbacks = self.callbacks
    let speech = VoiceSpeechSession(
      capture: { _ in
        let recording = VoiceSpeechSession.Audio.makeStream()
        feed.captures += 1
        feed.continuation = recording.continuation
        return recording
      },
      startDecoder: { [decoder] send in
        callbacks.list.append(send)
        return decoder
      })
    live = TutorialLive(
      speech: speech, record: { _ in }, translate: { _ in throw CancellationError() })
  }

  func listen(count: Int) async throws {
    try await waitForQuickInput {
      self.feed.captures == count && self.callbacks.list.count == count
    }
    let continuation = try #require(feed.continuation)
    continuation.yield([0.1])
    try await waitForQuickInput { self.live.phase == .listening }
  }
}

@MainActor private func overrideTutorialVoiceDefaults(_ voice: VoicePreferences) throws -> () ->
  Void
{
  let defaults = UserDefaults.standard
  let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
  var overrides = arguments
  overrides["voice"] = try JSONEncoder().encode(voice)
  defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
  return { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
}

@MainActor private func makeTutorialShortcutWindow(
  state: TutorialState = TutorialState(
    lesson: .dictation, shortcuts: tutorialTestShortcuts),
  live: TutorialLive
) async throws -> (NSWindow, TutorialTextView, SettingsAX) {
  launchTestApp()
  let window = Tutorial.makeWindow(rootView: TutorialView(state: state, live: live))
  window.makeKeyAndOrderFront(nil)
  try await waitForQuickInput { window.firstResponder is TutorialTextView }
  let editor = try #require(window.firstResponder as? TutorialTextView)
  let ui = try #require(SettingsAX.application.windows.first { $0.id == "tutorial.window" })
  return (window, editor, ui)
}

@MainActor private func sendTutorialShortcut(
  _ flags: NSEvent.ModifierFlags, key: UInt16 = 61, editor: TutorialTextView, in window: NSWindow
) throws {
  let event = try #require(
    NSEvent.keyEvent(
      with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "",
      charactersIgnoringModifiers: "", isARepeat: false, keyCode: key))
  _ = editor.handle(event)
}

@MainActor private func sendTutorialReturn(
  in window: NSWindow, editor: TutorialTextView
) throws {
  let event = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\r",
      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
  if editor.handle(event) { return }
  if window.isKeyWindow {
    editor.keyDown(with: event)
  } else {
    window.sendEvent(event)
  }
}

@MainActor private func sendDisabledVoiceRepeats(
  hold: Bool, editor: TutorialTextView, in window: NSWindow
) async throws {
  for _ in 0..<2 {
    if hold {
      try sendTutorialShortcut(.option, editor: editor, in: window)
      try await Task.sleep(for: .milliseconds(300))
      try sendTutorialShortcut([], editor: editor, in: window)
    } else {
      try sendTutorialShortcut(.option, editor: editor, in: window)
      try sendTutorialShortcut([], editor: editor, in: window)
      try sendTutorialShortcut(.option, editor: editor, in: window)
      try sendTutorialShortcut([], editor: editor, in: window)
    }
    try await Task.sleep(for: .milliseconds(50))
  }
}

@MainActor private func finishTutorialSpeech(
  _ text: String, editor: TutorialTextView, in window: NSWindow, fixture: TutorialVoiceFixture
) async throws {
  try sendTutorialShortcut(.option, editor: editor, in: window)
  try await fixture.listen(count: 1)
  try sendTutorialShortcut([], editor: editor, in: window)
  #expect(fixture.live.phase == .finishing)
  fixture.callbacks.list[0](.partial(text))
  try await waitForQuickInput { editor.string == text }
}

@Test @MainActor func tutorialRightOptionHoldKeepsListeningAcrossSilence() async throws {
  let restore = try overrideTutorialVoiceDefaults(VoicePreferences(enabled: true))
  defer { restore() }
  let fixture = TutorialVoiceFixture()
  let (window, editor, _) = try await makeTutorialShortcutWindow(live: fixture.live)
  defer { window.close() }
  try sendTutorialShortcut(.option, editor: editor, in: window)
  try await fixture.listen(count: 1)
  let input = try #require(fixture.feed.continuation)
  input.yield(Array(repeating: 0, count: 31 * 16_000))
  input.yield([0.2])
  try await waitForQuickInput {
    fixture.live.phase != .listening || fixture.decoder.lastSample == 0.2
  }
  #expect(fixture.live.phase == .listening)
  #expect(fixture.decoder.lastSample == 0.2)
  try sendTutorialShortcut([], editor: editor, in: window)
  #expect(fixture.live.phase == .finishing)
}

@Test @MainActor func tutorialDictationReturnDuringFinishingWaitsForResult() async throws {
  let restore = try overrideTutorialVoiceDefaults(VoicePreferences(enabled: true))
  defer { restore() }
  try #require(Preferences.voice().enabled)
  let fixture = TutorialVoiceFixture()
  let (window, editor, ui) = try await makeTutorialShortcutWindow(live: fixture.live)
  defer { window.close() }

  try await finishTutorialSpeech("hello", editor: editor, in: window, fixture: fixture)

  try sendTutorialReturn(in: window, editor: editor)
  try await Task.sleep(for: .milliseconds(30))
  #expect(fixture.live.phase == .finishing)
  #expect(fixture.live.output == "hello")
  #expect(editor.string == "hello")

  fixture.callbacks.list[0](.final("hello"))
  try await waitForQuickInput {
    fixture.live.phase == .completed && ui.find("tutorial.finish") != nil
  }
  #expect(editor.string == "hello")
  try sendTutorialReturn(in: window, editor: editor)
  try await waitForQuickInput { ui.find("tutorial.finish.title") != nil }
  #expect(fixture.live.phase == .idle)
}

@Test @MainActor func tutorialDictationHoldOnResultKeepsFinishPath() async throws {
  let restore = try overrideTutorialVoiceDefaults(VoicePreferences(enabled: true))
  defer { restore() }
  let fixture = TutorialVoiceFixture()
  let state = TutorialState(
    lesson: .dictation, step: .practiced, completed: Set(TutorialLesson.allCases),
    shortcuts: tutorialTestShortcuts)
  let (window, editor, ui) = try await makeTutorialShortcutWindow(state: state, live: fixture.live)
  defer { window.close() }

  try sendTutorialShortcut(.option, editor: editor, in: window)
  try await Task.sleep(for: .milliseconds(300))
  try sendTutorialShortcut([], editor: editor, in: window)
  try await Task.sleep(for: .milliseconds(30))
  #expect(fixture.callbacks.list.isEmpty && fixture.live.phase == .idle)
  #expect(editor.string.isEmpty)

  try sendTutorialReturn(in: window, editor: editor)
  try await waitForQuickInput { ui.find("tutorial.finish.title") != nil }
  #expect(ui.find("tutorial.practice") == nil)
}

@Test @MainActor func tutorialDisabledVoiceRepeatedShortcutRemainsUsable() async throws {
  let defaults = UserDefaults.standard
  let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
  defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
  var overrides = arguments

  for hold in [true, false] {
    overrides["voice"] = try JSONEncoder().encode(VoicePreferences(enabled: false))
    defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
    try #require(!Preferences.voice().enabled)
    let fixture = TutorialVoiceFixture()
    let (window, editor, _) = try await makeTutorialShortcutWindow(live: fixture.live)
    defer { window.close() }

    try await sendDisabledVoiceRepeats(hold: hold, editor: editor, in: window)
    guard case .failed = fixture.live.phase else {
      Issue.record("Expected disabled Voice failure")
      continue
    }
    #expect(fixture.callbacks.list.isEmpty)
    #expect(editor.string.isEmpty)

    overrides["voice"] = try JSONEncoder().encode(VoicePreferences(enabled: true))
    defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
    try #require(Preferences.voice().enabled)
    if hold {
      try sendTutorialShortcut(.option, editor: editor, in: window)
      try await fixture.listen(count: 1)
      try sendTutorialShortcut([], editor: editor, in: window)
      #expect(fixture.live.phase == .finishing)
    } else {
      try sendTutorialShortcut(.option, editor: editor, in: window)
      try sendTutorialShortcut([], editor: editor, in: window)
      try sendTutorialShortcut(.option, editor: editor, in: window)
      try sendTutorialShortcut([], editor: editor, in: window)
      try await fixture.listen(count: 1)
      #expect(fixture.live.phase == .listening)
    }
  }
}

@Test @MainActor func tutorialDisabledVoiceRepeatedShortcutReturnDoesNotEdit() async throws {
  let restore = try overrideTutorialVoiceDefaults(VoicePreferences(enabled: false))
  defer { restore() }
  try #require(!Preferences.voice().enabled)

  for hold in [true, false] {
    let fixture = TutorialVoiceFixture()
    let (window, editor, _) = try await makeTutorialShortcutWindow(live: fixture.live)
    defer { window.close() }

    try await sendDisabledVoiceRepeats(hold: hold, editor: editor, in: window)
    guard case .failed = fixture.live.phase else {
      Issue.record("Expected disabled Voice failure")
      continue
    }
    try sendTutorialReturn(in: window, editor: editor)
    try await Task.sleep(for: .milliseconds(30))
    if case .failed = fixture.live.phase {
    } else {
      Issue.record("Return cancelled the disabled Voice failure state")
    }
    #expect(editor.string.isEmpty)
  }
}

@Test @MainActor func tutorialFinishingFocusLossKeepsPartialAndResetsShortcut() async throws {
  let restore = try overrideTutorialVoiceDefaults(VoicePreferences(enabled: true))
  defer { restore() }
  let fixture = TutorialVoiceFixture()
  let (window, editor, ui) = try await makeTutorialShortcutWindow(live: fixture.live)
  defer { window.close() }

  try await finishTutorialSpeech("partial", editor: editor, in: window, fixture: fixture)

  window.resignKey()
  try await waitForQuickInput { fixture.live.phase == .idle }
  try await Task.sleep(for: .milliseconds(80))
  #expect(fixture.live.output == nil)
  #expect(editor.string == "partial")

  window.makeKeyAndOrderFront(nil)
  try await waitForQuickInput { ui.find("tutorial.practice") != nil }
  try #require(ui.find("tutorial.practice")).click(in: window)
  try await waitForQuickInput { fixture.callbacks.list.count == 2 }
  fixture.callbacks.list[1](.partial("!"))
  #expect(fixture.live.output == "partial!")
}

@Test @MainActor func tutorialVoiceFailureClearsPartialAndUnlocksShortcut() async throws {
  let restore = try overrideTutorialVoiceDefaults(VoicePreferences(enabled: true))
  defer { restore() }
  let fixture = TutorialVoiceFixture()
  let (window, editor, _) = try await makeTutorialShortcutWindow(live: fixture.live)
  defer { window.close() }

  try await finishTutorialSpeech("partial", editor: editor, in: window, fixture: fixture)

  fixture.callbacks.list[0](.failure(.recognitionFailed))
  try await waitForQuickInput {
    if case .failed = fixture.live.phase { true } else { false }
  }
  #expect(fixture.live.output == nil)
  try await waitForQuickInput { editor.string.isEmpty }

  try sendTutorialReturn(in: window, editor: editor)
  try await Task.sleep(for: .milliseconds(30))
  #expect(editor.string.isEmpty)
  if case .failed = fixture.live.phase {
  } else {
    Issue.record("Return cancelled the voice failure state")
  }

  try sendTutorialShortcut(.option, editor: editor, in: window)
  try await waitForQuickInput { fixture.feed.captures == 2 && fixture.callbacks.list.count == 2 }
}

@Test @MainActor func tutorialRefreshesVoiceShortcutAfterSettings() async throws {
  var voice = VoicePreferences(enabled: true)
  voice.shortcuts = tutorialTestShortcuts.voice
  let restore = try overrideTutorialVoiceDefaults(voice)
  defer { restore() }
  let fixture = TutorialVoiceFixture()
  let (window, editor, ui) = try await makeTutorialShortcutWindow(
    state: TutorialState(lesson: .dictation), live: fixture.live)
  defer { window.close() }
  try #require(ui.find("tutorial.key.61") != nil)
  window.resignKey()
  voice.shortcuts.hold = .rightControl
  voice.shortcuts.twice = .rightControl
  let undoChange = try overrideTutorialVoiceDefaults(voice)
  defer { undoChange() }
  try #require(TutorialShortcuts.load().voice.hold == .rightControl)
  window.becomeKey()
  try sendTutorialShortcut(.option, editor: editor, in: window)
  try await Task.sleep(for: .milliseconds(340))
  #expect(fixture.feed.captures == 0)
  #expect(ui.find("tutorial.key.61") == nil)
  #expect(ui.find("tutorial.key.62") != nil)
  try sendTutorialShortcut([], editor: editor, in: window)
  try sendTutorialShortcut(.control, key: 62, editor: editor, in: window)
  try await waitForQuickInput { fixture.feed.captures == 1 && fixture.live.phase.recording }
  #expect(fixture.feed.captures == 1)
  #expect(fixture.live.phase.recording)
}
