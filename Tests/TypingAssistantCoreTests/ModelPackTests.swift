import CryptoKit
import Foundation
import Testing
import TypingAssistantCore

@testable import TypingAssistant

private let packFixture = LocalModel(
  id: "Fixture", title: "Test", url: URL(string: "https://example.invalid/fixture")!,
  bytes: 12, sha256: "e3509f6a55d272c2fee1fba9e3ccb8be4fd71976e6dd77056687eb9328eddedb",
  profile: .gemmaANE)

private func writePack(_ url: URL) throws {
  let weights = url.appendingPathComponent("0.mlmodelc/weights")
  try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
  try Data("test".utf8).write(to: weights.appendingPathComponent("a"))
  try Data("GGUFtest".utf8).write(to: url.appendingPathComponent("vocabulary.gguf"))
}

private func writeSparseDownload(_ model: LocalModel, in root: URL) throws {
  let file = root.appendingPathComponent("\(model.id).gguf")
  try Data("GGUF".utf8).write(to: file)
  let handle = try FileHandle(forWritingTo: file)
  defer { try? handle.close() }
  try handle.truncate(atOffset: UInt64(model.bytes))
}

@Test @MainActor func packVerificationCoversEveryPathAndRechecksChangedBytes() async throws {
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? manager.removeItem(at: root) }
  let pack = root.appendingPathComponent("Fixture.pimmodel")
  try writePack(pack)
  let store = LocalModelStore(directory: root) { _, _ in
    Issue.record("An ANE pack must never start a GGUF download")
    throw CommandStatus.modelUnavailable
  }
  await store.install(packFixture).value
  let url = try await store.verifiedURL(for: packFixture)
  #expect(url.standardizedFileURL.path == pack.standardizedFileURL.path)
  await store.removeUnused([packFixture]) { _ in false }
  #expect(try await store.verifiedURL(for: packFixture) == url)

  let inner = pack.appendingPathComponent("0.mlmodelc/weights/a")
  let oldDate = try inner.resourceValues(forKeys: [.contentModificationDateKey])
    .contentModificationDate
  try Data("evil".utf8).write(to: inner)
  try manager.setAttributes([.modificationDate: try #require(oldDate)], ofItemAtPath: inner.path)
  await #expect(throws: CommandStatus.modelUnavailable) {
    try await store.verifiedURL(for: packFixture)
  }
  #expect(store.state(of: packFixture) == .failed)

  try Data("test".utf8).write(to: inner)
  let other = inner.deletingLastPathComponent().appendingPathComponent("b")
  try manager.moveItem(at: inner, to: other)
  await #expect(throws: CommandStatus.modelUnavailable) {
    try await ModelPack.verify(pack, model: packFixture)
  }
  let outside = root.appendingPathComponent("other")
  try manager.moveItem(at: other, to: outside)
  try manager.createSymbolicLink(at: inner, withDestinationURL: outside)
  #expect(throws: CommandStatus.modelUnavailable) {
    try ModelPack(at: pack, bytes: packFixture.bytes)
  }
  #expect(try Data(contentsOf: outside) == Data("test".utf8))
}

