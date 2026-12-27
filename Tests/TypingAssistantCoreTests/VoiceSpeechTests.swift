import AVFoundation
import Foundation
import Testing

@testable import TypingAssistant

@Test @MainActor func voiceRejectsWrongTokenizerBeforeLoadingWeights() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let tokenizer = VoiceAsset(
    name: "tokenizer.json", bytes: 3,
    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  await confirmation("Fetched the wrong tokenizer") { fetched in
    let assets = VoiceAssets(
      directory: root, files: [tokenizer],
      fetch: { _ in
        let temp = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("bad".utf8).write(to: temp)
        fetched()
        return temp
      }, availableCapacity: { _ in .max })
    #expect(assets.status == .notInstalled)
    await assets.prepare().value
    #expect(assets.status == .failed)
    await #expect(throws: VoiceSpeechError.modelUnavailable) {
      try await assets.verifiedDirectory()
    }
  }
}

/// The signed worker is an external executable. This stand-in consumes the same
/// framed audio and returns deterministic transcripts without a GPU or real model.
@MainActor private func testVoice(_ root: URL, replies: [String]) throws -> LomasubVoice {
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  try Data("abc".utf8).write(to: root.appending(path: "model.safetensors"))
  let asset = VoiceAsset(
    name: "model.safetensors", bytes: 3,
    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  let helper = root.appending(path: "speech-worker")
  let encoded = String(decoding: try JSONEncoder().encode(replies), as: UTF8.self)
  let script = """
    #!/usr/bin/python3
    import struct, sys
    source, output = sys.stdin.buffer, sys.stdout.buffer
    output.write(b"PIM1")
    output.flush()
    for text in \(encoded):
        packet = source.read(4)
        if not packet:
            break
        count, = struct.unpack("<I", packet)
        assert 0 < count <= 320000 and len(source.read(count * 4)) == count * 4
        payload = text.encode()
        output.write(struct.pack("<I", len(payload)) + payload)
        output.flush()
    """
  try Data(script.utf8).write(to: helper)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
  return LomasubVoice(assets: VoiceAssets(directory: root, files: [asset]), helper: helper)
}

@Test @MainActor func voiceKeepsAudioWhileLoadingAndFinalizesOnce() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let speech = try testVoice(root, replies: ["ส่ง PDF ก่อน 10:30 น."])
  defer { speech.cancel() }
  var events: [VoiceSpeechEvent] = []
  speech.start { events.append($0) }
  speech.append([Float](repeating: 0.1, count: 12_000))
  speech.finish()
  let deadline = ContinuousClock.now.advanced(by: .seconds(5))
  while events.count < 2 && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(events == [.ready, .final("ส่ง PDF ก่อน 10:30 น.")])
}

@Test @MainActor func voiceStreamsCorrectionsAndKeepsStableTextWhenTheLastFrameIsNoise()
  async throws
{
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let speech = try testVoice(root, replies: ["พรุ่งนี้ กูเกิล", "พรุ่งนี้ Google Meet", ""])
  defer { speech.cancel() }
  var events: [VoiceSpeechEvent] = []
  speech.start { events.append($0) }
  for target in 2...3 {
    speech.append([Float](repeating: 0.1, count: 8000))
    for _ in 0..<200 where events.count < target {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(events.count == target)
  }
  speech.append([Float](repeating: 0.01, count: 3200))
  speech.finish()
  for _ in 0..<200 where events.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
  #expect(
    events == [
      .ready, .partial("พรุ่งนี้ กูเกิล"), .partial("พรุ่งนี้ Google Meet"), .final("พรุ่งนี้ Google Meet"),
    ])
}

