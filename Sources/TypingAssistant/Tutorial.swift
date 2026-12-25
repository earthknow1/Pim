import AppKit
import SwiftUI

/// A word as it comes out on the wrong keyboard, and the word that was meant.
struct TutorialWord: Equatable, Sendable {
  let typed: String
  let meant: String

  static let thai = Self(typed: "l;ylfu", meant: "สวัสดี")
  static let english = Self(typed: "แนดดำำ", meant: "coffee")

  /// Begins with a word that the reader of this language can judge.
  static func inOrder(for language: AppLanguage) -> [Self] {
    language == .thai ? [thai, english] : [english, thai]
  }
}

enum TutorialLesson: Int, CaseIterable, Identifiable, Sendable {
  case layout, secondWord, translation, dictation

  var id: String { "\(self)" }
  var isWord: Bool { self == .layout || self == .secondWord }

  var title: Localized {
    switch self {
    case .layout, .secondWord:
      Localized("แก้ข้อความที่พิมพ์ผิดแป้น", "Fix keyboard layout")
    case .translation:
      Localized("แปลข้อความ", "Translate text")
    case .dictation:
      Localized("พิมพ์ด้วยเสียง", "Dictate")
    }
  }
}

enum TutorialStep: Equatable, Sendable {
  case ready, practiced, finished
}

struct TutorialShortcutHint: Equatable, Sendable {
  let key: String
  let caption: String
  let isConfigured: Bool
}

struct TutorialShortcuts: Equatable, Sendable {
  var layout: Shortcut
  var translation: Shortcut
  var voice: VoiceShortcuts

  @MainActor static func load(defaults: UserDefaults = .standard) -> TutorialShortcuts {
    TutorialShortcuts(
      layout: Preferences.shortcut(.layout, defaults: defaults),
      translation: Preferences.shortcut(.translation, defaults: defaults),
      voice: Preferences.voice(defaults: defaults).shortcuts)
  }

  private func binding(for lesson: TutorialLesson) -> (key: Shortcut, caption: Localized) {
    switch lesson {
    case .layout, .secondWord: (layout, Localized("ปุ่มลัดแก้ข้อความ", "Fix shortcut"))
    case .translation: (translation, Localized("ปุ่มลัดแปลภาษา", "Translate shortcut"))
    case .dictation where voice.hold != .unassigned:
      (voice.hold, Localized("กดค้างเพื่อพูด", "Hold to talk"))
    case .dictation where voice.twice != .unassigned:
      (voice.twice, Localized("กดสองครั้งเพื่อพูด", "Double-tap to talk"))
    case .dictation: (voice.single, Localized("แตะเพื่อเริ่มหรือจบ", "Tap to start or stop"))
    }
  }

  func shortcut(for lesson: TutorialLesson) -> Shortcut { binding(for: lesson).key }

  func hint(for lesson: TutorialLesson, language: AppLanguage) -> TutorialShortcutHint {
    let thai = language == .thai
    let (key, caption) = binding(for: lesson)
    guard key != .unassigned else {
      return TutorialShortcutHint(
        key: "—", caption: thai ? "ยังไม่ได้ตั้งปุ่มลัด" : "No shortcut set", isConfigured: false)
    }
    let label = lesson == .dictation ? key.voiceLabel(thai: thai) : key.label(thai: thai)
    return TutorialShortcutHint(
      key: label, caption: thai ? caption.th : caption.en, isConfigured: true)
  }

}

@MainActor struct TutorialState: Equatable {
  private(set) var lesson: TutorialLesson
  private var finished: Bool
  /// Only the two words. Pim asks for the permission after them.
  let firstRun: Bool
  // Retrying keeps the lesson in the completion history, but its draft has no result yet.
  private var attempts: [TutorialLesson: TutorialStep]
  var completed: Set<TutorialLesson> { Set(attempts.keys) }
  var step: TutorialStep { finished ? .finished : attempts[lesson] ?? .ready }
  var shortcuts: TutorialShortcuts