@Test(arguments: [false, true])
@MainActor func oneShotGemmaChecksWeightsBeforeEachLaunch(replace: Bool) async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let helper = root.appending(path: "fixture")
  try writePack(root.appending(path: "\(packFixture.id).pimmodel"))
  if replace { try Data("edit".utf8).write(to: root.appending(path: "swap")) }
  let script = #"""
    #!/bin/sh
    set -eu
    cd "$(dirname "$1")"
    echo "$2 $3" >> launches
    if [ -e swap ]; then mv swap "$1/0.mlmodelc/weights/a"; fi
    cat
    """#
  try script.write(to: helper, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
  let store = LocalModelStore(directory: root, helperURL: helper)
  let service = AIService(
    localModels: store, modelCatalog: [packFixture], selectedModel: { _ in packFixture.id })
  let input = "Please send the report.\nPlease review the draft."
  let progress = AIRequestProgress()
  var preview: String?
  progress.onFirstPassage = { [weak progress] in preview = progress?.preview }
  try await AIRequestProgress.$current.withValue(progress) {
    if replace {
      await #expect(throws: CommandStatus.modelUnavailable) {
        try await service.response(.rewrite, text: input, rewriteLanguage: .english)
      }
      #expect(progress.preview.isEmpty && progress.percent == nil)
      #expect(store.state(of: packFixture) == .failed)
    } else {
      let answer = try await service.response(.rewrite, text: input, rewriteLanguage: .english)
      #expect(answer.text == input && answer.modelName == packFixture.title)
    }
  }
  #expect(preview == "Please send the report.")
  let launches = try String(contentsOf: root.appending(path: "launches"), encoding: .utf8)
  #expect(launches == String(repeating: "rewrite-en gemmaANE\n", count: replace ? 1 : 2))
  #expect(!store.isBusy(packFixture))
}

@Test @MainActor func localTranslationRejectsUnsupportedPairsBeforeLaunchingAHelper() async throws {
  let file = URL(fileURLWithPath: "/nonexistent")
  await #expect(throws: TranslationFailure.unsupported) {
    try await LocalModelRunner.process(
      .translation, text: "Bonjour, pourriez-vous relire ce document ?", model: file, helper: file,
      profile: .chinda4)
  }
  await #expect(throws: TranslationFailure.unsupported) {
    try await LocalModelRunner.process(
      .translation, text: "Please send the report.", model: file, helper: file, profile: .gemmaANE)
  }
  #expect(!LocalModel.chinda4.supports(route: .otherTranslation))
  #expect(LocalModel.chinda4.translationLanguages == [.thai, .english])
  #expect(LocalModel.chinda4.supports(route: .thaiToEnglish))
  #expect(LocalModel.chinda4.supports(route: .englishToThai))
  #expect(!LocalModel.gemmaANE.supports(.translation) && LocalModel.gemmaANE.supports(.rewrite))
  #expect(LocalModel.gemmaANE.translationLanguages.isEmpty)
}

@Test @MainActor func importedPacksAreCopiedAndVerifiedWithoutReplacingOrDeletingTheSource()
  async throws
{
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? manager.removeItem(at: root) }
  let original = root.appendingPathComponent("external.pimmodel")
  let support = root.appendingPathComponent("support")
  let store = LocalModelStore(directory: support)
  try writePack(original)
  let first = store.importPack(packFixture, from: original)
  let second = store.importPack(packFixture, from: original)
  await first.value
  await second.value
  let installed = try await store.verifiedURL(for: packFixture)
  #expect(installed.deletingLastPathComponent().standardizedFileURL.path == support.path)
  try Data("bad".utf8).write(to: original.appendingPathComponent("vocabulary.gguf"))
  await store.importPack(packFixture, from: original).value
  #expect(try await store.verifiedURL(for: packFixture) == installed)
  let newStore = LocalModelStore(directory: root.appendingPathComponent("invalid"))
  await newStore.importPack(packFixture, from: original).value
  #expect(newStore.state(of: packFixture) == .failed)
  #expect(newStore.installedURL(for: packFixture) == nil)
  #expect(
    try Data(contentsOf: original.appendingPathComponent("vocabulary.gguf")) == Data("bad".utf8))
}

@Test @MainActor func cancelledImportCanStillIdentifyAnUnchangedStagingCopy() async throws {
  let staging = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: staging) }
  try writePack(staging)
  let original = try ModelPack(at: staging)
  let cleanup = Task { @MainActor in
    #expect(try ModelPack(at: staging) == original)
    try Data("edit".utf8).write(to: staging.appending(path: "0.mlmodelc/weights/a"))
    #expect(try ModelPack(at: staging) != original)
  }
  cleanup.cancel()
  try await cleanup.value
}

@Test @MainActor func reimportRecoversAnIncompletePackAndPreservesBothCopies() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let original = root.appending(path: "original.pimmodel")
  let support = root.appending(path: "support")
  try writePack(original)
  let store = LocalModelStore(directory: support)
  await store.importPack(packFixture, from: original).value
  let installed = try await store.verifiedURL(for: packFixture)
  let weights = "0.mlmodelc/weights/a"
  let truncated = Data("x".utf8)
  try truncated.write(to: installed.appending(path: weights))
  #expect(store.installedBytes(packFixture) == 9)
  await #expect(throws: CommandStatus.modelUnavailable) { try await store.remove(packFixture) }
  #expect(try Data(contentsOf: installed.appending(path: weights)) == truncated)

  let cancelled = store.importPack(packFixture, from: original)
  store.cancel(packFixture)
  await cancelled.value
  #expect(store.state(of: packFixture) == .failed)
  #expect(try Data(contentsOf: installed.appending(path: weights)) == truncated)

  await store.importPack(packFixture, from: original).value
  let repaired = try await store.verifiedURL(for: packFixture)
  #expect(try Data(contentsOf: repaired.appending(path: weights)) == Data("test".utf8))
  #expect(try Data(contentsOf: original.appending(path: weights)) == Data("test".utf8))
  let copies = try FileManager.default.contentsOfDirectory(
    at: support, includingPropertiesForKeys: nil)
  #expect(copies.contains { (try? Data(contentsOf: $0.appending(path: weights))) == truncated })
}

@Test @MainActor func launchMigratesModelModeOnceAndPreservesEffectiveRoutes() throws {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSparseDownload(.chinda4, in: root)
  let helper = URL(fileURLWithPath: "/usr/bin/false")
  let log = root.appendingPathComponent("events-2026-12-14.jsonl")
  let old = #"{"stage":"lifecycle","version":"0.12.1"}"# + "\n"
  let recent = #"{"stage":"lifecycle","version":"0.13.0"}"# + "\n"
  try Data(old.utf8).write(to: root.appendingPathComponent("events-2026-12-13.jsonl"))

  func check(
    _ expected: ModelMode, translation: String, marker: Bool = true, history: String = old,
    saved: [String: Any] = [:]
  ) throws {
    let suite = TestSettings.suite("upgrade")
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    if marker { prefs.set(true, forKey: "migratedNumberRowShortcuts") }
    for (key, value) in saved { prefs.set(value, forKey: key) }
    for evidence in [history, expected == .apple ? old : recent] {
      try Data(evidence.utf8).write(to: log)
      let defaults = try #require(UserDefaults(suiteName: suite))
      Preferences.migrateDefaults(defaults: defaults, diagnosticsDirectory: root)
      #expect(defaults.bool(forKey: "migratedNumberRowShortcuts"))
      #expect(defaults.string(forKey: "modelMode") == expected.rawValue)
      #expect(Preferences.modelMode(defaults: defaults) == expected)
      let store = LocalModelStore(directory: root, helperURL: helper)
      #expect(store.selectedID(for: .englishToThai, defaults: defaults) == translation)
      #expect(
        store.selectedID(for: .rewriteThai, defaults: defaults)
          == (expected == .recommended ? LocalModel.chinda4.id : LocalModel.appleID))
      #expect(try Data(contentsOf: log) == Data(evidence.utf8))
    }
  }

  try check(.apple, translation: LocalModel.appleID, marker: false)
  try check(.recommended, translation: LocalModel.chinda4.id)
  try check(.apple, translation: LocalModel.appleID, history: recent)
  try check(.apple, translation: LocalModel.appleID, history: old + recent)
  try check(.apple, translation: LocalModel.appleID, history: old + "{")
  try check(.apple, translation: LocalModel.appleID, history: "")
  try check(
    .recommended, translation: LocalModel.chinda4.id, history: recent,
    saved: ["automaticModels": true, "aiModel.translation": LocalModel.appleID])
  try check(.custom, translation: LocalModel.appleID, saved: ["automaticModels": false])
  try check(
    .custom, translation: LocalModel.chinda4.id,
    saved: ["aiModel.translation": LocalModel.chinda4.id])
  try check(
    .custom, translation: LocalModel.chinda4.id,
    saved: ["aiModel.translation.en": LocalModel.chinda4.id])
  try check(
    .apple, translation: LocalModel.appleID,
    saved: ["modelMode": "apple", "automaticModels": true])
}

@Test @MainActor func automaticModelSelectionUsesInstalledPacksAndPreservesExplicitChoices() throws
{
  let name = TestSettings.suite("automatic")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? manager.removeItem(at: root) }
  let helper = URL(fileURLWithPath: "/usr/bin/false")
  let store = LocalModelStore(directory: root, helperURL: helper)
  func selected(_ route: ModelRoute) -> String { store.selectedID(for: route, defaults: defaults) }
  #expect(Preferences.modelMode(defaults: defaults) == .apple)
  #expect(ModelRoute.allCases.allSatisfy { selected($0) == LocalModel.appleID })
  defaults.set(LocalModel.chinda4.id, forKey: "aiModel.translation")
  #expect(Preferences.modelMode(defaults: defaults) == .custom)
  #expect(selected(.thaiToEnglish) == LocalModel.chinda4.id)
  defaults.set(true, forKey: "automaticModels")
  #expect(Preferences.modelMode(defaults: defaults) == .recommended)
  try writePack(root.appendingPathComponent("\(LocalModel.gemmaANE.id).pimmodel"))
  #expect(ModelRoute.allCases.allSatisfy { selected($0) == LocalModel.appleID })
  defaults.set(false, forKey: "automaticModels")
  #expect(Preferences.modelMode(defaults: defaults) == .custom)
  Preferences.setModelID(LocalModel.appleID, for: .rewriteThai, defaults: defaults)
  try writeSparseDownload(.chinda4, in: root)
  store.setMode(.recommended, defaults: defaults)
  for route in ModelRoute.allCases {
    #expect(
      selected(route) == (route == .otherTranslation ? LocalModel.appleID : LocalModel.chinda4.id))
  }
  store.setMode(.custom, defaults: defaults)
  #expect(selected(.rewriteThai) == LocalModel.appleID)
  #expect(selected(.rewriteEnglish) == LocalModel.chinda4.id)
  store.setMode(.apple, defaults: defaults)
  #expect(ModelRoute.allCases.allSatisfy { selected($0) == LocalModel.appleID })
  store.setMode(.custom, defaults: defaults)
  #expect(selected(.rewriteEnglish) == LocalModel.chinda4.id)
  #expect(!LocalModel.gemmaANE.supports(.translation))
}

@Test @MainActor func customAssignmentsReleaseOnlyUnusedSessionsAndProtectActiveRequests()
  async throws
{
  let restore = preserveDefaults(modelPreferenceKeys)
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let helper = root.appendingPathComponent("fixture")
  let weights = Data("GGUFfixture".utf8)
  let digest = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
  let store = LocalModelStore(
    directory: root, helperURL: helper, chinda4Fingerprint: (Int64(weights.count), digest))
  defer {
    store.cancelAll()
    restore()
    try? FileManager.default.removeItem(at: root)
  }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  try writeChindaSessionFixture(to: helper)
  try weights.write(to: root.appendingPathComponent("\(LocalModel.chinda4.id).gguf"))
  for route in ModelRoute.allCases { Preferences.setModelID(LocalModel.appleID, for: route) }
  let settings = SettingsModel(models: store)
  settings.setModelMode(.custom)
  let directions: [ModelRoute] = [.thaiToEnglish, .englishToThai]
  for route in directions { settings.setModelID(LocalModel.chinda4.id, for: route) }

  var events: [DiagnosticEvent] = []
  let trace = CommandTrace(.screenshot) { events.append($0) }
  store.prepareScreenshot(trace: trace)
  for route in directions { settings.setModelID(LocalModel.appleID, for: route) }
  try await waitForQuickInput { !events.isEmpty }
  #expect(events.map(\.status) == ["cancelled"])
  #expect(events.first?.traceID == trace.event.traceID && store.chinda4.status == .unloaded)

  for route in directions { settings.setModelID(LocalModel.chinda4.id, for: route) }
  store.prepareScreenshot(trace: CommandTrace(.screenshot) { events.append($0) })
  try await waitForQuickInput { events.count == 2 }
  try #require(events.last?.status == "prepared" && store.chinda4.status == .ready)
  settings.setModelID(LocalModel.appleID, for: .thaiToEnglish)
  #expect(store.chinda4.status == .ready)
  settings.setModelID(LocalModel.appleID, for: .englishToThai)
  #expect(store.chinda4.status == .unloaded)

  let pair = try TranslationPair(text: "Thank you")
  settings.setModelID(LocalModel.chinda4.id, for: .englishToThai)
  let result = try await store.withVerifiedModel(.chinda4) { url in
    settings.setModelID(LocalModel.appleID, for: .englishToThai)
    return try await store.chinda4.translate("Thank you", pair: pair, model: url, helper: helper)
  }
  #expect(result == "ขอบคุณ" && store.chinda4.status == .unloaded)

  settings.setModelID(LocalModel.chinda4.id, for: .rewriteThai)
  try await store.chinda4.prepare(model: store.verifiedURL(for: .chinda4), helper: helper)
  try #require(store.chinda4.status == .ready)
  settings.resetOverrides()
  #expect(
    settings.modelID(for: .rewriteThai) == LocalModel.appleID && store.chinda4.status == .unloaded)

  settings.setTaskModel(LocalModel.chinda4.id, for: .rewrite)
  try await store.chinda4.prepare(model: store.verifiedURL(for: .chinda4), helper: helper)
  try #require(store.chinda4.status == .ready)
  let replacement: String
  if LocalModel.packs.contains(.gemmaANE) {
    try writePack(root.appendingPathComponent("\(LocalModel.gemmaANE.id).pimmodel"))
    replacement = LocalModel.gemmaANE.id
  } else {
    replacement = LocalModel.appleID
  }
  settings.setTaskModel(replacement, for: .rewrite)
  #expect(settings.taskModel(.rewrite) == replacement && store.chinda4.status == .unloaded)
}

@Test @MainActor func gemmaPackIsRewriteOnlyAndRequiresPinVerificationBeforeRunning()
  async throws
{
  let model = LocalModel.gemmaANE
  #expect(!LocalModel.catalog.contains(model))
  #expect(model.isPack)
  #expect(model.translationLanguages.isEmpty)
  #expect(
    Set(ModelRoute.allCases.filter { model.supports(route: $0) }) == [
      .rewriteThai, .rewriteEnglish,
    ])
  guard LocalModel.packs.contains(model) else { return }
  #expect(LocalModel.packs == [.gemmaANE])
  let name = TestSettings.suite("gemma")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = LocalModelStore(directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/false"))
  try writePack(root.appendingPathComponent("\(model.id).pimmodel"))
  for route in ModelRoute.allCases {
    #expect(store.selectedID(for: route, defaults: defaults) == LocalModel.appleID)
  }
  for route in [ModelRoute.englishToThai, .thaiToEnglish, .otherTranslation] {
    #expect(store.choices(for: route).isEmpty)
  }
  for route in [ModelRoute.rewriteThai, .rewriteEnglish] {
    #expect(store.choices(for: route) == [.gemmaANE])
  }
  store.setMode(.custom, defaults: defaults)
  for route in [ModelRoute.rewriteThai, .rewriteEnglish] {
    Preferences.setModelID(model.id, for: route, defaults: defaults)
    #expect(store.selectedID(for: route, defaults: defaults) == model.id)
  }
  // The displayed model must still pass its pin before any helper can run.
  let service = AIService(localModels: store, selectedModel: { _ in model.id })
  let trace = CommandTrace()
  await #expect(throws: CommandStatus.modelUnavailable) {
    try await CommandTrace.$current.withValue(trace) {
      try await service.process(.rewrite, text: "Please send the draft.")
    }
  }
  #expect(trace.event.model == model.id)
  #expect(store.state(of: model) == .failed)
}

@Test @MainActor func cancelledReimportRemembersFailureFoundDuringThisRepair() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let original = root.appending(path: "original.pimmodel")
  let support = root.appending(path: "support")
  let installed = support.appending(path: "Fixture.pimmodel")
  try writePack(original)
  try writePack(installed)
  let weights = installed.appending(path: "0.mlmodelc/weights/a")
  try Data("edit".utf8).write(to: weights)
  let store = LocalModelStore(directory: support)
  let transfer = store.importPack(
    packFixture, from: original,
    stage: { _, _, _ in
      withUnsafeCurrentTask { $0?.cancel() }
      throw CancellationError()
    })
  await transfer.value
  try #require(transfer.isCancelled)
  store.refreshInventory()
  #expect(store.state(of: packFixture) == .failed)
  #expect(try Data(contentsOf: weights) == Data("edit".utf8))
  await store.importPack(packFixture, from: original).value
  #expect(store.state(of: packFixture) == .installed)
  #expect(try Data(contentsOf: weights) == Data("test".utf8))
}

@Test @MainActor func cancelledPackImportOnlyTrashesItsOwnUnchangedCopy() async throws {
  enum Handoff: CaseIterable { case replaced, extraFile, unchanged, trashDenied }
  let manager = FileManager.default
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? manager.removeItem(at: root) }
  let original = root.appending(path: "original.pimmodel")
  try writePack(original)
  let source = try ModelPack(at: original)
  for handoff in Handoff.allCases {
    let support = root.appending(path: UUID().uuidString)
    let store = LocalModelStore(directory: support)
    let trash = root.appending(path: UUID().uuidString)
    let transfer = store.importPack(
      packFixture, from: original,
      stage: { source, staging, model in
        let copy = try await ModelPack.stage(source, to: staging, model: model)
        switch handoff {
        case .replaced:
          try manager.moveItem(at: staging, to: root.appending(path: "saved"))
          try writePack(staging)
        case .extraFile:
          try Data("notes".utf8).write(to: staging.appending(path: "notes.txt"))
        case .unchanged, .trashDenied: break
        }
        withUnsafeCurrentTask { $0?.cancel() }
        return copy
      },
      trash: { file in
        if handoff == .trashDenied { throw CocoaError(.fileWriteNoPermission) }
        try manager.moveItem(at: file, to: trash)
      })
    await transfer.value
    try #require(transfer.isCancelled)
    #expect(try ModelPack(at: original) == source)
    #expect(store.state(of: packFixture) == .available)
    #expect(manager.fileExists(atPath: trash.path) == (handoff == .unchanged))
    let files = try manager.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)
    #expect(files.count == (handoff == .unchanged ? 0 : 1))
    #expect(store.cleanupFailed == (handoff == .trashDenied))
    #expect(store.retainedStageBytes == (handoff == .trashDenied ? packFixture.bytes : 0))
    if handoff == .trashDenied {
      await store.removeUnused([]) { _ in false }
      #expect(store.cleanupFailed)
      try manager.moveItem(at: #require(files.first), to: trash)
      store.refreshInventory()
      #expect(!store.cleanupFailed && store.retainedStageBytes == 0)
    }
  }
}

@Test @MainActor func refusedPackPublicationTrashesOrReportsItsProvenCopy() async throws {
  enum Handoff: CaseIterable { case added, changed, removedAndCancelled, trashDenied }
  let manager = FileManager.default
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? manager.removeItem(at: root) }
  for handoff in Handoff.allCases {
    let original = root.appending(path: "\(handoff).pimmodel")
    try writePack(original)
    let path = handoff == .changed ? ".DS_Store" : "0.mlmodelc/weights/.DS_Store"
    let metadata = original.appending(path: path)
    if handoff != .added { try Data("local".utf8).write(to: metadata) }
    let support = root.appending(path: UUID().uuidString)
    let store = LocalModelStore(directory: support)
    let trash = root.appending(path: UUID().uuidString)
    try manager.createDirectory(at: trash, withIntermediateDirectories: true)
    let transfer = store.importPack(
      packFixture, from: original,
      stage: { sourceURL, staging, model in
        let source = try await ModelPack.verifiedContents(sourceURL, model: model)
        if handoff == .added { try Data("notes".utf8).write(to: metadata) }
        let pending = try ModelPack.PendingCopy(source, from: sourceURL, to: staging)
        switch handoff {
        case .added:
          #expect(ModelFileStamp(staging.appending(path: path)) == nil)
        case .changed, .trashDenied:
          try Data("notes".utf8).write(to: metadata)
        case .removedAndCancelled:
          try manager.moveItem(at: metadata, to: root.appending(path: "saved"))
        }
        let staged = try await pending.verify(model: model)
        #expect(!staged.sourceUnchanged)
        if handoff == .removedAndCancelled { withUnsafeCurrentTask { $0?.cancel() } }
        return staged
      },
      trash: { file in
        if handoff == .trashDenied { throw CocoaError(.fileWriteNoPermission) }
        try manager.moveItem(at: file, to: trash.appending(path: file.lastPathComponent))
      })
    await transfer.value
    #expect(transfer.isCancelled == (handoff == .removedAndCancelled))
    #expect(
      store.state(of: packFixture)
        == (handoff == .removedAndCancelled ? .available : .failed))
    #expect(store.cleanupFailed == (handoff == .trashDenied))
    #expect(store.retainedStageBytes == (handoff == .trashDenied ? packFixture.bytes : 0))
    #expect(store.installedURL(for: packFixture) == nil)
    #expect(
      try Data(contentsOf: original.appending(path: "0.mlmodelc/weights/a"))
        == Data("test".utf8))
    if handoff == .removedAndCancelled {
      #expect(ModelFileStamp(metadata) == nil)
      #expect(try Data(contentsOf: root.appending(path: "saved")) == Data("local".utf8))
    } else {
      #expect(try Data(contentsOf: metadata) == Data("notes".utf8))
    }
    let files = try manager.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)
    #expect(files.count == (handoff == .trashDenied ? 1 : 0))
    if handoff == .trashDenied {
      await store.removeUnused([]) { _ in false }
      #expect(store.cleanupFailed && store.retainedStageBytes == packFixture.bytes)
      let retained = try #require(files.first)
      try manager.moveItem(at: retained, to: trash.appending(path: retained.lastPathComponent))
      store.refreshInventory()
      #expect(!store.cleanupFailed && store.retainedStageBytes == 0)
    } else {
      let trashed = try manager.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
      #expect(trashed.count == 1)
      let trashedPack = try #require(trashed.first)
      #expect(
        try await ModelPack.verify(trashedPack, model: packFixture).bytes == packFixture.bytes)
    }
  }
}

@Test func packStagingRejectsSubstitutedChildrenBeforeVerification() async throws {
  let manager = FileManager.default
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? manager.removeItem(at: root) }
  let original = root.appending(path: "original.pimmodel")
  try writePack(original)
  let metadata = "0.mlmodelc/weights/.DS_Store"
  try Data("local".utf8).write(to: original.appending(path: metadata))
  let source = try await ModelPack.verifiedContents(original, model: packFixture)
  for path in ["0.mlmodelc/weights/a", metadata] {
    let staging = root.appending(path: UUID().uuidString)
    let pending = try ModelPack.PendingCopy(source, from: original, to: staging)
    let child = staging.appending(path: path)
    try manager.moveItem(at: child, to: root.appending(path: UUID().uuidString))
    try manager.copyItem(at: original.appending(path: path), to: child)
    await #expect(throws: CommandStatus.modelUnavailable) {
      try await pending.verify(model: packFixture)
    }
  }

  let staging = root.appending(path: UUID().uuidString)
  let pending = try ModelPack.PendingCopy(source, from: original, to: staging)
  for pack in [original, staging] {
    try Data("notes".utf8).write(to: pack.appending(path: metadata))
  }
  await #expect(throws: CommandStatus.modelUnavailable) {
    try await pending.verify(model: packFixture)
  }
}

@Test @MainActor func interruptedPackImportAccountsForTheCompletedWeightOnly() async throws {
  let manager = FileManager.default
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? manager.removeItem(at: root) }
  let source = root.appending(path: "original.pimmodel")
  let support = root.appending(path: "support")
  try writePack(source)
  let store = LocalModelStore(directory: support)
  for cancel in [false, true] {
    let transfer = store.importPack(
      packFixture, from: source,
      stage: { original, staging, model in
        let verified = try await ModelPack.verifiedContents(original, model: model)
        let vocabulary = original.appending(path: "vocabulary.gguf")
        try Data("GGUFtest".utf8).write(to: vocabulary, options: .atomic)
        defer { if cancel { withUnsafeCurrentTask { $0?.cancel() } } }
        let pending = try ModelPack.PendingCopy(verified, from: original, to: staging)
        return try await pending.verify(model: model)
      },
      trash: { _ in Issue.record("An incomplete pack cannot be moved") })
    await transfer.value
    #expect(transfer.isCancelled == cancel)
    #expect(store.state(of: packFixture) == .failed)
    #expect(store.installedURL(for: packFixture) == nil)
    store.refreshInventory()
    #expect(store.cleanupFailed)
    #expect(store.retainedStageBytes == (cancel ? 8 : 4))
  }
  let stages = try manager.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)
  try #require(stages.count == 2)
  let weight = "0.mlmodelc/weights/a"
  #expect(try Data(contentsOf: source.appending(path: weight)) == Data("test".utf8))
  for stage in stages {
    #expect(try Data(contentsOf: stage.appending(path: weight)) == Data("test".utf8))
    #expect(ModelFileStamp(stage.appending(path: "vocabulary.gguf")) == nil)
  }
  try Data("test".utf8).write(to: stages[0].appending(path: weight), options: .atomic)
  store.refreshInventory()
  #expect(store.cleanupFailed && store.retainedStageBytes == 4)
  try manager.moveItem(at: stages[1], to: root.appending(path: "recovered"))
  store.refreshInventory()
  #expect(!store.cleanupFailed && store.retainedStageBytes == 0)
}

@Test(arguments: [Command.translation, .rewrite], [ModelMode.recommended, .custom])
@MainActor func pendingRemovalUsesAppleOnlyForAutomaticRequests(
  command: Command, mode: ModelMode
) async throws {
  let name = TestSettings.suite("PimTests.removal")
  let defaults = try #require(UserDefaults(suiteName: name))
  let root = try makeTemporaryDirectory()
  defer {
    defaults.removePersistentDomain(forName: name)
    try? FileManager.default.removeItem(at: root)
  }
  try writeSparseDownload(.chinda4, in: root)
  let store = LocalModelStore(directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
  store.setMode(.recommended, defaults: defaults)
  if mode == .custom { store.setMode(.custom, defaults: defaults) }
  let route: ModelRoute = command == .translation ? .englishToThai : .rewriteEnglish
  try #require(store.selectedID(for: route, defaults: defaults) == LocalModel.chinda4.id)
  let service = AIService(
    localModels: store, automaticTranslation: { mode != .custom }, lowLatency: { _ in nil },
    selectedModel: { store.selectedID(for: $0, defaults: defaults) }, fmAvailable: { true },
    fmTranslate: { _, _ in "กรุณาส่งรายงานให้ทีมก่อนเที่ยงพรุ่งนี้" },
    fmRewrite: { _, _, _ in "Please send the report to the team before noon tomorrow." })
  let input = "Please send the report to our team before noon tomorrow."
  let removal = Task { try await store.remove(.chinda4) }
  defer { removal.cancel() }
  try await waitForQuickInput { store.isRemoving(LocalModel.chinda4.id) }
  if mode == .recommended {
    let result = try await service.response(command, text: input)
    #expect(result.modelName == "Apple Foundation Models")
    if command == .translation {
      var options = AIOptions(target: .thai)
      options.translationModelID = LocalModel.chinda4.id
      await #expect(throws: CommandStatus.modelUnavailable) {
        try await service.response(command, text: input, options: options)
      }
    }
  } else {
    await #expect(throws: CommandStatus.modelUnavailable) {
      try await service.response(command, text: input)
    }
  }
  removal.cancel()
  _ = await removal.result
  #expect(store.selectedID(for: route, defaults: defaults) == LocalModel.chinda4.id)
}

@Test(arguments: [ModelMode.recommended, .apple])
@MainActor func switchingToCustomDuringRemovalOnlyKeepsPreviouslySavedChoices(mode: ModelMode)
  async throws
{
  let restore = preserveDefaults(modelPreferenceKeys)
  defer { restore() }
  for key in modelPreferenceKeys { UserDefaults.standard.removeObject(forKey: key) }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSparseDownload(.chinda4, in: root)
  let store = LocalModelStore(directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
  let settings = SettingsModel(models: store)
  let id = LocalModel.chinda4.id
  if LocalModel.packs.contains(.gemmaANE) {
    Preferences.setTaskModel(LocalModel.gemmaANE.id, for: .rewrite)
  }
  Preferences.setModelID(id, for: .rewriteThai)
  settings.setModelMode(mode)
  let initial = mode == .recommended ? id : LocalModel.appleID
  try #require(settings.modelID(for: .englishToThai) == initial)

  let removal = Task { await settings.remove(.chinda4) }
  defer { removal.cancel() }
  try await waitForQuickInput { store.isRemoving(id) }
  settings.setModelMode(.custom)
  #expect(settings.modelMode == .custom)
  if LocalModel.packs.contains(.gemmaANE) {
    #expect(settings.taskModel(.rewrite) == LocalModel.appleID)
    #expect(settings.followsTask(.rewriteEnglish))
    #expect(!settings.followsTask(.rewriteThai))
  }
  for route in ModelRoute.allCases {
    let expected = route == .rewriteThai ? id : LocalModel.appleID
    #expect(settings.modelID(for: route) == expected)
    if route != .otherTranslation {
      #expect(Preferences.savedModelID(route, defaults: .standard) == expected)
    }
  }
  removal.cancel()
  await removal.value
  try #require(!store.isRemoving(id) && store.state(of: .chinda4) == .installed)
  #expect(settings.modelID(for: .englishToThai) == LocalModel.appleID)
  #expect(settings.modelID(for: .rewriteThai) == id)
  settings.setModelID(id, for: .englishToThai)
  #expect(settings.modelID(for: .englishToThai) == id)
}

@Test @MainActor func removingModelCannotAcquireNewAssignmentsDuringVerification() async throws {
  let restore = preserveDefaults(modelPreferenceKeys)
  defer { restore() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSparseDownload(.chinda4, in: root)
  if LocalModel.packs.contains(.gemmaANE) {
    try writePack(root.appendingPathComponent("\(LocalModel.gemmaANE.id).pimmodel"))
  }
  let store = LocalModelStore(directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
  let settings = SettingsModel(models: store)
  settings.setModelMode(.custom)
  for task in ModelTask.allCases { settings.setTaskModel(LocalModel.appleID, for: task) }
  settings.resetOverrides()
  try #require(store.state(of: .chinda4) == .installed && !settings.selectedForWork(.chinda4))

  let removal = Task { await settings.remove(.chinda4) }
  defer { removal.cancel() }
  try await waitForQuickInput { store.isBusy(.chinda4) }
  let rebuilt = SettingsModel(models: store)
  rebuilt.restoreNavigation(from: settings)
  let pending = LocalModel.chinda4.id
  rebuilt.setTaskModel(pending, for: .rewrite)
  #expect(rebuilt.taskModel(.rewrite) == LocalModel.appleID)
  rebuilt.setModelID(pending, for: .rewriteEnglish)
  #expect(rebuilt.modelID(for: .rewriteEnglish) == LocalModel.appleID)
  rebuilt.setTaskModel(pending, for: .translation)
  #expect(rebuilt.taskModel(.translation) == LocalModel.appleID)
  rebuilt.setModelID(pending, for: .englishToThai)
  #expect(rebuilt.modelID(for: .englishToThai) == LocalModel.appleID)
  if LocalModel.packs.contains(.gemmaANE) {
    rebuilt.setModelID(LocalModel.gemmaANE.id, for: .rewriteEnglish)
    #expect(rebuilt.modelID(for: .rewriteEnglish) == LocalModel.gemmaANE.id)
    rebuilt.setModelID(LocalModel.appleID, for: .rewriteEnglish)
  }

  removal.cancel()
  await removal.value
  try #require(!store.isBusy(.chinda4) && store.state(of: .chinda4) == .installed)
  rebuilt.setTaskModel(pending, for: .rewrite)
  try #require(
    rebuilt.taskModel(.rewrite) == pending && rebuilt.modelID(for: .rewriteThai) == pending)

  rebuilt.setModelID(LocalModel.appleID, for: .rewriteEnglish)
  let selectedRemoval = Task { await rebuilt.remove(.chinda4) }
  defer { selectedRemoval.cancel() }
  try await waitForQuickInput { store.isBusy(.chinda4) }
  rebuilt.setModelID(nil, for: .rewriteEnglish)
  #expect(rebuilt.modelID(for: .rewriteEnglish) == LocalModel.appleID)
  rebuilt.resetOverrides()
  #expect(rebuilt.modelID(for: .rewriteEnglish) == LocalModel.appleID)
  #expect(rebuilt.modelID(for: .rewriteThai) == pending)
  selectedRemoval.cancel()
  await selectedRemoval.value
  rebuilt.resetOverrides()
  #expect(rebuilt.modelID(for: .rewriteEnglish) == pending)
}

@Test @MainActor func returningToCustomPreservesRetiredTaskAndLanguageFallbacks() throws {
  let name = TestSettings.suite("PimTests.returnToCustom")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let root = URL.temporaryDirectory.appending(path: name)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSparseDownload(.chinda4, in: root)
  let store = LocalModelStore(directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
  defaults.set("Qwen3.5-4B", forKey: ModelTask.translation.key)
  Preferences.setModelID("ChindaMT-2B", for: .rewriteEnglish, defaults: defaults)
  #expect(Preferences.modelMode(defaults: defaults) == .custom)
  store.setMode(.recommended, defaults: defaults)
  #expect(store.selectedID(for: .thaiToEnglish, defaults: defaults) == LocalModel.chinda4.id)
  store.setMode(.custom, defaults: defaults)

  for prefs in [defaults, try #require(UserDefaults(suiteName: name))] {
    #expect(Preferences.taskModel(.translation, defaults: prefs) == LocalModel.appleID)
    for route in ModelTask.translation.routes {
      #expect(Preferences.followsTask(route, defaults: prefs))
      #expect(store.selectedID(for: route, defaults: prefs) == LocalModel.appleID)
    }
    #expect(store.selectedID(for: .rewriteThai, defaults: prefs) == LocalModel.chinda4.id)
    #expect(store.selectedID(for: .rewriteEnglish, defaults: prefs) == LocalModel.appleID)
  }
  Preferences.setTaskModel(LocalModel.chinda4.id, for: .translation, defaults: defaults)
  for route in ModelTask.translation.routes {
    #expect(Preferences.followsTask(route, defaults: defaults))
    #expect(store.selectedID(for: route, defaults: defaults) == LocalModel.chinda4.id)
  }
}
