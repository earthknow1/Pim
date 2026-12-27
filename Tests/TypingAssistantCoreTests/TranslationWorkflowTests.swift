import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test @MainActor func translateThenRewriteUsesTheTargetLanguageAndChecksTheFinalResult()
  async throws
{
  var calls = [String]()
  let input = "ส่งเอกสารก่อน 16:00"
  var service = AIService(
    fmAvailable: { true },
    fmTranslate: { text, pair in
      #expect(text == input && pair.target == .english)
      calls.append("translate")
      return "Send the documents before 16:00."
    },
    fmRewrite: { text, tone, source in
      #expect(
        text == "Send the documents before 16:00." && tone == .professional && source == .english)
      calls.append("rewrite")
      return "Please send the documents before 16:00."
    })
  var options = AIOptions(tone: .professional, target: .english)
  _ = try await service.perform(.translation, text: input, options: options)
  #expect(calls == ["translate"])
  options.rewriteAfterTranslation = true
  let result = try await service.perform(.translation, text: input, options: options)
  #expect(result.text == "Please send the documents before 16:00.")
  #expect(calls == ["translate", "translate", "rewrite"])
  service.fmRewrite = { _, _, _ in "Please send the documents before 17:00." }
  await #expect(throws: TranslationFailure.self) {
    try await service.perform(.translation, text: input, options: options)
  }
}

@Test @MainActor func combinedRewriteRejectsAShortAnswerInTheOtherLanguage() async throws {
  let service = AIService(
    fmAvailable: { true }, fmTranslate: { _, _ in "Hello" },
    fmRewrite: { _, _, _ in "สวัสดี" })
  var options = AIOptions(target: .english)
  options.rewriteAfterTranslation = true
  await #expect(throws: TranslationFailure.self) {
    try await service.perform(.translation, text: "หวัดดี", options: options)
  }
  options.target = .thai
  let thai = AIService(
    fmAvailable: { true }, fmTranslate: { _, _ in "สวัสดี" },
    fmRewrite: { _, _, _ in "Hello" })
  await #expect(throws: TranslationFailure.self) {
    try await thai.perform(.translation, text: "Hi", options: options)
  }
}

@Test @MainActor func combinedRewriteUsesTheKnownTargetForShortMixedResults() async throws {
  for (original, translated) in [("Use Swift", "ใช้ Swift"), ("Close Slack", "ปิด Slack")] {
    var routes = [ModelRoute]()
    let service = AIService(
      selectedModel: { route in
        routes.append(route)
        return route == .rewriteEnglish ? LocalModel.chinda4.id : LocalModel.appleID
      }, fmAvailable: { true },
      fmTranslate: { _, _ in translated },
      fmRewrite: { text, _, source in
        #expect(source == .thai)
        return text
      })
    var options = AIOptions(target: .thai)
    options.rewriteAfterTranslation = true
    let result = try await service.perform(.translation, text: original, options: options)
    #expect(result.text == translated)
    #expect(routes == [.englishToThai, .rewriteThai])
  }
}

@Test @MainActor func rewriteRejectsRepliesThatDiscardTheExpectedScript() throws {
  for (source, reply) in [
    ("Hello", "你好"), ("ขอบคุณ", "Спасибо"), ("ขอบคุณ", "THANK YOU"),
    ("ขอบคุณมาก", "OK THANKS"), ("ขอเอกสาร", "Send files"), ("Hello", "ありがとう"),
    ("ดี", "GOOD"),
  ] {
    let language = try #require(TranslationRules.sourceLanguage(for: source))
    #expect(throws: TranslationFailure.invalidResult, "\(source) → \(reply)") {
      try TranslationRewrite(text: source, language: language).validate(reply)
    }
  }
  try TranslationRewrite(text: "เปิด Swift", language: .thai).validate("Swift")
  try TranslationRewrite(text: "Hello ก้อง", language: .english).validate("ก้อง")
  try TranslationRewrite(text: "Thanks", language: .english).validate("Thank you")
}

