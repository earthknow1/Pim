import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

private func cell(_ text: String, _ x: CGFloat, _ y: CGFloat, width: CGFloat = 60)
  -> (String, CGRect)
{
  (text, CGRect(x: x, y: y, width: width, height: 16))
}

@Test func screenshotReconstructsBorderlessRowsInColumnFirstOCR() {
  let cells = [
    cell("Model", 0, 90), cell("GPT", 0, 56), cell("Professional", 0, 20, width: 100),
    cell("Input", 130, 90), cell("12", 135, 55, width: 18), cell("18", 135, 19, width: 18),
    cell("Output", 250, 90), cell("25", 250, 56, width: 18), cell("30", 250, 20, width: 18),
  ]
  #expect(
    QuickInput.screenshotText(cells) == "Model\tInput\tOutput\nGPT\t12\t25\nProfessional\t18\t30")
}

@Test func screenshotReconstructsWrappedTableLabelsWithoutMixingScores() {
  let cells = [
    cell("Benchmarks", 0, 160), cell("Vision", 0, 100), cell("Long", 0, 59),
    cell("Context", 0, 40), cell("StarModel", 140, 180), cell("V3.1", 142, 160),
    cell("1214", 144, 140), cell("21.3", 142, 101), cell("55.2", 142, 50),
    cell("GPT", 260, 172), cell("3.2 Pro", 260, 148), cell("45.6", 260, 100),
    cell("31.1", 260, 48),
  ]
  #expect(
    QuickInput.screenshotText(cells)
      == "Benchmarks\tStarModel V3.1 1214\tGPT 3.2 Pro\nVision\t21.3\t45.6\nLong Context\t55.2\t31.1"
  )
}

@Test(arguments: [100, 101] as [CGFloat])
func screenshotOrdersSplitRowLabelsFromLeftToRight(teaY: CGFloat) {
  let cells = [
    cell("Item", 0, 145), cell("Jan", 160, 145), cell("Feb", 260, 145),
    cell("Green", 0, 100, width: 42), cell("Tea", 50, teaY, width: 30),
    cell("12", 160, 100), cell("15", 260, 100),
    cell("Coffee", 0, 60), cell("20", 160, 60), cell("25", 260, 60),
  ]
  let expected = "Item\tJan\tFeb\nGreen Tea\t12\t15\nCoffee\t20\t25"
  #expect(QuickInput.screenshotText(cells) == expected)
  #expect(QuickInput.screenshotText(Array(cells.reversed())) == expected)
}

@Test(arguments: [("مرحبا", "العالم"), ("שלום", "עולם")])
func screenshotKeepsRightToLeftLabelOrder(first: String, second: String) {
  let cells = [
    cell("Item", 0, 145), cell("Jan", 160, 145), cell("Feb", 260, 145),
    cell(first, 50, 100, width: 42), cell(second, 0, 100, width: 42),
    cell("12", 160, 100), cell("15", 260, 100),
    cell("Coffee", 0, 60), cell("20", 160, 60), cell("25", 260, 60),
  ]
  #expect(
    QuickInput.screenshotText(cells) == "Item\tJan\tFeb\n\(first) \(second)\t12\t15\nCoffee\t20\t25"
  )
}

@MainActor private func translateCrop(
  _ source: String, target: TranslationLanguage? = nil, perform: @escaping AppleTranslator.Translate
) async throws -> String {
  let service = AIService(
    fmAvailable: { false },
    fallbackTranslate: { text, _ in
      try await perform(text)
    })
  var options = AIOptions(target: target)
  options.isScreenshot = true
  return try await service.response(.translation, text: source, options: options).text
}

@Test @MainActor func screenshotTablePreservesNamesAndNumericPositions() async throws {
  let source = "Model\tInput\tOutput\nGPT\t12\t25\nStarModel V3.1\t18\t30"
  var calls = [String]()
  let result = try await translateCrop(source) { part in
    calls.append(part)
    return ["Model": "โมเดล", "Input": "ข้อมูลเข้า", "Output": "ผลลัพธ์"][part] ?? part
  }
  #expect(calls == ["Model", "Input", "Output"])
  #expect(result == "โมเดล\tข้อมูลเข้า\tผลลัพธ์\nGPT\t12\t25\nStarModel V3.1\t18\t30")
}

@Test @MainActor func screenshotRepairsOnlyDamagedLabels() async throws {
  let trace = CommandTrace(.translation, stage: .generation, origin: .screenshot)
  let progress = AIRequestProgress()
  var calls = [String]()
  let output = try await CommandTrace.$current.withValue(trace) {
    try await AIRequestProgress.$current.withValue(progress) {
      try await translateCrop("Lighting\nLens 85mm\nCamera") { part in
        calls.append(part)
        #expect(!progress.preview.contains("35"))
        return part == "Lens 85mm" ? "เลนส์ 85mm" : "แสง\nเลนส์ 35mm\nกล้อง"
      }
    }
  }
  #expect(calls == ["Lighting\nLens 85mm\nCamera", "Lens 85mm"])
  #expect(trace.event.fallbackFromError == "translationMismatch")
  #expect(output == "แสง\nเลนส์ 85mm\nกล้อง")
}

@Test @MainActor func screenshotDoesNotAcceptEchoedInstructionsOrSwappedValues() async throws {
  for input in ["Model\nGPT\nSend the report", "Model\tPrice\nPlan 12\t25\nPlan 25\t12"] {
    await #expect(throws: CommandStatus.translationMismatch) {
      try await translateCrop(input) { piece in
        if piece.hasPrefix("Model") {
          return piece.replacingOccurrences(of: "Model", with: "โมเดล")
        }
        if piece == "Price" { return "ราคา" }
        if piece == "Plan 12" { return "แผน 25" }
        if piece == "Plan 25" { return "แผน 12" }
        return piece
      }
    }
  }
}

