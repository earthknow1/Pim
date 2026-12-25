import Foundation
import Testing

@testable import TypingAssistantCore

@Test func translationDeterminesTheSourceIncludingShortText() {
  #expect(TranslationRules.sourceLanguage(for: "hello") == .english)
  #expect(TranslationRules.sourceLanguage(for: "สวัสดี") == .thai)
  #expect(TranslationRules.sourceLanguage(for: "ช่วยตรวจ pull request นี้ก่อนส่งให้ทีม") == .thai)
  #expect(TranslationRules.sourceLanguage(for: "12345 🎉 `npm test` https://example.com") == nil)
}

@Test func translationKeepsProseNextToTechnicalFragments() {
  let thai = "ส่งรายงาน2ฉบับของRUN-123ก่อน10:20:00นะครับ"
  let english = "Send 2 reports for RUN-123 before 10:20:00."
  #expect(TranslationRules.sourceLanguage(for: thai) == .thai)
  #expect(TranslationRules.sourceLanguage(for: english) == .english)
  #expect(TranslationRules.sourceLanguage(for: "yes/no.") == .english)
  #expect(throws: Never.self) {
    try TranslationRules.validate(source: thai, output: english)
    try TranslationRules.validate(source: english, output: thai)
  }
}

@Test func translationRejectsInvalidOrDamagedResults() {
  let source = "เปิด https://example.com แล้วรัน `npm test`"
  #expect(throws: Never.self) {
    try TranslationRules.validate(
      source: source, output: "Open https://example.com and run `npm test`")
  }
  for output in [
    "", "Open https://example.com", "Open `npm test`\u{0001}",
    String(repeating: "a", count: 32_769),
  ] {
    #expect(throws: TranslationFailure.self) {
      try TranslationRules.validate(source: source, output: output)
    }
  }
  #expect(throws: TranslationFailure.self) {
    try TranslationRules.validate(
      source: "Please send the report tomorrow morning.",
      output: "Please send the report tomorrow morning.")
  }
}

@Test func rewriteRequiresProseWhenSourceContainsInstructionsAroundAPath() throws {
  for source in [
    "If the test fails send me /tmp/out.log. If it passes don't send anything.",
    "ถ้าทดสอบไม่ผ่านให้ส่ง /tmp/out.log ถ้าผ่านแล้วไม่ต้องส่ง",
  ] {
    #expect(throws: TranslationFailure.invalidResult) {
      try TranslationRules.validateRewrite(source: source, output: "/tmp/out.log")
    }
    try TranslationRules.validateRewrite(source: source, output: source)
  }
  try TranslationRules.validateRewrite(source: "/tmp/out.log", output: "/tmp/out.log")
}

@Test func rewriteValidationPreservesFragmentsAndBlocksLanguageFlips() {
  let source = "ช่วยตรวจ https://example.com และ `npm test` ด้วยครับ"
  #expect(throws: Never.self) {
    try TranslationRules.validateRewrite(
      source: source,
      output: "รบกวนช่วยตรวจสอบ https://example.com และ `npm test` ด้วยนะครับ")
  }
  #expect(throws: TranslationFailure.self) {
    try TranslationRules.validateRewrite(
      source: source,
      output: "Please review https://example.com and `npm test`.")
  }
  #expect(throws: TranslationFailure.self) {
    try TranslationRules.validateRewrite(
      source: "Please send me the meeting notes by Friday.",
      output: "ส่งสรุปการประชุมมาให้ฉันภายในวันศุกร์")
  }
  #expect(throws: TranslationFailure.self) {
    try TranslationRules.validateRewrite(
      source: source, output: "รบกวนช่วยตรวจสอบ https://example.com ด้วยนะครับ")
  }
}

@Test(arguments: [
  "`make test`", "```sh\nmake test\n```", "https://example.com/a/1", "/var/log/test.log",
  "RUN-12345-67890", "2026-12-12T10:20:00+07:00", "1,250.50",
])
func translationAndRewritePreserveEveryOccurrence(of fragment: String) {
  let source = "Check \(fragment) before and \(fragment) after."
  #expect(throws: Never.self) {
    try TranslationRules.validate(
      source: source, output: "ตรวจ \(fragment) ก่อน และ \(fragment) หลัง")
  }
  #expect(throws: TranslationFailure.invalidResult) {
    try TranslationRules.validate(source: source, output: "ตรวจ \(fragment) ทั้งก่อนและหลัง")
  }
  #expect(throws: TranslationFailure.invalidResult) {
    try TranslationRules.validateRewrite(source: source, output: "Check \(fragment) twice.")
  }
}

@Test func protectedFragmentsAreComparedAsWholeTokens() {
  for (source, changed) in [
    ("Send 10 files.", "Send 100 files."),
    ("Set -10 degrees.", "Set 10 degrees."),
    ("At 10:20:00", "At 10 :20:00"),
    ("Open /var/log/auth.log", "Open /var/ log/auth.log"),
    ("Open Application/TypingAssistant", "Open Application /TypingAssistant"),
    ("RUN-12345-67890", "RUN-12345 -67890"),
    ("See https://example.com", "See https://example.com/other"),
  ] {
    #expect(throws: TranslationFailure.invalidResult) {
      try TranslationRules.validateRewrite(source: source, output: changed)
    }
  }
}

