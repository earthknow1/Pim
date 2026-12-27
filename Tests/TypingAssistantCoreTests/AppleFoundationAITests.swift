import AppKit
import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor private func makeTestAIService(
  fmAvailable: @escaping @MainActor () -> Bool = { false },
  fmTranslate: @escaping @MainActor (String) async throws -> String = { _ in "unused" },
  fmRewrite: @escaping @MainActor (String) async throws -> String = { _ in "unused" },
  fallbackTranslate: @escaping @MainActor (String) async throws -> String = { _ in "unused" }
) -> AIService {
  AIService(
    fmAvailable: fmAvailable, fmTranslate: { text, _ in try await fmTranslate(text) },
    fmRewrite: { text, _, _ in try await fmRewrite(text) },
    fallbackTranslate: { text, _ in try await fallbackTranslate(text) })
}

@Test @MainActor func rewriteRetriesByParagraphWhenTheAnswerStopsAfterTheGreeting() async throws {
  let text = """
    Hello Somchai,
    We will ship order 4417 on Monday. Please confirm the delivery address before then.

    If anything is missing, do not sign for it. Call me first.

    Regards,
    John
    """
  var parts: [String] = []
  let service = makeTestAIService(
    fmAvailable: { true },
    fmRewrite: { part in
      parts.append(part)
      let answer = part == text ? "Dear Somchai," : part
      try AppleFoundationAI.checkRewrite(answer, of: part, expected: nil)
      return answer
    })
  #expect(try await service.process(.rewrite, text: text) == text)
  #expect(parts.count > 1 && parts.first == text)
  let broken = makeTestAIService(fmAvailable: { true }, fmRewrite: { _ in "Dear Somchai," })
  await #expect(throws: TranslationFailure.invalidResult) {
    try await broken.process(.rewrite, text: text)
  }
  // Parts too short to check one by one can lose the body together.
  let bill = "Please pay bill 4417 now.\nThen call me back soon."
  let short = makeTestAIService(
    fmAvailable: { true },
    fmRewrite: { $0 == bill ? "OK." : $0.contains("4417") ? "Pay 4417." : "OK." })
  await #expect(throws: TranslationFailure.invalidResult) {
    try await short.process(.rewrite, text: bill)
  }
}

@Test @MainActor func rewriteKeepsAShortAnswerToOneRepetitiveLine() async throws {
  var parts: [String] = []
  let service = makeTestAIService(
    fmAvailable: { true },
    fmRewrite: { part in
      parts.append(part)
      try AppleFoundationAI.checkRewrite("I will do it.", of: part, expected: nil)
      return "I will do it."
    })
  let text = "ok ok ok ok ok ok ok ok ok ok I will do it I will do it I will do it"
  #expect(try await service.process(.rewrite, text: text) == "I will do it.")
  #expect(parts == [text])
}

@Test(arguments: [
  ("Hi team, could you please send me the final report?", "Send the final report.", false),
  ("Hahahahahahahahahahahaha", "Haha", false),
  ("เรียนคุณสมชาย\nรบกวนส่งรายงานให้ผมภายในวันศุกร์นี้ด้วยครับ ขอบคุณครับ", "เรียนคุณ", true),
  ("Hello Somchai,\nWe ship the order on Monday. Call me first.", "Dear Som,", true),
  ("Hi John,", "Hi", false),
])
func onlyAnAnswerWithoutTheBodyCountsAsLost(source: String, output: String, lost: Bool) {
  #expect(TranslationRules.losesMostText(source: source, output: output) == lost)
}

@Test @MainActor func aiServiceUsesFoundationModelsFirstAndFallsBackOnTranslationError()
  async throws
{
  var fmCalls = 0
  var fallbackCalls = 0
  let service = makeTestAIService(
    fmAvailable: { true },
    fmTranslate: { text in
      fmCalls += 1
      #expect(text == "hello")
      return "สวัสดี"
    },
    fallbackTranslate: { _ in
      fallbackCalls += 1
      return "fallback"
    })
  let primary = try await service.response(.translation, text: "hello")
  #expect(primary.text == "สวัสดี")
  #expect(primary.modelName == "Apple Foundation Models")
  #expect(fmCalls == 1 && fallbackCalls == 0)

  let fallbackService = makeTestAIService(
    fmAvailable: { true },
    fmTranslate: { _ in throw TranslationFailure.invalidResult },
    fallbackTranslate: { text in
      fallbackCalls += 1
      return "แปล: \(text)"
    })
  let fallback = try await fallbackService.response(.translation, text: "hello")
  #expect(fallback.text == "แปล: hello")
  #expect(fallback.modelName == "Apple Translation")
  #expect(fallbackCalls == 1)
}