@Test @MainActor func cancelledTranslationRewriteSkipsGeneration() async {
  var calls = 0
  let result = await Task { @MainActor in
    let rewrite = TranslationRewrite(text: "Thanks", language: .english)
    withUnsafeCurrentTask { $0?.cancel() }
    return await rewrite.run(tone: .professional) { _, _, _ in
      calls += 1
      return .failure(.failed)
    }
  }.value
  #expect(throws: CommandStatus.cancelled) { try result.get() }
  #expect(calls == 0)
}

@Test @MainActor func reviewShowsMissingCuesEvenWhenComparisonIsOff() {
  for (source, answer) in [
    (
      "วันนี้ไม่ต้องส่งแล้วครับ รอผมยืนยันพรุ่งนี้ก่อน",
      "No need to send it today. I will confirm it tomorrow first."
    ),
    ("Do not send the contract.", "ส่งสัญญา"),
    ("Do not send the file to ก้อง.", "ส่งไฟล์ให้ก้อง"),
    ("Do not send the invoice. Do not cancel the booking.", "ส่งใบแจ้งหนี้ อย่ายกเลิกการจอง"),
    ("ถ้าพร้อมแล้วให้ส่งเอกสาร", "Send the documents."),
  ] {
    let display = ResultComparison(
      action: .translation, original: source, answer: answer, mode: .off)
    #expect(display.content.string.contains(source))
    #expect(display.content.string.contains("An instruction or condition may have changed"))
    #expect(display.toggled().content.string == answer)
  }
  #expect(!TranslationReview.needsReview(source: "อย่าส่งไฟล์", answer: "Do not send the file."))
}

@Test @MainActor func translationReviewCountsOnlyInstructionsOutsideProtectedText() {
  let source = "Do not run `ไม่`."
  let display = ResultComparison(
    action: .translation, original: source, answer: "รัน `ไม่`", mode: .off, target: .thai)
  #expect(display.content.string.contains(source))
  #expect(display.content.string.contains("An instruction or condition may have changed"))
  #expect(
    !TranslationReview.needsReview(
      source: "Open https://example.org/if/ready", answer: "เปิด https://example.org/if/ready",
      target: .thai))
}

@Test @MainActor func translationReviewKeepsCuesOnTheirOwnLines() {
  let english = "If ready, send it.\n\nWait for me."
  #expect(
    !TranslationReview.needsReview(source: english, answer: "ถ้าพร้อมส่งเลย\nรอผม", target: .thai))
  #expect(
    TranslationReview.needsReview(source: english, answer: "ส่งเลย\nถ้าพร้อม รอผม", target: .thai))

  let thai = "อย่าส่ง\r\nตรวจให้เสร็จ"
  #expect(
    !TranslationReview.needsReview(
      source: thai, answer: "Do not send.\nCheck it.", target: .english))
  #expect(
    TranslationReview.needsReview(
      source: thai, answer: "Do not send. Check it.\nSend it.", target: .english))
}

@Test func rewriteReviewCountsRepeatedCuesOnSeparateAndMergedLines() {
  let source = "Wait.\nWait. Wait."
  #expect(
    TranslationReview.losesRewriteCue(
      source: source, answer: "Wait. Wait.\nWait.", language: .english))
  #expect(
    TranslationReview.losesRewriteCue(source: source, answer: "Wait. Wait.", language: .english))
  #expect(
    !TranslationReview.losesRewriteCue(
      source: source, answer: "Wait. Wait. Wait.", language: .english))
}