@Test func rewriteRejectsAConfidentSwitchToAnUnrelatedLanguage() {
  let draft = "I haven't approved this yet. Let me check with the team first."
  for output in [
    "Я не присоединяюсь к этому, но посмотрю на команду.",
    "объясните, что мы говорили yesterday, хотите ли вы продолжить или ожидать?",
  ] {
    #expect(throws: TranslationFailure.invalidResult) {
      try TranslationRules.validateRewrite(source: draft, output: output)
    }
  }
  #expect(throws: Never.self) {
    try TranslationRules.validateRewrite(
      source: "please check `Добрый день` and send it",
      output: "Please check `Добрый день` and send it.")
    try TranslationRules.validateRewrite(
      source: "ช่วยตรวจเอกสารให้หน่อยครับ", output: "รบกวนตรวจเอกสารใน Slack ให้หน่อยครับ")
  }
}

@Test(arguments: [
  ("Bonjour, pouvez-vous relire ce document ?", "fr"),
  ("こんにちは、確認をお願いします。", "ja"),
  ("Hola, ¿cómo estás?", "es"),
  ("Привет, как дела?", "ru"),
  ("Hi", "en"),
  ("ช่วยส่งไฟล์ให้หน่อยครับ", "th"),
])
func translationRecognizesAdditionalSourcesAndChecksTheActualTarget(text: String, code: String)
  throws
{
  let source = try #require(TranslationRules.sourceLanguage(for: text))
  #expect(source.identifier == code)
  try TranslationRules.validateTranslation(
    source: text, output: "Bitte senden Sie mir den Bericht bis morgen.",
    expected: .init(identifier: "de"))
  #expect(throws: TranslationFailure.invalidResult) {
    try TranslationRules.validateTranslation(
      source: text, output: "Please send me the report by tomorrow.",
      expected: .init(identifier: "ja"))
  }
}

@Test func multilingualDetectionPreservesTheExistingBilingualRoutes() throws {
  let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("docs/evals/local-models-2026-12")
  for name in ["cases", "holdout", "check"] {
    let data = try String(contentsOf: folder.appendingPathComponent("\(name).tsv"), encoding: .utf8)
    for line in data.split(separator: "\n").dropFirst() {
      let row = line.split(separator: "\t")
      let id = row[0].split(separator: "-")
      let expected = String(id[id[0] == "rw" ? 1 : 0])
      #expect(
        TranslationRules.sourceLanguage(for: String(row[1]))?.identifier == expected, "\(row[0])")
    }
  }
}

@Test func translationsRejectInventedNumbersAndLinks() throws {
  let original = "Please confirm meeting 1 at 16:30 on 11 December 2026."
  for extra in ["2027", "https://unrelated.example", "2", "16:30"] {
    #expect(throws: TranslationFailure.invalidResult) {
      try TranslationRules.validateTranslation(
        source: original, output: "กรุณายืนยันการประชุม 1 วันที่ 11 ธันวาคม 2026 เวลา 16:30 \(extra)",
        expected: .thai)
    }
  }
  try TranslationRules.validateTranslation(
    source: original, output: "กรุณายืนยันการประชุม 1 วันที่ 11 ธันวาคม 2026 เวลา 16:30",
    expected: .thai)
}

@Test func translatedOutputCannotLoseAllProseOrEchoTheWrongLanguage() throws {
  for result in ["12", "Please send 12 files.", " Please send 12 files. "] {
    #expect(throws: TranslationFailure.invalidResult) {
      try TranslationRules.validateTranslation(
        source: "Please send 12 files.", output: result, expected: .thai)
    }
  }
  try TranslationRules.validateTranslation(
    source: "Please send 12 files.", output: "กรุณาส่งไฟล์ 12 ไฟล์", expected: .thai)
}

@Test(arguments: [
  "Please call tomorrow at 09:00.", "Please call tomorrow. See https://example.org",
])
func rewriteRejectsInventedProtectedContent(output: String) {
  #expect(throws: TranslationFailure.invalidResult) {
    try TranslationRules.validateRewrite(source: "Please call tomorrow.", output: output)
  }
}

@Test func linksAreFoundByTheirShape() {
  for text in [
    "https://example.com", "see HTTP://EXAMPLE.COM/a", "www.example.com", "example.com",
    "anna@example.com", "mailto:anna@example.com", "my-bank.app", "ไปที่my-bank.app นะ",
    "(login.dev)", "x.shop/pay", "ร้านค้า.ไทย", "ตัวอย่าง.คอม", "пример.рф", "例子.中国",
    "xn--e1afmkfd.xn--p1ai", "file:///tmp/a", "tel://123", "http://127.0.0.1:8080", "\u{1F600}.la",
    "a.b.example.photography", "evil.App", "192.168.0.1/pay", "Open 192.168.0.1.",
    "tel:+66812345678",
  ] {
    #expect(TranslationRules.hasLink(text), "\(text)")
  }
  for text in [
    "", "สวัสดี", "Please rewrite this.", "3.5 kg", "10.30 a.m.", "v1.2.3", "e.g. this", "U.S.A.",
    "พ.ศ. 2569", "น.ส.สมหญิง", "เสร็จแล้ว.ขอบคุณ", "wait...what", "One. Two.", "@anna", "a@b",
    "50% / 20", "and/or",
  ] {
    #expect(!TranslationRules.hasLink(text), "\(text)")
  }
}