@Test @MainActor func voiceContinuousSpeechSpanningTwoMinutesRetainsMixedLanguageJoins()
  async throws
{
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let speech = try testVoice(
    root,
    replies: [
      "พรุ่งนี้ นัด", "นัด Google", "Google Meet", "Meet ตอน", "ตอน 10:30",
      "10:30 น.", "น. ส่ง", "ส่ง PDF", "PDF ให้ด้วย",
    ])
  defer { speech.cancel() }
  var events: [VoiceSpeechEvent] = []
  speech.start { events.append($0) }
  speech.append([Float](repeating: 0.2, count: 120 * 16_000))
  speech.finish()
  for _ in 0..<300 where events.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
  #expect(events == [.ready, .final("พรุ่งนี้ นัด Google Meet ตอน 10:30 น. ส่ง PDF ให้ด้วย")])
}

@Test(arguments: [false, true]) @MainActor
func voiceRejectedShorterSegmentDoesNotReplayThePreviousTail(moreSpeech: Bool) async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let speech = try testVoice(root, replies: ["เริ่ม ส่ง PDF", "", moreSpeech ? "ให้ทีม" : "ส่ง PDF"])
  defer { speech.cancel() }
  var events: [VoiceSpeechEvent] = []
  speech.start { events.append($0) }
  let first = [Float](repeating: 0.2, count: 8 * 16_000)
  let pause = [Float](repeating: 0, count: 8_000)
  let tail = [Float](repeating: 0.2, count: 22_400)
  speech.append(first + pause + tail)
  for _ in 0..<200 where events.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
  try #require(events.last == .partial("เริ่ม ส่ง PDF"))
  speech.append(
    moreSpeech ? Array(repeating: 0.2, count: 8_000) : Array(repeating: 0, count: 1_600))
  speech.finish()
  for _ in 0..<200 where events.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
  #expect(events.last == .final(moreSpeech ? "เริ่ม ส่ง PDF ให้ทีม" : "เริ่ม ส่ง PDF"))
}

@Test @MainActor func voicePauseCommitsTextAndKeepsDeliberatelyRepeatedWords() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let speech = try testVoice(root, replies: ["ย้ำ PDF", "PDF ส่งก่อน 16:30"])
  defer { speech.cancel() }
  var events: [VoiceSpeechEvent] = []
  speech.start { events.append($0) }
  speech.append([Float](repeating: 0.2, count: 10 * 16_000) + [Float](repeating: 0, count: 16_000))
  for _ in 0..<200 where events.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
  speech.append([Float](repeating: 0.2, count: 2 * 16_000))
  speech.finish()
  for _ in 0..<200 where events.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
  #expect(events == [.ready, .partial("ย้ำ PDF"), .final("ย้ำ PDF PDF ส่งก่อน 16:30")])
}

@Test @MainActor func voiceAssetVerificationSurvivesRestartAndRejectsLaterTampering() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let tokenizer = VoiceAsset(
    name: "tokenizer.json", bytes: 3,
    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  let assets = VoiceAssets(directory: root, files: [tokenizer]) { _ in
    let temp = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try Data("abc".utf8).write(to: temp)
    return temp
  }
  await assets.prepare().value
  try #require(assets.status == .ready)
  let reopened = VoiceAssets(directory: root, files: [tokenizer])
  let verified = try await reopened.verifiedDirectory()
  try Data("xyz".utf8).write(to: verified.appending(path: tokenizer.name))
  await #expect(throws: VoiceSpeechError.modelUnavailable) {
    try await reopened.verifiedDirectory()
  }
  reopened.refresh()
  #expect(reopened.status == .failed)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PIM_LOMASUB_HELPER"] != nil))
