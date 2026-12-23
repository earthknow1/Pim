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
  private var request: (id: UUID, engine: VoiceEngine)?
  private var deadline: Task<Void, Never>?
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
      session.followCaret()
      guard session.isActive else {
        close()
        return
      }
      speech.restartDecoder(at: latestEdit() ?? CMClockGetTime(CMClockGetHostTimeClock()))
    case .interrupt: interrupt()
    }
  }

  init(
    field: any TextAccess, speech: VoiceSpeechSession,
    latestEdit: @escaping @MainActor () -> CMTime? = { nil }, mayWrite: @escaping () -> Bool,
    record: @escaping CommandTrace.Recorder, statusChanged: @escaping (VoiceStatus?) -> Void,
    failure: @escaping (VoiceSpeechError) -> Void
  ) {
    self.latestEdit = latestEdit
    session = VoiceSession(field: field, record: record, mayWrite: mayWrite, latestEdit: latestEdit)
    self.speech = speech
    self.statusChanged = statusChanged
    self.failure = failure
  }

  func start(_ preferences: VoicePreferences, stopOnSilence: Bool = true) {
    guard !isActive else { return }
    guard preferences.enabled,
      let id = session.begin(engine: preferences.engine)
    else {
      statusChanged(nil)
      return
    }
    request = (id, preferences.engine)
    statusChanged(VoiceStatus(engine: preferences.engine, phase: .preparing))
    speech.start(
      preferences, stopOnSilence: stopOnSilence, latestEdit: latestEdit,
      onFirstSamples: { [weak self] in
        guard let self, request?.id == id, deadline == nil else { return }
        statusChanged(VoiceStatus(engine: preferences.engine, phase: .listening))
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
    statusChanged(VoiceStatus(engine: request.engine, phase: .finishing))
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
    if isActive { close() }
  }

  func validateContext() {
    session.validateContext()
    if isActive && !session.isActive { close() }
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
    statusChanged(nil)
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
        "อนุญาตการรู้จำเสียงพูดให้ Pim ในการตั้งค่าระบบ",
        "Allow Speech Recognition for Pim in System Settings.")
    case .microphoneUnavailable:
      Localized(
        "ตรวจสอบไมโครโฟนที่เลือกในพิมพ์ด้วยเสียง", "Check the microphone selected in Voice settings.")
    case .languageUnavailable:
      Localized(
        "ภาษานี้ยังใช้ถอดเสียงบน Mac เครื่องนี้ไม่ได้",
        "This language isn’t available for on-device dictation.")
    case .modelUnavailable:
      Localized(
        "ตรวจสอบการดาวน์โหลด Lomasub ในพิมพ์ด้วยเสียง", "Check the Lomasub download in Voice settings.")
    case .recognitionFailed:
      Localized("ถอดเสียงไม่สำเร็จ ลองอีกครั้ง", "Couldn’t transcribe the audio. Try again.")
    }
  }
}
