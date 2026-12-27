import AppKit
import SwiftUI
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test @MainActor func resultGlossaryRequiresConfirmationAndKeepsSelectionPrivate() throws {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  let glossary = PersonalGlossary()
  var events = [DiagnosticEvent]()
  let trace = CommandTrace(.translation) { events.append($0) }
  let board = NSPasteboard.general.changeCount
  let panel = AIFloatingPanel()
  defer { panel.orderOut(nil) }
  var scroll: NSScrollView?
  let result = SelectableResultTextView(
    content: ResultComparison.prose("เปิด Notion"), isScrollable: false,
    glossary: glossary, onMount: { scroll = $0 })
  let host = NSHostingView(rootView: result)
  panel.contentView = host
  panel.setContentSize(NSSize(width: 320, height: 60))
  panel.orderFrontRegardless()
  host.layoutSubtreeIfNeeded()
  let view = try #require(scroll?.documentView as? NSTextView)
  let range = (view.string as NSString).range(of: "Notion")
  let event = try #require(
    NSEvent.mouseEvent(
      with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
  func menu() -> NSMenu? {
    view.delegate?.textView?(view, menu: NSMenu(), for: event, at: range.location)
  }
  try CommandTrace.$current.withValue(trace) {
    view.setSelectedRange(range)
    let confirmation = try #require(menu()?.items.first?.submenu)
    #expect(confirmation.items.first?.title == "Keep “Notion”")
    #expect(glossary.entries.isEmpty)
    view.setSelectedRange(NSRange(location: 0, length: 0))
    confirmation.performActionForItem(at: 0)
    #expect(glossary.entries.isEmpty)
    view.setSelectedRange(range)
    let current = try #require(menu()?.items.first?.submenu)
    current.performActionForItem(at: 0)
    #expect(glossary.entries == [GlossaryEntry("Notion")])
    #expect(menu()?.items.isEmpty == true)
  }
  #expect(events.isEmpty && NSPasteboard.general.changeCount == board)
  #expect(view.string == "เปิด Notion")
}

@Test @MainActor func personalGlossaryAcceptsOnlyExplicitUnambiguousEntries() {
  let glossary = PersonalGlossary()
  let entry = GlossaryEntry(" Sales ", " ทีมขาย ")
  glossary.add(entry)
  glossary.add(GlossaryEntry("Pim V4"))
  for invalid in [
    GlossaryEntry(""), GlossaryEntry("Sales"), GlossaryEntry("ทีมขาย", "Sales team"),
    GlossaryEntry("Team", "Squad"), GlossaryEntry("ทีม", "กลุ่ม"),
    GlossaryEntry("Pim\nApp"), GlossaryEntry("Pim\u{200D}"),
    GlossaryEntry("`Pim`"), GlossaryEntry("https://example.org"), GlossaryEntry("PO-741"),
    GlossaryEntry("14:30"), GlossaryEntry("V4", "รุ่นสี่"),
    GlossaryEntry(String(repeating: "a", count: 81)),
  ] { glossary.add(invalid) }
  #expect(glossary.entries == [GlossaryEntry("Sales", "ทีมขาย"), GlossaryEntry("Pim V4")])
  glossary.remove(entry)
  #expect(glossary.entries == [GlossaryEntry("Pim V4")])
}

@Test @MainActor func personalGlossaryLeavesEmptyAndUnmatchedRequestsAlone() async throws {
  let text = "pim Pimples Pim4 Pim_site site_Pim `Pim` /tmp/Pim https://example.org/Pim Pim-742"
  for entries in [[], [GlossaryEntry("Pim")]] {
    var calls = 0
    let answer = try await PersonalGlossary.translate(text, target: .thai, entries: entries) {
      input in
      calls += 1
      #expect(input == text)
      return "unchanged backend path"
    }
    #expect(answer == "unchanged backend path" && calls == 1)
  }
}

@Test @MainActor func personalGlossaryPreservesNamesAndTranslatesPairsBothWays() async throws {
  let entries = [GlossaryEntry("Pim"), GlossaryEntry("Sales", "ทีมขาย"), GlossaryEntry("Pim V4")]
  let suffix = "PO-123 16:30 `Pim` https://example.org/Pim /tmp/Pim"
  let result = try await PersonalGlossary.translate(
    "Send Pim and Pim V4 to Sales. Pim \(suffix)", target: .thai, entries: entries
  ) { input in
    #expect(input == "Send `PGTERM0` and `PGTERM1` to `PGTERM2`. `PGTERM3` \(suffix)")
    return "ให้`PGTERM2`รับ `PGTERM0` และ `PGTERM1` จาก `PGTERM3` \(suffix)"
  }
  #expect(result == "ให้ทีมขายรับ Pim และ Pim V4 จาก Pim \(suffix)")
  let english = try await PersonalGlossary.translate(
    "ช่วยส่งให้ทีมขายก่อน", target: .english, entries: entries
  ) { input in
    #expect(input == "ช่วยส่งให้`PGTERM0`ก่อน")
    return "Please send it to `PGTERM0` first."
  }
  #expect(english == "Please send it to Sales first.")
}

@Test @MainActor func personalGlossaryCanResolveAnEntireSelectionWithoutGeneratingText()
  async throws
{
  let entries = [GlossaryEntry("พิม", "Pim"), GlossaryEntry("Swift")]
  let result = try await PersonalGlossary.translate(
    "Pim + พิม / Swift 12", target: .thai, entries: entries
  ) { _ in
    Issue.record("No prose remains to translate")
    return ""
  }
  #expect(result == "พิม + พิม / Swift 12")
}

@Test @MainActor func personalGlossaryRestoresNamesAfterTheStandardLiteralRetry() async throws {
  var calls = 0
  let result = try await PersonalGlossary.translate(
    "Open Pim at 16:30", target: .thai, entries: [GlossaryEntry("Pim")]
  ) { input in
    try await ProtectedTranslation.run(input, target: .thai) { attempt in
      calls += 1
      if calls == 1 { return "เปิด `PGTERM0` เวลา 16:03" }
      #expect(attempt == "Open `PGTERM0` at `REF0:16:30`")
      return "เปิด `PGTERM0` เวลา `REF0:16:30`"
    }
  }
  #expect(result == "เปิด Pim เวลา 16:30" && calls == 2)
}

@Test(arguments: [
  "เปิด 12", "เปิด `PGTERM0` `PGTERM0` 12", "เปิด PGTERM0 12", "เปิด `PGTERM1` 12",
  "เปิด `PGTERM0` 12 pg-term", "เปิด `PGTERM0`", "เปิด `PGTERM0` 13", "เปิด `PGTERM0` 12 12",
  "เปิด `PGTERM0` 12 PO-332", "เปิด `PGTERM0` 12 https://example.org", "`PGTERM0` 12",
  "เปิด `PGTERM0`` 12", "เปิด `PGTERM0`Tools 12", "เปิด `PGTERM0` Pim 12",
])
@MainActor func personalGlossaryRejectsMissingOrMalformedResults(answer: String) async {
  await #expect(throws: CommandStatus.translationMismatch) {
    try await PersonalGlossary.translate(
      "Open Pim 12", target: .thai, entries: [GlossaryEntry("Pim")]
    ) { _ in answer }
  }
}

