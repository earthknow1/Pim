import AVFoundation
import Testing

@testable import TypingAssistant

extension AsyncThrowingStream.Continuation where Element == VoiceAudioChunk {
  @discardableResult func yield(_ samples: [Float]) -> YieldResult {
    let time = CMTimeRange(start: CMClockGetTime(CMClockGetHostTimeClock()), duration: .zero)
    return yield(VoiceAudioChunk(time: time, samples: samples))
  }
}

@Test(arguments: [false, true])
func voiceCaptureRechecksCancellationAfterPreparation(cancel: Bool) async {
  let queue = DispatchQueue(label: "voice.capture.test")
  let events = AsyncStream<String>.makeStream()
  let recording = VoiceCapture.recording(
    on: queue,
    prepare: { sink in
      events.continuation.yield("prepare")
      if cancel { sink.finish() }
    },
    start: { events.continuation.yield("start") },
    stop: { events.continuation.finish() })
  var observed: [String] = []
  for await event in events.stream {
    observed.append(event)
    if event == "start" { recording.continuation.finish() }
  }
  #expect(observed == (cancel ? ["prepare"] : ["prepare", "start"]))
}

@Test func voiceEditTrimsOnlyPreEditFramesFromAnOverlappingBuffer() {
  let time = CMTimeRange(start: .zero, duration: CMTime(value: 4, timescale: 16_000))
  let chunk = VoiceAudioChunk(time: time, samples: [1, 2, 3, 4])
  #expect(chunk.samples(since: .zero) == [1, 2, 3, 4])
  #expect(chunk.samples(since: CMTime(value: 3, timescale: 32_000)) == [3, 4])
  #expect(chunk.samples(since: time.end).isEmpty)
}

@Test(
  .enabled(if: ProcessInfo.processInfo.environment["PIM_APPLE_VOICE_FIXTURE"] != nil),
  arguments: [false, true])
@MainActor func appleVoiceTranscribesLocalThaiAudio(releaseWithQueuedAudio: Bool) async throws {
  guard #available(macOS 26, *) else { return }
  let path = try #require(ProcessInfo.processInfo.environment["PIM_APPLE_VOICE_FIXTURE"])
  let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
  try #require(
    file.processingFormat.sampleRate == 16_000 && file.processingFormat.channelCount == 1)
  let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3200))
  let source = VoiceSpeechSession.Audio.makeStream()
  let apple = VoiceSpeechSession { _ in source }
  var settings = VoicePreferences()
  settings.enabled = true
  settings.language = .thai
  var events: [VoiceSpeechEvent] = []
  apple.start(settings) { events.append($0) }
  defer { apple.cancel() }
  if releaseWithQueuedAudio {
    for _ in 0..<150 where events.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    try #require(events.first == .ready)
  }
  while file.framePosition < file.length {
    try file.read(into: buffer)
    let data = try #require(buffer.floatChannelData?[0])
    source.continuation.yield(
      Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))))
  }
  if releaseWithQueuedAudio {
    apple.finish()
    guard case .terminated = source.continuation.yield([0]) else {
      Issue.record("Capture remained open after release")
      return
    }
  } else {
    source.continuation.finish()
  }
  for _ in 0..<150 {
    if case .final(let result) = events.last {
      #expect(result.contains("ประชุม"))
      #expect(events.first == .ready)
      return
    }
    if case .failure(let error) = events.last { throw error }
    try await Task.sleep(for: .milliseconds(100))
  }
  Issue.record("Apple Speech timed out")
}

@Test @MainActor func voiceMicrophoneSelectionNeverFallsBackFromAnExplicitDevice() {
  let devices = VoiceSpeechSession.microphones()
  #expect(devices.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty })
  #expect(Set(devices.map(\.id)).count == devices.count)
  #expect(VoiceCapture.device(id: "disconnected-microphone") == nil)
  #expect(VoiceCapture.device(id: nil)?.uniqueID == AVCaptureDevice.default(for: .audio)?.uniqueID)
  for device in devices {
    #expect(VoiceCapture.device(id: device.id)?.uniqueID == device.id)
  }
}

