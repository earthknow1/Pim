import AppKit
import CryptoKit
import Foundation
import Network
import Testing
import TypingAssistantCore
import os

@testable import TypingAssistant

@Test @MainActor func cancellingOneShotInferenceStopsAHelperIgnoringTermination() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let helper = root.appending(path: "fixture")
  let script = #"""
    #!/usr/bin/python3
    import signal, sys, time
    from pathlib import Path
    root = Path(__file__).parent
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    if sys.stdin.read() == "Wait.":
        (root / "started").touch()
        time.sleep(3)
        (root / "finished").touch()
    print("Thank you.")
    """#
  try script.write(to: helper, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
  func rewrite(_ text: String) async throws -> String {
    try await LocalModelRunner.process(
      .rewrite, text: text, model: root, helper: helper, source: .english, profile: .gemmaANE)
  }
  let pending = Task { try await rewrite("Wait.") }
  try await waitForQuickInput {
    FileManager.default.fileExists(atPath: root.appending(path: "started").path)
  }
  pending.cancel()
  await #expect(throws: CancellationError.self) { try await pending.value }
  #expect(!FileManager.default.fileExists(atPath: root.appending(path: "finished").path))
  #expect(try await rewrite("Thank you.") == "Thank you.")
}

@Test @MainActor func manualModelRemovalPreservesAnUnrelatedSameSizeGGUF() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LocalModel(
    id: "fixture", title: "Fixture", url: URL(string: "https://example.invalid/model")!,
    bytes: 7, sha256: "23087cd7c7b269c4552f0bd250e0f42c736ae0387c17ce3c3a49c47bfdc763b8")
  let file = root.appending(path: "fixture.gguf")
  let unrelated = Data("GGUFxyz".utf8)
  try unrelated.write(to: file)
  let store = LocalModelStore(directory: root)

  await #expect(throws: CommandStatus.modelUnavailable) { try await store.remove(model) }
  #expect(try Data(contentsOf: file) == unrelated)
}

@Test func listenerStartupWaitsForTheFirstPort() async throws {
  let port = try await waitForListenerPort { update in
    update(.setup, nil)
    update(.waiting(.posix(.EAGAIN)), nil)
    update(.ready, 8080)
    update(.ready, 8081)
    update(.cancelled, nil)
  }
  #expect(port == 8080)
}

@Test func listenerStartupReportsFailures() async {
  let error = NWError.posix(.EADDRINUSE)
  await #expect(throws: error) {
    try await waitForListenerPort { $0(.failed(error), nil) }
  }
  await #expect(throws: ListenerStartupError.missingPort) {
    try await waitForListenerPort { $0(.ready, nil) }
  }
  await #expect(throws: CancellationError.self) {
    try await waitForListenerPort { $0(.cancelled, nil) }
  }
  await #expect(throws: ListenerStartupError.timedOut) {
    try await waitForListenerPort(timeout: .zero) { _ in }
  }
}

@Test func cancellingListenerStartupDiscardsABufferedPort() async {
  let task = Task {
    try await waitForListenerPort { update in
      update(.ready, 8080)
      withUnsafeCurrentTask { $0?.cancel() }
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

/// Sends the first half of a file at once and the rest when the test asks for it.
private func serveInTwoHalves(_ body: Data) async throws
  -> (url: URL, finish: @Sendable () -> Void, listener: NWListener)
{
  let parameters = NWParameters.tcp
  parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
  let listener = try NWListener(using: parameters)
  let connection = OSAllocatedUnfairLock<NWConnection?>(uncheckedState: nil)
  let half = body.count / 2
  listener.newConnectionHandler = { client in
    connection.withLock { $0 = client }
    client.start(queue: .global())
    client.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
      let head = Data(
        "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
      client.send(content: head + body.prefix(half), completion: .idempotent)
    }
  }
  let port = try await startTestListener(listener)
  return (
    URL(string: "http://127.0.0.1:\(port)/model.gguf")!,
    { connection.withLock { $0?.send(content: body.suffix(from: half), completion: .idempotent) } },
    listener
  )
}

@Test @MainActor func modelDownloadShowsProgressBeforeItEnds() async throws {
  let body = Data("GGUF".utf8) + Data(repeating: 7, count: 400_000)
  let server = try await serveInTwoHalves(body)
  defer { server.listener.cancel() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LocalModel(
    id: "fixture", title: "Fixture", url: server.url, bytes: Int64(body.count),
    sha256: SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined())
  let store = LocalModelStore(directory: root)
  let install = store.install(model)
  defer { install.cancel() }
  try await waitForQuickInput {
    if case .downloading(let part) = store.state(of: model) { part > 0 } else { false }
  }
  server.finish()
  await install.value
  #expect(store.state(of: model) == .installed)
}

@Test @MainActor func switchingToCustomDuringRepairKeepsTheSavedLanguageOverride() async throws {
  let suite = TestSettings.suite("PimTests.repair")
  let defaults = try #require(UserDefaults(suiteName: suite))
  let root = try makeTemporaryDirectory()
  defer {
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }
  let model = LocalModel.chinda4
  let store = LocalModelStore(
    directory: root,
    chinda4Fingerprint: (7, "23087cd7c7b269c4552f0bd250e0f42c736ae0387c17ce3c3a49c47bfdc763b8")
  ) { _, _ in
    let download = root.appending(path: "fixture")
    try Data("GGUFabc".utf8).write(to: download)
    return download
  }
  store.setMode(.apple, defaults: defaults)
  Preferences.setOverride(model.id, for: .englishToThai, defaults: defaults)
  try Data("GG".utf8).write(to: root.appending(path: "\(model.id).gguf"))
  let repair = store.install(model, availableCapacity: { _ in model.bytes })
  store.setMode(.custom, defaults: defaults)
  await repair.value
  #expect(store.selectedID(for: .englishToThai, defaults: defaults) == model.id)
  await store.removeUnused([model]) { store.isSavedForCustom($0, defaults: defaults) }
  #expect(store.state(of: model) == .installed)
}

@Test(arguments: [ModelMode.apple, .recommended], [false, true])
@MainActor func missingTaskModelKeepsLanguageInheritanceAndDeliberateOverride(
  mode: ModelMode, hasOverride: Bool
) throws {
  let suite = TestSettings.suite("PimTests.missing-task")
  let defaults = try #require(UserDefaults(suiteName: suite))
  let root = URL.temporaryDirectory.appending(path: suite)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer {
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }
  func makeStore() -> LocalModelStore {
    LocalModelStore(
      directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"),
      chinda4Fingerprint: (4, "fixture"))
  }
  let model = LocalModel.chinda4
  Preferences.setTaskModel(model.id, for: .translation, defaults: defaults)
  if hasOverride {
    Preferences.setOverride(LocalModel.appleID, for: .englishToThai, defaults: defaults)
  }
  let store = makeStore()
  store.setMode(mode, defaults: defaults)
  store.setMode(.custom, defaults: defaults)
  #expect(Preferences.taskModel(.translation, defaults: defaults) == LocalModel.appleID)
  #expect(Preferences.followsTask(.thaiToEnglish, defaults: defaults))
  #expect(Preferences.followsTask(.englishToThai, defaults: defaults) == !hasOverride)
  for route in ModelTask.translation.routes {
    #expect(store.selectedID(for: route, defaults: defaults) == LocalModel.appleID)
  }
  try Data("GGUF".utf8).write(to: root.appending(path: "\(model.id).gguf"))
  Preferences.setTaskModel(model.id, for: .translation, defaults: defaults)
  for prefs in [defaults, try #require(UserDefaults(suiteName: suite))] {
    let reopened = makeStore()
    #expect(Preferences.followsTask(.thaiToEnglish, defaults: prefs))
    #expect(Preferences.followsTask(.englishToThai, defaults: prefs) == !hasOverride)
    #expect(reopened.selectedID(for: .thaiToEnglish, defaults: prefs) == model.id)
    #expect(
      reopened.selectedID(for: .englishToThai, defaults: prefs)
        == (hasOverride ? LocalModel.appleID : model.id))
  }
}

@Test @MainActor func retryingAGGUFDownloadPreservesUnverifiedDataAtTheModelPath() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LocalModel(
    id: "fixture", title: "Fixture", url: URL(string: "https://example.invalid/model")!,
    bytes: 7, sha256: "23087cd7c7b269c4552f0bd250e0f42c736ae0387c17ce3c3a49c47bfdc763b8")
  let file = root.appending(path: "fixture.gguf")
  let verified = Data("GGUFabc".utf8)
  let unrelated = Data("GGUFxyz".utf8)
  try unrelated.write(to: file)
  let store = LocalModelStore(directory: root) { _, _ in
    let temp = root.appending(path: UUID().uuidString)
    try verified.write(to: temp)
    return temp
  }
  await #expect(throws: CommandStatus.modelUnavailable) { try await store.verifiedURL(for: model) }
  let cancelled = store.install(model)
  store.cancel(model)
  await cancelled.value
  #expect(store.state(of: model) == .failed)
  #expect(!store.pendingCleanup(model))
  #expect(try Data(contentsOf: file) == unrelated)

  await store.install(model).value
  let installed = try await store.verifiedURL(for: model)
  #expect(try Data(contentsOf: installed) == verified)
  let copies = try FileManager.default.contentsOfDirectory(
    at: root, includingPropertiesForKeys: nil)
  #expect(copies.contains { (try? Data(contentsOf: $0)) == unrelated })
}

@Test @MainActor func installingRejectsWrongBytesAndMakesVerifiedModelAvailableAfterRestart()
  async throws
{
  let bytes = Data("GGUFsynthetic".utf8)
  let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let location = root.appendingPathComponent("models")
  let model = LocalModel(
    id: "test", title: "Test Model", url: URL(string: "https://example.invalid/model")!,
    bytes: Int64(bytes.count), sha256: digest)
  let wrongBytes = Data("GGUFincorrect".utf8)
  try #require(wrongBytes.count == bytes.count)
  try #require(wrongBytes.prefix(4) == bytes.prefix(4))
  let wrongDownload = root.appendingPathComponent("wrong.gguf")
  await confirmation("Wrote the download with incorrect content") { wroteWrongBytes in
    let store = LocalModelStore(directory: location) { _, _ in
      try wrongBytes.write(to: wrongDownload)
      wroteWrongBytes()
      return wrongDownload
    }
    await store.install(model, availableCapacity: { _ in model.bytes }).value
    #expect(store.state(of: model) == .failed)
    #expect(store.installedURL(for: model) == nil)
    #expect(!FileManager.default.fileExists(atPath: wrongDownload.path))
  }

  let ready = LocalModelStore(directory: location) { _, _ in
    let temp = root.appendingPathComponent(UUID().uuidString)
    try bytes.write(to: temp)
    return temp
  }
  await ready.install(model, availableCapacity: { _ in model.bytes }).value
  #expect(ready.state(of: model) == .installed)
  let reopened = LocalModelStore(directory: location)
  let installedURL = try #require(reopened.installedURL(for: model))
  #expect(try Data(contentsOf: installedURL) == bytes)
  try Data("GGUFcorrupt!!".utf8).write(to: installedURL)
  do {
    _ = try await reopened.verifiedURL(for: model)
    Issue.record("Inference must reject a changed installed file.")
  } catch {
    #expect(reopened.state(of: model) == .failed)
  }
  #expect(!reopened.pendingCleanup(model))
  try bytes.write(to: installedURL)
  #expect(try await reopened.verifiedURL(for: model) == installedURL)
  #expect(reopened.state(of: model) == .installed)
  #expect(reopened.pendingCleanup(model))
}

@Test(
  .enabled(if: ProcessInfo.processInfo.environment["TA_LOCAL_MODEL_HELPER"] != nil)
) @MainActor func catalogModelDownloadsAndProcessesSelection() async throws {
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_HELPER"]))
  let root = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_DIRECTORY"]), isDirectory: true)
  let model = try #require(
    LocalModel.catalog.first { $0.id == (env["TA_LOCAL_MODEL_ID"] ?? LocalModel.chinda4.id) })
  let store = LocalModelStore(directory: root, helperURL: helper)
  defer { store.cancelAll() }
  await store.install(model).value
  try #require(store.state(of: model) == .installed)
  let rendered = try await store.withVerifiedModel(model) { url in
    try await LocalModelRunner.process(
      .translation, text: "กรุณาปิดประตู", model: url, helper: helper, profile: model.profile,
      session: store.chinda4)
  }
  #expect(rendered.localizedCaseInsensitiveContains("door"))
  guard model.supports(.rewrite) else { return }
  let rewritten = try await store.withVerifiedModel(model) { file in
    try await LocalModelRunner.process(
      .rewrite, text: "Please send me the report when you can.", model: file, helper: helper,
      profile: model.profile, session: store.chinda4)
  }
  #expect(rewritten.localizedCaseInsensitiveContains("report"))
}

@Test @MainActor func modelAssignmentsRespectCapabilitiesModeAndInstallation() throws {
  let restore = preserveDefaults(modelPreferenceKeys)
  defer { restore() }
  for key in modelPreferenceKeys { UserDefaults.standard.removeObject(forKey: key) }
  #expect(LocalModel.catalog == [.chinda4])
  #expect(LocalModel.chinda4.supports(.translation) && LocalModel.chinda4.supports(.rewrite))
  #expect(!LocalModel.chinda4.supports(route: .otherTranslation))
  #expect(!LocalModel.gemmaANE.supports(.translation) && LocalModel.gemmaANE.supports(.rewrite))
  for route in ModelRoute.allCases {
    Preferences.setModelID(LocalModel.appleID, for: route)
  }
  let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let settings = SettingsModel(models: LocalModelStore(directory: location))
  var changes = 0
  settings.onChange = { changes += 1 }
  settings.setModelID(LocalModel.chinda4.id, for: .rewriteThai)
  settings.setModelID(LocalModel.gemmaANE.id, for: .rewriteThai)
  #expect(changes == 0)
  for mode in [ModelMode.apple, .recommended] {
    settings.setModelMode(mode)
    let count = changes
    settings.setModelID(LocalModel.appleID, for: .rewriteThai)
    #expect(settings.modelMode == mode && changes == count)
  }
  #expect(ModelRoute.allCases.allSatisfy { settings.modelID(for: $0) == LocalModel.appleID })
  Preferences.setModelID(LocalModel.gemmaANE.id, for: .thaiToEnglish)
  #expect(Preferences.modelID(.thaiToEnglish) == LocalModel.appleID)
  Preferences.setModelID(LocalModel.chinda4.id, for: .otherTranslation)
  #expect(Preferences.modelID(.otherTranslation) == LocalModel.appleID)
}

@Test func localModelRestoresOnlyAddedWrappersAroundExactLiterals() throws {
  let source = "ดู src/main.swift แล้วรัน `make test` สำหรับ PO-742"
  let formatted = "Check `src/main.swift` and run `make test` for `PO-742`."
  let output = LocalModelRunner.removingAddedBackticks(from: formatted, source: source)
  #expect(output == "Check src/main.swift and run `make test` for PO-742.")
  try TranslationRules.validate(source: source, output: output)
  for changed in [
    formatted.replacingOccurrences(of: "main.swift", with: "main.rs"),
    formatted.replacingOccurrences(of: "`make test`", with: "make test"),
    formatted + " `PO-742`",
  ] {
    let cleaned = LocalModelRunner.removingAddedBackticks(from: changed, source: source)
    #expect(throws: TranslationFailure.invalidResult) {
      try TranslationRules.validate(source: source, output: cleaned)
    }
  }
  let code = "Keep `src/main.swift` and `extra`."
  #expect(LocalModelRunner.removingAddedBackticks(from: code, source: code) == code)
}

@Test @MainActor func cleanupRemovesOnlyVerifiedUnassignedIdleFiles() async throws {
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try manager.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? manager.removeItem(at: root) }
  let bytes = Data("GGUFtest".utf8)
  let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  func model(_ id: String) -> LocalModel {
    LocalModel(
      id: id, title: id, url: URL(string: "https://example.invalid/fixture")!,
      bytes: Int64(bytes.count), sha256: digest)
  }
  func file(_ name: String) -> URL { root.appendingPathComponent("\(name).gguf") }
  let store = LocalModelStore(directory: root)
  func trash(_ url: URL) throws {
    try manager.moveItem(at: url, to: root.appending(path: "trashed-\(url.lastPathComponent)"))
  }
  let shared = model("shared")
  let candidates = [shared, model("unused"), model("changed"), model("link")]
  for name in ["shared", "unused", "unrelated"] { try bytes.write(to: file(name)) }
  try Data("GGUFedit".utf8).write(to: file("changed"))
  try manager.createSymbolicLink(at: file("link"), withDestinationURL: file("unrelated"))

  // Two tasks share a download. Changing one of them cannot remove it.
  var assignments: [ModelRoute: String] = [.rewriteThai: shared.id, .rewriteEnglish: shared.id]
  assignments[.rewriteThai] = LocalModel.appleID
  await store.removeUnused(candidates, trash: trash) { assignments.values.contains($0) }
  #expect(try Data(contentsOf: file("shared")) == bytes)
  #expect(!manager.fileExists(atPath: file("unused").path))
  #expect(try Data(contentsOf: file("changed")) == Data("GGUFedit".utf8))
  #expect(try Data(contentsOf: file("unrelated")) == bytes)
  #expect(try file("link").resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)

  assignments[.rewriteEnglish] = LocalModel.appleID
  _ = try await store.withVerifiedModel(shared) { url in
    await store.removeUnused(candidates, trash: trash) { assignments.values.contains($0) }
    let preserved = try Data(contentsOf: url)
    #expect(preserved == bytes)
    return "done"
  }
  await store.removeUnused(candidates, trash: trash) { assignments.values.contains($0) }
  #expect(store.state(of: shared) == .available)
  #expect(!manager.fileExists(atPath: file("shared").path))
  #expect(!store.cleanupFailed)
}

@Test @MainActor func retiredModelsAreUnavailableAndCannotBeDownloadedAgain() async throws {
  let name = TestSettings.suite("model-retirement")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let store = LocalModelStore(
    directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  ) { _, _ in
    Issue.record("A retired model should not be downloaded.")
    throw CommandStatus.modelUnavailable
  }
  #expect(LocalModel.catalog == [.chinda4])
  for obsolete in LocalModel.retired {
    #expect(!LocalModel.catalog.contains(obsolete))
    defaults.set(obsolete.id, forKey: "aiModel.translation")
    defaults.set(obsolete.id, forKey: "aiModel.rewrite.th")
    #expect(Preferences.modelID(.thaiToEnglish, defaults: defaults) == LocalModel.appleID)
    #expect(Preferences.modelID(.rewriteThai, defaults: defaults) == LocalModel.appleID)
    await store.install(obsolete).value
    #expect(store.installedURL(for: obsolete) == nil)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_AI_OPTIONS_SMOKE"] == "1"))
@MainActor func directedTranslationsAndRewriteStylesUseInstalledModels() async throws {
  let env = ProcessInfo.processInfo.environment
  let models = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_DIRECTORY"]))
  let helper = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_HELPER"]))
  let store = LocalModelStore(directory: models, helperURL: helper)
  defer { store.cancelAll() }
  let chinda = AIService(localModels: store, selectedModel: { _ in LocalModel.chinda4.id })
  let en = try await chinda.response(
    .translation, text: "กรุณาส่งรายงานให้ผมก่อน 16:30 วันนี้ครับ", options: .init(target: .english))
  #expect(en.modelName == LocalModel.chinda4.title && en.text.contains("16:30"))
  #expect(TranslationRules.sourceLanguage(for: en.text) == .english)
  let th = try await chinda.response(
    .translation, text: "Please send the report by 16:30 today.", options: .init(target: .thai))
  #expect(th.modelName == LocalModel.chinda4.title && th.text.contains("16:30"))
  #expect(TranslationRules.sourceLanguage(for: th.text) == .thai)
  await #expect(throws: TranslationFailure.unsupported) {
    try await chinda.response(
      .translation, text: "Bonjour, pouvez-vous relire ce document ?",
      options: .init(target: .thai))
  }
  var rewriters = [LocalModel.chinda4]
  if LocalModel.packs.contains(.gemmaANE), store.state(of: .gemmaANE) == .installed {
    rewriters.append(.gemmaANE)
  }
  for model in rewriters {
    let service = AIService(localModels: store, selectedModel: { _ in model.id })
    let original = "Could you please take a moment to send the report by 16:30 today?"
    var outputs = Set<String>()
    for tone in RewriteTone.allCases where tone != .standard {
      let answer = try await service.response(.rewrite, text: original, options: .init(tone: tone))
      #expect(answer.modelName == model.title && answer.text.contains("16:30"))
      #expect(TranslationRules.sourceLanguage(for: answer.text) == .english)
      outputs.insert(answer.text)
    }
    #expect(outputs.count >= 2)
    let thai = try await service.response(
      .rewrite,
      text: "รบกวนช่วยส่งรายงานให้ผมภายในวันนี้หน่อยครับ", options: .init(tone: .concise))
    #expect(thai.modelName == model.title)
    #expect(TranslationRules.sourceLanguage(for: thai.text) == .thai)
  }
}

@Test func supportedSourceLanguagesRemainIndependentOfDestinations() {
  #expect(LocalModel.chinda4.translationLanguages == [.english, .thai])
  #expect(LocalModel.gemmaANE.translationLanguages.isEmpty)
  for model in LocalModel.catalog {
    #expect(model.translationLanguages.isSuperset(of: TranslationLanguage.destinations))
    for language in model.translationLanguages {
      #expect(
        language.name() != language.identifier, "Missing display name: \(language.identifier)")
    }
  }
}

@Test @MainActor func cleanupWarningsMatchTheIdleUnreferencedModelsThatWillBeTrashed() async throws
{
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try manager.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? manager.removeItem(at: root) }
  let bytes = Data("GGUFtest".utf8)
  let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  let model = LocalModel(
    id: "fixture", title: "Fixture", url: URL(string: "https://example.invalid/model")!,
    bytes: Int64(bytes.count), sha256: digest)
  let file = root.appendingPathComponent("fixture.gguf")
  let store = LocalModelStore(directory: root) { _, _ in
    Issue.record("Low space should prevent a download")
    throw CommandStatus.modelUnavailable
  }
  #expect(store.cleanupCandidate(model, isReferenced: { _ in false }))
  #expect(!store.cleanupCandidate(model, isReferenced: { $0 == model.id }))
  #expect(!store.cleanupCandidate(.chinda4, isReferenced: { _ in false }))
  #expect(!store.cleanupCandidate(.gemmaANE, isReferenced: { _ in false }))
  await store.install(model, availableCapacity: { _ in 0 }).value
  try #require(store.state(of: model) == .spaceNeeded)
  try bytes.write(to: file)
  store.refreshInventory()
  #expect(store.pendingCleanup(model))
  _ = try await store.withVerifiedModel(model) { _ in
    #expect(!store.cleanupCandidate(model, isReferenced: { _ in false }))
    await #expect(throws: CommandStatus.modelUnavailable) { try await store.remove(model) }
    return "done"
  }
  #expect(store.cleanupCandidate(model, isReferenced: { _ in false }))
  let trashed = root.appending(path: "trashed")
  await store.removeUnused(
    [model], trash: { try manager.moveItem(at: $0, to: trashed) }, isSelected: { _ in false })
  #expect(try Data(contentsOf: trashed) == bytes)
  #expect(store.installedURL(for: model) == nil)
}

@Test @MainActor func lowSpaceRetryDoesNotCountFailedGGUFAsPendingCleanup() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LocalModel(
    id: "fixture", title: "Fixture", url: URL(string: "https://example.invalid/model")!,
    bytes: 7, sha256: "23087cd7c7b269c4552f0bd250e0f42c736ae0387c17ce3c3a49c47bfdc763b8")
  let file = root.appending(path: "fixture.gguf")
  try Data("GGUFxyz".utf8).write(to: file)
  let store = LocalModelStore(directory: root) { _, _ in
    Issue.record("Low space should prevent a download")
    throw CommandStatus.modelUnavailable
  }
  await #expect(throws: CommandStatus.modelUnavailable) { try await store.verifiedURL(for: model) }
  try #require(!store.pendingCleanup(model))
  await store.install(model, availableCapacity: { _ in 1 }).value
  try #require(store.state(of: model) == .spaceNeeded)
  store.refreshInventory()
  #expect(!store.pendingCleanup(model))
  #expect(try Data(contentsOf: file) == Data("GGUFxyz".utf8))

  let restored = Data("GGUFabc".utf8)
  try restored.write(to: file, options: .atomic)
  store.refreshInventory()
  #expect(store.state(of: model) == .installed)
  #expect(store.pendingCleanup(model))
  let trashed = root.appending(path: "trashed")
  await store.removeUnused(
    [model], trash: { try FileManager.default.moveItem(at: $0, to: trashed) },
    isSelected: { _ in false })
  #expect(try Data(contentsOf: trashed) == restored)
  #expect(store.state(of: model) == .available)
}

@Test @MainActor func modelRemovalFailureFollowsTheRebuiltSettingsWindow() async throws {
  let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
  let store = LocalModelStore(directory: directory)
  let first = SettingsModel(models: store)
  let second = SettingsModel(models: store)
  let third = SettingsModel(models: store)
  let removal = Task { await first.remove(.chinda4) }
  second.restoreNavigation(from: first)
  third.restoreNavigation(from: second)
  await removal.value
  try #require(first.removalError == LocalModel.chinda4.id)
  #expect(third.removalError == LocalModel.chinda4.id)
  #expect(!third.voiceRemovalFailed)
  await third.remove(.gemmaANE)
  #expect(third.removalError == LocalModel.gemmaANE.id)
  #expect(SettingsModel(models: store).removalError == nil)
}

@Test @MainActor func modelRepairClearsRemovalFailureOnlyForTheReplacedFile() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = LocalModelStore(directory: root) { _, _ in
    let download = root.appending(path: UUID().uuidString)
    try Data("GGUFabc".utf8).write(to: download)
    return download
  }
  let settings = SettingsModel(models: store)
  let model = LocalModel(
    id: "broken", title: "Broken", url: URL(string: "https://example.invalid/model")!,
    bytes: 7, sha256: "23087cd7c7b269c4552f0bd250e0f42c736ae0387c17ce3c3a49c47bfdc763b8")
  let other = LocalModel(
    id: "other", title: "Other", url: model.url, bytes: model.bytes, sha256: model.sha256)
  try Data("GGUFxyz".utf8).write(to: root.appending(path: "broken.gguf"))
  await settings.remove(model)
  try #require(store.state(of: model) == .failed && settings.removalError == model.id)
  await store.install(other).value
  try #require(store.state(of: other) == .installed)
  #expect(settings.removalError == model.id)
  await store.install(model).value
  try #require(store.state(of: model) == .installed)
  #expect(settings.removalError == nil)
}