  init(
    lesson: TutorialLesson = .layout,
    step: TutorialStep = .ready,
    completed: Set<TutorialLesson> = [],
    shortcuts: TutorialShortcuts = .load(),
    firstRun: Bool = false
  ) {
    self.lesson = lesson
    self.firstRun = firstRun
    self.shortcuts = shortcuts
    finished = step == .finished
    attempts = Dictionary(uniqueKeysWithValues: completed.map { ($0, .practiced) })
    if !finished && (step == .practiced || completed.contains(lesson)) {
      attempts[lesson] = step
    }
  }

  private var lessons: [TutorialLesson] {
    TutorialLesson.allCases.filter { $0.isWord || !firstRun }
  }
  var isLastLesson: Bool { lesson == lessons.last }
  var showsResult: Bool { step == .practiced || step == .finished }
  var canGoBack: Bool { step == .finished || lesson != .layout }

  mutating func practice() {
    guard step == .ready else { return }
    attempts[lesson] = .practiced
  }

  mutating func retry() {
    guard step == .practiced else { return }
    attempts[lesson] = .ready
  }

  mutating func back() {
    switch step {
    case .finished:
      lesson = lessons.last ?? .layout
      finished = false
    case .ready, .practiced:
      guard let previous = TutorialLesson(rawValue: lesson.rawValue - 1) else { return }
      lesson = previous
    }
  }

  /// The two words are one subject, so Skip leaves both.
  mutating func skip() { advance { !$0.isWord } }

  mutating func next() {
    guard step == .practiced else { return }
    advance { _ in true }
  }

  private mutating func advance(to accepts: (TutorialLesson) -> Bool) {
    guard !finished else { return }
    guard let next = lessons.first(where: { $0.rawValue > lesson.rawValue && accepts($0) }) else {
      finish()
      return
    }
    lesson = next
  }

  mutating func finish() {
    finished = true
  }

  mutating func replay() {
    lesson = .layout
    finished = false
    attempts.removeAll()
  }
}

enum TutorialStyle {
  static let oat = Color(red: 245 / 255, green: 241 / 255, blue: 231 / 255)
  static let charcoal = Color(red: 36 / 255, green: 34 / 255, blue: 38 / 255)
  static let size = CGSize(width: 600, height: 520)
}

@MainActor final class Tutorial: NSObject, NSWindowDelegate {
  private let ai: AIService
  init(ai: AIService) { self.ai = ai }

  static let size = TutorialStyle.size
  static let menuTitle = Localized("แนะนำวิธีใช้ Pim…", "Pim Tutorial…")
  static let windowTitle = Localized("แนะนำวิธีใช้ Pim", "Pim Tutorial")

  static func makeWindow(rootView: TutorialView) -> NSWindow {
    let window = TutorialWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    window.live = rootView.live
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.title = windowTitle.s
    window.setAccessibilityIdentifier("tutorial.window")
    window.standardWindowButton(.miniaturizeButton)?.isHidden = true
    window.standardWindowButton(.zoomButton)?.isHidden = true
    window.isMovableByWindowBackground = true
    window.backgroundColor = .windowBackgroundColor
    let host = NSHostingView(rootView: rootView)
    host.sizingOptions = []
    host.safeAreaRegions = []
    window.contentView = host
    window.center()
    return window
  }

  private(set) var window: NSWindow?
  private var onEnd: (() -> Void)?
  var activate: @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) }

  /// `onEnd` runs once, however the person leaves the practice of the first run.
  func show(firstRun: Bool = false, onEnd: (() -> Void)? = nil) {
    if window == nil {
      let window = Self.makeWindow(
        rootView: TutorialView(state: TutorialState(firstRun: firstRun), ai: ai) { [weak self] in
          self?.window?.close()
        })
      window.delegate = self
      self.window = window
      self.onEnd = onEnd
    }
    activate()
    window?.makeKeyAndOrderFront(nil)
  }

  /// Closes the window without going on to the next step. True if that ended a first run.
  @discardableResult func dismiss() -> Bool {
    let firstRun = onEnd != nil
    onEnd = nil
    window?.close()
    return firstRun
  }

  func bringBackFirstRun() -> Bool {
    guard window != nil, onEnd != nil else { return false }
    show()
    return true
  }

  func windowWillClose(_ notification: Notification) {
    window = nil
    let end = onEnd
    onEnd = nil
    end?()
  }
}

