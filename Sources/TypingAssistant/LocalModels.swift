import Foundation
import Observation
import TypingAssistantCore
import os

struct LocalModel: Equatable, Sendable {
  enum Profile: String, Sendable {
    case chinda4, gemmaANE
  }

  static let appleID = "apple"
  let id: String
  let title: String
  let url: URL
  let bytes: Int64
  let sha256: String
  var profile: Profile? = nil

  static let chinda4Revision = "a5d5e855f158e6dc9a57a288c0471bed8d133390"
  static let chinda4Source = URL(
    string: "https://huggingface.co/mradermacher/ChindaMT-4B-GGUF/tree/\(chinda4Revision)")!
  static let chinda4 = LocalModel(
    id: "ChindaMT-4B", title: "ChindaMT 4B",
    url: gguf(
      "mradermacher/ChindaMT-4B-GGUF",
      revision: chinda4Revision,
      file: "ChindaMT-4B.Q4_K_M.gguf"),
    bytes: 3_066_386_016,
    sha256: "31a3938dcdb58083b96decbb11d93162559553c8dc3230839437b285207cf36a",
    profile: .chinda4)

  static let catalog = [chinda4]

  // Local conversions are imported as a single verified directory. The source
  // model card is for attribution only, never a download URL for the pack.
  static let gemmaANE = LocalModel(
    id: "Gemma-4-E2B-IT-ANE", title: "Gemma 4 E2B · ANE",
    url: URL(string: "https://huggingface.co/google/gemma-4-E2B-it")!,
    bytes: 3_464_093_532,
    sha256: "278313df9254d66afb7e0ecc9fc85870828f4ff789c9572e913bd1cab41f8287",
    profile: .gemmaANE)

  static var packs: [LocalModel] {
    #if arch(arm64)
      if #available(macOS 15, *) { return [.gemmaANE] }
    #endif
    return []
  }

  static var allModels: [LocalModel] { packs + catalog }
  var isPack: Bool { profile == .gemmaANE }

  // Retain the old fingerprints only to identify files from earlier installs.
  static let retired = [
    qwen(
      "0.6B", revision: "23749fefcc72300e3a2ad315e1317431b06b590a", bytes: 639_446_688,
      sha256: "9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031"),
    qwen(
      "1.7B", revision: "90862c4b9d2787eaed51d12237eafdfe7c5f6077", bytes: 1_834_426_016,
      sha256: "061b54daade076b5d3362dac252678d17da8c68f07560be70818cace6590cb1a"),
  ]

  private static func qwen(_ size: String, revision: String, bytes: Int64, sha256: String) -> Self {
    let name = "Qwen3-\(size)"
    return Self(
      id: name, title: "Qwen3 \(size)",
      url: gguf("Qwen/\(name)-GGUF", revision: revision, file: "\(name)-Q8_0.gguf"),
      bytes: bytes, sha256: sha256)
  }

  private static func gguf(_ repository: String, revision: String, file: String) -> URL {
    URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file)")!
  }

  func supports(_ action: ShortcutAction) -> Bool {
    switch profile {
    case .chinda4: action == .translation || action == .rewrite
    case .gemmaANE: action == .rewrite
    case nil: false
    }
  }

  func supports(route: ModelRoute) -> Bool {
    route != .otherTranslation && supports(route.action)
  }

  var license: String { "Apache 2.0" }
  var licenseURL: URL {
    profile == .chinda4 ? URL(string: "https://huggingface.co/iapp/ChindaMT-4B")! : url
  }
}

@MainActor @Observable final class LocalModelStore {
  enum State: Equatable {
    case available
    case downloading(Double)
    case verifying, installed, failed, spaceNeeded
  }

  typealias Fetch = @Sendable (LocalModel, @escaping @Sendable (Double) -> Void) async throws -> URL

