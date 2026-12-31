import Foundation
import Testing
import TypingAssistantCore
import os

@testable import TypingAssistant

private let body = syntheticModel(400_000)

private func fixture(_ url: URL, _ body: Data = body) -> LocalModel {
  LocalModel(
    id: "fixture", title: "Fixture", url: url, bytes: Int64(body.count), sha256: hexDigest(body))
}

/// The real downloader with short waits.
@MainActor private func modelStore(
  _ root: URL, silence: TimeInterval = 1, outage: Duration = .seconds(5)
) -> LocalModelStore {
  LocalModelStore(directory: root) { download, progress in
    var download = download
    download.patience.silence = silence
    download.patience.outage = outage
    download.patience.pause = .milliseconds(50)
    download.patience.spaceCheck = 100_000
    return try await download.run(progress: progress)
  }
}

private func partialFile(_ root: URL) -> URL { root.appending(path: "Partial-fixture.gguf") }

/// The mark of an earlier run of Pim, without which the file could be anything.
private func markAsBegun(_ file: URL, url: URL) throws {
  let tag = Data(#"{"url":"\#(url.absoluteString)"}"#.utf8)
  let result = tag.withUnsafeBytes {
    setxattr(file.path, "dev.earthknow.TypingAssistant.download", $0.baseAddress, $0.count, 0, 0)
  }
  try #require(result == 0)
}

/// The server's version of the file that the bytes belong to.
private func etag(of file: URL) -> String? {
  struct Tag: Decodable { let etag: String? }
  var data = Data(count: 4096)
  let count = data.withUnsafeMutableBytes {
    getxattr(
      file.path, "dev.earthknow.TypingAssistant.download", $0.baseAddress, $0.count, 0, 0)
  }
  return count > 0 ? try? JSONDecoder().decode(Tag.self, from: data.prefix(count)).etag : nil
}

private func files(_ root: URL) -> [String]? {
  try? FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
}

private func installed(_ root: URL) -> Data? {
  try? Data(contentsOf: root.appending(path: "fixture.gguf"))
}

@MainActor private func withServer(
  _ reply: @escaping @Sendable (Int, DownloadServer.Request) -> DownloadServer.Reply,
  test: (DownloadServer, URL) async throws -> Void
) async throws {
  let server = try await DownloadServer(reply)
  defer { server.stop() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  try await test(server, root)
}

/// Start a download, wait until part of it is on disk and quit Pim.
@MainActor private func quitHalfway(_ server: DownloadServer, _ root: URL) async throws {
  let store = modelStore(root)
  let model = fixture(server.url)
  let install = store.install(model)
  try await waitForQuickInput { store.partialBytes(model) >= 100_000 }
  store.cancelAll()
  await install.value
}

@Test @MainActor func modelDownloadHasNoTimeLimitWhileDataArrives() async throws {
  try await withServer { _, _ in
    .init(body: body, pause: .milliseconds(100))
  } test: { server, root in
    let store = modelStore(root, silence: 1)
    let took = await ContinuousClock().measure { await store.install(fixture(server.url)).value }
    #expect(store.state(of: fixture(server.url)) == .installed)
    #expect(took > .seconds(2) && server.requests.count == 1)
  }
}

@Test @MainActor func modelDownloadContinuesAfterLostAndSilentConnections() async throws {
  try await withServer { index, _ in
    switch index {
    case 0: .init(body: body, cut: 100_000)
    case 1: .init(body: body, stall: 50_000)
    case 2: .init(body: body, status: 503)
    default: .init(body: body)
    }
  } test: { server, root in
    let store = modelStore(root)
    let took = await ContinuousClock().measure { await store.install(fixture(server.url)).value }
    // The silent connection stays open for 20 seconds.
    #expect(store.state(of: fixture(server.url)) == .installed && took < .seconds(10))
    #expect(
      server.requests.map(\.range) == [nil, "bytes=100000-", "bytes=150000-", "bytes=150000-"])
    #expect(server.bytesSent == body.count)
    #expect(files(root) == ["fixture.gguf"])
    #expect(installed(root) == body)
  }
}

@Test @MainActor func modelDownloadContinuesAfterPimWasQuit() async throws {
  try await withServer { index, _ in
    .init(body: body, pause: .milliseconds(index == 0 ? 50 : 0))
  } test: { server, root in
    try await quitHalfway(server, root)
    let model = fixture(server.url)
    let store = modelStore(root)
    let kept = store.partialBytes(model)
    #expect(kept >= 100_000 && kept < Int64(body.count))
    #expect(store.state(of: model) == .available && store.installedURL(for: model) == nil)
    await #expect(throws: CommandStatus.modelUnavailable) {
      try await store.verifiedURL(for: model)
    }
    let install = store.install(model)
    #expect(store.state(of: model) == .downloading(Double(kept) / Double(body.count)))
    await install.value
    #expect(store.state(of: model) == .installed)
    #expect(server.requests.map(\.range) == [nil, "bytes=\(kept)-"])
    #expect(files(root) == ["fixture.gguf"])
  }
}

@Test @MainActor func quittingDuringTheCheckKeepsTheWholeDownload() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let download = partialFile(root)
  try body.write(to: download)
  let destination = root.appending(path: "fixture.gguf")
  let work = Task { @MainActor in
    try await ModelFileStamp.installDownload(download, to: destination, preserving: nil) { _, _ in
      try await Task.sleep(for: .seconds(5))
    }
  }
  try await Task.sleep(for: .milliseconds(50))
  work.cancel()
  await #expect(throws: CancellationError.self) { try await work.value }
  #expect(files(root) == ["Partial-fixture.gguf"])
}

@Test(arguments: [false, true]) @MainActor
func quittingAsTheCheckFinishesKeepsTheWholeDownload(wrongContent: Bool) async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let download = partialFile(root)
  try body.write(to: download)
  let destination = root.appending(path: "fixture.gguf")
  let work = Task { @MainActor in
    try await ModelFileStamp.installDownload(download, to: destination, preserving: nil) { _, _ in
      withUnsafeCurrentTask { $0?.cancel() }
      if wrongContent { throw ModelFileStamp.WrongContent() }
    }
  }
  await #expect(throws: (any Error).self) { try await work.value }
  #expect(work.isCancelled)
  #expect(files(root) == ["Partial-fixture.gguf"])
  #expect((try? Data(contentsOf: download)) == body)
}

