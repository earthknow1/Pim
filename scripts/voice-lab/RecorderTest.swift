import AVFoundation
import SwiftUI

@main
struct RecorderTest {
  @MainActor static func main() async throws {
    _ = NSApplication.shared
    let home = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = try Takes(home: home)
    let pack = URL(fileURLWithPath: CommandLine.arguments[1])
    let data = URL(fileURLWithPath: CommandLine.arguments[2])
    let session = Session()
    session.load(home: home, pack: pack)
    precondition(session.prompts.count == 40 && session.index == 0 && session.phase == .idle)
    func clip(_ name: String) throws -> URL {
      let url = store.draft()
      try FileManager.default.copyItem(at: data.appending(path: name + ".wav"), to: url)
      return url
    }
    let first = try clip("trim0")
    session.review(first, success: true)
    precondition(session.draft == first && session.saved.isEmpty)
    session.play(first, volume: 0)
    try await Task.sleep(for: .milliseconds(350))
    precondition(session.phase == .playing && session.elapsed > 0)
    session.stop()
    session.review(try clip("trim1"), success: false)
    precondition(session.draft == first && session.phase == .idle)
    session.accept(replacing: false)
    let accepted = store.saved("t01")
    let bytes = try Data(contentsOf: accepted)
    precondition(session.saved == ["t01"] && session.index == 1)
    session.close()
    let next = Session()
    next.load(home: home, pack: pack)
    precondition(next.index == 1 && next.saved == ["t01"])
    next.index = 0
    let second = try clip("trim1")
    next.review(second, success: true)
    next.accept(replacing: false)
    let preserved = try Data(contentsOf: accepted)
    precondition(preserved == bytes && next.draft == second)
    next.accept(replacing: true)
    let replacement = try Data(contentsOf: accepted)
    let archive = try FileManager.default.contentsOfDirectory(
      at: store.root.appending(path: "archive"), includingPropertiesForKeys: nil)
    precondition(replacement != bytes && archive.contains { (try? Data(contentsOf: $0)) == bytes })
    precondition(next.index == 1 && next.draft == nil)
    next.phase = .requesting
    next.close()
    precondition(next.phase == .idle)

    let longHome = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let longPack = longHome.appending(path: "prompts.json")
    let longRoot = longHome.appending(path: "Library/Application Support/Pim Voice Lab/long-v1")
    let articles = (1...8).map { i in
      [
        "id": String(format: "a%02d", i), "split": "long",
        "category": "บทความที่ \(i) เรื่องการอ่านยาว",
        "text": "ย่อหน้าแรกของบทความที่ \(i)\n\nย่อหน้าที่สองของบทความที่ \(i)",
        "cue": "อ่านตามจังหวะปกติ",
      ]
    }
    try FileManager.default.createDirectory(at: longHome, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: articles).write(to: longPack)
    func silence() throws -> URL {
      let url = longHome.appending(path: UUID().uuidString + ".wav")
      let file = try AVAudioFile(
        forWriting: url,
        settings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
          AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
          AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
      let frames = AVAudioFrameCount(16_000 * 21)
      guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
        let channels = buffer.floatChannelData
      else { throw CocoaError(.fileWriteUnknown) }
      buffer.frameLength = frames
      for channel in 0..<Int(buffer.format.channelCount) {
        memset(channels[channel], 0, Int(frames) * MemoryLayout<Float>.size)
      }
      try file.write(from: buffer)
      return url
    }

    let long = Session(mode: .long)
    long.load(home: longHome, pack: longPack)
    precondition(long.speaker == nil && long.prompts.isEmpty && long.draft == nil)
    precondition(!FileManager.default.fileExists(atPath: longRoot.path))
    long.choose(.earth)
    precondition(long.prompts.count == 8 && long.index == 0 && long.saved.isEmpty)
    let earth = try Takes(home: longHome, speaker: .earth)
    let guest = try Takes(home: longHome, speaker: .guest)
    precondition(earth.root.lastPathComponent == "earth" && guest.root.lastPathComponent == "guest")
    precondition(earth.root != guest.root && earth.seconds == 600 && store.seconds == 19)
    precondition(earth.frames.contains(9_600_000) && !earth.frames.contains(9_616_000))
    precondition(store.frames.contains(319_999) && !store.frames.contains(320_000))
    let longClip = earth.draft()
    try FileManager.default.copyItem(at: try silence(), to: longClip)
    precondition(earth.valid(longClip) && !store.valid(longClip))
    long.review(longClip, success: true)
    precondition(long.draft == longClip && long.error == nil)
    long.accept(replacing: false)
    precondition(long.saved == ["a01"] && long.index == 1 && long.draft == nil)
    precondition(earth.valid(earth.saved("a01")) && !guest.valid(guest.saved("a01")))
    long.close()
    long.load(home: longHome, pack: longPack)
    guard long.speaker == nil && long.prompts.isEmpty && long.saved.isEmpty else {
      print("Previous speaker still selected after reopening")
      exit(1)
    }
    long.choose(.guest)
    precondition(long.speaker == .guest && long.index == 0 && long.saved.isEmpty)
    print("Reopen: speaker cleared, guest starts independently at the first article.")
    long.close()

    let guestSession = Session(mode: .long)
    guestSession.load(home: longHome, pack: longPack)
    guestSession.choose(.guest)
    precondition(guestSession.speaker == .guest && guestSession.saved.isEmpty)
    precondition(guestSession.index == 0 && guestSession.prompts.count == 8)
    guestSession.close()

    let guardSession = Session(mode: .long)
    guardSession.load(home: longHome, pack: longPack)
    guardSession.choose(.earth)
    precondition(guardSession.saved == ["a01"] && guardSession.index == 1)
    let pending = earth.draft()
    try FileManager.default.copyItem(at: try silence(), to: pending)
    guardSession.review(pending, success: true)
    guardSession.choose(.guest)
    precondition(guardSession.speaker == .earth && guardSession.draft == pending)
    guardSession.phase = .recording
    guardSession.choose(.guest)
    precondition(guardSession.speaker == .earth && guardSession.prompts.count == 8)
    guardSession.phase = .requesting
    guardSession.close()
    precondition(guardSession.phase == .idle && guardSession.draft == nil)

    print(
      "Recorder: silent playback, failed retake, save, resume, replacement and archive passed. "
        + "Long mode: speaker gate, 8 articles, 21s take, first missing, isolation and guards passed."
    )
  }
}