@Test @MainActor func voiceDoesNotListenWithoutPermissionOrAfterRelease() async throws {
  var ids: [String?] = []
  var events: [VoiceSpeechEvent] = []
  let session = VoiceSpeechSession { id in
    ids.append(id)
    throw VoiceSpeechError.microphonePermission
  }
  var settings = VoicePreferences()
  settings.enabled = true
  settings.microphoneID = "chosen"
  session.start(settings) { events.append($0) }
  for _ in 0..<80 where events.isEmpty { await Task.yield() }
  #expect(ids == ["chosen"])
  #expect(events == [.failure(.microphonePermission)])
  session.start(settings) { events.append($0) }
  session.cancel()
  await Task.yield()
  #expect(ids == ["chosen"])
  #expect(events.count == 1)
}

@Test @MainActor func voiceDoesNotOpenMicrophoneWhenLomasubIsNotPrepared() async throws {
  let assets = VoiceAssets(
    directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
  var events: [VoiceSpeechEvent] = []
  let session = VoiceSpeechSession(assets: assets) { _ in
    Issue.record("Microphone opened without a local model")
    throw VoiceSpeechError.microphonePermission
  }
  var settings = VoicePreferences()
  settings.enabled = true
  settings.engine = .lomasub
  session.start(settings) { events.append($0) }
  for _ in 0..<80 where events.isEmpty { await Task.yield() }
  #expect(events == [.failure(.modelUnavailable)])
}

@Test @MainActor func releasingBeforeCaptureStartsDiscardsThePendingMicrophoneGrant() async {
  var events: [VoiceSpeechEvent] = []
  let session = VoiceSpeechSession { _ in
    try await Task.sleep(for: .seconds(5))
    throw VoiceSpeechError.microphoneUnavailable
  }
  var settings = VoicePreferences()
  settings.enabled = true
  session.start(settings) { events.append($0) }
  await Task.yield()
  session.finish()
  await Task.yield()
  #expect(events == [.final("")])
}

@Test @MainActor func disconnectedMicrophoneFailsBeforeRequestingPermission() async throws {
  await #expect(throws: VoiceSpeechError.microphoneUnavailable) {
    _ = try await VoiceCapture.open("disconnected-microphone")
  }
}

@Test func voiceInactivityEndsAfterThirtySecondsOfContinuousSilence() {
  var monitor = VoiceActivity()
  let quiet = [Float](repeating: 0.0001, count: 16_000)
  for _ in 0..<29 {
    let ended = monitor.timedOut(after: quiet)
    #expect(!ended)
  }
  let speech = monitor.timedOut(after: Array(repeating: 0.07, count: 1024))
  #expect(!speech)
  for _ in 0..<29 {
    let ended = monitor.timedOut(after: quiet)
    #expect(!ended)
  }
  let ended = monitor.timedOut(after: quiet)
  #expect(ended)
}

@Test @MainActor func appleSpeechOnOlderMacsRequiresLocalRecognitionAndLiveResults() {
  let request = AppleVoice.onDeviceRequest()
  #expect(request.requiresOnDeviceRecognition)
  #expect(request.shouldReportPartialResults)
  #expect(VoiceLanguage.thai.locale.identifier == "th-TH")
  #expect(VoiceLanguage.english.locale.identifier == "en-US")
}

@MainActor private final class SyntheticDecoder: VoiceDecoder {
  var didFinish = false
  var chunks = [[Float]]()
  func append(_ samples: [Float]) { chunks.append(samples) }
  func finish() { didFinish = true }
  func cancel() {}
}

@MainActor private func waitForVoice(_ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now.advanced(by: .seconds(2))
  while !condition(), ContinuousClock.now < deadline { await Task.yield() }
  try #require(condition())
}

