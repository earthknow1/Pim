import AppKit
import SwiftUI
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Suite(.serialized) @MainActor struct EnglishCheckTests {
  /// Answers both questions the same way, finds each correction right, and notes what it was asked.
  @MainActor private final class Teacher {
    var asked: [(line: String, isSecond: Bool)] = []
    var answer: (String, Bool) throws -> String = { line, _ in line }

    func correct(_ line: String, _ instructions: String) async throws -> String {
      let isSecond = instructions == EnglishCheck.questions[1]
      let isFirst = instructions == EnglishCheck.questions[0]
      #expect(isFirst != isSecond)
      asked.append((line, isSecond))
      return try answer(line, isSecond)
    }

    var compared: [[String]] = []
    var isRight: (String) -> Bool = { !$0.contains("He go ") }

    func compare(
      _ first: String, _ second: String, _ instructions: String
    ) async throws -> AppleFoundationAI.Choice {
      #expect(instructions == EnglishCheck.examiner)
      compared.append([first, second])
      return switch (isRight(first), isRight(second)) {
      case (true, true): .both
      case (true, false): .first
      case (false, true): .second
      case (false, false): .neither
      }
    }
  }

  private let teacher = Teacher()

  private func service() -> AIService {
    var service = AIService()
    service.fmAvailable = { true }
    service.fmCorrect = teacher.correct
    service.fmCompare = teacher.compare
    return service
  }

  @Test func aLineWithoutAMistakeIsAskedOnce() async throws {
    teacher.answer = { line, _ in line.replacing("He go", with: "He goes") }
    let text = "This is right.\n- He go home.\nขอบคุณครับ"
    let reply = try await service().perform(.check, text: text, options: .init())
    #expect(reply.text == "This is right.\n- He goes home.\nขอบคุณครับ")
    #expect(teacher.asked.map(\.line) == ["This is right.", "He go home.", "He go home."])
    #expect(teacher.asked.map(\.isSecond) == [false, false, true])
  }

  @Test func whatOnlyOneAnswerChangesIsLeftAlone() async throws {
    teacher.answer = { line, isSecond in
      isSecond ? line : line.replacing("students has", with: "students have")
    }
    let text = "Each of the students has a laptop."
    let reply = try await service().perform(.check, text: text, options: .init())
    #expect(reply.text == text)
  }

  @Test func anUnprovenChangeGoesToTheExaminer() async throws {
    let text = "He go home. The shop are here."
    teacher.answer = { line, _ in
      line.replacing("He go ", with: "He goes ").replacing("shop are", with: "shop is")
    }
    let reply = try await service().perform(.check, text: text, options: .init())
    #expect(reply.text == "He goes home. The shop are here.")
    #expect(
      teacher.compared == [
        ["He go home.", "He goes home."], ["He goes home.", "He go home."],
        ["The shop are here.", "The shop is here."],
        ["The shop is here.", "The shop are here."],
      ])
  }

  /// The first answer has the change behind, the second one has it in front.
  @Test(arguments: [
    (AppleFoundationAI.Choice.second, AppleFoundationAI.Choice.first, true),
    (.second, .both, true), (.second, .neither, true), (.both, .first, true),
    (.neither, .first, true), (.second, .second, false), (.first, .first, false),
    (.first, .second, false), (.both, .both, false), (.neither, .neither, false),
    (.both, .neither, false),
  ]) func theExaminerChoosesTheChangeOnceAndNeverTheOldSentence(
    behind: AppleFoundationAI.Choice, front: AppleFoundationAI.Choice, isTaken: Bool
  ) async throws {
    teacher.answer = { line, _ in line.replacing("He go ", with: "He goes ") }
    var service = service()
    service.fmCompare = { first, _, _ in first.contains("goes") ? front : behind }
    let reply = try await service.perform(.check, text: "He go home.", options: .init())
    #expect(reply.text == (isTaken ? "He goes home." : "He go home."))
  }

  /// A sentence without its verdict would look like one that was checked.
  @Test func anExaminerThatFailsFailsTheCheck() async throws {
    teacher.answer = { line, _ in line.replacing("He go ", with: "He goes ") }
    var service = service()
    service.fmCompare = { _, _, _ in throw CommandStatus.modelFailed }
    await #expect(throws: CommandStatus.modelFailed) {
      try await service.perform(.check, text: "He go home.", options: .init())
    }
  }

  /// The first question and the second one, and the first and the second comparison.
  @Test(arguments: 1...4) func escapeEndsTheCheckAtEveryStep(step: Int) async throws {
    teacher.answer = { line, _ in line.replacing("He go ", with: "He goes ") }
    var (asked, task): (Int, Task<String, any Error>?) = (0, nil)
    var service = service()
    let (correct, compare) = (service.fmCorrect, service.fmCompare)
    func count() {
      asked += 1
      if asked == step { task?.cancel() }
    }
    service.fmCorrect = { line, question in
      count()
      return try await correct(line, question)
    }
    service.fmCompare = { first, second, question in
      count()
      return try await compare(first, second, question)
    }
    let check = service
    task = Task { try await check.perform(.check, text: "He go home.", options: .init()).text }
    await #expect(throws: CancellationError.self) { try await task?.value }
    #expect(asked == step)
  }

  /// The team may be many, and the examiner takes no part of the last sentence. What is left out has
  /// no reason on the card and no place in the numbers.
  @Test func theCardAndTheNumbersFollowTheTextThatIsWritten() async throws {
    let name = TestSettings.suite("EnglishCheck")
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    MistakeCount.setOn(true, defaults: defaults)
    let text = "The team are here. He is is happy. I has two cat. He go home."
    teacher.answer = { _, _ in "The team is here. He is happy. I have two cats. He goes to home." }
    teacher.isRight = {
      !["is is", "I has", "two cat.", "to home", "He go "].contains(where: $0.contains)
    }
    let service = service()
    let h = SessionHarness(text) { command, text, options in
      try await service.perform(command, text: text, options: options.ai).text
    }
    defer { h.close() }
    h.field.selectText(text)
    h.mistakeDefaults = defaults
    await h.perform(.check)
    let result = try #require(h.aiResult)
    #expect(result.text == "The team are here. He is happy. I have two cats. He go home.")
    #expect(result.mistakes.map(\.right) == ["", "have", "cats"])
    #expect(result.mistakes.map(\.kind) == [.extraWord, .agreement, .nounNumber])
    let card = ResultComparison(
      action: .check, original: text, answer: result.text, mode: .off, mistakes: result.mistakes)
    #expect(card.content.string.contains("− is\n") && card.content.string.contains("cat → cats"))
    #expect(!card.content.string.contains("go → goes"))
    await h.session.replaceAIResult()
    #expect(h.text == result.text)
    #expect(h.countedMistakes == [[.extraWord, .agreement, .nounNumber]])
  }

  @Test func whatTheWordsProveIsNotAsked() async throws {
    teacher.answer = { line, _ in line.replacing("a hour", with: "an hour") }
    let reply = try await service().perform(.check, text: "Wait a hour.", options: .init())
    #expect(reply.text == "Wait an hour." && teacher.compared.isEmpty)
  }

  @Test func textThatCannotBeCheckedSaysWhy() async throws {
    let service = service()
    for text in ["สวัสดีครับ ขอบคุณมาก", "Pim", "123"] {
      await #expect(throws: TranslationFailure.undeterminedLanguage) {
        try await service.perform(.check, text: text, options: .init())
      }
    }
    let long = Array(repeating: "He go home.", count: EnglishCheck.maximumLines + 1)
    await #expect(throws: CommandStatus.modelInputTooLong) {
      try await service.perform(.check, text: long.joined(separator: "\n"), options: .init())
    }
    #expect(teacher.asked.isEmpty)
    #expect(CommandStatus.undeterminedLanguage.panelMessage(for: .check).contains("English"))
    var off = service
    off.fmAvailable = { false }
    await #expect(throws: TranslationFailure.aiUnavailable) {
      try await off.perform(.check, text: "He go home.", options: .init())
    }
  }

  /// A half that was checked would look like a whole.
  @Test func oneRefusedLineFailsTheWholeCheck() async throws {
    teacher.answer = { line, _ in
      if line.contains("second") { throw CommandStatus.modelFailed }
      return line
    }
    let service = service()
    await #expect(throws: CommandStatus.modelFailed) {
      try await service.perform(.check, text: "The first line.\nThe second line.", options: .init())
    }
  }

  @Test func anAnswerStaysOneLine() async throws {
    let service = service()
    teacher.answer = { line, _ in line.replacing("He go", with: "He\ngoes") }
    let reply = try await service.perform(.check, text: "He go home.\nBye now.", options: .init())
    #expect(reply.text == "He goes home.\nBye now.")
    teacher.answer = { _, _ in "\n" }
    await #expect(throws: CommandStatus.modelFailed) {
      try await service.perform(.check, text: "He go home.\nBye now.", options: .init())
    }
  }

  private func harness(_ text: String, answer: String) -> SessionHarness {
    let h = SessionHarness(text) { command, text, _ in
      #expect(command == .check)
      AIRequestProgress.current?.mistakes = GrammarCheck(text, answered: answer).mistakes
      return answer
    }
    h.field.selectText(text)
    return h
  }

  @Test func theTextChangesOnlyOnReplaceAndComesBack() async throws {
    let h = harness("He go home.", answer: "He goes home.")
    defer { h.close() }
    // "After rewriting" may say that Pim replaces by itself. It is not about this command.
    h.resultMode = Preferences.resultMode(.check)
    await h.perform(.check)
    #expect(h.text == "He go home.")
    let result = try #require(h.aiResult)
    #expect(result.action == .check && result.canReplace && result.text == "He goes home.")
    await h.session.replaceAIResult()
    #expect(h.text == "He goes home.")
    await h.perform(.undo)
    #expect(h.text == "He go home.")
  }

  /// The same key once more writes the answer on the card. Here there is nothing to write.
  @Test func textWithoutAMistakeOffersNoReplace() async throws {
    let h = harness("He goes home.", answer: "He goes home.")
    defer { h.close() }
    h.resultMode = .suggestFirst
    await h.perform(.check)
    let result = try #require(h.aiResult)
    #expect(!result.canReplace && result.repeatUses == nil)
    await h.perform(.check)
    #expect(h.text == "He goes home." && h.copiedResult == nil)
    #expect(h.aiResult?.id != result.id)
    #expect(!h.events.contains { $0.stage == .replacement || $0.stage == .copy })
  }

  @Test func aTraceTellsHowItEndedAndNothingOfTheText() async throws {
    let service = service()
    teacher.answer = { line, _ in line.replacing("He go", with: "He goes") }
    for (text, status) in [
      ("He go to Nakhon Pathom.", CommandStatus.resultReady), ("สวัสดีครับ", .undeterminedLanguage),
    ] {
      let h = SessionHarness(text) { command, text, options in
        try await service.perform(command, text: text, options: options.ai).text
      }
      defer { h.close() }
      h.field.selectText(text)
      await h.perform(.check)
      let ends = h.events.filter { $0.status != nil }
      #expect(ends.map { $0.status ?? "" } == [status.rawValue])
      #expect(ends.first?.action == "check")
      #expect(status != .resultReady || ends.first?.model != nil)
      let written = String(decoding: try JSONEncoder().encode(h.events), as: UTF8.self)
      #expect(!written.contains("Nakhon") && !written.contains("goes") && !written.contains("สวัสดี"))
    }
  }

  @Test(arguments: [AIResultMode.suggestFirst, .replaceWhenPossible])
  func theRuleForRewriteNeverReplacesAfterACheck(mode: AIResultMode) {
    let name = TestSettings.suite("EnglishCheck")
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    Preferences.setResultMode(mode, for: .rewrite, defaults: defaults)
    #expect(Preferences.resultMode(.check, defaults: defaults) == .suggestFirst)
  }

  @Test func theCardShowsEachMistakeWithItsReason() {
    let restore = preserveDefaults(["appLanguage"])
    defer { restore() }
    func card(_ answer: String) -> ResultComparison {
      let check = GrammarCheck("He go home yesterday.", answered: answer)
      return ResultComparison(
        action: .check, original: "He go home yesterday.", answer: check.text, mode: .off,
        mistakes: check.mistakes)
    }
    Preferences.setLanguage(.thai)
    let thai = card("He went home yesterday.")
    #expect(thai.content.string.contains("go → went\nเวลาของกริยา: เรื่องนี้เกิดขึ้นแล้ว"))
    #expect(thai.content.string.hasPrefix("He go went home yesterday.") && !thai.isUnchanged)
    // The reasons are the answer, so there is nothing to hide and nothing to prepare.
    #expect(thai.label == nil && thai.preparationID == nil && thai.firstChange != nil)
    Preferences.setLanguage(.english)
    #expect(card("He went home yesterday.").content.string.contains("Tense: This already happened"))
    let right = card("He go home yesterday.")
    #expect(right.isUnchanged && right.content.string.hasPrefix("No mistakes found."))
  }

  /// Draws the card without a window. Set TA_SETTINGS_RENDER_DIR to look at it.
  @Test(.enabled(if: renderDirectory != nil)) func picturesOfTheCard() throws {
    let restore = preserveDefaults(["appLanguage"])
    defer { restore() }
    let source =
      "Yesterday I go to the office with my friend. She have two childrens and she is very boring. "
      + "I look forward to meet you at Monday."
    let answer =
      "Yesterday I went to the office with my friend. She has two children and she is very bored. "
      + "I look forward to meeting you on Monday."
    for language in [AppLanguage.thai, .english] {
      Preferences.setLanguage(language)
      for (name, answer) in [("mistakes", answer), ("right", source)] {
        let display = ResultComparison(
          action: .check, original: source, answer: answer, mode: .off,
          mistakes: GrammarCheck(source, answered: answer).mistakes)
        let height = AIResultWindow.measureTextHeight(
          display.content, width: 348, maxHeight: 9_999
        ).height
        let card = AIAnswerView(
          id: UUID(), display: display, content: display.content, textHeight: height,
          isScrollable: false, translated: false, error: nil, identifier: "ai.result",
          actions: [.init(id: "copy", title: "Copy", shortcut: nil, perform: {})],
          compare: {}, compared: {}, mount: { _ in })
        try savePictures(of: card, width: 380, as: "check-\(language)-\(name)")
      }
    }
  }

  @Test func checkIsAnOptionOfTheAI() {
    let restore = preserveDefaults(featureKeys)
    defer { restore() }
    Preferences.setAIEnabled(true)
    Preferences.setChecksEnglish(false)
    #expect(!Preferences.commandEnabled(.check) && Preferences.commandEnabled(.rewrite))
    turnOn(.check)
    #expect(Preferences.commandEnabled(.check))
    Preferences.setAIEnabled(false)
    #expect(!Preferences.commandEnabled(.check))
    #expect(ShortcutAction.check.defaultShortcut == .unassigned)
  }

  @Test func theArrowKeysFollowTheTilesOnTheScreen() {
    let restore = preserveDefaults(featureKeys)
    defer { restore() }
    turnOn(.ai)
    Preferences.setChecksEnglish(false)
    let model = QuickInputModel { _, _, _ in .failure(.failed) }
    func press(_ keys: Bool...) -> [ShortcutAction] {
      keys.map {
        model.moveChoice(forward: $0)
        return model.action
      }
    }
    #expect(press(false, true, true) == [.rewrite, .translation, .translation])
    turnOn(.check)
    #expect(press(true, true, false, false) == [.check, .check, .translation, .rewrite])
  }

  @Test func aDraftLosesACommandThatIsSwitchedOff() {
    let restore = preserveDefaults(featureKeys)
    defer { restore() }
    turnOn(.ai, .check)
    var asked = 0
    let model = QuickInputModel { _, _, _ in
      asked += 1
      return .failure(.failed)
    }
    model.reset(preferred: .check)
    model.edit("He go home.")
    #expect(model.action == .check)
    Preferences.setChecksEnglish(false)
    model.run(.check)
    #expect(asked == 0 && model.phase == .editing)
    model.dropDisabledChoice()
    #expect(model.action == .translation && model.text == "He go home.")
    // The answer stays to be read. Going back to the draft needs a command that is there.
    model.action = .check
    model.edit(model.text)
    #expect(model.action == .translation)
  }

  /// The window keeps the progress of its last answer, also when it is closed.
  @Test func quickActionsTakeTheReasonsOutOfTheProgress() async throws {
    let restore = preserveDefaults(featureKeys)
    defer { restore() }
    turnOn(.ai, .check)
    let model = QuickInputModel { _, text, _ in
      AIRequestProgress.current?.mistakes =
        GrammarCheck(text, answered: "He goes home.").mistakes
      return .success(("He goes home.", "Local"))
    }
    model.edit("He go home.")
    model.run(.check)
    try await waitForQuickInput { model.phase == .ready }
    #expect(model.display?.content.string.contains("go → goes") == true)
    #expect(model.progress.mistakes.isEmpty)
  }

  @Test func settingsShowTheNoticeOfACommandThatIsOn() {
    let restore = preserveDefaults(featureKeys)
    defer { restore() }
    turnOn(.ai)
    func notices() -> [SettingsItem.ID] {
      SettingsModel().groups(for: .ai).last?.items.map(\.id) ?? []
    }
    UserDefaults.standard.removeObject(forKey: "checkEnglishEnabled")
    func offers() -> Bool {
      SettingsModel().groups(for: .ai).flatMap(\.items).contains { $0.id == .checkEnglish }
    }
    #expect(offers() && !Preferences.commandEnabled(.check))
    #expect(notices() == [.notice(.translation), .notice(.rewrite)])
    turnOn(.check)
    #expect(notices() == [.notice(.translation), .notice(.rewrite), .notice(.check)])
  }

  /// Asks the real model through the app's own way. `PIM_CHECK_SET` holds lines of JSON with `id`
  /// and `text`, the answers go to `PIM_CHECK_OUT`.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["PIM_CHECK_SET"] != nil))
  func replaysASetOnThisMac() async throws {
    struct Item: Decodable { let id, text: String }
    struct Answer: Encodable {
      let id, output: String
      let mistakes: [[String]]
      let ms: Int
      let error: String?
    }
    let env = ProcessInfo.processInfo.environment
    let set = try String(contentsOfFile: #require(env["PIM_CHECK_SET"]), encoding: .utf8)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var lines: [String] = []
    for line in set.split(separator: "\n") {
      let item = try JSONDecoder().decode(Item.self, from: Data(line.utf8))
      let start = ContinuousClock.now
      var (output, failure): (String, String?) = (item.text, nil)
      let progress = AIRequestProgress()
      do {
        output = try await AIRequestProgress.$current.withValue(progress) {
          try await AIService().perform(.check, text: item.text, options: .init()).text
        }
      } catch { failure = String("\(error)".prefix(160)) }
      let spent = start.duration(to: .now) / .milliseconds(1)
      let mistakes = progress.takeMistakes().map {
        [
          $0.wrong, $0.right, $0.kind.map { "\($0)" } ?? "", $0.rule?.reason.en ?? "",
          $0.rule?.reason.th ?? "",
        ]
      }
      let answer = Answer(
        id: item.id, output: output, mistakes: mistakes, ms: Int(spent), error: failure)
      lines.append(String(decoding: try encoder.encode(answer), as: UTF8.self))
    }
    try (lines.joined(separator: "\n") + "\n")
      .write(toFile: #require(env["PIM_CHECK_OUT"]), atomically: true, encoding: .utf8)
  }
}
