import CoreMedia
import Foundation
import TypingAssistantCore

enum VoiceSpeechEvent: Sendable, Equatable {
  case ready
  case partial(String)
  case final(String)
  case failure(VoiceSpeechError)
  case silence

  var isCaptureFailure: Bool {
    guard case .failure(let error) = self else { return false }
    return error != .recognitionFailed
  }
}

enum VoiceSpeechError: String, Error, Sendable {
  case microphonePermission, speechPermission, microphoneUnavailable, languageUnavailable
  case modelUnavailable, recognitionFailed
  /// See the same cases of `CommandStatus`.
  case lineBelow, lineUnclear, singleLineOnly, noFieldAnswer
  /// The field did not answer in time while some words were in it already.
  case fieldStoppedAnswering
  /// An edit has moved the caret while words were waiting for the field. The dictation goes on.
  case wordsLeftOut

  init(refusal: CommandStatus) {
    self =
      switch refusal {
      case .lineBelow: .lineBelow
      case .lineUnclear: .lineUnclear
      case .singleLineOnly, .caretElsewhere: .singleLineOnly
      default: .noFieldAnswer
      }
  }
}

@MainActor final class VoiceSession {
  private let field: any TextAccess
  private let record: CommandTrace.Recorder
  private var owned: TextSnapshot?
  private var trace: CommandTrace?
  private var writing = false
  private var queued: VoiceSpeechEvent?
  private(set) var failure: VoiceSpeechError?
  private var following: UUID?
  private var recordedPreview = false
  private var recordedReady = false
  private var undoDeadline: ContinuousClock.Instant?
  private let undoDuration: Duration
  /// A text that a slow field has not let in yet, and how long Pim tries again.
  private var waiting: (event: VoiceSpeechEvent, until: ContinuousClock.Instant)?
  private let patience: Duration
  /// Some words that were heard are not in the field, because it has not answered since.
  private var isBehind = false
  private var expiry: Task<Void, Never>?

  private let mayWrite: () -> Bool
  private let latestEdit: () -> CMTime?
  private var deliveredEdit: CMTime?
  private var editPending: Bool { latestEdit() != deliveredEdit }
  var isActive: Bool { trace != nil }

  init(
    field: any TextAccess, record: @escaping CommandTrace.Recorder = { _ in },
    mayWrite: @escaping () -> Bool = { true }, latestEdit: @escaping () -> CMTime? = { nil },
    undoDuration: Duration = .seconds(60), patience: Duration = .seconds(2)
  ) {
    self.patience = patience
    self.undoDuration = undoDuration
    self.mayWrite = mayWrite
    self.latestEdit = latestEdit
    self.field = field
    self.record = record
  }

  var preview: TextSnapshot? {
    guard isActive, !writing, let owned, !owned.text.isEmpty else { return nil }
    return owned
  }

  func validateContext() {
    let valid: Bool
    if let following {
      valid = insertion(in: following) != nil
    } else if let owned {
      // A write can temporarily change the selection, never the target field.
      valid =
        writing || editPending
        ? field.context?.origin == owned.context.origin : field.matches(owned)
    } else {
      return
    }
    // A read that ran out of time says nothing about the field. Every write checks it again.
    if valid || field.isSilent
      || (FocusedElement.isInputQuery && FocusedElement.timedOutInCurrentBudget)
    {
      return
    }
    interrupt()
  }

  private func insertion(in origin: UUID? = nil) -> TextSnapshot? {
    guard let context = field.context, origin == nil || context.origin == origin,
      context.selection.length == 0, field.read(context.selection, in: context.origin) == ""
    else { return nil }
    return TextSnapshot(context: context, range: context.selection, text: "")
  }

  /// Whether words were still waiting for the field. They have lost their place now.
  @discardableResult func followCaret() -> Bool {
    guard isActive else { return false }
    isBehind = hasWaitingWords
    // The event tap sees the key before the editor has applied it. Resolve the new
    // insertion point when speech arrives, always within the original field.
    deliveredEdit = latestEdit()
    following = owned?.context.origin ?? following
    owned = nil
    if queued?.isCaptureFailure != true { queued = nil }
    validateContext()
    defer { isBehind = false }
    return isActive && isBehind
  }

  private var hasWaitingWords: Bool {
    switch queued {
    case .partial, .final: isBehind || field.isSilent
    default: isBehind
    }
  }

  func validateFinalEdit() async {
    // With capture closed there is no next segment to follow to another caret.
    guard owned != nil else {
      interrupt()
      return
    }
    deliveredEdit = latestEdit()
    validateContext()
    await drain()
  }