@Test @MainActor func personalGlossaryRejectsLostProtectedTextAndConflictingMarkers() async {
  for literal in ["PO-321", "https://example.org", "`open Pim`", "/tmp/file", "`PGTERM0`"] {
    await #expect(throws: CommandStatus.translationMismatch) {
      try await PersonalGlossary.translate(
        "Open Pim \(literal)", target: .thai, entries: [GlossaryEntry("Pim")]
      ) { _ in "เปิด `PGTERM0`" }
    }
  }
}

@Test @MainActor func personalGlossaryPropagatesModelErrorsAndCancellation() async {
  let entries = [GlossaryEntry("Pim")]
  await #expect(throws: CommandStatus.modelInputTooLong) {
    try await PersonalGlossary.translate("Open Pim", target: .thai, entries: entries) { _ in
      throw CommandStatus.modelInputTooLong
    }
  }
  let task = Task { @MainActor in
    try await PersonalGlossary.translate("Open Pim", target: .thai, entries: entries) { _ in
      withUnsafeCurrentTask { $0?.cancel() }
      return "เปิด `PGTERM0`"
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test @MainActor func personalGlossaryChecksExactSpellingAndCountsAfterPolishing() throws {
  let entries = [GlossaryEntry("Pim"), GlossaryEntry("ทีมขาย", "Sales")]
  let source = "Pim ให้ทีมขายลองใช้ Pim"
  try PersonalGlossary.validateRewrite(
    source: source, output: "ให้ทีมขายลองใช้ Pim จาก Pim", entries: entries)
  for output in [
    "Pim ให้ลองใช้ Pim", "Pim ให้ Sales ลองใช้ Pim", "Pim ให้ทีมขายลองใช้",
    "Pim ให้ทีมขายลองใช้ pim", "Pim ให้ทีมขายลองใช้ PimTools", "Pim ให้ทีมขายลองใช้ Pim Pim",
    "Pim ให้ทีมขายลองใช้ `Pim`",
  ] {
    #expect(throws: CommandStatus.translationMismatch) {
      try PersonalGlossary.validateRewrite(source: source, output: output, entries: entries)
    }
  }
}

@Test @MainActor func personalGlossaryChecksTermsThatSpanPassageBoundaries() throws {
  let entries = [GlossaryEntry("Sales team", "ทีมขาย")]
  let source = "Contact the Sales team"
  try PersonalGlossary.validateJoined(
    source: source, output: "ติดต่อทีมขาย", target: .thai, entries: entries)
  #expect(throws: CommandStatus.translationMismatch) {
    try PersonalGlossary.validateJoined(
      source: source, output: "ติดต่อฝ่ายขาย", target: .thai, entries: entries)
  }
}

@Test(arguments: [
  ("- Notion\n- Notion", "- Notion\n- Notion"),
  ("Notion\nNotion", "Notion\nNotion"),
  ("Notion\tNotion", "Notion\tNotion"),
  ("PC\nPC", "PC\nPC"), ("PC\tPC", "PC\tPC"),
  ("PC\nGPT", "PC\nGPT"), ("GPT\tPC", "GPT\tPC"),
  ("The New York Public Library\tSales", "The New York Public Library\tทีมขาย"),
  ("The New York Public Library\nSales", "The New York Public Library\nทีมขาย"),
])
@MainActor func personalGlossaryKeepsNamesInListsAndTables(text: String, expected: String)
  async throws
{
  let entries = [
    GlossaryEntry("PC"), GlossaryEntry("Notion"), GlossaryEntry("The New York Public Library"),
    GlossaryEntry("Sales", "ทีมขาย"),
  ]
  let glossary = PersonalGlossary.shared
  try #require(!entries.contains { glossary.overlaps($0) })
  for entry in entries { glossary.add(entry) }
  defer { for entry in entries { glossary.remove(entry) } }
  let service = AIService(
    fmAvailable: { false },
    fallbackTranslate: { _, _ in
      Issue.record("A list of saved names needs no model")
      return ""
    })
  var options = AIOptions(target: .thai)
  options.isScreenshot = true
  let result = try await service.perform(.translation, text: text, options: options)
  #expect(result.text == expected)
}