@Test @MainActor func voiceRightOptionHoldSurvivesAQuietMinuteUntilRelease() async throws {
  let keys = VoiceKeyboard(shortcuts: VoiceShortcuts(hold: .rightOption, twice: .rightOption))
  let source = VoiceSpeechSession.Audio.makeStream()
  let decoder = SyntheticDecoder()
  var send: (@MainActor (VoiceSpeechEvent) -> Void)?
  let speech = VoiceSpeechSession(
    capture: { _ in source },
    startDecoder: {
      send = $0
      return decoder
    })
  let field = TestField("")
  let voice = VoiceController(
    field: field, speech: speech, mayWrite: { keys.input.voiceIsActive }, record: { _ in },
    statusChanged: { if $0 == nil { keys.input.resetVoice() } },
    failure: { Issue.record("Unexpected \($0)") })
  defer { voice.interrupt() }
  keys.input.onVoice = { [weak voice] in
    voice?.handle($0, preferences: VoicePreferences(enabled: true, engine: .lomasub))
  }
  keys.send(.flagsChanged, 61, .maskAlternate)
  try await waitForVoice { send != nil }
  source.continuation.yield([0.1])
  for _ in 0..<60 { source.continuation.yield(Array(repeating: 0, count: 16_000)) }
  source.continuation.yield([0.2])
  try await waitForVoice { decoder.didFinish || decoder.chunks.last == [0.2] }
  try #require(!decoder.didFinish)
  send?(.partial("หลังหยุดพูด"))
  try await waitForVoice { field.view.string == "หลังหยุดพูด" }
  keys.send(.flagsChanged, 61)
  try await waitForVoice { decoder.didFinish }
  send?(.final("หลังหยุดพูด 60 วินาที"))
  try await waitForVoice { !voice.isActive }
  send?(.partial("late"))
  await keys.drain()
  #expect(field.view.string == "หลังหยุดพูด 60 วินาที")
}

@Test(arguments: VoiceEngine.allCases)
@MainActor func voiceStatusTracksCaptureAndFinishing(engine: VoiceEngine) async throws {
  var source = VoiceSpeechSession.Audio.makeStream()
  var callbacks: [@MainActor (VoiceSpeechEvent) -> Void] = []
  let decoder = SyntheticDecoder()
  let speech = VoiceSpeechSession(
    capture: { _ in source },
    startDecoder: { send in
      callbacks.append(send)
      return decoder
    })
  let field = TestField("keep")
  var states: [VoiceStatus?] = []
  var events: [DiagnosticEvent] = []
  let controller = VoiceController(
    field: field, speech: speech, mayWrite: { true }, record: { events.append($0) },
    statusChanged: { states.append($0) }, failure: { Issue.record("Unexpected \($0)") })
  defer { controller.interrupt() }
  var settings = VoicePreferences(enabled: true, engine: engine)
  let preparing = VoiceStatus(engine: engine, phase: .preparing)
  let listening = VoiceStatus(engine: engine, phase: .listening)
  let finishing = VoiceStatus(engine: engine, phase: .finishing)

  controller.handle(.start, preferences: settings)
  settings.engine = engine == .apple ? .lomasub : .apple
  try await waitForVoice { callbacks.count == 1 }
  if engine == .apple {
    callbacks[0](.ready)
    try await waitForVoice { !events.isEmpty }
  }
  #expect(states == [preparing])
  source.continuation.yield([0])
  try await waitForVoice { states.count >= 2 }
  #expect(states == [preparing, listening])
  source.continuation.yield([0.1])
  if engine == .lomasub {
    callbacks[0](.ready)
    source.continuation.yield(Array(repeating: 0, count: 30 * 16_000))
  } else {
    controller.handle(.stop, preferences: settings)
  }
  try await waitForVoice { decoder.didFinish && states.count >= 3 }
  #expect(states == [preparing, listening, finishing])
  #expect(controller.isActive)
  callbacks[0](.final(" text"))
  try await waitForVoice { !controller.isActive }
  #expect(states == [preparing, listening, finishing, nil])
  #expect(field.view.string == "keep text")
  #expect(events.map(\.status) == ["ready", "inserted", "replaced"])
  #expect(events.allSatisfy { $0.model == engine.rawValue })

  source = VoiceSpeechSession.Audio.makeStream()
  controller.start(settings)
  source.continuation.yield([0.1])
  try await waitForVoice { states.count >= 6 && callbacks.count == 2 }
  callbacks[0](.failure(.recognitionFailed))
  callbacks[1](.ready)
  try await waitForVoice { events.count >= 4 }
  #expect(controller.isActive)
  callbacks[1](.final(" late"))
  controller.cancel()
  try await waitForVoice { !controller.isActive }
  #expect(
    Array(states.dropFirst(4)) == [
      VoiceStatus(engine: settings.engine, phase: .preparing),
      VoiceStatus(engine: settings.engine, phase: .listening), nil,
    ])
  #expect(field.view.string == "keep text")
  #expect(events.map(\.status) == ["ready", "inserted", "replaced", "ready", "cancelled"])
}

