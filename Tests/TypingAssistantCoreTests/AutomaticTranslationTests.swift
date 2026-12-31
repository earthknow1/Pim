import CryptoKit
import Foundation
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@Test @MainActor func translationTraceTimesOnlyTheFirstValidatedPreview() async throws {
  var events = [DiagnosticEvent]()
  let trace = CommandTrace(.translation, stage: .generation, origin: .screenshot) {
    events.append($0)
  }
  trace.event.model = LocalModel.chinda4.id
  let progress = AIRequestProgress()
  CommandTrace.$current.withValue(trace) {
    progress.publish("private-first", completed: 2, total: 6)
    progress.publish("private-next", completed: 4, total: 6)
    progress.discard()
    progress.publish("private-retry", completed: 1, total: 6)
    trace.finish(.resultReady)
  }
  let cancelled = trace.next(.generation)
  cancelled.end(.cancelled)
  CommandTrace.$current.withValue(cancelled) {
    AIRequestProgress().publish("private-late", completed: 1, total: 6)
  }
  try #require(events.map(\.status) == ["validated", "resultReady", "cancelled"])
  #expect(events[0].stage == .preview && events[0].model == LocalModel.chinda4.id)
  #expect(events.allSatisfy { $0.traceID == trace.event.traceID && $0.milliseconds != nil })
  let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let log = DiagnosticLog(directory: directory)
  for event in events { try await log.append(event, now: Date()) }
  try await log.export(to: directory.appendingPathComponent("export.jsonl"))
  for file in try FileManager.default.contentsOfDirectory(
    at: directory, includingPropertiesForKeys: nil)
  {
    let data = try String(contentsOf: file, encoding: .utf8)
    #expect(data.contains("validated") && !data.contains("private"))
  }
}

@Test @MainActor func shortAutoTranslationBypassesFoundationAndNeverOverridesManualChoices()
  async throws
{
  var calls = [String]()
  var service = AIService(
    automaticTranslation: { true },
    lowLatency: { pair in
      calls.append("fast")
      return { _ in pair.target == .thai ? "ไฟล์" : "File" }
    },
    selectedModel: { _ in LocalModel.chinda4.id },
    fmAvailable: {
      calls.append("foundation")
      return true
    },
    fmTranslate: { _, _ in "ไฟล์" })
  #expect(try await service.process(.translation, text: "File") == "ไฟล์")
  #expect(try await service.process(.translation, text: "ไฟล์") == "File")
  for input in [
    "File\nFile", String(repeating: "File ", count: 12), "One two three four five six seven eight",
  ] {
    await #expect(throws: CommandStatus.modelUnavailable) {
      try await service.process(.translation, text: input)
    }
  }
  #expect(calls == ["fast", "fast"])
  var options = AIOptions()
  options.translationModelID = LocalModel.appleID
  _ = try await service.response(.translation, text: "File", options: options)
  service.automaticTranslation = { false }
  await #expect(throws: CommandStatus.modelUnavailable) {
    try await service.process(.translation, text: "File")
  }
  #expect(calls == ["fast", "fast", "foundation"])
}

@Test @MainActor func fastTranslationFallsBackOnlyAfterFailureAndHonorsCancellation() async throws {
  let trace = CommandTrace(.translation)
  var calls = 0
  var service = AIService(
    automaticTranslation: { true },
    lowLatency: { _ in { _ in throw CommandStatus.modelFailed } },
    fmAvailable: { true },
    fmTranslate: { _, _ in
      calls += 1
      return "ขอบคุณ"
    })
  let output = try await CommandTrace.$current.withValue(trace) {
    try await service.process(.translation, text: "Thank you.")
  }
  #expect(output == "ขอบคุณ" && trace.event.fallbackFromError == "modelFailed")
  service.lowLatency = { _ in nil }
  _ = try await service.process(.translation, text: "Thank you.")
  service.lowLatency = { _ in { _ in throw CancellationError() } }
  await #expect(throws: CancellationError.self) {
    try await service.process(.translation, text: "Thank you.")
  }
  #expect(calls == 2)
}

