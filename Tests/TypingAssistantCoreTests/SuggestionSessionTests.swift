import AppKit
import Testing
import os

@testable import TypingAssistant
@testable import TypingAssistantCore

@Suite(.serialized) @MainActor struct SuggestionSessionTests {
  @Test func showsTheWordAtARestAndChangesNothing() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.type("พรุ่งนี้มี ", .thai)
    desk.type("ทำำะรืเ ")
    await desk.settle()
    #expect(desk.display.content == nil, "the hands have not rested yet")
    desk.rest()
    #expect(await desk.wait { desk.display.word != nil })
    let content = try #require(desk.display.content)
    #expect(content.pieces.last == .init("meeting", isNew: true))
    #expect(content.note == "Shows only" && content.buttons == ["Right", "Wrong"])
    // The word stands at 11 in rows of 20 points, and the line beside it, never on it.
    #expect(desk.display.marks == [CGRect(x: 193, y: 105, width: 56, height: 20)])
    let spot = try #require(desk.display.spot)
    #expect(spot.box.minY >= 125 && spot.box.height >= 26)
    #expect(desk.monitor.suggestionBox == spot.box)
    #expect(desk.record.status == .shown)
    #expect(desk.record.counts == ["Notepad": .init(shown: 1)])
    // The field still holds what the keys gave.
    #expect(desk.field.state.withLock { $0.text } == "พรุ่งนี้มี ทำำะรืเ ")
    // The same word at the next rest is no second suggestion.
    desk.type("ตอนบ่าย")
    desk.rest()
    await desk.settle()
    #expect(desk.display.word == "meeting")
    #expect(desk.record.counts == ["Notepad": .init(shown: 1)])
  }

  @Test func theLineGoesWithTheTextAndWithItsWord() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    await desk.typeWrongWord()
    // On and on into the next row, where the first place of the line was.
    for _ in 0..<12 {
      desk.type("ตอนบ่าย")
      await desk.settle()
      guard let spot = desk.display.spot else { continue }
      let count = desk.field.state.withLock { $0.text.utf16.count }
      let rows = (0...(count / PretendField.row)).map {
        CGRect(x: 105, y: 105 + CGFloat($0) * 20, width: 400, height: 20)
      }
      let used =
        rows.dropLast() + [
          CGRect(
            x: 105, y: rows[rows.count - 1].minY, width: CGFloat(count % PretendField.row) * 8 + 2,
            height: 20)
        ]
      #expect(!used.contains { SuggestionPlacement.meets($0, spot.box) }, "\(count) \(spot)")
    }
    // Back to the word, and into it.
    let word = 11 + 7
    let count = desk.field.state.withLock { $0.caret }
    if desk.display.content == nil {
      desk.rest()
      #expect(await desk.wait { desk.display.word != nil })
    }
    desk.delete(count - word)
    await desk.settle()
    #expect(desk.display.word == "meeting")
    desk.delete()
    #expect(await desk.wait { desk.display.content == nil && desk.monitor.suggestionBox == nil })
  }

  @Test func theLineStepsAsideForAScroll() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    await desk.typeWrongWord()
    let first = desk.display.spot
    desk.field.edit { $0.scrolled = -40 }
    desk.scroll()
    #expect(await desk.wait { desk.display.content == nil && desk.monitor.suggestionBox == nil })
    #expect(desk.letters == 19, "a scroll moves no caret")
    desk.rest()
    #expect(await desk.wait { desk.display.word != nil })
    #expect(desk.display.spot?.box.minY == first.map { $0.box.minY + 40 })
    // Something else moves the text, and nobody says so.
    desk.field.edit { $0.scrolled = 0 }
    #expect(await desk.wait { desk.display.content == nil })
    desk.rest()
    #expect(await desk.wait { desk.display.spot == first })
    #expect(desk.record.counts == ["Notepad": .init(shown: 1)])
  }

  @Test func aChangeThatNobodyTypedEndsTheSuggestion() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    await desk.typeWrongWord()
    // Pim's own fix with ⇧⌫, a completion, or a colleague in the same document.
    desk.field.edit { $0.text = $0.text.replacingOccurrences(of: "ทำำะรืเ", with: "meeting") }
    #expect(await desk.wait { desk.display.content == nil && desk.letters == 0 })
    desk.rest()
    await desk.settle()
    #expect(desk.display.content == nil)
  }

  // MARK: The answers

  @Test func rightAndWrongAreOnlyCounted() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    await desk.typeWrongWord()
    desk.display.onPress(0)
    #expect(await desk.wait { desk.display.content == nil })
    #expect(desk.record.counts == ["Notepad": .init(shown: 1, right: 1)])
    desk.type("ตอน")
    desk.rest()
    await desk.settle()
    #expect(desk.display.content == nil, "it has its answer")

    // A person who decided against keeping words is not asked again.
    desk.record.setKeepsWords(false)
    desk.press(36)
    await desk.wait { desk.record.status == .listening }
    desk.field.edit { ($0.text, $0.caret) = ("", 0) }
    await desk.typeWrongWord()
    desk.display.onPress(1)
    #expect(await desk.wait { desk.display.content == nil })
    #expect(desk.record.counts == ["Notepad": .init(shown: 2, right: 1, wrong: 1)])
    #expect(!FileManager.default.fileExists(atPath: desk.folder.path))
  }

  @Test func wordsAreKeptOnlyAfterAClearYes() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    await desk.typeWrongWord()
    desk.display.onPress(1)
    #expect(desk.display.content == .question && desk.record.keepsWords == nil)
    #expect(!FileManager.default.fileExists(atPath: desk.folder.path), "nobody has said yes")
    // The question stays while somebody types on, and an interruption means no answer.
    desk.type("ตอน")
    desk.rest()
    await desk.settle()
    #expect(desk.display.content == .question)
    desk.press(36)
    #expect(await desk.wait { desk.display.content == nil })
    #expect(desk.record.keepsWords == nil)
    #expect(!FileManager.default.fileExists(atPath: desk.folder.path))

    await desk.wait { desk.record.status == .listening }
    desk.field.edit { ($0.text, $0.caret) = ("", 0) }
    await desk.typeWrongWord()
    desk.display.onPress(1)
    #expect(desk.display.content == .question)
    desk.display.onPress(0)
    #expect(desk.record.keepsWords == true && desk.record.hasFile)
    let text = try String(contentsOf: desk.record.file, encoding: .utf8)
    #expect(
      text.hasSuffix("  Notepad  ทำำะรืเ  →  meeting\n") && text.split(separator: "\n").count == 1)
    // Only the two words, and nothing else of the sentence.
    #expect(!text.contains("พรุ่งนี้"))
    // What is in the defaults are numbers.
    let saved = try #require(desk.defaults.dictionary(forKey: LabsRecord.countsKey))
    #expect(saved as? [String: [Int]] == ["Notepad": [2, 0, 2]])
  }

  // MARK: What ends everything

  @Test(arguments: [
    "click", "return", "shortcut", "app", "own app", "secure input", "lock", "sleep", "user",
    "pause", "focus", "off",
  ])
  func forgetsEverythingAt(_ reason: String) async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    await desk.typeWrongWord()
    let session = try #require(desk.labs.session)
    #expect(session.holdsText && desk.letters == 19)
    // Whatever comes now, the next field is one that nobody may read.
    desk.field.edit {
      $0.subrole = "AXSecureTextField"
      $0.identity += 1
      $0.texts = []
    }
    switch reason {
    case "click": desk.mouse(.leftMouseDown, at: CGPoint(x: 600, y: 600))
    case "return": desk.press(36)
    case "shortcut": desk.press(8, .maskCommand)
    case "app": desk.monitor.activateApp(enabled: true, bundle: "another.app")
    case "own app":
      desk.front = nil
      desk.monitor.refreshState()
    case "secure input": desk.secure.withLock { $0 = true }
    case "lock": session.setAway("lock", true)
    case "sleep": session.setAway("sleep", true)
    case "user": session.setAway("session", true)
    case "pause": desk.monitor.paused = true
    case "focus": desk.monitor.note(.interruption)
    default:
      desk.record.setOn(false)
      desk.labs.update()
    }
    #expect(
      await desk.wait {
        !session.holdsText && desk.display.content == nil && desk.letters <= 0
          && desk.monitor.suggestionBox == nil
      })
    // And nothing comes back while that lasts.
    desk.type("ทำำะรืเ ")
    desk.rest()
    await desk.settle()
    #expect(desk.letters <= 0 && desk.display.content == nil && !session.holdsText)
    #expect(desk.field.state.withLock { $0.texts.isEmpty }, "nobody read the new field")
    #expect(!FileManager.default.fileExists(atPath: desk.folder.path))
  }

  @Test func comesBackAfterTheScreenIsUnlocked() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    let session = try #require(desk.labs.session)
    session.setAway("sleep", true)
    session.setAway("lock", true)
    session.setAway("sleep", false)
    await desk.settle()
    desk.type("ก", .thai)
    #expect(desk.letters == 0 && desk.record.status == .waiting, "still locked")
    session.setAway("lock", false)
    #expect(await desk.wait { desk.record.status == .listening })
    desk.type("ก")
    #expect(desk.letters == 1)
  }

  // MARK: Fields that Labs never reads

  @Test(arguments: [
    "secure", "unclear", "protected", "web", "button", "label", "hint", "thai label", "silent",
    "terminal",
  ])
  func neverNotesAKeyIn(_ kind: String) async {
    let desk = PretendDesk()
    defer { desk.clear() }
    desk.field.edit { state in
      switch kind {
      case "secure": state.subrole = "AXSecureTextField"
      case "unclear": state.hidesSubrole = true
      case "protected": state.isProtected = true
      case "web": state.isWeb = true
      case "button": state.role = "AXButton"
      case "label": state.names[.label] = "Current Password"
      case "hint": state.names[.hint] = "6-digit PIN"
      case "thai label": state.names[.title] = "รหัสผ่าน"
      case "silent": state.isSilent = true
      default: break
      }
    }
    if kind == "terminal" { desk.front = nil }
    desk.record.setOn(true)
    desk.labs.update()
    await desk.wait { desk.labs.session != nil }
    await desk.settle()
    desk.type("พรุ่งนี้มี ", .thai)
    desk.type("ทำำะรืเ ")
    #expect(desk.letters == 0)
    desk.rest()
    await desk.settle()
    #expect(desk.letters == 0 && desk.display.content == nil && desk.record.counts.isEmpty)
    #expect(desk.field.state.withLock { $0.texts.isEmpty })
  }

  @Test func readsNothingWhenTheFieldTurnsSecretInTheMeantime() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    desk.type("พรุ่งนี้มี ", .thai)
    desk.type("ทำำะรืเ ")
    // A field can hide its text at any moment, without a word to anybody.
    desk.field.edit { $0.subrole = "AXSecureTextField" }
    desk.rest()
    #expect(await desk.wait { desk.letters == 0 })
    await desk.settle()
    #expect(desk.display.content == nil && desk.field.state.withLock { $0.texts.isEmpty })
  }

  @Test func aLateAnswerAboutAFieldOpensNothing() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    // The look and the next click cross.
    let generation = desk.monitor.keyHistory.withLock { $0?.generation } ?? 0
    desk.monitor.note(.interruption)
    #expect(desk.monitor.keyHistory.withLock { $0?.open(since: generation) } == false)
  }

  // MARK: The switch is off

  @Test func offMeansThatNothingIsThere() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    var news = 0
    desk.monitor.onKeyNews = { _ in news += 1 }
    desk.labs.update()
    #expect(!desk.record.isOn, "off unless somebody turns it on")
    desk.type("พรุ่งนี้มี ", .thai)
    desk.type("ทำำะรืเ ")
    desk.mouse(.leftMouseDown, at: .zero)
    desk.scroll()
    desk.press(36)
    desk.rest()
    await desk.settle()
    #expect(desk.labs.session == nil && desk.made.isEmpty && news == 0)
    #expect(desk.monitor.keyHistory.withLock { $0 == nil })
    #expect(desk.field.state.withLock { $0.asked.isEmpty })
    #expect(desk.record.status == .off && desk.record.counts.isEmpty)
    #expect(desk.defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("labs") })
    #expect(!FileManager.default.fileExists(atPath: desk.folder.path))
    // On and off again leaves nothing running either.
    await desk.turnOn()
    #expect(desk.made.contains("reader") && desk.monitor.keyHistory.withLock { $0 != nil })
    weak let session = desk.labs.session
    desk.record.setOn(false)
    desk.labs.update()
    #expect(desk.monitor.keyHistory.withLock { $0 == nil } && desk.monitor.suggestionBox == nil)
    #expect(await desk.wait { session == nil }, "the session is gone, and the engine with it")
  }

  @Test func theTapDecidesTheSameWithAndWithoutLabs() async {
    let (off, on) = (PretendDesk(), PretendDesk())
    defer {
      off.clear()
      on.clear()
    }
    await on.turnOn()
    var decided = 0
    for key in 0..<UInt16(128) {
      for flags in [[], .maskShift, .maskCommand, .maskAlternate, .maskControl] as [CGEventFlags] {
        for type in [CGEventType.keyDown, .keyUp] {
          let (one, other) = (off.event(key, flags), on.event(key, flags))
          let first = off.monitor.handle(type, one, now: off.now) != nil
          let second = on.monitor.handle(type, other, now: off.now) != nil
          #expect(first == second, "key \(key) \(flags) \(type)")
          decided += 1
        }
      }
    }
    #expect(decided == 1280)
  }

  @Test func aClickOnTheLineBelongsToTheLine() async throws {
    let desk = PretendDesk()
    defer { desk.clear() }
    await desk.turnOn()
    var invalidations = 0
    desk.monitor.onInvalidate = { invalidations += 1 }
    await desk.typeWrongWord()
    let box = try #require(desk.monitor.suggestionBox)
    desk.mouse(.leftMouseDown, at: CGPoint(x: box.midX, y: box.midY))
    desk.mouse(.leftMouseUp, at: CGPoint(x: box.midX, y: box.midY))
    await desk.settle()
    #expect(invalidations == 0 && desk.letters == 19 && desk.display.word == "meeting")
    desk.mouse(.leftMouseDown, at: CGPoint(x: box.midX, y: box.maxY + 60))
    #expect(await desk.wait { invalidations == 1 && desk.display.content == nil })
  }

  // MARK: When something is missing

  @Test func saysWhyItCannotStart() async {
    let damaged = PretendDesk(loads: false)
    defer { damaged.clear() }
    damaged.record.setOn(true)
    damaged.labs.update()
    #expect(await damaged.wait { damaged.record.status == .noEngine })
    #expect(damaged.labs.session == nil && damaged.letters == -1)
    let english = PretendDesk(keyTable: nil)
    defer { english.clear() }
    english.record.setOn(true)
    english.labs.update()
    #expect(await english.wait { english.record.status == .noLayouts })
    await english.settle()
    #expect(english.letters == -1 && english.record.status == .noLayouts)
  }

  // MARK: Only shows

  /// The rule is that this version never writes into another app, posts nothing, copies nothing,
  /// logs nothing and goes nowhere. The files do not hold the words for it.
  @Test func theFilesOfLabsHoldNoWayToWriteOrToSend() throws {
    let sources = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../Sources")
    let files = [
      "TypingAssistant/SuggestionSession.swift", "TypingAssistant/SuggestionLine.swift",
      "TypingAssistant/LabsRecord.swift", "TypingAssistant/Settings/LabsSettings.swift",
      "TypingAssistantCore/SuggestionReader.swift", "TypingAssistantCore/Suggestion.swift",
      "TypingAssistantCore/KeyHistory.swift", "TypingAssistantCore/LayoutEngine.swift",
    ]
    let ways = [
      "SetAttributeValue", "PerformAction", "setAttribute(", "AXReplace", "TextAccess",
      "AXSelectedText\"", "KeyboardReplacement", "CGEvent(", ".post(", "postToPid", "tapPostEvent",
      "Pasteboard", "URLSession", "NWConnection", "Logger", "os_log", "NSLog", "print(", "dump(",
      "DiagnosticEvent", "DiagnosticLog", "CommandTrace", "Process()", "Keyboard.select",
      "makeKey", "activate(",
    ]
    for file in files {
      let source = try String(contentsOf: sources.appending(path: file), encoding: .utf8)
      let code = source.split(separator: "\n").filter {
        !$0.drop { $0 == " " }.hasPrefix("//")
      }.joined(separator: "\n")
      #expect(code.count > 500)
      for way in ways { #expect(!code.contains(way), "\(file) contains \(way)") }
    }
    // The names that go to other apps only ask.
    let asked =
      ReadOnlyAttribute.allCases.map(\.rawValue) + ReadOnlyQuestion.allCases.map(\.rawValue)
    #expect(
      asked.allSatisfy { !$0.contains("Replace") && !$0.contains("Set") && $0 != "AXSelectedText" })
  }

  /// Prints what one key costs. The limits are far above what a Mac needs, so that a busy one does
  /// not fail here.
  @Test func aKeyStaysCheap() async {
    let desk = PretendDesk()
    defer { desk.clear() }
    let events = (0..<2000).map { desk.event([4, 14, 37, 49][$0 % 4]) }
    func cost() -> (median: Double, worst: Double) {
      let clock = ContinuousClock()
      let times = events.map { event in
        clock.measure { _ = desk.monitor.handle(.keyDown, event, now: desk.now) }
          / Duration.microseconds(1)
      }.sorted()
      return (times[times.count / 2], times[times.count - 1])
    }
    _ = cost()
    let off = cost()
    await desk.turnOn()
    _ = cost()
    let on = cost()
    print("TIMING one key in the tap, off \(off), on \(on) microseconds")
    #expect(on.median < 1000)
    await desk.settle()
    let engine = LayoutEngine.shipped()
    var times: [Double] = []
    var typed = ""
    for letter in "พรุ่งนี้มี ทำำะรืเ ตอนบ่าย กับทีมขาย แล้วไปกินข้าว".utf16 {
      typed += String(decoding: [letter], as: UTF16.self)
      let question = LayoutQuestion(
        text: typed, layouts: Array(repeating: .thai, count: typed.utf16.count),
        activeLayout: .thai, mode: .suggest)
      let start = ContinuousClock.now
      _ = await engine?.analyze(question)
      times.append(start.duration(to: .now) / .milliseconds(1))
    }
    times.sort()
    print("TIMING engine, median \(times[times.count / 2]), worst \(times[times.count - 1]) ms")
  }
}
