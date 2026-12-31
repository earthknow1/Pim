import AVFoundation
import Speech
import SwiftUI

extension VoiceEngine {
  var title: String {
    switch self {
    case .apple: "Apple Speech"
    case .lomasub: "Lomasub MLX INT8"
    }
  }
}

extension VoiceLanguage {
  @MainActor var title: String {
    switch self {
    case .system: Localized("ตามภาษาของ Mac", "Mac language").s
    case .thai: Localized("ไทย", "Thai").s
    case .english: Localized("อังกฤษ (สหรัฐฯ)", "English (US)").s
    }
  }
}

extension Shortcut {
  @MainActor var voiceTitle: String {
    self == .unassigned
      ? Localized("เพิ่ม…", "Add…").s : voiceLabel(thai: Preferences.resolvedLanguage == .thai)
  }

  func voiceLabel(thai: Bool) -> String {
    switch self {
    case .fn: "Fn"
    case .rightOption: thai ? "Option ขวา" : "Right Option"
    case .rightControl: thai ? "Control ขวา" : "Right Control"
    default: label(thai: thai)
    }
  }
}

enum VoiceAccess: String {
  case microphone, speech

  enum Status {
    case notDetermined, authorized, denied, restricted
  }

  var status: Status {
    switch self {
    case .microphone:
      switch AVCaptureDevice.authorizationStatus(for: .audio) {
      case .authorized: .authorized
      case .denied: .denied
      case .notDetermined: .notDetermined
      default: .restricted
      }
    case .speech:
      switch SFSpeechRecognizer.authorizationStatus() {
      case .authorized: .authorized
      case .denied: .denied
      case .notDetermined: .notDetermined
      default: .restricted
      }
    }
  }

  @MainActor var item: SettingsItem {
    let name: Localized
    let detail: Localized
    switch self {
    case .microphone:
      name = Localized("ไมโครโฟน", "Microphone")
      detail = Localized("รับเสียงเมื่อคุณเริ่มพิมพ์ด้วยเสียง", "Capture audio when you dictate.")
    case .speech:
      name = Localized("การรู้จำคำพูด", "Speech Recognition")
      detail = Localized(
        "ใช้ Apple Speech ถอดเสียงบน Mac", "Transcribe on this Mac with Apple Speech.")
    }
    return SettingsItem(
      id: .voicePermission(self), title: name.s, detail: detail.s,
      keywords: [name.th, name.en, "สิทธิ์" + name.th, name.en + " permission"])
  }

  @MainActor var actionTitle: String {
    switch self {
    case .microphone: Localized("เปิดการตั้งค่าไมโครโฟน…", "Open Microphone Settings…").s
    case .speech: Localized("เปิดการตั้งค่าการรู้จำคำพูด…", "Open Speech Recognition Settings…").s
    }
  }

  @MainActor func open() {
    let pane = self == .microphone ? "Microphone" : "SpeechRecognition"
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!)
  }
}

extension SettingsModel {
  func refreshVoice() {
    microphones = VoiceSpeechSession.microphones()
    refreshVoiceAccess()
    if voice.engine == .lomasub { voiceAssets.refresh() }
  }

  var voicePermissions: [VoiceAccess] {
    if #unavailable(macOS 26), voice.engine == .apple { return [.microphone, .speech] }
    return [.microphone]
  }

  var deniedVoiceAccess: VoiceAccess? {
    voicePermissions.first { voiceAccess[$0] == .denied || voiceAccess[$0] == .restricted }
  }

  func refreshVoiceAccess() {
    guard voice.enabled else {
      if !voiceAccess.isEmpty { voiceAccess = [:] }
      return
    }
    let updated = Dictionary(
      uniqueKeysWithValues: voicePermissions.map { ($0, readVoiceAccess($0)) })
    if voiceAccess != updated { voiceAccess = updated }
  }

