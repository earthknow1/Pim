import Darwin
import Foundation
import os

/// Loads one pinned file. What has arrived waits in a partial file beside the destination, so a
/// lost connection, sleep or a restart of Pim goes on from there. This only collects bytes: the
/// caller still checks size and SHA-256 before the file gets its real name.
struct ModelDownload: Sendable {
  enum Failure: Error {
    case spaceNeeded
    /// The server no longer has the bytes that the partial file began with.
    case changed
    case refused
  }

  struct Patience: Sendable {
    /// A connection that delivers nothing for this long counts as lost.
    var silence: TimeInterval = 60
    /// After data has come in, keep trying this long without any more. Sleep does not count.
    var outage = Duration.seconds(1800)
    var pause = Duration.seconds(1)
    /// Starts from zero in one run, so a server that cannot resume does not send the file for ever.
    var restarts = 3
    /// Look at the free space again after this many bytes.
    var spaceCheck: Int64 = 64 << 20
  }

  typealias Fetch = @Sendable (Self, @escaping @Sendable (Double) -> Void) async throws -> URL
  typealias Capacity = @Sendable (URL) throws -> Int64?

  private static let prefix = "Partial-"
  private static let attribute = "dev.earthknow.TypingAssistant.download"

  let url: URL
  let bytes: Int64
  let partial: URL
  let availableCapacity: Capacity
  var patience = Patience()
  private let claim = Claim()
  private let parent: OSAllocatedUnfairLock<ModelFileStamp.DirectoryID?>

  init(
    url: URL, bytes: Int64, destination: URL,
    availableCapacity: @escaping Capacity = Self.importantCapacity
  ) {
    self.url = url
    self.bytes = bytes
    partial = destination.deletingLastPathComponent()
      .appending(path: Self.prefix + destination.lastPathComponent)
    self.availableCapacity = availableCapacity
    parent = OSAllocatedUnfairLock(
      initialState: ModelFileStamp.DirectoryID(destination.deletingLastPathComponent()))
  }

  static let importantCapacity: Capacity = {
    try $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      .volumeAvailableCapacityForImportantUsage
  }

  /// Bytes on disk that belong to exactly this file. Anything else counts as nothing.
  var loaded: Int64 {
    guard let stamp = ModelFileStamp(partial), stamp.isFile, stamp.bytes <= bytes,
      Self.tag(of: partial)?.url == url.absoluteString
    else { return 0 }
    return stamp.bytes
  }

  var fraction: Double { Double(loaded) / Double(bytes) }

  /// The models directory may be created after the transfer is configured. Bind it once.
  func checkParent() throws {
    guard let current = ModelFileStamp.DirectoryID(partial.deletingLastPathComponent()) else {
      throw POSIXError(.ENOTDIR)
    }
    try parent.withLock { original in
      if original == nil { original = current }
      guard original == current else { throw POSIXError(.EBUSY) }
    }
  }

  func checkSpace() throws {
    try checkParent()
    if let free = try availableCapacity(partial.deletingLastPathComponent()), free < bytes - loaded
    {
      throw Failure.spaceNeeded
    }
    try checkParent()
  }

  /// The partial file as this transfer wrote it, to compare with what lies at its path.
  var owned: ModelFileStamp? { claim.file.flatMap { ModelFileStamp($0.fileDescriptor) } }

  /// Remove what has arrived, but never a file that Pim did not begin or another transfer owns.
  func discard() {
    guard (try? checkParent()) != nil, let file = try? claim.file ?? existing() else { return }
    if (try? Self.tag(of: file))?.url == url.absoluteString,
      ModelFileStamp(partial)?.matches(file.fileDescriptor) == true
    {
      unlink(partial.path)
    }
    claim.file = nil
    try? file.close()
  }

  /// Let the next transfer have the partial file. An empty one is of no use to it.
  /// Closing it here matters: URLSession still holds on to the last connection for a moment.
  func release() {
    if owned?.bytes == 0 { discard() }
    try? claim.file?.close()
    claim.file = nil
  }

  /// Move what has arrived to the Trash. Fails while another transfer owns it, and when something
  /// else stands there by now, also the beginning of another file.
  func remove(_ trash: (URL) throws -> Void) throws {
    guard let file = try existing() else { throw CocoaError(.fileNoSuchFile) }
    defer { try? file.close() }
    // The Trash takes the path, so look once more at what it means now.
    guard try Self.tag(of: file)?.url == url.absoluteString,
      ModelFileStamp(partial)?.matches(file.fileDescriptor) == true
    else { throw POSIXError(.EBUSY) }
    try trash(partial)
  }

