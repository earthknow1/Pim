import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Suite(.serialized) @MainActor struct MistakeCountTests {
  private let name = TestSettings.suite("MistakeCount")
  private let defaults: UserDefaults
  /// 31 December 2026, 01:05 in Bangkok, and still the day before in London.
  private let night = Date(timeIntervalSince1970: 1_798_653_900)

  init() throws {
    defaults = try #require(UserDefaults(suiteName: name))
  }

  private func finish() { defaults.removePersistentDomain(forName: name) }

  private var rows: [String] {
    MistakeCount.summary(defaults: defaults).rows.map { "\($0.kind.rawValue) \($0.count)" }
  }

  private var isEmpty: Bool {
    let summary = MistakeCount.summary(defaults: defaults)
    return summary.rows.isEmpty && summary.since == nil && !summary.canReset
      && defaults.object(forKey: MistakeCount.countsKey) == nil
      && defaults.object(forKey: MistakeCount.sinceKey) == nil
  }

  @discardableResult
  private func add(_ original: String, _ corrected: String) -> [GrammarRule.Kind] {
    let mistakes = GrammarCheck(original, answered: corrected).mistakes
    return MistakeCount.add(
      mistakes.compactMap(\.rule?.kind), defaults: defaults, now: night,
      timeZone: TimeZone(identifier: "Asia/Bangkok")!)
  }

  private func check(_ text: String, _ answer: String) -> SessionHarness {
    let h = SessionHarness(text) { command, text, _ in
      guard command == .check else { return "She works there." }
      AIRequestProgress.current?.mistakes = GrammarCheck(text, answered: answer).mistakes
      return answer
    }
    h.field.selectText(text)
    h.resultMode = .suggestFirst
    h.mistakeDefaults = defaults
    return h
  }

  @Test func offByDefaultCountsNothing() {
    defer { finish() }
    #expect(!MistakeCount.isOn(defaults: defaults))
    #expect(add("He go to work.", "He goes to work.").isEmpty)
    #expect(isEmpty)

    MistakeCount.setOn(true, defaults: defaults)
    #expect(add("He go to work.", "He goes to work.") == [.agreement])
    add("She go home. I have three brother.", "She goes home. I have three brothers.")
    #expect(rows == ["agreement 2", "nounNumber 1"])
    #expect(MistakeCount.summary(defaults: defaults).since == "2026-12-31")

    MistakeCount.setOn(false, defaults: defaults)
    #expect(add("He go to work.", "He goes to work.").isEmpty)
    #expect(rows == ["agreement 2", "nounNumber 1"])
  }

  @Test func aChangeWithoutAKnownRuleIsNotCounted() async {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    let h = check("Please repeat again the word.", "Please repeat the word.")
    defer { h.close() }
    await h.perform(.check)
    #expect(h.aiResult?.mistakes.map(\.rule) == [nil])
    await h.session.replaceAIResult()
    #expect(h.text == "Please repeat the word.")
    #expect(h.countedMistakes.isEmpty && isEmpty)
  }

  /// A translation or a rewrite can hold the same change, and it is no mistake that Check found.
  @Test(arguments: [ShortcutAction.translation, .rewrite])
  func onlyCheckCounts(action: ShortcutAction) async {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    let h = SessionHarness("He go to work.") { _, _, _ in "He goes to work." }
    defer { h.close() }
    h.field.selectText("He go to work.")
    h.resultMode = .suggestFirst
    h.mistakeDefaults = defaults
    await h.perform(action)
    await h.session.replaceAIResult()
    #expect(h.text == "He goes to work.")
    #expect(h.countedMistakes.isEmpty && isEmpty)
  }

  @Test func whatIsStoredHoldsNoWordOfTheText() throws {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    add("He go to work.", "He goes to work.")
    let stored = try #require(defaults.persistentDomain(forName: name)) as NSDictionary
    #expect(
      stored == [
        MistakeCount.switchKey: true, MistakeCount.countsKey: ["agreement": 1],
        MistakeCount.sinceKey: "2026-12-31",
      ])
  }

  @Test func damagedValuesAreLeftOutAndCanBeCleared() {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    defaults.set("2026-01-02", forKey: MistakeCount.sinceKey)
    defaults.set(
      [
        "agreement": Int.max, "tense": 3, "spelling": 3, "comparison": 2, "article": 0,
        "pronoun": -2, "capital": "2", "unknownKind": 9, "verbForm": 2.5,
      ] as [String: Any], forKey: MistakeCount.countsKey)
    add("He go to work.", "He goes to work.")
    #expect(rows == ["agreement \(Int.max)", "tense 3", "spelling 3", "comparison 2"])
    #expect(MistakeCount.summary(defaults: defaults).since == "2026-01-02")

    defaults.set("not a dictionary", forKey: MistakeCount.countsKey)
    defaults.set(42, forKey: MistakeCount.sinceKey)
    let damaged = MistakeCount.summary(defaults: defaults)
    #expect(damaged.rows.isEmpty && damaged.since == nil && damaged.canReset)
    MistakeCount.reset(defaults: defaults)
    #expect(isEmpty && MistakeCount.isOn(defaults: defaults))
  }

  /// A full counter cannot take one more, so Undo may not take one away.
  @Test func undoTakesBackOnlyWhatFitted() {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    let (original, corrected) = ("He go. She go. I has it.", "He goes. She goes. I have it.")
    for (stored, counted) in [(Int.max, 0), (Int.max - 1, 1), (Int.max - 3, 3)] {
      defaults.set(["agreement": stored], forKey: MistakeCount.countsKey)
      let kinds = add(original, corrected)
      #expect(kinds == Array(repeating: .agreement, count: counted))
      #expect(rows == ["agreement \(stored + counted)"])
      MistakeCount.takeBack(kinds, defaults: defaults)
      #expect(rows == ["agreement \(stored)"])
    }
  }

  @Test func onlyReplaceCounts() async {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    let h = check("He go to work.", "He goes to work.")
    defer { h.close() }

    await h.perform(.check)
    h.session.copyAIResult()
    #expect(h.copiedResult == "He goes to work.")
    await h.perform(.check)
    h.session.dismissAIResult()
    #expect(h.text == "He go to work." && isEmpty)

    await h.perform(.check)
    await h.session.replaceAIResult()
    #expect(h.text == "He goes to work.")
    #expect(rows == ["agreement 1"])
  }

  @Test(arguments: [true, false])
  func aRefusedOrUnclearWriteCountsNothing(isRefused: Bool) async {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    let h = check("He go to work.", "He goes to work.")
    defer { h.close() }
    h.field.refusesWrite = isRefused
    h.field.corruptsReplacement = !isRefused
    if !isRefused { h.field.replacementDelay = .milliseconds(5) }

    await h.perform(.check)
    await h.session.replaceAIResult()
    #expect(h.statuses.last != CommandStatus.replaced.message)
    #expect(h.countedMistakes.isEmpty && isEmpty)
  }

  @Test func undoTakesBackWhatTheReplacementCounted() async {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    add("She go home.", "She goes home.")
    let h = check("He go to work.", "He goes to work.")
    defer { h.close() }

    await h.perform(.check)
    await h.session.replaceAIResult()
    #expect(rows == ["agreement 2"])
    await h.perform(.undo)
    #expect(h.text == "He go to work.")
    #expect(rows == ["agreement 1"])

    MistakeCount.takeBack([.agreement, .agreement, .tense], defaults: defaults)
    #expect(isEmpty)
  }

  @Test func undoOfAnUncountedReplacementTakesNothingBack() async {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    add("She go home.", "She goes home.")
    MistakeCount.setOn(false, defaults: defaults)
    let h = check("He go to work.", "He goes to work.")
    defer { h.close() }

    await h.perform(.check)
    await h.session.replaceAIResult()
    #expect(h.text == "He goes to work.")
    MistakeCount.setOn(true, defaults: defaults)
    await h.perform(.undo)
    #expect(h.text == "He go to work.")
    #expect(rows == ["agreement 1"])
  }

  @Test func undoOfALaterEditTakesNothingBack() async {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    let h = check("He go to work.", "He goes to work.")
    defer { h.close() }
    await h.perform(.check)
    await h.session.replaceAIResult()

    h.field.selectText("He goes to work.")
    await h.perform(.translation)
    await h.session.replaceAIResult()
    #expect(h.text == "She works there.")
    await h.perform(.undo)
    #expect(h.text == "He goes to work.")
    #expect(rows == ["agreement 1"])
  }

  @Test func clearedCountsDoNotComeBackWithUndo() async {
    defer { finish() }
    MistakeCount.setOn(true, defaults: defaults)
    let h = check("He go to work.", "He goes to work.")
    defer { h.close() }
    await h.perform(.check)
    await h.session.replaceAIResult()
    MistakeCount.reset(defaults: defaults)
    await h.perform(.undo)
    #expect(h.text == "He go to work." && isEmpty)
  }

  @Test func settingsOfferTheCountOnlyWithCheck() {
    defer { finish() }
    let keys = ["checkEnglishEnabled", MistakeCount.switchKey, MistakeCount.countsKey]
    let restore = preserveDefaults(featureKeys + keys + [MistakeCount.sinceKey])
    defer { restore() }
    for key in keys + [MistakeCount.sinceKey] { UserDefaults.standard.removeObject(forKey: key) }
    Preferences.setAIEnabled(true)
    func shown() -> [SettingsItem.ID] {
      let ours: [SettingsItem.ID] = [.checkEnglish, .countMistakes, .mistakes]
      return SettingsModel().groups(for: .ai).flatMap(\.items).map(\.id).filter(ours.contains)
    }

    #expect(shown() == [.checkEnglish])
    Preferences.setChecksEnglish(true)
    #expect(shown() == [.checkEnglish, .countMistakes])
    MistakeCount.setOn(true)
    #expect(shown() == [.checkEnglish, .countMistakes, .mistakes])

    // The numbers stay within reach until they are cleared, also when nothing counts any more.
    _ = MistakeCount.add([.agreement])
    MistakeCount.setOn(false)
    #expect(shown() == [.checkEnglish, .countMistakes, .mistakes])
    Preferences.setChecksEnglish(false)
    #expect(shown() == [.checkEnglish, .mistakes])
    MistakeCount.reset()
    #expect(shown() == [.checkEnglish])
  }

  /// Set TA_SETTINGS_RENDER_DIR to look at the sheet.
  @Test(.enabled(if: renderDirectory != nil)) func picturesOfTheReview() throws {
    let keys = ["appLanguage", MistakeCount.countsKey, MistakeCount.sinceKey]
    let restore = preserveDefaults(keys)
    defer { restore() }
    for language in [AppLanguage.thai, .english] {
      Preferences.setLanguage(language)
      MistakeCount.reset()
      let width = SettingsStyle.Sheet.mistakes.width
      try savePictures(of: MistakeSheet(), width: width, as: "mistakes-\(language)-none")
      UserDefaults.standard.set(
        ["agreement": 12, "tense": 9, "article": 9, "spelling": 1], forKey: MistakeCount.countsKey)
      UserDefaults.standard.set("2026-12-31", forKey: MistakeCount.sinceKey)
      try savePictures(of: MistakeSheet(), width: width, as: "mistakes-\(language)-some")
    }
  }

  @Test func eachExampleInTheReviewIsRightEnglish() {
    for kind in GrammarRule.Kind.allCases {
      #expect(!kind.example.isEmpty && kind.example.allSatisfy { $0.isASCII || $0 == "’" })
    }
    #expect(Set(GrammarRule.Kind.allCases.map(\.example)).count == GrammarRule.Kind.allCases.count)
  }
}