@Test @MainActor func personalGlossaryChecksEveryRetainedScreenshotCell() throws {
  let entries = [GlossaryEntry("PC")]
  for source in ["PC\nPC", "PC\tPC", "PC\nGPT", "GPT\tPC"] {
    #expect(throws: Never.self) {
      try PersonalGlossary.validateJoined(
        source: source, output: source, target: .thai, entries: entries, screenshot: true)
    }
  }
  for (source, wrong) in [
    ("PC\nPC", "PC\n"), ("PC\tPC", "PC\tpc"), ("PC\nGPT", "PC\nPC"),
    ("GPT\tPC", "PC\tGPT"), ("PC\nGPT", "PC\nGPT\nGPT"),
    ("PC\tGPT\tOpen report", "PC\tGPT\tOpen report"),
    ("PC\tGPT\tOpen report", "PC\tGPT\tOpen"), ("PC\nSend the report", "PC\n"),
  ] {
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: source, output: wrong, target: .thai, entries: entries, screenshot: true)
    }
  }
  #expect(throws: TranslationFailure.invalidResult) {
    try PersonalGlossary.validateJoined(
      source: "PC\nGPT", output: "PC\nGPT", target: .thai, entries: entries)
  }
}

@Test @MainActor func personalGlossaryRestoresAdjacentTermsThatFormALongerName() async throws {
  let entries = [
    GlossaryEntry("Notion"), GlossaryEntry("Notion Sales"), GlossaryEntry("Sales", "ทีมขาย"),
  ]
  let source = "Notion ทีมขาย"
  #expect(throws: Never.self) {
    try PersonalGlossary.validateJoined(
      source: source, output: "Notion Sales", target: .english, entries: entries)
  }
  let result = try await PersonalGlossary.translate(source, target: .english, entries: entries) {
    _ in
    Issue.record("Both terms resolve locally")
    return ""
  }
  #expect(result == "Notion Sales")
  try PersonalGlossary.validateJoined(
    source: "Notion Sales, Notion ทีมขาย", output: "Notion Sales, Notion Sales",
    target: .english, entries: entries)
  try PersonalGlossary.validateJoined(
    source: result, output: result, target: .thai, entries: entries)
  for output in ["Notion", "Notion Sales Sales", "Notion ทีมขาย", "NotionSales"] {
    #expect(throws: CommandStatus.translationMismatch) {
      try PersonalGlossary.validateJoined(
        source: source, output: output, target: .english, entries: entries)
    }
  }
}

@Test @MainActor func personalGlossaryDistinguishesTrailingUnderscoresFromIdentifiers()
  async throws
{
  let entries = [GlossaryEntry("Atlas_")]
  let text = "Atlas_!"
  let result = try await PersonalGlossary.translate(text, target: .thai, entries: entries) {
    input in
    Issue.record("Unexpected model input: \(input)")
    return input
  }
  #expect(result == text)
  let identifiers = "Atlas_site Atlas_4 Atlas__ site_Atlas_"
  _ = try await PersonalGlossary.translate(identifiers, target: .thai, entries: entries) { input in
    #expect(input == identifiers)
    return input
  }
}

@Test @MainActor func personalGlossaryPreservesTrailingUnderscoreBeforeAttachedThai() async throws {
  let text = "ใช้ Atlas_ครับ"
  let result = try await PersonalGlossary.translate(
    text, target: .thai, entries: [GlossaryEntry("Atlas_")]
  ) { input in
    #expect(input == "ใช้ `PGTERM0`ครับ")
    return input
  }
  #expect(result == text)
  await #expect(throws: CommandStatus.translationMismatch) {
    try await PersonalGlossary.translate(
      text, target: .thai, entries: [GlossaryEntry("Atlas_")]
    ) { _ in
      "ใช้ AtlasXครับ"
    }
  }
  let direct = "ใช้ Atlasครับ"
  let preserved = try await PersonalGlossary.translate(
    direct, target: .thai, entries: [GlossaryEntry("Atlas")]
  ) { input in
    #expect(input == "ใช้ `PGTERM0`ครับ")
    return input
  }
  #expect(preserved == direct)
}

@Test @MainActor func personalGlossaryRejectsUntranslatedProseAroundRestoredCompounds() throws {
  let thaiEntries = [
    GlossaryEntry("Notion"), GlossaryEntry("Notion ทีมขาย"), GlossaryEntry("Sales", "ทีมขาย"),
  ]
  for (source, output) in [
    ("Notion Sales Open", "Notion ทีมขาย Opened"),
    ("Notion Sales Open", "Notion ทีมขาย Open"),
  ] {
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: source, output: output, target: .thai, entries: thaiEntries)
    }
  }
  try PersonalGlossary.validateJoined(
    source: "Notion Sales Open", output: "Notion ทีมขาย เปิด", target: .thai,
    entries: thaiEntries)
  let englishEntries = [
    GlossaryEntry("Notion"), GlossaryEntry("Notion Sales"), GlossaryEntry("Sales", "ทีมขาย"),
  ]
  #expect(throws: TranslationFailure.invalidResult) {
    try PersonalGlossary.validateJoined(
      source: "Notion ทีมขาย เปิด", output: "Notion Sales เปิด", target: .english,
      entries: englishEntries)
  }
  try PersonalGlossary.validateJoined(
    source: "Notion ทีมขาย เปิด", output: "Notion Sales Open", target: .english,
    entries: englishEntries)
}

