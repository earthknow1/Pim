import CryptoKit
import Foundation
import Network
import Testing
import os

@testable import TypingAssistant

enum ListenerStartupError: Error {
  case missingPort, timedOut
}

func startTestListener(_ listener: NWListener) async throws -> UInt16 {
  do {
    return try await waitForListenerPort { update in
      listener.stateUpdateHandler = { [weak listener] state in
        update(state, listener?.port?.rawValue)
      }
      listener.start(queue: .global())
    }
  } catch {
    listener.cancel()
    throw error
  }
}

func waitForListenerPort(
  timeout: Duration = .seconds(5),
  start: (@escaping @Sendable (NWListener.State, UInt16?) -> Void) -> Void
) async throws -> UInt16 {
  try Task.checkCancellation()
  let (results, startup) = AsyncStream<Result<UInt16, Error>>.makeStream(
    bufferingPolicy: .bufferingOldest(1))
  start { state, port in
    switch state {
    case .ready:
      if let port {
        startup.yield(.success(port))
      } else {
        startup.yield(.failure(ListenerStartupError.missingPort))
      }
    case .failed(let error): startup.yield(.failure(error))
    case .cancelled: startup.yield(.failure(CancellationError()))
    default: return
    }
    startup.finish()
  }
  let timer = Task {
    try await Task.sleep(for: timeout)
    startup.finish()
  }
  defer { timer.cancel() }
  var iterator = results.makeAsyncIterator()
  let result = await iterator.next()
  // Cancellation can end iteration or race with an already buffered port.
  try Task.checkCancellation()
  guard let result else { throw ListenerStartupError.timedOut }
  return try result.get()
}

/// A local HTTP server with the faults of a real line. It only serves synthetic bytes.
final class DownloadServer: Sendable {
  struct Reply: Sendable {
    var body: Data
    var status: Int?
    var etag: String? = "\"v1\""
    var ranges = true
    /// Announce this length instead of the true one.
    var length: Int?
    /// Close the connection after this many bytes of the body.
    var cut: Int?
    /// Keep the connection open but send nothing after this many bytes of the body.
    var stall: Int?
    /// Wait this long between pieces of 16 KB.
    var pause = Duration.zero
    /// Wait this long before the answer.
    var delay = Duration.zero
    var redirect: String?
    var headers: [String: String] = [:]
  }

  struct Request: Sendable {
    let path: String
    let headers: [String: String]
    var range: String? { headers["range"] }
  }

  private let listener: NWListener
  private let log = OSAllocatedUnfairLock<[Request]>(initialState: [])
  private let sent = OSAllocatedUnfairLock(initialState: 0)
  let url: URL

  var requests: [Request] { log.withLock { $0 } }
  /// Bytes of all bodies handed to the network.
  var bytesSent: Int { sent.withLock { $0 } }

  /// The closure gets the number of the request, from zero.
  init(_ reply: @escaping @Sendable (Int, Request) -> Reply) async throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    self.listener = listener
    listener.newConnectionHandler = { [log, sent] client in
      client.start(queue: .global())
      Task {
        guard let head = await DownloadServer.receiveHead(from: client),
          let request = Request(head)
        else { return client.cancel() }
        let index = log.withLock {
          $0.append(request)
          return $0.count - 1
        }
        await reply(index, request).send(to: client, for: request, sent: sent)
      }
    }
    let port = try await startTestListener(listener)
    url = URL(string: "http://127.0.0.1:\(port)/model.gguf")!
  }

  func stop() { listener.cancel() }
}

extension DownloadServer {
  static let headLimit = 65_536

  enum HeadRead: Sendable {
    case data(Data, isComplete: Bool)
    case end
    case failed
  }