  func voiceGroups(forSearch: Bool) -> [Group] {
    let transcription = Localized("การถอดเสียง", "Transcription").s
    let master = SettingsItem(
      id: .voiceEnabled, title: Localized("เปิดใช้การพิมพ์ด้วยเสียง", "Enable dictation").s,
      detail: voice.enabled
        ? Localized("ประมวลผลเสียงบน Mac เครื่องนี้", "Audio is processed on this Mac.").s
        : Localized(
          "พูดแทนการพิมพ์ในแอปต่าง ๆ ประมวลผลเสียงบน Mac เครื่องนี้",
          "Speak instead of typing in any app. Audio is processed on this Mac."
        ).s,
      keywords: ["Dictation", "Enable dictation", "เปิดใช้การพิมพ์ด้วยเสียง", "พิมพ์ด้วยเสียง"])
    guard voice.enabled else { return [(transcription, [master])] }
    let apple = voice.engine == .apple
    let input = SettingsItem(
      id: .voiceMicrophone, title: Localized("ไมโครโฟน", "Microphone").s,
      detail: voiceAccess[.microphone] == .notDetermined && deniedVoiceAccess == nil
        ? Localized(
          "Pim จะขอใช้ไมโครโฟนเมื่อเริ่มพูดครั้งแรก",
          "Pim asks for microphone access the first time you dictate."
        ).s : nil,
      keywords: ["Microphone", "ไมค์", "ไมโครโฟน"])
    return [
      (
        transcription,
        [
          master,
          .init(
            id: .voiceEngine, title: Localized("ถอดเสียงด้วย", "Transcribe with").s,
            keywords: VoiceEngine.allCases.map(\.title) + ["Apple Dictation"]),
          .init(
            id: .voiceModelName,
            title: Localized(
              "แสดงสถานะและชื่อโมเดลขณะพูด",
              "Show status and model name while dictating"
            ).s,
            keywords: ["ชื่อโมเดล", "model name", "engine name"]),
        ]
          + (apple
            ? [
              .init(
                id: .voiceLanguage, title: Localized("ภาษาที่พูด", "Spoken language").s,
                detail: Localized(
                  "Mac อาจต้องดาวน์โหลดภาษาเมื่อใช้ครั้งแรก",
                  "Your Mac may need to download the language on first use."
                ).s)
            ] : []) + [
            .init(
              id: .voiceAssets, title: SettingsPane.localModels.title,
              detail: apple ? nil : voiceAssets.status.detail)
          ]
      ),
      (
        Localized("ไมโครโฟนและปุ่มลัด", "Microphone & shortcuts").s,
        [
          input,
          .init(
            id: .voiceShortcuts, title: S.shortcuts.s,
            detail: forSearch ? nil : voice.shortcuts.summary),
        ]
      ),
    ]
  }

  var voiceShortcutItems: [SettingsItem] {
    [
      .init(
        id: .voiceShortcut(.hold), title: Localized("กดค้างเพื่อพูด", "Hold to talk").s,
        keywords: ["Fn", "Globe", "Push to talk", voice.shortcuts.hold.voiceTitle]),
      .init(
        id: .voiceShortcut(.twice),
        title: Localized("กดสองครั้งเพื่อพูดต่อเนื่อง", "Double-tap for hands-free").s,
        detail: Localized("กดอีกครั้งเพื่อจบ", "Press once more to finish.").s,
        keywords: ["Fn", "Globe", voice.shortcuts.twice.voiceTitle]),
      .init(
        id: .voiceShortcut(.single),
        title: Localized("กดครั้งเดียวเพื่อเริ่มหรือจบ", "Single-tap to start or stop").s,
        keywords: [voice.shortcuts.single.voiceTitle]),
    ]
  }
}

extension VoiceShortcuts {
  static var appleDictationUsesDoubleFn: Bool {
    let enabled = CFPreferencesCopyAppValue(
      "Dictation Enabled" as CFString, "com.apple.assistant.support" as CFString)
    let fnAction = CFPreferencesCopyAppValue(
      "AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString)
    return enabled as? Bool == true && fnAction as? Int == 3
  }

  @MainActor var summary: String {
    var names = [String]()
    if hold != .unassigned {
      names.append(Localized("กด \(hold.voiceTitle) ค้าง", "Hold \(hold.voiceTitle)").s)
    }
    if twice != .unassigned {
      names.append(Localized("กด \(twice.voiceTitle) สองครั้ง", "Double-tap \(twice.voiceTitle)").s)
    }
    if single != .unassigned {
      names.append(Localized("แตะ \(single.voiceTitle)", "Tap \(single.voiceTitle)").s)
    }
    return names.isEmpty
      ? Localized("ยังไม่ได้ตั้งปุ่มลัด", "No shortcuts set").s : names.joined(separator: " · ")
  }
}

extension VoiceAssetStatus {
  @MainActor var detail: String {
    switch self {
    case .unsupported:
      Localized("ต้องใช้ Mac ที่มี Apple Silicon", "Requires a Mac with Apple silicon.").s
    case .notInstalled:
      Localized(
        "ดาวน์โหลดครั้งแรกประมาณ 337 MB จากนั้นใช้แบบออฟไลน์ได้",
        "Download about 337 MB once for offline use."
      ).s
    case .downloading: Localized("กำลังดาวน์โหลดและตรวจไฟล์…", "Downloading and verifying files…").s
    case .ready: Localized("พร้อมใช้งานบนเครื่อง", "Available on this Mac.").s
    case .failed:
      Localized(
        "ดาวน์โหลดหรือตรวจไฟล์ไม่สำเร็จ ลองอีกครั้ง",
        "Couldn’t download or verify the model. Try again."
      ).s
    case .spaceNeeded:
      Localized("พื้นที่ไม่พอ เพิ่มพื้นที่ว่างแล้วลองอีกครั้ง", "Free up space on this Mac and try again.").s
    }
  }
}

extension SettingsView {
  @ViewBuilder func voiceControl(_ item: SettingsItem) -> some View {
    switch item.id {
    case .voiceEngine:
      choice(
        item.title, model.voice.engine,
        set: { engine in
          model.editVoice { $0.engine = engine }
          if model.voice.engine == .lomasub { model.voiceAssets.refresh() }
        }
      ) { $0.title }
      .disabled(model.voice.engine == .apple && model.voiceAssets.isRemoving)
      .accessibilityIdentifier("voice.engine")
    case .voiceLanguage:
      choice(
        item.title, model.voice.language,
        set: { language in
          model.editVoice { $0.language = language }
        }
      ) { $0.title }
      .accessibilityIdentifier("voice.language")
    case .voiceMicrophone:
      Picker(
        item.title,
        selection: Binding(
          get: { model.voice.microphoneID },
          set: { id in
            model.editVoice { $0.microphoneID = id }
          })
      ) {
        Text(Localized("ตามระบบ", "System default").s).tag(nil as String?)
        if let current = model.voice.microphoneID,
          !model.microphones.contains(where: { $0.id == current })
        {
          Text(Localized("ไม่ได้เชื่อมต่อ", "Not connected").s).tag(Optional(current))
        }
        ForEach(model.microphones) { mic in Text(mic.name).tag(Optional(mic.id)) }
      }
      .settingsPicker()
      .accessibilityIdentifier("voice.microphone")
    case .voiceAssets:
      Button(Localized("เปิด…", "Open…").s) {
        model.revealRow(model.voice.engine == .lomasub ? .lomasubModel : .appleModelInfo)
      }.accessibilityIdentifier("voice.assets.library")
    case .voiceShortcuts:
      Button(S.openShortcuts.s) {
        model.select(.shortcuts)
        model.revealRow(.voiceShortcut(.hold))
      }.accessibilityIdentifier("voice.shortcuts")
    default: EmptyView()
    }
  }

