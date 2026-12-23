import AppKit
import Foundation
import Testing
import TypingAssistantCore

@testable import TypingAssistant

private struct Delivery: Codable {
  var stream: String?
  var partials: [String] = []
  var streamMS: Double?
  var field: String?
  var status = "unavailable"
  var caret = false
  var verified = false
  var fieldMS: Double?
  var undo: Bool?
  var frames = 0
  var maxLagMS = 0.0
}

private func ms(_ start: ContinuousClock.Instant) -> Double {
  let delta = start.duration(to: .now).components
  return Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15
}

@MainActor private func replay(_ samples: [Float], fixture: URL, helper: URL, model: URL)
  async throws -> Delivery
{
  let process = Process()
  process.executableURL = fixture
  process.arguments = [String(samples.count / 16_000 + 40)]
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  try process.run()
  defer { if process.isRunning { process.terminate() } }
  let pid = process.processIdentifier
  func focused() -> Bool {
    process.isRunning && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  }
  func read(_ element: AXUIElement) -> String? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &result) == .success
    else { return nil }
    return result as? String
  }
  let field = AccessibilityText(forDictation: true)
  for _ in 0..<100 {
    if let draft = FocusedElement.of(pid: pid), read(draft) == "" {
      if focused(), let context = field.context,
        context.selection == NSRange(location: 0, length: 0)
      {
        try await Task.sleep(for: .milliseconds(150))
        if focused(), field.context == context { break }
        continue
      }
      AXUIElementSetAttributeValue(
        AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  guard focused(), let draft = FocusedElement.of(pid: pid), read(draft) == "",
    let initial = field.context, initial.selection == NSRange(location: 0, length: 0), focused()
  else { throw CocoaError(.executableLoad) }

  func targetFocused() -> Bool {
    guard focused(), let element = FocusedElement.of(pid: pid) else { return false }
    return CFEqual(element, draft)
  }
  var result = Delivery()
  let writer = VoiceSession(
    field: field, record: { result.status = $0.status ?? "unknown" },
    mayWrite: { targetFocused() })
  guard let id = writer.begin(engine: .lomasub) else { throw CocoaError(.executableLoad) }
  let assets = VoiceAssets(directory: model)
  let decoder = LomasubVoice(assets: assets, helper: helper)
  var release: ContinuousClock.Instant?
  let events = AsyncStream<VoiceSpeechEvent>.makeStream()
  defer {
    decoder.cancel()
    events.continuation.finish()
  }
  decoder.start { event in
    switch event {
    case .partial(let text): result.partials.append(text)
    case .final(let text):
      result.stream = text
      result.streamMS = release.map(ms)
    default: break
    }
    events.continuation.yield(event)
    switch event {
    case .final, .failure: events.continuation.finish()
    default: break
    }
  }
  let delivery = Task { @MainActor in
    for await event in events.stream {
      await writer.receive(event, for: id)
    }
    if targetFocused(), let text = read(draft),
      let current = field.context, current.origin == initial.origin
    {
      result.field = text
      result.caret = current.selection == NSRange(location: text.utf16.count, length: 0)
      result.verified =
        result.stream != nil && result.caret
        && result.status == (text.isEmpty ? "noText" : "replaced")
      if result.verified { result.fieldMS = release.map(ms) }
    }
  }
  let start = ContinuousClock.now
  for offset in stride(from: 0, to: samples.count, by: 1600) {
    let end = min(offset + 1600, samples.count)
    let due = start.advanced(by: .nanoseconds(Int64(end) * 62_500))
    try await Task.sleep(until: due, clock: .continuous)
    result.maxLagMS = max(result.maxLagMS, ms(due))
    decoder.append(Array(samples[offset..<end]))
    result.frames = end
  }
  release = .now
  decoder.finish()
  await delivery.value
  if result.verified, result.status == "replaced", targetFocused() {
    let undone = await writer.undo()
    result.undo = undone && read(draft) == "" && field.context == initial
  }
  return result
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PIM_VOICE_REPLAY"] != nil))
@MainActor func voiceLabReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  let run = URL(fileURLWithPath: try #require(env["PIM_VOICE_REPLAY"]))
  let lab = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Application Support/Pim Voice Lab")
  let allowed = ["v1", "long-v1/earth", "long-v1/guest"].map {
    lab.appending(path: $0 + "/runs").path
  }
  try #require(allowed.contains(run.resolvingSymlinksInPath().deletingLastPathComponent().path))
  try #require(UUID(uuidString: run.lastPathComponent) != nil)
  let mask = umask(0o077)
  defer { umask(mask) }
  let model = URL(fileURLWithPath: try #require(env["PIM_VOICE_MODEL"]))
  let helper = URL(fileURLWithPath: "/Applications/Pim.app/Contents/Helpers/PimLomasub")
  let fixture = run.appending(path: "Field")
  try #require(AXIsProcessTrusted(), "Accessibility is required for the isolated test field")
  let inputs = try FileManager.default.contentsOfDirectory(at: run, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "pcm" }.sorted { $0.path < $1.path }
  try #require(!inputs.isEmpty)
  for input in inputs {
    let bytes = try Data(contentsOf: input)
    let samples = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    let delivery: Delivery
    do {
      delivery = try await replay(samples, fixture: fixture, helper: helper, model: model)
    } catch CocoaError.executableLoad {
      delivery = Delivery()
    }
    let output = input.deletingPathExtension().appendingPathExtension("json")
    try JSONEncoder().encode(delivery).write(to: output, options: [.atomic])
  }
}