@Test @MainActor func personalGlossaryStillRejectsUntranslatedProseAndDamagedLiterals() {
  let entries = [GlossaryEntry("Notion"), GlossaryEntry("Sales", "ทีมขาย")]
  for (source, output) in [
    ("Open Notion", "Open Notion"), ("Notions", "Notions"), ("notion", "notion"),
    ("Notion 12", "Notion 13"), ("Open Sales", "Open ทีมขาย"), ("Open Sales", "ทีมขาย"),
    ("Notion Sales 12", "Notion ทีมขาย 13"),
  ] {
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: source, output: output, target: .thai, entries: entries)
    }
  }
  for (source, output) in [("Sales", "Sales"), ("Notion", "Notion Notion")] {
    #expect(throws: CommandStatus.translationMismatch) {
      try PersonalGlossary.validateJoined(
        source: source, output: output, target: .thai, entries: entries)
    }
  }
}

@Test @MainActor func personalGlossaryKeepsProductNamesAlongsideTranslatedProse() throws {
  let entries = [GlossaryEntry("Sales", "ทีมขาย")]
  try PersonalGlossary.validateJoined(
    source: "Use Sales in Chrome DevTools", output: "ใช้ ทีมขาย ใน Chrome DevTools",
    target: .thai, entries: entries)
  #expect(throws: TranslationFailure.invalidResult) {
    try PersonalGlossary.validateJoined(
      source: "Use Sales today", output: "Used ทีมขาย today", target: .thai, entries: entries)
  }
}

@Test @MainActor func personalGlossaryProtectsThaiNamesEndingInAnUnderscore() async throws {
  let text = "ใช้ ไทย_ครับ"
  let entries = [GlossaryEntry("ไทย_")]
  let result = try await PersonalGlossary.translate(text, target: .thai, entries: entries) {
    input in
    #expect(input == "ใช้ `PGTERM0`ครับ")
    return input
  }
  #expect(result == text)
  await #expect(throws: CommandStatus.translationMismatch) {
    try await PersonalGlossary.translate(text, target: .thai, entries: entries) { _ in
      "ใช้ ไทยXครับ"
    }
  }
  let identifiers = "ไทย_site ไทย_4 ไทย__ site_ไทย_"
  _ = try await PersonalGlossary.translate(identifiers, target: .thai, entries: entries) {
    input in
    #expect(input == identifiers)
    return input
  }
}

@Test @MainActor func personalGlossaryRejectsExtraProseOnKeptOnlyLines() throws {
  let notion = [GlossaryEntry("Notion")]
  for output in ["Notion Wrong", "Notion Opened"] {
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: "Notion", output: output, target: .thai, entries: notion)
    }
  }
  for (source, output) in [
    ("Notion 16:30", "Notion 16:30 Wrong"),
    ("• Notion", "• Notion Wrong"),
    ("Notion PO-123", "Notion PO-123 Wrong"),
  ] {
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: source, output: output, target: .thai, entries: notion)
    }
  }
  for (source, output) in [
    ("Notion", "Notion"),
    ("• Notion", "• Notion"),
    ("Notion 16:30", "Notion 16:30"),
    ("Notion PO-123", "Notion PO-123"),
    ("Notion Notion", "Notion Notion"),
    ("Notion\nNotion", "Notion\nNotion"),
  ] {
    try PersonalGlossary.validateJoined(
      source: source, output: output, target: .thai, entries: notion)
  }
  let thai = [GlossaryEntry("ไทย")]
  try PersonalGlossary.validateJoined(
    source: "ไทย", output: "ไทย", target: .english, entries: thai)
  for output in ["ไทย Wrong", "ไทย ผิด"] {
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: "ไทย", output: output, target: .english, entries: thai)
    }
  }
  let pair = [GlossaryEntry("Sales", "ทีมขาย")]
  try PersonalGlossary.validateJoined(
    source: "ทีมขาย", output: "ทีมขาย", target: .thai, entries: pair)
  #expect(throws: TranslationFailure.invalidResult) {
    try PersonalGlossary.validateJoined(
      source: "ทีมขาย", output: "ทีมขาย Wrong", target: .thai, entries: pair)
  }
  try PersonalGlossary.validateJoined(
    source: "Use Sales today", output: "ใช้ ทีมขาย วันนี้", target: .thai, entries: pair)
}

@Test @MainActor func personalGlossaryRetriesKeptListWithExtraProse() async throws {
  let entry = GlossaryEntry("Notion")
  let glossary = PersonalGlossary.shared
  try #require(!glossary.overlaps(entry))
  glossary.add(entry)
  defer { glossary.remove(entry) }
  var inputs = [String]()
  let service = AIService(
    fmAvailable: { false },
    fallbackTranslate: { input, _ in
      inputs.append(input)
      if input.contains("PGTERM0") { return "• `PGTERM0` Wrong\n• ไป" }
      return "• ไป"
    })
  var options = AIOptions(target: .thai)
  options.isScreenshot = true
  let answer = try await service.perform(.translation, text: "• Notion\n• Go", options: options)
  #expect(answer.text == "• Notion\n• ไป")
  #expect(!inputs.isEmpty && !answer.text.contains("Wrong"))
}