@Test @MainActor func chindaDownloadIsBilingualAndExcludedFromAutomaticCleanup() async throws {
  let model = LocalModel.chinda4
  #expect(LocalModel.catalog == [model])
  #expect(
    ModelRoute.allCases.filter(model.supports(route:))
      == ModelRoute.allCases.filter { $0 != .otherTranslation })
  #expect(model.bytes == 3_066_386_016 && model.url.lastPathComponent == "ChindaMT-4B.Q4_K_M.gguf")
  #expect(model.sha256 == "31a3938dcdb58083b96decbb11d93162559553c8dc3230839437b285207cf36a")
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let bytes = Data("GGUFfixture".utf8)
  let fixture = LocalModel(
    id: model.id, title: model.title, url: model.url, bytes: Int64(bytes.count),
    sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), profile: .chinda4)
  let store = LocalModelStore(directory: root) { _, _ in
    let source = root.appendingPathComponent("source")
    try bytes.write(to: source)
    return source
  }
  await store.install(fixture).value
  await store.removeUnused([fixture]) { _ in false }
  let file = try await store.verifiedURL(for: fixture)
  #expect(try Data(contentsOf: file) == bytes)
}

@Test @MainActor func earlyPreviewKeepsTechnicalNamesAndSentenceBoundaries() async throws {
  let opening = "Check webgl2 at https://example.org/guide."
  let source = opening + " Keep the original file open until the editor confirms it."
  let progress = AIRequestProgress()
  let result = try await AIRequestProgress.$current.withValue(progress) {
    try await AdaptiveAIRequest.run(source, byPassage: true, earlyPreview: true) { part in
      try await ProtectedTranslation.run(part, target: .thai, protectIdentifiers: true) { input in
        if part == opening {
          #expect(input.contains("`PIMID0`"))
          return "ดู `PIMID0` ที่ https://example.org/guide."
        }
        return "เปิดไฟล์เดิมไว้จนกว่าบรรณาธิการจะยืนยัน"
      }
    }
  }
  #expect(progress.preview == "ดู webgl2 ที่ https://example.org/guide.")
  #expect(result.hasPrefix(progress.preview + " เปิด"))
}

@Test @MainActor func translatedBulletsKeepTheirOriginalMarkersAndReviewEachNegation() async throws
{
  let source = "> Do not close the editor.\n› Do not share the file."
  let result = try await AdaptiveAIRequest.run(source, byPassage: true, translationTarget: .thai) {
    _ in
    "ปิดโปรแกรมแก้ไข\n> อย่าแชร์ไฟล์"
  }
  #expect(result == "> ปิดโปรแกรมแก้ไข\n› อย่าแชร์ไฟล์")
  #expect(TranslationReview.needsReview(source: source, answer: result))
  let thai = "อย่าลบไฟล์จนกว่าจะตรวจเอกสารเสร็จ"
  #expect(
    TranslationReview.needsReview(
      source: thai, answer: "Do not delete the file until it is complete."))
  #expect(
    !TranslationReview.needsReview(
      source: thai, answer: "Do not delete the file until you finish reviewing it."))
}