/// Only content that was read and is wrong makes a finished download worthless.
@Test @MainActor func onlyWrongContentRemovesAFinishedDownload() async throws {
  struct Unknown: Error {}
  let failures: [(any Error, kept: Bool)] = [
    (POSIXError(.EIO), true), (Unknown(), true), (ModelFileStamp.WrongContent(), false),
  ]
  for (failure, kept) in failures {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try body.write(to: partialFile(root))
    await #expect(throws: (any Error).self) {
      try await ModelFileStamp.installDownload(
        partialFile(root), to: root.appending(path: "fixture.gguf"), preserving: nil
      ) { _, _ in throw failure }
    }
    #expect(files(root) == (kept ? ["Partial-fixture.gguf"] : []), "\(failure)")
  }
}

@Test @MainActor func aModelThatCannotBeReadIsCheckedAgainWithoutADownload() async throws {
  try await withServer { _, _ in
    .init(body: body)
  } test: { server, root in
    let store = LocalModelStore(directory: root) { download, progress in
      let file = try await download.run(progress: progress)
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
      return file
    }
    let model = fixture(server.url)
    await store.install(model).value
    #expect(store.state(of: model) == .failed && files(root) == ["Partial-fixture.gguf"])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: partialFile(root).path)
    let again = modelStore(root)
    await again.install(model).value
    #expect(again.state(of: model) == .installed && installed(root) == body)
    #expect(server.requests.count == 1)
  }
}

@Test @MainActor func aModelThatChangesAfterItsCheckIsNotInstalled() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let download = partialFile(root)
  try body.write(to: download)
  await #expect(throws: (any Error).self) {
    try await ModelFileStamp.installDownload(
      download, to: root.appending(path: "fixture.gguf"), preserving: nil
    ) { file, _ in
      let writer = try FileHandle(forWritingTo: file)
      try writer.seek(toOffset: 1000)
      try writer.write(contentsOf: Data([body[1000] ^ 1]))
      try writer.close()
    }
  }
  #expect(installed(root) == nil)
}

@Test(arguments: [false, true]) @MainActor
func whatReplacesAFinishedDownloadIsNeverDeleted(folder: Bool) async throws {
  try await withServer { _, _ in
    .init(body: body)
  } test: { server, root in
    let kept = folder ? partialFile(root).appending(path: "notes.txt") : partialFile(root)
    let store = LocalModelStore(directory: root) { download, progress in
      let file = try await download.run(progress: progress)
      try FileManager.default.removeItem(at: file)
      if folder {
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
      }
      try Data("notes".utf8).write(to: kept)
      return file
    }
    let model = fixture(server.url)
    await store.install(model).value
    #expect(store.state(of: model) == .failed && installed(root) == nil)
    #expect((try? Data(contentsOf: kept)) == Data("notes".utf8))
  }
}

@Test(arguments: [false, true]) @MainActor
func aChangedModelFileNeverMixesWithTheOldOne(serverIgnoresIfRange: Bool) async throws {
  let old = syntheticModel(400_000, seed: 9)
  try await withServer { index, request in
    if index == 0 { return .init(body: old, etag: "\"v1\"", cut: 250_000) }
    var reply = DownloadServer.Reply(body: body, etag: "\"v2\"")
    if serverIgnoresIfRange, request.range != nil {
      reply.status = 206
      reply.body = body.suffix(from: 250_000)
      reply.headers["Content-Range"] = "bytes 250000-399999/400000"
    }
    return reply
  } test: { server, root in
    let store = modelStore(root)
    await store.install(fixture(server.url)).value
    #expect(store.state(of: fixture(server.url)) == .installed)
    #expect(installed(root) == body)
    #expect(server.requests.map(\.range).prefix(2) == [nil, "bytes=250000-"])
  }
}

/// The wrong ranges come with the length of the right part. The last one names the right part, but
/// the answer has the length of the whole file.
@Test(arguments: [
  "bytes 0-399999/400000", "bytes 250000-249999/400000", "bytes 250000-399998/400000",
  "bytes 250000-399999/400000",
]) @MainActor
func aWrongPartOfTheModelFileIsNotAppended(range: String) async throws {
  try await withServer { index, request in
    var reply = DownloadServer.Reply(body: body, cut: index == 0 ? 250_000 : nil)
    if request.range != nil {
      reply.status = 206
      reply.headers["Content-Range"] = range
      if range != "bytes 250000-399999/400000" { reply.body = body.suffix(from: 250_000) }
    }
    return reply
  } test: { server, root in
    let store = modelStore(root)
    await store.install(fixture(server.url)).value
    #expect(store.state(of: fixture(server.url)) == .installed)
    #expect(server.requests.map(\.range) == [nil, "bytes=250000-", nil])
  }
}

@Test(arguments: ["\"v1\"", "W/\"v1\"", nil, "\"\(String(repeating: "v", count: 5000))\""])
@MainActor
func aServerThatCannotResumeStartsAgainButNotForEver(etag: String?) async throws {
  try await withServer { index, _ in
    .init(
      body: body, etag: etag, ranges: false, cut: index < 4 ? 200_000 : index == 4 ? 100_000 : nil)
  } test: { server, root in
    let store = modelStore(root)
    let model = fixture(server.url)
    await store.install(model).value
    #expect(store.state(of: model) == .failed)
    #expect(server.requests.count == 5)
    #expect(server.requests.last?.range == (etag == "\"v1\"" ? "bytes=200000-" : nil))
    // The start that is one too many does not cost what is there.
    #expect(store.partialBytes(model) == 200_000)
    await store.install(model).value
    #expect(store.state(of: model) == .installed)
  }
}

@Test @MainActor func modelDownloadGivesUpAfterALongOutageAndKeepsItsBytes() async throws {
  try await withServer { index, _ in
    index == 0 ? .init(body: body, cut: 200_000) : .init(body: body, status: 503)
  } test: { server, root in
    // Long enough for several tries on a slow Mac, and far from the half hour that Pim waits.
    let store = modelStore(root, outage: .seconds(2))
    let model = fixture(server.url)
    let took = await ContinuousClock().measure { await store.install(model).value }
    #expect(store.state(of: model) == .failed && store.partialBytes(model) == 200_000)
    let tries = server.requests.count
    #expect(tries > 2 && took < .seconds(20))
    // A new click gets its answer at once instead of waiting through the outage again.
    await store.install(model).value
    #expect(store.state(of: model) == .failed && store.partialBytes(model) == 200_000)
    #expect(server.requests.count == tries + 1)
  }
}