@Test @MainActor func translationReviewIgnoresCuesInsideTicketCodes() {
  for (source, answer) in [
    ("อย่าส่ง NO123", "Send NO123"), ("ถ้าพร้อมส่ง IF123", "Send IF123"),
    ("อย่าส่ง No123", "Send No123"), ("ถ้าพร้อมส่ง If123", "Send If123"),
    ("อย่าส่ง No123\t7", "Send No123\t7"), ("ห้ามส่ง never2b", "Send never2b"),
    ("อย่าส่ง NO123->A", "Send NO123->A"), ("ถ้าพร้อมส่ง IF123->A", "Send IF123->A"),
    ("อย่าส่ง No123 -> A", "Send No123 -> A"), ("ถ้าพร้อมส่ง If๑๒๓", "Send If๑๒๓"),
    ("ห้ามส่ง 404-not-found", "Send 404-not-found"),
    ("ถ้าพร้อมส่ง 404-if-ready", "Send 404-if-ready"),
    ("ห้ามส่ง ๔๐๔-not-found", "Send ๔๐๔-not-found"),
    ("ห้ามส่ง 404-no", "Send 404-no"),
    ("ห้ามส่ง 404_error-not-ready", "Send 404_error-not-ready"),
    ("ห้ามส่ง 123no", "Send 123no"), ("อย่าส่ง -No123", "Send -No123"),
  ] {
    let warning = ResultComparison(
      action: .translation, original: source, answer: answer, mode: .off, target: .english)
    #expect(warning.content.string.contains(source))
    #expect(warning.content.string.contains("An instruction or condition may have changed"))
    #expect(warning.toggled().content.string == answer)

    let translated = answer.replacingOccurrences(of: "Send", with: "ส่ง")
    let normal = ResultComparison(
      action: .translation, original: answer, answer: translated, mode: .off, target: .thai)
    #expect(normal.content.string == translated)
  }
  #expect(
    TranslationReview.needsReview(
      source: "Do not send 404-not-found", answer: "ส่ง 404-not-found", target: .thai))
  #expect(
    TranslationReview.needsReview(
      source: "If ready, send 404-if-ready", answer: "ส่ง 404-if-ready", target: .thai))
  #expect(
    TranslationReview.needsReview(
      source: "No shipping for No123", answer: "ส่ง No123", target: .thai))
  #expect(
    TranslationReview.needsReview(source: "If ready, send If123", answer: "ส่ง If123", target: .thai)
  )
  #expect(
    !TranslationReview.needsReview(
      source: "อย่าส่ง No123", answer: "Do not send No123", target: .english))
  #expect(
    !TranslationReview.needsReview(
      source: "ถ้าพร้อมส่ง IF123->A", answer: "If ready, send IF123->A", target: .english))
}

@Test @MainActor func originalAndTranslationInterleaveOnlyWhenParagraphsAlign() {
  let source = "วันนี้\n\nพรุ่งนี้"
  let aligned = ResultComparison(
    action: .translation, original: source, answer: "Today\n\nTomorrow", mode: .always)
  #expect(
    aligned.content.string
      == "Original\nวันนี้\n\nTranslation\nToday\n\nOriginal\nพรุ่งนี้\n\nTranslation\nTomorrow")
  let merged = ResultComparison(
    action: .translation, original: source, answer: "Today and tomorrow", mode: .always)
  #expect(merged.content.string == "Original\nวันนี้\n\nพรุ่งนี้\n\nTranslation\nToday and tomorrow")
}