struct TutorialView: View {
  @State private var state: TutorialState
  @State private var savedShortcuts = TutorialShortcuts.load()
  private let onClose: (() -> Void)?
  let live: TutorialLive
  @State private var saved: [TutorialLesson: (draft: String?, original: String?)] = [:]
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @State private var chord = TutorialChord()
  @State private var keys = TutorialPhysicalKeys()
  @State private var draft: String?
  @State private var original: String?
  @State private var holding: Task<Void, Never>?
  @State private var feedback: String?

  init(
    state: TutorialState = TutorialState(), ai: AIService = AIService(),
    live: TutorialLive? = nil, onClose: (() -> Void)? = nil
  ) {
    _state = State(initialValue: state)
    self.onClose = onClose
    self.live =
      live
      ?? TutorialLive { text in
        try await ai.perform(.translation, text: text, options: Preferences.aiOptions()).text
      }
  }

  private var hint: TutorialShortcutHint {
    state.shortcuts.hint(for: state.lesson, language: Preferences.resolvedLanguage)
  }

  private var targets: [Int64] { state.shortcuts.keyCodes(for: state.lesson) }

  private func perform(_ change: (inout TutorialState) -> Void) {
    withAnimation(reduceMotion ? nil : .spring(duration: 0.58, bounce: 0.12)) {
      chord = TutorialChord()
      feedback = nil
      change(&state)
    }
  }

  private func resetKeys() {
    holding?.cancel()
    holding = nil
    keys = TutorialPhysicalKeys()
  }

  private func navigate(_ change: (inout TutorialState) -> Void) {
    resetKeys()
    var next = state
    change(&next)
    if next.firstRun, next.step == .finished {
      live.cancel()
      onClose?()
      return
    }
    if state.step != .finished { saved[state.lesson] = (live.output ?? draft, original) }
    live.cancel()
    perform(change)
    draft = saved[state.lesson]?.draft
    original = saved[state.lesson]?.original
  }

  private func cancelRequest() {
    if let partial = live.output { draft = partial }
    live.cancel()
    resetKeys()
    chord = TutorialChord()
  }

  private func practice(holding: Bool = false) {
    chord = TutorialChord()
    if live.phase.recording {
      live.stopVoice()
      return
    }
    guard !live.phase.busy else { return }
    feedback = nil
    if state.showsResult {
      draft = original
      live.cancel()
      resetKeys()
      perform { $0.retry() }
      return
    }
    original = draft
    switch state.lesson {
    case .layout, .secondWord:
      let text = draft ?? word.typed
      guard let result = TutorialPhysicalKeys.fix(text), result != text else {
        feedback =
          Localized("ลองพิมพ์ข้อความที่ผิดแป้นก่อน", "Type a message in the wrong layout first.").s
        return
      }
      if draft != nil { draft = result }
      perform { $0.practice() }
    case .translation: live.translate(draft ?? "")
    case .dictation:
      live.startVoice(Preferences.voice(), prefix: draft ?? "", stopOnSilence: !holding)
      if case .failed = live.phase { resetKeys() }
    }
  }