func writeChindaSessionFixture(to helper: URL) throws {
  let script = #"""
    #!/usr/bin/python3
    import json, os, sys, time
    from pathlib import Path
    assert sys.argv[2:] == ["session", "chinda4"]
    for line in sys.stdin:
        request = json.loads(line)
        with Path(sys.argv[1]).with_name("events").open("a") as log:
            print(os.getpid(), request["direction"], file=log)
        if request["text"] == "Crash": sys.exit(1)
        if request["text"] == "Wait": time.sleep(15)
        reply = {"id":request["id"]}
        if request["direction"] == "prepare":
            assert request["text"] == ""
            reply["status"] = "ready"
        elif request["direction"] == "rewrite-en":
            assert request["text"] == "pls send the fixture report today"
            reply.update(status="ok", text="Please send the fixture report today.")
        elif request["direction"] == "rewrite-th":
            assert request["text"] == "ช่วยส่งรายงานทดสอบให้ผมวันนี้หน่อย"
            reply.update(status="ok", text="กรุณาส่งรายงานทดสอบให้ผมวันนี้")
        else:
            reply.update(status="ok", text="ขอบคุณ")
        print(json.dumps(reply), flush=True)
    """#
  try script.write(to: helper, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
}

@Test @MainActor func ggufPreloadSharesOneProcessAndRecoversFromInterruptions() async throws {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let helper = root.appendingPathComponent("fixture")
  let file = root.appendingPathComponent("fixture.gguf")
  let events = root.appendingPathComponent("events")
  let session = TranslationModelSession()
  defer {
    session.cancel()
    try? FileManager.default.removeItem(at: root)
  }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  try Data("GGUF".utf8).write(to: file)
  try writeChindaSessionFixture(to: helper)
  let pair = try TranslationPair(text: "Thank you")
  func submit(_ text: String) async throws -> String {
    try await session.withRequest {
      try await session.translate(text, pair: pair, model: file, helper: helper)
    }
  }
  try await session.prepare(model: file, helper: helper)
  try await session.prepare(model: file, helper: helper)
  #expect(try await submit("Thank you") == "ขอบคุณ")
  let log = try String(contentsOf: events, encoding: .utf8).split(separator: "\n")
  try #require(log.count == 2)
  #expect(log[0].hasSuffix("prepare") && log[1].hasSuffix("en-th"))
  #expect(log[0].split(separator: " ").first == log[1].split(separator: " ").first)
  let blocked = Task { try await submit("Wait") }
  try await waitForQuickInput { session.status == .translating }
  await #expect(throws: CommandStatus.modelUnavailable) { try await submit("Concurrent") }
  blocked.cancel()
  await #expect(throws: CancellationError.self) { try await blocked.value }
  await #expect(throws: CommandStatus.modelFailed) { try await submit("Crash") }
  #expect(try await submit("Thank you") == "ขอบคุณ")
  try Data("GGUFchanged".utf8).write(to: file)
  try await waitForQuickInput { session.status == .unloaded }
}

@Test(arguments: [false, true], [false, true])
@MainActor func delayedGGUFFallbackReleasesWeightsAfterSwitchingToApple(
  fastAvailable: Bool, keepForRewrite: Bool
) async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  let suite = TestSettings.suite("PimTests.delayed")
  let defaults = try #require(UserDefaults(suiteName: suite))
  let model = LocalModel.chinda4
  let helper = root.appending(path: "fixture")
  let weights = Data("GGUFfixture".utf8)
  let digest = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
  let store = LocalModelStore(
    directory: root, helperURL: helper, chinda4Fingerprint: (Int64(weights.count), digest))
  defer {
    store.cancelAll()
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  try writeChindaSessionFixture(to: helper)
  try weights.write(to: root.appending(path: "\(model.id).gguf"))
  store.setMode(.recommended, defaults: defaults)
  func changeSelection() {
    store.setMode(.apple, defaults: defaults)
    if keepForRewrite {
      Preferences.setModelID(model.id, for: .rewriteThai, defaults: defaults)
      store.setMode(.custom, defaults: defaults)
    }
  }
  let service = AIService(
    localModels: store,
    automaticTranslation: { Preferences.modelMode(defaults: defaults) != .custom },
    lowLatency: { _ in
      if fastAvailable {
        return { _ in
          changeSelection()
          throw CommandStatus.modelFailed
        }
      }
      changeSelection()
      return nil
    },
    selectedModel: { store.selectedID(for: $0, defaults: defaults) },
    fmAvailable: { false }, fallbackTranslate: { _, _ in throw CommandStatus.modelFailed })
  let answer = try await service.response(.translation, text: "Thank you")
  #expect(answer.text == "ขอบคุณ" && answer.modelName == model.title)
  for route in ModelRoute.allCases {
    let expected = keepForRewrite && route == .rewriteThai ? model.id : LocalModel.appleID
    #expect(store.selectedID(for: route, defaults: defaults) == expected)
  }
  #expect(store.chinda4.status == (keepForRewrite ? .ready : .unloaded))
  if !keepForRewrite {
    var again = AIOptions()
    again.translationModelID = model.id
    _ = try await service.response(.translation, text: "Thank you", options: again)
    #expect(store.chinda4.status == .ready)
  }
}

@Test(arguments: [false, true])
@MainActor func rewriteKeepsItsInitialFallbackPolicyDuringVerification(recommended: Bool)
  async throws
{
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LocalModel.chinda4
  let weights = Data("GGUFbroken".utf8)
  try weights.write(to: root.appending(path: "\(model.id).gguf"))
  let store = LocalModelStore(
    directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"),
    chinda4Fingerprint: (Int64(weights.count), model.sha256))
  var fallbackCount = 0
  let service = AIService(
    localModels: store,
    automaticTranslation: { store.state(of: model) == .failed ? !recommended : recommended },
    selectedModel: { _ in model.id }, fmAvailable: { true },
    fmRewrite: { _, _, _ in
      fallbackCount += 1
      return "Please send it."
    })
  if recommended {
    let answer = try await service.response(.rewrite, text: "pls send it")
    #expect(answer.text == "Please send it.")
  } else {
    await #expect(throws: CommandStatus.modelUnavailable) {
      try await service.response(.rewrite, text: "pls send it")
    }
  }
  #expect(store.state(of: model) == .failed)
  #expect(fallbackCount == (recommended ? 1 : 0))
}

@Test @MainActor func recommendedRewriteTracesChindaSessionWithoutContent() async throws {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let suite = TestSettings.suite("rewrite.fixture")
  let defaults = try #require(UserDefaults(suiteName: suite))
  let model = LocalModel.chinda4
  let weights = Data("GGUFfixture".utf8)
  let digest = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
  let helper = root.appendingPathComponent("fixture")
  let store = LocalModelStore(
    directory: root, helperURL: helper, chinda4Fingerprint: (Int64(weights.count), digest))
  defer {
    store.cancelAll()
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  try weights.write(to: root.appendingPathComponent(model.id + ".gguf"))
  try writeChindaSessionFixture(to: helper)
  store.setMode(.recommended, defaults: defaults)
  var routes = [ModelRoute]()
  let service = AIService(
    localModels: store, automaticTranslation: { true },
    selectedModel: { route in
      routes.append(route)
      return store.selectedID(for: route, defaults: defaults)
    },
    fmAvailable: { false })
  for (draft, expected, language) in [
    ("pls send the fixture report today", "Please send the fixture report today.", "en"),
    ("ช่วยส่งรายงานทดสอบให้ผมวันนี้หน่อย", "กรุณาส่งรายงานทดสอบให้ผมวันนี้", "th"),
  ] {
    var events = [DiagnosticEvent]()
    let trace = CommandTrace(.rewrite) { events.append($0) }
    let answer = try await CommandTrace.$current.withValue(trace) {
      try await service.response(.rewrite, text: draft)
    }
    trace.finish(.resultReady)
    #expect(answer.text == expected && answer.modelName == model.title)
    try #require(events.count == 1)
    #expect(events[0].action == ShortcutAction.rewrite.rawValue)
    #expect(events[0].model == model.id && events[0].source == language)
    #expect(events[0].stage == .result && events[0].status == "resultReady")
    #expect(events[0].fallbackFromError == nil)
    let encoded = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
    #expect(!encoded.contains(draft) && !encoded.contains(expected))
    #expect(!encoded.contains("fixture report") && !encoded.contains("รายงานทดสอบ"))
    #expect(!encoded.contains(root.lastPathComponent))
  }
  #expect(routes == [.rewriteEnglish, .rewriteThai])
  #expect(store.chinda4.status == .ready)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_MODEL_REWRITE"] == "1"))
@MainActor func recommendedRewriteUsesVerifiedSession() async throws {
  let env = ProcessInfo.processInfo.environment
  let store = LocalModelStore(
    directory: URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_DIRECTORY"])),
    helperURL: URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_HELPER"])))
  let suite = TestSettings.suite("rewrite")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer {
    defaults.removePersistentDomain(forName: suite)
    store.cancelAll()
  }
  store.setMode(.recommended, defaults: defaults)
  let service = AIService(
    localModels: store, automaticTranslation: { true },
    selectedModel: { store.selectedID(for: $0, defaults: defaults) }, fmAvailable: { false })
  for (text, tone, required) in [
    ("pls send the report by 16:30 today", RewriteTone.standard, "report"),
    ("ช่วยเช็กใบเสนอราคาให้ผมก่อน 16:30 ครับ", .professional, "ใบเสนอราคา"),
    ("ตามให้หน่อยได้มั้ยครับว่าใบแจ้งหนี้ยังติดอยู่ที่ใคร ผมต้องตอบลูกค้าเช้านี้", .professional, "เช้าวันนี้"),
  ] {
    var options = AIOptions()
    options.tone = tone
    var events = [DiagnosticEvent]()
    let trace = CommandTrace(.rewrite) { events.append($0) }
    let answer = try await CommandTrace.$current.withValue(trace) {
      try await service.response(.rewrite, text: text, options: options)
    }
    trace.finish(.resultReady)
    #expect(answer.modelName == LocalModel.chinda4.title)
    #expect(answer.text.localizedCaseInsensitiveContains(required))
    #expect(!answer.text.contains("พรุ่งนี้"))
    #expect(store.chinda4.status == .ready)
    #expect(events.last?.model == LocalModel.chinda4.id)
    let log = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
    #expect(!log.contains(required) && !log.contains(text) && !log.contains(answer.text))
  }
  var translationOptions = AIOptions(target: .thai)
  translationOptions.translationModelID = LocalModel.chinda4.id
  let translation = try await service.perform(
    .translation, text: "Please send the report by 16:30.", options: translationOptions)
  let rewrite = TranslationRewrite(text: translation.text, language: .thai)
  let response = try await rewrite.run(tone: .professional) { command, source, options in
    do { return .success(try await service.perform(command, text: source, options: options)) } catch
    { return .failure((error as? CommandStatus) ?? .failed) }
  }.get()
  #expect(translation.modelName == LocalModel.chinda4.title)
  #expect(response.modelName == LocalModel.chinda4.title)
  #expect(response.text.contains("รายงาน") && response.text.contains("16:30"))
  store.setMode(.apple, defaults: defaults)
  #expect(store.chinda4.status == .unloaded)
}

/// Exercise real pipes and cancellation without model weights. The fixture logs
/// only process IDs and directions so we can distinguish a warm call from a relaunch.
@MainActor private struct GGUFSessionFixture {
  let root: URL
  let helper: URL
  let store: LocalModelStore
  let file: URL
  let other: LocalModel

  init() throws {
    let manager = FileManager.default
    root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    helper = root.appendingPathComponent("fixture")
    file = root.appendingPathComponent("\(LocalModel.chinda4.id).gguf")
    let weights = Data("GGUFfixture".utf8)
    let digest = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
    try weights.write(to: file)
    other = LocalModel(
      id: "Other-GGUF", title: "Other", url: URL(string: "https://example.invalid/other")!,
      bytes: Int64(weights.count), sha256: digest)
    try weights.write(to: root.appendingPathComponent("\(other.id).gguf"))
    store = LocalModelStore(
      directory: root, helperURL: helper, chinda4Fingerprint: (Int64(weights.count), digest))
    try Self.script.write(to: helper, atomically: true, encoding: .utf8)
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
  }

  func close() {
    store.cancelAll()
    try? FileManager.default.removeItem(at: root)
  }

  var events: [String] {
    let log = root.appendingPathComponent("events")
    let data = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    return data.split(separator: "\n").map(String.init)
  }

  func waitForEvents(_ count: Int) async throws {
    let end = ContinuousClock.now + .seconds(5)
    while events.count < count && ContinuousClock.now < end {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(events.count >= count)
  }

  func run(_ input: String) async throws -> String {
    let pair = try TranslationPair(text: input)
    return try await store.withVerifiedModel(.chinda4) { url in
      try await AdaptiveAIRequest.run(input, byPassage: true) { passage in
        try await LocalModelRunner.process(
          .translation, text: passage, model: url, helper: helper, profile: .chinda4,
          pair: pair, session: store.chinda4)
      }
    }
  }

  private static let script = #"""
    #!/usr/bin/python3
    import json, os, sys, time
    from pathlib import Path
    root = Path(__file__).parent
    assert sys.argv[1:] == [str(root / "ChindaMT-4B.gguf"), "session", "chinda4"]
    def event(value):
        with (root / "events").open("a") as f:
            print(os.getpid(), value, file=f)
    seen = set()
    for line in sys.stdin:
        request = json.loads(line)
        assert set(request) == {"id", "direction", "text"}
        identifier = request["id"]
        assert identifier and identifier not in seen
        seen.add(identifier)
        event(request["direction"])
        text = request["text"]
        reply = {"id":identifier, "status":"ok"}
        if text == "Wait.":
            time.sleep(15)
        if text == "Crash.":
            sys.exit(1)
        if text == "Stale.":
            reply["id"] = "wrong-id"
        if text == "Broken.":
            print("{", flush=True)
            continue
        if text == "Overflow now.":
            reply["status"] = "tooLong"
        elif text == "Partial.":
            reply.update(status="tooLong", text="partial")
        elif text == "Mismatch.":
            reply["status"] = "mismatch"
        elif text == "Failed.":
            reply["status"] = "failed"
        elif text == "Visit `REF0`.":
            reply["text"] = "เปิด `REF0`"
        elif request["direction"] == "th-en":
            reply["text"] = "Thank you."
        else:
            reply["text"] = "ขอบคุณครับ"
        print(json.dumps(reply), flush=True)
    event("EOF")
    """#
}

@Test @MainActor func chinda4SessionKeepsOneHelperThroughOverflowRepairsAndWarmRequests()
  async throws
{
  let fixture = try GGUFSessionFixture()
  defer { fixture.close() }
  #expect(fixture.events.isEmpty)
  let result = try await fixture.run("Overflow now.\r\n\r\nVisit https://example.org.")
  #expect(result == "ขอบคุณครับ ขอบคุณครับ\r\n\r\nเปิด https://example.org")
  #expect(try await fixture.run("ขอบคุณครับ") == "Thank you.")
  let requests = fixture.events
  #expect(requests.map { $0.suffix(5) } == ["en-th", "en-th", "en-th", "en-th", "en-th", "th-en"])
  #expect(Set(requests.map { $0.split(separator: " ")[0] }).count == 1)
  fixture.store.chinda4.releaseWhenIdle()
  try await fixture.waitForEvents(7)
  #expect(fixture.events.last?.hasSuffix("EOF") == true)
}

@Test @MainActor func chinda4SessionRejectsDamagedOrMismatchedRepliesAndDiscardsProgress()
  async throws
{
  let fixture = try GGUFSessionFixture()
  defer { fixture.close() }
  for text in ["Mismatch.", "Failed.", "Stale.", "Broken.", "Crash.", "Partial."] {
    let progress = AIRequestProgress()
    let expected: CommandStatus = text == "Mismatch." ? .translationMismatch : .modelFailed
    let before = fixture.events.count
    await #expect(throws: expected) {
      try await AIRequestProgress.$current.withValue(progress) {
        try await fixture.run("Please send the report.\n" + text)
      }
    }
    #expect(progress.preview.isEmpty && progress.percent == nil)
    #expect(fixture.events.count == before + 2)
  }
  #expect(try await fixture.run("Please send the report.") == "ขอบคุณครับ")
}

@Test @MainActor func chinda4SessionSwitchingLocalModelsAndUninstallingClosesTheIdleHelper()
  async throws
{
  let fixture = try GGUFSessionFixture()
  defer { fixture.close() }
  _ = try await fixture.run("Hello.")
  _ = try await fixture.store.withVerifiedModel(fixture.other) { _ in "ok" }
  try await fixture.waitForEvents(2)
  #expect(fixture.events[1].hasSuffix("EOF") && fixture.store.chinda4.status == .unloaded)
  _ = try await fixture.run("Hello.")
  // Exercise removal without leaving a synthetic file in the user's Trash.
  try FileManager.default.moveItem(
    at: fixture.file, to: fixture.root.appendingPathComponent("removed.gguf"))
  try await fixture.store.remove(.chinda4)
  try await waitForQuickInput { fixture.store.chinda4.status == .unloaded }
  #expect(fixture.store.installedURL(for: .chinda4) == nil)
}

@Test @MainActor func chinda4SessionKeepsWarmHelperWhenAnotherModelRequestIsAlreadyCancelled()
  async throws
{
  let fixture = try GGUFSessionFixture()
  defer { fixture.close() }
  _ = try await fixture.run("Hello.")
  #expect(fixture.store.chinda4.status == .ready)
  var invocations = 0
  let cancelled = Task { @MainActor in
    try await fixture.store.withVerifiedModel(fixture.other) { _ in
      invocations += 1
      return "unexpected"
    }
  }
  cancelled.cancel()
  await #expect(throws: CancellationError.self) { try await cancelled.value }
  #expect(invocations == 0)
  #expect(fixture.store.chinda4.status == .ready)
  #expect(fixture.events.count == 1)
  _ = try await fixture.run("Hello.")
  let requests = fixture.events
  #expect(requests.map { $0.suffix(5) } == ["en-th", "en-th"])
  #expect(Set(requests.map { $0.split(separator: " ")[0] }).count == 1)
}

@Test @MainActor func chinda4SessionCancellationInterruptsBlockedReadAndProtectsTheNextRequest()
  async throws
{
  let fixture = try GGUFSessionFixture()
  defer { fixture.close() }
  let work = Task { try await fixture.run("Wait.") }
  try await fixture.waitForEvents(1)
  await #expect(throws: CommandStatus.modelUnavailable) {
    try await fixture.store.remove(.chinda4)
  }
  work.cancel()
  await #expect(throws: CancellationError.self) { try await work.value }
  #expect(try await fixture.run("Thank you.") == "ขอบคุณครับ")
  #expect(fixture.events.first != fixture.events.last)
  try Data("GGUFcorrupt".utf8).write(to: fixture.file)
  try await waitForQuickInput { fixture.store.chinda4.status == .unloaded }
  await #expect(throws: CommandStatus.modelUnavailable) { try await fixture.run("Thank you.") }
  #expect(fixture.store.state(of: .chinda4) == .failed)
}

@Test @MainActor func chinda4SessionReleasesOnlyAfterTheRequestWhenUnderPressureAndOnExpiry()
  async throws
{
  let fixture = try GGUFSessionFixture()
  defer { fixture.close() }
  let pair = try TranslationPair(text: "Hello.")
  let session = TranslationModelSession(keepAlive: .milliseconds(50))
  func translate() async throws -> String {
    try await session.translate("Hello.", pair: pair, model: fixture.file, helper: fixture.helper)
  }
  _ = try await session.withRequest {
    _ = try await translate()
    session.releaseWhenIdle()
    return try await translate()
  }
  try await fixture.waitForEvents(3)
  #expect(fixture.events[0] == fixture.events[1])
  #expect(fixture.events[2].hasSuffix("EOF"))
  _ = try await session.withRequest { try await translate() }
  try await fixture.waitForEvents(5)
  #expect(fixture.events[4].hasSuffix("EOF"))
  let stalled = TranslationModelSession(startupTimeout: .milliseconds(100))
  await #expect(throws: CommandStatus.modelFailed) {
    try await stalled.withRequest {
      try await stalled.translate("Wait.", pair: pair, model: fixture.file, helper: fixture.helper)
    }
  }
}