@Test @MainActor func aiServiceDoesNotFallBackAfterCancellationOrUndeterminedLanguage() async {
  var fallbackCalls = 0
  let cancelling = makeTestAIService(
    fmAvailable: { true },
    fmTranslate: { _ in throw CancellationError() },
    fallbackTranslate: { _ in
      fallbackCalls += 1
      return "fallback"
    })
  await #expect(throws: CancellationError.self) {
    try await cancelling.process(.translation, text: "hello")
  }
  await #expect(throws: TranslationFailure.self) {
    try await cancelling.process(.translation, text: "12345 🎉")
  }
  #expect(fallbackCalls == 0)
}

@Test @MainActor func aiServiceRoutesRewriteAndReportsUnavailableWhenOffline() async throws {
  let unavailable = makeTestAIService(fallbackTranslate: { "fallback: \($0)" })
  #expect(try await unavailable.process(.translation, text: "hello") == "fallback: hello")
  await #expect(throws: TranslationFailure.self) {
    try await unavailable.process(.rewrite, text: "send notes asap")
  }

  let available = makeTestAIService(
    fmAvailable: { true },
    fmRewrite: { "Please send the notes as soon as possible: \($0)" })
  let rewritten = try await available.process(.rewrite, text: "send notes asap")
  #expect(rewritten.contains("Please send the notes"))
}

@Test func unwrapInputTagsStripsOnlyAccidentalWrapper() {
  #expect(
    AppleFoundationAI.unwrapInputTags(from: "<input>Hello</input>", source: "สวัสดี") == "Hello")
  #expect(
    AppleFoundationAI.unwrapInputTags(from: "<input>Keep</input>", source: "<input>Keep</input>")
      == "<input>Keep</input>")
}

@Test(arguments: [
  ("Hello.\n<input>", "สวัสดี", "Hello."), ("Hello.</input>", "สวัสดี", "Hello."),
  ("<input>Hello.", "สวัสดี", "Hello."), ("Use <input> here", "ใช้ตรงนี้", "Use <input> here"),
  ("ใช้แท็ก <input>", "Use the input tag", "ใช้แท็ก <input>"),
  ("Keep </input>", "เก็บ </input>", "Keep </input>"),
])
func unwrapInputTagsDropsAStrayTagAtEitherEnd(output: String, source: String, expected: String) {
  #expect(AppleFoundationAI.unwrapInputTags(from: output, source: source) == expected)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_AI_SMOKE"] == "1"))
@MainActor func appleFoundationModelsRunsOnDeviceWithoutActivatingTheApp() async throws {
  _ = NSApplication.shared
  let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
  #expect(AppleFoundationAI.isAvailable)
  let en = try await AppleFoundationAI.translate("สวัสดีครับ วันนี้มีประชุมตอนบ่ายสอง")
  #expect(!en.isEmpty && en != "สวัสดีครับ วันนี้มีประชุมตอนบ่ายสอง")
  let th = try await AppleFoundationAI.translate("Please send me the meeting notes by Friday.")
  #expect(th.unicodeScalars.contains { (0x0E00...0x0E7F).contains($0.value) })
  let polishedEn = try await AppleFoundationAI.rewrite("send me the notes asap")
  #expect(!polishedEn.isEmpty)
  let polishedTh = try await AppleFoundationAI.rewrite("ส่งสรุปประชุมมาให้หน่อยด่วน")
  #expect(polishedTh.unicodeScalars.contains { (0x0E00...0x0E7F).contains($0.value) })
  #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_AI_SMOKE"] == "1"))
@MainActor func appleFoundationModelsReportsActualContextLimitAsRetryable() async throws {
  try #require(AppleFoundationAI.isAvailable)
  let text = String(repeating: "Red 3 blue 4 green 5 white 6 black 7. ", count: 420)
  #expect(Command.rewrite.acceptsSourceLength(text))
  await #expect(throws: CommandStatus.modelInputTooLong) {
    try await AppleFoundationAI.rewrite(text)
  }
}

@Test @MainActor func modelRoutesFollowTheSelectionAndStayFixedAcrossRetries() async throws {
  var routes: [ModelRoute] = []
  var service = makeTestAIService(
    fmAvailable: { true },
    fmTranslate: { text in
      if text.contains("\n") { throw CommandStatus.modelInputTooLong }
      return "Translated"
    },
    fmRewrite: { text in
      if text.contains("\n") { throw CommandStatus.modelInputTooLong }
      return text
    })
  service.selectedModel = {
    routes.append($0)
    return LocalModel.appleID
  }
  _ = try await service.process(.translation, text: "สวัสดี")
  _ = try await service.process(.translation, text: "Hello")
  _ = try await service.process(.rewrite, text: "ช่วยตรวจ pull request นี้ก่อนส่งให้ทีม")
  _ = try await service.process(.rewrite, text: "Check `สวัสดี` please")
  #expect(routes == [.thaiToEnglish, .englishToThai, .rewriteThai, .rewriteEnglish])

  routes = []
  let original = "Please send the notes.\nPlease check the draft."
  #expect(try await service.process(.rewrite, text: original) == original)
  #expect(routes == [.rewriteEnglish])
  routes = []
  let thai = "กรุณาส่งรายงาน\nกรุณาตรวจเอกสาร"
  #expect(try await service.process(.translation, text: thai) == "Translated\nTranslated")
  #expect(routes == [.thaiToEnglish])
}

@Test @MainActor func modelRoutingDoesNotGuessOrSilentlySwitchProviders() async throws {
  var calls = 0
  var service = makeTestAIService(
    fmAvailable: { true },
    fmTranslate: { _ in
      Issue.record("Unexpected Apple translation")
      return ""
    },
    fmRewrite: {
      calls += 1
      return $0
    },
    fallbackTranslate: { _ in
      Issue.record("Unexpected fallback")
      return ""
    })
  let ambiguous = "123 🎉 `make test`"
  #expect(try await service.process(.rewrite, text: ambiguous) == ambiguous)
  let local = try #require(LocalModel.catalog.first)
  service.selectedModel = { $0 == .rewriteEnglish ? LocalModel.appleID : local.id }
  for command in [Command.rewrite, .translation] {
    await #expect(throws: TranslationFailure.undeterminedLanguage) {
      try await service.process(command, text: ambiguous)
    }
    await #expect(throws: CommandStatus.modelUnavailable) {
      try await service.process(command, text: "สวัสดีครับ")
    }
  }
  #expect(try await service.process(.rewrite, text: "Hello") == "Hello")
  #expect(calls == 2)
}