@Test @MainActor func screenshotRetriesVersionedCellWithoutGivingModelItsDigits() async throws {
  let source = "Test\tScore\nSystem Test 3.1\t45.6\nGPUWorks V2.1\t73.4"
  var calls = [String]()
  let result = try await translateCrop(source) { part in
    calls.append(part)
    if part == "System Test 3.1" { throw CommandStatus.translationMismatch }
    return ["Test": "การทดสอบ", "Score": "คะแนน", "System Test": "ทดสอบระบบ"][part] ?? part
  }
  #expect(calls == ["Test", "Score", "System Test 3.1", "System Test"])
  #expect(result == "การทดสอบ\tคะแนน\nทดสอบระบบ 3.1\t45.6\nGPUWorks V2.1\t73.4")
}

@Test @MainActor func screenshotDoesNotRetryFailedBackendsOrCancelledCells() async throws {
  for cancelled in [true, false] {
    var calls = [String]()
    let progress = AIRequestProgress()
    do {
      _ = try await AIRequestProgress.$current.withValue(progress) {
        try await translateCrop("Model\t24\nReview 3.2\t25") { part in
          calls.append(part)
          if part == "Model" { return "รุ่น" }
          if cancelled { throw CancellationError() }
          throw CommandStatus.modelFailed
        }
      }
      Issue.record("A failed cell should end translation")
    } catch {
      #expect(cancelled ? error is CancellationError : (error as? CommandStatus) == .modelFailed)
    }
    #expect(calls == ["Model", "Review 3.2"])
    #expect(progress.preview.isEmpty)
  }
}

@Test @MainActor func screenshotWideTableScrollsAndCopiesTheOriginalCellBoundaries() async throws {
  launchTestApp()
  let source =
    "Benchmarks\tStarModel V3.1\tStudioModel V3.2\tProModel V3.3\tFastModel V3.4\nQuality\t12\t15\t21\t24"
  let answer = source.replacingOccurrences(of: "Benchmarks", with: "การทดสอบ")
    .replacingOccurrences(of: "Quality", with: "คุณภาพ")
  let image = try #require(
    CGContext(
      data: nil, width: 80, height: 80, bitsPerComponent: 8,
      bytesPerRow: 320, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
  let model = QuickInputModel(
    scanScreenshot: { .init(image: $0, text: source) },
    generate: { _, _, request in
      #expect(request.isScreenshot)
      return .success((answer, "Local"))
    })
  let panel = makeTestPanel()
  let window = QuickActionsWindow(model: model, panel: panel)
  defer { window.hide() }
  var copied: String?
  window.copyResult = {
    copied = $0
    return true
  }
  let anchor = try topCenterTestAnchor()
  window.translateScreenshot(image, anchor: anchor)
  try await waitForQuickInput { viewWithID("ai.result.text", in: panel.contentView) != nil }
  let view = try #require(viewWithID("ai.result.text", in: panel.contentView) as? NSTextView)
  let scroll = try #require(view.enclosingScrollView)
  let manager = try #require(view.layoutManager)
  let container = try #require(view.textContainer)
  manager.ensureLayout(for: container)
  try #require(view.string == answer)
  #expect(scroll.hasHorizontalScroller && view.frame.width > scroll.contentSize.width)
  let header = (view.string as NSString).range(of: "StarModel").location
  let score = (view.string as NSString).range(of: "12").location
  func location(_ index: Int) -> CGPoint {
    manager.boundingRect(
      forGlyphRange: NSRange(location: manager.glyphIndexForCharacter(at: index), length: 1),
      in: container
    ).origin
  }
  #expect(abs(location(header).x - location(score).x) < 1)
  #expect(location(header).y < location(score).y)
  view.scrollRangeToVisible((view.string as NSString).range(of: "24"))
  #expect(scroll.contentView.bounds.minX > 0)
  let button = try #require(
    SettingsAX.application.windows.first { $0.id == "ai.quick.window" }?.find("ai.quick.copy"))
  try #require(button.pressInEventLoop() == .success)
  try await waitForQuickInput { !window.isVisible }
  #expect(copied == answer && !model.isScreenshot)
}

@Test func screenshotKeepsRowsWhenValuesCarryACurrency() {
  let centred = [
    cell("Plan", 10, 50, width: 40), cell("Team", 10, 20, width: 40), cell("Monthly", 120, 50),
    cell("$25", 135, 20, width: 30), cell("Yearly", 240, 50), cell("$30", 255, 20, width: 30),
  ]
  let left = [
    cell("Plan", 0, 50), cell("Team", 0, 20), cell("Monthly", 120, 50),
    cell("$25", 120, 20, width: 30), cell("Yearly", 240, 50), cell("$30", 240, 20, width: 30),
  ]
  for cells in [centred, left] {
    #expect(QuickInput.screenshotText(cells) == "Plan\tMonthly\tYearly\nTeam\t$25\t$30")
  }
}

@Test func screenshotRecognizesOnlyWholeValuesInTheLastCellOfATwoRowGrid() {
  func reflow(_ text: String) -> String {
    QuickInput.screenshotText([
      cell("Item", 0, 44), cell("Tea", 0, 20), cell("Amount", 120, 44), cell(text, 120, 20),
    ])
  }
  for value in ["-๑๒.๕%", "+฿ ๙.๗๕", "๑๒ บาท", "512 GB", "25kg"] {
    #expect(reflow(value) == "Item\tAmount\nTea\t\(value)")
  }
  for label in ["Plan 12", "512 GB extra", "12 seats"] {
    #expect(reflow(label) == "Item\nTea\nAmount\n\(label)")
  }
  for space in ["\u{00A0}", "\u{202F}", "\u{2009}"] {
    for value in ["฿\(space)25", "๑๒\(space)€"] {
      #expect(reflow(value).utf8.elementsEqual("Item\tAmount\nTea\t\(value)".utf8))
    }
    for label in ["฿\(space)25 each", "25\(space)\(space)€", "10\(space)am"] {
      #expect(reflow(label) == "Item\nTea\nAmount\n\(label)")
    }
  }
}

@Test func screenshotHeaderOnlyJoinsVersionLinesByColumn() {
  let header = [
    cell("Benchmarks", 0, 44), cell("CloudModel", 120, 58),
    cell("V4.1", 120, 38), cell("1214", 120, 18),
    cell("GPT", 220, 53), cell("3.2 Pro", 220, 28),
  ]
  #expect(QuickInput.screenshotText(header) == "Benchmarks\tCloudModel V4.1 1214\tGPT 3.2 Pro")
}

