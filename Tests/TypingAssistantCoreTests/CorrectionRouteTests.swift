import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Suite(.serialized) @MainActor struct CorrectionRouteTests {
  private let h = SessionHarness("Draft ")
  private let voice: VoiceSession

  init() { voice = VoiceSession(field: h.field) }

  private func dictate(_ words: String) async throws {
    let id = try #require(voice.begin(engine: .apple))
    await voice.receive(.final(words), for: id)
    try #require(voice.canUndo)
  }

  private func send(_ action: ShortcutAction, line: SuggestionSession? = nil) async -> String {
    switch CorrectionRoute.send(
      action, settings: .init(), bundle: "test.editor", line: line, voice: voice, session: h.session
    )
    {
    case .line:
      await line?.work?.value
      return "line"
    case .voice(let work):
      await work.value
      return "voice"
    case .command(let work):
      await work.value
      return "command"
    }
  }

  @Test func undoTakesTheLastDictationBack() async throws {
    defer { h.close() }
    try await dictate("spoken")
    #expect(await send(.undo) == "voice" && h.text == "Draft ")
    #expect(await send(.undo) == "command" && h.text == "Draft ")
    #expect(h.statuses == [CommandStatus.undone.message, CommandStatus.noUndo.message])
  }

  @Test func aLayoutPressEndsTheUndoOfADictationEvenWhenItChangesNothing() async throws {
    defer { h.close() }
    try await dictate("spoken")
    h.blocked = .lineBelow
    #expect(await send(.layout) == "command")
    h.blocked = nil
    #expect(await send(.undo) == "command" && h.text == "Draft spoken")
    #expect(h.statuses.last == CommandStatus.noUndo.message)
  }

  @Test func theLineOnTheScreenComesBeforeADictation() async throws {
    let desk = PretendDesk()
    defer {
      desk.clear()
      h.close()
    }
    await desk.turnOn()
    await desk.typeWrongWord()
    let line = try #require(desk.labs.session)
    try await dictate("spoken")
    #expect(await send(.layout, line: line) == "line")
    #expect(desk.field.state.withLock { $0.text } == "พรุ่งนี้มี meeting ")
    #expect(await send(.undo, line: line) == "line")
    #expect(desk.field.state.withLock { $0.text } == "พรุ่งนี้มี ทำำะรืเ ")
    #expect(h.text == "Draft spoken")
    #expect(await send(.undo, line: line) == "voice" && h.text == "Draft ")
  }

  @Test(arguments: ["Manual", "Auto"])
  func typingEndsTheUndoOfADictation(mode: String) async throws {
    defer { h.close() }
    try await dictate("spoken")
    MovedOn.typed(
      "a", layout: .english, mode: mode, line: nil, voice: voice, session: h.session)
    #expect(!voice.canUndo)
  }

  @Test func aClickEndsTheUndoOfADictation() async throws {
    defer { h.close() }
    try await dictate("spoken")
    MovedOn.elsewhere(voice: voice, session: h.session)
    #expect(!voice.canUndo)
  }

  /// An app also reports a focus change when nothing moved. Only another field ends the Undo.
  @Test(arguments: [false, true])
  func aReportedFocusChangeAsksWhichFieldItIs(isAnother: Bool) async throws {
    defer { h.close() }
    h.field.insert("l;ylfu")
    #expect(await send(.layout) == "command" && h.text == "Draft สวัสดี")
    try #require(h.commands.hasUndo)
    if isAnother { h.field.origin = UUID() }
    h.session.focusChanged()
    #expect(h.commands.hasUndo != isAnother)
  }

  /// `AccessibilityText` notices another field only when it is asked. Without an Undo nobody else asks.
  @Test func aReportedFocusChangeLooksAtTheFieldAgain() {
    defer { h.close() }
    var looks = 0
    h.field.onContextRead = { looks += 1 }
    h.session.focusChanged()
    #expect(looks > 0)
  }

  /// A dictation looks at its own field. A report about the field of the commands is not for it.
  @Test func aReportedFocusChangeLeavesTheUndoOfADictation() async throws {
    defer { h.close() }
    try await dictate("spoken")
    h.session.focusChanged()
    #expect(await send(.undo) == "voice" && h.text == "Draft ")
  }

  /// Two writers would correct the same word.
  @Test func theOldAutoIsSilentWhereTheLineCorrectsByItself() async throws {
    let desk = PretendDesk()
    defer {
      desk.clear()
      h.close()
    }
    func typeInAuto(beside line: SuggestionSession?) -> Bool {
      MovedOn.elsewhere(voice: voice, session: h.session)
      h.field.insert("l")
      MovedOn.typed(
        "l", layout: .english, mode: "Auto", line: line, voice: voice, session: h.session)
      return h.commands.hasTypingRun
    }
    #expect(typeInAuto(beside: nil))
    await desk.turnOn()
    let suggesting = try #require(desk.labs.session)
    try #require(!suggesting.ownsAuto)
    #expect(typeInAuto(beside: suggesting))
    Preferences.setAutoMode(true, defaults: desk.defaults)
    desk.labs.update()
    try #require(await desk.wait { desk.labs.session?.ownsAuto == true })
    #expect(!typeInAuto(beside: desk.labs.session))
  }
}