@Test @MainActor func rewriteToneReachesTheOnDeviceModelOnEveryRetry() async throws {
  for tone in RewriteTone.allCases {
    let service = AIService(
      fmAvailable: { true },
      fmRewrite: { text, requested, source in
        #expect(requested == tone)
        #expect(source == .english)
        if text.contains("\n") { throw CommandStatus.modelInputTooLong }
        return text
      })
    let input = "Please check the file.\nPlease send the report."
    let reply = try await service.response(.rewrite, text: input, options: AIOptions(tone: tone))
    #expect(reply.text == input)
  }
}

@Test @MainActor func explicitTargetRoutesBothMixedTextAndAdditionalLanguagesEndToEnd() async throws
{
  var routes: [ModelRoute] = []
  var pairs: [TranslationPair] = []
  let service = AIService(
    selectedModel: {
      routes.append($0)
      return LocalModel.appleID
    },
    fmAvailable: { true },
    fmTranslate: { text, pair in
      pairs.append(pair)
      if text.contains("\n") { throw CommandStatus.modelInputTooLong }
      if pair.target == .thai { return "กรุณายืนยันจำนวนเครื่อง" }
      return "Please confirm the number of machines."
    })
  let mixed = "Please confirm จำนวนเครื่อง VM และราคา monthly ก่อน Friday"
  _ = try await service.response(.translation, text: mixed, options: .init(target: .english))
  _ = try await service.response(.translation, text: mixed, options: .init(target: .thai))
  let japanese = TranslationRules.Language(identifier: "ja")
  let response = try await service.response(
    .translation, text: "この資料を確認してください。\n明日の会議の時間を教えてください。",
    options: .init(target: .english))
  #expect(
    response.text
      == "Please confirm the number of machines.\nPlease confirm the number of machines.")
  #expect(routes == [.thaiToEnglish, .englishToThai, .otherTranslation])
  #expect(pairs.suffix(3).allSatisfy { $0.source == japanese && $0.target == .english })
  _ = try await service.response(.translation, text: "Bonjour, pouvez-vous relire ce document ?")
  #expect(pairs.last?.source?.identifier == "fr" && pairs.last?.target == .thai)
  #expect(routes.last == .otherTranslation)
  let count = routes.count
  await #expect(throws: TranslationFailure.unsupported) {
    try await service.response(
      .translation, text: "Please confirm.", options: .init(target: japanese))
  }
  #expect(routes.count == count)
}

