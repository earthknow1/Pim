import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Suite(.serialized) @MainActor struct AcceptedLineTests {
  @Test func onlyTheLastWordOfAOneWayFixChoosesTheKeyboard() throws {
    func target(
      _ languages: [KeyboardLayout], _ tail: String, active: KeyboardLayout,
      before: String = "", after: String = ""
    ) throws -> KeyboardLayout {
      var text = before
      var layouts: [KeyboardLayout?] = Array(repeating: nil, count: before.utf16.count)
      var corrections: [LayoutCorrection] = []
      for source in languages {
        if !text.isEmpty {
          text += " "
          layouts.append(source)
        }
        let range = NSRange(location: text.utf16.count, length: 6)
        text += source == .english ? "l;ylfu" : "สวัสดี"
        layouts += Array(repeating: source, count: 6)
        corrections.append(
          .init(
            range: range, replacement: source == .english ? "สวัสดี" : "l;ylfu", typedIn: source,
            confidence: 1, isCertain: true, reason: "fixture", sentence: range))
      }
      text += tail
      layouts += Array(repeating: active, count: tail.utf16.count)
      let paragraph = SuggestionReader.Paragraph(before: text, after: after, start: 14)
      let caret = text.utf16.count
      text += after
      layouts += Array(repeating: nil, count: after.utf16.count)
      let sentence = NSRange(location: 0, length: text.utf16.count)
      let edit = try #require(
        SentenceEdit(
          .init(text: text, layouts: layouts, activeLayout: active, caret: caret, mode: .suggest),
          .init(
            corrections: corrections, nextLayout: nil, sentence: sentence, activeSentence: sentence),
          paragraph: paragraph, field: UUID(), epoch: 0,
          revision: 1, exceptions: .init()))
      #expect(edit.ranges.count == languages.count && edit.destination == active)
      #expect(edit.reversed(revision: 2, layout: edit.layoutAfterPress).destination == active)
      if languages == [.english, .thai] {
        #expect(edit.visibleSuffix(1)?.layoutAfterPress == .english)
      }
      return edit.layoutAfterPress
    }
    #expect(try target([.english, .english], " !", active: .english) == .thai)
    #expect(try target([.english], " keep", active: .english) == .english)
    #expect(try target([.thai], "", active: .thai) == .english)
    #expect(try target([.english], "", active: .thai) == .thai)
    #expect(try target([.english, .thai], "", active: .thai) == .thai)
    #expect(try target([.thai], " ", active: .thai, before: "พรุ่งนี้มี") == .thai)
    #expect(try target([.thai], "", active: .thai, after: " ตอน") == .english)
    #expect(try target([.thai], "", active: .thai, before: "พรุ่งนี้ 09:30, #2") == .thai)
    #expect(try target([.thai], "", active: .thai, before: "09:30, ๑๒๓") == .english)
    #expect(try target([.thai, .thai], "", active: .thai, before: "มี") == .thai)
    #expect(try target([.thai, .thai], "", active: .thai) == .english)
    #expect(try target([.english], "", active: .english, before: "มี") == .thai)
    #expect(try target([.thai], "", active: .english, before: "มี") == .english)
  }

  @Test(arguments: [true, false]) func englishInsideThaiKeepsThaiThroughUndo(click: Bool)
    async throws
  {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    await desk.typeWrongWord()
    try #require(desk.display.content?.buttons == ["⇧⌫"] && !desk.display.marks.isEmpty)
    if click { desk.display.onPress(0) } else { desk.press(51, .maskShift) }
    try #require(await desk.wait { !desk.acceptances.isEmpty })
    #expect(desk.monitor.editTicket.withLock { $0?.undo == true })
    #expect(desk.field.state.withLock { $0.text == "พรุ่งนี้มี meeting " })
    #expect(desk.layout == .thai)
    #expect(desk.acceptances.map(\.status) == ["lineKept"])
    desk.press(22, [.maskControl, .maskAlternate, .maskCommand])
    try #require(await desk.wait { desk.record.recent.isEmpty })
    #expect(desk.layout == .thai)
    #expect(desk.field.state.withLock { $0.text == "พรุ่งนี้มี ทำำะรืเ " && $0.writes.count == 2 })
  }

  @Test func switchingByHandWithdrawsTheMarkedOffer() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    await desk.typeWrongWord()
    try #require(desk.monitor.editTicket.withLock { $0?.acceptsLayout == true })
    desk.type("", .english)
    #expect(desk.labs.session?.handle(.layout) == false)
    #expect(desk.layout == .english && desk.field.state.withLock { $0.writes.isEmpty })
  }

  private func offer(_ desk: PretendDesk, space: Bool = false) async throws {
    desk.field.edit { $0 = ObservedEditor.textEdit.state }
    await desk.turnOn()
    desk.type(space ? "l;ylfu " : "l;ylfu")
    try #require(await desk.wait { desk.display.word == "สวัสดี" })
    try #require(desk.display.content?.buttons == ["⇧⌫"] && !desk.display.marks.isEmpty)
  }

  @Test(arguments: [false, true]) func onlyThisReaderRemembersAnUnverifiedField(
    typedDuringWrite: Bool
  ) async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    try await offer(desk)
    let monitor = desk.monitor
    let field = desk.field
    if typedDuringWrite {
      // A key has already escaped the tap. A changed revision still forbids a retry or switch.
      field.edit {
        $0.duringWrite = {
          monitor.note(.key(2, shift: false, capsLock: false, isRepeat: false))
          field.type(100)
        }
      }
    } else {
      field.edit { $0.refuses = true }
    }
    desk.press(51, .maskShift)
    try #require(await desk.wait { desk.warnings == 1 && desk.record.status == .listening })
    #expect(desk.acceptances.map(\.status) == ["lineUncertain"])
    #expect(field.state.withLock { $0.text } == (typedDuringWrite ? "สวัสดีd" : "l;ylfu"))
    #expect(field.state.withLock { $0.writes.count } == 1 && desk.layout == .english)
    desk.field.edit { $0 = ObservedEditor.textEdit.state }
    desk.type("l;ylfu")
    try #require(await desk.wait { desk.display.word == "สวัสดี" })
    #expect(desk.display.content?.buttons == [] && !desk.display.marks.isEmpty)
    #expect(desk.monitor.editTicket.withLock { $0 == nil })
    desk.labs.stop()
    try await offer(desk)
  }

  @Test func aCleanPressSwitchesAndTheSecondPressRetiresBothInverses() async throws {
    let h = SessionHarness("l;ylfu")
    let desk = PretendDesk(command: h)
    defer {
      desk.clear()
      h.close()
    }
    try await offer(desk)
    let field = desk.field
    h.field.onContextRead = { [unowned h] in
      h.text = field.state.withLock { $0.text }
      h.range = NSRange(location: 6, length: 0)
    }
    desk.monitor.trackPendingInput(for: h.commands)
    let monitor = desk.monitor
    await Task.detached { Self.send(monitor, key: 51, flags: .maskShift) }.value
    try #require(await desk.wait { !desk.acceptances.isEmpty })
    #expect(desk.layout == .thai && h.commands.hasUndo)
    await Task.detached { Self.send(monitor, key: 51, flags: .maskShift) }.value
    try #require(await desk.wait { field.state.withLock { $0.writes.count == 2 } })
    await desk.settle()
    #expect(field.state.withLock { $0.text } == "l;ylfu")
    #expect(desk.layout == .english && !h.commands.hasUndo)
    #expect(desk.acceptances.map(\.status) == ["lineSwitched"])
    let event = try #require(desk.acceptances.first)
    #expect(event.stage == .command && event.action == "layout" && event.milliseconds != nil)
    let log = DiagnosticLog(directory: desk.folder)
    let now = Date()
    try await log.append(event, now: now)
    let url = desk.folder.appendingPathComponent("output.jsonl")
    try await log.export(to: url, now: now)
    let data = try String(contentsOf: url, encoding: .utf8)
    #expect(data.split(separator: "\n").count == 1 && data.contains("lineSwitched"))
    #expect(!data.contains("l;ylfu") && !data.contains("สวัสดี"))
  }

  /// The press comes before the timer that takes the offer away. It belongs to the line all the
  /// same: nothing is written, and no older Undo may answer it.
  @Test(arguments: [false, true]) func anOfferThatRanOutTakesThePressAndWritesNothing(
    undo: Bool
  ) async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    try await offer(desk)
    if undo {
      desk.press(51, .maskShift)
      try #require(await desk.wait { !desk.acceptances.isEmpty })
    }
    let session = try #require(desk.labs.session)
    let action = undo ? ShortcutAction.undo : .layout
    try #require(desk.monitor.editTicket.withLock { $0?.command(for: action) } != nil)
    let before = desk.field.state.withLock { $0 }
    desk.now += .seconds(60)
    #expect(session.handle(action) && !session.handle(action))
    await session.work?.value
    #expect(desk.field.state.withLock { $0.text == before.text && $0.writes == before.writes })
  }

  @Test(arguments: [true, false]) func rightSwitchesOnlyAfterVerification(stale: Bool) async throws
  {
    let desk = PretendDesk()
    defer { desk.clear() }
    try await offer(desk)
    if stale {
      desk.field.edit { $0.identity += 1 }
      desk.press(51, .maskShift)
    } else {
      desk.display.onPress(0)
    }
    try #require(await desk.wait { !desk.acceptances.isEmpty })
    #expect(desk.acceptances.map(\.status) == [stale ? "lineStale" : "lineSwitched"])
    #expect(desk.field.state.withLock { $0.writes.count } == (stale ? 0 : 1))
    #expect(desk.layout == (stale ? .english : .thai))
  }

  @Test func aHeldShortcutAndANewHeldBackspaceAreDifferentPresses() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    var actions: [ShortcutAction] = []
    desk.monitor.onAction = { actions.append($0) }
    func passes(_ type: CGEventType, _ flags: CGEventFlags = [], repeating: Bool = false) -> Bool {
      let key = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: type == .keyDown)!
      key.flags = flags
      key.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      return desk.monitor.handle(type, key) != nil
    }
    #expect(!passes(.keyDown, .maskShift))
    #expect(!passes(.keyDown, .maskShift, repeating: true))
    #expect(!passes(.keyDown, repeating: true))
    #expect(!passes(.keyUp))
    #expect(passes(.keyDown))
    for _ in 0..<30 { #expect(passes(.keyDown, repeating: true)) }
    #expect(passes(.keyUp))
    await drainInputQueue()
    #expect(actions == [.layout])
  }

  // The app gets each physical key exactly as it came through the tap.
  private nonisolated static func send(
    _ monitor: InputMonitor, key: UInt16, flags: CGEventFlags = [], unit: UInt16? = nil,
    into field: PretendField? = nil
  ) {
    for type in [CGEventType.keyDown, .keyUp] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown)!
      event.flags = flags
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      if let unit { event.keyboardSetUnicodeString(stringLength: 1, unicodeString: [unit]) }
      let passed = monitor.handle(type, event) != nil
      #expect(passed == (field != nil))
      if passed, type == .keyDown, let field {
        var typed: UInt16 = 0
        var length = 0
        event.keyboardGetUnicodeString(
          maxStringLength: 1, actualStringLength: &length, unicodeString: &typed)
        #expect(length == 1)
        field.type(typed)
      }
    }
  }

  @Test(arguments: [false, true]) func aLetterAtZeroCanBeatTheWrite(space: Bool) async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    try await offer(desk, space: space)
    // Both events arrive before the main queue can start the work.
    desk.press(51, .maskShift)
    desk.type("dsk")
    await desk.settle()
    let expected = space ? "l;ylfu dsk" : "l;ylfudsk"
    #expect(desk.field.state.withLock { $0.text == expected && $0.writes.isEmpty })
    #expect(desk.layout == .english && desk.record.recent.isEmpty)
  }

  @Test(arguments: [true, false]) func immediateUndoRestoresABC(dedicated: Bool) async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    try await offer(desk)
    let monitor = desk.monitor
    await Task.detached { Self.send(monitor, key: 51, flags: .maskShift) }.value
    try #require(await desk.wait { monitor.editTicket.withLock { $0?.undo == true } })
    #expect(desk.layout == .thai && desk.field.state.withLock { $0.text } == "สวัสดี")
    await Task.detached {
      if dedicated {
        Self.send(monitor, key: 22, flags: [.maskControl, .maskAlternate, .maskCommand])
      } else {
        Self.send(monitor, key: 51, flags: .maskShift)
      }
    }.value
    try #require(await desk.wait { desk.record.recent.isEmpty })
    #expect(desk.layout == .english)
    #expect(
      desk.field.state.withLock { $0.text == "l;ylfu" && $0.caret == 6 && $0.writes.count == 2 })
  }

  @Test(arguments: [false, true]) func lettersAt20ms(space: Bool) async throws {
    try await letters(after: 20, space: space)
  }
  @Test(arguments: [false, true]) func lettersAt50ms(space: Bool) async throws {
    try await letters(after: 50, space: space)
  }
  @Test(arguments: [false, true]) func lettersAt100ms(space: Bool) async throws {
    try await letters(after: 100, space: space)
  }

  @Test(arguments: [150, 1_000]) func laterLetters(_ ms: Int) async throws {
    try await letters(after: ms, space: false)
  }

  private func letters(after ms: Int, space: Bool) async throws {
    let h = SessionHarness("")
    let desk = PretendDesk(command: h)
    defer {
      desk.clear()
      h.close()
    }
    try await offer(desk, space: space)
    let field = desk.field
    let monitor = desk.monitor
    // The command and suggestion readers see the same field up to the dedicated Undo.
    let mirror = { [unowned h] in
      let state = field.state.withLock { $0 }
      h.text = state.text
      h.range = NSRange(location: state.caret, length: 0)
    }
    h.field.onContextRead = mirror
    monitor.trackPendingInput(for: h.commands)
    monitor.onTyping = { [unowned h] in
      h.session.typed($0, layout: $1, mode: $2, asynchronous: true)
    }
    var actions: [ShortcutAction] = []
    monitor.onAction = { actions.append($0) }
    await Task.detached {
      let start = ContinuousClock.now
      Self.send(monitor, key: 51, flags: .maskShift)
      for (index, key) in [UInt16(2), 1, 40].enumerated() {
        let offset = ms + 40 * index
        try? await Task.sleep(until: start + .milliseconds(offset))
        let layout = await desk.layout
        Self.send(monitor, key: key, unit: testKeyTable.unit(key, layout: layout), into: field)
      }
    }.value
    await desk.settle()
    let gap = space ? " " : ""
    mirror()
    h.field.onContextRead = {}
    #expect(desk.acceptances.map(\.status) == ["lineSwitched"])
    #expect(actions.isEmpty && desk.warnings == 0, "after \(ms) ms")
    #expect(h.text == "สวัสดี" + gap + "กหา")
    #expect(h.range == NSRange(location: 9 + gap.count, length: 0))
    #expect(field.state.withLock { $0.writes } == [NSRange(location: 0, length: 6)])
    #expect(desk.layout == .thai)
    #expect(h.commands.hasUndo)
    await Task.detached {
      Self.send(monitor, key: 22, flags: [.maskControl, .maskAlternate, .maskCommand])
    }.value
    await drainInputQueue()
    #expect(actions == [.undo])
    for action in actions { await h.perform(action) }
    #expect(h.text == "l;ylfu" + gap + "กหา")
    #expect(h.range == NSRange(location: 9 + gap.count, length: 0))
    #expect(h.keyboard == KeyboardLayout.english.rawValue && !h.commands.hasUndo)
  }
}
