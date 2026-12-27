import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test @MainActor func adaptiveRequestLeavesInputAloneWhenBackendAcceptsIt() async throws {
  let input = "One paragraph.\n\nAnother paragraph."
  var calls: [String] = []
  let output = try await AdaptiveAIRequest.run(input) {
    calls.append($0)
    return "Unsplit result"
  }
  #expect(calls == [input])
  #expect(output == "Unsplit result")
}

@Test @MainActor func adaptiveRequestSplitsOnlyRejectedPieceAndPreservesAssembly() async throws {
  let first = "First short paragraph."
  let second = "Second paragraph here."
  let third = "Third paragraph is here."
  let input = [first, second, third].joined(separator: "\n\n")
  var calls: [String] = []
  var validations: [String] = []
  let output = try await AdaptiveAIRequest.run(
    input, validateJoined: { validations.append($0) },
    perform: {
      calls.append($0)
      if $0.contains("\n\n") { throw CommandStatus.modelInputTooLong }
      return $0.uppercased()
    })
  #expect(calls.count == 5)
  #expect(calls.filter { !$0.contains("\n\n") } == [first, second, third])
  #expect(output == input.uppercased())
  #expect(validations == [output])
}

@Test @MainActor func adaptiveRequestDoesNotSplitProtectedTextOrRetryOtherErrors() async throws {
  let protected = "A sample before. `keep these five words together` A sample after."
  var parts: [String] = []
  _ = try await AdaptiveAIRequest.run(protected) {
    if $0 == protected { throw CommandStatus.modelInputTooLong }
    parts.append($0)
    return $0
  }
  #expect(parts.count == 2)
  #expect(parts.contains { $0.contains("`keep these five words together`") })
  var calls = 0
  await #expect(throws: CancellationError.self) {
    try await AdaptiveAIRequest.run(protected) { _ in
      calls += 1
      throw CancellationError()
    }
  }
  #expect(calls == 1)
  calls = 0
  await #expect(throws: TranslationFailure.invalidResult) {
    try await AdaptiveAIRequest.run(protected) { _ in
      calls += 1
      throw TranslationFailure.invalidResult
    }
  }
  #expect(calls == 1)
}

@Test @MainActor func adaptiveRequestReturnsNoPartialOutputWhenLaterPieceFails() async throws {
  let input = "First sentence.\n\nSecond sentence."
  var joined = false
  await #expect(throws: TranslationFailure.invalidResult) {
    try await AdaptiveAIRequest.run(
      input, validateJoined: { _ in joined = true },
      perform: {
        if $0 == input { throw CommandStatus.modelInputTooLong }
        if $0.hasPrefix("Second") { throw TranslationFailure.invalidResult }
        return "First output"
      })
  }
  #expect(!joined)
}

@Test(arguments: [
  "Application/TypingAssistant", "10:20:00", "RUN-12345-67890-12345",
  "/Users/example/Library/Application/TypingAssistant/settings/Configuration.json",
  #""/Users/example/Library/Application Support/typing assistant.json""#,
  "2026-12-12T10:20:00+07:00", "RUN-12345-67890", "1,250.50", "https://example.com/one/two",
  "`some long code with several spaces`",
])
@MainActor func adaptiveRequestRefusesToCutInsideTechnicalText(fragment: String) async {
  var calls = 0
  await #expect(throws: CommandStatus.modelInputTooLong) {
    try await AdaptiveAIRequest.run(fragment) { input in
      calls += 1
      if input == fragment { throw CommandStatus.modelInputTooLong }
      return input
    }
  }
  #expect(calls == 1)
}

@Test @MainActor func adaptiveRewritePreservesSeparatorsAndChecksTheCompleteResult() async throws {
  let text = "Run `make test` first.\r\n\tRun `make test` again."
  let echo = AIService(
    fmAvailable: { true },
    fmRewrite: { input, _, _ in
      if input == text { throw CommandStatus.modelInputTooLong }
      return input
    })
  #expect(try await echo.process(.rewrite, text: text) == text)

  let losesCode = AIService(
    fmAvailable: { true },
    fmRewrite: { input, _, _ in
      if input == text { throw CommandStatus.modelInputTooLong }
      return input.contains("again") ? "Run again." : input
    })
  await #expect(throws: TranslationFailure.invalidResult) {
    try await losesCode.process(.rewrite, text: text)
  }
}

@Test @MainActor func adaptiveThaiTextUsesSpacesOnlyWhenTranslatingIntoEnglish() async throws {
  let input = "กรุณาตรวจสอบรายละเอียดการประชุมในวันพรุ่งนี้"
  let service = AIService(
    fmAvailable: { true },
    fmTranslate: { part, language in
      #expect(language.source == .thai)
      if part == input { throw CommandStatus.modelInputTooLong }
      return input.hasPrefix(part) ? "Please check" : "the meeting details."
    },
    fmRewrite: { part, _, _ in
      if part == input { throw CommandStatus.modelInputTooLong }
      return part
    },
    fallbackTranslate: { _, _ in
      Issue.record("Unexpected fallback")
      return ""
    })
  #expect(try await service.process(.rewrite, text: input) == input)
  #expect(
    try await service.process(.translation, text: input) == "Please check the meeting details.")
}

