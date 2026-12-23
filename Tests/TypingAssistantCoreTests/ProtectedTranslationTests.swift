import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test(arguments: [("−10", "10"), (".5", "5"), ("15%", "15")])
@MainActor func damagedNumericValuesAreRepairedBeforeTranslationAndRejectedInRewrite(
  value: String, damaged: String
) async throws {
  let source = "Set the limit to \(value)."
  let answer = try await ProtectedTranslation.run(source, target: .thai) { input in
    if input == source { return "กำหนดขีดจำกัดเป็น \(damaged)" }
    return "กำหนดขีดจำกัดเป็น `REF0`"
  }
  #expect(answer == "กำหนดขีดจำกัดเป็น \(value)")
  #expect(throws: TranslationFailure.invalidResult) {
    try TranslationRules.validateRewrite(source: source, output: "Use a limit of \(damaged).")
  }
  try TranslationRules.validateRewrite(source: source, output: "Use a limit of \(value).")
}

@Test @MainActor func wordedTimesCanRetryWithoutAllowingNewNumbersOrLinks() async throws {
  var retries = 0
  let source = "วันนี้มีประชุมตอนบ่ายสอง"
  let answer = try await ProtectedTranslation.run(
    source, target: .english,
    spellingNumbers: {
      retries += 1
      return "There is a meeting at two this afternoon."
    }, perform: { _ in "There is a meeting at 2 PM today." }
  )
  #expect(answer == "There is a meeting at two this afternoon.")
  for draft in ["There is a meeting at 3 PM.", "Visit https://invalid.example"] {
    await #expect(throws: CommandStatus.translationMismatch) {
      try await ProtectedTranslation.run(
        source, target: .english,
        spellingNumbers: {
          retries += 1
          return "There is a meeting at 4 PM."
        }, perform: { _ in draft }
      )
    }
  }
  #expect(retries == 2)
}

@Test @MainActor func translationRetriesOnlyTheDamagedLiteralsAndRestoresEveryOccurrence()
  async throws
{
  let source = "Check ticket PO-742 before 16:30.\nVisit https://example.org before 16:30."
  var calls: [String] = []
  let answer = try await ProtectedTranslation.run(source, target: .thai) { input in
    calls.append(input)
    if input == source {
      return "ตรวจ PO-742 ก่อน 4:30 น.\nเปิด https://example.org ก่อน 16:30"
    }
    #expect(
      input
        == "Check ticket PO-742 before `REF0:16:30`.\nVisit https://example.org before `REF1:16:30`."
    )
    return "ตรวจ PO-742 ก่อน `REF0:16:30`\nเปิด https://example.org ก่อน `REF1:16:30`"
  }
  #expect(answer == "ตรวจ PO-742 ก่อน 16:30\nเปิด https://example.org ก่อน 16:30")
  #expect(calls.count == 2)
}

@Test @MainActor func translationRepairsChangedTicketLettersEvenWhenTheNumbersMatch() async throws {
  let source = "Check AB123 and AB123 on 2026-12-15 at https://example.org/AB123."
  let answer = try await ProtectedTranslation.run(source, target: .thai) { input in
    if input == source {
      return "ตรวจ AB123 และ CD123 วันที่ 2026-12-15 ที่ https://example.org/AB123"
    }
    #expect(input == "Check `REF0` and `REF1` on 2026-12-15 at https://example.org/AB123.")
    return "ตรวจ `REF0` และ `REF1` วันที่ 2026-12-15 ที่ https://example.org/AB123"
  }
  #expect(answer == "ตรวจ AB123 และ AB123 วันที่ 2026-12-15 ที่ https://example.org/AB123")
}

@Test @MainActor func translationRepairsSingleLetterTicketPrefixes() async throws {
  let answer = try await ProtectedTranslation.run("Check A123", target: .thai) { input in
    if input == "Check A123" { return "ตรวจ B123" }
    #expect(input == "Check `REF0`")
    return "ตรวจ `REF0`"
  }
  #expect(answer == "ตรวจ A123")
}

