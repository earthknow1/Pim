import AppKit
import Carbon
import Testing
import os

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor private final class Handoff {
  private(set) var input: InputMonitor!
  var keyboard: String? = KeyboardLayout.english.rawValue
  private(set) var actions: [ShortcutAction] = []
  private(set) var voice: [VoiceInputAction] = []
  private(set) var typed: [String] = []
  private(set) var sentences: [UUID] = []
  private(set) var invalidations = 0
  private(set) var changes = 0
  private var now = ContinuousClock.now

  init() {
    input = InputMonitor(
      secureInputEnabled: { false }, isOwnAppFrontmost: { false },
      voiceShortcuts: { VoiceShortcuts() }, readCapsLock: { false },
      keyboardID: { [weak self] in self?.keyboard }, restoreCapsLock: { _ in },
      keyTable: testKeyTable)
    input.onAction = { [weak self] in self?.actions.append($0) }
    input.onVoice = { [weak self] in self?.voice.append($0) }
    input.onTyping = { [weak self] text, _, _ in self?.typed.append(text) }
    input.onSentenceCommand = { [weak self] in self?.sentences.append($0) }
    input.onInvalidate = { [weak self] in self?.invalidations += 1 }
    input.onPimKeyboardChange = { [weak self] in self?.changes += 1 }
  }

  func select(_ id: String) {
    keyboard = id
    input.keyboardChanged()
  }

  @discardableResult func send(
    _ type: CGEventType, _ key: CGKeyCode, _ flags: CGEventFlags = [], after time: Int = 40
  ) -> Bool {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type != .keyUp)!
    event.flags = flags
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    now += .milliseconds(time)
    return input.handle(type, event, now: now) != nil
  }

  func whileBusy(
    _ key: CGKeyCode, _ flags: CGEventFlags, release: Bool = true, milliseconds: Int = 20,
    target: Int64 = 0, monitor: InputMonitor? = nil
  ) -> [Bool] {
    let passed = OSAllocatedUnfairLock(initialState: [Bool]())
    let done = DispatchSemaphore(value: 0)
    let deadline = DispatchTime.now() + .milliseconds(milliseconds)
    Thread.detachNewThread { [input = monitor ?? input!] in
      for type in [CGEventType.keyDown, .keyUp] {
        if type == .keyUp && !release { break }
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown)!
        event.flags = flags
        event.setIntegerValueField(.eventTargetUnixProcessID, value: target)
        let reachesApp = input.handle(type, event) != nil
        passed.withLock { $0.append(reachesApp) }
      }
      done.signal()
    }
    done.wait()
    _ = DispatchSemaphore(value: 0).wait(timeout: deadline)
    return passed.withLock { $0 }
  }

  func press(_ key: CGKeyCode, _ flags: CGEventFlags = []) -> Bool {
    let down = send(.keyDown, key, flags)
    let up = send(.keyUp, key, flags)
    #expect(down == up, "a press must not be split")
    return down
  }
  func pressLayout() -> Bool { press(51, .maskShift) }
  func pressUndo() -> Bool { press(22, [.maskControl, .maskAlternate, .maskCommand]) }
  func pressTranslate() -> Bool { press(28, [.maskControl, .maskAlternate, .maskCommand]) }

  func openHistory() {
    input.keyHistory.withLock { [now] history in
      history?.note(.layout(.english), at: now)
      guard let generation = history?.generation else { return }
      _ = history?.open(since: generation)
    }
  }
  var letters: Int? { input.keyHistory.withLock { $0?.count } }
}

@Suite(.serialized) @MainActor struct PimKeyboardHandoffTests {
  private let abc = KeyboardLayout.english.rawValue
  private let thai = KeyboardLayout.thai.rawValue
  private let pim = Keyboard.pimInputSourceID