  private let directory: URL
  let helperURL: URL
  let chinda4 = TranslationModelSession()
  private var preload: Task<Void, Never>?
  private let chinda4Fingerprint: (bytes: Int64, sha256: String)
  private let fetch: Fetch
  private var states: [String: State] = [:]
  private var transfers: [String: Task<Void, Never>] = [:]
  private var verified: [String: ModelFileStamp] = [:]
  private var rejectedDownloads: [String: ModelFileStamp] = [:]
  @ObservationIgnored private var verifiedPacks: [String: ModelPack] = [:]
  private var active: [String: Int] = [:]
  private var verifying: [String: Int] = [:]
  private var removing: Set<String> = []
  @ObservationIgnored private(set) var selectionRevision = 0
  @ObservationIgnored private var chinda4Selected = false
  private var downloadCleanupFailed = false
  private var retainedStages: [URL: ModelPack] = [:]
  private var interruptedCopies: [URL: ModelPack.InterruptedCopy] = [:]
  var cleanupFailed: Bool {
    downloadCleanupFailed || !retainedStages.isEmpty || !interruptedCopies.isEmpty
  }
  var retainedStageBytes: Int64 {
    retainedStages.values.reduce(0) { $0 + $1.bytes }
      + interruptedCopies.values.reduce(0) { $0 + $1.bytes }
  }
  private(set) var revision = 0

  init(
    directory: URL = LocalModelStore.defaultDirectory,
    helperURL: URL = LocalModelStore.bundledHelperURL,
    chinda4Fingerprint: (bytes: Int64, sha256: String) = (
      LocalModel.chinda4.bytes, LocalModel.chinda4.sha256
    ),
    fetch: @escaping Fetch = ModelDownload.fetch
  ) {
    self.directory = directory
    self.helperURL = helperURL
    self.chinda4Fingerprint = chinda4Fingerprint
    self.fetch = fetch
  }

  static var defaultDirectory: URL {
    URL.applicationSupportDirectory
      .appendingPathComponent("dev.earthknow.TypingAssistant", isDirectory: true)
      .appendingPathComponent("Models", isDirectory: true)
  }

  private static var bundledHelperURL: URL {
    Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TypingAssistantModel")
  }

  var runtimeAvailable: Bool { FileManager.default.isExecutableFile(atPath: helperURL.path) }

  func selectedID(for route: ModelRoute, defaults: UserDefaults = .standard) -> String {
    switch Preferences.modelMode(defaults: defaults) {
    case .apple: return LocalModel.appleID
    case .custom: return Preferences.modelID(route, defaults: defaults)
    case .recommended:
      guard runtimeAvailable, LocalModel.chinda4.supports(route: route),
        state(of: .chinda4) == .installed
      else { return LocalModel.appleID }
      return LocalModel.chinda4.id
    }
  }

  func choices(for route: ModelRoute, selectedID: String? = nil) -> [LocalModel] {
    LocalModel.allModels.filter {
      $0.supports(route: route) && ($0.id == selectedID || state(of: $0) == .installed)
    }
  }

  func setMode(_ mode: ModelMode, defaults: UserDefaults = .standard) {
    if mode == .custom && Preferences.modelMode(defaults: defaults) != .custom {
      func missing(_ id: String, for route: ModelRoute) -> Bool {
        // Keep Apple and retired choices in place so inherited routes still follow the task.
        guard
          let model = LocalModel.allModels.first(where: {
            $0.id == id && $0.supports(route: route)
          })
        else { return false }
        // A repair temporarily replaces the installed state with transfer progress.
        return state(of: model) != .installed && transfers[id] == nil && !hasStoredEntry(model)
      }
      func initialChoice(for route: ModelRoute) -> String {
        let current = selectedID(for: route, defaults: defaults)
        return isRemoving(current) ? LocalModel.appleID : current
      }
      // Replace a missing task choice once, without creating language overrides.
      for task in ModelTask.allCases {
        if let saved = defaults.string(forKey: task.key), missing(saved, for: task.primary) {
          Preferences.setTaskModel(initialChoice(for: task.primary), for: task, defaults: defaults)
        }
      }
      for route in ModelRoute.allCases {
        if let saved = Preferences.savedModelID(route, defaults: defaults),
          !missing(saved, for: route)
        {
          continue
        }
        Preferences.setModelID(initialChoice(for: route), for: route, defaults: defaults)
      }
    }
    defaults.set(mode.rawValue, forKey: "modelMode")
    releaseUnusedSessions(defaults: defaults)
  }