/// The limit counts from the last data, not from the moment the loss was noticed. It also holds
/// when the server answers late that the file has changed.
@Test(arguments: ["long pause", "silence", "late answer"])
func noTryBeginsAfterTheOutageLimit(reason: String) async throws {
  let server = try await DownloadServer { index, _ in
    if index > 0 { return .init(body: body, status: 416, delay: .seconds(1)) }
    return reason == "silence" ? .init(body: body, stall: 200_000) : .init(body: body, cut: 200_000)
  }
  defer { server.stop() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  var download = ModelDownload(
    url: server.url, bytes: Int64(body.count), destination: root.appending(path: "fixture.gguf"))
  download.patience.silence = reason == "late answer" ? 3 : 1
  download.patience.pause = reason == "long pause" ? .seconds(2) : .milliseconds(50)
  download.patience.outage = .milliseconds(900)
  let started = download
  await #expect(throws: (any Error).self) { _ = try await started.run { _ in } }
  #expect(server.requests.count == (reason == "late answer" ? 2 : 1))
  #expect(started.loaded == 200_000)
}

/// The bytes of the old version go only when those of the new one come in. Until then no request
/// asks for a part, and afterwards a lost line goes on from its place again.
@Test(arguments: [false, true]) @MainActor
func aChangedModelFileKeepsItsBytesUntilTheNewOneComes(comes: Bool) async throws {
  try await withServer { index, _ in
    switch index {
    case 0: return .init(body: body, cut: 200_000)
    case 1:
      return .init(
        body: body.suffix(from: 200_000), status: 206, etag: "\"v2\"",
        headers: ["Content-Range": "bytes 200000-399999/400000"])
    case 3 where comes: return .init(body: body, etag: "\"v2\"", cut: 100_000)
    case 4 where comes: return .init(body: body, etag: "\"v2\"")
    default: return .init(body: body, status: 503)
    }
  } test: { server, root in
    let store = modelStore(root, outage: comes ? .seconds(5) : .milliseconds(1500))
    let model = fixture(server.url)
    await store.install(model).value
    let ranges = server.requests.map(\.range)
    #expect(ranges.prefix(2) == [nil, "bytes=200000-"])
    if comes {
      #expect(store.state(of: model) == .installed && installed(root) == body)
      #expect(ranges.dropFirst(2) == [nil, nil, "bytes=100000-"])
    } else {
      #expect(store.state(of: model) == .failed && store.partialBytes(model) == 200_000)
      #expect(etag(of: partialFile(root)) == "\"v1\"")
      #expect(ranges.count > 3 && ranges.dropFirst(2).allSatisfy { $0 == nil })
    }
  }
}

@Test @MainActor func aRefusedModelDownloadEndsWithoutRetry() async throws {
  try await withServer { index, _ in
    index == 0 ? .init(body: body, cut: 200_000) : .init(body: body, status: 404)
  } test: { server, root in
    let store = modelStore(root)
    await store.install(fixture(server.url)).value
    #expect(store.state(of: fixture(server.url)) == .failed && server.requests.count == 2)
  }
}

@Test @MainActor func aModelOfTheWrongLengthIsNotLoaded() async throws {
  try await withServer { _, _ in
    .init(body: syntheticModel(500_000), pause: .milliseconds(20))
  } test: { server, root in
    let store = modelStore(root)
    await store.install(fixture(server.url)).value
    #expect(store.state(of: fixture(server.url)) == .failed && server.bytesSent < 200_000)
    #expect(files(root) == [])
  }
}

@Test(arguments: [300_000, 900_000]) @MainActor
func aServerThatHidesAWrongLengthIsStopped(count: Int) async throws {
  try await withServer { _, _ in
    .init(body: syntheticModel(count), length: -1, pause: .milliseconds(10))
  } test: { server, root in
    let store = modelStore(root)
    let model = fixture(server.url)
    await store.install(model).value
    #expect(store.state(of: model) == .failed && server.requests.count == 1)
    #expect(store.partialBytes(model) == (count < body.count ? Int64(count) : 0))
    #expect(store.installedURL(for: model) == nil && server.bytesSent < 700_000)
  }
}

/// Either the bytes after the header are wrong, or the header itself.
@Test(arguments: [syntheticModel(400_000, seed: 9), Data(body.reversed())]) @MainActor
func aModelWithTheWrongContentLeavesNothingBehind(wrong: Data) async throws {
  try await withServer { index, _ in
    .init(body: index == 0 ? wrong : body)
  } test: { server, root in
    let store = modelStore(root)
    let model = fixture(server.url)
    await store.install(model).value
    #expect(store.state(of: model) == .failed)
    #expect(files(root) == [])
    await store.install(model).value
    #expect(store.state(of: model) == .installed && server.requests.last?.range == nil)
  }
}

@Test @MainActor func cancellingOrRemovingAModelRemovesItsPartialFile() async throws {
  try await withServer { _, _ in
    .init(body: body, pause: .milliseconds(50))
  } test: { server, root in
    let store = modelStore(root)
    let model = fixture(server.url)
    let install = store.install(model)
    try await waitForQuickInput { store.partialBytes(model) >= 100_000 }
    store.cancel(model)
    await install.value
    #expect(store.state(of: model) == .available && store.partialBytes(model) == 0)
    #expect(files(root) == [])

    try await quitHalfway(server, root)
    let trashed = root.appending(path: "trashed")
    let removed = try await store.remove(model) {
      try FileManager.default.moveItem(at: $0, to: trashed)
    }
    #expect(removed && store.partialBytes(model) == 0)
    #expect(files(root) == ["trashed"])
  }
}

@Test func cancellingAtTheStartAlwaysEndsTheDownload() async throws {
  let server = try await DownloadServer { _, _ in .init(body: body, stall: 0) }
  defer { server.stop() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let ended = OSAllocatedUnfairLock(initialState: 0)
  let count = 1000
  for index in 0..<count {
    let download = ModelDownload(
      url: server.url, bytes: 10, destination: root.appending(path: "\(index)"))
    let work = Task.detached {
      _ = try? await download.run { _ in }
      ended.withLock { $0 += 1 }
    }
    Task.detached { work.cancel() }
  }
  try await waitForQuickInput(timeout: .seconds(15)) { ended.withLock { $0 } == count }
}

@Test @MainActor func movingAnUnfinishedDownloadToTheTrashClearsItsFailure() async throws {
  try await withServer { index, _ in
    index % 2 == 0 ? .init(body: body, cut: 200_000) : .init(body: body, status: 404)
  } test: { server, root in
    let store = modelStore(root)
    let model = fixture(server.url)
    let trashed = root.appending(path: "trashed")
    await store.install(model).value
    #expect(store.state(of: model) == .failed && store.partialBytes(model) == 200_000)
    let removed = try await store.remove(model) {
      try FileManager.default.moveItem(at: $0, to: trashed)
    }
    #expect(removed && store.state(of: model) == .available)

    // The same after a retry that the user cancels. A damaged model keeps its warning.
    for damaged in [false, true] {
      if damaged { try Data("GG".utf8).write(to: root.appending(path: "fixture.gguf")) }
      await store.install(model).value
      #expect(store.state(of: model) == .failed)
      let retry = store.install(model)
      store.cancel(model)
      await retry.value
      #expect(store.state(of: model) == (damaged ? .failed : .available))
      #expect(store.partialBytes(model) == 0)
    }
  }
}

@Test @MainActor func anUnknownFileAtThePartialPathIsKeptAside() async throws {
  try await withServer { _, _ in
    .init(body: body)
  } test: { server, root in
    try Data("notes".utf8).write(to: partialFile(root))
    let store = modelStore(root)
    let model = fixture(server.url)
    await store.install(model).value
    #expect(store.state(of: model) == .installed)
    let kept = files(root)?.first { $0.hasPrefix("Preserved-") }
    #expect(kept.flatMap { ModelFileStamp(root.appending(path: $0))?.bytes } == 5)
    #expect(files(root)?.count == 2)
  }
}

/// The path can get another file or folder after Settings has shown the unfinished download.
@Test(arguments: ["file", "folder", "another model"])
func onlyThePartialFileOfThisModelGoesToTheTrash(other: String) throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = URL(string: "http://127.0.0.1/model.gguf")!
  let download = ModelDownload(
    url: url, bytes: Int64(body.count), destination: root.appending(path: "fixture.gguf"))
  var trashed: [URL] = []
  if other == "folder" {
    try FileManager.default.createDirectory(
      at: partialFile(root), withIntermediateDirectories: false)
  } else {
    try Data("notes".utf8).write(to: partialFile(root))
  }
  if other == "another model" {
    try markAsBegun(partialFile(root), url: url.appending(path: "2"))
  }
  #expect(throws: (any Error).self) { try download.remove { trashed.append($0) } }
  #expect(trashed == [] && files(root) == ["Partial-fixture.gguf"])

  // A second name of the file does not matter here: only this one goes.
  try FileManager.default.removeItem(at: partialFile(root))
  try body.write(to: root.appending(path: "copy"))
  try FileManager.default.linkItem(at: root.appending(path: "copy"), to: partialFile(root))
  try markAsBegun(partialFile(root), url: url)
  try download.remove { trashed.append($0) }
  #expect(trashed == [partialFile(root)])
}

@Test(arguments: [false, true]) @MainActor
func aFileWithASecondNameIsNotWrittenThrough(begunByPim: Bool) async throws {
  try await withServer { _, _ in
    .init(body: body)
  } test: { server, root in
    let other = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: other) }
    let linked = other.appending(path: "empty")
    let access: [FileAttributeKey: Any] = [.posixPermissions: 0o644]
    try #require(
      FileManager.default.createFile(atPath: linked.path, contents: nil, attributes: access))
    try FileManager.default.linkItem(at: linked, to: partialFile(root))
    if begunByPim { try markAsBegun(partialFile(root), url: server.url) }
    let store = modelStore(root)
    await store.install(fixture(server.url)).value
    #expect(installed(root) == body && ModelFileStamp(linked)?.bytes == 0)
    let mode = ModelFileStamp(root.appending(path: "fixture.gguf"))?.mode
    #expect(mode == S_IFREG | 0o600)
  }
}

