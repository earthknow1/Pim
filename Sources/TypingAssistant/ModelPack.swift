import CryptoKit
import Darwin
import Foundation
import TypingAssistantCore

/// Only prebuilt, pinned packs are executable. Never run code or read a model list
/// from an imported directory. A fingerprint covers paths as well as file contents.
struct ModelPack: Equatable, Sendable {
  struct Staged: Equatable, Sendable {
    let copy: ModelPack
    let sourceUnchanged: Bool
  }

  struct Verified: Sendable {
    let pack: ModelPack
    fileprivate let digests: [String: SHA256.Digest]
  }

  // A failed copy can leave an unrelated item at the failed path. This receipt
  // covers only completed entries and never authorizes moving the directory.
  struct InterruptedCopy: Error {
    let bytes: Int64
    fileprivate let created: [String: ModelFileStamp]

    func matches(at root: URL) -> Bool {
      guard ModelFileStamp.safeDirectory(root) else { return false }
      for (path, stamp) in created.sorted(by: { $0.key < $1.key }) {
        let current = ModelFileStamp(path.isEmpty ? root : root.appending(path: path))
        guard stamp.isDirectory ? stamp.matchesDirectory(current) : stamp == current else {
          return false
        }
      }
      return true
    }
  }

  private struct Entry: Equatable, Sendable {
    let path: String
    let stamp: ModelFileStamp