@MainActor func voiceInstallsAndRunsTheNativeLomasubModel() async throws {
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["PIM_LOMASUB_HELPER"]))
  let fixture = URL(fileURLWithPath: try #require(env["PIM_LOMASUB_DATA"]))
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  // Stage the actual pinned files as a download into an empty installation.
  let assets = VoiceAssets(directory: root) { source in
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.copyItem(
      at: fixture.appending(path: "hf").appending(path: source.url.lastPathComponent), to: file)
    return file
  }
  await assets.prepare().value
  try #require(assets.status == .ready)
  let speech = LomasubVoice(assets: VoiceAssets(directory: root), helper: helper)
  defer { speech.cancel() }
  let file = try AVAudioFile(forReading: fixture.appending(path: "trim1.wav"))
  let buffer = try #require(
    AVAudioPCMBuffer(
      pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
  try file.read(into: buffer)
  let data = try #require(buffer.floatChannelData?[0])
  let frames = Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
  var events: [VoiceSpeechEvent] = []
  speech.start { events.append($0) }
  speech.append(Array(frames.prefix(64_000)))
  for _ in 0..<300 where events.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
  try #require(events.first == .ready)
  guard case .partial = events.last else {
    Issue.record("Missing live result")
    return
  }
  speech.append(Array(frames.dropFirst(64_000)))
  speech.finish()
  for _ in 0..<300 where events.count < 3 { try await Task.sleep(for: .milliseconds(50)) }
  #expect(events.last == .final("รบกวนเช็ก API เวอร์ชัน 2.3 แล้วส่งไฟล์ PDF ให้ทีมทางอีเมลก่อน 5 โมงเย็นครับ"))
}

@Test @MainActor func voiceStalledWorkerFailsWithoutStreamingLateResults() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let worker = root.appending(path: "stalled")
  try Data("#!/bin/sh\nexec /bin/sleep 45\n".utf8).write(to: worker)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
  let speech = LomasubVoice(
    assets: VoiceAssets(directory: root, files: []), helper: worker, timeout: .milliseconds(250))
  defer { speech.cancel() }
  var events: [VoiceSpeechEvent] = []
  speech.start { events.append($0) }
  for _ in 0..<100 where events.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
  speech.finish()
  #expect(events == [.failure(.recognitionFailed)])
}

@Test @MainActor func voiceRejectsAnAccidentalShortTapBeforeDecoding() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let speech = try testVoice(root, replies: ["unwanted speech"])
  defer { speech.cancel() }
  var events: [VoiceSpeechEvent] = []
  speech.start { events.append($0) }
  speech.append([Float](repeating: 0.2, count: 1600))
  speech.finish()
  for _ in 0..<200 where events.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
  #expect(events == [.ready, .final("")])
}

@Test @MainActor func voiceRemovalPreservesAllFilesAndTheSelectionWhenAnyMemberIsUnverified()
  async throws
{
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let restore = preserveDefaults(["voice"])
  defer { restore() }
  var preferences = VoicePreferences()
  preferences.engine = .lomasub
  Preferences.setVoice(preferences)
  let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  let tokenizer = VoiceAsset(name: "tokenizer.json", bytes: 3, sha256: digest)
  let weights = VoiceAsset(name: "model.safetensors", bytes: 3, sha256: digest)
  try Data("abc".utf8).write(to: root.appending(path: tokenizer.name))
  try Data("xyz".utf8).write(to: root.appending(path: weights.name))
  let assets = VoiceAssets(directory: root, files: [tokenizer, weights])
  let settings = SettingsModel(
    models: LocalModelStore(directory: root.appending(path: "text")), voiceAssets: assets)

  await settings.removeVoiceAssets()
  #expect(Preferences.voice().engine == .lomasub)
  #expect(try Data(contentsOf: root.appending(path: tokenizer.name)) == Data("abc".utf8))
  #expect(try Data(contentsOf: root.appending(path: weights.name)) == Data("xyz".utf8))
}

@Test @MainActor func voiceRetryRecoversATruncatedDownloadAndPreservesTheOldBytes() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let asset = VoiceAsset(
    name: "model.safetensors", bytes: 3,
    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  let partial = Data("xy".utf8)
  try partial.write(to: root.appending(path: asset.name))
  let assets = VoiceAssets(directory: root, files: [asset]) { _ in
    let file = root.appending(path: UUID().uuidString)
    try Data("abc".utf8).write(to: file)
    return file
  }
  #expect(assets.installedBytes == 2)
  await assets.prepare().value
  try #require(assets.status == .ready)
  let verified = try await assets.verifiedDirectory()
  #expect(try Data(contentsOf: verified.appending(path: asset.name)) == Data("abc".utf8))
  let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
  #expect(files.contains { (try? Data(contentsOf: $0)) == partial })
}