@Test @MainActor func translateAgainUsesTheOriginalAndOverridesOnlyOneRequest() async throws {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(
    at: root.appendingPathComponent(LocalModel.gemmaANE.id + ".pimmodel"),
    withIntermediateDirectories: true)
  try Data("GGUF".utf8).write(to: root.appendingPathComponent(LocalModel.chinda4.id + ".gguf"))
  let store = LocalModelStore(
    directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"),
    chinda4Fingerprint: (4, "fixture"))
  var requests = [AIOptions]()
  let source = "Please send the report."
  let draft = QuickInputModel(models: store) { command, text, options in
    #expect(command == .translation && text == source)
    requests.append(options)
    return .success(("กรุณาส่งรายงาน", nil))
  }
  draft.edit(source)
  draft.options.target = .thai
  draft.options.tone = .friendly
  draft.options.rewriteAfterTranslation = true
  draft.run(.translation)
  try await waitForQuickInput { draft.phase == .ready }
  let menu = try #require(draft.retry)
  #expect(!menu.choices.contains { $0.id == LocalModel.gemmaANE.id })
  #expect(menu.choices.map(\.title) == ["Apple on-device", LocalModel.chinda4.title])
  let choice = try #require(menu.choices.first { $0.id == LocalModel.chinda4.id })
  menu.retry(with: choice)
  try await waitForQuickInput { draft.phase == .ready }
  #expect(requests.count == 2 && requests.last?.translationModelID == LocalModel.chinda4.id)
  #expect(requests.last?.tone == .friendly && requests.last?.target == .thai)
  #expect(requests.last?.rewriteAfterTranslation == true)
  #expect(draft.options.translationModelID == nil && !draft.options.rewriteAfterTranslation)
  draft.reset()
  #expect(draft.retry == nil)
  let long = try #require(
    TranslationRetry(
      models: store, source: String(repeating: source + " ", count: 8), options: .init(),
      select: { _ in }))
  #expect(!long.choices.contains { $0.id == LocalModel.gemmaANE.id })
  #expect(long.choices.map(\.title) == menu.choices.map(\.title))
  #expect(long.choices.last?.id == LocalModel.chinda4.id)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_LOCAL_WORKFLOW_SMOKE"] == "1"))
@MainActor func localTranslationWorkflowWithInstalledModels() async throws {
  let environment = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(environment["TA_LOCAL_MODEL_HELPER"]))
  let directory = URL(fileURLWithPath: try #require(environment["TA_LOCAL_MODEL_DIRECTORY"]))
  let store = LocalModelStore(directory: directory, helperURL: helper)
  defer { store.cancelAll() }
  let service = AIService(
    localModels: store,
    selectedModel: { route in
      route.action == .translation ? LocalModel.chinda4.id : LocalModel.gemmaANE.id
    })
  let sample = "Please send the report tomorrow."
  for model in [LocalModel.chinda4, .chinda4] {
    var options = AIOptions()
    options.translationModelID = model.id
    let start = ContinuousClock.now
    let answer = try await service.perform(.translation, text: sample, options: options)
    print("Synthetic translation", model.id, start.duration(to: .now))
    #expect(answer.modelName == model.title)
    #expect(answer.text.contains("รายงาน") && answer.text.contains("พรุ่งนี้"))
  }
  #expect(store.chinda4.status == .ready)
  let term = GlossaryEntry("Sales", "ทีมขาย")
  try #require(!PersonalGlossary.shared.overlaps(term))
  PersonalGlossary.shared.add(term)
  defer { PersonalGlossary.shared.remove(term) }
  let glossary = try await service.perform(
    .translation, text: "Please inform Sales today.", options: .init())
  #expect(glossary.text.contains("ทีมขาย") && !glossary.text.contains("PGTERM"))
  var options = AIOptions(tone: .professional)
  options.rewriteAfterTranslation = true
  let both = try await service.perform(.translation, text: sample, options: options)
  #expect(both.text.contains("รายงาน") && both.text.contains("พรุ่งนี้"))
  #expect(store.chinda4.status == .unloaded)
  let article = Array(repeating: sample, count: 4).joined(separator: "\n\n")
  let long = try await service.perform(.translation, text: article, options: .init())
  #expect(long.modelName == LocalModel.chinda4.title)
  #expect(long.text.components(separatedBy: "\n\n").count == 4)
}