@Test(arguments: ["3.2 PRO", "24.04 LTS", "512 GB"])
func screenshotHeaderKeepsAVersionThatLooksLikeAnAmount(version: String) {
  let header = [
    cell("Benchmarks", 0, 44), cell("CloudModel", 120, 58),
    cell("V4.1", 120, 38), cell("1214", 120, 18),
    cell("GPT", 220, 53), cell(version, 220, 28),
  ]
  #expect(QuickInput.screenshotText(header) == "Benchmarks\tCloudModel V4.1 1214\tGPT \(version)")
}

@Test func screenshotNeverMovesAPriceIntoTheHeader() {
  let missingCorner = [
    cell("Team", 0, 20), cell("Monthly", 120, 50), cell("$25", 135, 20, width: 30),
    cell("Yearly", 240, 50), cell("$30", 255, 20, width: 30),
  ]
  #expect(!QuickInput.screenshotText(missingCorner).contains("\t"))
}

@Test(arguments: [("₹25", "₹30"), ("25 ₩", "30 ₩")])
func screenshotKeepsUnicodePricesOutOfWrappedHeaders(monthly: String, yearly: String) {
  let missingCorner = [
    cell("Team", 0, 20), cell("Monthly", 120, 50), cell(monthly, 135, 20, width: 30),
    cell("Yearly", 240, 50), cell(yearly, 255, 20, width: 30),
  ]
  let complete = [cell("Plan", 0, 50)] + missingCorner
  #expect(
    QuickInput.screenshotText(complete) == "Plan\tMonthly\tYearly\nTeam\t\(monthly)\t\(yearly)")
  #expect(!QuickInput.screenshotText(missingCorner).contains("\t"))
}

@Test(arguments: [30, 20] as [CGFloat])
func screenshotNeverJoinsRowsUnderAnEmptyCorner(pitch: CGFloat) {
  let missingCorner = [
    cell("Storage", 0, pitch), cell("Members", 0, 0),
    cell("Basic", 130, 2 * pitch), cell("50 GB", 130, pitch), cell("12 seats", 130, 0),
    cell("Pro", 260, 2 * pitch), cell("200 GB", 260, pitch), cell("45 seats", 260, 0),
  ]
  #expect(!QuickInput.screenshotText(missingCorner).contains("\t"))
}

@Test func screenshotHeaderStillJoinsAWrappedRowLabel() {
  let header = [
    cell("Model", 0, 40), cell("name", 0, 20), cell("StarModel", 130, 40), cell("V3.1", 130, 20),
    cell("GPT", 260, 40), cell("3.2 Pro", 260, 20),
  ]
  #expect(QuickInput.screenshotText(header) == "Model name\tStarModel V3.1\tGPT 3.2 Pro")
  for space in ["\u{00A0}", "\u{202F}", "\u{2009}"] {
    for version in ["3.2\(space)PRO", "24.04\(space)LTS"] {
      let wrapped = Array(header.dropLast()) + [cell(version, 260, 20)]
      #expect(QuickInput.screenshotText(wrapped) == "Model name\tStarModel V3.1\tGPT \(version)")
    }
  }
}

@Test func screenshotKeepsTwoThaiColumnsAsText() {
  let columns = [
    cell("สมัครสมาชิกวันนี้", 0, 50, width: 100), cell("ลงทะเบียนเป็นกลุ่ม", 200, 50, width: 100),
    cell("แล้วรับส่วนลดทันที", 0, 20, width: 100),
    cell("10 คนขึ้นไปโดยไม่มีค่าใช้จ่ายเพิ่ม", 200, 20, width: 100),
  ]
  #expect(!QuickInput.screenshotText(columns).contains("\t"))
}

@Test @MainActor func screenshotLabelsKeepNamesAndBreaksWithoutProtectingInstructions() async throws
{
  let source = "Available now\n\nOpenAI\nGPT\nSend the report"
  var calls = [String]()
  let result = try await translateCrop(source) { part in
    calls.append(part)
    return "พร้อมใช้แล้ว\nส่งรายงาน"
  }
  #expect(calls == ["Available now\nSend the report"])
  #expect(result == "พร้อมใช้แล้ว\n\nOpenAI\nGPT\nส่งรายงาน")
}

@Test @MainActor func screenshotGroupedLabelsDoNotChangeOrdinaryTextTranslation() async throws {
  let text = "Model\tScore\nGPT\t12"
  var calls = [String]()
  let service = AIService(
    fmAvailable: { false },
    fallbackTranslate: { input, _ in
      calls.append(input)
      return "โมเดล\tคะแนน\nGPT\t12"
    })
  let reply = try await service.response(.translation, text: text)
  #expect(calls == [text] && reply.text.contains("GPT"))
}

@Test @MainActor func screenshotProtectsIdentifiersBesideNumericColumns() async throws {
  let input = "Model Input Output\nGPT 12 25\nProfessional 18 30"
  let result = try await translateCrop(input) { part in
    #expect(!part.contains("GPT"))
    return part.replacingOccurrences(of: "Model Input Output", with: "โมเดล ข้อมูลเข้า ผลลัพธ์")
      .replacingOccurrences(of: "Professional", with: "มืออาชีพ")
  }
  #expect(result == "โมเดล ข้อมูลเข้า ผลลัพธ์\nGPT 12 25\nมืออาชีพ 18 30")
}