@Test @MainActor func translationRejectsShortAnswersInTheWrongScript() async throws {
  for (source, output, target) in [
    ("Send 12.", "Sent 12.", TranslationLanguage.thai),
    ("ส่ง 12", "ส่งแล้ว 12", .english),
    ("Send กบ", "Sent กบ", .thai),
    ("ส่ง AI", "ส่งมา AI", .english),
    ("Open", "開く", .thai),
    ("เปิด", "開く", .english),
  ] {
    await #expect(throws: TranslationFailure.invalidResult) {
      try await ProtectedTranslation.run(source, target: target) { _ in output }
    }
  }
  for (source, output, target) in [
    ("Open Slack", "เปิด Slack", TranslationLanguage.thai),
    ("Use AI", "ใช้ AI", .thai),
    ("Send กบ", "ส่ง กบ", .thai),
    ("ส่ง AI", "Send AI", .english),
    ("ส่ง กบ", "Send กบ", .english),
  ] {
    let answer = try await ProtectedTranslation.run(source, target: target) { _ in output }
    #expect(answer == output)
  }
}

@Test @MainActor func translationKeepsDatesAndNumbersInAnOCRDocument() async throws {
  let source = "Meeting on\n, 2027\nAt 1, 2027, at 1\na.m.\n1. Check www.example.org."
  let result = try await ProtectedTranslation.run(source, target: .thai) { input in
    if input == source {
      return "ประชุมวันที่ 1 มกราคม 2027 เวลา 01.00 น.\n1. ตรวจ www.example.org"
    }
    #expect(input.contains("At `REF1`, `REF2`, at `REF3`"))
    return "ประชุมปี `REF0`\nวันที่ `REF1` ปี `REF2` เวลา `REF3` น.\n`REF4`. ตรวจ www.example.org"
  }
  #expect(result == "ประชุมปี 2027\nวันที่ 1 ปี 2027 เวลา 1 น.\n1. ตรวจ www.example.org")
}

@Test @MainActor func translationHandlesThaiTimeAndDoesNotTrustUserMarkers() async throws {
  let text = "ประชุมตอน 16:30 น. ที่ `REF0`"
  let answer = try await ProtectedTranslation.run(text, target: .english) { input in
    if input == text { return "Meeting at 4:30 PM in `REF0`." }
    let marker = try #require(input.split(separator: " ").dropFirst().first)
    #expect(marker != "`REF0`")
    return "Meeting at \(marker) in `REF0`."
  }
  #expect(answer == "Meeting at 16:30 in `REF0`.")
}

@Test(arguments: [
  "Send the report now.", "Send `REF0:16:30` `REF0:16:30`.", "Send at REF0.", "Send at `REF44`.",
  "Send at `REF0:16:30` and 5.", "Send at `REF0:16:30` or `REF1:16:30`.",
  "Send at `REF0:16:30` or REFabc.",
])
@MainActor func translationRejectsUnreliableRepairs(output: String) async {
  var attempts = 0
  await #expect(throws: CommandStatus.translationMismatch) {
    try await ProtectedTranslation.run("ส่งรายงานเวลา 16:30 น.", target: .english) { _ in
      attempts += 1
      return attempts == 1 ? "Send the report at 4:30 PM." : output
    }
  }
  #expect(attempts == 2)
}

@Test @MainActor func translationDoesNotRetrySuccessOrUnrelatedErrors() async throws {
  var calls = 0
  let source = "Please send the report tomorrow morning. There are 12 files."
  #expect(
    try await ProtectedTranslation.run(source, target: .thai) { _ in
      calls += 1
      return "กรุณาส่งรายงานพรุ่งนี้เช้า มีไฟล์ทั้งหมด 12 ไฟล์"
    } == "กรุณาส่งรายงานพรุ่งนี้เช้า มีไฟล์ทั้งหมด 12 ไฟล์")
  await #expect(throws: TranslationFailure.invalidResult) {
    try await ProtectedTranslation.run(source, target: .thai) { _ in
      calls += 1
      return source
    }
  }
  await #expect(throws: CommandStatus.modelFailed) {
    try await ProtectedTranslation.run(source, target: .thai) { _ in
      calls += 1
      throw CommandStatus.modelFailed
    }
  }
  await #expect(throws: CommandStatus.translationMismatch) {
    try await ProtectedTranslation.run("Please send the files.", target: .thai) { _ in
      calls += 1
      return "กรุณาส่งไฟล์ 13 ไฟล์"
    }
  }
  #expect(calls == 4)
}