  func releaseUnusedSessions(defaults: UserDefaults = .standard) {
    selectionRevision += 1
    chinda4Selected = ModelRoute.allCases.contains {
      selectedID(for: $0, defaults: defaults) == LocalModel.chinda4.id
    }
    if active[LocalModel.chinda4.id] == nil, !chinda4Selected {
      cancelPreload()
      chinda4.releaseWhenIdle()
    }
  }

  func state(of model: LocalModel) -> State {
    _ = revision
    let state = states[model.id]
    // A restored download needs verification, but a retry must not hide a known bad file.
    if !model.isPack, state == .failed || state == .spaceNeeded,
      let url = installedURL(for: model), let stamp = ModelFileStamp(url),
      stamp != rejectedDownloads[model.id]
    {
      return .installed
    }
    return state ?? (installedURL(for: model) == nil ? .available : .installed)
  }

  private func file(for model: LocalModel) -> URL {
    directory.appendingPathComponent(model.id + (model.isPack ? ".pimmodel" : ".gguf"))
  }

  private func fingerprint(for model: LocalModel) -> (bytes: Int64, sha256: String) {
    model == .chinda4 ? chinda4Fingerprint : (model.bytes, model.sha256)
  }

  private var hasModelDirectory: Bool {
    ModelFileStamp.safeDirectory(directory)
  }

  func fileStamp(for model: LocalModel) -> ModelFileStamp? {
    _ = revision
    return hasModelDirectory ? ModelFileStamp(file(for: model)) : nil
  }

  func installedURL(for model: LocalModel) -> URL? {
    guard hasModelDirectory else { return nil }
    let url = file(for: model)
    guard let stamp = ModelFileStamp(url) else { return nil }
    if model.isPack { return stamp.isDirectory ? url : nil }
    return stamp.isFile && stamp.bytes == fingerprint(for: model).bytes ? url : nil
  }

  func verifiedURL(for model: LocalModel) async throws -> URL {
    guard !removing.contains(model.id), transfers[model.id] == nil else {
      throw CommandStatus.modelUnavailable
    }
    guard let url = installedURL(for: model) else {
      if model.profile == .chinda4 { chinda4.releaseWhenIdle() }
      throw CommandStatus.modelUnavailable
    }
    verifying[model.id, default: 0] += 1
    defer {
      let remaining = (verifying[model.id] ?? 1) - 1
      verifying[model.id] = remaining > 0 ? remaining : nil
    }
    if model.isPack {
      do {
        let previous = verifiedPacks[model.id]
        let current = try await ModelPack.verify(url, model: model, previous: previous)
        try Task.checkCancellation()
        guard hasModelDirectory, try ModelPack(at: url, bytes: model.bytes) == current else {
          throw CommandStatus.modelUnavailable
        }
        verifiedPacks[model.id] = current
        if states[model.id] == .failed { states[model.id] = nil }
        return url
      } catch {
        try Task.checkCancellation()
        states[model.id] = .failed
        throw CommandStatus.modelUnavailable
      }
    }
    guard let stamp = ModelFileStamp(url) else { throw CommandStatus.modelUnavailable }
    if verified[model.id] != stamp {
      if model.profile == .chinda4 { chinda4.releaseWhenIdle() }
      do {
        try await Self.verify(url, stamp: stamp, fingerprint: fingerprint(for: model))
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        rejectedDownloads[model.id] = stamp
        states[model.id] = .failed
        throw CommandStatus.modelUnavailable
      }
    }
    try Task.checkCancellation()
    guard hasModelDirectory, ModelFileStamp(url) == stamp
    else { throw CommandStatus.modelUnavailable }
    verified[model.id] = stamp
    rejectedDownloads[model.id] = nil
    if states[model.id] == .failed || states[model.id] == .spaceNeeded { states[model.id] = nil }
    return url
  }

  /// Only warm an unambiguous selection. A short Apple translation need not wait
  /// for this work, and neither the screen nor any text is passed to the helper.
  func prepareScreenshot(trace: CommandTrace, defaults: UserDefaults = .standard) {
    let model = LocalModel.chinda4
    guard runtimeAvailable, active.isEmpty, !isBusy(model),
      selectedID(for: .englishToThai, defaults: defaults) == model.id,
      selectedID(for: .thaiToEnglish, defaults: defaults) == model.id,
      state(of: model) == .installed
    else { return }
    let preparation = trace.next(.preload)
    preparation.event.model = model.id
    preload = Task {
      defer { preload = nil }
      do {
        try Task.checkCancellation()
        let url = try await verifiedURL(for: model)
        try await chinda4.prepare(model: url, helper: helperURL)
        try Task.checkCancellation()
        preparation.end(.prepared)
      } catch {
        if Task.isCancelled {
          preparation.end(.cancelled)
        } else {
          preparation.finish(error as? CommandStatus ?? .modelFailed)
        }
      }
    }
  }