@Test(arguments: ["\n", "\n\n"], [false, true])
@MainActor func screenshotRestoresListMarkersWhenRetryingIndividualItems(
  gap: String, providerRejectsBatch: Bool
) async throws {
  let source = "• Open 12 files" + gap + "• Close 25 files"
  var calls = [String]()
  let trace = CommandTrace(.translation, stage: .generation, origin: .screenshot)
  let result = try await CommandTrace.$current.withValue(trace) {
    try await translateCrop(source) { part in
      calls.append(part)
      if part == source {
        if providerRejectsBatch { throw TranslationFailure.invalidResult }
        return "เปิด 25 ไฟล์" + gap + "ปิด 12 ไฟล์"
      }
      return part.contains("12") ? "เปิด 12 ไฟล์" : "ปิด 25 ไฟล์"
    }
  }
  #expect(trace.event.fallbackFromError == "translationMismatch")
  #expect(calls == [source, "• Open 12 files", "• Close 25 files"])
  #expect(result == "• เปิด 12 ไฟล์" + gap + "• ปิด 25 ไฟล์")
}

@Test(arguments: ["\n", "\n\n"])
@MainActor func screenshotRecoversEveryItemAfterRepeatedBatchRejection(gap: String) async throws {
  let items = (1...9).map { "• Open \($0) files" }
  let expected = (1...9).map { "• เปิด \($0) ไฟล์" }.joined(separator: gap)
  var singles: [String] = []
  var checked: [String] = []
  let result = try await AdaptiveAIRequest.run(
    items.joined(separator: gap), translationTarget: .thai, screenshot: true,
    validateJoined: { checked.append($0) },
    perform: { text in
      if text.contains("\n") { throw TranslationFailure.invalidResult }
      singles.append(text)
      return text.replacingOccurrences(of: "• Open ", with: "เปิด ")
        .replacingOccurrences(of: " files", with: " ไฟล์")
    })
  #expect(singles == items)
  #expect(checked == [expected])
  #expect(result == expected)
}

@Test @MainActor func screenshotKeepsValidSpacedListsTogetherWithoutRetryingBackendErrors()
  async throws
{
  let source = "• Open 12 files\n\n> Close 25 files"
  var calls = [String]()
  let result = try await translateCrop(source) { part in
    calls.append(part)
    return "เปิด 12 ไฟล์\n\nปิด 25 ไฟล์"
  }
  #expect(result == "• เปิด 12 ไฟล์\n\n> ปิด 25 ไฟล์")
  await #expect(throws: CommandStatus.modelFailed) {
    try await translateCrop(source) { part in
      calls.append(part)
      throw CommandStatus.modelFailed
    }
  }
  #expect(calls == [source, source])
}

@Test @MainActor func screenshotAppleDeadlineStopsWithoutTryingSmallerBatches() async {
  let source = (1...8).map { "• Open \($0) files" }.joined(separator: "\n")
  let progress = AIRequestProgress()
  var calls: [String] = []
  await AIRequestProgress.$current.withValue(progress) {
    await #expect(throws: CommandStatus.failed) {
      try await translateCrop(source) { part in
        calls.append(part)
        throw AppleTranslator.deadlineFailure
      }
    }
  }
  #expect(calls == [source])
  #expect(progress.preview.isEmpty)
}

@MainActor private func translateScreenshot(
  _ source: String, byPassage: Bool, target: TranslationLanguage? = nil,
  perform: @escaping AppleTranslator.Translate
) async throws -> String {
  if !byPassage { return try await translateCrop(source, target: target, perform: perform) }
  let target = target ?? .thai
  return try await AdaptiveAIRequest.run(
    source, byPassage: true, translationTarget: target, screenshot: true,
    validateJoined: { output in
      try PersonalGlossary.validateJoined(
        source: source, output: output, target: target, screenshot: true)
    },
    perform: { part in
      try await PersonalGlossary.translate(part, target: target, screenshot: true, perform: perform)
    })
}

@Test(arguments: ["\n", "\n\n"], [false, true])
@MainActor func screenshotRetainsMarkedListIdentifierInTranslatedList(
  gap: String, byPassage: Bool
) async throws {
  let source = "• GPT" + gap + "• Go"
  let expected = "• GPT" + gap + "• ไป"
  var calls = [String]()
  let result = try await translateScreenshot(source, byPassage: byPassage) { part in
    calls.append(part)
    return part == source ? expected : part.replacingOccurrences(of: "Go", with: "ไป")
  }
  #expect(result == expected)
  #expect(calls == [source])
}

@Test(arguments: ["\n", "\n\n"], [false, true])
@MainActor func screenshotRestoresOriginalIdentifierWhenListResponseChangesIt(
  gap: String, byPassage: Bool
) async throws {
  let source = "• GPT" + gap + "• Go"
  let expected = "• GPT" + gap + "• ไป"
  var calls = [String]()
  let result = try await translateScreenshot(source, byPassage: byPassage) { part in
    calls.append(part)
    if part == source { return "• GTP" + gap + "• ไป" }
    return part.replacingOccurrences(of: "Go", with: "ไป")
  }
  #expect(result == expected)
  #expect(calls == [source, "• Go"])
}

@Test(arguments: [false, true])
@MainActor func screenshotRetainsSingleMarkedIdentifierWithoutBackendChange(byPassage: Bool)
  async throws
{
  var calls = [String]()
  let result = try await translateScreenshot("• GPT", byPassage: byPassage) { part in
    calls.append(part)
    return "• GTP"
  }
  #expect(result == "• GPT")
  #expect(calls.isEmpty)
}

@Test(arguments: ["\n", "\n\n"], [false, true])
@MainActor func screenshotStillRejectsEchoedInstructionBesideRetainedIdentifier(
  gap: String, byPassage: Bool
) async throws {
  let source = "• GPT" + gap + "• Send the report"
  var calls = 0
  await #expect(throws: CommandStatus.translationMismatch) {
    try await translateScreenshot(source, byPassage: byPassage) { part in
      calls += 1
      return part
    }
  }
  #expect(calls > 0)
}