  private func handle(_ event: NSEvent) -> Bool {
    let type: CGEventType =
      event.type == .flagsChanged ? .flagsChanged : event.type == .keyDown ? .keyDown : .keyUp
    let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
    let repeated = type == .keyDown && event.isARepeat
    let isReturn =
      type == .keyDown && event.keyCode == 36 && flags.intersection(Shortcut.modifierMask).isEmpty
    if type == .keyDown, event.keyCode == 53, live.phase.busy {
      cancelRequest()
      return true
    }
    if type == .keyDown, event.keyCode == 53, state.firstRun {
      if !repeated { navigate { $0.skip() } }
      return true
    }
    if isReturn {
      if live.phase.recording {
        live.stopVoice()
        return true
      }
      if live.phase == .finishing { return true }
    }
    let reply = keys.receive(
      type, key: Int64(event.keyCode), flags: flags, repeated: repeated, lesson: state.lesson,
      shortcuts: state.shortcuts)
    switch reply {
    case .pass:
      if isReturn {
        if !repeated {
          if state.showsResult {
            navigate { $0.next() }
          } else if state.lesson != .dictation {
            practice()
          }
        }
        return true
      }
      return false
    case .consume: return true
    case .stop:
      live.stopVoice()
      return type != .flagsChanged
    case .cancel:
      cancelRequest()
      return true
    case .interrupt:
      if live.phase.recording { cancelRequest() }
      return false
    case .practice:
      if !state.showsResult || state.lesson.isWord { practice() } else { resetKeys() }
      return true
    case .hold(let id):
      guard !state.showsResult else {
        resetKeys()
        return true
      }
      holding?.cancel()
      holding = Task { @MainActor in
        do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
        guard !state.showsResult, keys.startHold(id) else { return }
        practice(holding: true)
      }
      return true
    }
  }

  private var word: TutorialWord {
    TutorialWord.inOrder(for: Preferences.resolvedLanguage)[state.lesson == .layout ? 0 : 1]
  }

  private var sample: String {
    guard state.lesson.isWord else { return "" }
    return state.showsResult ? word.meant : word.typed
  }

  /// What VoiceOver reads after each step with a word.
  var spoken: String {
    let parts =
      state.showsResult
      ? [draft ?? sample, instruction] : [instruction, hint.isConfigured ? hint.key : ""]
    return Announcement.spoken(parts.joined(separator: " "))
  }

  private var instruction: String {
    switch live.phase {
    case .translating: return Localized("กำลังแปลบน Mac เครื่องนี้…", "Translating on this Mac…").s
    case .preparing: return Localized("กำลังเตรียมไมโครโฟน…", "Preparing the microphone…").s
    case .listening: return Localized("กำลังฟัง พูดได้เลย", "Listening… Speak now.").s
    case .finishing: return Localized("กำลังถอดเสียง…", "Finishing transcription…").s
    case .failed(let message): return message
    default: break
    }
    if let feedback { return feedback }
    if state.step == .finished {
      return Localized("เปิดดูอีกครั้งได้จากเมนู Pim", "Replay anytime from the Pim menu.").s
    }
    if state.showsResult {
      switch state.lesson {
      case .layout, .secondWord:
        return Localized(
          "กดปุ่มลัดซ้ำภายใน 60 วินาทีเพื่อคืนข้อความเดิม หรือกด Return เพื่อไปต่อ",
          "Press again within 60 seconds to undo, or press Return to continue."
        ).s
      case .translation:
        return Localized("แปลแล้ว กด Return เพื่อไปบทถัดไป", "Translated. Press Return to continue.").s
      case .dictation:
        return Localized("ถอดเสียงแล้ว กด Return เพื่อจบบทเรียน", "Transcribed. Press Return to finish.")
          .s
      }
    }
    if !hint.isConfigured {
      return Localized(
        "ยังไม่มีปุ่มลัด ลองใช้ปุ่มด้านล่างได้เลย",
        "No shortcut set. Use the button below."
      ).s
    }
    switch state.lesson {
    case .dictation:
      return Localized(
        "ใช้ปุ่มลัดหรือกดเริ่มพูดเพื่อเปิดไมโครโฟน",
        "Use your shortcut or Start speaking to turn on the microphone."
      ).s
    case .translation:
      return Localized(
        "พิมพ์ข้อความ แล้วกดปุ่มลัดหรือ Return เพื่อแปล",
        "Type a message, then use the shortcut or Return to translate."
      ).s
    case .layout, .secondWord:
      if draft == nil {
        return Localized(
          "ตั้งใจพิมพ์ “%@” แต่ลืมสลับแป้น กดปุ่มลัดพร้อมกันแล้ว Pim จะแก้ให้",
          "You meant “%@” but forgot to switch keyboards. Press the shortcut and Pim fixes it."
        )(word.meant)
      }
      return Localized(
        "พิมพ์เองหรือใช้ข้อความนี้ แล้วกดปุ่มลัดพร้อมกัน",
        "Type your own message or use this one, then press the shortcut."
      ).s
    }
  }