  func cancelPreload() {
    preload?.cancel()
  }

  func withVerifiedModel(
    _ model: LocalModel, selectedAt revision: Int? = nil,
    perform: @MainActor (URL) async throws -> String
  ) async throws -> String {
    let initialRevision = revision ?? selectionRevision
    let session = model.profile == .chinda4 ? chinda4 : nil
    let sessionBusy = active[LocalModel.chinda4.id] != nil
    guard !removing.contains(model.id), transfers[model.id] == nil, !sessionBusy,
      session == nil || active.isEmpty
    else {
      throw CommandStatus.modelUnavailable
    }
    active[model.id, default: 0] += 1
    defer {
      active[model.id, default: 1] -= 1
      if active[model.id] == 0 { active[model.id] = nil }
      // Short translations can wait on Apple before claiming the local session.
      if let session, initialRevision != selectionRevision, !chinda4Selected {
        session.releaseWhenIdle()
      }
    }
    if let preload {
      if model.profile != .chinda4 { preload.cancel() }
      await withTaskCancellationHandler {
        await preload.value
      } onCancel: {
        preload.cancel()
      }
      try Task.checkCancellation()
    }
    if session !== chinda4 { chinda4.releaseWhenIdle() }
    let url = try await verifiedURL(for: model)
    if let session { return try await session.withRequest { try await perform(url) } }
    return try await perform(url)
  }

  func refreshInventory() {
    retainedStages = retainedStages.filter { url, copy in
      hasModelDirectory && (try? ModelPack(at: url)) == copy
    }
    interruptedCopies = interruptedCopies.filter { url, copy in copy.matches(at: url) }
    revision += 1
  }

  func isRemoving(_ id: String) -> Bool { removing.contains(id) }

  func isBusy(_ model: LocalModel) -> Bool {
    transfers[model.id] != nil || active[model.id] != nil || verifying[model.id] != nil
      || removing.contains(model.id)
      || (model.profile == .chinda4 && preload != nil)
  }

  func isSavedForCustom(_ id: String, defaults: UserDefaults = .standard) -> Bool {
    ModelRoute.allCases.contains { Preferences.modelID($0, defaults: defaults) == id }
      || ModelTask.allCases.contains { Preferences.taskModel($0, defaults: defaults) == id }
  }

  /// The same eligibility is shown before downloading, in the library and during cleanup.
  func cleanupCandidate(_ model: LocalModel, isReferenced: (String) -> Bool) -> Bool {
    !model.isPack && model.profile != .chinda4 && !isReferenced(model.id) && !isBusy(model)
  }

  func cleanupCandidate(_ model: LocalModel) -> Bool {
    cleanupCandidate(model) { isSavedForCustom($0) }
  }

  func pendingCleanup(_ model: LocalModel) -> Bool {
    pendingCleanup(model) { isSavedForCustom($0) }
  }

  private func pendingCleanup(_ model: LocalModel, isReferenced: (String) -> Bool) -> Bool {
    cleanupCandidate(model, isReferenced: isReferenced) && state(of: model) == .installed
  }

  func installedBytes(_ model: LocalModel) -> Int64 {
    _ = revision
    let url = file(for: model)
    guard hasModelDirectory, let stamp = ModelFileStamp(url) else { return 0 }
    if model.isPack, stamp.isDirectory { return (try? ModelPack(at: url).bytes) ?? 0 }
    return stamp.isFile ? stamp.bytes : 0
  }

  func hasStoredEntry(_ model: LocalModel) -> Bool {
    _ = revision
    return hasModelDirectory && ModelFileStamp(file(for: model)) != nil
  }

  /// Only auto-clean reproducible downloads. Imported packs have no download URL.
  func removeUnusedDownloads() async { await removeUnused { isSavedForCustom($0) } }