    func digest(at root: URL) throws -> SHA256.Digest {
      let url = root.appendingPathComponent(path)
      let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
      guard descriptor >= 0 else { throw CommandStatus.modelUnavailable }
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      defer { try? handle.close() }
      guard stamp.matches(descriptor) else { throw CommandStatus.modelUnavailable }
      var hash = SHA256()
      while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
        try Task.checkCancellation()
        hash.update(data: data)
      }
      guard stamp.matches(descriptor) else { throw CommandStatus.modelUnavailable }
      return hash.finalize()
    }
  }

  private let files: [Entry]
  private let tree: [String: ModelFileStamp]
  let bytes: Int64

  init(at root: URL, bytes expectedBytes: Int64? = nil) throws {
    var entries: [Entry] = []
    var tree: [String: ModelFileStamp] = [:]
    var total: Int64 = 0
    func visit(_ url: URL, path: String, depth: Int) throws {
      guard depth <= 4, tree.count < 128, let stamp = ModelFileStamp(url) else {
        throw CommandStatus.modelUnavailable
      }
      tree[path] = stamp
      if stamp.isDirectory {
        let children = try FileManager.default.contentsOfDirectory(
          at: url, includingPropertiesForKeys: nil)
        for child in children {
          let name = child.lastPathComponent
          try visit(child, path: path.isEmpty ? name : path + "/" + name, depth: depth + 1)
        }
      } else if stamp.isFile {
        if url.lastPathComponent == ".DS_Store" { return }
        guard !path.isEmpty, stamp.bytes >= 0, stamp.bytes <= Int64.max - total,
          expectedBytes == nil || stamp.bytes > 0
        else {
          throw CommandStatus.modelUnavailable
        }
        total += stamp.bytes
        entries.append(Entry(path: path, stamp: stamp))
      } else {
        // This also rejects symlinks at any depth and special files such as pipes.
        throw CommandStatus.modelUnavailable
      }
    }
    try visit(root, path: "", depth: 0)
    if let expectedBytes, total != expectedBytes || entries.isEmpty {
      throw CommandStatus.modelUnavailable
    }
    files = entries.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    self.tree = tree
    bytes = total
  }

  /// Matches scripts/model-pack-digest.py. Hash one file at a time, off the UI actor.
  func digest(
    at root: URL, record: (String, SHA256.Digest) -> Void = { _, _ in }
  ) throws -> String {
    var pack = SHA256()
    for entry in files {
      pack.update(data: Data(entry.path.utf8) + Data([0]))
      let digest = try entry.digest(at: root)
      pack.update(data: Data(digest))
      record(entry.path, digest)
    }
    return pack.finalize().map { String(format: "%02x", $0) }.joined()
  }

  static func stage(_ source: URL, to staging: URL, model: LocalModel) async throws -> Staged {
    let original = try await verifiedContents(source, model: model)
    try Task.checkCancellation()

    return try await Task.detached(priority: .utility) {
      let pending = try PendingCopy(original, from: source, to: staging)
      return try await pending.verify(model: model)
    }.value
  }

  struct PendingCopy: Sendable {
    private let original: ModelPack
    private let source: URL
    private let staging: URL
    private let created: [String: ModelFileStamp]

    init(_ verified: Verified, from source: URL, to staging: URL) throws {
      let original = verified.pack
      let manager = FileManager.default
      var metadata: [String: SHA256.Digest] = [:]
      for (path, stamp) in original.tree
      where stamp.isFile && (path as NSString).lastPathComponent == ".DS_Store" {
        metadata[path] = try Entry(path: path, stamp: stamp).digest(at: source)
      }

      // Resolve unpinned Finder metadata before copying the large model files.
      let directories = original.tree.filter { $0.value.isDirectory }.keys.sorted()
      let paths = directories + metadata.keys.sorted() + original.files.map(\.path)
      var created: [String: ModelFileStamp] = [:]

      func verifyPayload(_ path: String, stamp: ModelFileStamp) throws {
        guard stamp.bytes == original.tree[path]?.bytes, let expected = verified.digests[path],
          try Entry(path: path, stamp: stamp).digest(at: staging) == expected
        else { throw CommandStatus.modelUnavailable }
      }

      func copy(_ path: String) throws {
        guard let stamp = original.tree[path] else { throw CommandStatus.modelUnavailable }
        let target = path.isEmpty ? staging : staging.appending(path: path)
        let parent = target.deletingLastPathComponent()
        let parentPath = (path as NSString).deletingLastPathComponent
        guard ModelFileStamp.safeDirectory(parent) else { throw CommandStatus.modelUnavailable }
        if !path.isEmpty {
          guard created[""]?.matchesDirectory(ModelFileStamp(staging)) == true,
            created[parentPath]?.matchesDirectory(ModelFileStamp(parent)) == true
          else { throw CommandStatus.modelUnavailable }
        }

        let input = source.appending(path: path)
        if stamp.isDirectory {
          try manager.createDirectory(
            at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } else {
          guard ModelFileStamp(input) == stamp else {
            if metadata[path] != nil { return }
            throw CommandStatus.modelUnavailable
          }
          do {
            try manager.copyItem(at: input, to: target)
          } catch {
            guard metadata[path] != nil, ModelFileStamp(input) == nil, ModelFileStamp(target) == nil
            else { throw error }
            return
          }
        }
        guard let copied = ModelFileStamp(target), copied.isDirectory == stamp.isDirectory,
          copied.isFile == stamp.isFile,
          copied.device != stamp.device || copied.inode != stamp.inode
        else { throw CommandStatus.modelUnavailable }
        if let expected = metadata[path] {
          guard try Entry(path: path, stamp: copied).digest(at: staging) == expected else {
            throw CommandStatus.modelUnavailable
          }
        } else if stamp.isFile, ModelFileStamp(input) != stamp {
          // The source can change inside copyItem even when it reports success.
          try verifyPayload(path, stamp: copied)
        }
        created[path] = copied
      }

      do {
        for path in paths { try copy(path) }
      } catch {
        let completed = original.files.filter { created[$0.path] != nil }
        let bytes = completed.reduce(Int64(0)) { $0 + $1.stamp.bytes }
        let receipt = InterruptedCopy(bytes: bytes, created: created)
        guard bytes > 0, receipt.matches(at: staging) else { throw error }
        for entry in completed {
          guard let stamp = created[entry.path] else { throw error }
          try verifyPayload(entry.path, stamp: stamp)
        }
        throw receipt
      }
      self.original = original
      self.source = source
      self.staging = staging
      self.created = created
    }

    func verify(model: LocalModel) async throws -> Staged {
      let copy = try await ModelPack.verify(staging, model: model)
      guard copy.tree.keys == created.keys else { throw CommandStatus.modelUnavailable }
      for (path, stamp) in created {
        let current = copy.tree[path]
        guard stamp.isDirectory ? stamp.matchesDirectory(current) : stamp == current else {
          throw CommandStatus.modelUnavailable
        }
      }
      let sourceUnchanged =
        created.keys == original.tree.keys && (try? ModelPack(at: source)) == original
      return Staged(copy: copy, sourceUnchanged: sourceUnchanged)
    }
  }

  static func verify(_ root: URL, model: LocalModel, previous: Self? = nil) async throws -> Self {
    try await verifiedContents(root, model: model, previous: previous).pack
  }

  static func verifiedContents(_ root: URL, model: LocalModel, previous: Self? = nil) async throws
    -> Verified
  {
    let work = Task.detached(priority: .utility) {
      try Task.checkCancellation()
      guard ModelFileStamp.safeDirectory(root) else { throw CommandStatus.modelUnavailable }
      let current = try Self(at: root, bytes: model.bytes)
      var digests: [String: SHA256.Digest] = [:]
      if current != previous {
        let digest = try current.digest(at: root) { digests[$0] = $1 }
        guard digest == model.sha256,
          try Self(at: root, bytes: model.bytes) == current
        else { throw CommandStatus.modelUnavailable }
      }
      try Task.checkCancellation()
      return Verified(pack: current, digests: digests)
    }
    return try await withTaskCancellationHandler {
      try await work.value
    } onCancel: {
      work.cancel()
    }
  }
}

extension ModelFileStamp {
  fileprivate func matchesDirectory(_ other: Self?) -> Bool {
    other?.isDirectory == true && other?.device == device && other?.inode == inode
  }
}