@Test @MainActor func voiceReleaseDrainsQueuedAudioWithoutRelightingTheMic() async throws {
  let source = VoiceSpeechSession.Audio.makeStream()
  let decoder = SyntheticDecoder()
  var send: (@MainActor (VoiceSpeechEvent) -> Void)?
  let speech = VoiceSpeechSession(
    capture: { _ in source },
    startDecoder: {
      send = $0
      return decoder
    })
  var phases: [VoiceStatus.Phase?] = []
  let controller = VoiceController(
    field: TestField("draft"), speech: speech, mayWrite: { true }, record: { _ in },
    statusChanged: { phases.append($0?.phase) }, failure: { Issue.record("Unexpected \($0)") })
  controller.start(VoicePreferences(enabled: true))
  try await waitForVoice { send != nil }
  source.continuation.yield([])
  source.continuation.yield([0.2])
  controller.finish()
  try await waitForVoice { decoder.didFinish }
  #expect(decoder.chunks == [[0.2]])
  send?(.final(""))
  try await waitForVoice { !controller.isActive }
  #expect(phases == [.preparing, .finishing, nil])
}

@Test @MainActor func voiceEditDiscardsQueuedAudioBeforeStartingTheNextSegment() async throws {
  let source = VoiceSpeechSession.Audio.makeStream()
  var decoders: [SyntheticDecoder] = []
  let speech = VoiceSpeechSession(
    capture: { _ in source },
    startDecoder: { _ in
      let decoder = SyntheticDecoder()
      decoders.append(decoder)
      return decoder
    })
  defer { speech.cancel() }
  speech.start(VoicePreferences(enabled: true)) { _ in }
  try await waitForVoice { decoders.count == 1 }

  // The main actor hasn't drained the old audio when the editor moves the caret.
  source.continuation.yield(Array(repeating: 0.1, count: 3200))
  speech.restartDecoder()
  let fresh = [Float](repeating: 0.2, count: 3200)
  source.continuation.yield(fresh)
  speech.finish()
  try await waitForVoice { decoders.count == 2 && decoders[1].didFinish }
  #expect(decoders[1].chunks.count == 1)
  #expect(decoders[1].chunks.first?.first == fresh.first)
}

@Test @MainActor func voiceShortcutToCaptureFailureReleasesListeningState() async throws {
  var states: [VoiceStatus?] = []
  var notices: [VoiceSpeechError] = []
  var events: [DiagnosticEvent] = []
  let field = TestField("original")
  let speech = VoiceSpeechSession { _ in throw VoiceSpeechError.microphonePermission }
  let controller = VoiceController(
    field: field, speech: speech, mayWrite: { true }, record: { events.append($0) },
    statusChanged: { states.append($0) }, failure: { notices.append($0) })
  var settings = VoicePreferences()
  settings.enabled = true
  controller.start(settings)
  for _ in 0..<100 where notices.isEmpty { await Task.yield() }
  #expect(states == [VoiceStatus(engine: .apple, phase: .preparing), nil])
  #expect(notices == [.microphonePermission])
  #expect(events.compactMap(\.status) == ["microphonePermission"])
  #expect(field.view.string == "original")
}