  func interrupt(_ status: CommandStatus = .stale) {
    // A key, a click or another field takes the place of words that a slow field has not let in.
    if isActive, status == .stale, hasWaitingWords { failure = problem(for: .noFieldAnswer) }
    queued = nil
    following = nil
    trace?.finish(status)
    trace = nil
    invalidateUndo()
  }

  func begin(engine: VoiceEngine) -> UUID? {
    guard trace == nil else { return nil }
    failure = nil
    invalidateUndo()
    let trace = CommandTrace(stage: .replacement, record: record)
    trace.event.action = "voice"
    trace.event.model = engine.rawValue
    guard let insertion = insertion() else {
      trace.end(.blocked)
      return nil
    }
    // A preview is replaced many times. Say no before the first word, not after it.
    if let refusal = field.refusal(toReplace: insertion) {
      failure = VoiceSpeechError(refusal: refusal)
      trace.finish(refusal)
      return nil
    }
    self.trace = trace
    deliveredEdit = latestEdit()
    recordedPreview = false
    recordedReady = false
    waiting = nil
    isBehind = false
    following = nil
    owned = insertion
    return trace.event.traceID
  }

  func receive(_ event: VoiceSpeechEvent, for id: UUID) async {
    guard trace?.event.traceID == id else { return }
    if !event.isCaptureFailure || !editPending {
      if case .final = queued { return }
      if case .failure = queued { return }
    }
    queued = event
    await drain()
  }

  private func drain() async {
    guard !writing else { return }
    writing = true
    // A live edit discards the old segment. A finishing edit can still verify it.
    while let update = queued, !editPending || update.isCaptureFailure {
      queued = nil
      await apply(update)
    }
    writing = false
  }

  private func apply(_ event: VoiceSpeechEvent) async {
    guard let trace else { return }
    switch event {
    case .failure(let problem):
      failure = problem
      trace.endVoice(problem)
      self.trace = nil
      owned = nil
      following = nil
    case .ready:
      if !recordedReady { trace.milestone(.capture, .ready) }
      recordedReady = true
    case .partial(let raw), .final(let raw):
      if let following, let insertion = insertion(in: following) {
        owned = insertion
        self.following = nil
      }
      guard mayWrite(), let owned, field.matches(owned) else {
        let isSilent = field.isSilent
        if isSilent { isBehind = true }
        // Once words have waited, a field that has changed meanwhile is no reason to say nothing. Pim
        // itself can have changed it: a selection that it asked for comes when the field goes on.
        guard mayWrite(), isBehind else {
          interrupt()
          return
        }
        if isSilent, await waitForField(with: event) { return }
        stop(.noFieldAnswer)
        return
      }
      if let text = cleaned(raw), !owned.text.utf16.elementsEqual(text.utf16) {
        let common = commonPrefixLength(owned.text, text)
        let range = NSRange(
          location: owned.range.location + common, length: owned.range.length - common)
        let suffix = TextSnapshot(
          context: owned.context, range: range,
          text: (owned.text as NSString).substring(from: common))
        guard
          let added = FieldText((text as NSString).substring(from: common), for: field)
        else {
          interrupt(.failed)
          return
        }
        let write = await field.replace(
          suffix, with: added, caret: .endOfResult,
          mayBegin: {
            self.trace === trace && self.following == nil && !self.editPending && self.mayWrite()
          })
        if case .unverified = write {
          if (self.owned?.context.origin ?? following) == owned.context.origin {
            interrupt(.unverified)
            if field.isSilent { failure = .fieldStoppedAnswering }
          }
          return
        }
        guard self.trace === trace else {
          // A new gesture can begin before the cancelled write publishes its caret.
          if case .written(let result) = write, self.owned?.context == owned.context {
            self.owned = TextSnapshot(
              context: result.context, range: result.context.selection, text: "")
          }
          return
        }
        guard following == nil else { return }
        if case .refused(let reason) = write {
          if reason == .noFieldAnswer, await waitForField(with: event) { return }
          stop(reason)
          return
        }
        guard case .written(let result) = write else {
          if editPending {
            if queued == nil { queued = event }
            return
          }
          if field.isSilent {
            if await waitForField(with: event) { return }
            stop(.noFieldAnswer)
            return
          }
          self.trace = nil
          trace.end(.blocked)
          keepUndo(of: owned)
          return
        }
        let full = NSRange(location: owned.range.location, length: common + result.range.length)
        self.owned = TextSnapshot(
          context: result.context, range: full,
          text: (owned.text as NSString).substring(to: common) + result.text)
        if !recordedPreview { trace.milestone(.preview, .inserted) }
        recordedPreview = true
      }
      isBehind = false
      if case .final = event {
        if editPending {
          queued = event
          return
        }
        self.trace = nil
        if self.owned?.text.isEmpty == false {
          offerUndo()
          trace.finish(.replaced)
        } else {
          trace.end(.noText)
        }
      }
    case .silence: break
    }
  }

