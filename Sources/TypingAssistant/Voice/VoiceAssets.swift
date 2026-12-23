import Foundation
import Observation

struct VoiceAsset: Sendable {
  let name: String
  let bytes: Int
  let sha256: String

  @discardableResult func verify(_ file: URL) async throws -> ModelFileStamp {
    guard let stamp = ModelFileStamp(file), stamp.bytes == bytes else {
      throw VoiceSpeechError.modelUnavailable
    }
    try await stamp.verify(file, sha256: sha256, failure: VoiceSpeechError.modelUnavailable)
    try Task.checkCancellation()
    guard ModelFileStamp(file) == stamp else { throw VoiceSpeechError.modelUnavailable }
    return stamp
  }
}

enum VoiceAssetStatus: Sendable, Equatable {
  case unsupported, notInstalled, downloading, ready, failed
}

@MainActor @Observable final class VoiceAssets {
  typealias Fetch = @Sendable (URL) async throws -> URL
  static let shared = VoiceAssets()
  private static let revision = "66337ad560b75ac7e440987ba603cf71838e1c95"
  private static let manifest = [
    VoiceAsset(
      name: "tokenizer.json", bytes: 4_548_483,
      sha256: "f36ba4602c85ee730ce15deae1f0c24c62ecd96e5b4e03c46cc064789d178dc9"),
    VoiceAsset(
      name: "generation_config.json", bytes: 7_217,
      sha256: "f141f8cc307f7f2cceab8210237453ccfabfebc45b1cd86d66e38a1f3307b307"),
    VoiceAsset(
      name: "model.safetensors", bytes: 332_299_168,
      sha256: "bacf996ff7ccef3fdac3a17eaf8f6be1d707784653a0375dd7b0aa5a2ea66b89"),
  ]
  private let directory: URL
  private let files: [VoiceAsset]
  private let fetch: Fetch
  private let trash: (URL) throws -> Void
  private(set) var status = VoiceAssetStatus.notInstalled
  private var job: Task<Void, Never>?
  private var users = 0
  private var verifying = 0
  private(set) var isRemoving = false
  private var revision = 0

  var isBusy: Bool { job != nil || users > 0 || verifying > 0 || isRemoving }
  var requiredBytes: Int64 { files.reduce(0) { $0 + Int64($1.bytes) } }
  var fileStamps: [ModelFileStamp] {
    _ = revision
    return storedFiles.map(\.stamp)
  }

  var installedBytes: Int64 {
    _ = revision
    return storedFiles.reduce(0) { $0 + $1.stamp.bytes }
  }

  var hasStoredFiles: Bool {
    _ = revision
    return safeDirectory
      && files.contains { ModelFileStamp(directory.appending(path: $0.name)) != nil }
  }

  private var safeDirectory: Bool {
    ModelFileStamp.safeDirectory(directory)
  }

  private var storedFiles: [(asset: VoiceAsset, stamp: ModelFileStamp)] {
    guard safeDirectory else { return [] }
    return files.compactMap { asset in
      let file = directory.appending(path: asset.name)
      guard let stamp = ModelFileStamp(file), stamp.isFile
      else { return nil }
      return (asset, stamp)
    }
  }

