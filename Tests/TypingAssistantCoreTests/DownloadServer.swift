import CryptoKit
import Foundation
import Network
import os

@testable import TypingAssistant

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
      client.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
        guard let data, let request = Request(data) else { return client.cancel() }
        let index = log.withLock {
          $0.append(request)
          return $0.count - 1
        }
        Task { await reply(index, request).send(to: client, for: request, sent: sent) }
      }
    }
    let port = await withCheckedContinuation { ready in
      listener.stateUpdateHandler = {
        if case .ready = $0 { ready.resume(returning: listener.port!.rawValue) }
      }
      listener.start(queue: .global())
    }
    url = URL(string: "http://127.0.0.1:\(port)/model.gguf")!
  }

  func stop() { listener.cancel() }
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