  /// Ends the dictation and says why. The words so far stay, and so does their Undo.
  private func stop(_ reason: CommandStatus) {
    // A wait can end after another event has ended the dictation.
    guard trace != nil else { return }
    let written = owned
    failure = problem(for: reason)
    interrupt(reason)
    keepUndo(of: written)
  }

  private func problem(for reason: CommandStatus) -> VoiceSpeechError {
    recordedPreview && reason == .noFieldAnswer
      ? .fieldStoppedAnswering : VoiceSpeechError(refusal: reason)
  }

  private func keepUndo(of written: TextSnapshot?) {
    owned = written?.text.isEmpty == false ? written : nil
    if owned != nil { offerUndo() }
  }

  /// Nothing was sent, so the text can wait for a field that is only slow. False once it has waited
  /// long enough and no later text can bring its words.
  private func waitForField(with event: VoiceSpeechEvent) async -> Bool {
    isBehind = true
    let now = ContinuousClock.now
    if waiting?.event != event { waiting = (event, now + patience) }
    if let waiting, now < waiting.until {
      if queued == nil { queued = event }
      try? await Task.sleep(for: .milliseconds(100))
      return true
    }
    waiting = nil
    if case .partial = event { return true }
    return false
  }

  private func offerUndo() {
    let deadline = ContinuousClock.now.advanced(by: undoDuration)
    undoDeadline = deadline
    expiry = Task { [weak self] in
      do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
      self?.invalidateUndo()
    }
  }

  private func commonPrefixLength(_ previous: String, _ text: String) -> Int {
    // Most partials append exact bytes. A mark or joiner can still extend the last character.
    var previous = previous
    var text = text
    let matches = previous.withUTF8 { prefix in text.withUTF8 { $0.starts(with: prefix) } }
    if matches {
      let end = text.utf8.index(text.startIndex, offsetBy: previous.utf8.count)
      if String.Index(end, within: text) != nil { return previous.utf16.count }
    }
    var common = 0
    for (a, b) in zip(previous, text) {
      guard a.utf16.elementsEqual(b.utf16) else { break }
      common += a.utf16.count
    }
    return common
  }

  // A quoted example or a real Thai verb is more important than dropping every hesitation.
  private func cleaned(_ raw: String) -> String? {
    guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    // A terminal prompt is one line. Keep the words, a line break would run them.
    let raw = field.isTerminal ? String(raw.map { $0.isNewline ? " " : $0 }) : raw
    guard raw.contains("เอ่อ"), !raw.contains(where: { "\"“”'‘’".contains($0) }) else { return raw }
    return raw.replacingOccurrences(
      of: #"(?<!\S)(?<!น้ำ )(?<!น้ำตา )(?<!คำว่า )(?<!พูดว่า )เอ่อ+(?! (?:ล้น|ท่วม|ขึ้น|คลอ|ออก|ระเหย))(?: |$)"#,
      with: "", options: .regularExpression)
  }

  func invalidateUndo() {
    expiry?.cancel()
    expiry = nil
    undoDeadline = nil
    if trace == nil { owned = nil }
  }

  var canUndo: Bool {
    guard let undoDeadline, ContinuousClock.now < undoDeadline else { return false }
    // A claimed utterance still owns duplicate shortcuts until the deletion finishes.
    guard let owned else { return true }
    return mayStillShow(owned)
  }

  private func mayStillShow(_ written: TextSnapshot) -> Bool {
    field.matches(written) || field.isSilent
  }

  func undo() async -> Bool {
    guard let owned else { return canUndo }
    guard canUndo, let deadline = undoDeadline else {
      invalidateUndo()
      return false
    }
    self.owned = nil
    let result = await field.replace(
      owned, with: .empty, caret: .endOfResult,
      mayBegin: { self.undoDeadline == deadline && ContinuousClock.now < deadline })
    if undoDeadline == deadline {
      let nothingSent =
        switch result {
        case .notStarted, .refused: true
        case .written, .unverified, .sourceChanged: false
        }
      if nothingSent, ContinuousClock.now < deadline, mayStillShow(owned) {
        self.owned = owned
      } else {
        invalidateUndo()
      }
    }
    if case .written = result { return true }
    return false
  }

  func cancel() { interrupt(.cancelled) }
}