@Test @MainActor func voiceLifecycleStopsAndCancelsWithoutLeavingCaptureOpen() async {
  var settings = VoicePreferences()
  settings.enabled = true
  for action in ["release", "escape", "focus", "return", "blocked"] {
    let field = TestField("keep")
    field.protected = action == "blocked"
    var states: [VoiceStatus?] = []
    var events: [DiagnosticEvent] = []
    let speech = VoiceSpeechSession { _ in
      try await Task.sleep(for: .seconds(2))
      throw VoiceSpeechError.speechPermission
    }
    let controller = VoiceController(
      field: field, speech: speech, mayWrite: { true }, record: { events.append($0) },
      statusChanged: { states.append($0) }, failure: { _ in })
    controller.start(settings)
    switch action {
    case "release": controller.finish()
    case "escape": controller.cancel()
    case "focus":
      field.origin = UUID()
      controller.validateContext()
    case "return": controller.interrupt()
    default: break
    }
    for _ in 0..<100 where controller.isActive { await Task.yield() }
    #expect(!controller.isActive)
    let preparing = VoiceStatus(engine: .apple, phase: .preparing)
    #expect(states == (action == "blocked" ? [nil] : [preparing, nil]))
    #expect(field.view.string == "keep")
    #expect(events.count == 1)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PIM_APPLE_VOICE_FIXTURE"] != nil))
@MainActor func appleVoiceGestureToVerifiedDraftAndUndo() async throws {
  guard #available(macOS 26, *) else { return }
  let file = try AVAudioFile(
    forReading: URL(
      fileURLWithPath: try #require(ProcessInfo.processInfo.environment["PIM_APPLE_VOICE_FIXTURE"]))
  )
  let buffer = try #require(
    AVAudioPCMBuffer(
      pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
  try file.read(into: buffer)
  let samples = Array(
    UnsafeBufferPointer(
      start: try #require(buffer.floatChannelData?[0]), count: Int(buffer.frameLength)))
  let source = VoiceSpeechSession.Audio.makeStream()
  var statuses: [String] = []
  let field = TestField("เดิม ")
  let controller = VoiceController(
    field: field, speech: VoiceSpeechSession { _ in source }, mayWrite: { true },
    record: { statuses.append($0.status ?? "") }, statusChanged: { _ in },
    failure: { error in Issue.record("Unexpected \(error)") })
  var settings = VoicePreferences()
  settings.enabled = true
  settings.language = .thai
  controller.handle(.start, preferences: settings)
  source.continuation.yield(samples)
  for _ in 0..<150 where !statuses.contains("ready") {
    try await Task.sleep(for: .milliseconds(100))
  }
  controller.handle(.stop, preferences: settings)
  for _ in 0..<150 where controller.isActive { try await Task.sleep(for: .milliseconds(100)) }
  #expect(statuses == ["ready", "inserted", "replaced"])
  #expect(field.view.string.hasPrefix("เดิม "))
  #expect(field.view.string.contains("ประชุม"))
  #expect(controller.session.canUndo)
  #expect(await controller.session.undo())
  #expect(field.view.string == "เดิม ")
}

@Test(arguments: VoiceEngine.allCases)
@MainActor func voiceEditsKeepCaptureAndDiscardPriorHypotheses(engine: VoiceEngine) async throws {
  let source = VoiceSpeechSession.Audio.makeStream()
  var captures = 0
  var callbacks: [@MainActor (VoiceSpeechEvent) -> Void] = []
  let speech = VoiceSpeechSession(
    capture: { _ in
      captures += 1
      return source
    },
    startDecoder: { send in
      callbacks.append(send)
      return SyntheticDecoder()
    })
  let field = TestField("intro ")
  var events: [DiagnosticEvent] = []
  let controller = VoiceController(
    field: field, speech: speech, mayWrite: { true }, record: { events.append($0) },
    statusChanged: { _ in }, failure: { Issue.record("Unexpected \($0)") })
  defer { controller.interrupt() }
  let settings = VoicePreferences(enabled: true, engine: engine)
  controller.start(settings)
  try await waitForVoice { callbacks.count == 1 }
  callbacks[0](.ready)
  callbacks[0](.partial("ไทยX"))
  try await waitForVoice { field.view.string == "intro ไทยX" }
  callbacks[0](.partial("ไทยX stale"))
  controller.handle(.edit, preferences: settings)
  field.view.deleteBackward(nil)
  controller.validateContext()
  try #require(controller.isActive)
  #expect(controller.preview == nil)
  source.continuation.yield(Array(repeating: 0.1, count: 3_200))
  try await waitForVoice { callbacks.count == 2 }
  callbacks[0](.final("ไทยX stale final"))
  callbacks[1](.ready)
  callbacks[1](.partial(" 10:30"))
  try await waitForVoice { field.view.string == "intro ไทย 10:30" }
  #expect(controller.preview?.text == " 10:30")
  controller.handle(.edit, preferences: settings)
  field.view.setSelectedRange(NSRange(location: 6, length: 0))
  source.continuation.yield(Array(repeating: 0.1, count: 3_200))
  try await waitForVoice { callbacks.count == 3 }
  callbacks[1](.failure(.recognitionFailed))
  callbacks[2](.final("นัด "))
  try await waitForVoice { !controller.isActive }
  #expect(captures == 1)
  #expect(field.view.string == "intro นัด ไทย 10:30")
  #expect(events.map(\.status) == ["ready", "inserted", "replaced"])
  #expect(await controller.session.undo())
  #expect(field.view.string == "intro ไทย 10:30")
}

@Test(arguments: [false, true])
@MainActor func voiceRestartDuringReadbackKeepsTheNewRequest(earlyFinal: Bool) async throws {
  let field = TestField("draft ")
  field.replacementDelay = .milliseconds(500)
  var callbacks: [@MainActor (VoiceSpeechEvent) -> Void] = []
  let speech = VoiceSpeechSession(
    capture: { _ in VoiceSpeechSession.Audio.makeStream() },
    startDecoder: { send in
      callbacks.append(send)
      return SyntheticDecoder()
    })
  let keyboard = VoiceKeyboard()
  var events: [DiagnosticEvent] = []
  let voice = VoiceController(
    field: field, speech: speech, mayWrite: { keyboard.input.voiceIsActive },
    record: { events.append($0) },
    statusChanged: { if $0 == nil { keyboard.input.resetVoice() } },
    failure: { Issue.record("Unexpected \($0)") })
  defer { voice.interrupt() }
  let prefs = VoicePreferences(enabled: true)
  keyboard.input.onVoice = { [weak voice] in voice?.handle($0, preferences: prefs) }
  keyboard.tapFn()
  keyboard.tapFn()
  try await waitForVoice { callbacks.count == 1 }
  callbacks[0](.partial("first"))
  try await waitForVoice { field.replacementStarted }
  keyboard.send(.keyDown, 53)
  keyboard.send(.keyUp, 53)
  field.replacementDelay = nil
  keyboard.tapFn()
  keyboard.tapFn()
  await keyboard.drain()
  #expect(voice.isActive)
  try await waitForVoice { callbacks.count == 2 }
  if !earlyFinal { try await waitForVoice { field.view.string == "draft first" } }
  callbacks[0](.final(" stale"))
  callbacks[1](.final(" second"))
  try await waitForVoice { !voice.isActive }
  #expect(field.view.string == "draft first second")
  #expect(events.map(\.status) == ["cancelled", "inserted", "replaced"])
  #expect(await voice.session.undo())
  #expect(field.view.string == "draft first")
}

@Test @MainActor func voiceEditKeepsAudioCapturedBeforeMainHandlesTheEdit() async throws {
  let source = VoiceSpeechSession.Audio.makeStream()
  var decoders: [SyntheticDecoder] = []
  let speech = VoiceSpeechSession(
    capture: { _ in source },
    startDecoder: { _ in
      let decoder = SyntheticDecoder()
      decoders.append(decoder)
      return decoder
    })
  let keyboard = VoiceKeyboard()
  let voice = VoiceController(
    field: TestField("draft"), speech: speech, latestEdit: { keyboard.input.voiceEditTime },
    mayWrite: { keyboard.input.voiceIsActive }, record: { _ in },
    statusChanged: { _ in }, failure: { Issue.record("Unexpected \($0)") })
  defer { voice.interrupt() }
  let prefs = VoicePreferences(enabled: true)
  keyboard.input.onVoice = { [weak voice] in voice?.handle($0, preferences: prefs) }
  keyboard.tapFn()
  keyboard.tapFn()
  try await waitForVoice { decoders.count == 1 }
  keyboard.send(.keyDown, 51)
  source.continuation.yield(Array(repeating: 0.2, count: 3200))
  await keyboard.drain()
  source.continuation.yield(Array(repeating: 0.3, count: 3200))
  voice.finish()
  try await waitForVoice { decoders.count == 2 && decoders[1].didFinish }
  #expect(decoders[1].chunks.compactMap(\.first) == [0.2, 0.3])
}

@Test(arguments: [VoiceSpeechError.recognitionFailed, .microphoneUnavailable])
@MainActor func voiceEditDistinguishesDecoderAndCaptureFailures(error: VoiceSpeechError)
  async throws
{
  let source = VoiceSpeechSession.Audio.makeStream()
  var callbacks: [@MainActor (VoiceSpeechEvent) -> Void] = []
  let speech = VoiceSpeechSession(
    capture: { _ in source },
    startDecoder: { send in
      callbacks.append(send)
      return SyntheticDecoder()
    })
  var errors: [VoiceSpeechError] = []
  let voice = VoiceController(
    field: TestField("draft"), speech: speech, mayWrite: { true }, record: { _ in },
    statusChanged: { _ in }, failure: { errors.append($0) })
  defer { voice.interrupt() }
  let prefs = VoicePreferences(enabled: true)
  voice.start(prefs)
  try await waitForVoice { callbacks.count == 1 }
  callbacks[0](.failure(error))
  voice.handle(.edit, preferences: prefs)
  source.continuation.yield(Array(repeating: 0.2, count: 3200))
  try await waitForVoice {
    !voice.isActive || (error == .recognitionFailed && callbacks.count == 2)
  }
  #expect(voice.isActive == (error == .recognitionFailed))
  #expect(errors == (error == .recognitionFailed ? [] : [.microphoneUnavailable]))
}

@Test(
  arguments: ["left", "right", "moveClick", "sameClick", "escape", "none", "queuedRight"],
  [false, true])
@MainActor func voiceFinishingKeepsOnlyAVerifiedTail(input: String, explicitStop: Bool)
  async throws
{
  let keyboard = VoiceKeyboard()
  let field = TestField("keep ")
  var source = VoiceSpeechSession.Audio.makeStream()
  var callbacks: [@MainActor (VoiceSpeechEvent) -> Void] = []
  let decoder = SyntheticDecoder()
  let speech = VoiceSpeechSession(
    capture: { _ in source },
    startDecoder: { send in
      callbacks.append(send)
      return decoder
    })
  var phases: [VoiceStatus.Phase?] = []
  var events: [DiagnosticEvent] = []
  let voice = VoiceController(
    field: field, speech: speech, latestEdit: { keyboard.input.voiceEditTime },
    mayWrite: { keyboard.input.voiceIsActive }, record: { events.append($0) },
    statusChanged: {
      phases.append($0?.phase)
      if $0 == nil { keyboard.input.resetVoice() }
    }, failure: { Issue.record("Unexpected \($0)") })
  defer { voice.interrupt() }
  keyboard.input.onVoice = { [weak voice] in
    voice?.handle($0, preferences: VoicePreferences(enabled: true))
  }
  keyboard.input.onInvalidate = { [weak voice] in voice?.invalidateUndo() }
  keyboard.tapFn()
  keyboard.tapFn()
  source.continuation.yield([0.1])
  try await waitForVoice { phases.last == .listening }
  callbacks[0](.partial("word"))
  try await waitForVoice { voice.preview?.text == "word" }
  if explicitStop {
    keyboard.tapFn()
  } else {
    source.continuation.yield(Array(repeating: 0, count: 30 * 16_000))
  }
  try await waitForVoice { decoder.didFinish }
  try #require(phases == [.preparing, .listening, .finishing])
  let caret = field.view.selectedRange()
  // A decoder callback can be queued before the tap's edit reaches the main actor.
  if input == "queuedRight" { callbacks[0](.final("words")) }
  switch input {
  case "left", "right", "queuedRight":
    let key: CGKeyCode = input == "left" ? 123 : 124
    #expect(keyboard.send(.keyDown, key))
    if input == "left" { field.view.moveLeft(nil) } else { field.view.moveRight(nil) }
    keyboard.send(.keyUp, key)
  case "moveClick", "sameClick":
    #expect(keyboard.mouse(.leftMouseDown))
    if input == "moveClick" { field.view.moveLeft(nil) }
    keyboard.mouse(.leftMouseUp)
  case "escape":
    #expect(!keyboard.send(.keyDown, 53))
    keyboard.send(.keyUp, 53)
  default: break
  }
  let moved = input == "left" || input == "moveClick"
  #expect((field.view.selectedRange() != caret) == moved)
  await keyboard.drain()
  if input != "queuedRight" { callbacks[0](.final("words")) }
  voice.validateContext()
  try await waitForVoice { !voice.isActive }
  #expect(phases == [.preparing, .listening, .finishing, nil])
  #expect(!keyboard.input.voiceIsActive)
  #expect(callbacks.count == 1)
  let accepted = input == "none" || (!explicitStop && !moved && input != "escape")
  #expect(field.view.string == (accepted ? "keep words" : "keep word"))
  let status = accepted ? "replaced" : input == "escape" ? "cancelled" : "stale"
  #expect(events.last?.status == status)
  #expect(voice.session.canUndo == accepted)
  if accepted {
    #expect(await voice.session.undo())
    #expect(field.view.string == "keep ")
  }

  let beforeRestart = field.view.string
  source = VoiceSpeechSession.Audio.makeStream()
  keyboard.tapFn()
  keyboard.tapFn()
  try await waitForVoice { callbacks.count == 2 }
  callbacks[0](.final(" stale"))
  callbacks[1](.final("fresh"))
  try await waitForVoice { !voice.isActive }
  #expect(field.view.string.contains("fresh"))
  #expect(await voice.session.undo())
  #expect(field.view.string == beforeRestart)
}

/// Words can wait for a page that does not answer. A key or a click that leaves them no place says
/// so, and Escape is a wish.
@Test(
  arguments: ["letter", "right", "click", "escape", "return"],
  ["speaking", "silence", "stopped"])
@MainActor func voiceNamesTheWordsThatAKeyDrops(input: String, phase: String) async throws {
  let keyboard = VoiceKeyboard()
  let page = ChromePage(textBox: "keep ")
  page.isForDictation = true
  page.placeCaret(0)
  let source = VoiceSpeechSession.Audio.makeStream()
  var callbacks: [@MainActor (VoiceSpeechEvent) -> Void] = []
  let decoder = SyntheticDecoder()
  let speech = VoiceSpeechSession(
    capture: { _ in source },
    startDecoder: { send in
      callbacks.append(send)
      return decoder
    })
  var notices: [VoiceSpeechError] = []
  let voice = VoiceController(
    field: page, speech: speech, latestEdit: { keyboard.input.voiceEditTime },
    mayWrite: { keyboard.input.voiceIsActive }, record: { _ in },
    statusChanged: { if $0 == nil { keyboard.input.resetVoice() } },
    failure: { notices.append($0) })
  defer { voice.interrupt() }
  keyboard.input.onVoice = { [weak voice] in
    voice?.handle($0, preferences: VoicePreferences(enabled: true))
  }
  keyboard.tapFn()
  keyboard.tapFn()
  source.continuation.yield([0.1])
  try await waitForVoice { !callbacks.isEmpty }
  callbacks[0](.partial("word"))
  try await waitForVoice { voice.preview?.text == "word" }
  switch phase {
  case "silence": source.continuation.yield(Array(repeating: 0, count: 30 * 16_000))
  case "stopped": keyboard.tapFn()
  default: break
  }
  if phase != "speaking" { try await waitForVoice { decoder.didFinish } }

  page.silence = (.inCheck, .milliseconds(300))
  callbacks[0](phase == "speaking" ? .partial("words that wait") : .final("words that wait"))
  try await waitForVoice { page.isSilent }
  if input == "click" {
    keyboard.mouse(.leftMouseDown)
    keyboard.mouse(.leftMouseUp)
  } else {
    let key: CGKeyCode = ["letter": 7, "right": 124, "escape": 53, "return": 36][input]!
    keyboard.send(.keyDown, key)
    keyboard.send(.keyUp, key)
  }
  if input == "letter" { page.type("x") }
  if input == "right" || input == "click" { page.placeCaret(0, 2) }
  await keyboard.drain()
  let goesOn = phase == "speaking" && (input == "right" || input == "click")
  try await waitForVoice { goesOn ? !notices.isEmpty : !voice.isActive }
  #expect(voice.isActive == goesOn)
  #expect(
    notices == (input == "escape" ? [] : [goesOn ? .wordsLeftOut : .fieldStoppedAnswering]))
  #expect(page.lines == [input == "letter" ? "keep wordx" : "keep word"])

  // What was dropped comes back neither with the next words nor as a second notice.
  guard goesOn else { return }
  source.continuation.yield(Array(repeating: 0.2, count: 3200))
  try await waitForVoice { callbacks.count == 2 && !page.isSilent }
  callbacks[1](.partial("new "))
  try await waitForVoice { page.lines == ["kenew ep word"] }
  keyboard.tapFn()
  callbacks[1](.final("new "))
  try await waitForVoice { !voice.isActive }
  #expect(notices == [.wordsLeftOut])
}