  /// Only a successful publication retires the tag. Use the locked file, even after its rename.
  func published(_ stamp: ModelFileStamp) throws -> ModelFileStamp {
    guard let file = claim.file else { return stamp }
    let fd = file.fileDescriptor
    guard stamp.matches(fd), fremovexattr(fd, Self.attribute, 0) == 0,
      let published = ModelFileStamp(fd)
    else { throw POSIXError(.EIO) }
    return published
  }

  /// A pin may change. Everything else in the source and the local path must match the catalog.
  @MainActor private static func knownPartial(_ file: URL, source: String, voice: Bool) -> Bool {
    guard let url = URL(string: source) else { return false }
    let revision = url.deletingLastPathComponent().lastPathComponent
    guard revision.wholeMatch(of: #/[a-f0-9]{40}/#) != nil else { return false }
    let pin: URL
    if voice {
      guard file.deletingLastPathComponent().lastPathComponent == revision,
        let asset = VoiceAssets.sources.first(where: {
          prefix + $0.lastPathComponent == file.lastPathComponent
        })
      else { return false }
      pin = asset
    } else {
      guard
        let model = (LocalModel.catalog + LocalModel.retired).first(where: {
          prefix + $0.id + ".gguf" == file.lastPathComponent
        })
      else { return false }
      pin = model.url
    }
    let repository = pin.deletingLastPathComponent().deletingLastPathComponent()
    return repository.appending(path: revision).appending(path: pin.lastPathComponent)
      .absoluteString == source
  }

  /// A partial file for a version that Pim no longer offers can never be finished. Only the folder
  /// itself counts: what lies deeper is a copy of the user, and a link leads somewhere else.
  @MainActor static func removeStale(in folder: URL, wanted: [URL], voice: Bool = false) {
    guard ModelFileStamp.safeDirectory(folder) else { return }
    let wanted = Set(wanted.map(\.absoluteString))
    let files = try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    for file in files ?? [] {
      guard file.lastPathComponent.hasPrefix(prefix), tag(of: file) != nil,
        let lock = try? lock(file)
      else { continue }
      // Only the locked file counts, whatever the path meant before.
      if let tag = try? tag(of: lock), !wanted.contains(tag.url),
        knownPartial(file, source: tag.url, voice: voice),
        let stamp = ModelFileStamp(file), stamp.isFile, stamp.matches(lock.fileDescriptor)
      {
        unlink(file.path)
      }
      try? lock.close()
    }
  }

  /// Returns the partial file once it has the full length.
  func run(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
    let file = try own()
    let clock = SuspendingClock()
    var lastData: SuspendingClock.Instant?
    var pause = patience.pause
    var restarts = 0
    // The server has other bytes by now. Those on disk stay until a full answer replaces them, but
    // nothing may be added to them any more.
    var changed = false
    var last: any Error = Failure.refused
    while loaded < bytes {
      // The pause can end late, and so can an answer that asks for a new start.
      if let lastData, lastData.duration(to: clock.now) >= patience.outage { throw last }
      try checkParent()
      let connection = try ModelDownloadConnection(
        self, file: file, resumes: !changed,
        mayRestart: changed || restarts < patience.restarts, progress: progress)
      do {
        try await connection.run()
        return partial
      } catch {
        try Task.checkCancellation()
        last = error
        let refused = error as? Failure == .changed
        // The full answer to a changed file belongs to the start that is already counted.
        if refused || connection.restarted && !changed { restarts += 1 }
        changed = refused || changed && !connection.restarted
        guard restarts <= patience.restarts else { throw error }
        if refused { continue }
        guard error is URLError else { throw error }
        if let arrived = connection.lastData {
          lastData = arrived
          pause = patience.pause
        }
        // Before any data has come in the user is still looking, so an error ends the try at once.
        guard let lastData, lastData.duration(to: clock.now) + pause < patience.outage else {
          throw error
        }
        try await Task.sleep(for: pause)
        pause = min(pause * 2, .seconds(30))
      }
    }
    return partial
  }

  // The file carries the pinned address and the server's version of it, so the two cannot be
  // separated and a file from another version is never continued.
  fileprivate struct Tag: Codable {
    let url: String
    let etag: String?
  }

  private static func tag(_ read: (UnsafeMutableRawBufferPointer) -> Int) throws -> Tag? {
    var data = Data(count: 4096)
    let count = data.withUnsafeMutableBytes(read)
    if count < 0, errno == ENOATTR { return nil }
    guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return try JSONDecoder().decode(Tag.self, from: data.prefix(count))
  }

  private static func tag(of file: URL) -> Tag? {
    try? tag { getxattr(file.path, attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
  }

  fileprivate static func tag(of file: FileHandle) throws -> Tag? {
    try tag { fgetxattr(file.fileDescriptor, attribute, $0.baseAddress, $0.count, 0, 0) }
  }

  /// The open and locked partial file. Copies of a download share it.
  private final class Claim: Sendable {
    private let held = OSAllocatedUnfairLock<FileHandle?>(uncheckedState: nil)
    var file: FileHandle? {
      get { held.withLockUnchecked { $0 } }
      set { held.withLockUnchecked { $0 = newValue } }
    }
  }

  /// One transfer owns the partial file from here until `release()`, so a second one, also of
  /// another copy of Pim, can neither mix up the bytes nor remove them. What Pim did not begin is
  /// kept aside, like every other original.
  private func own() throws -> FileHandle {
    try checkParent()
    if let file = claim.file { return file }
    let before = ModelFileStamp(partial)
    // Writing to a file with a second name would change that one too.
    let locked = try existing()
    defer { withExtendedLifetime(locked) {} }
    if let file = locked, try Self.hasOneName(file),
      try Self.tag(of: file)?.url == url.absoluteString
    {
      claim.file = file
      guard let stamp = ModelFileStamp(file.fileDescriptor) else { throw POSIXError(.EIO) }
      if stamp.bytes > bytes { try restart(file, etag: nil) }
      return file
    }
    if let before {
      // Another transfer can have put its own file there meanwhile.
      guard ModelFileStamp(partial) == before else { throw POSIXError(.EBUSY) }
      try checkParent()
      try FileManager.default.moveItem(at: partial, to: ModelFileStamp.stagingURL(for: partial))
    }
    try checkParent()
    let file = try Self.lock(partial, O_CREAT | O_EXCL)
    claim.file = file
    try restart(file, etag: nil)
    return file
  }

  /// What Pim began at the partial path, or nothing. Fails while another transfer owns it.
  private func existing() throws -> FileHandle? {
    var info = stat()
    guard lstat(partial.path, &info) == 0 else {
      if errno == ENOENT { return nil }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    guard info.st_mode & S_IFMT == S_IFREG else { return nil }
    let file = try Self.lock(partial)
    // The path can have got another file between the look and the lock.
    guard let stamp = ModelFileStamp(partial), stamp.matches(file.fileDescriptor) else {
      throw POSIXError(.EBUSY)
    }
    return try Self.tag(of: file) == nil ? nil : file
  }

  private static func hasOneName(_ file: FileHandle) throws -> Bool {
    var info = stat()
    guard fstat(file.fileDescriptor, &info) == 0 else { throw POSIXError(.EIO) }
    return info.st_nlink == 1
  }

  /// A helper that starts meanwhile must not inherit the lock.
  private static func lock(_ file: URL, _ flags: Int32 = 0) throws -> FileHandle {
    let descriptor = Darwin.open(
      file.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_EXLOCK | flags, 0o600)
    if descriptor < 0, errno == ENOSPC { throw Failure.spaceNeeded }
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  }

  fileprivate func restart(_ file: FileHandle, etag: String?) throws {
    try checkParent()
    func mark(_ etag: String?) throws {
      let tag = try JSONEncoder().encode(Tag(url: url.absoluteString, etag: etag))
      let result = tag.withUnsafeBytes {
        fsetxattr(file.fileDescriptor, Self.attribute, $0.baseAddress, $0.count, 0, 0)
      }
      if result != 0, errno == ENOSPC { throw Failure.spaceNeeded }
      guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    // A failed metadata write must leave the old range and its original validator together.
    let previous = try Self.tag(of: file)?.etag
    try mark(etag)
    do {
      try file.truncate(atOffset: 0)
    } catch {
      try? mark(previous)
      throw error
    }
  }
}

/// One request. Every piece goes to the partial file as it comes in.
/// The state is touched only on the session's serial queue, and before and after the request.
private final class ModelDownloadConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let download: ModelDownload
  private let progress: @Sendable (Double) -> Void
  private let etag: String?
  private let mayRestart: Bool
  private enum Delivery {
    case append
    case replace(String?)
  }
  private var delivery = Delivery.append
  private var position: Int64
  private var checked: Int64 = 0
  private let file: FileHandle
  private var failure: (any Error)?
  private var done: CheckedContinuation<Void, any Error>?
  private var outcome: Result<Void, any Error>?
  private(set) var lastData: SuspendingClock.Instant?
  private(set) var restarted = false

  init(
    _ download: ModelDownload, file: FileHandle, resumes: Bool, mayRestart: Bool,
    progress: @escaping @Sendable (Double) -> Void
  ) throws {
    self.download = download
    self.file = file
    self.mayRestart = mayRestart
    self.progress = progress
    guard let stamp = ModelFileStamp(file.fileDescriptor) else { throw POSIXError(.EIO) }
    position = stamp.bytes
    etag = resumes && position > 0 ? try ModelDownload.tag(of: file)?.etag : nil
  }

  func run() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = download.patience.silence
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var request = URLRequest(url: download.url, timeoutInterval: download.patience.silence)
    // Ranges count the bytes of the file itself, not of a compressed copy.
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    if let etag {
      request.setValue("bytes=\(position)-", forHTTPHeaderField: "Range")
      request.setValue(etag, forHTTPHeaderField: "If-Range")
    }
    let task = session.dataTask(with: request)
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        session.delegateQueue.addOperation { [self] in
          // An early cancel can end the task before it starts.
          if let outcome { return continuation.resume(with: outcome) }
          done = continuation
          task.resume()
        }
      }
    } onCancel: {
      task.cancel()
    }
  }

  private func begin(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse else { throw ModelDownload.Failure.refused }
    // Only a strong tag promises the same bytes, and a huge one does not fit on the file.
    let etag = http.value(forHTTPHeaderField: "ETag").flatMap {
      $0.hasPrefix("W/") || $0.utf8.count > 1000 ? nil : $0
    }
    let length = http.expectedContentLength
    switch http.statusCode {
    case 200:
      guard length == NSURLSessionTransferSizeUnknown || length == download.bytes else {
        throw ModelDownload.Failure.refused
      }
      guard position == 0 || mayRestart else { throw ModelDownload.Failure.refused }
      // Headers alone do not commit a restart. The connection can still fail without a body.
      delivery = .replace(etag)
    case 206 where self.etag != nil:
      let rest = "bytes \(position)-\(download.bytes - 1)/\(download.bytes)"
      guard etag == self.etag, http.value(forHTTPHeaderField: "Content-Range") == rest,
        length == NSURLSessionTransferSizeUnknown || length == download.bytes - position,
        try file.seekToEnd() == UInt64(position)
      else { throw ModelDownload.Failure.changed }
    case 416 where self.etag != nil:
      throw ModelDownload.Failure.changed
    case 408, 429, 500...599:
      throw URLError(.badServerResponse)
    default:
      throw ModelDownload.Failure.refused
    }
    try download.checkSpace()
    checked = position
    report()
  }

  private func write(_ data: Data) throws {
    guard !data.isEmpty else { return }
    if case .replace(let etag) = delivery {
      guard Int64(data.count) <= download.bytes else { throw ModelDownload.Failure.refused }
      try download.restart(file, etag: etag)
      delivery = .append
      restarted = position > 0
      position = 0
      checked = 0
    }
    guard Int64(data.count) <= download.bytes - position else {
      download.discard()
      throw ModelDownload.Failure.refused
    }
    do {
      try file.write(contentsOf: data)
    } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
      throw ModelDownload.Failure.spaceNeeded
    }
    let before = position
    position += Int64(data.count)
    lastData = SuspendingClock().now
    if position - checked >= download.patience.spaceCheck {
      try download.checkSpace()
      checked = position
    }
    // A thousand steps are enough for the bar, however small the pieces are.
    if position * 1000 / download.bytes != before * 1000 / download.bytes { report() }
  }

  private func report() { progress(Double(position) / Double(download.bytes)) }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    do {
      try begin(response)
      completionHandler(.allow)
    } catch {
      failure = error
      completionHandler(.cancel)
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard failure == nil else { return }
    do {
      try write(data)
    } catch {
      failure = error
      dataTask.cancel()
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    // After sleep the session can also report a plain POSIX error for a lost connection.
    let lost = error.map { $0 as? URLError ?? URLError(.networkConnectionLost) }
    let short = position < download.bytes ? ModelDownload.Failure.refused : nil
    let result: Result<Void, any Error> =
      (failure ?? lost ?? short).map { .failure($0) } ?? .success(())
    outcome = result
    done?.resume(with: result)
    done = nil
  }

  /// Follow a redirect only over the same scheme, so a pinned HTTPS address stays on HTTPS. The
  /// session carries the range along.
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(request.url?.scheme == download.url.scheme ? request : nil)
  }
}