@Test @MainActor func lowSpaceStopsAModelDownloadAndCountsWhatIsAlreadyThere() async throws {
  try await withServer { _, _ in
    .init(body: body, pause: .milliseconds(10))
  } test: { server, root in
    let store = modelStore(root)
    let model = fixture(server.url)
    // Somebody else fills the disk while the download runs.
    let looks = OSAllocatedUnfairLock(initialState: 0)
    await store.install(model) { _ in
      looks.withLock {
        $0 += 1
        return $0 < 3 ? 400_000 : 1000
      }
    }.value
    let kept = store.partialBytes(model)
    #expect(store.state(of: model) == .spaceNeeded)
    #expect(kept >= 100_000 && kept < Int64(body.count))
    await store.install(model) { _ in Int64(body.count) - kept - 1 }.value
    #expect(store.state(of: model) == .spaceNeeded && server.requests.count == 1)
    await store.install(model) { [partial = partialFile(root)] _ in
      Int64(body.count) - (ModelFileStamp(partial)?.bytes ?? 0)
    }.value
    #expect(store.state(of: model) == .installed && server.requests.count == 2)
  }
}

@Test @MainActor func partialFilesOfUnofferedModelsAreRemovedAtLaunch() async throws {
  try await withServer { _, _ in
    .init(body: body, cut: 200_000)
  } test: { server, root in
    let location = root.appending(path: "models")
    let folder = location.appending(path: "Voice/Lomasub/" + oldRevision)
    try ModelFileStamp.createDirectory(folder)
    func begin(_ url: URL, _ destination: URL) async -> URL {
      var download = ModelDownload(url: url, bytes: Int64(body.count), destination: destination)
      download.patience.outage = .zero
      _ = try? await download.run { _ in }
      #expect(download.loaded == 200_000)
      // The next version of Pim wants another address, so these bytes no longer count.
      let next = ModelDownload(
        url: url.appending(path: "2"), bytes: Int64(body.count), destination: destination)
      #expect(next.loaded == 0)
      return download.partial
    }
    let local = location.appending(path: "ChindaMT-4B.gguf")
    let old = await begin(server.url, local)
    try markAsBegun(old, url: oldPin(LocalModel.chinda4.url))
    let voice = await begin(server.url, folder.appending(path: "model.safetensors"))
    let weights = try #require(
      VoiceAssets.sources.first { $0.lastPathComponent == "model.safetensors" })
    try markAsBegun(voice, url: oldPin(weights))
    let unrelated = location.appending(path: "Partial-notes.gguf")
    try Data("notes".utf8).write(to: unrelated)
    await LocalModelStore(directory: location).removeUnusedDownloads()
    #expect(ModelFileStamp(old) == nil && ModelFileStamp(voice) == nil)
    #expect(ModelFileStamp(unrelated)?.bytes == 5)

    let kept = await begin(server.url, local)
    try markAsBegun(kept, url: LocalModel.chinda4.url)
    ModelDownload.removeStale(in: location, wanted: [LocalModel.chinda4.url])
    #expect(ModelFileStamp(kept)?.bytes == 200_000)
  }
}

