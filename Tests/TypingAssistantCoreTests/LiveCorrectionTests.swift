import Foundation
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
    #expect(await desk.wait { desk.field.state.withLock { $0.writes.count == 1 } })
    #expect(desk.record.recent.isEmpty)
    desk.field.edit { $0.text = "พรุ่งนี้มี meeting " }
    #expect(await desk.wait { !desk.record.recent.isEmpty })
    #expect(desk.field.state.withLock { $0.writes.count == 1 })
    #expect(desk.record.recent.first?.word == .init(typed: "ทำำะรืเ", replacement: "meeting"))
    #expect(LabsRecord(defaults: desk.defaults, folder: desk.folder).recent.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: desk.folder.path))
    desk.record.clearRecent()
    #expect(desk.record.recent.isEmpty)
  }

  @Test(arguments: ["secret", "focus", "typing", "refused"])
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
    default: desk.field.edit { $0.refuses = true }
    }
    desk.display.onPress(0)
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
    desk.type("x")
    await desk.settle()
    #expect(desk.labs.session?.handle(.undo) == false)
    #expect(desk.field.state.withLock { $0.text } == "สวัสดีx")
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
}