  init(
    directory: URL = LocalModelStore.defaultDirectory.appending(path: "Voice/Lomasub/\(revision)"),
    files: [VoiceAsset] = manifest, fetch: @escaping Fetch = VoiceAssets.download,
    trash: @escaping (URL) throws -> Void = {
      try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
  ) {
    self.directory = directory
    self.files = files
    self.fetch = fetch
    self.trash = trash
    refresh()
  }

  func refresh() {
    revision += 1
    // A size check must never override a previously detected digest mismatch.
    guard job == nil, status != .failed else { return }
    #if arch(arm64)
      let stored = storedFiles
      if stored.contains(where: { $0.stamp.bytes != $0.asset.bytes }) {
        status = .failed
      } else {
        status = stored.count == files.count ? .ready : .notInstalled
      }
    #else
      status = .unsupported
    #endif
  }

  @discardableResult
  func prepare() -> Task<Void, Never> {
    if let job { return job }
    guard status != .unsupported, !isBusy else { return Task {} }
    let previous = status
    status = .downloading
    let work = Task {
      var needsRepair = previous == .failed
      defer {
        job = nil
        if Task.isCancelled { status = needsRepair ? .failed : .notInstalled }
        refresh()
      }
      do {
        try ModelFileStamp.createDirectory(directory)
        var installed: [(url: URL, stamp: ModelFileStamp)] = []
        for file in files {
          try Task.checkCancellation()
          let destination = directory.appending(path: file.name)
          let existing = ModelFileStamp(destination)
          if let existing {
            guard existing.isFile else { throw VoiceSpeechError.modelUnavailable }
            do {
              guard try await file.verify(destination) == existing, safeDirectory else {
                throw VoiceSpeechError.modelUnavailable
              }
              installed.append((destination, existing))
              continue
            } catch is CancellationError {
              throw CancellationError()
            } catch {
              needsRepair = true
            }
          }
          try Task.checkCancellation()
          let source = URL(
            string: "https://huggingface.co/lomasub/lomasub-open/resolve/\(Self.revision)/")!
          let temp = try await fetch(source.appending(path: file.name))
          let manager = FileManager.default
          defer { try? manager.removeItem(at: temp) }
          let stamp = try await ModelFileStamp.installDownload(
            temp, to: destination, preserving: existing
          ) { staged, expected in
            guard try await file.verify(staged) == expected else {
              throw VoiceSpeechError.modelUnavailable
            }
          }
          installed.append((destination, stamp))
          revision += 1
        }
        try Task.checkCancellation()
        guard safeDirectory, installed.allSatisfy({ ModelFileStamp($0.url) == $0.stamp }) else {
          throw VoiceSpeechError.modelUnavailable
        }
        status = .ready
      } catch {
        guard !Task.isCancelled else { return }
        status = .failed
      }
    }
    job = work
    return work
  }

  func cancel() { job?.cancel() }

  func beginUse() -> Bool {
    guard status == .ready, job == nil, !isRemoving else { return false }
    users += 1
    return true
  }

  func endUse() { users -= 1 }

  func remove() async throws {
    guard !isBusy, let root = ModelFileStamp(directory), safeDirectory else {
      throw VoiceSpeechError.modelUnavailable
    }
    isRemoving = true
    defer { isRemoving = false }
    var verified: [(url: URL, stamp: ModelFileStamp)] = []
    do {
      for asset in files {
        let url = directory.appending(path: asset.name)
        guard ModelFileStamp(url) != nil else { continue }
        verified.append((url, try await asset.verify(url)))
      }
      try Task.checkCancellation()
      guard !verified.isEmpty, safeDirectory, ModelFileStamp(directory) == root,
        verified.allSatisfy({ ModelFileStamp($0.url) == $0.stamp })
      else { throw VoiceSpeechError.modelUnavailable }
    } catch {
      if !Task.isCancelled { status = .failed }
      throw error
    }
    let manager = FileManager.default
    // Trash one folder as a unit while preserving every file outside the pinned manifest.
    let staging = directory.appending(path: ".pim-trash-\(UUID())")
    try manager.createDirectory(
      at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var moved = [(original: URL, staged: URL)]()
    do {
      for item in verified {
        guard ModelFileStamp(item.url) == item.stamp else {
          throw VoiceSpeechError.modelUnavailable
        }
        let staged = staging.appending(path: item.url.lastPathComponent)
        try manager.moveItem(at: item.url, to: staged)
        moved.append((item.url, staged))
      }
      try trash(staging)
    } catch {
      for file in moved.reversed() {
        try? manager.moveItem(at: file.staged, to: file.original)
      }
      if (try? manager.contentsOfDirectory(atPath: staging.path).isEmpty) == true {
        try? trash(staging)
      }
      refresh()
      throw error
    }
    status = .notInstalled
    refresh()
  }

  /// Verify the entire pinned model and tokenizer before starting a worker, even after restart.
  func verifiedDirectory() async throws -> URL {
    guard job == nil, !isRemoving, status == .ready, safeDirectory || files.isEmpty else {
      throw VoiceSpeechError.modelUnavailable
    }
    verifying += 1
    defer { verifying -= 1 }
    do {
      var verified: [(URL, ModelFileStamp)] = []
      for file in files {
        let url = directory.appending(path: file.name)
        verified.append((url, try await file.verify(url)))
      }
      guard files.isEmpty || safeDirectory && verified.allSatisfy({ ModelFileStamp($0.0) == $0.1 })
      else { throw VoiceSpeechError.modelUnavailable }
      return directory
    } catch {
      if !Task.isCancelled { status = .failed }
      throw VoiceSpeechError.modelUnavailable
    }
  }

  private nonisolated static func download(_ url: URL) async throws -> URL {
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let (file, response) = try await session.download(from: url)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      try? FileManager.default.removeItem(at: file)
      throw VoiceSpeechError.modelUnavailable
    }
    return file
  }
}
