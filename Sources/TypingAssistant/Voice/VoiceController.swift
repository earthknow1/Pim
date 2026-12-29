import CoreMedia
import Foundation
import TypingAssistantCore

struct VoiceStatus: Equatable, Sendable {
  enum Phase: Sendable { case preparing, listening, finishing }
  let engine: VoiceEngine
  let phase: Phase
}

@MainActor final class VoiceController {
  private let speech: VoiceSpeechSession
  private let latestEdit: @MainActor () -> CMTime?
  private let session: VoiceSession
  private let statusChanged: (VoiceStatus?) -> Void
  private let failure: (VoiceSpeechError) -> Void
  private let sounds: DictationSounds
  private var isListening = false
  private var request: (id: UUID, engine: VoiceEngine)?
  private var deadline: Task<Void, Never>?
  /// Why the field let no dictation start at the last attempt. The reason has been shown by then.
  private(set) var startFailure: VoiceSpeechError?
  var isActive: Bool { request != nil }
  var preview: TextSnapshot? { session.preview }
  var canUndo: Bool { session.canUndo }
  func undo() async -> Bool { await session.undo() }
  func invalidateUndo() { session.invalidateUndo() }

  func handle(_ action: VoiceInputAction, preferences: @autoclosure () -> VoicePreferences) {
    switch action {
    case .start, .startHold: start(preferences(), stopOnSilence: action != .startHold)
    case .stop: finish()
    case .cancel: cancel()
    case .edit:
      guard let request else { return }
      if deadline != nil {
        // Silence can end capture while the tap still delivers hands-free edits.
        Task { [weak self] in
          guard let self, self.request?.id == request.id else { return }
          await session.validateFinalEdit()
          closeIfFinished()
        }
        return
      }
      let areWordsLost = session.followCaret()
      guard session.isActive else {
        closeIfFinished()
        return
      }
      if areWordsLost { failure(.wordsLeftOut) }
      speech.restartDecoder(at: latestEdit() ?? CMClockGetTime(CMClockGetHostTimeClock()))
    case .interrupt: interrupt()
    }
  }

  init(
    field: any TextAccess, speech: VoiceSpeechSession,
    latestEdit: @escaping @MainActor () -> CMTime? = { nil }, mayWrite: @escaping () -> Bool,
    record: @escaping CommandTrace.Recorder, statusChanged: @escaping (VoiceStatus?) -> Void,
    failure: @escaping (VoiceSpeechError) -> Void, sounds: DictationSounds = .init()
  ) {
    self.sounds = sounds
    self.latestEdit = latestEdit
    session = VoiceSession(field: field, record: record, mayWrite: mayWrite, latestEdit: latestEdit)
    self.speech = speech
    self.statusChanged = statusChanged
    self.failure = failure
  }

  func start(_ preferences: VoicePreferences, stopOnSilence: Bool = true) {
    guard !isActive else { return }
    startFailure = nil
    guard preferences.enabled,
      let id = session.begin(engine: preferences.engine)
    else {
      report(nil)
      if preferences.enabled, let error = session.failure {
        startFailure = error
        failure(error)
      }
      return
    }
    request = (id, preferences.engine)
    report(VoiceStatus(engine: preferences.engine, phase: .preparing))
    speech.start(
      preferences, stopOnSilence: stopOnSilence, latestEdit: latestEdit,
      onFirstSamples: { [weak self] in
        guard let self, request?.id == id, deadline == nil else { return }
        report(VoiceStatus(engine: preferences.engine, phase: .listening))
      },
      onEvent: { [weak self] event in
        if event == .silence {
          if self?.request?.id == id { self?.finish() }
          return
        }
        guard let segment = self?.speech.segment else { return }
        Task { @MainActor [weak self] in
          guard let self, request?.id == id else { return }
          if speech.segment != segment, !event.isCaptureFailure { return }
          await session.receive(event, for: id)
          closeIfFinished()
        }
      })
  }

  func finish() {
    guard let request, deadline == nil, speech.finish() else { return }
    report(VoiceStatus(engine: request.engine, phase: .finishing))
    deadline = Task { [weak self] in
      try? await Task.sleep(for: .seconds(15))
      guard let self, !Task.isCancelled, self.request?.id == request.id else { return }
      interrupt()
      failure(.recognitionFailed)
    }
  }

  func cancel() {
    guard isActive else { return }
    session.cancel()
    close()
  }

  func interrupt() {
    session.interrupt()
    closeIfFinished()
  }

  func validateContext() {
    session.validateContext()
    closeIfFinished()
  }

  private func report(_ status: VoiceStatus?) {
    let listens = status?.phase == .listening
    if listens != isListening {
      isListening = listens
      if sounds.isOn(), let sound = sounds.play(listens ? .start : .stop), listens {
        speech.leaveOut(sound)
      }
    }
    statusChanged(status)
  }

  private func closeIfFinished() {
    guard !session.isActive, isActive else { return }
    close()
    if let error = session.failure { failure(error) }
  }

  private func close() {
    deadline?.cancel()
    deadline = nil
    request = nil
    speech.cancel()
    report(nil)
  }
}

extension VoiceSpeechError {
  var message: Localized {
    switch self {
    case .microphonePermission:
      Localized(
        "อนุญาตให้ Pim ใช้ไมโครโฟนในการตั้งค่าระบบ", "Allow microphone access for Pim in System Settings."
      )
    case .speechPermission:
      Localized(
        "อนุญาต “การรู้จำคำพูด” ให้ Pim ในการตั้งค่าระบบ",
        "Allow Speech Recognition for Pim in System Settings.")
    case .microphoneUnavailable:
      Localized(
        "Pim ฟังเสียงไม่ได้ ตรวจไมโครโฟนที่การตั้งค่า Pim › พิมพ์ด้วยเสียง",
        "Pim can’t hear you. Check the microphone in Pim Settings › Voice.")
    case .languageUnavailable:
      Localized(
        "ภาษานี้ยังใช้ถอดเสียงบน Mac เครื่องนี้ไม่ได้",
        "This language isn’t available for on-device dictation.")
    case .modelUnavailable:
      Localized(
        "โมเดลถอดเสียงไทย Lomasub ยังไม่พร้อม ตรวจการดาวน์โหลดที่การตั้งค่า Pim › พิมพ์ด้วยเสียง",
        "The Thai dictation model, Lomasub, isn’t ready. Check its download in Pim Settings › Voice."
      )
    case .recognitionFailed:
      Localized("ถอดเสียงไม่สำเร็จ ลองอีกครั้ง", "Couldn’t transcribe the audio. Try again.")
    case .lineBelow: S.lineBelow
    case .lineUnclear: S.lineUnclear
    case .singleLineOnly: S.singleLineOnly
    case .noFieldAnswer: S.noFieldAnswer
    case .fieldStoppedAnswering:
      Localized(
        "ช่องนี้ตอบช้าเกินไป Pim จึงหยุดพิมพ์ด้วยเสียง คำที่พิมพ์แล้วยังอยู่ในช่อง",
        "This field stopped answering, so dictation ended. The words so far are still there.")
    case .wordsLeftOut:
      Localized(
        "ช่องนี้ตอบช้าเกินไป คำที่พูดก่อนเลื่อนเคอร์เซอร์จึงไม่ได้ลงในช่อง พูดต่อได้เลย",
        "This field answered too slowly, so the words before your edit are missing. Dictation goes on."
      )
    }
  }
}