@Test @MainActor func screenshotExplicitGlossaryPairOverridesIdentifierRetention() async throws {
  let entry = GlossaryEntry("GPT", "จีพีที")
  try #require(!PersonalGlossary.shared.overlaps(entry))
  PersonalGlossary.shared.add(entry)
  defer { PersonalGlossary.shared.remove(entry) }
  let source = "• GPT\n\n• Go"
  let expected = "• จีพีที\n\n• ไป"
  var calls = [String]()
  let translated = try await AdaptiveAIRequest.run(
    source, translationTarget: .thai, screenshot: true,
    perform: { part in
      calls.append(part)
      if part == source { return expected }
      return part == "• GPT" ? "• จีพีที" : "• ไป"
    })
  #expect(translated == expected)
  #expect(calls == [source])
  await #expect(throws: CommandStatus.translationMismatch) {
    try await AdaptiveAIRequest.run(
      source, translationTarget: .thai, screenshot: true,
      perform: { part in
        part == source ? "• GPT\n\n• ไป" : "• GPT"
      })
  }
  var singleCalls = [String]()
  let single = try await translateScreenshot("• GPT", byPassage: false) { part in
    singleCalls.append(part)
    return part
  }
  #expect(single == "• จีพีที")
  #expect(singleCalls.isEmpty)
  for byPassage in [false, true] {
    let mixed = try await translateScreenshot("• GPT\n\n• mp3\n• Go", byPassage: byPassage) {
      $0.replacingOccurrences(of: "Go", with: "ไป")
    }
    #expect(mixed == "• จีพีที\n\n• mp3\n• ไป")
  }
}

@Test @MainActor func screenshotListRecoveryStaysWithin128Passages() async throws {
  let items = Array(repeating: "• Go", count: 128)
  let expected = Array(repeating: "• ไป", count: 128).joined(separator: "\n")
  var singles = [String]()
  var checked = [String]()
  var calls = 0
  let result = try await AdaptiveAIRequest.run(
    items.joined(separator: "\n"), byPassage: true, translationTarget: .thai, screenshot: true,
    validateJoined: { checked.append($0) },
    perform: { part in
      calls += 1
      if part.contains("\n") { throw CommandStatus.translationMismatch }
      singles.append(part)
      return "ไป"
    })
  #expect(result == expected)
  #expect(singles == items)
  #expect(checked == [expected])
  #expect(calls == 254)
}

@Test @MainActor func screenshotListRecoveryStopsBefore129thPassage() async {
  let source = Array(repeating: "• Go", count: 129).joined(separator: "\n")
  let progress = AIRequestProgress()
  var singles = 0
  var calls = 0
  await AIRequestProgress.$current.withValue(progress) {
    await #expect(throws: CommandStatus.modelInputTooLong) {
      try await AdaptiveAIRequest.run(
        source, byPassage: true, translationTarget: .thai, screenshot: true,
        perform: { part in
          calls += 1
          if part.contains("\n") { throw CommandStatus.translationMismatch }
          singles += 1
          return "ไป"
        })
    }
  }
  #expect(singles < 129)
  #expect(calls <= 254)
  #expect(progress.preview.isEmpty)
}

@Test @MainActor func screenshotListRecoveryStopsWhenCancelled() async {
  let source = (1...9).map { "• Open \($0) files" }.joined(separator: "\n")
  let progress = AIRequestProgress()
  var singles = [String]()
  let task = Task { @MainActor in
    try await AIRequestProgress.$current.withValue(progress) {
      try await AdaptiveAIRequest.run(
        source, byPassage: true, translationTarget: .thai, screenshot: true,
        perform: { part in
          if part.contains("\n") { throw TranslationFailure.invalidResult }
          singles.append(part)
          withUnsafeCurrentTask { $0?.cancel() }
          return part
        })
    }
  }
  do {
    _ = try await task.value
    Issue.record("A cancelled list recovery should stop")
  } catch {
    #expect(error is CancellationError)
  }
  #expect(singles.count == 1)
  #expect(progress.preview.isEmpty)
}

@Test @MainActor func screenshotWholeRequestOverflowRetriesStayIndependent() async {
  let source = (1...9).map { "• Open \($0) files" }.joined(separator: "\n")
  var calls = 0
  await #expect(throws: CommandStatus.modelInputTooLong) {
    try await AdaptiveAIRequest.run(
      source, translationTarget: .thai, screenshot: true,
      perform: { part in
        calls += 1
        if part.contains("\n") { throw CommandStatus.modelInputTooLong }
        return part.replacingOccurrences(of: "• Open ", with: "• เปิด ")
          .replacingOccurrences(of: " files", with: " ไฟล์")
      })
  }
  #expect(calls < 17)
}

@Test(
  arguments: ["• GPT\n• OpenAI", "• GPT\n\n• OpenAI", "GPT\nOpenAI", "GPT\tOpenAI"], [true, false])
@MainActor func screenshotKeepsListsOfOnlyIdentifiers(source: String, byPassage: Bool) async throws
{
  var requests = [String]()
  let result = try await translateScreenshot(source, byPassage: byPassage) { input in
    requests.append(input)
    if input.contains("\n") { throw TranslationFailure.invalidResult }
    return input
  }
  #expect(result == source)
  #expect(requests.isEmpty)
}

@Test(
  arguments: [
    "• PO-742 DO NOT SHIP\n• PO-743 SHIP NOW",
    "• PO-742 Do Not Ship\n\n• PO-743 Ship Now",
    "• PO-742 DO NOT SHIP", "• PO-742 DO NOT SHIP 2",
    "PO-742 Do Not Ship\tGPT 3.2 Pro\nPO-743 Ship Now\tStarModel V3.1 1214",
    "mp3\nPO-742 DO NOT SHIP\nPO-743 SHIP NOW", "PO-742 DO NOT SHIP\tmp3",
  ], [false, true])
@MainActor func screenshotTranslatesInstructionsAfterTickets(source: String, byPassage: Bool)
  async throws
{
  func translated(_ input: String) -> String {
    input.replacingOccurrences(of: "DO NOT SHIP", with: "ห้ามจัดส่ง", options: .caseInsensitive)
      .replacingOccurrences(of: "SHIP NOW", with: "จัดส่งทันที", options: .caseInsensitive)
  }
  var calls = [String]()
  let result = try await translateScreenshot(source, byPassage: byPassage) { part in
    calls.append(part)
    return translated(part)
  }
  #expect(result == translated(source))
  #expect(!calls.isEmpty)
  #expect(!calls.contains { $0.contains("GPT") || $0.contains("StarModel") || $0.contains("mp3") })
  await #expect(throws: CommandStatus.translationMismatch) {
    try await translateScreenshot(source, byPassage: byPassage) { $0 }
  }
  await #expect(throws: CommandStatus.translationMismatch) {
    try await translateScreenshot(source, byPassage: byPassage) {
      translated($0).replacingOccurrences(of: "PO-742", with: "NO-742")
    }
  }
}