@Test @MainActor func personalGlossaryVerifiesOverlappingCompounds() async throws {
  let entries = [
    GlossaryEntry("Notion", "โนชั่น"),
    GlossaryEntry("Sales Team", "ทีมขาย"),
    GlossaryEntry("Notion Sales"),
  ]
  let source = "โนชั่น ทีมขาย"
  try PersonalGlossary.validateJoined(
    source: source, output: "Notion Sales Team", target: .english, entries: entries)
  try PersonalGlossary.validateJoined(
    source: "Notion ทีมขาย", output: "Notion Sales Team", target: .english, entries: entries)
  let result = try await PersonalGlossary.translate(source, target: .english, entries: entries) {
    _ in
    Issue.record("Both terms resolve locally")
    return ""
  }
  #expect(result == "Notion Sales Team")
  let translated = try await PersonalGlossary.translate(
    "ใช้ Notion ทีมขาย ที่ 16:30", target: .english, entries: entries
  ) { input in
    #expect(input == "ใช้ `PGTERM0` `PGTERM1` ที่ 16:30")
    return "Use `PGTERM0` `PGTERM1` at 16:30"
  }
  #expect(translated == "Use Notion Sales Team at 16:30")
  try PersonalGlossary.validateJoined(
    source: "Notion ทีมขาย, Notion ทีมขาย",
    output: "Notion Sales Team, Notion Sales Team", target: .english, entries: entries)
  for output in ["Notion Sales", "Notion Sales Team Notion", "Notion ทีมขาย", "NotionSales"] {
    #expect(throws: CommandStatus.translationMismatch) {
      try PersonalGlossary.validateJoined(
        source: source, output: output, target: .english, entries: entries)
    }
  }
  let thaiEntries = [
    GlossaryEntry("ฝ่ายขาย", "Sales"),
    GlossaryEntry("ทีม ขาย", "Sales Team"),
    GlossaryEntry("ฝ่ายขาย ทีม"),
  ]
  let thaiSource = "Sales Sales Team"
  try PersonalGlossary.validateJoined(
    source: thaiSource, output: "ฝ่ายขาย ทีม ขาย", target: .thai, entries: thaiEntries)
  try PersonalGlossary.validateJoined(
    source: "Sales Sales Team, Sales Sales Team",
    output: "ฝ่ายขาย ทีม ขาย, ฝ่ายขาย ทีม ขาย", target: .thai, entries: thaiEntries)
  let thaiResult = try await PersonalGlossary.translate(
    thaiSource, target: .thai, entries: thaiEntries
  ) { _ in
    Issue.record("Both terms resolve locally")
    return ""
  }
  #expect(thaiResult == "ฝ่ายขาย ทีม ขาย")
  try PersonalGlossary.validateJoined(
    source: "Use Sales Sales Team today", output: "ใช้ ฝ่ายขาย ทีม ขาย วันนี้",
    target: .thai, entries: thaiEntries)
  for output in ["ฝ่ายขาย ทีม", "ฝ่ายขาย ทีม ขาย ฝ่ายขาย", "Sales ทีม ขาย"] {
    #expect(throws: CommandStatus.translationMismatch) {
      try PersonalGlossary.validateJoined(
        source: thaiSource, output: output, target: .thai, entries: thaiEntries)
    }
  }
}

@Test @MainActor func personalGlossaryChecksProseOnPlainTranslations() async throws {
  let entries = [GlossaryEntry("Sales", "ทีมขาย")]
  for (source, output, target) in [
    ("Open Sales", "Opened `PGTERM0`", TranslationLanguage.thai),
    ("เปิด ทีมขาย", "เปิดแล้ว `PGTERM0`", .english),
  ] {
    await #expect(throws: CommandStatus.translationMismatch) {
      try await PersonalGlossary.translate(source, target: target, entries: entries) { _ in output }
    }
  }
  let translated = try await PersonalGlossary.translate(
    "Use Sales in Chrome DevTools", target: .thai, entries: entries
  ) { _ in "ใช้ `PGTERM0` ใน Chrome DevTools" }
  #expect(translated == "ใช้ ทีมขาย ใน Chrome DevTools")
}

@Test @MainActor func personalGlossaryRejectsAddedProseBesideKeptLines() async throws {
  let entries = [GlossaryEntry("Notion")]
  for (source, draft) in [
    ("• Notion\n• Go", "• `PGTERM0` Wrong\n• ไป"),
    ("Go\n\nNotion", "ไป\n`PGTERM0` Wrong"),
    ("Go\n\nNotion 16:30", "ไป\n\n`PGTERM0` ผิด 16:30"),
  ] {
    await #expect(throws: CommandStatus.translationMismatch) {
      try await PersonalGlossary.translate(source, target: .thai, entries: entries) { _ in draft }
    }
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: source, output: draft.replacingOccurrences(of: "`PGTERM0`", with: "Notion"),
        target: .thai, entries: entries)
    }
  }
  let translated = try await PersonalGlossary.translate(
    "• Notion\n• Go", target: .thai, entries: entries
  ) { _ in "• `PGTERM0`\n• ไป" }
  #expect(translated == "• Notion\n• ไป")
  try PersonalGlossary.validateJoined(
    source: "Notion\nOpen Pim", output: "เปิด Pim\nNotion", target: .thai,
    entries: entries + [GlossaryEntry("Pim")])
}

@Test @MainActor func personalGlossaryMatchesCanonicalSpellingsAcrossOverlappingTerms() throws {
  let entries = ["Café", "Café Sales", "Café Sales Team", "Café Store", "Sales", "Team"]
    .map { GlossaryEntry($0) }
  let compound = "Cafe\u{301} Sales Team"
  // The source takes the longest match. Validation can use either shorter prefix.
  try PersonalGlossary.validateRewrite(
    source: compound, output: "Café Sales Team", entries: entries)
  for split in ["Café, Sales, Team", "Café Sales, Team"] {
    try PersonalGlossary.validateRewrite(source: split, output: compound, entries: entries)
    #expect(throws: CommandStatus.translationMismatch) {
      try PersonalGlossary.validateRewrite(source: compound, output: split, entries: entries)
    }
  }
}