@Test @MainActor func translationCancelsBeforeOrDuringRecovery() async throws {
  for stopAfter in 1...2 {
    var calls = 0
    let task = Task { @MainActor in
      try await ProtectedTranslation.run("Meet at 16:30.", target: .thai) { _ in
        calls += 1
        if calls == stopAfter { withUnsafeCurrentTask { $0?.cancel() } }
        return calls == 1 ? "พบกันเวลา 4:30 น." : "พบกันเวลา `REF0:16:30`"
      }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(calls == stopAfter)
  }
}

@Test(arguments: [
  "https://example.org/status", "PO-742", "/tmp/draft.txt", "`make test`", "10:20:00",
])
@MainActor func translationRestoresMissingProtectedFragmentsWithoutChangingAnother(fragment: String)
  async throws
{
  let source = "Please check \(fragment) after reviewing 12 pending tasks."
  let answer = try await ProtectedTranslation.run(source, target: .thai) { part in
    if part == source { return "กรุณาตรวจสอบหลังจากตรวจงานที่ค้างอยู่ 12 งาน" }
    let marker = fragment == "10:20:00" ? "`REF0:10:20:00`" : "`REF0`"
    #expect(part == "Please check \(marker) after reviewing 12 pending tasks.")
    return "เมื่อตรวจงานที่ค้างอยู่ 12 งานแล้ว ให้ตรวจสอบ \(marker)"
  }
  #expect(answer == "เมื่อตรวจงานที่ค้างอยู่ 12 งานแล้ว ให้ตรวจสอบ \(fragment)")
}

@Test @MainActor func translationRejectsInventedLinksAndOnlyRetriesOnce() async throws {
  var calls = 0
  await #expect(throws: CommandStatus.translationMismatch) {
    try await ProtectedTranslation.run("Please send your report.", target: .thai) { _ in
      calls += 1
      return "กรุณาส่งรายงานที่ https://example.org"
    }
  }
  #expect(calls == 1)
  let link = "https://example.org/report"
  await #expect(throws: CommandStatus.translationMismatch) {
    try await ProtectedTranslation.run("Please open \(link).", target: .thai) { _ in
      calls += 1
      return "กรุณาเปิดลิงก์ https://example.org/other"
    }
  }
  #expect(calls == 3)
}

@Test @MainActor func translationRejectsOversizedRecoveryAndPropagatesBackendLimits() async throws {
  let text = String(repeating: "7 ", count: 3_000) + "items"
  var calls = 0
  await #expect(throws: CommandStatus.translationMismatch) {
    try await ProtectedTranslation.run(text, target: .thai) { _ in
      calls += 1
      return "รายการสินค้า"
    }
  }
  #expect(calls == 1)
  await #expect(throws: CommandStatus.modelInputTooLong) {
    try await ProtectedTranslation.run("Meet at 16:30.", target: .thai) { _ in
      calls += 1
      if calls == 2 { return "พบกันเวลา 4:30 น." }
      throw CommandStatus.modelInputTooLong
    }
  }
  #expect(calls == 3)
}

@Test @MainActor func translationNeverRetriesBackendTimeoutsOrPublishesTheDamagedDraft() async {
  for timeoutOn in 1...2 {
    var calls = 0
    await #expect(throws: URLError(.timedOut)) {
      try await ProtectedTranslation.run("Report 17 is ready.", target: .thai) { _ in
        calls += 1
        if calls == timeoutOn { throw URLError(.timedOut) }
        return "รายงานฉบับที่ 71 พร้อมแล้ว"
      }
    }
    #expect(calls == timeoutOn)
  }
}

