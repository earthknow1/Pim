import Darwin
import Foundation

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

  init(
    url: URL, bytes: Int64, destination: URL,
    availableCapacity: @escaping Capacity = Self.importantCapacity
  ) {
    self.url = url
    self.bytes = bytes
    partial = destination.deletingLastPathComponent()
      .appending(path: Self.prefix + destination.lastPathComponent)
    self.availableCapacity = availableCapacity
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

  func checkSpace() throws {
    if let free = try availableCapacity(partial.deletingLastPathComponent()), free < bytes - loaded
    {
      throw Failure.spaceNeeded
    }
  }

  /// Remove what has arrived, but never a file that Pim did not begin.
  func discard() {
    if Self.tag(of: partial) != nil { try? FileManager.default.removeItem(at: partial) }
  }

  /// A partial file for a version that Pim no longer offers can never be finished.
  static func removeStale(in root: URL, wanted: [URL]) {
    let wanted = Set(wanted.map(\.absoluteString))
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    while let file = files?.nextObject() as? URL {
      guard file.lastPathComponent.hasPrefix(prefix), let tag = tag(of: file),
        !wanted.contains(tag.url)
      else { continue }
      try? FileManager.default.removeItem(at: file)
    }
  }

  /// Returns the partial file once it has the full length.
  func run(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
    let clock = SuspendingClock()
    var lastData: SuspendingClock.Instant?
    var pause = patience.pause
    var restarts = 0
    while loaded < bytes {
      let connection = ModelDownloadConnection(self, progress: progress)
      do {
        try await connection.run()
        return partial
      } catch {
        try Task.checkCancellation()
        let changed = error as? Failure == .changed
        if connection.restarted || changed { restarts += 1 }
        guard restarts <= patience.restarts else { throw error }
        if changed {
          discard()
          continue
        }
        guard error is URLError else { throw error }
        if connection.received > 0 {
          lastData = clock.now
          pause = patience.pause
        }
        // Before any data has come in the user is still looking, so an error ends the try at once.
        guard let lastData, lastData.duration(to: clock.now) < patience.outage else { throw error }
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

  fileprivate static func tag(of file: URL) -> Tag? {
    var data = Data(count: 4096)
    let count = data.withUnsafeMutableBytes {
      getxattr(file.path, attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
    }
    return count > 0 ? try? JSONDecoder().decode(Tag.self, from: data.prefix(count)) : nil
  }

  /// Open the partial file for one writer: a second one would mix up the bytes. A file that Pim did
  /// not begin is kept aside, like every other original.
  fileprivate func open() throws -> FileHandle {
    if let stamp = ModelFileStamp(partial), stamp.bytes > 0, Self.tag(of: partial) == nil {
      try FileManager.default.moveItem(at: partial, to: ModelFileStamp.stagingURL(for: partial))
    }
    let descriptor = Darwin.open(
      partial.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_EXLOCK, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  }

  fileprivate func restart(_ file: FileHandle, etag: String?) throws {
    try file.truncate(atOffset: 0)
    let tag = try JSONEncoder().encode(Tag(url: url.absoluteString, etag: etag))
    let result = tag.withUnsafeBytes {
      fsetxattr(file.fileDescriptor, Self.attribute, $0.baseAddress, $0.count, 0, 0)
    }
    guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }
}

/// One request. Every piece goes to the partial file as it comes in.
/// The state is touched only on the session's serial queue, and before and after the request.
private final class ModelDownloadConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let download: ModelDownload
  private let progress: @Sendable (Double) -> Void
  private let etag: String?
  private var position: Int64
  private var checked: Int64 = 0
  private var file: FileHandle?
  private var failure: (any Error)?
  private var done: CheckedContinuation<Void, any Error>?
  private var outcome: Result<Void, any Error>?
  private(set) var received: Int64 = 0
  private(set) var restarted = false

  init(_ download: ModelDownload, progress: @escaping @Sendable (Double) -> Void) {
    self.download = download
    self.progress = progress
    position = download.loaded
    etag = position > 0 ? ModelDownload.tag(of: download.partial)?.etag : nil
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
    // Only a strong tag promises the same bytes.
    let etag = http.value(forHTTPHeaderField: "ETag").flatMap { $0.hasPrefix("W/") ? nil : $0 }
    switch http.statusCode {
    case 200:
      let length = http.expectedContentLength
      guard length == NSURLSessionTransferSizeUnknown || length == download.bytes else {
        throw ModelDownload.Failure.refused
      }
      let file = try download.open()
      self.file = file
      restarted = position > 0
      try download.restart(file, etag: etag)
      position = 0
    case 206 where self.etag != nil:
      let range = http.value(forHTTPHeaderField: "Content-Range") ?? ""
      let file = try download.open()
      self.file = file
      guard etag == self.etag, range.hasPrefix("bytes \(position)-"),
        range.hasSuffix("/\(download.bytes)"), try file.seekToEnd() == UInt64(position)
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
    guard Int64(data.count) <= download.bytes - position, let file else {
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
    received += Int64(data.count)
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
    try? file?.close()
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