@Test @MainActor func personalGlossaryChecksManyMissingAndOverlappingTerms() throws {
  let groups = (0..<32).map { ["A\($0) B\($0)", "A\($0)", "B\($0)"] }
  let terms = groups.flatMap { $0 }
  let entries = (terms + ["Red Green", "Green Blue", "Red", "Blue"]).map { GlossaryEntry($0) }
  let source = terms.joined(separator: ", ")
  let output = groups.reversed().flatMap { [$0[0], $0[0]] }.joined(separator: ", ")
  try PersonalGlossary.validateRewrite(source: source, output: output, entries: entries)
  try PersonalGlossary.validateRewrite(
    source: "Red, Green Blue, " + source + ", Red Green, Blue",
    output: "Red Green Blue, " + output + ", Red Green, Blue", entries: entries)
  #expect(throws: CommandStatus.translationMismatch) {
    try PersonalGlossary.validateRewrite(
      source: source + ", Blue", output: output, entries: entries)
  }
  // Both compounds occur, but they cannot consume the same Green.
  #expect(throws: CommandStatus.translationMismatch) {
    try PersonalGlossary.validateRewrite(
      source: source + ", Red Green, Green Blue, Red, Blue",
      output: output + ", Red Green Blue, Red, Blue", entries: entries)
  }
  // Even when every spelling has spare occurrences, three slots cannot supply four compounds.
  #expect(throws: CommandStatus.translationMismatch) {
    try PersonalGlossary.validateRewrite(
      source: source + String(repeating: ", Red Green, Green Blue, Red, Blue", count: 2),
      output: output + String(repeating: ", Red Green Blue", count: 3), entries: entries)
  }
}

@Test @MainActor func personalGlossaryKeepsTheSameOverlappingSourcePhrase() async throws {
  let entries = [GlossaryEntry("Notion Sales"), GlossaryEntry("Sales Team")]
  let name = "Notion Sales Team"
  #expect(throws: Never.self) {
    try PersonalGlossary.validateRewrite(source: name, output: name, entries: entries)
  }
  #expect(throws: Never.self) {
    try PersonalGlossary.validateJoined(
      source: "ใช้ " + name, output: "Use " + name, target: .english, entries: entries)
  }
  await #expect(throws: Never.self) {
    let result = try await PersonalGlossary.translate(
      "ใช้ " + name, target: .english, entries: entries
    ) { masked in
      #expect(masked == "ใช้ `PGTERM0` Team")
      return "Use `PGTERM0` Team"
    }
    #expect(result == "Use " + name)
  }
  for wrong in ["Sales Team", "Notion Sales Team Sales Team", "Notion Sales Team Notion Sales"] {
    #expect(throws: CommandStatus.translationMismatch) {
      try PersonalGlossary.validateRewrite(source: name, output: wrong, entries: entries)
    }
  }
}

@Test @MainActor func personalGlossaryPreservesShadowedSuffixBesideAdjacentTerms() async throws {
  let entries = [
    GlossaryEntry("Notion"), GlossaryEntry("Notion Sales"), GlossaryEntry("Sales", "ทีมขาย"),
    GlossaryEntry("Sales 4"),
  ]
  let source = "Notion Sales 4, Notion ทีมขาย"
  let expected = "Notion Sales 4, Notion Sales"
  await #expect(throws: Never.self) {
    let answer = try await PersonalGlossary.translate(source, target: .english, entries: entries) {
      _ in
      Issue.record("Names and a number resolve locally")
      return ""
    }
    #expect(answer == expected)
  }
  #expect(throws: Never.self) {
    try PersonalGlossary.validateJoined(
      source: source, output: expected, target: .english, entries: entries)
  }
  #expect(throws: Never.self) {
    try PersonalGlossary.validateRewrite(
      source: "Notion Sales 4, Notion, Sales", output: expected, entries: entries)
  }
  for wrong in [
    "Notion Sales 5, Notion Sales", "Notion Sales 4, Notion Sales Sales",
    "Notion Sales 4, Notion", "Notion Sales 4, Notion ทีมขาย",
  ] {
    #expect(throws: (any Error).self) {
      try PersonalGlossary.validateJoined(
        source: source, output: wrong, target: .english, entries: entries)
    }
  }
}

@Test @MainActor func personalGlossaryAssignsCompoundsAcrossKeptAndTranslatedLines() async throws {
  let entries = [
    GlossaryEntry("Notion"), GlossaryEntry("Notion Sales"), GlossaryEntry("Sales", "ทีมขาย"),
  ]
  let source = "Notion ทีมขาย\nเปิด Notion Sales"
  let expected = "Notion Sales\nOpen Notion Sales"
  for (text, draft, output) in [
    (source, "`PGTERM0` `PGTERM1`\nOpen `PGTERM2`", expected),
    (
      "เปิด Notion Sales\nNotion ทีมขาย", "Open `PGTERM0`\n`PGTERM1` `PGTERM2`",
      "Open Notion Sales\nNotion Sales"
    ),
  ] {
    await #expect(throws: Never.self) {
      let answer = try await PersonalGlossary.translate(text, target: .english, entries: entries) {
        masked in
        #expect(masked == draft.replacingOccurrences(of: "Open", with: "เปิด"))
        return draft
      }
      #expect(answer == output)
    }
    #expect(throws: Never.self) {
      try PersonalGlossary.validateJoined(
        source: text, output: output, target: .english, entries: entries)
    }
  }
  await #expect(throws: CommandStatus.translationMismatch) {
    try await PersonalGlossary.translate(source, target: .english, entries: entries) { _ in
      "`PGTERM0` `PGTERM1` Wrong\nOpen `PGTERM2`"
    }
  }
  for wrong in ["Notion Sales Wrong\nOpen Notion Sales", "Notion\nOpen Sales Notion Sales"] {
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: source, output: wrong, target: .english, entries: entries)
    }
  }
}