  /// Recheck references and active use after hashing. Never sweep by extension.
  func removeUnused(
    _ candidates: [LocalModel] = LocalModel.retired + LocalModel.catalog,
    trash: (URL) throws -> Void = {
      try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    },
    isSelected: @MainActor (String) -> Bool
  ) async {
    downloadCleanupFailed = false
    guard hasModelDirectory else { return }
    for model in candidates {
      guard !Task.isCancelled, pendingCleanup(model, isReferenced: isSelected),
        let file = try? await verifiedURL(for: model),
        !Task.isCancelled, cleanupCandidate(model, isReferenced: isSelected),
        hasModelDirectory, let stamp = verified[model.id], ModelFileStamp(file) == stamp
      else { continue }
      do {
        try trash(file)
        forget(model)
      } catch {
        downloadCleanupFailed = true
      }
    }
  }

  @discardableResult func install(
    _ model: LocalModel,
    availableCapacity: @escaping (URL) throws -> Int64? = {
      try $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        .volumeAvailableCapacityForImportantUsage
    }
  ) -> Task<Void, Never> {
    if model.isPack || LocalModel.retired.contains(where: { $0.id == model.id }) { return Task {} }
    if let running = transfers[model.id] { return running }
    if state(of: model) == .installed || isBusy(model) { return Task {} }
    let previous = states[model.id]
    states[model.id] = .downloading(0)
    let task = Task { @MainActor [self] in
      defer { transfers[model.id] = nil }
      do {
        let manager = FileManager.default
        try ModelFileStamp.createDirectory(directory)
        let destination = file(for: model)
        let existing = ModelFileStamp(destination)
        guard existing == nil || existing?.isFile == true else {
          throw CommandStatus.modelUnavailable
        }
        if let free = try availableCapacity(directory), free < model.bytes {
          states[model.id] = .spaceNeeded
          return
        }
        let downloaded = try await fetch(model) { [weak self] fraction in
          Task { @MainActor in
            guard let self, case .downloading = self.states[model.id] else { return }
            self.states[model.id] = .downloading(fraction)
          }
        }
        defer { try? manager.removeItem(at: downloaded) }
        try Task.checkCancellation()
        states[model.id] = .verifying
        verified[model.id] = try await ModelFileStamp.installDownload(
          downloaded, to: destination, preserving: existing
        ) { staged, stamp in
          try await Self.verify(staged, stamp: stamp, fingerprint: fingerprint(for: model))
        }
        rejectedDownloads[model.id] = nil
        states[model.id] = nil
        revision += 1
      } catch {
        states[model.id] = Task.isCancelled ? previous : .failed
      }
    }
    transfers[model.id] = task
    return task
  }