  func voiceShortcutControl(_ gesture: VoiceGesture, item: SettingsItem) -> some View {
    let current = model.voice.shortcuts[gesture]
    let title = model.recording == item.id ? S.recording.s : current.voiceTitle
    return Menu(title) {
      Button(Localized("กำหนดปุ่มเอง…", "Record Shortcut…").s) { model.record(item.id) }
      Divider()
      ForEach([Shortcut.fn, .rightOption, .rightControl], id: \.key) { key in
        Button(key.voiceTitle) { model.assign(key, to: item.id) }
      }
      if current != .unassigned {
        Divider()
        Button(Localized("ปิด", "Off").s) { model.assign(.unassigned, to: item.id) }
      }
    }
    .accessibilityLabel(Text(S.shortcutFor(item.title)))
    .accessibilityValue(Text(title))
    .accessibilityIdentifier("voice.shortcut.\(gesture.rawValue)")
  }

  private var doubleFnConflict: Bool {
    model.voice.enabled && model.voice.shortcuts.twice == .fn && model.appleDictationUsesDoubleFn
  }

  @ViewBuilder var voiceShortcutWarning: some View {
    if doubleFnConflict {
      Label(
        Localized(
          "กด Fn สองครั้งอาจเริ่มทั้ง Pim และการป้อนตามคำบอกของ Mac เลือกปุ่มอื่นให้ Pim เช่น Option ขวา",
          "Pressing Fn twice may start both Pim and Apple Dictation. Choose another key for Pim, such as Right Option."
        ).s, systemImage: "exclamationmark.triangle"
      )
      .font(SettingsStyle.detail)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("voice.doubleFnWarning")
      if model.pane == .shortcuts {
        Button(Localized("เปิดการตั้งค่าแป้นพิมพ์ของ Mac…", "Open Mac Keyboard Settings…").s) {
          NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
        }
        .controlSize(.small)
        .accessibilityIdentifier("voice.keyboardSettings")
      }
    }
  }

  @ViewBuilder var voiceShortcutHelp: some View {
    Text(
      Localized(
        "กด Esc เพื่อหยุดและเก็บข้อความที่แสดงไว้",
        "Esc stops dictation and keeps the text shown."
      ).s
    )
    .settingsDetail()
    if model.voice.shortcuts.contains(.fn) && !doubleFnConflict {
      DisclosureGroup(
        Localized("ถ้า Fn เริ่มฟังมากกว่าหนึ่งแอป", "If Fn starts dictation in another app").s
      ) {
        Text(
          Localized(
            "เปลี่ยนปุ่มของ Apple ในการตั้งค่าระบบ → แป้นพิมพ์ → การป้อนตามคำบอก → ปุ่มลัด หากใช้ ChatGPT หรือ Gemini ให้เปลี่ยนปุ่มในแอปนั้น หรือเลือกปุ่มอื่นให้ Pim",
            "Change Apple’s shortcut in System Settings → Keyboard → Dictation → Shortcut. For ChatGPT or Gemini, change the shortcut in that app or choose another key for Pim."
          ).s
        ).settingsDetail()
      }
      .font(SettingsStyle.detail)
      .accessibilityIdentifier("voice.fnConflict")
    } else if !doubleFnConflict && model.voice.enabled {
      Text(
        Localized(
          "ถ้าแอปอื่นเริ่มฟังด้วย ให้เลือกปุ่มที่ใช้เฉพาะกับ Pim",
          "If another app also starts listening, choose a shortcut only Pim uses."
        ).s
      ).settingsDetail()
    }
  }
}