  /// Reads one head through its empty line before anyone can parse or log it.
  static func readHead(_ receive: @Sendable () async -> HeadRead) async -> Data? {
    let terminator = Data([13, 10, 13, 10])
    var bytes = Data()
    while bytes.count < headLimit && !Task.isCancelled {
      guard case .data(let chunk, let isComplete) = await receive(), !chunk.isEmpty else {
        return nil
      }
      // Only the last three bytes can start a terminator spanning two reads.
      let start = max(0, bytes.count - (terminator.count - 1))
      bytes.append(contentsOf: chunk.prefix(headLimit - bytes.count))
      if let end = bytes.range(of: terminator, in: start..<bytes.count) {
        return Data(bytes[..<end.upperBound])
      }
      if isComplete { return nil }
    }
    return nil
  }

  static func receiveHead(
    from client: NWConnection, timeout: Duration = .seconds(5)
  ) async -> Data? {
    await withTaskGroup(of: Data?.self) { group in
      group.addTask {
        await readHead {
          await withCheckedContinuation { done in
            client.receive(minimumIncompleteLength: 1, maximumLength: headLimit) {
              data, _, isComplete, error in
              if error != nil {
                done.resume(returning: .failed)
              } else if let data {
                done.resume(returning: .data(data, isComplete: isComplete))
              } else {
                done.resume(returning: .end)
              }
            }
          }
        }
      }
      group.addTask {
        try? await Task.sleep(for: timeout)
        return nil
      }
      let result = await group.next() ?? nil
      group.cancelAll()
      // Wake a pending receive before the group waits for its children.
      if result == nil { client.cancel() }
      return result
    }
  }
}

extension DownloadServer.Request {
  fileprivate init?(_ data: Data) {
    let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
    let first = lines[0].split(separator: " ")
    guard first.count == 3 else { return nil }
    path = String(first[1])
    headers = lines.dropFirst().reduce(into: [:]) { headers, line in
      guard let colon = line.firstIndex(of: ":") else { return }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...]
        .trimmingCharacters(in: .whitespaces)
    }
  }
}

extension DownloadServer.Reply {
  fileprivate func send(
    to client: NWConnection, for request: DownloadServer.Request, sent: OSAllocatedUnfairLock<Int>
  ) async {
    var start = 0
    var code = status ?? 200
    var headers = ["Connection": "close"].merging(self.headers) { $1 }
    if let etag { headers["ETag"] = etag }
    let matches = request.headers["if-range"].map { $0 == etag } ?? true
    if status == nil, ranges, matches, let range = request.range,
      let first = Int(range.dropFirst("bytes=".count).dropLast())
    {
      code = first < body.count ? 206 : 416
      start = min(first, body.count)
      headers["Content-Range"] =
        code == 206
        ? "bytes \(start)-\(body.count - 1)/\(body.count)" : "bytes */\(body.count)"
    }
    if let redirect {
      code = 302
      headers["Location"] = redirect
    }
    let payload = code == 200 || code == 206 ? body.suffix(from: body.startIndex + start) : Data()
    // A negative length stands for a server that does not announce one.
    let length = self.length ?? payload.count
    if length >= 0 { headers["Content-Length"] = "\(length)" }
    let head =
      "HTTP/1.1 \(code) Test\r\n"
      + headers.map { "\($0): \($1)\r\n" }.joined() + "\r\n"
    if delay > .zero { try? await Task.sleep(for: delay) }
    guard await deliver(Data(head.utf8), to: client) else { return client.cancel() }
    var rest = payload.prefix(cut ?? stall ?? payload.count)
    while !rest.isEmpty {
      let piece = rest.prefix(16_384)
      guard await deliver(piece, to: client) else { return client.cancel() }
      sent.withLock { $0 += piece.count }
      rest = rest.dropFirst(piece.count)
      if pause > .zero { try? await Task.sleep(for: pause) }
    }
    // URLSession drops what it has not handed over yet when a connection breaks.
    if cut != nil { try? await Task.sleep(for: .milliseconds(400)) }
    if stall != nil {
      try? await Task.sleep(for: .seconds(20))
      return client.cancel()
    }
    client.send(
      content: nil, contentContext: .finalMessage, isComplete: true,
      completion: .contentProcessed { _ in client.cancel() })
  }