@Test @MainActor func personalGlossaryReconsidersExactCountsOnTheWrongLines() throws {
  let entries = ["A", "B", "A B", "B A"].map { GlossaryEntry($0) }
  // Both longest-first readings have the right totals, but put B A in prose.
  try PersonalGlossary.validateJoined(
    source: "A, B A\nเปิด B, A B", output: "A B A\nOpen B A B", target: .english,
    entries: entries)
}

@Test(arguments: [
  ("Go\nPC", "ไป\nPC"), ("Go\tPC", "ไป\tPC"),
  ("PC\nGo", "PC\nไป"), ("PC\tGo", "PC\tไป"),
  ("PC\n\nGo\nPC", "PC\n\nไป\nPC"),
  ("GPT\tGo\nGo\tPC", "GPT\tไป\nไป\tPC"),
])
@MainActor func personalGlossaryKeepsScreenshotIdentifiersBesidePairs(
  source: String, expected: String
) async throws {
  let glossary = PersonalGlossary.shared
  let entry = GlossaryEntry("Go", "ไป")
  try #require(!glossary.overlaps(entry))
  glossary.add(entry)
  defer { glossary.remove(entry) }
  let service = AIService(
    fmAvailable: { false },
    fallbackTranslate: { _, _ in
      Issue.record("The saved pair and retained identifiers resolve locally")
      return ""
    })
  var options = AIOptions(target: .thai)
  options.isScreenshot = true
  let result = try await service.perform(.translation, text: source, options: options)
  #expect(result.text == expected)
}

@Test(arguments: ["\n", "\n\n"], [false, true])
@MainActor func personalGlossaryKeepsMarkedScreenshotIdentifiersBesidePairs(
  gap: String, automatic: Bool
) async throws {
  let glossary = PersonalGlossary.shared
  let entry = GlossaryEntry("Go", "ไป")
  try #require(!glossary.overlaps(entry))
  glossary.add(entry)
  defer { glossary.remove(entry) }
  let source = "• Go" + gap + "• GPT"
  let expected = "• ไป" + gap + "• GPT"
  var options = AIOptions(target: .thai)
  options.isScreenshot = true
  let service = AIService(
    automaticTranslation: { automatic }, lowLatency: { _ in { $0 } },
    fmAvailable: { false }, fallbackTranslate: { input, _ in input })
  let answer = try await service.perform(.translation, text: source, options: options)
  #expect(answer.text == expected)
  await #expect(throws: CommandStatus.translationMismatch) {
    try await PersonalGlossary.translate(source, target: .thai, screenshot: true) { input in
      input.replacingOccurrences(of: "GPT", with: "GTP")
    }
  }
  try PersonalGlossary.validateJoined(
    source: source, output: expected, target: .thai, screenshot: true)
  for wrong in ["• ไป" + gap + "• GTP", "• ไป" + gap + "• ", "• ไป" + gap + "• GPT extra"] {
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: source, output: wrong, target: .thai, screenshot: true)
    }
  }
  #expect(throws: TranslationFailure.invalidResult) {
    try PersonalGlossary.validateJoined(source: source, output: expected, target: .thai)
  }
}

@Test @MainActor func personalGlossaryDoesNotExemptOrdinaryTextBesidePairs() async throws {
  let glossary = PersonalGlossary.shared
  let entry = GlossaryEntry("Go", "ไป")
  try #require(!glossary.overlaps(entry))
  glossary.add(entry)
  defer { glossary.remove(entry) }
  let echo = AIService(fmAvailable: { false }, fallbackTranslate: { input, _ in input })
  var options = AIOptions(target: .thai)
  for source in ["Go\nPC", "Go\tPC", "Go PC"] {
    await #expect(throws: CommandStatus.translationMismatch) {
      try await echo.perform(.translation, text: source, options: options)
    }
  }
  options.isScreenshot = true
  for source in ["Go\nPC\nSend the report", "Go\tPC\tSend the report", "Go PC"] {
    await #expect(throws: CommandStatus.translationMismatch) {
      try await echo.perform(.translation, text: source, options: options)
    }
  }
  for (source, wrong) in [
    ("Go\nPC", "ไป\nอื่น"), ("Go\tPC", "ไป\tGPT"), ("Go\nPC", "ไป\nPC\nPC"),
    ("• Go\n• Send the report", "• ไป\n• Send the report"),
    ("• Go\n• PO-742 DO NOT SHIP", "• ไป\n• PO-742 DO NOT SHIP"),
    ("• Go\n• GPT\n• Send files", "• ไป\n• GPT\n• "),
    ("PC\tGo", "PC PC\tไป"), ("Go\tPC", "ไป\nPC"), ("Go\tPC\t12", "ไป\tPC\t13"),
    ("Go\nPC\nSend the report", "ไป\nPC\nSend the report"),
    ("Go\nPC\nSend the report", "ไป\nPC\n"),
  ] {
    #expect(throws: TranslationFailure.invalidResult, "Unexpected answer for \(source)") {
      try PersonalGlossary.validateJoined(
        source: source, output: wrong, target: .thai, screenshot: true)
    }
  }
}