  private func runAction() {
    if live.phase.processing {
      cancelRequest()
    } else {
      practice()
    }
  }

  private var nextTitle: String {
    if !state.isLastLesson { return Localized("ถัดไป", "Next").s }
    return state.firstRun
      ? Localized("ใช้ในแอปอื่น", "Use in other apps").s : Localized("จบบทเรียน", "Finish").s
  }

  private var title: String {
    state.firstRun
      ? Localized("ลืมสลับแป้น ไม่ต้องพิมพ์ใหม่", "Forgot to switch keyboards? Don’t retype.").s
      : state.lesson.title.s
  }

  private var actionTitle: String {
    if live.phase.processing { return Localized("ยกเลิก", "Cancel").s }
    if live.phase.recording { return Localized("หยุดพูด", "Stop").s }
    switch state.lesson {
    case .layout, .secondWord: return Localized("แก้ภาษา", "Fix layout").s
    case .translation: return Localized("แปลข้อความ", "Translate").s
    case .dictation: return Localized("เริ่มพูด", "Start speaking").s
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 24) {
        if state.step == .finished {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 76, weight: .medium)).foregroundStyle(
              scheme == .dark ? SettingsStyle.blush : SettingsStyle.cherry)
          Text(Localized("จบการฝึกแล้ว", "Tutorial complete").s)
            .font(.title.bold()).foregroundStyle(.primary)
            .accessibilityIdentifier("tutorial.finish.title")
        } else {
          TutorialComposer(
            lesson: state.lesson, expanded: state.showsResult,
            editor: TutorialEditor(
              sample: sample, draft: live.output ?? draft, expanded: state.showsResult,
              help: state.lesson.isWord ? spoken : instruction,
              edit: { text in
                if live.phase != .idle { cancelRequest() }
                draft = text
                feedback = nil
                if state.showsResult { perform { $0.retry() } }
              }, handle: handle,
              resetKeys: {
                if live.phase.holdsSpeech {
                  cancelRequest()
                } else {
                  resetKeys()
                }
              }))
          if !targets.isEmpty {
            HStack(spacing: 10) {
              ForEach(targets, id: \.self) { code in
                let selected = keys.down.contains(code) || chord.pressed.contains(code)
                Button {
                  if chord.press(code, targets: targets) { practice() }
                } label: {
                  Text(TutorialChord.label(code))
                }
                .buttonStyle(TutorialKeyStyle(selected: selected, compact: state.showsResult))
                .disabled(selected || (live.phase.busy && !live.phase.recording))
                .accessibilityIdentifier("tutorial.key.\(code)")
              }
            }
            .frame(height: 74)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .padding(.top, 36)
      .overlay(alignment: .top) {
        PimWordmark().frame(width: 56).padding(.top, 23).accessibilityHidden(true)
      }
      .background(scheme == .dark ? TutorialStyle.charcoal : TutorialStyle.oat)
      .clipped()
      VStack(spacing: 7) {
        if state.step != .finished {
          HStack(spacing: 8) {
            Text(title).font(.system(size: 18, weight: .semibold))
            if hint.isConfigured && (state.lesson == .dictation || targets.isEmpty) {
              Text(state.lesson == .dictation ? hint.key + " · " + hint.caption : hint.key)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary).accessibilityLabel(hint.caption + " " + hint.key)
                .accessibilityIdentifier("tutorial.shortcut")
            }
          }
        }
        HStack(spacing: 8) {
          if live.phase == .listening {
            Image(systemName: "waveform").foregroundStyle(.red).accessibilityHidden(true)
          } else if live.phase.busy {
            ProgressView().controlSize(.small).accessibilityHidden(true)
          }
          Text(instruction).font(.system(size: 13)).foregroundStyle(.secondary)
            .multilineTextAlignment(.center).lineLimit(2)
        }
        HStack {
          if state.canGoBack {
            Button {
              navigate { $0.back() }
            } label: {
              Image(systemName: "chevron.left").frame(width: 28, height: 28).contentShape(Circle())
            }
            .buttonStyle(.plain).background(.quaternary, in: Circle())
            .accessibilityLabel(Localized("ย้อนกลับ", "Back").s)
            .accessibilityIdentifier("tutorial.back")
          }
          Spacer()
          if state.step == .ready || state.lesson.isWord && state.step == .practiced {
            Button {
              navigate { $0.skip() }
            } label: {
              HStack(spacing: 6) {
                Text(Localized("ข้าม", "Skip").s)
                if state.firstRun { Text("esc").font(.system(size: 11, weight: .light)) }
              }
              .padding(.vertical, 6).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .keyboardShortcut(state.firstRun ? .cancelAction : nil)
            .accessibilityLabel(Localized("ข้าม", "Skip").s)
            .accessibilityIdentifier("tutorial.skip")
          }
        }
        .frame(height: 34)
        .overlay { actions }
        .padding(.top, 10)
      }
      .padding(.horizontal, 22).frame(maxWidth: .infinity).frame(height: 146)
      .background(Color(nsColor: .windowBackgroundColor))
    }
    .frame(width: TutorialStyle.size.width, height: TutorialStyle.size.height)
    .ignoresSafeArea()
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
      guard let window = $0.object as? TutorialWindow, window.live === live else { return }
      let shortcuts = TutorialShortcuts.load()
      guard shortcuts != savedShortcuts else { return }
      savedShortcuts = shortcuts
      resetKeys()
      chord = TutorialChord()
      state.shortcuts = shortcuts
    }
    .onChange(of: live.phase) { _, phase in
      switch phase {
      case .completed:
        draft = live.output
        resetKeys()
        perform { $0.practice() }
      case .failed:
        resetKeys()
      default: break
      }
    }
    .onChange(of: spoken) { _, text in
      if state.lesson.isWord, state.step != .finished {
        Announcement.post(text, interrupts: false)
      }
    }
    .onDisappear {
      live.cancel()
      resetKeys()
    }
  }

  private var actions: some View {
    HStack(spacing: 12) {
      switch state.step {
      case .ready:
        Button(actionTitle, action: runAction)
          .keyboardShortcut(state.firstRun ? .defaultAction : nil)
          .accessibilityIdentifier("tutorial.practice")
      case .practiced:
        Button(Localized("ลองอีกครั้ง", "Try again").s) { practice() }
          .buttonStyle(TutorialButton(primary: false)).accessibilityIdentifier("tutorial.retry")
        Button(nextTitle) { navigate { $0.next() } }
          .keyboardShortcut(state.firstRun ? .defaultAction : nil)
          .accessibilityIdentifier(state.isLastLesson ? "tutorial.finish" : "tutorial.next")
      case .finished:
        Button(Localized("เล่นอีกครั้ง", "Replay").s) {
          saved.removeAll()
          navigate { $0.replay() }
        }
        .buttonStyle(TutorialButton(primary: false)).accessibilityIdentifier("tutorial.replay")
        Button(Localized("เสร็จสิ้น", "Done").s) { onClose?() }.accessibilityIdentifier(
          "tutorial.done")
      }
    }.buttonStyle(TutorialButton(primary: true))
  }
}