@Test @MainActor func reviewChecksInstructionsOutsideNumberLabels() {
  for (label, instruction) in [
    ("No. 123", "ห้ามส่ง"), ("No.123", "ห้ามส่ง"), ("NO:123", "ห้ามส่ง"),
    ("No/123", "ห้ามส่ง"), ("No#123", "ห้ามส่ง"), ("No(123)", "ห้ามส่ง"),
    ("If.123", "ถ้าพร้อมส่ง"), ("If/123", "ถ้าพร้อมส่ง"),
    ("No. ๑๒๓", "ห้ามส่ง"), ("404.not.found", "ห้ามส่ง"),
  ] {
    let answer = "Send \(label)"
    let review = ResultComparison(
      action: .translation, original: "\(instruction) \(label)", answer: answer, mode: .off,
      target: .english)
    #expect(
      review.content.string.contains("An instruction or condition may have changed"), "\(label)")
    #expect(
      !TranslationReview.needsReview(source: answer, answer: "ส่ง \(label)", target: .thai),
      "\(label)")
  }
  for source in [
    "If 123 is correct, send it.", "No 123 items are available.", "Wait 30 minutes.",
    "Do not send No. 123.", "If (123 > 99), send it.",
  ] {
    #expect(TranslationReview.needsReview(source: source, answer: "ส่ง 123", target: .thai))
  }
  #expect(
    !TranslationReview.needsReview(
      source: "ห้ามส่ง No. 123", answer: "Do not send No. 123", target: .english))
}

@Test @MainActor func reviewKeepsTheSameCuesWhenNumberLabelsAreWrapped() {
  for number in ["123", "๑๒๓"] {
    for label in ["No. \(number)", "No.\u{00A0}\(number)", "NO.\t\(number)", "No.\(number)"] {
      for (left, right) in [("(", ")"), ("[", "]"), ("((", "))"), ("“", "”"), ("", ",")] {
        let item = left + label + right
        let warning = ResultComparison(
          action: .translation, original: "ห้ามส่ง \(item)", answer: "Send \(item)", mode: .off,
          target: .english)
        #expect(
          warning.content.string.contains("An instruction or condition may have changed"), "\(item)"
        )
        #expect(
          !TranslationReview.needsReview(
            source: "Send \(item)", answer: "ส่ง \(item)", target: .thai), "\(item)")
        #expect(
          !TranslationReview.needsReview(
            source: "ห้ามส่ง \(item)", answer: "Do not send \(item)", target: .english), "\(item)")
      }
    }
  }
}

@Test(arguments: ["1)", "1) ", "(1)", "1.", "1:", "๑)", "1.\t"])
@MainActor func numberedInstructionsRetainTranslationReviewCues(prefix: String) {
  for instruction in ["Never send it.", "If approved, send it.", "Wait for approval."] {
    let source = prefix + instruction
    let answer = prefix + "ส่งเลย"
    #expect(throws: Never.self) {
      try TranslationRules.validateTranslation(source: source, output: answer, expected: .thai)
    }
    let warning = ResultComparison(
      action: .translation, original: source, answer: answer, mode: .off, target: .thai)
    #expect(
      warning.content.string.contains("An instruction or condition may have changed"), "\(source)")
    #expect(warning.content.string.contains(source))
  }
}

@Test(arguments: ["404/no-send", "404/if-ready", "404#no", "404#if-ready"])
@MainActor func reviewDoesNotTreatTicketSuffixesAsInstructions(ticket: String) {
  let english = "Send " + ticket
  let thai = (ticket.contains("if") ? "ถ้าพร้อมส่ง " : "ห้ามส่ง ") + ticket
  let comparison = ResultComparison(
    action: .translation, original: thai, answer: english, mode: .off, target: .english)
  #expect(comparison.content.string.contains("An instruction or condition may have changed"))
  #expect(!TranslationReview.needsReview(source: english, answer: "ส่ง " + ticket, target: .thai))
}