@Test(arguments: ["\n", "\n\n"], [false, true])
@MainActor func screenshotKeepsTechnicalItemsThroughListRepair(gap: String, byPassage: Bool)
  async throws
{
  let source = "• mp3" + gap + "• Go"
  let expected = "• mp3" + gap + "• ไป"
  for token in ["mp3", "mp4", "mpx3"] {
    var calls = [String]()
    let result = try await translateScreenshot(source, byPassage: byPassage) { part in
      calls.append(part)
      return part.replacingOccurrences(of: "Go", with: "ไป")
        .replacingOccurrences(of: "mp3", with: token)
    }
    #expect(result == expected)
    #expect(calls == (token == "mp3" ? [source] : [source, "• Go"]))
  }
  await #expect(throws: CommandStatus.translationMismatch) {
    try await translateScreenshot("• mp3" + gap + "• webgl2 DO NOT SHIP", byPassage: byPassage) {
      $0
    }
  }
}

@Test(
  arguments: [
    "• mp3", "• webgl2\n\n• cache42", "mp3\ncache42", "webgl2\tcache42",
    "GPT 3.2 Pro\nStarModel V3.1 1214", "• GPT 3.2 Pro\n• StarModel V3.1 1214",
    "GPT 3.2 Pro\tStarModel V3.1 1214",
    "OpenAI GPT-4\tChatGPT 4o", "• GPT 4o\n• GPT-4 128k",
    "GPT 3.2 Pro Max\nCloudModel V4.1 1214 Preview", "• OpenAI API 2024",
    "GPT-4 Turbo\t45.6", "GPT-4 Turbo Preview\nOpenAI GPT-4 Turbo",
    "OpenAI GPT-4 128k\tGPT 4o Turbo", "GPT 4 128k Preview\nGPT-4 Vision Preview",
    "• GPT-4o Turbo", "• GPT-4 Turbo\n• GPT-4 Preview",
    "• PO-742 12 25\n• GPT-4 128k",
    "GPT4 Turbo\tGPT4.1 Preview", "V4.1 Preview\nGPT-4o-mini Turbo",
    "• GPT-4 Turbo 128k\n• OpenAI GPT-4 Turbo 128k", "GPT-4 Turbo Preview 2\tGPT 4o Pro 2",
    "OpenAI GPT-4o-mini Turbo\nChatGPT 4o Mini 32k",
    "ChatGPT-4 Turbo\tChatGPT-4o Mini", "StarModel-4 Pro\nStarModel4 Pro",
    "• OpenAI ChatGPT-4 Turbo\n• CloudModel-v4 Preview",
    "• ChatGPT4o Mini\n• CloudModel-4-1201 Preview",
    "MacBook Pro M4\tMacBook Air M3", "MacBook Pro 14\nMacBook Pro 16-inch",
    "• MacBook Pro M4 Max\n• OpenAI ChatGPT 4o Mini", "OpenAI ChatGPT 4o\tOpenAI MacBook 4",
    "MacBook Pro Max M4\nOpenAI ChatGPT Pro 4o",
  ], [false, true])
@MainActor func screenshotKeepsTechnicalAndVersionedNames(source: String, byPassage: Bool)
  async throws
{
  let result = try await translateScreenshot(source, byPassage: byPassage) { _ in
    Issue.record("Literal items should not reach the provider")
    throw CommandStatus.translationMismatch
  }
  #expect(result == source)
}

@Test @MainActor func screenshotTicketColumnsNeedLanguageEvidenceForAutomaticTranslation()
  async throws
{
  let row = "PO-742 12 25\tPO-743 3.2"
  await #expect(throws: TranslationFailure.undeterminedLanguage) {
    try await translateScreenshot(row, byPassage: false) { value in
      Issue.record("Ticket-only data has no automatic translation direction")
      return value
    }
  }
  let retained = try await translateScreenshot(row, byPassage: true) { value in
    Issue.record("The ticket columns do not need translation")
    return value
  }
  #expect(retained == row)
  let output = try await translateCrop("Model\tScore\n" + row) { value in
    #expect(value == "Model" || value == "Score")
    return value == "Model" ? "โมเดล" : "คะแนน"
  }
  #expect(output == "โมเดล\tคะแนน\n" + row)
}

@Test(
  arguments: [
    ("Cost\n", "", "ทุน\n", ""),
    ("Cost\n\n", "", "ทุน\n\n", ""),
    ("Pricing\nPlans\n", "", "ราคา\nแผน\n", ""),
    ("", "\nTotal 37", "", "\nรวม 37"),
    ("Pricing\nPlans\n\n", "\n\nTotal 37", "ราคา\nแผน\n\n", "\n\nรวม 37"),
  ], [false, true])
@MainActor func screenshotHeadedListRepairsSwappedValues(
  framing: (String, String, String, String), byPassage: Bool
) async throws {
  let (header, footer, translatedHeader, translatedFooter) = framing
  let source = header + "• Buy 12\n• Sell 25" + footer
  let progress = AIRequestProgress()
  var calls = [String]()
  let result = try await AIRequestProgress.$current.withValue(progress) {
    try await translateScreenshot(source, byPassage: byPassage, target: .thai) { part in
      calls.append(part)
      #expect(!progress.preview.contains("ซื้อ 25"))
      return try await ProtectedTranslation.run(part, target: .thai) { input in
        let swap = input.contains("Buy") && input.contains("Sell")
        return input.replacingOccurrences(of: "Cost", with: "ทุน")
          .replacingOccurrences(of: "Pricing", with: "ราคา")
          .replacingOccurrences(of: "Plans", with: "แผน")
          .replacingOccurrences(of: "Total", with: "รวม")
          .replacingOccurrences(of: "• Buy 12", with: swap ? "ซื้อ 25" : "ซื้อ 12")
          .replacingOccurrences(of: "• Sell 25", with: swap ? "ขาย 12" : "ขาย 25")
      }
    }
  }
  #expect(result == translatedHeader + "• ซื้อ 12\n• ขาย 25" + translatedFooter)
  #expect(calls.contains { $0.contains("Buy") && !$0.contains("Sell") })
  #expect(calls.contains { $0.contains("Sell") && !$0.contains("Buy") })
  #expect(!progress.preview.contains("ซื้อ 25"))
}