@Test @MainActor func compactModelHandlesAnArticleBeyondEightPassages() async throws {
  let block =
    "We postponed the meeting until Friday. " + String(repeating: "Check the draft. ", count: 18)
  let paragraphs = (1...18).map { "Part \($0). " + block.trimmingCharacters(in: .whitespaces) }
  let article = paragraphs.joined(separator: "\r\n\r\n")
  var seen: [String] = []
  let output = try await AdaptiveAIRequest.run(article, byPassage: true) { input in
    if input.utf16.count > 390 { throw CommandStatus.modelInputTooLong }
    seen.append(input)
    return input
  }
  #expect(seen == paragraphs)
  #expect(output == article)
}

@Test @MainActor func passagePreviewPreservesGapsAndHidesUnvalidatedText() async throws {
  let input = "Please check.\r\n\r\n\t`keep this`\nLast sentence."
  let progress = AIRequestProgress()
  var received: [String] = []
  var first = 0
  progress.onFirstPassage = { first += 1 }
  let reply = try await AIRequestProgress.$current.withValue(progress) {
    try await AdaptiveAIRequest.run(
      input, byPassage: true,
      validateJoined: { whole in
        #expect(whole == "First result.\r\n\r\n\t`keep this`\nFinal result.")
        #expect(!progress.preview.contains("Final"))
      }
    ) { part in
      received.append(part)
      if part == "Please check." {
        #expect(progress.preview.isEmpty)
        return "First result."
      }
      #expect(progress.preview == "First result.\r\n\r\n\t`keep this`")
      #expect((1...99).contains(progress.percent ?? -1))
      return "Final result."
    }
  }
  #expect(first == 1 && received == ["Please check.", "Last sentence."])
  #expect(reply == "First result.\r\n\r\n\t`keep this`\nFinal result.")
  progress.discard()
  #expect(progress.preview.isEmpty && progress.percent == nil)
}

@Test @MainActor func longPreviewFindsWholeSentencesAndNeverSplitsInsideProtectedSpans()
  async throws
{
  let sentence = "Use https://example.org/find?q=42 and `keep. these together` in the U.S. today."
  let input = Array(repeating: sentence, count: 12).joined(separator: "  ")
  var parts: [String] = []
  let progress = AIRequestProgress()
  let answer = try await AIRequestProgress.$current.withValue(progress) {
    try await AdaptiveAIRequest.run(input, byPassage: true) { part in
      parts.append(part)
      #expect(part.hasPrefix("Use https") && part.hasSuffix("today."))
      return part
    }
  }
  #expect(parts.count > 1 && answer == input)
  #expect(progress.preview.hasSuffix("today."))
}

@Test @MainActor func lateFailuresAndCancellationClearThePreview() async throws {
  for cancel in [false, true] {
    let progress = AIRequestProgress()
    do {
      _ = try await AIRequestProgress.$current.withValue(progress) {
        try await AdaptiveAIRequest.run(
          "First.\nSecond.", byPassage: true,
          validateJoined: { _ in throw TranslationFailure.invalidResult }
        ) { part in
          if part == "Second." {
            #expect(progress.preview == "First.")
            if cancel { throw CancellationError() }
          }
          return part
        }
      }
      Issue.record("The caller cannot receive a failed or cancelled answer.")
    } catch {
      #expect((error is CancellationError) == cancel)
      #expect(progress.preview.isEmpty && progress.percent == nil)
    }
  }
}

@Test(arguments: ["\n\n", "\r\n\r\n", "\n  \n"], [18, 40])
@MainActor func compactModelKeepsShortDialogueParagraphsSeparate(gap: String, count: Int)
  async throws
{
  let paragraphs = (1...count).map { "Speaker \($0) replied." }
  let article = paragraphs.joined(separator: gap)
  let output = try await AdaptiveAIRequest.run(article, byPassage: true) { input in
    // A local model can collapse the dialogue into one line if given multiple speakers.
    input.split(whereSeparator: \.isNewline).joined(separator: " ")
  }
  #expect(output == article)
}

@Test(arguments: ["\n", "\n\n"])
@MainActor func compactModelBatchesShortLinesWithoutExhaustingOverflowRetries(gap: String)
  async throws
{
  let list = Array(repeating: "Hello", count: 129).joined(separator: gap)
  var calls = 0
  let reply = try await AdaptiveAIRequest.run(list, byPassage: true) { part in
    calls += 1
    if part.utf16.count > 180 { throw CommandStatus.modelInputTooLong }
    return part
  }
  #expect(reply == list && calls < 24)
  let paths = Array(repeating: "https://example.com/path/123", count: 129)
    .joined(separator: "\n")
  let unchanged = try await AdaptiveAIRequest.run(paths, byPassage: true) { _ in
    Issue.record("A list of protected literals has no prose to translate.")
    return ""
  }
  #expect(unchanged == paths)
}