  @Test func missingMenuInformationCannotConfirmRemoval() throws {
    let unavailable = Keyboard.$listSources.withValue(
      { _, _ in [] }, operation: { Keyboard.inputMenuStatus() })
    #expect(unavailable == .unavailable)
    let regular = try #require(
      Keyboard.listSources([kTISPropertyInputSourceID as String: abc] as CFDictionary, true).first)
    let removed = Keyboard.$listSources.withValue(
      { filter, includeDisabled in
        #expect(!includeDisabled)
        let fields = filter as? [String: String]
        #expect(
          fields?[kTISPropertyInputSourceCategory as String] == kTISCategoryKeyboardInputSource
            as String)
        return [regular]
      }, operation: { Keyboard.inputMenuStatus() })
    #expect(removed == .disabled)
  }

  @Test func selectedKeyboardTakesPrecedenceOverThePreviousLayout() throws {
    // Stand in for the selected registration with the system's selected source.
    // Avoid enabling or switching a real keyboard in this test.
    let current = try #require(TISCopyCurrentKeyboardInputSource()?.takeRetainedValue())
    let oldID = Keyboard.currentID == thai ? abc : thai
    let old = try #require(
      Keyboard.listSources([kTISPropertyInputSourceID as String: oldID] as CFDictionary, true).first
    )
    let registered = Keyboard.$listSources.withValue(
      { filter, includeDisabled in
        guard includeDisabled, let fields = filter as? [String: String],
          fields[kTISPropertyInputSourceID as String] == Keyboard.pimInputSourceID
        else { return [] }
        return [current]
      }, operation: { Keyboard.currentID(reported: old) })
    #expect(registered == pim)
  }

  @Test func aConfirmedLayoutDoesNotRequireARegistrationScan() throws {
    let current = try #require(Keyboard.currentID)
    let result = Keyboard.$listSources.withValue(
      { _, _ in
        Issue.record("Scanned other sources despite a confirmed selection")
        return []
      }, operation: { Keyboard.currentID })
    #expect(result == current)
  }

  private func defaultShortcuts() -> @MainActor () -> Void {
    let keys = ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" }
    let restore = preserveDefaults(keys + featureKeys)
    for key in keys { UserDefaults.standard.removeObject(forKey: key) }
    Preferences.setVoice(VoicePreferences())
    turnOn(.ai)
    return restore
  }

  @Test func pimKeyboardGetsLayoutUndoAndLettersAndGivesThemBack() async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()

    #expect(!desk.pressLayout() && !desk.pressUndo())
    #expect(desk.press(0))
    await drainInputQueue()
    #expect(desk.actions == [.layout, .undo] && desk.typed.count == 1)

    desk.select(pim)
    #expect(desk.pressLayout() && desk.pressUndo())
    #expect(desk.press(0) && desk.press(1))
    await drainInputQueue()
    #expect(desk.actions == [.layout, .undo] && desk.typed.count == 1)

    desk.select(thai)
    #expect(!desk.pressLayout() && !desk.pressUndo())
    #expect(desk.press(0))
    await drainInputQueue()
    #expect(desk.actions == [.layout, .undo, .layout, .undo] && desk.typed.count == 2)
  }

  @Test func otherCommandsAndVoiceWorkBesidePimKeyboard() async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    desk.send(.flagsChanged, 63, .maskSecondaryFn)
    desk.send(.flagsChanged, 63)
    desk.send(.flagsChanged, 63, .maskSecondaryFn)
    desk.send(.flagsChanged, 63)
    await drainInputQueue()
    #expect(desk.voice == [.start])

    desk.select(pim)
    await drainInputQueue()
    #expect(desk.voice == [.start] && desk.input.voiceIsActive, "dictation goes on")
    desk.input.resetVoice()

    #expect(!desk.pressTranslate())
    await drainInputQueue()
    #expect(desk.actions == [.translation])
  }

  @Test func theFirstShortcutBeforeNotificationHasOneOwner() async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    desk.keyboard = pim
    #expect(desk.pressLayout())
    #expect(desk.pressUndo())
    await drainInputQueue()
    #expect(desk.actions.isEmpty)
    desk.keyboard = abc
    #expect(!desk.pressLayout())
    await drainInputQueue()
    #expect(desk.actions == [.layout])
    desk.keyboard = nil
    #expect(desk.pressLayout())
    await drainInputQueue()
    #expect(desk.actions == [.layout])
  }

  @Test(arguments: ["same", "word", "field", "app", "typing", "twice", "undo", "offer"])
  func aBusyShortcutAsksForAnotherPress(_ order: String) async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    let h = SessionHarness("A wmp")
    defer { h.close() }
    desk.input.onBusyNotice = h.session.setBusyNotice
    let undo: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    desk.openHistory()
    let revision = desk.input.keyHistory.withLock { $0?.revision } ?? -1
    let ticket = InputMonitor.EditTicket(
      revision: revision, undo: false, acceptsLayout: true, spellingUndoID: nil)
    if order == "offer" { desk.input.editTicket.withLock { $0 = ticket } }

    #expect(desk.whileBusy(51, .maskShift) == [false, false])
    switch order {
    case "app", "field", "word":
      if order == "app" { desk.input.activateApp(enabled: true, bundle: "test.B") }
      if order != "word" { h.field.origin = UUID() }
      h.text = order == "app" ? "B l;ylfu" : "A l;ylfu"
      h.range = NSRange(location: 8, length: 0)
    case "typing":
      #expect(desk.press(49) && desk.press(0))
      h.field.insert(" a")
    case "twice": #expect(desk.whileBusy(51, .maskShift) == [false, false])
    case "undo": #expect(desk.whileBusy(22, undo) == [false, false])
    default: break
    }
    let text = h.text
    let caret = h.range
    await drainInputQueue()
    for action in desk.actions { await h.perform(action) }
    #expect(h.text == text && h.range == caret && h.keyboard == abc)
    #expect(desk.actions.isEmpty && desk.sentences.isEmpty)
    let stale = order == "app" || order == "typing"
    let count = order == "twice" || order == "undo" ? 2 : 1
    #expect(h.seenNotices == Array(repeating: S.busyShortcut.s, count: stale ? 0 : count))

    if order == "typing" { h.range = NSRange(location: 5, length: 0) }
    #expect(!desk.pressLayout())
    await drainInputQueue()
    #expect(h.notice == nil)
    if order == "offer" {
      #expect(desk.sentences == [ticket.id] && desk.actions.isEmpty)
    } else {
      #expect(desk.actions == [.layout])
      for action in desk.actions { await h.perform(action) }
      let expected = text.replacingOccurrences(of: "wmp", with: "ไทย")
        .replacingOccurrences(of: "l;ylfu", with: "สวัสดี")
      #expect(h.text == expected && h.keyboard == thai)
    }
  }

  @Test(arguments: ["undo", "warning", "newWarning", "lateActivation", "letter"])
  func busyNoticeBelongsToOnePress(_ order: String) async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    let h = SessionHarness("A wmp")
    defer { h.close() }
    desk.input.onBusyNotice = h.session.setBusyNotice
    let warning = CommandStatus.unverified.message
    if order == "warning" { h.session.showNotice(warning) }
    let target: Int64 = order == "lateActivation" ? 999_980 : 0
    #expect(desk.whileBusy(51, .maskShift, target: target) == [false, false])
    await drainInputQueue()
    if order == "lateActivation" {
      #expect(h.seenNotices.isEmpty)
      return
    }
    if order == "warning" {
      #expect(h.seenNotices == [warning] && h.notice == warning)
      return
    }
    #expect(h.notice == S.busyShortcut.s)
    if order == "letter" {
      h.session.typed("a", layout: .english, mode: "Manual")
      #expect(h.notice == nil)
      return
    }
    if order == "newWarning" { h.session.showNotice(warning) }
    #expect(!desk.pressUndo())
    await drainInputQueue()
    #expect(desk.actions == [.undo])
    #expect(h.notice == (order == "newWarning" ? warning : nil))
  }

  @Test(arguments: ["layout", "refused", "undo", "offer", "alone"], [false, true])
  func aSecondPressNeverAsksToUndoTheFirst(_ first: String, late: Bool) async throws {
    let restore = defaultShortcuts()
    defer { restore() }
    let h = SessionHarness("l;ylfu")
    let desk = Handoff()
    defer { h.close() }
    if first == "undo" { await h.perform(.layout) }
    if first == "refused" { h.blocked = .lineBelow }
    let line = first == "offer" ? PretendDesk(command: h) : nil
    defer { line?.clear() }
    let monitor = line?.monitor ?? desk.input!
    var deliver: (() -> Void)?
    func secondPress() {
      monitor.onBusyNotice = { press in
        deliver = { h.session.setBusyNotice(press) }
        if !late { deliver?() }
      }
      #expect(desk.whileBusy(51, .maskShift, monitor: monitor) == [false, false])
    }

    if let line {
      line.field.edit { $0 = ObservedEditor.textEdit.state }
      await line.turnOn()
      line.type("l;ylfu")
      try #require(await line.wait { line.display.word == "สวัสดี" })
      try #require(monitor.editTicket.withLock { $0 != nil })
      let accept = monitor.onSentenceCommand
      monitor.onSentenceCommand = { id in
        accept(id)
        secondPress()
      }
      line.press(51, .maskShift)
      try #require(await line.wait { !line.acceptances.isEmpty })
      #expect(line.acceptances.map(\.status) == ["lineSwitched"])
      #expect(line.field.state.withLock { $0.text == "สวัสดี" && $0.writes.count == 1 })
    } else if first == "alone" {
      secondPress()
    } else {
      h.prepareTarget = {
        secondPress()
        await drainInputQueue()
        #expect(h.notice != S.busyShortcut.s)
      }
      await h.perform(first == "undo" ? .undo : .layout)
    }
    await drainInputQueue()
    try #require(deliver != nil)
    if late { deliver?() }
    #expect(h.seenNotices.contains(S.busyShortcut.s) == (first == "alone"))
    #expect((h.notice == S.busyShortcut.s) == (first == "alone"))
    if first == "refused" { #expect(h.notice == CommandStatus.lineBelow.message) }
    if first == "layout" { #expect(h.text == "สวัสดี" && h.commands.canRepeatLayout) }
    if first == "undo" {
      #expect(h.text == "l;ylfu" && h.statuses.last == CommandStatus.undone.message)
    }
    h.prepareTarget = {}
    monitor.onBusyNotice = { _ in }
    monitor.onSentenceCommand = { _ in }
  }

  @Test func aLineThatStopsBeforeItsWriteStillEndsItsEdit() async throws {
    let restore = defaultShortcuts()
    defer { restore() }
    let h = SessionHarness("l;ylfu")
    let line = PretendDesk(command: h)
    defer {
      line.clear()
      h.close()
    }
    line.field.edit { $0 = ObservedEditor.textEdit.state }
    await line.turnOn()
    line.type("l;ylfu")
    try #require(await line.wait { line.display.word == "สวัสดี" })
    // Nobody else may keep the session here: it has to live until its work is over.
    #expect(line.labs.session?.handle(.layout) == true)
    let work = line.labs.session?.work
    line.labs.stop()
    h.session.setBusyNotice(.now)
    #expect(h.notice == nil)
    await work?.value
    h.session.setBusyNotice(.now)
    #expect(h.notice == S.busyShortcut.s)
    #expect(line.field.state.withLock { $0.text == "l;ylfu" && $0.writes.isEmpty })
  }

  /// An edit that hangs must not hide for good that a press did nothing.
  @Test func anEditExplainsABusyShortcutForFiveSeconds() async {
    let h = SessionHarness("l;ylfu")
    defer { h.close() }
    var seen: [Int] = []
    // The edit begins between these two moments, so neither press depends on the speed of the test.
    let before = ContinuousClock.now
    h.prepareTarget = { [unowned h] in
      for press in [
        before.advanced(by: .seconds(5) - .nanoseconds(1)), .now.advanced(by: .seconds(5)),
      ] {
        h.session.setBusyNotice(press)
        seen.append(h.seenNotices.count { $0 == S.busyShortcut.s })
      }
    }
    await h.perform(.layout)
    #expect(seen == [0, 1])
    #expect(h.text == "สวัสดี")
  }

  @Test(arguments: [ShortcutAction.layout, .undo])
  func aCompletedEditClearsAVisibleRetry(_ action: ShortcutAction) async {
    let h = SessionHarness("l;ylfu")
    defer { h.close() }
    if action == .undo { await h.perform(.layout) }
    h.field.replacementDelay = .milliseconds(5)
    h.field.onReplacement = { [unowned h] in h.session.showNotice(S.busyShortcut.s, .busy) }
    await h.perform(action)
    #expect(h.seenNotices.contains(S.busyShortcut.s))
    #expect(h.notice != S.busyShortcut.s)
    #expect(h.text == (action == .undo ? "l;ylfu" : "สวัสดี"))
  }

  @Test func aBusyShortcutKeepsItsReleaseEvenInAnExcludedApp() async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    #expect(desk.whileBusy(51, .maskShift, release: false) == [false])
    desk.input.activateApp(enabled: false, bundle: "test.off")
    let repeated = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true)!
    repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(desk.input.handle(.keyDown, repeated) == nil)
    #expect(!desk.send(.keyUp, 51))
    #expect(desk.press(51))
    #expect(desk.whileBusy(51, .maskShift) == [true, true])
    desk.input.activateApp(enabled: true, bundle: "test.on")
    #expect(desk.whileBusy(51, []) == [true, true])
    desk.input.paused = true
    #expect(desk.whileBusy(51, .maskShift) == [true, true])
    desk.input.paused = false
    desk.select(pim)
    #expect(desk.whileBusy(51, .maskShift) == [true, true])
    await drainInputQueue()
    #expect(desk.actions.isEmpty)
  }

  @Test func aLetterOfPimKeyboardStillCountsAsInput() async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    desk.select(pim)
    await drainInputQueue()
    let before = desk.invalidations
    #expect(desk.press(0))
    #expect(desk.input.hasPendingKeyOrClick)
    await drainInputQueue()
    #expect(desk.invalidations == before + 1 && desk.typed.isEmpty)
    #expect(!desk.input.hasPendingInput)
  }

  @Test(arguments: [false, true])
  func aWaitingShortcutDoesNotReachTheTextOfPimKeyboard(isNotified: Bool) async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    desk.openHistory()
    let revision = desk.input.keyHistory.withLock { $0?.revision } ?? -1
    let ticket = InputMonitor.EditTicket(
      revision: revision, undo: false, acceptsLayout: true, spellingUndoID: nil)
    desk.input.editTicket.withLock { $0 = ticket }
    #expect(!desk.pressLayout() && !desk.pressUndo() && !desk.pressTranslate())
    // The notification of macOS can come later than the shortcut.
    if isNotified { desk.select(pim) } else { desk.keyboard = pim }
    await drainInputQueue()
    #expect(desk.sentences.isEmpty && desk.actions == [.translation])
    #expect(desk.changes == 1)
    #expect(desk.pressLayout())
  }

  @Test func theOfferedCorrectionStillRunsWithoutPimKeyboard() async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    desk.openHistory()
    let revision = desk.input.keyHistory.withLock { $0?.revision } ?? -1
    let ticket = InputMonitor.EditTicket(
      revision: revision, undo: false, acceptsLayout: true, spellingUndoID: nil)
    desk.input.editTicket.withLock { $0 = ticket }
    #expect(!desk.pressLayout())
    desk.select(thai)
    await drainInputQueue()
    #expect(desk.sentences == [ticket.id] && desk.actions.isEmpty)
  }

  @Test func aLetterThatWaitsIsNotReadAsAnotherLayout() async {
    let desk = Handoff()
    #expect(desk.press(0))
    desk.select(pim)
    await drainInputQueue()
    #expect(desk.typed.isEmpty && desk.input.pendingTypingUnits == 0)
  }

  @Test func onlyPimKeyboardEndsTheTextBeingTyped() async {
    let desk = Handoff()
    desk.openHistory()
    #expect(desk.press(0) && desk.press(1))
    #expect(desk.letters == 2)
    for id in [thai, abc, "com.apple.keylayout.French", abc] { desk.select(id) }
    #expect(desk.letters == 2 && desk.changes == 0)

    desk.select(pim)
    #expect(desk.letters == 0 && desk.changes == 1)
    desk.select(pim)
    #expect(desk.press(0) && desk.letters == 0 && desk.changes == 1)

    desk.select(abc)
    #expect(desk.changes == 2)
    desk.openHistory()
    #expect(desk.press(0) && desk.letters == 1)
  }

  /// An app switch reads the keyboard too, and its notification can come first.
  @Test func anAppSwitchFindsPimKeyboardByItself() async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    desk.keyboard = pim
    desk.input.activateApp(enabled: true, bundle: "test.editor")
    #expect(desk.changes == 1 && desk.pressLayout())
    desk.input.keyboardChanged()
    #expect(desk.changes == 1)
  }

  @Test func aHeldShortcutKeepsItsReleaseThroughTheSwitch() async {
    let restore = defaultShortcuts()
    defer { restore() }
    let desk = Handoff()
    #expect(!desk.send(.keyDown, 51, .maskShift))
    desk.select(pim)
    #expect(!desk.send(.keyUp, 51, .maskShift), "the app never got the press")
    #expect(desk.pressLayout())
  }

  @Test func aWaitingAccentDoesNotSurviveTheSwitch() async {
    let desk = Handoff()
    #expect(desk.press(14, .maskAlternate))
    await drainInputQueue()
    desk.select(pim)
    desk.select(abc)
    #expect(desk.press(0))
    await drainInputQueue()
    #expect(desk.typed.count == 1)
  }

  @Test func capsLockAsLayoutWorksAtOnceAfterPimKeyboard() async throws {
    let restore = preserveDefaults(["shortcut.layout", "voice"])
    defer { restore() }
    Preferences.setVoice(VoicePreferences())
    try #require(Preferences.save(Shortcut(key: 57, flags: .maskShift), for: .layout))
    let desk = Handoff()
    // The lock goes on, and the switch comes before macOS has put it back.
    #expect(!desk.send(.flagsChanged, 57, [.maskShift, .maskAlphaShift]))
    await drainInputQueue()
    #expect(desk.actions == [.layout])
    desk.select(pim)
    #expect(desk.send(.flagsChanged, 57, .maskShift), "Caps Lock belongs to Pim Keyboard now")
    desk.select(abc)
    #expect(!desk.send(.flagsChanged, 57, [.maskShift, .maskAlphaShift], after: 400))
    await drainInputQueue()
    #expect(desk.actions == [.layout, .layout])
  }
}