@Test(arguments: [false, true])
@MainActor func screenshotHeadedListRestoresMarkersAndGaps(byPassage: Bool) async throws {
  let source = "Cost\n\n> Buy 12\n\n› Sell 25"
  let result = try await translateScreenshot(source, byPassage: byPassage, target: .thai) {
    $0.replacingOccurrences(of: "Cost", with: "ทุน")
      .replacingOccurrences(of: "> Buy", with: "• ซื้อ")
      .replacingOccurrences(of: "› Sell", with: "ขาย")
  }
  #expect(result == "ทุน\n\n> ซื้อ 12\n\n› ขาย 25")
}

@Test @MainActor func screenshotPublishesTheOpeningParagraphBeforeTranslatingAMarkedGroup()
  async throws
{
  let source = "Read the notes.\nKeep a copy.\n\n• Buy 12\n• Sell 25\n\nCheck the total."
  let progress = AIRequestProgress()
  var checkedPreview = false
  let result = try await AIRequestProgress.$current.withValue(progress) {
    try await translateScreenshot(source, byPassage: true, target: .thai) { part in
      if part.contains("Buy") {
        #expect(progress.preview.contains("อ่านบันทึก"))
        #expect(!part.contains("Check the total"))
        checkedPreview = true
      }
      return part.replacingOccurrences(of: "Read the notes.", with: "อ่านบันทึก")
        .replacingOccurrences(of: "Keep a copy.", with: "เก็บสำเนา")
        .replacingOccurrences(of: "• Buy", with: "ซื้อ")
        .replacingOccurrences(of: "• Sell", with: "ขาย")
        .replacingOccurrences(of: "Check the total.", with: "ตรวจยอดรวม")
    }
  }
  #expect(checkedPreview)
  #expect(result == "อ่านบันทึก\nเก็บสำเนา\n\n• ซื้อ 12\n• ขาย 25\n\nตรวจยอดรวม")
}

@Test(arguments: [false, true])
@MainActor func screenshotHeadedListStopsDuringRepair(byPassage: Bool) async {
  let progress = AIRequestProgress()
  var singles = [String]()
  let task = Task { @MainActor in
    try await AIRequestProgress.$current.withValue(progress) {
      try await translateScreenshot("Cost\n\n• Buy 12\n• Sell 25", byPassage: byPassage) { part in
        if part.contains("\n") { throw TranslationFailure.invalidResult }
        singles.append(part)
        if part == "Cost" { return "ทุน" }
        if byPassage { #expect(progress.preview == "ทุน") }
        withUnsafeCurrentTask { $0?.cancel() }
        return "ซื้อ 12"
      }
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(singles == ["Cost", "• Buy 12"])
  #expect(progress.preview.isEmpty && progress.percent == nil)
}

@Test(
  arguments: [
    ("GPT-4 SDK", "GPT-4 SDK"), ("GPT-4 SDK", "GPT-4 SKD"), ("GPT-4 API", "GPT-4 API"),
    ("ChatGPT 4o CLI", "ChatGPT 4o CLI"), ("MacBook Pro M4 SSD", "MacBook Pro M4 SSD"),
  ], [false, true])
@MainActor func screenshotKeepsAcronymsAfterVersions(
  example: (label: String, draft: String), byPassage: Bool
) async throws {
  var calls = [String]()
  let result = try await translateScreenshot(
    "Go\t12\n\(example.label)\t25", byPassage: byPassage, target: .thai
  ) { part in
    calls.append(part)
    return part == "Go" ? "ไป" : example.draft
  }
  #expect(result == "ไป\t12\n\(example.label)\t25")
  #expect(calls == ["Go"])
}

@Test(arguments: ["DO NOT SHIP", "SHIP NOW", "SEND", "STOP"], [false, true])
@MainActor func screenshotTranslatesCommandsAfterVersions(command: String, byPassage: Bool)
  async throws
{
  let source = "GPT-4 \(command)\t12\nGo\t25"
  let result = try await translateScreenshot(source, byPassage: byPassage, target: .thai) {
    $0 == "Go" ? "ไป" : "GPT-4 คำสั่ง"
  }
  #expect(result == "GPT-4 คำสั่ง\t12\nไป\t25")
  await #expect(throws: CommandStatus.translationMismatch) {
    try await translateScreenshot(source, byPassage: byPassage, target: .thai) {
      $0 == "Go" ? "ไป" : $0
    }
  }
}

@Test(arguments: ["• ไป\n• GPT", "• ไป\n\n• GPT", "ไป\t12\nGPT\t25"], [false, true])
@MainActor func screenshotEnglishKeepsIdentifiers(source: String, byPassage: Bool) async throws {
  var calls = [String]()
  let result = try await translateScreenshot(source, byPassage: byPassage, target: .english) {
    calls.append($0)
    return $0.replacingOccurrences(of: "ไป", with: "Go").replacingOccurrences(
      of: "GPT", with: "GTP")
  }
  #expect(result == source.replacingOccurrences(of: "ไป", with: "Go"))
  #expect(calls == (source.contains("\t") ? ["ไป"] : [source, "• ไป"]))
}

@Test(arguments: [false, true])
@MainActor func screenshotEnglishUsesGlossarySpelling(byPassage: Bool) async throws {
  let entry = GlossaryEntry("GPT", "จีพีที")
  try #require(!PersonalGlossary.shared.overlaps(entry))
  PersonalGlossary.shared.add(entry)
  defer { PersonalGlossary.shared.remove(entry) }
  for source in ["• ไป\n• จีพีที", "ไป\t12\nจีพีที\t25", "• ไป\n• GPT"] {
    let result = try await translateScreenshot(source, byPassage: byPassage, target: .english) {
      #expect(!$0.contains("จีพีที") && !$0.contains("GPT"))
      return $0.replacingOccurrences(of: "ไป", with: "Go")
    }
    #expect(
      result
        == source.replacingOccurrences(of: "ไป", with: "Go")
        .replacingOccurrences(of: "จีพีที", with: "GPT"))
  }
}

@Test @MainActor func screenshotTableCountsOnlyTranslatableCells() async throws {
  var rows = Array(repeating: "open\tclose\tsend\twait\tGPT\t12", count: 32)
  rows[0] = "Review 3.2\tclose\tsend\twait\tGPT\t12"
  let words = ["Review": "ตรวจ", "open": "เปิด", "close": "ปิด", "send": "ส่ง", "wait": "รอ"]
  var calls = 0
  let result = try await translateScreenshot(rows.joined(separator: "\n"), byPassage: true) {
    part in
    calls += 1
    if part == "Review 3.2" { throw CommandStatus.translationMismatch }
    return try #require(words[part])
  }
  var expected = Array(repeating: "เปิด\tปิด\tส่ง\tรอ\tGPT\t12", count: 32)
  expected[0] = "ตรวจ 3.2\tปิด\tส่ง\tรอ\tGPT\t12"
  #expect(result == expected.joined(separator: "\n"))
  #expect(calls == 129)
}

@Test(arguments: [129, 130])
@MainActor func screenshotTableStopsBefore129thPassage(count: Int) async {
  var rows = Array(repeating: "open\tclose\tsend\twait\tread", count: 26)
  if count == 129 { rows[0] = "open\tclose\tsend\twait\t12" }
  let words = ["open": "เปิด", "close": "ปิด", "send": "ส่ง", "wait": "รอ", "read": "อ่าน"]
  let progress = AIRequestProgress()
  var calls = 0
  await AIRequestProgress.$current.withValue(progress) {
    await #expect(throws: CommandStatus.modelInputTooLong) {
      try await translateScreenshot(rows.joined(separator: "\n"), byPassage: true) { part in
        calls += 1
        return try #require(words[part])
      }
    }
  }
  #expect(calls <= 128)
  #expect(progress.preview.isEmpty && progress.percent == nil && progress.sourceLength == 0)
}