  /// An import keeps the original intact and preserves an unverified previous copy.
  @discardableResult func importPack(
    _ model: LocalModel, from source: URL,
    stage: @escaping @MainActor (URL, URL, LocalModel) async throws -> ModelPack.Staged =
      ModelPack.stage,
    trash: @escaping (URL) throws -> Void = {
      try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
  ) -> Task<Void, Never> {
    guard model.isPack else { return Task {} }
    if let running = transfers[model.id] { return running }
    guard !isBusy(model) else { return Task {} }
    let destination = file(for: model)
    let existing = ModelFileStamp(destination)
    let previous = states[model.id]
    states[model.id] = .verifying
    let task = Task { @MainActor [self] in
      defer { transfers[model.id] = nil }
      let staging = ModelFileStamp.stagingURL(for: destination)
      var stagedCopy: ModelPack?
      var cancelledState = previous
      do {
        try ModelFileStamp.createDirectory(directory)
        guard existing == nil || existing?.isDirectory == true,
          ModelFileStamp(destination) == existing
        else { throw CommandStatus.modelUnavailable }
        let oldPack = try existing.map { _ in try ModelPack(at: destination) }
        if let oldPack {
          do {
            guard try await ModelPack.verify(destination, model: model) == oldPack else {
              throw CommandStatus.modelUnavailable
            }
            states[model.id] = nil
            return
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            cancelledState = .failed
          }
        }
        try Task.checkCancellation()
        let staged = try await stage(source, staging, model)
        stagedCopy = staged.copy
        try Task.checkCancellation()
        guard staged.sourceUnchanged else { throw CommandStatus.modelUnavailable }
        guard hasModelDirectory, let stamp = ModelFileStamp(staging),
          staged.copy == (try ModelPack(at: staging)),
          oldPack == (try existing.map { _ in try ModelPack(at: destination) })
        else { throw CommandStatus.modelUnavailable }
        try stamp.publish(staging, to: destination, preserving: existing)
        forget(model)
      } catch {
        if let interrupted = error as? ModelPack.InterruptedCopy, interrupted.matches(at: staging) {
          interruptedCopies[staging] = interrupted
        } else if hasModelDirectory, let stagedCopy, (try? ModelPack(at: staging)) == stagedCopy {
          do {
            try trash(staging)
          } catch {
            if hasModelDirectory, (try? ModelPack(at: staging)) == stagedCopy {
              retainedStages[staging] = stagedCopy
            }
          }
        }
        states[model.id] = Task.isCancelled ? cancelledState : .failed
      }
    }
    transfers[model.id] = task
    return task
  }

  func cancel(_ model: LocalModel) { transfers[model.id]?.cancel() }

  func cancelAll() {
    for task in transfers.values { task.cancel() }
    cancelPreload()
    chinda4.cancel()
  }

  @discardableResult func remove(_ model: LocalModel) async throws -> Bool {
    guard !isBusy(model) else { throw CommandStatus.modelUnavailable }
    if model.profile == .chinda4 { chinda4.releaseWhenIdle() }
    let url = file(for: model)
    guard hasModelDirectory, let stamp = ModelFileStamp(url) else { return false }
    removing.insert(model.id)
    defer { removing.remove(model.id) }
    do {
      if model.isPack {
        let pack = try await ModelPack.verify(url, model: model)
        guard hasModelDirectory, try ModelPack(at: url, bytes: model.bytes) == pack else {
          throw CommandStatus.modelUnavailable
        }
      } else {
        try await Self.verify(url, stamp: stamp, fingerprint: fingerprint(for: model))
      }
      try Task.checkCancellation()
      guard hasModelDirectory, ModelFileStamp(url) == stamp else {
        throw CommandStatus.modelUnavailable
      }
    } catch {
      if !Task.isCancelled {
        if !model.isPack { rejectedDownloads[model.id] = stamp }
        states[model.id] = .failed
      }
      throw error
    }
    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    forget(model)
    return true
  }

  private func forget(_ model: LocalModel) {
    states[model.id] = nil
    verified[model.id] = nil
    rejectedDownloads[model.id] = nil
    verifiedPacks[model.id] = nil
    revision += 1
  }

  private nonisolated static func verify(
    _ url: URL, stamp: ModelFileStamp, fingerprint: (bytes: Int64, sha256: String)
  ) async throws {
    guard stamp.bytes == fingerprint.bytes else { throw CommandStatus.modelUnavailable }
    try await stamp.verify(
      url, sha256: fingerprint.sha256, header: Data("GGUF".utf8),
      failure: CommandStatus.modelUnavailable)
  }
}

private final class ModelDownload: NSObject, URLSessionTaskDelegate, Sendable {
  let model: LocalModel
  let progress: @Sendable (Double) -> Void
  private let observation = OSAllocatedUnfairLock<NSKeyValueObservation?>(initialState: nil)

  init(model: LocalModel, progress: @escaping @Sendable (Double) -> Void) {
    self.model = model
    self.progress = progress
  }

  static func fetch(_ model: LocalModel, progress: @escaping @Sendable (Double) -> Void)
    async throws -> URL
  {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 60
    configuration.timeoutIntervalForResource = 3600
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    let delegate = ModelDownload(model: model, progress: progress)
    let (file, response) = try await session.download(from: model.url, delegate: delegate)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      try? FileManager.default.removeItem(at: file)
      throw CommandStatus.modelUnavailable
    }
    return file
  }

  // The async download call never delivers didWriteData, so watch the task itself.
  func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
    let received = task.observe(\.countOfBytesReceived) { [model, progress] task, _ in
      guard task.countOfBytesReceived <= model.bytes else { return task.cancel() }
      progress(Double(task.countOfBytesReceived) / Double(model.bytes))
    }
    observation.withLock { $0 = received }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(request.url?.scheme == "https" ? request : nil)
  }
}