private struct TutorialButton: ButtonStyle {
  let primary: Bool
  @State private var hovering = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .semibold))
      .padding(.horizontal, 18).frame(height: 33)
      .foregroundStyle(primary ? Color.white : Color.primary)
      .background(
        primary ? SettingsStyle.cherry : Color.primary.opacity(0.08),
        in: Capsule()
      )
      .brightness(configuration.isPressed ? -0.1 : hovering ? 0.06 : 0)
      .onHover { hovering = $0 }
      .offset(y: configuration.isPressed ? 1 : 0)
  }
}

extension TutorialShortcuts {
  func keyCodes(for lesson: TutorialLesson) -> [Int64] {
    let target = shortcut(for: lesson)
    guard target != .unassigned else { return [] }
    let flags = CGEventFlags(rawValue: target.modifiers)
    var keys: [Int64] = []
    if flags.contains(.maskControl) { keys.append(59) }
    if flags.contains(.maskAlternate) { keys.append(58) }
    if flags.contains(.maskShift) { keys.append(56) }
    if flags.contains(.maskCommand) { keys.append(55) }
    if !keys.contains(target.key) { keys.append(target.key) }
    return keys
  }
}

struct TutorialChord {
  private(set) var pressed: Set<Int64> = []

  mutating func press(_ key: Int64, targets: [Int64]) -> Bool {
    guard targets.contains(key), pressed.insert(key).inserted else { return false }
    return pressed.count == targets.count
  }