@Test @MainActor func longOCRRetryValidatesTheCompleteDocumentAndLeavesOtherNumbersUntouched()
  async throws
{
  let paragraph = "Please check the meeting notes at www.example.org and review agenda item 7.\n"
  let translated = "โปรดตรวจรายงานการประชุมที่ www.example.org และทบทวนวาระที่ 7\n"
  let original = String(repeating: paragraph, count: 30) + "Meeting time\n16:30"
  let body = String(repeating: translated, count: 30)
  var calls = 0
  let answer = try await ProtectedTranslation.run(original, target: .thai) { input in
    calls += 1
    if input == original { return body + "เวลาประชุม 4:30 น." }
    #expect(input == String(repeating: paragraph, count: 30) + "Meeting time\n`REF0:16:30`")
    return body + "เวลาประชุม `REF0:16:30`"
  }
  #expect(calls == 2)
  #expect(answer == body + "เวลาประชุม 16:30")
}

@Test @MainActor func wordedAmountsCanRetryAlongsideAnExistingTicketAndTime() async throws {
  let source = "Please send PO-572 to two managers before 14:30."
  var tries = 0
  let answer = try await ProtectedTranslation.run(
    source, target: .thai,
    spellingNumbers: {
      tries += 1
      return "กรุณาส่ง PO-572 ให้ผู้จัดการสองคนก่อน 14:30"
    },
    perform: { _ in "กรุณาส่ง PO-572 ให้ผู้จัดการ 2 คนก่อน 14:30" }
  )
  #expect(answer == "กรุณาส่ง PO-572 ให้ผู้จัดการสองคนก่อน 14:30")
  #expect(tries == 1)
  for invalid in ["ส่งให้ผู้จัดการสองคนก่อน 14:30", "ส่ง PO-572 ให้ผู้จัดการ 2 คนก่อน 14:30"] {
    await #expect(throws: CommandStatus.translationMismatch) {
      try await ProtectedTranslation.run(
        source, target: .thai, spellingNumbers: { invalid },
        perform: { _ in "ส่ง PO-572 ให้ผู้จัดการ 2 คนก่อน 14:30" })
    }
  }
}

@Test @MainActor func echoedTechnicalProseIsRetriedAndValidatedBeforeAndAfterRestoringTerms()
  async throws
{
  let input = "Display a 256-color preview in engine3."
  var calls = 0
  let result = try await ProtectedTranslation.run(input, target: .thai) { piece in
    calls += 1
    if piece == input { return input }
    #expect(piece == "Display a `REF0` preview in `REF1`.")
    return "แสดงตัวอย่างแบบ `REF0` ใน `REF1`"
  }
  #expect(calls == 2 && result == "แสดงตัวอย่างแบบ 256-color ใน engine3")
  for invalid in ["ตัวอย่าง `REF0`", "ตัวอย่าง `REF1` `REF1`", "ตัวอย่าง `REF0` `REF1` 9"] {
    await #expect(throws: TranslationFailure.invalidResult) {
      try await ProtectedTranslation.run(input, target: .thai) { $0 == input ? input : invalid }
    }
  }
  let url = "Read https://example.org/engine3 and `tool2 test`."
  await #expect(throws: TranslationFailure.invalidResult) {
    try await ProtectedTranslation.run(url, target: .thai) {
      #expect($0 == url)
      return url
    }
  }
}

@Test(arguments: ["NO123->A", "AB123->CD456", "A123->B123", "ABC123→A"])
@MainActor func translationRepairsTicketPrefixesOnEitherSideOfAnArrow(ticket: String)
  async throws
{
  let source = "Check " + ticket
  var calls = 0
  let answer = try await ProtectedTranslation.run(source, target: .thai) { input in
    calls += 1
    if input == source { return "ตรวจ X" + ticket.dropFirst() }
    return input.replacingOccurrences(of: "Check", with: "ตรวจ")
  }
  #expect(calls == 2)
  #expect(answer == "ตรวจ " + ticket)
}