@Test @MainActor func localModelsTrashesOnlyIdleVoiceAssetsThenSwitchesSelectedEngine() async throws
{
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let restore = preserveDefaults(["voice"])
  defer { restore() }
  var preferences = VoicePreferences()
  preferences.engine = .lomasub
  Preferences.setVoice(preferences)
  let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  let tokenizer = VoiceAsset(name: "tokenizer.json", bytes: 3, sha256: digest)
  let weights = VoiceAsset(name: "model.safetensors", bytes: 3, sha256: digest)
  let unrelated = root.appending(path: "notes.txt")
  try Data("preserve".utf8).write(to: unrelated)
  for file in [tokenizer, weights] {
    try Data("abc".utf8).write(to: root.appending(path: file.name))
  }
  let assets = VoiceAssets(directory: root, files: [tokenizer, weights])
  let settings = SettingsModel(
    models: LocalModelStore(directory: root.appending(path: "text")), voiceAssets: assets)
  #expect(assets.installedBytes == 6)
  #expect(assets.beginUse())
  await settings.removeVoiceAssets()
  #expect(assets.installedBytes == 6 && Preferences.voice().engine == .lomasub)
  assets.endUse()

  // A cancelled or failed download may leave a complete member of the pinned manifest.
  let partial = VoiceAssets(
    directory: root,
    files: [
      tokenizer, weights, VoiceAsset(name: "optional.json", bytes: 3, sha256: digest),
    ],
    trash: { try FileManager.default.moveItem(at: $0, to: root.appending(path: "trashed")) })
  let recovered = SettingsModel(
    models: LocalModelStore(directory: root.appending(path: "text")), voiceAssets: partial)
  #expect(partial.status == .notInstalled && partial.installedBytes == 6)
  // A language change can replace the window before the previous removal completes.
  let replacement = SettingsModel(models: recovered.models, voiceAssets: partial)
  replacement.restoreNavigation(from: recovered)
  replacement.editVoice { $0.microphoneID = "new-input" }
  await recovered.removeVoiceAssets()
  #expect(partial.installedBytes == 0 && Preferences.voice().engine == .apple)
  #expect(Preferences.voice().microphoneID == "new-input")
  #expect(replacement.voice == Preferences.voice())
  replacement.editVoice { $0.enabled.toggle() }
  #expect(Preferences.voice().enabled && Preferences.voice().engine == .apple)
  #expect(try Data(contentsOf: unrelated) == Data("preserve".utf8))
}

#if arch(arm64)
  @Test @MainActor func cancelledVoiceRepairKeepsANewlyDetectedDigestFailure() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let tokenizer = VoiceAsset(name: "tokenizer.json", bytes: 3, sha256: digest)
    let weights = VoiceAsset(name: "model.safetensors", bytes: 3, sha256: digest)
    let corrupt = root.appending(path: weights.name)
    try Data("xyz".utf8).write(to: corrupt)
    let assets = VoiceAssets(directory: root, files: [tokenizer, weights]) { source in
      if source.url.lastPathComponent == weights.name {
        withUnsafeCurrentTask { $0?.cancel() }
        throw CancellationError()
      }
      let temp = root.appending(path: UUID().uuidString)
      try Data("abc".utf8).write(to: temp)
      return temp
    }
    try #require(assets.status == .notInstalled)
    let repair = assets.prepare()
    await repair.value
    try #require(repair.isCancelled)
    assets.refresh()
    #expect(assets.status == .failed)
    #expect(!assets.beginUse())
    #expect(try Data(contentsOf: corrupt) == Data("xyz".utf8))
    #expect(try Data(contentsOf: root.appending(path: tokenizer.name)) == Data("abc".utf8))
  }
#endif

