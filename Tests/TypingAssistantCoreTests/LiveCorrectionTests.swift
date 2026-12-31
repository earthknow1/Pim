import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor @Suite(.serialized) struct LiveCorrectionTests {
  @Test func suggestionWaitsForAWordAndGrowsWithTheSentence() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.type("l;yl")
    await desk.settle()
    #expect(desk.display.content == nil)
    #expect(desk.monitor.editTicket.withLock { $0 == nil })
    desk.type("fu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    desk.type("8iy[ ;yoouhwxwsoc]h;")
    // The timer fires before the main queue delivers the key count for the new batch.
    desk.labs.session?.tick()
    #expect(
      await desk.wait {
        desk.display.content?.pieces.map(\.text).joined() == "สวัสดีครับ วันนี้ไปไหนแล้ว"
      })
  }

  @Test(arguments: [false, true]) func rightReplacesOnceEvenWithoutBounds(web: Bool) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.handlesLinks = web
    desk.record.setWebEditors(web)
    desk.field.edit {
      $0.isWeb = web
      $0.missingBounds = web
    }
    await desk.turnOn()
    desk.type("l;ylfu l;ylfu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    desk.display.onPress(0)
    desk.display.onPress(0)
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    #expect(desk.field.state.withLock { $0.text == "สวัสดี สวัสดี" && $0.writes.count == 1 })
    #expect(
      desk.record.recent.map(\.word)
        == Array(
          repeating: .init(typed: "l;ylfu", replacement: "สวัสดี"), count: 2))
    #expect(desk.labs.session?.handle(.undo) == true)
    #expect(await desk.wait { desk.record.recent.isEmpty })
    #expect(desk.field.state.withLock { $0.text == "l;ylfu l;ylfu" })
  }

  @Test func rightWaitsForReadbackAndKeepsOnlyTheChangedWordInMemory() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    await desk.typeWrongWord()
    desk.field.edit { $0.refuses = true }
    desk.display.onPress(0)
    #expect(await desk.waitDuringJob { desk.field.state.withLock { $0.writes.count == 1 } })
    #expect(desk.record.recent.isEmpty && desk.display.content == nil)
    #expect(desk.record.counts["Notepad"]?.right == 0)
    desk.field.edit { $0.text = "พรุ่งนี้มี meeting " }
    #expect(await desk.wait { !desk.record.recent.isEmpty })
    #expect(desk.record.counts["Notepad"]?.right == 1)
    #expect(desk.field.state.withLock { $0.writes.count == 1 })
    #expect(desk.record.recent.first?.word == .init(typed: "ทำำะรืเ", replacement: "meeting"))
    #expect(LabsRecord(defaults: desk.defaults, folder: desk.folder).recent.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: desk.folder.path))
    desk.record.clearRecent()
    #expect(desk.record.recent.isEmpty)
  }

  @Test(arguments: ["secret", "focus", "typing", "refused", "window"])
  func rightCannotRecordAStaleOrRefusedEdit(_ change: String) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    switch change {
    case "secret": desk.field.edit { $0.isProtected = true }
    case "focus": desk.field.edit { $0.identity += 1 }
    case "typing": desk.type("x")
    case "refused": desk.field.edit { $0.refuses = true }
    default: break
    }
    desk.display.onPress(0)
    if change == "window" { desk.focusMoved.withLock { $0 }?() }
    await desk.settle()
    #expect(desk.field.state.withLock { $0.writes.count == (change == "refused" ? 1 : 0) })
    #expect(desk.record.recent.isEmpty)
    #expect(desk.record.counts["Notepad"]?.right == 0)
  }

  @Test func longTypingKeepsRecentMarksAndLimitsTheHistory() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.type(String(repeating: "l;ylfu ", count: 38) + "l;ylfu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    desk.press(51, .maskShift)
    #expect(await desk.wait { desk.record.recent.count == 20 })
    #expect(
      desk.field.state.withLock {
        $0.writes.count == 1 && ($0.writes.first?.length ?? 0) <= 256
          && $0.text.hasPrefix("l;ylfu ") && $0.text.hasSuffix("สวัสดี")
      })
    #expect(desk.labs.session?.handle(.undo) == true)
    #expect(await desk.wait { desk.record.recent.isEmpty })
  }

  @Test func rightOnlyReplacesTheVisibleWordsOfALongSentence() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    let run = String(repeating: "l;ylfu ", count: 10) + "l;ylfu"
    desk.type(run)
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    let content = try #require(desk.display.content)
    let visible = content.pieces.filter(\.isNew).count
    #expect(visible > 1 && visible < 11)
    desk.display.onPress(0)
    #expect(await desk.wait { desk.record.recent.count == visible })
    let expected =
      String(repeating: "l;ylfu ", count: 11 - visible)
      + Array(repeating: "สวัสดี", count: visible).joined(separator: " ")
    #expect(desk.field.state.withLock { $0.text } == expected)
  }

  @Test(arguments: [false, true]) func t3ComposerShowsThaiGreeting(missingBounds: Bool) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.handlesLinks = true
    desk.record.setWebEditors(true)
    desk.field.edit {
      $0.isWeb = true
      $0.missingBounds = missingBounds
    }
    await desk.turnOn()
    desk.type("ly;lfu8iy[")
    #expect(await desk.wait { desk.display.word != nil })
    if missingBounds {
      #expect(desk.display.marks.isEmpty)
      #expect(desk.monitor.editTicket.withLock { $0 == nil })
      desk.field.edit { $0.isProtected = true }
      #expect(await desk.wait { desk.display.content == nil })
    }
  }

  @Test func webEditorRequiresOptInAndKeepsShortcutWithoutWriter() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.handlesLinks = true
    desk.field.edit {
      $0.isWeb = true
      $0.canReplace = false
    }
    desk.record.setOn(true)
    desk.labs.update()
    #expect(await desk.wait { desk.record.status == .closedField })
    desk.record.setWebEditors(true)
    desk.labs.update()
    #expect(await desk.wait { desk.record.status == .listening })
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    #expect(desk.monitor.editTicket.withLock { $0 == nil })
    #expect(desk.labs.session?.handle(.layout) == false)
    #expect(desk.field.state.withLock { $0.writes.isEmpty })
    desk.record.setWebEditors(false)
    desk.labs.update()
    #expect(await desk.wait { desk.record.status == .closedField && desk.display.content == nil })
    #expect(!desk.record.webEditors)
  }

  @Test(arguments: [false, true]) func autoChangesLayoutBeforeSpaceAndUndoesOnce(web: Bool) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.handlesLinks = web
    desk.field.edit { $0.isWeb = web }
    desk.record.setWebEditors(web)
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.labs.update()
    #expect(await desk.wait { desk.labs.session?.ownsAuto == true })
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.layout == .thai })
    #expect(desk.field.state.withLock { $0.text } == "สวัสดี")
    #expect(desk.display.content == nil)
    #expect(desk.record.recent.first?.word == .init(typed: "l;ylfu", replacement: "สวัสดี"))
    desk.press(51, .maskShift)
    #expect(await desk.wait { desk.layout == .english })
    #expect(desk.record.recent.isEmpty)
    await desk.settle()
    #expect(desk.field.state.withLock { $0.text } == "l;ylfu")
    #expect(desk.field.state.withLock { $0.writes.count } == 2)
  }

  @Test(arguments: [false, true]) func acceptEveryMarkAndUndoAsOneEdit(web: Bool) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.handlesLinks = web
    desk.field.edit { $0.isWeb = web }
    desk.record.setWebEditors(web)
    await desk.turnOn()
    desk.type("l;ylfu l;ylfu")
    #expect(await desk.wait { desk.display.marks.count == 2 })
    #expect(desk.field.state.withLock { $0.writes.isEmpty })
    desk.press(51, .maskShift)
    #expect(await desk.wait { desk.field.state.withLock { $0.text } == "สวัสดี สวัสดี" })
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    #expect(desk.labs.session?.handle(.undo) == true)
    #expect(await desk.wait { desk.field.state.withLock { $0.text } == "l;ylfu l;ylfu" })
    #expect(desk.field.state.withLock { $0.writes.count } == 2)
    #expect(desk.labs.session?.handle(.layout) == false)
  }

  @Test(arguments: ["focus", "secure", "selection", "text", "composition", "key", "refusal"])
  func staleOfferNeverFallsThroughToAnotherWriter(_ change: String) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    switch change {
    case "focus": desk.field.edit { $0.identity += 1 }
    case "secure": desk.field.edit { $0.isProtected = true }
    case "selection": desk.field.edit { $0.selected = 1 }
    case "text": desk.field.edit { $0.text = "abcdef" }
    case "composition": desk.field.edit { $0.hasKeyboard = false }
    case "refusal": desk.field.edit { $0.refuses = true }
    default: break
    }
    desk.press(51, .maskShift)
    if change == "key" { desk.type("x") }
    await desk.settle()
    #expect(desk.field.state.withLock { $0.writes.count } == (change == "refusal" ? 1 : 0))
    #expect(desk.layout == .english)
    #expect(desk.monitor.editTicket.withLock { $0?.undo } != true)
  }

  @Test func exceptionsAndManualOverridesLeaveTypingAlone() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.defaults.set(["added": ["l;ylfu"]], forKey: "layoutExceptions")
    await desk.turnOn()
    desk.type("l;ylfu")
    await desk.settle()
    #expect(desk.display.content == nil)
    #expect(desk.labs.session?.handle(.layout) == false)
    Preferences.setAppMode(.manual, for: "test.notepad", defaults: desk.defaults)
    desk.labs.update()
    #expect(await desk.wait { desk.record.status == .closedField })
    desk.type("l;ylfu")
    #expect(desk.letters == 0)
  }

  @Test func switchingToBrowserChromeReleasesTheShortcutAndReturningRestoresIt() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0 != nil } })
    desk.record.setWebEditors(true)
    desk.handlesLinks = true
    desk.front = (1_000_001, "Browser")
    desk.monitor.activateApp(enabled: true, bundle: "test.browser")
    #expect(await desk.wait { desk.record.status == .closedField && desk.display.content == nil })
    var actions: [ShortcutAction] = []
    desk.monitor.onAction = { actions.append($0) }
    desk.press(51, .maskShift)
    #expect(await desk.wait { actions == [.layout] })
    #expect(desk.field.state.withLock { $0.writes.isEmpty })
    desk.field.edit {
      $0.text = ""
      $0.caret = 0
      $0.identity += 1
      $0.isWeb = true
    }
    desk.focusMoved.withLock { $0 }?()
    #expect(await desk.wait { desk.record.status == .listening })
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0 != nil } })
  }

  @Test func noOfferRoutesTheShortcutToTheNormalCommand() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    var actions: [ShortcutAction] = []
    desk.monitor.onAction = { actions.append($0) }
    desk.press(51, .maskShift)
    #expect(await desk.wait { actions == [.layout] })
    #expect(desk.field.state.withLock { $0.writes.isEmpty })
  }

  @Test func appAutoUsesOnlyWritableNativeFields() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    Preferences.setAppMode(.auto, for: "test.notepad", defaults: desk.defaults)
    desk.field.edit { $0.canReplace = false }
    desk.labs.update()
    #expect(await desk.wait { desk.record.status == .closedField })
    #expect(desk.labs.session?.ownsAuto == false)
    desk.type("l;ylfu")
    await desk.settle()
    #expect(desk.field.state.withLock { $0.writes.isEmpty && $0.texts.isEmpty })
    desk.field.edit {
      $0.canReplace = true
      $0.text = ""
      $0.caret = 0
    }
    desk.monitor.note(.interruption)
    #expect(await desk.wait { desk.labs.session?.ownsAuto == true })
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.layout == .thai })
    #expect(desk.field.state.withLock { $0.writes.count } == 1)
  }

  @Test func aLaterKeyCancelsUndoWithoutLosingTheKey() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    desk.press(51, .maskShift)
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    #expect(desk.layout == .thai)
    desk.type("ป")
    await desk.settle()
    #expect(desk.labs.session?.handle(.undo) == false)
    #expect(desk.field.state.withLock { $0.text } == "สวัสดีป")
  }

  @Test func aKeyInsideTheWriteSurvivesWithoutRetryOrLayoutSwitch() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.labs.update()
    #expect(await desk.wait { desk.labs.session?.ownsAuto == true })
    let field = desk.field
    let monitor = desk.monitor
    field.edit {
      $0.duringWrite = {
        monitor.note(.key(7, shift: false, capsLock: false, isRepeat: false))
        field.type(120)
      }
    }
    desk.type("l;ylfu")
    #expect(await desk.wait { field.state.withLock { !$0.writes.isEmpty } })
    await desk.settle()
    #expect(field.state.withLock { $0.text } == "สวัสดีx")
    #expect(field.state.withLock { $0.writes.count } == 1)
    #expect(desk.layout == .english)
    #expect(desk.labs.session?.handle(.undo) == false)
  }

  @Test func utf16RangesPreserveBothSidesAndRefuseChangedUndo() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.field.edit {
      $0.text = "🙂 \n🙂 "
      $0.caret = 7
    }
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    desk.press(51, .maskShift)
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    #expect(desk.field.state.withLock { $0.writes } == [NSRange(location: 7, length: 6)])
    #expect(desk.field.state.withLock { $0.text } == "🙂 \n🙂 สวัสดี")
    desk.field.edit { $0.text = "🙂 \n🙃 สวัสดี" }
    desk.press(51, .maskShift)
    await desk.settle()
    #expect(desk.field.state.withLock { $0.writes.count } == 1)
    #expect(desk.field.state.withLock { $0.text } == "🙂 \n🙃 สวัสดี")
  }

  /// Sends physical keys corresponding to `englishKeys` and inserts what the current layout types.
  private func pressPhysical(_ englishKeys: String, at desk: PretendDesk) {
    for unit in englishKeys.utf16 {
      let key = (0..<UInt16(128)).lazy.flatMap { [($0, false), ($0, true)] }
        .first { testKeyTable.unit($0.0, shift: $0.1, layout: .english) == unit }
      guard let key else {
        Issue.record("no key types \(unit)")
        continue
      }
      desk.press(key.0, key.1 ? .maskShift : [])
      let shown = testKeyTable.unit(key.0, shift: key.1, layout: desk.layout)
      desk.field.type(shown)
    }
  }

  /// After how many keys of `keys` the shipped engine changes the layout in Auto. The engine's data
  /// decides that, so the tests ask it.
  private func keysUntilAuto(_ keys: String) async throws -> Int {
    let engine = try #require(LayoutEngine.shipped())
    for count in 1...keys.utf16.count {
      let answer = await engine.analyze(
        LayoutQuestion(
          text: start(keys, count), layouts: Array(repeating: .english, count: count),
          activeLayout: .english, mode: .auto))
      if answer?.corrections.isEmpty == false { return count }
    }
    throw NoCorrection()
  }
  private struct NoCorrection: Error {}
  private func start(_ text: String, _ count: Int) -> String {
    String(decoding: Array(text.utf16.prefix(count)), as: UTF16.self)
  }

  @Test(arguments: ["arrives", "dropped", "focus"])
  func oneKeyLateFieldRetriesBoundedlyAndPreservesGuards(_ outcome: String) async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    let count = try await keysUntilAuto("l;ylfu")
    let (before, typed) = (start("l;ylfu", count - 1), start("l;ylfu", count))
    let last = try #require(typed.utf16.last)
    let key = try #require(
      (0..<UInt16(128)).first { testKeyTable.unit($0, layout: .english) == last })
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.labs.update()
    #expect(await desk.wait { desk.labs.session?.ownsAuto == true })
    desk.type(before)
    #expect(await desk.wait { desk.record.status == .nothingWrong })
    #expect(desk.letters == count - 1)

    // The event tap sees the last key before the field shows it.
    let reads = desk.field.state.withLock { $0.texts.count }
    desk.press(key)
    desk.labs.session?.tick()
    #expect(await desk.wait { desk.field.state.withLock { $0.texts.count > reads } })
    #expect(desk.field.state.withLock { $0.writes.isEmpty })
    #expect(desk.monitor.keyHistory.withLock { $0?.steps.count == 1 })
    switch outcome {
    case "arrives":
      desk.field.type(last)
      let thai = start("สวัสดี", count)
      #expect(await desk.wait { desk.layout == .thai })
      #expect(desk.field.state.withLock { $0.text == thai && $0.writes.count == 1 })
    case "dropped":
      #expect(await desk.wait { desk.letters == 0 })
      #expect(desk.field.state.withLock { $0.writes.isEmpty && $0.text == before })
    default:
      desk.focusMoved.withLock { $0 }?()
      desk.field.type(last)
      await desk.settle()
      #expect(desk.field.state.withLock { $0.writes.isEmpty && $0.text == typed })
    }
  }

  @Test(arguments: [
    ("l;ylfu l;ylfu", "l;ylfu\u{A0}l;ylfu", "สวัสดี\u{A0}สวัสดี", false),
    ("it's l;ylfu", "it’s l;ylfu", "it’s สวัสดี", false),
    ("it's l;ylfu ", "it’s l;ylfu\u{A0}", "it’s สวัสดี\u{A0}", true),
  ])
  func editorPunctuationSurvivesApplyAndUndo(
    typed: String, shown: String, corrected: String, auto: Bool
  ) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    if auto {
      Preferences.setAutoMode(true, defaults: desk.defaults)
      desk.labs.update()
      #expect(await desk.wait { desk.labs.session?.ownsAuto == true })
    } else {
      await desk.turnOn()
    }
    desk.type(typed)
    desk.field.edit { $0.text = shown }
    if !auto {
      #expect(await desk.wait { desk.display.word != nil })
      desk.display.onPress(0)
    }
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    #expect(desk.field.state.withLock { $0.text == corrected })
    #expect(desk.labs.session?.handle(.undo) == true)
    #expect(await desk.wait { desk.field.state.withLock { $0.text == shown } })
  }

  @Test func aWordTypedAgainAfterRightIsANewSuggestion() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    for count in 1...2 {
      desk.type("l;ylfu", .english)
      #expect(await desk.wait { desk.display.word == "สวัสดี" })
      desk.display.onPress(0)
      #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
      #expect(desk.layout == .thai)
      #expect(desk.record.counts == ["Notepad": .init(shown: count, right: count)])
      desk.delete(6)
      #expect(desk.field.state.withLock { $0.text.isEmpty })
      #expect(await desk.wait { desk.monitor.editTicket.withLock { $0 == nil } })
    }
  }

  @Test func aSpellingFixInFrontKeepsTheCountOfARepeat() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.record.setOn(true)
    await desk.turnOnSpelling()
    desk.type("อนุญาติแล้ว พรุ่งนี้มี ทำำะรืเ ทำำะรืเ ", .thai)
    #expect(
      await desk.wait { desk.display.marks.count == 2 && desk.spelling.words == ["อนุญาติ"] })
    #expect(desk.record.counts == ["Notepad": .init(shown: 1)])

    let row = try #require(desk.spelling.rows.first)
    desk.spelling.onAction(row.id, .apply)
    #expect(await desk.wait { desk.field.state.withLock { $0.text.hasPrefix("อนุญาตแล้ว ") } })
    await desk.settle()
    #expect(await desk.wait { desk.display.marks.count == 2 })
    #expect(desk.record.counts == ["Notepad": .init(shown: 1)])
    #expect(desk.field.state.withLock { $0.writes.count == 1 })
  }

  @Test func aTimerCheckCannotExpireAnUndoWaitingForTheWriter() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.record.setOn(true)
    await desk.turnOnSpelling()
    desk.type("l;ylfu")
    #expect(await desk.wait { desk.display.word == "สวัสดี" })
    desk.press(51, .maskShift)
    #expect(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    await desk.settle()
    let session = try #require(desk.labs.session)
    #expect(session.handle(.undo))
    // The command has consumed the ticket, but the queued edit has not run yet.
    session.tick()
    #expect(await desk.wait { desk.record.recent.isEmpty })
    #expect(desk.field.state.withLock { $0.text == "l;ylfu" && $0.writes.count == 2 })
  }

  @Test(arguments: [false, true])
  func webAutoWaitsForTheRestOfAFastWordBeforeWriting(focusMoved: Bool) async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    let count = try await keysUntilAuto("l;ylfu")
    let (shown, rest) = (start("l;ylfu", count), [UInt16(37), 41, 16, 37, 3, 32].dropFirst(count))
    desk.handlesLinks = true
    desk.record.setWebEditors(true)
    desk.field.edit { $0.isWeb = true }
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.labs.update()
    #expect(await desk.wait { desk.labs.session?.ownsAuto == true })
    let (field, monitor) = (desk.field, desk.monitor)
    // Chrome may acknowledge these letters just as the next one reaches the editor.
    desk.nextPause.withLock { waiting in
      waiting = { time in
        #expect(time >= .milliseconds(45) && time <= .milliseconds(180))
        #expect(field.state.withLock { $0.writes.isEmpty })
        if focusMoved {
          field.edit { $0.identity += 1 }
          monitor.note(.interruption)
          return
        }
        for key in rest {
          monitor.note(.key(key, shift: false, capsLock: false, isRepeat: false))
          field.type(testKeyTable.unit(key, layout: .english))
        }
      }
    }
    desk.type(shown)
    if focusMoved {
      #expect(await desk.wait { field.state.withLock { $0.identity == 1 } })
      await desk.settle()
      #expect(desk.layout == .english)
      #expect(field.state.withLock { $0.text == shown && $0.writes.isEmpty })
    } else {
      #expect(await desk.wait { desk.layout == .thai })
      #expect(field.state.withLock { $0.text == "สวัสดี" && $0.writes.count == 1 })
    }
    #expect(desk.warnings == 0)
  }

  @Test func autoKeepsNewKeysThatArriveWhileCheckingAPrefix() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.labs.update()
    #expect(await desk.wait { desk.labs.session?.ownsAuto == true })
    let (field, monitor) = (desk.field, desk.monitor)
    field.edit {
      $0.beforeWriteCheck = {
        // "fu" reaches the event tap while the reader is still checking "gik l;yl".
        for key: UInt16 in [3, 32] {
          monitor.note(.key(key, shift: false, capsLock: false, isRepeat: false))
          field.type(testKeyTable.unit(key, layout: .english))
        }
      }
    }
    pressPhysical("gik l;yl", at: desk)
    #expect(await desk.wait { desk.layout == .thai })
    #expect(field.state.withLock { $0.text == "เรา สวัสดี" && $0.writes.count == 1 })
    #expect(desk.warnings == 0)
  }

  // MARK: Return

  /// "meet" on the Thai keyboard, which Auto leaves alone while the word can still go on.
  private func deskWithAnOpenWord(web: Bool = false) async -> PretendDesk {
    let desk = PretendDesk()
    desk.handlesLinks = web
    desk.field.edit { $0.isWeb = web }
    desk.record.setWebEditors(web)
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.labs.update()
    #expect(await desk.wait { desk.labs.session?.ownsAuto == true })
    desk.type("ทำำะ", .thai)
    #expect(await desk.wait { desk.monitor.returnTicket.withLock { $0 != nil } })
    #expect(desk.field.state.withLock { $0.text == "ทำำะ" && $0.writes.isEmpty })
    return desk
  }

  @Test(arguments: [false, true]) func autoFixesTheLastWordBeforeReturnSendsIt(web: Bool) async {
    let desk = await deskWithAnOpenWord(web: web)
    defer { desk.clear() }
    #expect(await desk.pressReturn().sent == "meet")
    #expect(desk.field.state.withLock { $0.writes.count } == 1)
    #expect(desk.record.recent.first?.word == .init(typed: "ทำำะ", replacement: "meet"))
    // The next Return has nothing to wait for.
    #expect(desk.monitor.returnTicket.withLock { $0 == nil })
    #expect(await desk.wait { desk.letters == 0 })
  }

  /// A key after the check, a shortcut with Return, or a word that is right.
  @Test(arguments: ["key", "command", "right"])
  func returnWithoutAFixPassesAtOnce(_ what: String) async {
    let desk = await deskWithAnOpenWord()
    defer { desk.clear() }
    var asked = false
    desk.monitor.onReturn = { _, done in
      asked = true
      done()
    }
    var flags: CGEventFlags = []
    switch what {
    case "key":
      // The tap has the key, and main has not looked at the text again.
      desk.press(0)
      desk.field.type("ฟ".utf16.first!)
    case "command": flags = .maskCommand
    default:
      desk.type(" สวัสดี")
      #expect(await desk.wait { desk.monitor.returnTicket.withLock { $0 == nil } })
    }
    let text = desk.field.state.withLock { $0.text }
    #expect(await desk.pressReturn(flags).sent == text)
    await desk.settle()
    #expect(!asked && desk.field.state.withLock { $0.text == text })
  }

  /// The person pressed Return, so it goes on whatever happens to the fix.
  @Test(arguments: ["refused", "stuck"]) func returnNeverWaitsForLong(_ trouble: String) async {
    let desk = await deskWithAnOpenWord()
    defer { desk.clear() }
    if trouble == "refused" {
      desk.field.edit { $0.refuses = true }
    } else {
      desk.monitor.onReturn = { _, _ in }
    }
    let (sent, waited) = await desk.pressReturn()
    #expect(sent == "ทำำะ")
    #expect(waited < .milliseconds(750), "macOS turns off a tap that takes a second")
    await desk.settle()
    #expect(desk.record.recent.isEmpty)
  }

  @Test(arguments: [false, true])
  func autoCorrectsConfidentPrefixAndSwitchesMidTyping(undo: Bool) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.labs.update()
    #expect(await desk.wait { desk.labs.session?.ownsAuto == true })

    // Split typing: "gik l;yl" corrects and switches to Thai before "fu" arrives.
    pressPhysical("gik l;yl", at: desk)
    #expect(await desk.wait { desk.layout == .thai })
    #expect(desk.field.state.withLock { $0.text == "เรา สวัส" && $0.writes.count == 1 })
    if undo {
      desk.press(51, .maskShift)
      #expect(await desk.wait { desk.layout == .english })
      #expect(desk.field.state.withLock { $0.text == "gik l;yl" && $0.writes.count == 2 })
    } else {
      pressPhysical("fu", at: desk)
      await desk.settle()
      #expect(desk.field.state.withLock { $0.text == "เรา สวัสดี" && $0.writes.count == 1 })
      #expect(desk.layout == .thai)
    }
  }
}