/// A copy that the user made is not Pim's to remove, and neither is a file behind a link.
@Test @MainActor func theCleanUpLooksOnlyWherePimKeepsItsDownloads() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let models = root.appending(path: "models")
  let voice = models.appending(path: "Voice/Lomasub")
  let removed = [models, voice.appending(path: oldRevision)]
  func partialFile(_ folder: URL) -> URL {
    folder.appending(path: folder == models ? "Partial-ChindaMT-4B.gguf" : "Partial-tokenizer.json")
  }
  let kept = [
    models.appending(path: "backup"), voice.appending(path: oldRevision + "/backup"),
    root.appending(path: "elsewhere/Lomasub/" + oldRevision),
  ]
  let linked = root.appending(path: "linked")
  for folder in removed + kept + [linked] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  try body.write(to: partialFile(models))
  try markAsBegun(partialFile(models), url: oldPin(LocalModel.chinda4.url))
  for folder in [removed[1]] + kept {
    try FileManager.default.copyItem(at: partialFile(models), to: partialFile(folder))
    try markAsBegun(partialFile(folder), url: oldPin(VoiceAssets.sources[0]))
  }
  try FileManager.default.createSymbolicLink(
    at: voice.appending(path: "linked"), withDestinationURL: kept[2])
  try FileManager.default.createSymbolicLink(
    at: linked.appending(path: "Voice"), withDestinationURL: root.appending(path: "elsewhere"))
  for folder in [models, linked] {
    await LocalModelStore(directory: folder).removeUnusedDownloads()
  }
  #expect(removed.filter { ModelFileStamp(partialFile($0)) != nil } == [])
  #expect(kept.filter { ModelFileStamp(partialFile($0)) == nil } == [])
}

/// Hugging Face sends every request on to another host, with a link that expires and a tag of its own.
@Test @MainActor func aRedirectKeepsThePlaceInTheModelFile() async throws {
  let storage = try await DownloadServer { index, request in
    guard request.path == "/file?link=\(index)" else { return .init(body: Data(), status: 403) }
    return .init(body: body, etag: "\"storage\"", cut: index == 0 ? 200_000 : nil)
  }
  defer { storage.stop() }
  let port = try #require(storage.url.port)
  try await withServer { index, _ in
    .init(
      body: Data(), etag: "\"front\"", redirect: "http://localhost:\(port)/file?link=\(index)")
  } test: { server, root in
    let store = modelStore(root)
    await store.install(fixture(server.url)).value
    #expect(store.state(of: fixture(server.url)) == .installed)
    #expect(server.requests.map(\.path) == ["/model.gguf", "/model.gguf"])
    #expect(storage.requests.map(\.range) == [nil, "bytes=200000-"])
    #expect(storage.requests.map { $0.headers["if-range"] } == [nil, "\"storage\""])
    #expect(storage.bytesSent == body.count)
  }
}

/// The storage behind Hugging Face ignores If-Range, so only Pim can notice another tag.
@Test(arguments: [1, 3, 4]) @MainActor
func aTagThatChangesForTheSameFileCostsANewStartButNotForEver(changes: Int) async throws {
  try await withServer { index, request in
    // Two requests for each change: the start of the file, then the refused rest.
    var reply = DownloadServer.Reply(
      body: body, etag: "\"\(index)\"", cut: index < changes * 2 ? 200_000 : nil)
    if request.range != nil {
      reply.status = 206
      reply.body = body.suffix(from: 200_000)
      reply.headers["Content-Range"] = "bytes 200000-399999/400000"
    }
    return reply
  } test: { server, root in
    let store = modelStore(root)
    let model = fixture(server.url)
    await store.install(model).value
    let rounds = (0..<changes).flatMap { _ in [nil, "bytes=200000-"] }
    if changes <= 3 {
      #expect(store.state(of: model) == .installed)
      #expect(installed(root) == body)
      #expect(server.requests.map(\.range) == rounds + [nil])
    } else {
      #expect(store.state(of: model) == .failed)
      #expect(store.partialBytes(model) == 200_000)
      #expect(server.requests.map(\.range) == rounds)
    }
  }
}

@Test @MainActor func twoDownloadsNeverWriteTheSamePartialFile() async throws {
  try await withServer { _, _ in
    .init(body: body, pause: .milliseconds(30))
  } test: { server, root in
    let model = fixture(server.url)
    let first = modelStore(root)
    let install = first.install(model)
    try await waitForQuickInput { first.partialBytes(model) >= 50_000 }
    let second = modelStore(root)
    await second.install(model).value
    #expect(second.state(of: model) == .failed)
    await install.value
    #expect(first.state(of: model) == .installed)
  }
}

@Test @MainActor func cancellingASecondDownloadLeavesTheFirstAlone() async throws {
  try await withServer { _, _ in
    .init(body: body, pause: .milliseconds(30))
  } test: { server, root in
    let model = fixture(server.url)
    let first = modelStore(root)
    let install = first.install(model)
    try await waitForQuickInput { first.partialBytes(model) >= 50_000 }
    let second = modelStore(root)
    let other = second.install(model)
    second.cancel(model)
    await other.value
    await #expect(throws: POSIXError.self) {
      try await second.remove(model) { try FileManager.default.removeItem(at: $0) }
    }
    #expect(first.partialBytes(model) >= 50_000)
    await install.value
    #expect(first.state(of: model) == .installed && installed(root) == body)
  }
}

/// URLSession holds on to its delegate for a moment after the end. The lock must not wait for that.
@Test func theNextTransferCanHaveThePartialFileAtOnce() async throws {
  let server = try await DownloadServer { _, _ in .init(body: body.prefix(1000), length: -1) }
  defer { server.stop() }
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  func download() -> ModelDownload {
    ModelDownload(
      url: server.url, bytes: Int64(body.count), destination: root.appending(path: "fixture.gguf"))
  }
  for _ in 0..<40 {
    let first = download()
    _ = try? await first.run { _ in }
    first.release()
    #expect(first.loaded == 1000)
    download().discard()
    #expect(files(root) == [])
  }
}

/// The link leads to the unfinished download of another copy of Pim.
@Test @MainActor func cancellingAModelDoesNotReachThroughALinkedFolder() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let other = root.appending(path: "other")
  try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
  let model = fixture(URL(string: "http://127.0.0.1/model.gguf")!)
  try body.write(to: partialFile(other))
  try markAsBegun(partialFile(other), url: model.url)
  let folder = root.appending(path: "models")
  try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: other)
  let store = modelStore(folder)
  let install = store.install(model)
  store.cancel(model)
  await install.value
  #expect(files(other) == ["Partial-fixture.gguf"])
}

@Test @MainActor func aSecondDownloadCannotChangeTheFileUnderTheFirst() async throws {
  let new = syntheticModel(400_000, seed: 9)
  try await withServer { index, _ in
    if index == 1 { return .init(body: body, delay: .milliseconds(800)) }
    return index == 0
      ? .init(body: body, cut: 200_000) : .init(body: new, etag: "\"v2\"", cut: 200_000)
  } test: { server, root in
    let model = fixture(server.url)
    let first = modelStore(root, silence: 3, outage: .zero)
    await first.install(model).value
    #expect(first.partialBytes(model) == 200_000)
    let install = first.install(model)
    try await waitForQuickInput { server.requests.count == 2 }
    let second = modelStore(root, outage: .zero)
    await second.install(model).value
    #expect(second.state(of: model) == .failed)
    await install.value
    #expect(first.state(of: model) == .installed && installed(root) == body)
    #expect(server.requests.count == 2)
  }
}

