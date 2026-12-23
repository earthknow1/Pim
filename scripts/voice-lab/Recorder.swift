import AVFoundation
import SwiftUI

struct Prompt: Decodable, Identifiable {
  let id, split, category, text, cue: String
}

enum Speaker: String, CaseIterable, Identifiable {
  case earth, guest
  var id: String { rawValue }
  var title: String { self == .earth ? "Earth" : "ผู้พูดคนที่ 2" }
}

enum ReadingMode {
  case short, long
  var title: String { self == .long ? "Pim Voice Reader" : "Pim Voice Lab" }
  static var current: ReadingMode {
    Bundle.main.bundleIdentifier == "dev.earthknow.PimVoiceReader" ? .long : .short
  }
}

struct Takes {
  static let shortSeconds = 19
  static let longSeconds = 600
  private static let rate: AVAudioFramePosition = 16_000
  private let files = FileManager.default
  let root: URL
  let speaker: Speaker?

  init(home: URL = FileManager.default.homeDirectoryForCurrentUser, speaker: Speaker? = nil)
    throws
  {
    self.speaker = speaker
    let path = speaker.map { "long-v1/\($0.rawValue)" } ?? "v1"
    root = home.appending(
      path: "Library/Application Support/Pim Voice Lab/" + path, directoryHint: .isDirectory)
    for folder in [
      root.deletingLastPathComponent(), root, root.appending(path: "drafts"),
      root.appending(path: "archive"),
    ] {
      let mode: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
      try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: mode)
      try files.setAttributes(mode, ofItemAtPath: folder.path)
    }
  }

  var seconds: Int { speaker == nil ? Self.shortSeconds : Self.longSeconds }

  var frames: Range<AVAudioFramePosition> { 4_000..<AVAudioFramePosition(seconds + 1) * Self.rate }

  func saved(_ id: String) -> URL { root.appending(path: "\(id).wav") }
  func draft() -> URL { root.appending(path: "drafts/\(UUID().uuidString).wav") }

  func valid(_ url: URL) -> Bool {
    guard files.fileExists(atPath: url.path), let audio = try? AVAudioFile(forReading: url) else {
      return false
    }
    let format = audio.fileFormat.streamDescription.pointee
    return format.mFormatID == kAudioFormatLinearPCM
      && format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
      && format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 && format.mBitsPerChannel == 16
      && format.mChannelsPerFrame == 1 && format.mSampleRate == 16_000
      && frames.contains(audio.length)
  }

  func accept(_ draft: URL, as id: String, replacing: Bool) throws {
    guard valid(draft) else { throw CocoaError(.fileReadCorruptFile) }
    try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: draft.path)
    let target = saved(id)
    if replacing {
      try files.linkItem(
        at: target, to: root.appending(path: "archive/\(id)-\(UUID().uuidString).wav"))
      guard rename(draft.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    } else {
      try files.moveItem(at: draft, to: target)
    }
  }
}