@Test(arguments: [false, true], [VoiceEngine.apple, .lomasub]) @MainActor
func pendingRemovalPreventsNewLomasubSelectionsAfterASettingsRebuild(
  denied: Bool, engine: VoiceEngine
) async throws {
  let restore = preserveDefaults(["voice"])
  defer { restore() }
  var initial = VoicePreferences()
  initial.engine = engine
  Preferences.setVoice(initial)
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = VoiceAsset(
    name: "tokenizer.json", bytes: 3,
    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  try Data("abc".utf8).write(to: root.appending(path: file.name))
  let assets = VoiceAssets(
    directory: root, files: [file],
    trash: { path in
      if denied { throw CocoaError(.fileWriteNoPermission) }
      try FileManager.default.moveItem(at: path, to: root.appending(path: "moved"))
    })
  let store = LocalModelStore(directory: root.appending(path: "text"))
  let first = SettingsModel(models: store, voiceAssets: assets)
  let removal = Task { await first.removeVoiceAssets() }
  defer { removal.cancel() }
  while !assets.isBusy && assets.hasStoredFiles && !first.voiceRemovalFailed { await Task.yield() }
  try #require(assets.isBusy)
  let rebuilt = SettingsModel(models: store, voiceAssets: assets)
  rebuilt.restoreNavigation(from: first)
  rebuilt.editVoice { $0.microphoneID = "input" }
  #expect(rebuilt.voice.engine == engine)
  rebuilt.editVoice { $0.engine = .apple }
  #expect(Preferences.voice().engine == .apple)
  rebuilt.editVoice { $0.engine = .lomasub }
  #expect(Preferences.voice().engine == .apple && rebuilt.voice.engine == .apple)
  rebuilt.editVoice { $0.microphoneID = "new-input" }
  await removal.value
  #expect(rebuilt.voice.engine == .apple && rebuilt.voice.microphoneID == "new-input")
  #expect(rebuilt.voiceRemovalFailed == denied)
  #expect(assets.hasStoredFiles == denied)
  rebuilt.editVoice { $0.engine = .lomasub }
  #expect(Preferences.voice().engine == .lomasub && rebuilt.voice.engine == .lomasub)
}

@Test @MainActor func voiceRemovalWarningTracksRepairedAssetsAcrossSettingsRebuilds() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let restore = preserveDefaults(["voice"])
  defer { restore() }
  var preferences = VoicePreferences()
  preferences.engine = .lomasub
  Preferences.setVoice(preferences)
  let file = VoiceAsset(
    name: "model.safetensors", bytes: 3,
    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  try Data("xy".utf8).write(to: root.appending(path: file.name))
  let assets = VoiceAssets(
    directory: root, files: [file],
    fetch: { _ in
      let temp = root.appending(path: UUID().uuidString)
      try Data("abc".utf8).write(to: temp)
      return temp
    },
    trash: { _ in throw CocoaError(.fileWriteNoPermission) })
  let store = LocalModelStore(directory: root.appending(path: "text"))
  let settings = SettingsModel(models: store, voiceAssets: assets)
  await settings.removeVoiceAssets()
  try #require(settings.voiceRemovalFailed)
  let rebuilt = SettingsModel(models: store, voiceAssets: assets)
  rebuilt.restoreNavigation(from: settings)
  #expect(rebuilt.voiceRemovalFailed)
  await assets.prepare().value
  assets.refresh()
  try #require(assets.status == .ready)
  let clean = SettingsModel(models: store, voiceAssets: assets)
  #expect(!rebuilt.voiceRemovalFailed)
  #expect(rebuilt.lomasubItem.detail == clean.lomasubItem.detail)

  await rebuilt.removeVoiceAssets()
  assets.refresh()
  let final = SettingsModel(models: store, voiceAssets: assets)
  final.restoreNavigation(from: rebuilt)
  #expect(final.voiceRemovalFailed && final.lomasubItem.detail != clean.lomasubItem.detail)
  #expect(assets.installedBytes == 3 && final.voice.engine == .lomasub)
}