@MainActor private func voiceAssets(
  _ root: URL, _ source: URL, free: Int64 = .max,
  trash: @escaping (URL) throws -> Void = { _ in }
) -> VoiceAssets {
  let parts = ["tokenizer.json": syntheticModel(50_000, seed: 3), "model.safetensors": body]
  return VoiceAssets(
    directory: root,
    files: ["tokenizer.json", "model.safetensors"].map {
      VoiceAsset(name: $0, bytes: parts[$0]!.count, sha256: hexDigest(parts[$0]!))
    }, source: source,
    fetch: {
      var download = $0
      download.patience.outage = .zero
      return try await download.run { _ in }
    }, trash: trash, availableCapacity: { _ in free })
}

@Test @MainActor func settingsShowWhatAnUnfinishedDownloadKeeps() throws {
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  turnOn(.ai)
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appending(path: "Partial-ChindaMT-4B.gguf")
  try body.write(to: file)
  let settings = SettingsModel(
    models: LocalModelStore(directory: root),
    voiceAssets: VoiceAssets(directory: root.appending(path: "voice")))
  let kept = ByteCountFormatter.string(fromByteCount: Int64(body.count), countStyle: .file)
  #expect(settings.modelLibraryStatus(.chinda4) == nil && !settings.storage.contains(kept))

  try markAsBegun(file, url: LocalModel.chinda4.url)
  #expect(settings.modelLibraryStatus(.chinda4)?.contains(kept) == true)
  #expect(settings.storage.contains(kept))

  // A damaged model does not hide the unfinished one that was to replace it.
  try Data("GGUF".utf8).write(to: root.appending(path: "ChindaMT-4B.gguf"))
  settings.models.refreshInventory()
  #expect(settings.modelLibraryStatus(.chinda4)?.contains(kept) == true)
  let damaged = ByteCountFormatter.string(fromByteCount: 4, countStyle: .file)
  #expect(settings.modelLibraryStatus(.chinda4)?.contains(damaged) == true)
}

#if arch(arm64)
  @Test @MainActor func voiceDownloadStopsAtItsSize() async throws {
    try await withServer { _, _ in
      .init(body: syntheticModel(900_000), length: -1, pause: .milliseconds(10))
    } test: { server, root in
      let assets = voiceAssets(root, server.url.deletingLastPathComponent())
      await assets.prepare().value
      #expect(assets.status == .failed && server.requests.count == 1)
      #expect(server.bytesSent < 400_000 && files(root) == [])
    }
  }

  @Test(arguments: ["xyz", "ab", nil]) @MainActor
  func onlyAVoiceFileWithTheWrongContentIsRemoved(content: String?) async throws {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let asset = VoiceAsset(name: "tokenizer.json", bytes: 3, sha256: hexDigest(Data("abc".utf8)))
    await confirmation("Fetched the partial voice file") { fetched in
      let assets = VoiceAssets(
        directory: root, files: [asset],
        fetch: { download in
          try Data((content ?? "abc").utf8).write(to: download.partial)
          if content == nil {
            try FileManager.default.setAttributes(
              [.posixPermissions: 0], ofItemAtPath: download.partial.path)
          }
          fetched()
          return download.partial
        }, availableCapacity: { _ in .max })
      await assets.prepare().value
      #expect(assets.status == .failed)
      #expect(files(root) == (content == nil ? ["Partial-tokenizer.json"] : []))
    }
  }

  @Test @MainActor func oneClickRemovesFinishedAndUnfinishedVoiceFiles() async throws {
    try await withServer { index, _ in
      index == 0
        ? .init(body: syntheticModel(50_000, seed: 3)) : .init(body: body, cut: 200_000)
    } test: { server, root in
      let trashed = OSAllocatedUnfairLock(initialState: [String]())
      let assets = voiceAssets(root, server.url.deletingLastPathComponent()) { item in
        trashed.withLock { $0.append(item.lastPathComponent) }
        try FileManager.default.removeItem(at: item)
      }
      await assets.prepare().value
      try #require(files(root) == ["Partial-model.safetensors", "tokenizer.json"])
      try await assets.remove()
      #expect(files(root) == [] && assets.status == .notInstalled)
      #expect(trashed.withLock { $0.count } == 2)
    }
  }

  @Test @MainActor func cancellingTheVoiceFilesDoesNotReachThroughALinkedFolder() async throws {
    try await withServer { index, _ in
      index == 0
        ? .init(body: syntheticModel(50_000, seed: 3))
        : .init(body: body, pause: .milliseconds(100))
    } test: { server, root in
      let source = server.url.deletingLastPathComponent()
      let folder = root.appending(path: "voice")
      let other = root.appending(path: "other")
      try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
      let unfinished = other.appending(path: "Partial-model.safetensors")
      try body.write(to: unfinished)
      try markAsBegun(unfinished, url: source.appending(path: "model.safetensors"))
      let assets = voiceAssets(folder, source)
      let work = assets.prepare()
      try await waitForQuickInput { assets.partialBytes > 60_000 }
      try FileManager.default.moveItem(at: folder, to: root.appending(path: "moved"))
      try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: other)
      assets.cancel()
      await work.value
      #expect(files(other) == ["Partial-model.safetensors"])
    }
  }

  @Test @MainActor func turningDictationOffStopsTheDownloadAndKeepsItsBytes() async throws {
    let restore = preserveDefaults(featureKeys)
    defer { restore() }
    try await withServer { index, _ in
      index == 0
        ? .init(body: syntheticModel(50_000, seed: 3))
        : .init(body: body, pause: .milliseconds(100))
    } test: { server, root in
      let assets = voiceAssets(root, server.url.deletingLastPathComponent())
      let settings = SettingsModel(
        models: LocalModelStore(directory: root.appending(path: "text")), voiceAssets: assets)
      settings.setVoiceEnabled(true)
      #expect(!assets.isBusy && server.requests.isEmpty)
      let work = assets.prepare()
      try await waitForQuickInput { assets.partialBytes > 60_000 }
      settings.setVoiceEnabled(false)
      await work.value
      #expect(!assets.isBusy && assets.status == .notInstalled)
      #expect(assets.partialBytes > 60_000)
      settings.setVoiceEnabled(true)
      #expect(!assets.isBusy && server.requests.count == 2)
    }
  }

  @Test @MainActor func lowSpaceDoesNotHideADamagedVoiceFile() async throws {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try syntheticModel(50_000, seed: 3).write(to: root.appending(path: "tokenizer.json"))
    try Data(body.reversed()).write(to: root.appending(path: "model.safetensors"))
    let assets = voiceAssets(root, URL(filePath: "/nonexistent"), free: 0)
    await #expect(throws: VoiceSpeechError.modelUnavailable) {
      _ = try await assets.verifiedDirectory()
    }
    #expect(assets.status == .failed)
    await assets.prepare().value
    #expect(assets.status == .spaceNeeded)
    let retry = assets.prepare()
    assets.cancel()
    await retry.value
    #expect(assets.status == .failed && !assets.beginUse())
  }

  @Test @MainActor func voiceDownloadContinuesCancelsAndRemovesLikeAModel() async throws {
    try await withServer { index, request in
      let tokenizer = request.path == "/tokenizer.json"
      return .init(
        body: tokenizer ? syntheticModel(50_000, seed: 3) : body,
        cut: !tokenizer && index < 4 ? 200_000 : nil,
        pause: index == 4 ? .milliseconds(50) : .zero)
    } test: { server, root in
      let source = server.url.deletingLastPathComponent()
      let first = voiceAssets(root, source)
      await first.prepare().value
      #expect(first.status == .failed && first.partialBytes == 200_000)
      #expect(first.installedBytes == 250_000)

      // Low space is named, and the voice files get the same check.
      let full = voiceAssets(root, source, free: 100_000)
      #expect(full.status == .notInstalled && full.partialBytes == 200_000)
      await full.prepare().value
      full.refresh()
      #expect(full.status == .spaceNeeded && server.requests.count == 2)

      let trashed = try makeTemporaryDirectory()
      defer { try? FileManager.default.removeItem(at: trashed) }
      let removing = voiceAssets(root, source) {
        let folder = $0.lastPathComponent.hasPrefix(".pim-trash-")
        try FileManager.default.moveItem(
          at: $0, to: trashed.appending(path: folder ? "files" : $0.lastPathComponent))
      }
      // A damaged file stays, but it does not hold back the unfinished one.
      let tokenizer = root.appending(path: "tokenizer.json")
      let good = try Data(contentsOf: tokenizer)
      try Data(good.reversed()).write(to: tokenizer)
      await #expect(throws: VoiceSpeechError.modelUnavailable) { try await removing.remove() }
      #expect(removing.partialBytes == 0 && files(trashed) == ["Partial-model.safetensors"])
      try good.write(to: tokenizer)
      try await removing.remove()
      #expect(removing.installedBytes == 0 && removing.status == .notInstalled)
      #expect(files(trashed.appending(path: "files")) == ["tokenizer.json"])

      let again = voiceAssets(root, source)
      await again.prepare().value
      #expect(again.status == .failed && again.partialBytes == 200_000)
      let resumed = again.prepare()
      try await waitForQuickInput { again.partialBytes > 200_000 }
      #expect(server.requests.last?.range == "bytes=200000-")
      // The size on disk is only true while nothing is added to it.
      let settings = SettingsModel(
        models: LocalModelStore(directory: root.appending(path: "text")), voiceAssets: again)
      let onDisk = Localized("มีไฟล์บางส่วน", "of assets on disk").s
      #expect(settings.lomasubItem.detail?.contains(onDisk) == false)
      again.cancel()
      await resumed.value
      #expect(settings.lomasubItem.detail?.contains(onDisk) == true)
      #expect(again.partialBytes == 0 && again.installedBytes == 50_000)

      await again.prepare().value
      #expect(again.status == .ready && again.installedBytes == 450_000)
      #expect(files(root) == ["model.safetensors", "tokenizer.json"])
    }
  }