  private func deliver(_ data: Data, to client: NWConnection) async -> Bool {
    await withCheckedContinuation { done in
      client.send(
        content: data, completion: .contentProcessed { done.resume(returning: $0 == nil) })
    }
  }
}

/// Synthetic model bytes that differ at every position, so a wrong join never passes the hash.
func syntheticModel(_ count: Int, seed: UInt8 = 0) -> Data {
  var state = UInt32(seed) &+ 1
  return Data("GGUF".utf8)
    + Data(
      (4..<count).map { _ in
        state = state &* 1_664_525 &+ 1_013_904_223
        return UInt8(truncatingIfNeeded: state >> 24)
      })
}

func hexDigest(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private actor HeadScript {
  private var reads: [DownloadServer.HeadRead]

  init(_ reads: [DownloadServer.HeadRead]) { self.reads = reads }

  func next() -> DownloadServer.HeadRead {
    reads.isEmpty ? .failed : reads.removeFirst()
  }
}

@Test(arguments: [false, true])
func aRequestHeadIsReadThroughItsTerminator(terminal: Bool) async throws {
  let text =
    "GET /model.gguf HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: bytes=200000-\r\nIf-Range: \"v1\"\r\n\r\n"
  let bytes = Data(text.utf8)
  for split in 1..<bytes.count {
    let script = HeadScript([
      .data(bytes.prefix(split), isComplete: false),
      .data(bytes.suffix(from: split), isComplete: terminal),
    ])
    let head = await DownloadServer.readHead { await script.next() }
    #expect(head == bytes, "split \(split), terminal \(terminal)")
    let request = try #require(head.flatMap { DownloadServer.Request($0) })
    #expect(request.path == "/model.gguf")
    #expect(request.range == "bytes=200000-")
    #expect(request.headers["if-range"] == "\"v1\"")
  }
}

@Test func aHeadOverTheByteCapIsRejected() async throws {
  let prefix = Data("GET / HTTP/1.1\r\nX: ".utf8)
  let terminator = Data([13, 10, 13, 10])
  let exact =
    prefix
    + Data(repeating: 97, count: DownloadServer.headLimit - prefix.count - terminator.count)
    + terminator
  try #require(exact.count == DownloadServer.headLimit)
  let script = HeadScript([
    .data(exact.dropLast(terminator.count), isComplete: false),
    .data(exact.suffix(terminator.count), isComplete: true),
  ])
  #expect(await DownloadServer.readHead { await script.next() } == exact)

  let over =
    prefix
    + Data(
      repeating: 97,
      count: DownloadServer.headLimit - prefix.count - terminator.count + 1)
    + terminator
  try #require(over.count == DownloadServer.headLimit + 1)
  let overScript = HeadScript([.data(over, isComplete: true)])
  #expect(await DownloadServer.readHead { await overScript.next() } == nil)

  let unterminated = Data(over.prefix(DownloadServer.headLimit))
  let unterminatedScript = HeadScript([.data(unterminated, isComplete: false)])
  #expect(await DownloadServer.readHead { await unterminatedScript.next() } == nil)
}

@Test func anIncompleteTerminalOrFailedHeadIsRejected() async throws {
  let partial = Data("GET /model.gguf HTTP/1.1\r\nRange: bytes=200000-".utf8)
  let complete = partial + Data("\r\n\r\n".utf8)
  let extra = complete + Data("GET /next HTTP/1.1\r\n\r\n".utf8)
  let cases: [(steps: [DownloadServer.HeadRead], expected: Data?)] = [
    ([.data(complete, isComplete: true)], complete),
    ([.data(extra, isComplete: false)], complete),
    ([.data(partial, isComplete: true)], nil),
    ([.data(partial, isComplete: false), .end], nil),
    ([.data(partial, isComplete: false), .failed], nil),
    ([.failed], nil),
  ]
  for (steps, expected) in cases {
    let script = HeadScript(steps)
    #expect(await DownloadServer.readHead { await script.next() } == expected)
  }
}
