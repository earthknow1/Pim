import Foundation
import Observation
import TypingAssistantCore

/// One request owns the practice editor. A cancelled provider may still deliver callbacks.
@Observable @MainActor final class TutorialLive {
  enum Phase: Equatable {
    case idle, translating, preparing, listening, finishing, completed
    case failed(String)

    var recording: Bool { self == .preparing || self == .listening }
    var processing: Bool { self == .translating || self == .finishing }
    var busy: Bool { recording || processing }
    var holdsSpeech: Bool { recording || self == .finishing }
  }

  private(set) var phase = Phase.idle
  private(set) var output: String?
  private let translateText: @MainActor (String) async throws -> String
  private let speech: VoiceSpeechSession
  private let record: CommandTrace.Recorder
  private var active: CommandTrace?
  private var work: Task<Void, Never>?

  init(
    speech: VoiceSpeechSession = VoiceSpeechSession(),
    record: @escaping CommandTrace.Recorder = { $0.record() },
    translate: @escaping @MainActor (String) async throws -> String
  ) {
    self.speech = speech
    self.record = record
    self.translateText = translate
  }

  func cancel() {
    let trace = active
    active = nil
    work?.cancel()
    work = nil
    if phase.holdsSpeech { speech.cancel() }
    trace?.end(.cancelled)
    output = nil
    phase = .idle
  }

  func translate(_ text: String, enabled: Bool = Preferences.aiEnabled()) {
    cancel()
    let trace = CommandTrace(.translation, record: record)
    guard enabled else {
      trace.end(.blocked)
      phase = .failed(
        Localized("เปิด AI ในการตั้งค่าเพื่อแปลข้อความ", "Enable AI in Settings to translate.").s)
      return
    }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      trace.end(.noText)
      phase = .failed(Localized("พิมพ์ข้อความที่ต้องการแปลก่อน", "Enter some text to translate.").s)
      return
    }
    guard Command.translation.acceptsSourceLength(text) else {
      trace.end(.tooLong)
      phase = .failed(CommandStatus.modelInputTooLong.message)
      return
    }
    active = trace
    phase = .translating
    work = Task { [weak self, translateText] in
      do {
        try Task.checkCancellation()
        let result = try await CommandTrace.$current.withValue(trace) {
          try await translateText(text)
        }
        guard let self, self.active === trace else { return }
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          throw TranslationFailure.invalidResult
        }
        self.output = result
        trace.finish(.resultReady)
        self.phase = .completed
      } catch {
        guard let self, self.active === trace else { return }
        let status = (error as? CommandStatus) ?? (error as? TranslationFailure)?.status ?? .failed
        trace.finish(status)
        self.phase = .failed(status.message)
      }
      self?.active = nil
      self?.work = nil
    }
  }

  func startVoice(_ preferences: VoicePreferences, prefix: String, stopOnSilence: Bool = true) {
    cancel()
    let trace = CommandTrace(stage: .capture, record: record)
    trace.event.action = "voice"
    trace.event.model = preferences.engine.rawValue
    guard preferences.enabled else {
      trace.end(.blocked)
      phase = .failed(
        Localized("เปิดพิมพ์ด้วยเสียงในการตั้งค่าเพื่อเริ่มพูด", "Enable Voice in Settings to dictate.").s)
      return
    }
    phase = .preparing
    active = trace
    speech.start(
      preferences, stopOnSilence: stopOnSilence,
      onFirstSamples: { [weak self] in
        guard let self, self.active === trace, self.phase == .preparing else { return }
        self.phase = .listening
        trace.milestone(.capture, .ready)
      },
      onEvent: { [weak self] event in
        guard let self, self.active === trace else { return }
        switch event {
        case .ready: return
        case .partial(let text):
          if !text.isEmpty { self.output = prefix + text }
        case .silence: self.stopVoice()
        case .failure(let error): self.failVoice(error)
        case .final(let text):
          if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            trace.end(.noText)
            self.output = nil
            self.phase = .failed(
              Localized("ไม่ได้ยินเสียงพูด ลองอีกครั้ง", "No speech detected. Try again.").s)
          } else {
            self.output = prefix + text
            trace.end(.recognized)
            self.phase = .completed
          }
          self.releaseSpeech()
        }
      })
  }

  func stopVoice() {
    guard phase.recording, let trace = active else { return }
    phase = .finishing
    guard speech.finish(), active === trace else { return }
    work = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(15)) } catch { return }
      guard let self, self.active === trace else { return }
      self.failVoice(.recognitionFailed)
    }
  }

  private func failVoice(_ error: VoiceSpeechError) {
    active?.endVoice(error)
    output = nil
    phase = .failed(error.message.s)
    releaseSpeech()
  }

  private func releaseSpeech() {
    active = nil
    work?.cancel()
    work = nil
    speech.cancel()
  }
}