#endif

private let oldRevision = String(repeating: "1", count: 40)

private func oldPin(_ url: URL) -> URL {
  url.deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: oldRevision).appending(path: url.lastPathComponent)
}

@Test @MainActor func onlyExactObsoleteModelPathsAreSwept() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let voice = root.appending(path: "Voice/Lomasub")
  let old = oldPin(VoiceAssets.sources[0])
  let paths = [
    ("Partial-ChindaMT-4B copy.gguf", oldPin(LocalModel.chinda4.url)),
    ("Partial-ChindaMT-4B.gguf", old),
    ("Voice/Lomasub/backup/Partial-tokenizer.json", old),
    ("Voice/Lomasub/\(oldRevision)/Partial-model.safetensors", old),
    ("Voice/Lomasub/\(String(repeating: "2", count: 40))/Partial-tokenizer.json", old),
  ]
  for (path, tag) in paths {
    let file = root.appending(path: path)
    try ModelFileStamp.createDirectory(file.deletingLastPathComponent())
    try body.write(to: file)
    try markAsBegun(file, url: tag)
  }
  let stale = voice.appending(path: "\(oldRevision)/Partial-tokenizer.json")
  try body.write(to: stale)
  try markAsBegun(stale, url: old)
  await LocalModelStore(directory: root).removeUnusedDownloads()
  for (path, _) in paths {
    #expect(ModelFileStamp(root.appending(path: path))?.bytes == Int64(body.count), "\(path)")
  }
  #expect(ModelFileStamp(stale) == nil)
}

@Test @MainActor func publicationRetiresThePartialMark() async throws {
  try await withServer { _, _ in
    .init(body: body)
  } test: { server, root in
    await modelStore(root).install(fixture(server.url)).value
    #expect(installed(root) == body)
    let model = root.appending(path: "fixture.gguf")
    #expect(getxattr(model.path, "dev.earthknow.TypingAssistant.download", nil, 0, 0, 0) == -1)
  }
}

@Test(arguments: [false, true]) @MainActor
func anotherDownloadsTagProtectsItsBytes(cancel: Bool) async throws {
  try await withServer { _, _ in
    .init(body: body)
  } test: { server, root in
    let url = root.appending(path: "model.safetensors")
    let transfer = ModelDownload(url: server.url, bytes: Int64(body.count), destination: url)
    defer { transfer.release() }
    let data = Data("unfinished tokenizer".utf8)
    try data.write(to: transfer.partial)
    try markAsBegun(transfer.partial, url: server.url.appending(path: "tokenizer.json"))
    if cancel {
      transfer.discard()
      #expect((try? Data(contentsOf: transfer.partial)) == data)
    } else {
      _ = try await transfer.run { _ in }
      let preserved = files(root)?.filter { $0.hasPrefix("Preserved-") }
      let name = try #require(preserved?.first)
      #expect(try Data(contentsOf: root.appending(path: name)) == data)
      #expect(try Data(contentsOf: transfer.partial) == body)
    }
  }
}