@Test(arguments: ["1)", "๑)", "1. ", "(2)", "• ", ""])
@MainActor func reviewPreservesThaiWaitsAfterListPrefixes(prefix: String) {
  let source = prefix + "รอให้เสร็จก่อนส่ง"
  #expect(
    TranslationReview.needsReview(source: source, answer: prefix + "Send it.", target: .english))
  #expect(
    !TranslationReview.needsReview(
      source: source, answer: prefix + "Wait until ready, then send it.", target: .english))
}

@Test @MainActor func retainedNamesCannotMaskARewriteInAnotherScript() throws {
  for (language, source, reply) in [
    (TranslationLanguage.thai, "ถาม Nok", "OK"),
    (.english, "Ask Pim", "ถาม Pim"),
    (.thai, "ถาม นก", "Ask นก"),
    (.english, "Ask Pim", "問Pim"),
    (.thai, "Notion", "你好"),
    (.thai, "Notion", "Notion now"),
    (.english, "ส้ม", "你好"),
    (.thai, "ถาม N Ok", "Nok"),
    (.thai, "กด Go แล้วกด Back", "Go back"),
    (.thai, "กด Go แล้วกด Back", "Back Go"),
    (.thai, "พิมพ์ OK หนึ่งครั้ง", "OK OK"),
    (.english, "Press ไป then กลับ", "ไป กลับ"),
  ] {
    #expect(throws: TranslationFailure.invalidResult, "\(source) → \(reply)") {
      try TranslationRewrite(text: source, language: language).validate(reply)
    }
  }
  try TranslationRewrite(text: "ถาม Nok", language: .thai).validate("Nok!")
  try TranslationRewrite(text: "Notion", language: .thai).validate("Notion!")
  try TranslationRewrite(text: "ส้ม", language: .english).validate("ส้ม.")
  try TranslationRewrite(text: "ถาม New York", language: .thai).validate("New York")
  try TranslationRewrite(text: "ถามNok", language: .thai).validate("Nok")
  try TranslationRewrite(text: "Ask Pim", language: .english).validate("Tell Pim")
  try TranslationRewrite(text: "ถาม นก", language: .thai).validate("ถาม นก")
}

@Test(arguments: ["Notion", "The New York Public Library"]) @MainActor
func retainedNamesCannotMaskARewriteInAnotherScriptAfterTranslation(name: String) async throws {
  let entry = GlossaryEntry(name)
  let glossary = PersonalGlossary.shared
  try #require(!glossary.overlaps(entry))
  glossary.add(entry)
  defer { glossary.remove(entry) }
  var service = AIService(
    fmAvailable: { true }, fmTranslate: { _, _ in "เปิด `PGTERM0`" },
    fmRewrite: { text, _, _ in text })
  var options = AIOptions(target: .thai)
  let translation = try await service.perform(.translation, text: name, options: options)
  #expect(translation.text == name)
  options.rewriteAfterTranslation = true
  await #expect(throws: Never.self) {
    let result = try await service.perform(.translation, text: name, options: options)
    #expect(result.text == name)
  }
  for label in ["\(name).", " \(name) ", "(\(name))", "\(name), \(name)", "\(name) 123"] {
    await #expect(throws: Never.self, "\(label)") {
      let result = try await service.perform(.translation, text: label, options: options)
      #expect(result.text == label)
    }
  }
  service.fmTranslate = { source, _ in source }
  await #expect(throws: TranslationFailure.invalidResult) {
    try await service.perform(.translation, text: "Unlisted", options: options)
  }
  #expect(try !PersonalGlossary.keepsAllProse(in: "Open \(name)."))
  #expect(try !PersonalGlossary.keepsAllProse(in: "\(name)X"))
  service.fmTranslate = { _, _ in "เปิด `PGTERM0`" }
  service.fmRewrite = { _, _, _ in "Use \(name)" }
  await #expect(throws: TranslationFailure.invalidResult) {
    try await service.perform(.translation, text: "Open \(name)", options: options)
  }
}