@Test func twoDestinationsKeepTheFullSourceLanguageSet() throws {
  #expect(TranslationLanguage.destinations == [.thai, .english])
  for preferred in TranslationLanguage.destinations {
    for (text, language) in [
      ("ขอเอกสารนี้ก่อนเที่ยงวันพรุ่งนี้", "th"), ("Please review the document today.", "en"),
      ("誕生日おめでとうございます。", "ja"), ("Bonjour, pouvez-vous relire ce document ?", "fr"),
      ("Hola, ¿cómo estás?", "es"), ("Привет, как дела?", "ru"),
    ] {
      let pair = try TranslationPair(text: text, preferredTarget: preferred)
      #expect(pair.source?.identifier == language)
      let target: TranslationLanguage =
        language == "th" ? .english : language == "en" ? .thai : preferred
      #expect(pair.target == target)
      #expect(
        pair.target == TranslationLanguage.destination(for: pair.source, preferred: preferred))
    }
  }
  #expect(throws: TranslationFailure.alreadyInTargetLanguage) {
    try TranslationPair(text: "ขอเอกสารนี้ก่อนเที่ยงวันพรุ่งนี้", target: .thai)
  }
  #expect(throws: TranslationFailure.alreadyInTargetLanguage) {
    try TranslationPair(text: "Please send me the report by tomorrow.", target: .english)
  }
}

@Test @MainActor func browserBulletsStartNewLinesWithoutChangingParagraphsOrCode() {
  let heading = "Writing guidelines"
  let first = "• Use simple language."
  let last = "• Check the facts before publishing."
  let rows = [heading, first, last]
  #expect(
    AIService.restoringBulletLines(rows.joined(separator: " ")) == rows.joined(separator: "\n"))
  #expect(AIService.restoringBulletLines(first + "  " + last) == first + "\n" + last)
  for unchanged in ["News • Today", "Use `a • b • c` here", rows.joined(separator: "\n\n  ")] {
    #expect(AIService.restoringBulletLines(unchanged) == unchanged)
  }
}

@Test(arguments: ["\n\n", "\n \t\n", "\n\u{00A0}\n", "\r\n\r\n", "\r\n \t\r\n", "\u{2029}"])
@MainActor func browserBulletsOnlyCountWithinTheirParagraph(separator: String) {
  let caption = "News • Today"
  let list = "• First\n• Second"
  for text in [
    caption + separator + list,
    list + separator + caption,
    caption + separator + "Weather • Tomorrow",
  ] {
    #expect(AIService.restoringBulletLines(text) == text)
  }
}

@Test(arguments: ["\n", "\r\n"]) @MainActor
func wrappedBrowserListKeepsItsContinuation(newline: String) {
  let text = "• A\(newline)  continuation • B"
  #expect(AIService.restoringBulletLines(text) == "• A\(newline)  continuation\n• B")
}

@Test @MainActor func restoringBrowserBulletsPreservesTokensAndIsIdempotent() {
  let caption = "📌 News • Today `a • b`"
  let gap = "\r\n \t\r\n"
  let text = "\(caption)\(gap)• T-42 `x• y`  • 12.5%\(gap)Done.• Next"
  let restored = AIService.restoringBulletLines(text)
  #expect(restored == "\(caption)\(gap)• T-42 `x• y`\n• 12.5%\(gap)Done.\n• Next")
  #expect(AIService.restoringBulletLines(restored) == restored)
}

@Test @MainActor func translationSendsBrowserBulletsAsSeparateLines() async throws {
  let service = makeTestAIService(
    fmAvailable: { true },
    fmTranslate: { input in
      #expect(input == "Writing tips\n• Use plain language.\n• Check the facts.")
      return "แนวทางการเขียน\n• ใช้ภาษาที่อ่านง่าย\n• ตรวจข้อเท็จจริง"
    })
  let answer = try await service.response(
    .translation, text: "Writing tips • Use plain language. • Check the facts.")
  #expect(answer.text == "แนวทางการเขียน\n• ใช้ภาษาที่อ่านง่าย\n• ตรวจข้อเท็จจริง")
}

@Test @MainActor func browserListMarkersTouchThePreviousSentence() {
  let first = "Load only the guide needed for the task."
  let second = "Only one skill may activate automatically."
  #expect(AIService.restoringBulletLines(first + "• " + second) == first + "\n• " + second)
  let rows = [first, second, "Keep the instructions aligned.", "Test a fresh conversation."]
  #expect(
    AIService.restoringBulletLines(rows.joined(separator: "• ")) == rows.joined(separator: "\n• "))
  #expect(
    AIService.restoringBulletLines("See `task.• example` here") == "See `task.• example` here")
}