@Test(arguments: [false, true]) @MainActor
func aReplacedParentStopsVoiceRepairBeforeFetch(link: Bool) async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let dir = root.appending(path: "voice")
  let other = root.appending(path: "other")
  try ModelFileStamp.createDirectory(dir)
  try ModelFileStamp.createDirectory(other)
  try Data("bad".utf8).write(to: dir.appending(path: "tokenizer.json"))
  let fetched = OSAllocatedUnfairLock(initialState: false)
  let voice = VoiceAssets(
    directory: dir,
    files: [.init(name: "tokenizer.json", bytes: 3, sha256: hexDigest(Data("abc".utf8)))],
    source: URL(string: "http://127.0.0.1/")!,
    fetch: { _ in
      fetched.withLock { $0 = true }
      throw POSIXError(.EIO)
    },
    availableCapacity: { _ in
      let fm = FileManager.default
      try fm.moveItem(at: dir, to: root.appending(path: "old"))
      if link {
        try fm.createSymbolicLink(at: dir, withDestinationURL: other)
      } else {
        try fm.moveItem(at: other, to: dir)
      }
      return .max
    })
  await voice.prepare().value
  #expect(voice.status == .failed && !fetched.withLock { $0 })
  #expect(files(root.appending(path: "old")) == ["tokenizer.json"])
}

@Test(arguments: [false, true]) @MainActor
func aReplacedParentCannotBeClaimed(link: Bool) async throws {
  try await withServer { _, _ in
    .init(body: body)
  } test: { server, root in
    let dir = root.appending(path: "models")
    let other = root.appending(path: "other")
    try ModelFileStamp.createDirectory(dir)
    try ModelFileStamp.createDirectory(other)
    let transfer = ModelDownload(
      url: server.url, bytes: Int64(body.count), destination: dir.appending(path: "fixture.gguf"))
    defer { transfer.release() }
    let fm = FileManager.default
    try fm.moveItem(at: dir, to: root.appending(path: "old"))
    if link {
      try fm.createSymbolicLink(at: dir, withDestinationURL: other)
    } else {
      try fm.moveItem(at: other, to: dir)
    }
    try Data("keep".utf8).write(to: transfer.partial)
    await #expect(throws: (any Error).self) { try await transfer.run { _ in } }
    #expect(server.requests.isEmpty && files(dir) == ["Partial-fixture.gguf"])
    #expect(try Data(contentsOf: transfer.partial) == Data("keep".utf8))
  }
}

@Test(arguments: [true, false]) @MainActor
func headersAloneNeverReplaceTheSavedBytes(knownLength: Bool) async throws {
  try await withServer { index, _ in
    switch index {
    case 0: .init(body: body, cut: 200_000)
    case 1:
      .init(
        body: body.suffix(from: 200_000), status: 206, etag: "\"v2\"",
        headers: ["Content-Range": "bytes 200000-399999/400000"])
    default:
      .init(body: body, status: 200, etag: "\"v2\"", length: knownLength ? body.count : -1, cut: 0)
    }
  } test: { server, root in
    let store = modelStore(root, outage: .seconds(2))
    let model = fixture(server.url)
    await store.install(model).value
    #expect(server.requests.count >= 3 && server.requests[2].range == nil)
    #expect(store.state(of: model) == .failed && store.partialBytes(model) == 200_000)
    #expect(etag(of: partialFile(root)) == "\"v1\"")
    let saved = try Data(contentsOf: partialFile(root))
    #expect(saved == body.prefix(200_000))
  }
}

@Test @MainActor func retryLeavesAnUnreadableDownloadAtItsOriginalPath() async throws {
  try await withServer { _, _ in
    .init(body: body)
  } test: { server, root in
    let file = partialFile(root)
    try body.write(to: file)
    try markAsBegun(file, url: server.url)
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    let stamp = ModelFileStamp(file)
    let store = modelStore(root)
    let model = fixture(server.url)
    await store.install(model).value
    #expect(store.state(of: model) == .failed && ModelFileStamp(file) == stamp)
    #expect(server.requests.isEmpty && files(root) == ["Partial-fixture.gguf"])
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    await store.install(model).value
    #expect(installed(root) == body && server.requests.isEmpty)
  }
}

@Test @MainActor func anUnreadableTagCannotTurnAFileIntoAFreshDownload() async throws {
  try await withServer { _, _ in
    .init(body: body)
  } test: { server, root in
    let file = partialFile(root)
    try body.write(to: file)
    let value = Data(repeating: 65, count: 4097)
    let marked = value.withUnsafeBytes {
      setxattr(file.path, "dev.earthknow.TypingAssistant.download", $0.baseAddress, $0.count, 0, 0)
    }
    try #require(marked == 0)
    let stamp = ModelFileStamp(file)
    await modelStore(root).install(fixture(server.url)).value
    #expect(ModelFileStamp(file) == stamp && server.requests.isEmpty)
  }
}

@Test func aShortHeaderReadIsNotProofOfWrongContent() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = partialFile(root)
  let data = Data("GG".utf8)
  try data.write(to: file)
  let stamp = try #require(ModelFileStamp(file))
  await #expect(throws: POSIXError.self) {
    try await stamp.verify(
      file, sha256: hexDigest(data), header: Data("GGUF".utf8), failure: POSIXError(.EIO))
  }
}

#if arch(arm64)
  @Test @MainActor func replacingTheVoiceFolderDuringVerificationNeverStartsARepair() async throws {
    let fm = FileManager.default
    let root = try makeTemporaryDirectory()
    defer { try? fm.removeItem(at: root) }
    let folder = root.appending(path: "voice")
    let next = root.appending(path: "next")
    try ModelFileStamp.createDirectory(folder)
    try ModelFileStamp.createDirectory(next)
    let name = "model.safetensors"
    let file = folder.appending(path: name)
    try body.write(to: file)
    // Keep the file identity unchanged so only the check of the parent can stop a repair.
    try fm.linkItem(at: file, to: next.appending(path: name))
    let before = try #require(ModelFileStamp(file))
    let parent = try #require(ModelFileStamp.DirectoryID(folder))
    let fetched = OSAllocatedUnfairLock(initialState: false)
    let assets = VoiceAssets(
      directory: folder,
      files: [.init(name: name, bytes: body.count, sha256: hexDigest(Data("other".utf8)))],
      fetch: { _ in
        fetched.withLock { $0 = true }
        throw POSIXError(.EIO)
      })
    // The repair's first suspension on MainActor is the check of the existing file.
    let repair = assets.prepare()
    let swap = Task { @MainActor in
      try fm.moveItem(at: folder, to: root.appending(path: "original"))
      try fm.moveItem(at: next, to: folder)
    }
    await repair.value
    try await swap.value
    #expect(ModelFileStamp.DirectoryID(folder) != parent && ModelFileStamp(file) == before)
    #expect(!fetched.withLock { $0 } && assets.status == .failed)
  }
#endif
