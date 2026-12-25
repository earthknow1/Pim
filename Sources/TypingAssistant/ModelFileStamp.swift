import CryptoKit
import Darwin
import Foundation

/// A fresh filesystem identity. The change time also detects edits that preserve mtime.
struct ModelFileStamp: Equatable, Sendable {
  /// The file was read and is not the pinned one. Every other error leaves that open.
  struct WrongContent: Error {}

  let device: dev_t
  let inode: ino_t
  let mode: mode_t
  let bytes: Int64
  let seconds: Int
  let nanoseconds: Int

  var isFile: Bool { mode & S_IFMT == S_IFREG }
  var isDirectory: Bool { mode & S_IFMT == S_IFDIR }

  init?(_ url: URL) {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    self.init(info)
  }

  init?(_ descriptor: Int32) {
    var info = stat()
    guard fstat(descriptor, &info) == 0 else { return nil }
    self.init(info)
  }

  private init(_ info: stat) {
    device = info.st_dev
    inode = info.st_ino
    mode = info.st_mode
    bytes = info.st_size
    seconds = info.st_ctimespec.tv_sec
    nanoseconds = info.st_ctimespec.tv_nsec
  }

  func matches(_ descriptor: Int32) -> Bool { Self(descriptor) == self }

  static func safeDirectory(_ url: URL) -> Bool {
    guard Self(url)?.isDirectory == true, let resolved = realpath(url.path, nil) else {
      return false
    }
    defer { free(resolved) }
    // macOS exposes these system directories through aliases under /private.
    let path = url.standardizedFileURL.path
    let systemAlias = ["/var", "/tmp", "/etc"].contains { path == $0 || path.hasPrefix($0 + "/") }
    return String(cString: resolved) == (systemAlias ? "/private" + path : path)
  }

  /// A directory can gain or lose entries without changing identity.
  struct DirectoryID: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t

    init?(_ directory: URL) {
      guard ModelFileStamp.safeDirectory(directory),
        let stamp = ModelFileStamp(directory), stamp.isDirectory
      else { return nil }
      device = stamp.device
      inode = stamp.inode
    }
  }

  static func createDirectory(_ url: URL) throws {
    var existing = url
    while Self(existing) == nil, existing.path != "/" {
      existing.deleteLastPathComponent()
    }
    guard safeDirectory(existing) else { throw CocoaError(.fileWriteInvalidFileName) }
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard safeDirectory(url) else { throw CocoaError(.fileWriteInvalidFileName) }
  }

  static func stagingURL(for destination: URL) -> URL {
    destination.deletingLastPathComponent().appending(
      path: "Preserved-\(UUID())-\(destination.lastPathComponent)")
  }

  /// Verify the download where it lies, so quitting during the check loses nothing. Then stage it
  /// beside the destination, so a verified replacement can be swapped atomically. Only the file
  /// that the transfer owns is installed or removed, never one that took its place. A file that
  /// could not be read stays, so the next try only checks it again.
  @MainActor static func installDownload(
    _ download: URL, owned: Self? = nil, to destination: URL, preserving existing: Self?,
    verify: (URL, Self) async throws -> Void
  ) async throws -> Self {
    let directory = destination.deletingLastPathComponent()
    guard safeDirectory(directory), Self(destination) == existing else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    try Task.checkCancellation()
    guard let stamp = Self(download), stamp.isFile, owned == nil || stamp == owned else {
      throw CocoaError(.fileReadNoSuchFile)
    }
    do {
      try await verify(download, stamp)
    } catch let error as WrongContent {
      if !Task.isCancelled, Self(download) == stamp { unlink(download.path) }
      throw error
    }
    try Task.checkCancellation()
    // Moving the file changes its stamp, so this is the last look at the one that was verified.
    guard Self(download) == stamp else { throw CocoaError(.fileReadCorruptFile) }
    let staged = stagingURL(for: destination)
    try FileManager.default.moveItem(at: download, to: staged)
    do {
      guard let moved = Self(staged), moved.device == stamp.device, moved.inode == stamp.inode,
        moved.bytes == stamp.bytes
      else { throw CocoaError(.fileReadCorruptFile) }
      try moved.publish(staged, to: destination, preserving: existing)
    } catch {
      try? FileManager.default.moveItem(at: staged, to: download)
      throw error
    }
    guard let installed = Self(destination), installed.device == stamp.device,
      installed.inode == stamp.inode, installed.bytes == stamp.bytes
    else { throw CocoaError(.fileReadCorruptFile) }
    return installed
  }

  /// Publish without clobbering a new occupant. When recovering an existing item,
  /// one rename installs the verified item and keeps the old one at the staging URL.
  func publish(_ staging: URL, to destination: URL, preserving existing: Self?) throws {
    guard Self.safeDirectory(destination.deletingLastPathComponent()),
      Self(staging) == self, Self(destination) == existing
    else { throw CocoaError(.fileWriteInvalidFileName) }
    let flags = existing == nil ? RENAME_EXCL : RENAME_SWAP
    guard renamex_np(staging.path, destination.path, UInt32(flags)) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  /// Throws `WrongContent` or, when the file could not be checked, `failure` or the read error.
  func verify(
    _ url: URL, sha256: String, header: Data? = nil, failure: any Error & Sendable
  ) async throws {
    let work = Task.detached(priority: .utility) {
      guard isFile else { throw failure }
      let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
      guard descriptor >= 0 else { throw failure }
      let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      defer { try? file.close() }
      guard matches(descriptor) else { throw failure }
      if let header {
        var prefix = Data()
        while prefix.count < header.count {
          guard let part = try file.read(upToCount: header.count - prefix.count), !part.isEmpty
          else { throw failure }
          prefix.append(part)
        }
        guard matches(descriptor) else { throw failure }
        guard prefix == header else { throw WrongContent() }
        try file.seek(toOffset: 0)
      }
      var length: Int64 = 0
      var hash = SHA256()
      while let data = try file.read(upToCount: 1_048_576), !data.isEmpty {
        try Task.checkCancellation()
        length += Int64(data.count)
        hash.update(data: data)
      }
      let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
      guard length == bytes, matches(descriptor) else { throw failure }
      guard actual == sha256 else { throw WrongContent() }
    }
    try await withTaskCancellationHandler {
      try await work.value
    } onCancel: {
      work.cancel()
    }
  }
}