@MainActor
final class Session: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
  enum Phase { case idle, requesting, recording, stopping, playing }
  let mode: ReadingMode
  @Published var phase = Phase.idle
  @Published private(set) var speaker: Speaker?
  @Published var index = 0
  @Published var prompts: [Prompt] = []
  @Published var saved: Set<String> = []
  @Published var draft: URL?
  @Published var error: String?
  private var home = FileManager.default.homeDirectoryForCurrentUser
  private var pack: URL? = Bundle.main.url(forResource: "prompts", withExtension: "json")
  private var takes: Takes?
  private var player: AVAudioPlayer?
  private var recorder: AVAudioRecorder?

  init(mode: ReadingMode = .current) {
    self.mode = mode
    super.init()
  }

  var nextMissing: Int? {
    let order = prompts.indices
    return order.first { $0 > index && !saved.contains(prompts[$0].id) }
      ?? order.first { !saved.contains(prompts[$0].id) }
  }

  func load(
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    pack: URL? = Bundle.main.url(forResource: "prompts", withExtension: "json")
  ) {
    self.home = home
    self.pack = pack
    open()
  }

  func reload() { open() }

  func choose(_ speaker: Speaker) {
    guard mode == .long, phase == .idle, draft == nil else { return }
    if self.speaker == speaker, !prompts.isEmpty { return }
    clearSpeaker()
    self.speaker = speaker
    open()
  }

  private func clearSpeaker() {
    speaker = nil
    prompts = []
    saved = []
    takes = nil
    index = 0
    error = nil
  }

  private func open() {
    guard mode == .short || speaker != nil else { return }
    guard prompts.isEmpty else { return }
    guard let url = pack,
      let data = try? Data(contentsOf: url),
      let list = try? JSONDecoder().decode([Prompt].self, from: data), !list.isEmpty,
      list.allSatisfy({
        $0.id.range(of: #"\A[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil
      }),
      Set(list.map { $0.id.lowercased() }).count == list.count
    else {
      error = "เปิดรายการบทอ่านไม่ได้ กรุณาตรวจไฟล์ prompts.json"
      return
    }
    do {
      let store = try Takes(home: home, speaker: speaker)
      takes = store
      saved = Set(list.filter { store.valid(store.saved($0.id)) }.map(\.id))
      index = list.firstIndex { !saved.contains($0.id) } ?? 0
      prompts = list
      error = nil
    } catch {
      self.error = "เตรียมโฟลเดอร์เก็บเสียงไม่ได้ ลองตรวจสิทธิ์เขียนไฟล์และพื้นที่ว่างในเครื่อง"
    }
  }

  func savedURL(_ id: String) -> URL? {
    guard let url = takes?.saved(id), FileManager.default.fileExists(atPath: url.path) else {
      return nil
    }
    return url
  }

  func record() {
    guard phase == .idle, !prompts.isEmpty else { return }
    error = nil
    phase = .requesting
    AVCaptureDevice.requestAccess(for: .audio) { allowed in
      Task { @MainActor in self.start(allowed: allowed) }
    }
  }

  private func start(allowed: Bool) {
    guard phase == .requesting, let takes else { return }
    guard allowed else {
      phase = .idle
      error =
        "ใช้ไมโครโฟนไม่ได้ เปิดสิทธิ์ให้ \(mode.title) ในการตั้งค่าระบบ › ความเป็นส่วนตัวและความปลอดภัย › ไมโครโฟน แล้วลองอีกครั้ง"
      return
    }
    let url = takes.draft()
    do {
      let input = try AVAudioRecorder(
        url: url,
        settings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
          AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
          AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
      input.delegate = self
      recorder = input
      guard input.prepareToRecord(), input.record(forDuration: Double(takes.seconds)) else {
        throw CocoaError(.fileWriteUnknown)
      }
      phase = .recording
    } catch {
      recorder = nil
      archive(url)
      phase = .idle
      self.error = "เริ่มอัดไม่ได้ ลองตรวจไมโครโฟนและพื้นที่ว่างในเครื่อง"
    }
  }

  var elapsed: TimeInterval { recorder?.currentTime ?? player?.currentTime ?? 0 }

  func stop() {
    if phase == .recording {
      phase = .stopping
      recorder?.stop()
    } else if phase == .playing {
      player?.stop()
      player = nil
      phase = .idle
    }
  }

  nonisolated func audioRecorderDidFinishRecording(
    _ input: AVAudioRecorder, successfully flag: Bool
  ) {
    let id = ObjectIdentifier(input)
    Task { @MainActor in self.finish(id, success: flag) }
  }

  private func finish(_ id: ObjectIdentifier, success: Bool) {
    guard let input = recorder, ObjectIdentifier(input) == id else { return }
    recorder = nil
    phase = .idle
    review(input.url, success: success)
  }

  func review(_ url: URL, success: Bool) {
    guard success, takes?.valid(url) == true else {
      archive(url)
      error = "ไฟล์เสียงไม่สมบูรณ์ กรุณาอัดใหม่"
      return
    }
    discard()
    draft = url
    guard let audio = try? AVAudioFile(forReading: url), let seconds = takes?.seconds,
      audio.length >= AVAudioFramePosition(seconds) * 16_000 - 1_600
    else { return }
    error =
      takes?.speaker == nil
      ? "อัดถึง 19 วินาทีแล้ว ฟังทวนว่าท้ายประโยคครบก่อนบันทึก"
      : "อัดถึง 10 นาทีแล้ว ฟังทวนว่าเนื้อหาครบก่อนบันทึก"
  }

  nonisolated func audioRecorderEncodeErrorDidOccur(_ input: AVAudioRecorder, error: Error?) {
    audioRecorderDidFinishRecording(input, successfully: false)
  }

  func play(_ url: URL, volume: Float = 1) {
    guard phase == .idle else { return }
    error = nil
    guard let output = try? AVAudioPlayer(contentsOf: url) else {
      error = "อ่านไฟล์เสียงไม่ได้ ลองอัดใหม่อีกครั้ง"
      return
    }
    output.delegate = self
    output.volume = volume
    guard output.play() else {
      error = "เล่นเสียงไม่ได้ ลองตรวจอุปกรณ์เสียง"
      return
    }
    player = output
    phase = .playing
  }

  nonisolated func audioPlayerDidFinishPlaying(_ output: AVAudioPlayer, successfully flag: Bool) {
    let id = ObjectIdentifier(output)
    Task { @MainActor in
      guard let current = player, ObjectIdentifier(current) == id else { return }
      player = nil
      phase = .idle
      if !flag { error = "เล่นเสียงไม่สำเร็จ" }
    }
  }

  nonisolated func audioPlayerDecodeErrorDidOccur(_ output: AVAudioPlayer, error: Error?) {
    audioPlayerDidFinishPlaying(output, successfully: false)
  }

  private func archive(_ url: URL) {
    guard let takes else { return }
    try? FileManager.default.moveItem(
      at: url, to: takes.root.appending(path: "archive/" + url.lastPathComponent))
  }

  func discard() {
    if let draft { archive(draft) }
    draft = nil
  }

  func accept(replacing: Bool) {
    guard phase == .idle, let draft, let takes else { return }
    let id = prompts[index].id
    do {
      try takes.accept(draft, as: id, replacing: replacing)
      self.draft = nil
      saved.insert(id)
      error = nil
      if let nextMissing { index = nextMissing }
    } catch {
      self.error = "บันทึกไม่ได้ เสียงร่างยังอยู่ ลองตรวจพื้นที่ว่างและสิทธิ์เขียนไฟล์ แล้วบันทึกอีกครั้ง"
    }
  }

  func close() {
    let input = recorder
    recorder = nil
    input?.stop()
    if let input { archive(input.url) }
    player?.stop()
    player = nil
    discard()
    phase = .idle
    if mode == .long { clearSpeaker() }
  }
}

struct RecorderView: View {
  @ObservedObject var session: Session
  @State private var confirmReplace = false

  private var long: Bool { session.mode == .long }

  var body: some View {
    VStack(spacing: 20) {
      if long && (session.speaker == nil || session.prompts.isEmpty) {
        choice
      } else if !session.prompts.isEmpty {
        reader
      } else {
        Button("ลองเปิดอีกครั้ง") { session.reload() }
      }
      if let error = session.error {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
      }
    }
    .padding(28)
    .frame(minWidth: long ? 760 : 680, minHeight: long ? 570 : 550)
    .onAppear { session.load() }
    .onDisappear { session.close() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
      if let window = event.object as? NSWindow, window.title == session.mode.title {
        session.close()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) {
      _ in session.close()
    }
    .onChange(of: session.index) { session.error = nil }
  }

  private var choice: some View {
    VStack(spacing: 18) {
      Text(session.speaker == nil ? "เลือกผู้พูดก่อนเริ่มอ่าน" : "เลือกผู้พูดอีกครั้ง")
        .font(.title2.bold())
      Text("ใช้บทอ่านเดียวกันทั้ง 8 บท เก็บเสียงและจำความคืบหน้าแยกคน")
        .foregroundStyle(.secondary)
      HStack(spacing: 16) {
        ForEach(Speaker.allCases) { speaker in
          Button(speaker.title) { session.choose(speaker) }
            .buttonStyle(.borderedProminent).controlSize(.large)
        }
      }
      Label("เก็บเสียงใน Mac เครื่องนี้เท่านั้น · เริ่มใช้ไมค์เมื่อกดอัด", systemImage: "lock")
        .font(.callout).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private var reader: some View {
    let prompt = session.prompts[session.index]
    HStack {
      Text("บทที่ \(session.index + 1) จาก \(session.prompts.count)").bold()
      Menu {
        ForEach(session.prompts.indices, id: \.self) { i in
          let item = session.prompts[i]
          Button((session.saved.contains(item.id) ? "✓ " : "") + label(item)) {
            session.index = i
          }
        }
      } label: {
        Text(long ? "เลือกบท" : label(prompt))
      }
      .fixedSize()
      .disabled(session.phase != .idle || session.draft != nil)
      if long, let speaker = session.speaker {
        Menu {
          ForEach(Speaker.allCases) { item in
            Button(item.title) { session.choose(item) }
          }
        } label: {
          Label(speaker.title, systemImage: "person.crop.circle")
        }
        .fixedSize()
        .disabled(session.phase != .idle || session.draft != nil)
      }
      Spacer()
      Text(
        session.saved.count == session.prompts.count
          ? "บันทึกครบทุกบทแล้ว" : "บันทึกแล้ว \(session.saved.count) บท"
      )
      .foregroundStyle(.teal).bold()
    }
    ProgressView(value: Double(session.saved.count), total: Double(session.prompts.count))
      .tint(.teal)
    if long {
      Text(prompt.category)
        .font(.title2.bold())
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
      if !prompt.cue.isEmpty {
        Label(prompt.cue, systemImage: "info.circle")
          .font(.callout).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    } else {
      Label("คำแนะนำ (ไม่ต้องอ่าน)   " + prompt.cue, systemImage: "info.circle")
        .font(.title3).foregroundStyle(.secondary)
    }
    ScrollView {
      Text(prompt.text.isEmpty ? "ไม่ต้องอ่านออกเสียง" : prompt.text)
        .font(.system(size: long ? 26 : 32, weight: .medium))
        .multilineTextAlignment(long ? .leading : .center)
        .lineSpacing(long ? 9 : 7)
        .frame(maxWidth: .infinity, alignment: long ? .leading : .center)
        .frame(minHeight: long ? 280 : 145)
        .textSelection(.enabled)
    }
    .frame(maxHeight: .infinity)
    .id((session.speaker?.rawValue ?? "") + prompt.id)
    .padding().background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
    controls(for: prompt)
    Label("เก็บเสียงใน Mac เครื่องนี้เท่านั้น · เริ่มใช้ไมค์เมื่อกดอัด", systemImage: "lock")
      .font(.callout).foregroundStyle(.secondary)
    Divider()
    HStack {
      Button("ก่อนหน้า", systemImage: "chevron.left") { session.index -= 1 }
        .disabled(session.draft != nil || session.index == 0)
      Spacer()
      if session.draft != nil {
        Button("เก็บร่างเข้าคลัง") { session.discard() }
      } else if let next = session.nextMissing, next != session.index {
        Button("ไปบทที่ยังไม่ได้บันทึก") { session.index = next }
      }
      Spacer()
      Button("ถัดไป", systemImage: "chevron.right") { session.index += 1 }
        .disabled(session.draft != nil || session.index + 1 == session.prompts.count)
    }
    .disabled(session.phase != .idle)
  }

  private func label(_ prompt: Prompt) -> String {
    long ? prompt.category : prompt.id + " · " + prompt.category
  }

  private func time(_ value: TimeInterval, recording: Bool) -> String {
    if long {
      let clock = String(format: "%d:%02d", Int(value) / 60, Int(value) % 60)
      return recording ? clock + " / 10:00" : clock
    }
    return String(format: "%.1f", value) + (recording ? " / 19 วินาที" : " วินาที")
  }

  @ViewBuilder
  private func controls(for prompt: Prompt) -> some View {
    let original = session.savedURL(prompt.id)
    HStack(spacing: 14) {
      switch session.phase {
      case .requesting: Text("กำลังขอสิทธิ์ใช้ไมโครโฟน…")
      case .stopping: Text("กำลังตรวจไฟล์เสียง…")
      case .recording, .playing:
        let recording = session.phase == .recording
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
          Text(time(session.elapsed, recording: recording))
            .monospacedDigit()
        }
        Text(recording ? "กำลังอัดเสียง" : "กำลังเล่นเสียง")
        Button(recording ? "หยุดอัด" : "หยุดฟัง", systemImage: "stop.fill") { session.stop() }
          .buttonStyle(.borderedProminent).tint(recording ? .red : .accentColor)
      case .idle:
        Button(
          session.draft == nil && original == nil ? "เริ่มอัด" : "อัดใหม่", systemImage: "record.circle"
        ) {
          session.record()
        }
        .tint(.red).buttonStyle(.borderedProminent)
        if let original, session.saved.contains(prompt.id) {
          Button("ฟังไฟล์เดิม", systemImage: "play.fill") { session.play(original) }
        }
        if let draft = session.draft {
          Button("ฟังเสียงร่าง", systemImage: "play.fill") { session.play(draft) }
          Button(original == nil ? "บันทึกแล้วไปต่อ" : "บันทึกแทน…") {
            if original != nil { confirmReplace = true } else { session.accept(replacing: false) }
          }
          .buttonStyle(.borderedProminent)
          .confirmationDialog(
            "เก็บไฟล์เดิมไว้ใน archive แล้วใช้เสียงร่างแทนหรือไม่", isPresented: $confirmReplace,
            titleVisibility: .visible
          ) {
            Button("บันทึกแทน") { session.accept(replacing: true) }
            Button("ยกเลิก", role: .cancel) {}
          }
        } else {
          Text(long ? "หยุดอัตโนมัติที่ 10 นาที" : "หยุดอัตโนมัติที่ 19 วินาที")
            .foregroundStyle(.secondary)
        }
      }
    }
    .controlSize(.large)
  }
}

#if !RECORDER_TEST
  @main
  struct VoiceLab: App {
    @StateObject private var session = Session()
    init() { umask(0o077) }
    var body: some Scene {
      Window(
        session.mode.title, id: "recorder"
      ) {
        RecorderView(session: session)
      }
      .defaultSize(
        width: session.mode == .long ? 880 : 760, height: session.mode == .long ? 820 : 580
      )
      .windowResizability(.contentMinSize)
    }
  }
#endif