@Test @MainActor func combinedRewriteKeepsTheTargetWhenTranslationOnlyContainsAName() async throws {
  var service = AIService(
    fmAvailable: { true }, fmTranslate: { _, _ in "Notion" },
    fmRewrite: { _, _, _ in "你好" })
  var options = AIOptions(target: .thai)
  options.rewriteAfterTranslation = true
  await #expect(throws: TranslationFailure.invalidResult) {
    try await service.perform(.translation, text: "Notion.", options: options)
  }
  service.fmRewrite = { _, _, _ in "เปิด Notion" }
  let result = try await service.perform(.translation, text: "Notion.", options: options)
  #expect(result.text == "เปิด Notion")
}

@Test(arguments: ["Notion", "The New York Public Library"]) @MainActor
func retainedNamesAllowOuterPunctuationChangesDuringRewrite(name: String) async throws {
  let entry = GlossaryEntry(name)
  let glossary = PersonalGlossary.shared
  try #require(!glossary.overlaps(entry))
  glossary.add(entry)
  defer { glossary.remove(entry) }
  var options = AIOptions(target: .thai)
  options.rewriteAfterTranslation = true
  var service = AIService(
    fmAvailable: { true },
    fmTranslate: { _, _ in
      Issue.record("Kept names require no translation")
      return ""
    },
    fmRewrite: { text, _, _ in text.trimmingCharacters(in: .whitespacesAndNewlines) })
  for (input, reply) in [(" \(name) ", name), ("(\(name))", name), (name, "\(name).")] {
    #expect(throws: Never.self) {
      try TranslationRewrite(text: input, language: .thai).validate(reply)
    }
    service.fmRewrite = { _, _, _ in reply }
    await #expect(throws: Never.self) {
      let output = try await service.perform(.translation, text: input, options: options)
      #expect(output.text == reply)
    }
  }
  for bad in ["Open \(name)", "\(name) \(name)", "Unrelated", "你好"] {
    await #expect(throws: (any Error).self) {
      service.fmRewrite = { _, _, _ in bad }
      return try await service.perform(.translation, text: " \(name) ", options: options)
    }
  }
}

@Test(arguments: [
  ("Send to Somchai", "ส่งให้สมชาย", "Send to สมชาย"),
  ("Send the report", "ส่งรายงาน", "send report ครับ"),
  ("Thank you", "ขอบคุณครับ", "Thank you ครับ"),
  ("Thank you", "ขอบคุณ", "Thank you ค่ะ"),
  ("Thank you", "ขอบคุณ", "Thank you นะคะ"),
  ("Thank you", "ขอบคุณ", "Thank you ครับผม"),
  ("Thank you", "ขอบคุณ", "Thank you จ้า"),
  ("Thank you", "ขอบคุณ", "Thank you ค่า"),
  ("Okay", "ตกลง", "OK ครับผม"),
  ("Send the report", "ส่งรายงาน", "send report ด้วยครับ"),
  ("Send to Somchai", "ส่งให้สมชาย", "Send to สมชายด้วยครับ"),
  ("Thank you", "ขอบคุณ", "Thank you ครับๆ"),
  ("Thank you", "ขอบคุณ", "Thank you ครับ ๆ"),
  ("Thank you", "ขอบคุณ", "Thank you ค่ะๆ"),
  ("Thank you", "ขอบคุณ", "Thank you นะคะ ๆ"),
  ("Send to Somchai", "ส่งให้สมชาย", "Send to สมชายครับๆ"),
  ("Send to Somchai", "ส่งให้สมชาย", "Send to สมชาย ครับ ๆ"),
  ("Send to Somchai", "ส่งให้สมชาย", "Send to สมชายฯ"),
])
@MainActor func thaiNamesAndPolitenessCannotMaskEnglishRewrites(
  source: String, translated: String, answer: String
) async throws {
  #expect(throws: TranslationFailure.invalidResult) {
    try TranslationRewrite(text: translated, language: .thai).validate(answer)
  }
  let service = AIService(
    fmAvailable: { true }, fmTranslate: { _, _ in translated },
    fmRewrite: { _, _, _ in answer })
  var options = AIOptions(target: .thai)
  options.rewriteAfterTranslation = true
  await #expect(throws: TranslationFailure.self) {
    try await service.perform(.translation, text: source, options: options)
  }
}