@Test @MainActor func screenshotTableCancellationClearsCompletedRows() async {
  let progress = AIRequestProgress()
  var calls = [String]()
  let task = Task { @MainActor in
    try await AIRequestProgress.$current.withValue(progress) {
      try await translateScreenshot("open\t12\nclose\t25\nwait\t30", byPassage: true) { part in
        calls.append(part)
        if part == "open" { return "เปิด" }
        #expect(progress.preview == "เปิด\t12")
        withUnsafeCurrentTask { $0?.cancel() }
        return "ปิด"
      }
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(calls == ["open", "close"])
  #expect(progress.preview.isEmpty && progress.percent == nil && progress.sourceLength == 0)
}

@Test(arguments: [false, true])
@MainActor func screenshotKeepsPimBesideTranslatedGoAndVersionedLabels(byPassage: Bool)
  async throws
{
  let glossary = PersonalGlossary.shared
  let name = GlossaryEntry("Pim")
  let pair = GlossaryEntry("Go", "ไป")
  try #require(!glossary.overlaps(name) && !glossary.overlaps(pair))
  glossary.add(name)
  defer { glossary.remove(name) }

  let source = QuickInput.screenshotText([cell("• Pim", 0, 80), cell("• Go", 0, 40)])
  let result = try await translateScreenshot(source, byPassage: byPassage, target: .thai) {
    $0.replacingOccurrences(of: "Go", with: "ไป")
  }
  #expect(result == "• Pim\n\n• ไป")

  glossary.add(pair)
  defer { glossary.remove(pair) }
  let list = source + "\n• GPT 3.2 Pro"
  for damaged in [false, true] {
    let trace = CommandTrace(.translation, stage: .generation, origin: .screenshot)
    let answer = try await CommandTrace.$current.withValue(trace) {
      try await translateScreenshot(list, byPassage: byPassage, target: .thai) { input in
        damaged ? input.replacingOccurrences(of: "GPT", with: "GTP") : input
      }
    }
    #expect(answer == "• Pim\n\n• ไป\n• GPT 3.2 Pro")
    #expect(trace.event.fallbackFromError == (damaged ? "translationMismatch" : nil))
  }
}

@Test @MainActor func screenshotRetriesOversizedLocalBatchByLabel() async throws {
  let labels = [
    "send me the file", "save a new copy", "open the next file", "go to the next page",
    "go to the last page",
  ]
  let translations = [
    "ส่งไฟล์ให้ฉัน", "บันทึกสำเนาใหม่", "เปิดไฟล์ถัดไป", "ไปหน้าถัดไป", "ไปหน้าสุดท้าย",
  ]
  let lines = ["settings"] + Array(repeating: labels, count: 5).flatMap { $0 }
  let source = lines.joined(separator: "\n")
  let words = Dictionary(
    uniqueKeysWithValues: zip(["settings"] + labels, ["การตั้งค่า"] + translations))
  let trace = CommandTrace(.translation, stage: .generation, origin: .screenshot)
  var requests = [String]()
  let result = try await CommandTrace.$current.withValue(trace) {
    try await AdaptiveAIRequest.run(
      source, byPassage: true, translationTarget: .thai, screenshot: true,
      validateJoined: {
        try PersonalGlossary.validateJoined(
          source: source, output: $0, target: .thai, screenshot: true)
      }
    ) { part in
      requests.append(part)
      if part.contains("\n") { throw CommandStatus.modelInputTooLong }
      return try #require(words[part])
    }
  }
  #expect(result == lines.compactMap { words[$0] }.joined(separator: "\n"))
  #expect(requests == [source] + lines)
  #expect(trace.event.fallbackFromError == CommandStatus.modelInputTooLong.rawValue)
}