  @MainActor static func label(_ key: Int64) -> String {
    switch key {
    case 56: "⇧ shift"
    case 51: "⌫ delete"
    case 59: "⌃ control"
    case 58: "⌥ option"
    case 55: "⌘ command"
    case 63: "fn"
    case 61: "⌥ right"
    case 62: "⌃ right"
    default: Shortcut(key: key, flags: []).label(thai: Preferences.resolvedLanguage == .thai)
    }
  }
}

private struct TutorialKeyStyle: ButtonStyle {
  let selected: Bool
  let compact: Bool
  @State private var hovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    let down = selected || configuration.isPressed
    let cap = RoundedRectangle(cornerRadius: compact ? 9 : 14, style: .continuous)
    configuration.label
      .font(.system(size: compact ? 13 : 17, weight: .medium))
      .foregroundStyle(down ? .white : SettingsStyle.cherry)
      .padding(.horizontal, compact ? 12 : 16)
      .frame(minWidth: compact ? 40 : 67, minHeight: compact ? 35 : 58)
      .background((down ? SettingsStyle.cherry : Color.white).gradient, in: cap)
      .overlay(
        cap.strokeBorder(
          down ? .white.opacity(0.55) : SettingsStyle.cherry.opacity(hovered ? 0.85 : 0.22),
          lineWidth: 1.5)
      )
      .background(
        cap.fill(
          down
            ? TutorialStyle.charcoal : Color(red: 0.82, green: 0.72, blue: 0.73)
        ).offset(y: down ? 2 : 5)
      )
      .shadow(color: .black.opacity(0.22), radius: down ? 3 : 7, y: down ? 3 : 8)
      .offset(y: down ? 3 : hovered ? -2 : 0)
      .onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: selected)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
  }
}

private struct TutorialComposer: View {
  let lesson: TutorialLesson
  let expanded: Bool
  let editor: TutorialEditor

  var body: some View {
    editor.overlay(alignment: .topLeading) {
      if editor.sample.isEmpty && (editor.draft ?? "").isEmpty {
        Text(
          lesson == .translation
            ? Localized("พิมพ์ข้อความที่จะแปล", "Type something to translate").s
            : Localized("ข้อความจากเสียงจะปรากฏที่นี่", "Your transcript will appear here").s
        )
        .font(.system(size: 18)).foregroundStyle(TutorialStyle.charcoal.opacity(0.7))
        .allowsHitTesting(false)
      }
    }
    .padding(.horizontal, 24).padding(.vertical, 21)
    .frame(width: expanded ? 510 : 410, height: expanded ? 156 : 116)
    .background {
      RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.white)
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tutorial.sample.\(lesson.id)")
  }
}