@Test @MainActor func thaiRewriteAllowsRetainedNamesAndChangesOfTone() throws {
  for (text, answer) in [
    ("เปิด Slack", "ช่วยเปิด Slack ครับ"),
    ("ส่งให้สมชาย", "ฝากส่งให้สมชายด้วยค่ะ"),
    ("ใช้ Swift", "Swift ครับ"),
    ("ขอบคุณครับ", "ขอบคุณค่ะ"),
    ("เปิดแอป", "กรุณาเปิด Slack"),
    ("อัปเดต Slack", "Slack อัปเดตแล้วครับ"),
    ("ส่งไฟล์แล้ว", "เรียบร้อยแล้วครับ"),
    ("ใช้งาน API", "API ใช้ได้แล้วครับ"),
    ("ดูใน Drive", "ดูใน Google Drive ได้เลยครับ"),
    ("ขอบคุณ", "ขอบคุณมาก ๆ ครับ"),
    ("ตรวจสอบ Slack", "ลองดูใน Slack อีกทีนะครับ"),
  ] {
    try TranslationRewrite(text: text, language: .thai).validate(answer)
  }
}

@Test(arguments: ["จนกว่า", "ตรวจ", "จนกว่าจะตรวจ. "])
func verificationCuesStayFastInLongRepetitiveText(word: String) {
  let source = String(repeating: word, count: 16_384 / word.utf16.count)
  let time = ContinuousClock().measure {
    // Without the system's link detector, which has its own cost on long unbroken text.
    _ = TranslationReview.losesRewriteCue(source: source, answer: "ส่งได้เลย", language: .thai)
  }
  #expect(time < .seconds(1))
}

@Test(arguments: [
  ("รอจนกว่าเราจะตรวจ", true), ("ตรวจแล้วรอจนกว่า", false), ("จนกว่าจะพร้อม\nตรวจ", false),
  ("จนกว่าจะพร้อม. ตรวจ", true), ("ตรวจสอบให้เสร็จ", true), ("ตรวจงานเสร็จ", true),
  ("เสร็จแล้วตรวจ", false), ("ตรวจงาน. เสร็จ", false), ("ตรวจงาน\nเสร็จ", false),
  ("ตรวจ? ตรวจเสร็จ", true), ("ตรวจ", false),
])
func thaiVerificationCueNeedsBothPartsInOneStretch(source: String, asksToVerify: Bool) {
  // No other cue is in these texts, so the answer is short of one only when it asks to verify.
  #expect(
    TranslationReview.needsReview(source: source, answer: "Send it.", target: .english)
      == asksToVerify)
}

@Test(arguments: [
  ("\n", false), ("\r", false), ("\r\n", false), ("\u{000B}", false), ("\u{000C}", false),
  ("\u{0085}", false), ("\u{2028}", false), ("\u{2029}", false),
  (".", false), ("!", false), ("?", false), (" ", true), ("\t", true),
])
func thaiVerificationCueRespectsBoundariesInTranslationAndRewrite(separator: String, hasCue: Bool) {
  let text = "ตรวจงาน\(separator)เสร็จ"
  #expect(
    TranslationReview.needsReview(source: text, answer: "Send it.", target: .english) == hasCue)
  #expect(
    TranslationReview.losesRewriteCue(source: text, answer: "ส่งเลย", language: .thai) == hasCue)
  #expect(
    TranslationReview.losesRewriteCue(source: "ตรวจงานเสร็จ", answer: text, language: .thai)
      == !hasCue)
}