@Test(arguments: [
  ("ทีมขาย 4", "Sales 4", "Sales 4", TranslationLanguage.english),
  ("ทีมขาย 4, Sales 4", "Sales 4, Sales 4", "Sales 4", .english),
  ("ทีมขาย 4\nSales 4", "Sales 4\nSales 4", "Sales 4", .english),
  ("Sales 4", "ทีมขาย 4", "ทีมขาย 4", .thai),
  ("4 ทีมขาย", "4 Sales", "4 Sales", .english),
  ("4 ทีมขาย, 4 Sales", "4 Sales, 4 Sales", "4 Sales", .english),
  ("4 Sales\n4 ทีมขาย", "4 Sales\n4 Sales", "4 Sales", .english),
  ("4 Sales", "4 ทีมขาย", "4 ทีมขาย", .thai),
  ("4 ทีมขาย 5", "4 Sales 5", "4 Sales 5", .english),
])
@MainActor func personalGlossaryDistinguishesAPairAndNumberFromALongerName(
  source: String, expected: String, name: String, target: TranslationLanguage
) async throws {
  let glossary = PersonalGlossary()
  glossary.add(GlossaryEntry("Sales", "ทีมขาย"))
  glossary.add(GlossaryEntry(name))
  try #require(glossary.entries.count == 2)
  #expect(throws: Never.self) {
    try PersonalGlossary.validateJoined(
      source: source, output: expected, target: target, entries: glossary.entries)
  }
  let answer = try await PersonalGlossary.translate(
    source, target: target, entries: glossary.entries
  ) { _ in
    Issue.record("Only the saved spellings and a protected number remain")
    return ""
  }
  #expect(answer == expected)
}

@Test @MainActor func personalGlossaryChecksNumbersAlongsideStandaloneTerms() async throws {
  let entries = [GlossaryEntry("Sales", "ทีมขาย"), GlossaryEntry("Sales 4")]
  let source = "ทีมขาย 4\nเปิด Sales 4"
  let expected = "Sales 4\nOpen Sales 4"
  #expect(throws: Never.self) {
    try PersonalGlossary.validateJoined(
      source: source, output: expected, target: .english, entries: entries)
  }
  for wrong in ["Sales", "Sales 5", "Sales 4 4", "Sales 4 Sales", "Sales 4 ทีมขาย", "Sales 4 Wrong"]
  {
    #expect(throws: (any Error).self) {
      try PersonalGlossary.validateJoined(
        source: "ทีมขาย 4", output: wrong, target: .english, entries: entries)
    }
  }
  for wrong in ["Sales 4 Wrong\nOpen Sales 4", "Sales 4\nเปิด Sales 4", "Sales 4\nOpen Sales"] {
    #expect(throws: (any Error).self) {
      try PersonalGlossary.validateJoined(
        source: source, output: wrong, target: .english, entries: entries)
    }
  }
  // An unsaved word in a longer name cannot be treated like a protected number.
  #expect(throws: CommandStatus.translationMismatch) {
    try PersonalGlossary.validateJoined(
      source: "เปิด ทีมขาย West 4", output: "Open Sales West 4", target: .english,
      entries: entries + [GlossaryEntry("Sales West 4")])
  }
  let answer = try await PersonalGlossary.translate(source, target: .english, entries: entries) {
    masked in
    #expect(masked == "`PGTERM0` 4\nเปิด `PGTERM1`")
    return "`PGTERM0` 4\nOpen `PGTERM1`"
  }
  #expect(answer == expected)
}

@Test @MainActor func personalGlossaryResolvesNumberedCellsWithoutGeneratingText() async throws {
  let glossary = PersonalGlossary.shared
  let entries = [
    GlossaryEntry("Sales", "ทีมขาย"), GlossaryEntry("4 Sales"), GlossaryEntry("Sales 4"),
  ]
  try #require(!entries.contains { glossary.overlaps($0) })
  for entry in entries { glossary.add(entry) }
  defer { for entry in entries { glossary.remove(entry) } }
  let service = AIService(
    fmAvailable: { false },
    fallbackTranslate: { _, _ in
      Issue.record("All cells resolve locally")
      return ""
    })
  var options = AIOptions(target: .english)
  options.isScreenshot = true
  let result = try await service.perform(
    .translation, text: "4 ทีมขาย\tSales 4\n4 Sales\tทีมขาย 4", options: options)
  #expect(result.text == "4 Sales\tSales 4\n4 Sales\tSales 4")
}

@Test @MainActor func personalGlossaryRequiresExactNumbersAndSpellingsBeforePairs() {
  let entries = [GlossaryEntry("Sales", "ทีมขาย"), GlossaryEntry("4 Sales")]
  for wrong in ["Sales", "5 Sales", "4 4 Sales", "4 Sales Wrong"] {
    #expect(throws: TranslationFailure.invalidResult) {
      try PersonalGlossary.validateJoined(
        source: "4 ทีมขาย", output: wrong, target: .english, entries: entries)
    }
  }
  for wrong in ["4 Sales Sales", "4 Sales ทีมขาย", "4 ทีมขาย", "4 sales"] {
    #expect(throws: CommandStatus.translationMismatch) {
      try PersonalGlossary.validateJoined(
        source: "4 ทีมขาย", output: wrong, target: .english, entries: entries)
    }
  }
  #expect(throws: CommandStatus.translationMismatch) {
    try PersonalGlossary.validateJoined(
      source: "เปิด 4 West ทีมขาย", output: "Open 4 West Sales", target: .english,
      entries: entries + [GlossaryEntry("4 West Sales")])
  }
  #expect(throws: CommandStatus.translationMismatch) {
    try PersonalGlossary.validateRewrite(source: "Sales", output: "4 Sales", entries: entries)
  }
}