@Test @MainActor func technicalListsKeepContextAndValidateEachItemBeforePreview() async throws {
  let list = "> Render 384 tiles in webgl2\n> Check version 6.3"
  let translated = "> วาดภาพ 384 ช่องใน webgl2\n> ตรวจสอบรุ่น 6.3"
  let original = "Check the draft.\n\n" + list + "\n\nVisit example.org"
  let progress = AIRequestProgress()
  var calls = [String]()
  let answer = try await AIRequestProgress.$current.withValue(progress) {
    try await AdaptiveAIRequest.run(
      original, byPassage: true, translationTarget: .thai,
      validateJoined: {
        try TranslationRules.validateTranslation(source: original, output: $0, expected: .thai)
      }
    ) { input in
      calls.append(input)
      switch input {
      case list: return translated
      case "Check the draft.": return "ตรวจสอบฉบับร่าง"
      case "Visit example.org": return "ดูที่ example.org"
      default: throw CommandStatus.modelFailed
      }
    }
  }
  #expect(calls == ["Check the draft.", list, "Visit example.org"])
  #expect(answer == "ตรวจสอบฉบับร่าง\n\n" + translated + "\n\nดูที่ example.org")
  #expect(progress.preview.hasSuffix(translated))
}

@Test(arguments: [
  "> ตรวจสอบรุ่น 6.3\n> วาดภาพ 384 ช่อง",
  "> Render 384 tiles\n> ตรวจสอบรุ่น 6.3",
  "> วาดภาพ 384 ช่องและตรวจสอบรุ่น 6.3",
])
@MainActor func damagedListsRetrySeparatelyWithoutPublishingTheDraft(damaged: String) async throws {
  let source = "> Render 384 tiles\n> Check version 6.3"
  let progress = AIRequestProgress()
  var calls = [String]()
  let answer = try await AIRequestProgress.$current.withValue(progress) {
    try await AdaptiveAIRequest.run(source, byPassage: true, translationTarget: .thai) { input in
      calls.append(input)
      #expect(progress.preview != damaged)
      if input == source { return damaged }
      return input.contains("384") ? "> วาดภาพ 384 ช่อง" : "> ตรวจสอบรุ่น 6.3"
    }
  }
  #expect(answer == "> วาดภาพ 384 ช่อง\n> ตรวจสอบรุ่น 6.3")
  #expect(calls == [source, "> Render 384 tiles", "> Check version 6.3"])
}

@Test @MainActor func batchedCRLFListRetriesReorderedRows() async throws {
  let source = (1...33).map { "> item \($0)" }.joined(separator: "\r\n")
  var calls = [String]()
  let answer = try await AdaptiveAIRequest.run(
    source, byPassage: true, translationTarget: .thai
  ) { input in
    calls.append(input)
    let translated = input.replacingOccurrences(of: "item", with: "รายการ")
    if calls.count == 1 {
      let rows = translated.split(whereSeparator: \.isNewline)
      #expect(rows.count > 1)
      return rows.reversed().joined(separator: "\r\n")
    }
    return translated
  }
  #expect(calls.dropFirst().joined(separator: "\r\n") == source)
  #expect(answer == source.replacingOccurrences(of: "item", with: "รายการ"))
}

@Test(arguments: [
  (["\r\n"], 2),
  (["\r", "\u{2028}", "\r\n", "\u{2029}"], 2),
  (["\r", "\n", "\r\n"], 1),
])
@MainActor func batchedListsRestoreSourceMarkersAndSeparators(
  separators: [String], expectedBatches: Int
) async throws {
  let source = (1...33).map { index in
    let marker = index.isMultiple(of: 2) ? "- " : "> "
    let separator = index == 33 ? "" : separators[(index - 1) % separators.count]
    return "\(marker)item \(index)\(separator)"
  }.joined()
  var calls = [String]()
  let answer = try await AdaptiveAIRequest.run(
    source, byPassage: true, translationTarget: .thai
  ) { input in
    calls.append(input)
    return input.split(whereSeparator: \.isNewline).map {
      $0.dropFirst(2).replacingOccurrences(of: "item", with: "รายการ")
    }.joined(separator: "\n")
  }
  #expect(calls.count == expectedBatches)
  #expect(calls.allSatisfy { $0.contains(where: \.isNewline) })
  #expect(answer == source.replacingOccurrences(of: "item", with: "รายการ"))
}

@Test @MainActor func shortCRLFListStillTranslatesOneRowPerPassage() async throws {
  let rows = (1...32).map { "> item \($0)" }
  var calls = [String]()
  let answer = try await AdaptiveAIRequest.run(
    rows.joined(separator: "\r\n"), byPassage: true, translationTarget: .thai
  ) { input in
    calls.append(input)
    return input.replacingOccurrences(of: "> item", with: "รายการ")
  }
  #expect(calls == rows)
  #expect(answer == (1...32).map { "> รายการ \($0)" }.joined(separator: "\r\n"))
}
