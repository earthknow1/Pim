import AppKit
import Carbon
import TypingAssistantCore

@MainActor final class LabsSuggestions {
  private let input: InputMonitor
  private let record: LabsRecord
  private let parts: SuggestionSession.Parts
  private(set) var session: SuggestionSession?
  private var starting: Task<Void, Never>?

  init(
    input: InputMonitor, record: LabsRecord = .shared,
    parts: SuggestionSession.Parts = .init()
  ) {
    self.input = input
    self.record = record
    self.parts = parts
  }

  func update() {
    guard record.needsEngine else { return stop() }
    if let session {
      session.installKeys()
      return
    }
    guard starting == nil else { return }
    record.status = .loading
    starting = Task { [weak self, parts] in
      let engine = await parts.loadEngine()
      guard let self, !Task.isCancelled else { return }
      starting = nil
      guard engine != nil || record.spellingEnabled else {
        record.status = .noEngine
        return
      }
      let session = SuggestionSession(engine: engine, input: input, record: record, parts: parts)
      self.session = session
      session.start()
    }
  }

  func stop() {
    starting?.cancel()
    starting = nil
    session?.stop()
    session = nil
    record.status = .off
  }
}

enum SuggestionOutcome: String {
  case lineCancelled, lineStale, lineUncertain, lineKept, lineSwitched, lineSwitchFailed
}

/// Owns replay, the visible offer and its single reversible write for the focused field.
@MainActor final class SuggestionSession {
  struct Screen: Sendable {
    let whole: CGRect
    /// Without the menu bar and the Dock.
    let usable: CGRect
  }

  /// What the session gets from macOS and from the app in front.
  struct Parts {
    var loadEngine: @Sendable () async -> LayoutEngine? = {
      await Task.detached(priority: .userInitiated) { LayoutEngine.shipped() }.value
    }
    var makeReader: @MainActor () -> SuggestionReader = { SuggestionReader() }
    var makeDisplay: @MainActor () -> any SuggestionDisplay = { SuggestionLine() }
    var makeSpellingDisplay: @MainActor () -> any SpellingDisplay = { SpellingPanel() }
    var keyTable: @MainActor () -> KeyTable? = { KeyTable.installed() }
    var layout: @MainActor () -> KeyboardLayout? = {
      Keyboard.currentID.flatMap(KeyboardLayout.init(sourceID:))
    }
    var uncertain: @MainActor () -> Void = {}
    weak var commands: CommandController?
    var beginAcceptance: @MainActor () -> @MainActor (SuggestionOutcome) -> Void = { { _ in } }
    var select: @MainActor (KeyboardLayout) -> Bool = {
      Keyboard.select(Keyboard.sourceID(for: $0))
    }
    var bundle: @MainActor (pid_t) -> String? = {
      NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
    }
    var secureInput: @MainActor () -> Bool = { IsSecureEventInputEnabled() }
    /// Nil for Pim itself, and while a panel such as Spotlight has the keyboard. A silent
    /// macOS costs this question its own pause, never the commands and the typing.
    var front: @MainActor () -> (pid: pid_t, name: String)? = {
      guard let app = FocusedElement.withIndicatorBudget({ KeyboardFocus.app }),
        app.processIdentifier != ProcessInfo.processInfo.processIdentifier
      else { return nil }
      return (app.processIdentifier, app.localizedName ?? app.bundleIdentifier ?? "?")
    }
    var coverage: @MainActor (pid_t, Bool) -> SuggestionReader.Coverage? = { pid, enabled in
      guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return nil }
      return Self.coverage(for: Bundle(url: url), webEditors: enabled)
    }
    var prepareFocus: @MainActor (pid_t) -> Void = { pid in
      _ = FocusedElement.withIndicatorBudget { FocusedElement.of(pid: pid) }
    }
    var screens: @MainActor () -> [Screen] = {
      let screens = NSScreen.screens
      guard let top = screens.first?.frame.maxY else { return [] }
      func fromTop(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: top - box.maxY, width: box.width, height: box.height)
      }
      return screens.map { Screen(whole: fromTop($0.frame), usable: fromTop($0.visibleFrame)) }
    }
    var now: @MainActor () -> ContinuousClock.Instant = { .now }
    var pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// Tells about input sources and the lock.
    var system: NotificationCenter = DistributedNotificationCenter.default()
    var workspace = NSWorkspace.shared.notificationCenter

    @MainActor static func coverage(for app: Bundle?, webEditors: Bool) -> SuggestionReader
      .Coverage?
    {
      guard let app, let id = app.bundleIdentifier, !AccessibilityText.isTerminal(bundle: id)
      else { return nil }
      let types = app.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]] ?? []
      let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
      if schemes.contains(where: { ["http", "https"].contains($0.lowercased()) }) {
        return webEditors ? .webOnly : nil
      }
      return webEditors ? .extended : .native
    }
  }

  /// The last answer of the engine, and the text it is about.
  private struct Latest {
    let paragraph: SuggestionReader.Paragraph
    let field: UUID
    let revision: Int
    let question: LayoutQuestion
    let answer: LayoutAnswer
    var ranges: [NSRange] = []
  }

  private struct Shown {
    let word: Suggestion.Word
    var content: SuggestionLineContent
    let width: CGFloat
    /// The word and the caret as they were at the rest.
    let target: SuggestionReader.Target
    let letters: Int
    var place: SuggestionReader.Place
    /// How many keys the place knows about.
    var keys: Int
  }

  private enum Edit {
    case layout(SentenceEdit)
    case spelling(SpellingEdit)
  }

  private struct SpellingList: Equatable {
    let rows: [SpellingRow]
    let scene: SuggestionScene
    let avoiding: CGRect?
  }

  private let engine: LayoutEngine?
  private let input: InputMonitor
  private let record: LabsRecord
  private let parts: Parts
  private let reader: SuggestionReader
  private lazy var display: any SuggestionDisplay = {
    let display = parts.makeDisplay()
    display.onPress = { [weak self] in self?.pressed($0) }
    hasDisplay = true
    return display
  }()
  private var hasDisplay = false
  private lazy var spellingDisplay: any SpellingDisplay = {
    let display = parts.makeSpellingDisplay()
    display.onAction = { [weak self] id, action in self?.chose(action, id) }
    return display
  }()
  private var observers: [NotificationObservers] = []
  private lazy var check = RepeatingCheck(
    every: 0.1, while: { [weak self] in self?.needsCheck ?? false },
    check: { [weak self] in self?.tick() })

  /// Is a word of the text left anywhere here?
  var holdsText: Bool {
    pending != nil || latest != nil || shown != nil || !counted.isEmpty || spelling != nil
      || engineKnowsText
  }

  /// Counts the interruptions. Whatever began before the last one is worthless.
  private var epoch = 0
  private var keys = 0
  private var letters = 0
  private var app: (pid: pid_t, name: String) = (0, "")
  private var mode: DetectionMode?
  private var checksSpelling = false
  private var isReading: Bool { mode != nil || checksSpelling }
  private var writable = false
  var ownsAuto: Bool {
    mode == .auto && writable && input.keyHistory.withLock { $0?.isOpen == true }
  }
  private var pending:
    (
      edit: Edit, layout: KeyboardLayout?, ticket: InputMonitor.EditTicket,
      until: ContinuousClock.Instant, spellingUndo: SpellingEdit?
    )?
  /// What Auto writes if Return comes now.
  private var ready: (edit: SentenceEdit, ticket: InputMonitor.ReturnTicket)?
  private var writing = false
  private var latest: Latest?
  private var shown: Shown?
  private static let maxLagRetries = 4
  private var placement = SuggestionPlacement()
  private var counted: Set<SentenceEdit.Occurrence> = []
  /// The unanswered words of the current sentence. They outlive the key history.
  private var spelling: SpellingReview?
  private var hasSpelling: Bool { spelling?.items.isEmpty == false }
  private var spellingList: SpellingList?
  private var spellingReturnsAt: ContinuousClock.Instant?
  private var spellingRestsAt: ContinuousClock.Instant?
  private var typedAt: ContinuousClock.Instant?
  private var ticks = 0
  /// When the line comes back after a scroll.
  private var returnsAt: ContinuousClock.Instant?
  private var tries = 0
  private var lagRetries = 0
  private var engineKnowsText = false
  private var pendingJobs = 0
  private var isFollowing = false
  private(set) var look: Task<Void, Never>?
  /// The engine needs its questions in order, so everything that asks it stands in one row.
  private(set) var work: Task<Void, Never>?
  /// Reasons why nobody can be typing in a field.
  private var away: Set<String> = []

  init(engine: LayoutEngine?, input: InputMonitor, record: LabsRecord, parts: Parts) {
    self.engine = engine
    self.input = input
    self.record = record
    self.parts = parts
    reader = parts.makeReader()
  }

  // MARK: Start and stop

  func start() {
    input.onSentenceCommand = { [weak self] id in self?.take(id) }
    input.onReturn = { [weak self] id, done in
      guard let self else { return done() }
      fixBeforeReturn(id, done: done)
    }
    input.onKeyNews = { [weak self] in self?.heard($0) }
    let changed = kTISNotifySelectedKeyboardInputSourceChanged as String
    let enabled = kTISNotifyEnabledKeyboardInputSourcesChanged as String
    observers = [
      NotificationObservers(
        [changed, enabled, "com.apple.screenIsLocked", "com.apple.screenIsUnlocked"]
          .map { Notification.Name($0) }, in: parts.system
      ) { [weak self] note in
        let name = note.name.rawValue
        MainActor.assumeIsolated {
          switch name {
          case changed: self?.layoutChanged()
          case enabled: self?.installKeys()
          default: self?.setAway("lock", name == "com.apple.screenIsLocked")
          }
        }
      },
      NotificationObservers(
        [
          NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
          NSWorkspace.sessionDidResignActiveNotification,
          NSWorkspace.sessionDidBecomeActiveNotification,
          NSWorkspace.activeSpaceDidChangeNotification,
        ], in: parts.workspace
      ) { [weak self] note in
        let name = note.name
        MainActor.assumeIsolated {
          switch name {
          case NSWorkspace.willSleepNotification: self?.setAway("sleep", true)
          case NSWorkspace.didWakeNotification: self?.setAway("sleep", false)
          case NSWorkspace.sessionDidResignActiveNotification: self?.setAway("session", true)
          case NSWorkspace.sessionDidBecomeActiveNotification: self?.setAway("session", false)
          // The line would stand over the windows of the other Space.
          default: self?.input.note(.interruption)
          }
        }
      },
    ]
    installKeys()
  }

  func stop() {
    epoch += 1
    observers = []
    look?.cancel()
    input.keyHistory.withLock { history in
      history?.forget()
      history = nil
    }
    input.onKeyNews = { _ in }
    input.onSentenceCommand = { _ in }
    input.onReturn = { _, done in done() }
    forgetText()
    check.stop()
    // The session stays until the engine has forgotten the text, and then both go.
    Task {
      await work?.value
      await engine?.reset()
      await reader.forget()
      engineKnowsText = false
    }
  }

  /// A history needs to know what each key types, and both layouts have to be installed for that.
  func installKeys() {
    let table = parts.keyTable()
    let layout = parts.layout()
    input.keyHistory.withLock { history in
      history?.forget()
      history = table.map { KeyHistory(table: $0, layout: layout) }
    }
    interrupted()
    if table == nil {
      look?.cancel()
      record.status = .noLayouts
    }
  }

  func layoutChanged() {
    guard let layout = parts.layout() else {
      input.note(.layout(nil))
      return input.note(.interruption)
    }
    if !isReading { lookSoon() }
    input.note(.layout(layout))
    if pending?.layout != layout {
      clearOffer()
      if shown?.place.marks.isEmpty == true { draw(isResting: false) }
    }
  }

  /// The Mac sleeps, the screen is locked, or another user has it.
  func setAway(_ reason: String, _ isAway: Bool) {
    if isAway { away.insert(reason) } else { away.remove(reason) }
    input.note(.interruption, at: parts.now())
  }

  // MARK: What the event tap says

  private func heard(_ news: InputMonitor.KeyNews) {
    defer { check.update() }
    if news.isInterrupted { return interrupted() }
    if news.keys > 0 {
      lagRetries = 0
      typedAt = parts.now()
      clearOffer()
      returnsAt = nil
    }
    keys += news.keys
    letters += news.letters
    if news.hasScrolled, spellingList != nil {
      hideSpelling()
      spellingReturnsAt = parts.now().advanced(by: KeyHistory.rest)
    }
    if news.hasScrolled, shown != nil { return stepAside() }
    guard news.keys > 0, let shown else { return }
    guard caret(of: shown) >= NSMaxRange(shown.target.range) else {
      // Somebody deletes the word itself.
      latest = nil
      return hide()
    }
    draw(isResting: false)
    follow()
  }

  private func interrupted() {
    epoch += 1
    mode = nil
    checksSpelling = false
    writable = false
    forgetText()
    if engineKnowsText { enqueue { await $0.resetEngine() } }
    lookSoon()
  }

  private func resetEngine() async {
    await engine?.reset()
    engineKnowsText = false
  }

  private func forgetText() {
    forgetLayout()
    spelling = nil
    spellingReturnsAt = nil
    spellingRestsAt = nil
    typedAt = nil
    hideSpelling()
  }

  private func expire() {
    guard hasSpelling else { return input.note(.interruption) }
    input.keyHistory.withLock { $0?.forget() }
    forgetLayout()
    if engineKnowsText { busy { await $0.resetEngine() } }
  }

  private func forgetLayout() {
    forgetReady()
    hide()
    latest = nil
    returnsAt = nil
    lagRetries = 0
    counted = []
  }

  private func enqueue(_ job: @escaping @MainActor (SuggestionSession) async -> Void) {
    work = Task { [weak self, work] in
      await work?.value
      guard let self else { return }
      await job(self)
    }
  }

  // MARK: The field

  /// The app needs a moment to move the caret or the focus. Several clicks and keys share one look.
  private func lookSoon() {
    look?.cancel()
    // A click into Settings ends the suggestion too, and there somebody reads how it went.
    if !away.isEmpty || input.suspended || !record.status.isAboutAField { record.status = .waiting }
    guard input.keyHistory.withLock({ $0 != nil }) else { return }
    look = Task { [weak self, parts] in
      for delay in [0.1, 1, 1, 1] {
        await parts.pause(.seconds(delay))
        guard !Task.isCancelled, let self, await openField() == .silent else { return }
      }
    }
  }

  private func openField() async -> SuggestionReader.Look {
    guard away.isEmpty, !input.suspended,
      let generation = input.keyHistory.withLock({ $0?.generation })
    else { return .closed }
    // Spotlight and password fields need a moment to go, so this asks again.
    guard parts.layout() != nil, !parts.secureInput(), let front = parts.front() else {
      return .silent
    }
    let bundle = parts.bundle(front.pid)
    let detection = engine == nil ? nil : record.detection(in: bundle)
    let mayCheckSpelling = record.spellingAllowed(in: bundle)
    guard detection != nil || mayCheckSpelling,
      let coverage = parts.coverage(front.pid, record.webEditors)
    else {
      record.status = engine == nil && !mayCheckSpelling ? .noEngine : .closedField
      return .closed
    }
    let epoch = epoch
    // Without news of the focus, keys for the next field could still be noted for this one.
    if coverage != .native { parts.prepareFocus(front.pid) }
    let isWatched = await reader.watchFocus(of: front.pid) { [weak self] in
      self?.input.note(.interruption)
    }
    let look = isWatched ? await reader.look(at: front.pid, coverage: coverage) : .silent
    let writable = look == .open ? await reader.canReplace : false
    let checksSpelling = mayCheckSpelling && look == .open ? await reader.holdsProse : false
    let mode = detection == .auto && !writable ? nil : detection
    guard epoch == self.epoch, !Task.isCancelled else { return .closed }
    record.status = look == .silent ? .silentField : .closedField
    guard look == .open, mode != nil || checksSpelling,
      !parts.secureInput(), parts.front()?.pid == front.pid,
      input.keyHistory.withLock({ $0?.open(since: generation) }) == true
    else { return look }
    self.mode = mode
    self.checksSpelling = checksSpelling
    self.writable = writable
    app = front
    record.status = .listening
    return .open
  }

  // MARK: The rest

  private var historyIsEmpty: Bool { input.keyHistory.withLock { $0?.isEmpty ?? true } }
  private var needsCheck: Bool { holdsText || returnsAt != nil || !historyIsEmpty }

  /// Ten times a second, but only while there are letters to keep or a line to look after.
  func tick() {
    // No event tells that another app turned Secure Input on, or that a launcher took the keyboard.
    guard !parts.secureInput(), parts.front()?.pid == app.pid
    else { return input.note(.interruption) }
    guard pendingJobs == 0, !writing else { return }
    let now = parts.now()
    if let pending, now >= pending.until { return expire() }
    if let batch = input.keyHistory.withLock({ $0?.batch(at: now, live: true) }) {
      return ask(batch)
    }
    // The keys were too old, or one came that nobody can follow. All that was known goes with them.
    if historyIsEmpty, pending == nil, !hasSpelling || latest != nil || engineKnowsText {
      return expire()
    }
    if let time = returnsAt {
      guard now >= time else { return }
      returnsAt = nil
      return busy { await $0.showNext() }
    }
    if let time = spellingRestsAt, now >= time {
      spellingRestsAt = nil
      return busy { await $0.recheckSpelling() }
    }
    ticks &+= 1
    if hasSpelling, ticks.isMultiple(of: 5) { return busy { await $0.recheckSpelling() } }
    if !isFollowing { watch() }
  }

  private func busy(_ job: @escaping @MainActor (SuggestionSession) async -> Void) {
    pendingJobs += 1
    enqueue { session in
      await job(session)
      session.pendingJobs -= 1
    }
  }

  private func ask(_ batch: KeyBatch) {
    guard isReading else { return }
    let (mode, epoch) = (mode, epoch)
    busy { session in
      guard epoch == session.epoch else { return }
      let reader = session.reader
      let paragraph = session.checksSpelling ? await reader.prose() : await reader.paragraph()
      guard epoch == session.epoch else { return }
      guard !session.parts.secureInput(), session.parts.front()?.pid == session.app.pid else {
        return session.input.note(.interruption)
      }
      guard let paragraph else { return session.input.note(.interruption) }
      let field = await session.reader.identity
      let replay = await Self.replay(batch, in: paragraph, mode: mode ?? .suggest, field: field)
      guard epoch == session.epoch else { return }
      guard !session.parts.secureInput(), session.parts.front()?.pid == session.app.pid else {
        return session.input.note(.interruption)
      }
      if replay.isBehind {
        guard session.input.keyHistory.withLock({ $0?.isCurrent(batch) == true }) else { return }
        // A late field can match part of a different word. Never apply that partial replay.
        guard session.lagRetries < Self.maxLagRetries else {
          return session.input.note(.interruption)
        }
        session.lagRetries += 1
        return
      }
      session.lagRetries = 0
      guard
        let revision = session.input.keyHistory.withLock({ history in
          history?.settle(batch, replay) == true ? history?.revision : nil
        })
      else { return }
      session.confirm(
        paragraph, field: field, revision: revision, layouts: replay.questions.last?.layouts)
      guard let mode, let engine = session.engine else { return await session.showSpelling() }
      var last: (LayoutQuestion, LayoutAnswer)?
      for question in replay.questions {
        // The engine learns from the order of typing, so it gets every question, also when new
        // keys have come. Those wait for the next rest.
        guard epoch == session.epoch else { return }
        session.engineKnowsText = true
        last = await engine.analyze(question, wholeWords: mode == .suggest).map {
          (question, $0)
        }
      }
      guard epoch == session.epoch else { return }
      // Replay deletions and switches, but never start a correction while a person is erasing it.
      if !batch.endsWithTyping, mode == .auto || session.shown == nil {
        session.latest = nil
        return await session.showSpelling()
      }
      session.tries = 0
      session.latest = last.map {
        Latest(
          paragraph: paragraph, field: field, revision: revision, question: $0.0, answer: $0.1)
      }
      await session.showNext()
      await session.prepareForReturn()
      await session.showSpelling()
    }
  }

  // MARK: Return

  /// Auto found nothing to change yet. Would it, if Return ended the word here?
  private func prepareForReturn() async {
    forgetReady()
    guard let latest, latest.question.mode == .auto, writable, latest.paragraph.after.isEmpty,
      let engine, let answer = await engine.answerAtReturn(latest.question),
      isCurrent(latest.revision),
      let edit = SentenceEdit(
        latest.question, answer, paragraph: latest.paragraph, field: latest.field, epoch: epoch,
        revision: latest.revision, exceptions: record.exceptions)
    else { return }
    let ticket = InputMonitor.ReturnTicket(revision: edit.revision)
    ready = (edit, ticket)
    input.returnTicket.withLock { $0 = ticket }
  }

  private func forgetReady() {
    ready = nil
    input.returnTicket.withLock { $0 = nil }
  }

  private func fixBeforeReturn(_ id: UUID, done: @escaping @Sendable () -> Void) {
    guard let ready, ready.ticket.id == id else { return done() }
    forgetReady()
    // Browsers can accept a key before they report it, so a fix right behind one could go wrong.
    if parts.coverage(app.pid, record.webEditors) == .webOnly,
      let last = input.keyHistory.withLock({ $0?.lastKeystroke }),
      parts.now() < last.advanced(by: .milliseconds(150))
    {
      return done()
    }
    busy { session in
      await session.apply(ready.edit, via: .auto)
      done()
    }
  }

  /// Comparing a long paragraph takes longer than a key may wait, so it does not run on main.
  private nonisolated static func replay(
    _ batch: KeyBatch, in paragraph: SuggestionReader.Paragraph, mode: DetectionMode, field: UUID
  ) async -> KeyBatch.Replay {
    batch.replay(
      before: paragraph.before, after: paragraph.after, mode: mode, field: field.uuidString)
  }

  // MARK: The line

  /// Shows the nearest word without an answer, or takes the line away.
  private func showNext(spellingUndo: SpellingEdit? = nil) async {
    let edit = latest.flatMap { latest in
      SentenceEdit(
        latest.question, latest.answer, paragraph: latest.paragraph,
        field: latest.field, epoch: self.epoch, revision: latest.revision,
        exceptions: record.exceptions)
    }
    latest?.ranges = edit?.ranges ?? []
    guard let latest, let edit else {
      hide()
      if historyIsEmpty == false, spellingList == nil { record.status = .nothingWrong }
      return
    }
    // A timer can see a key in the tap before its main-thread notification arrives.
    guard input.keyHistory.withLock({ $0?.revision == edit.revision }) else {
      return
    }
    if latest.question.mode == .auto {
      guard writable else { return }
      // Browsers can accept a prefix before reporting the change. Avoid starting a write
      // during a burst of keys, when the next key could land in the old keyboard layout.
      if parts.coverage(app.pid, record.webEditors) == .webOnly,
        let last = input.keyHistory.withLock({ $0?.lastKeystroke })
      {
        let remaining = parts.now().duration(to: last.advanced(by: .milliseconds(150)))
        if remaining > .zero { await parts.pause(remaining) }
        guard epoch == edit.epoch, isCurrent(edit.revision) else { return }
      }
      return await apply(edit, via: .auto)
    }
    let next = edit.suggestion
    let caret = latest.question.caret ?? latest.question.text.utf16.count
    let target = SuggestionReader.Target(
      range: NSRange(
        location: latest.paragraph.start + next.range.location, length: next.range.length),
      typed: next.word.typed, sentence: latest.paragraph.start + next.sentence,
      caret: latest.paragraph.start + caret)
    let epoch = epoch
    let place = await reader.place(target, ranges: edit.ranges, screens: screens)
    guard epoch == self.epoch, input.keyHistory.withLock({ $0?.revision == edit.revision })
    else { return }
    guard let place, place.marks.allSatisfy({ $0.intersects(place.scene.field) }) else {
      return stepAside()
    }
    let hasShortcut = writable && !place.marks.isEmpty
    let room = SuggestionPlacement.room(in: place.scene)
    let key = Preferences.shortcut(.layout)
    var content = SuggestionLineContent.suggestion(next, room: room, writable: writable)
    if writable, key != .unassigned {
      let labelled = SuggestionLineContent.suggestion(
        next, room: room, shortcut: key.label(thai: false), writable: true)
      if hasShortcut {
        // The shortcut takes every mark, and the button only what the line shows.
        if labelled.count == edit.ranges.count { content = labelled }
      } else if place.isAtFieldEnd, parts.layout() == edit.layout,
        parts.commands?.canRepeatLayout != true, !input.hasPendingKeyOrClick
      {
        // Without marks this is a hint about the ordinary command. Never give its key to the line.
        if labelled.count == content.count, edit.matchesCommand(visible: content.count) {
          content = labelled
        }
        guard isCurrent(edit.revision) else { return }
      }
    }
    if content != shown?.content { placement.refresh() }
    shown = Shown(
      word: next.word, content: content, width: SuggestionLineView.width(of: content),
      target: target, letters: letters, place: place, keys: keys)
    guard draw(isResting: true) else { return }
    if writable, input.keyHistory.withLock({ $0?.revision == edit.revision }) {
      offer(
        .layout(edit), revision: edit.revision, layout: edit.layout, undo: false,
        shortcut: hasShortcut, spellingUndo: spellingUndo)
    }
    record.status = .shown
    if counted.insert(.init(range: target.range, word: next.word)).inserted {
      record.count(.shown, in: app.name)
    }
  }

  private var screens: [(whole: CGRect, usable: CGRect)] {
    parts.screens().map { ($0.whole, $0.usable) }
  }

  private func caret(of shown: Shown) -> Int { shown.target.caret + letters - shown.letters }

  @discardableResult private func draw(isResting: Bool) -> Bool {
    guard let shown else { return false }
    let scene = shown.place.scene
    let spot = placement.place(
      scene, width: shown.width, more: keys - shown.keys, isResting: isResting)
    guard let spot else {
      stepAside()
      return false
    }
    let marks = shown.place.marks.map { $0.intersection(scene.field) }.filter { !$0.isNull }
    display.show(shown.content, at: spot, marks: marks)
    input.suggestionBox = spot.box
    return true
  }

  private func hide() {
    clearOffer()
    dismissLine()
  }

  private func dismissLine() {
    input.suggestionBox = nil
    placement.hide()
    guard shown != nil else { return }
    shown = nil
    if hasDisplay { display.hide() }
  }

  /// The text has moved. The line goes and comes back beside it, unless it never holds still.
  private func stepAside() {
    hide()
    tries += 1
    returnsAt = tries > 5 ? nil : parts.now().advanced(by: KeyHistory.rest)
    check.update()
  }

  /// After a key the app needs some milliseconds, then the line goes with the text.
  private func follow() {
    guard !isFollowing, let shown, shown.place.marks.count == 1 else { return }
    isFollowing = true
    let (epoch, keys) = (epoch, keys)
    let target = shown.target.moved(to: caret(of: shown))
    Task {
      let place = await reader.follow(target, screens: screens)
      isFollowing = false
      guard epoch == self.epoch, self.shown?.target == shown.target, self.pending == nil else {
        return
      }
      if let place {
        self.shown?.place = place
        self.shown?.keys = keys
        draw(isResting: false)
      }
      if keys != self.keys { follow() }
    }
  }

  /// Is the text still the one that the line speaks about, and still at the same place?
  private func watch() {
    guard let shown else { return }
    let (epoch, keys) = (epoch, keys)
    let target = shown.target.moved(to: caret(of: shown))
    busy { session in
      let change = await session.reader.change(
        of: target, mark: shown.place.marks.first, anchor: shown.place.scene.field)
      guard epoch == session.epoch, keys == session.keys, session.shown != nil else { return }
      switch change {
      case .none: break
      case .moved: session.stepAside()
      // Something else than a key changed the text or moved the caret.
      case .other: session.input.note(.interruption)
      }
    }
  }

  private func clearOffer() {
    if pending?.ticket.acceptsLayout == false, shown?.place.marks.isEmpty == true {
      shown?.content.buttons = [SuggestionLineContent.click]
    }
    pending = nil
    input.editTicket.withLock { $0 = nil }
  }

  private func offer(
    _ edit: Edit, revision: Int, layout: KeyboardLayout?, undo: Bool, shortcut: Bool = true,
    spellingUndo: SpellingEdit? = nil
  ) {
    // A web editor may allow clicking the preview but lack marks for the layout shortcut.
    let ticket = InputMonitor.EditTicket(
      revision: revision, undo: undo, acceptsLayout: shortcut,
      spellingUndoID: spellingUndo.map { _ in UUID() })
    pending = (edit, layout, ticket, parts.now().advanced(by: .seconds(60)), spellingUndo)
    input.editTicket.withLock { $0 = shortcut || undo || spellingUndo != nil ? ticket : nil }
    check.update()
  }

  func handle(_ action: ShortcutAction) -> Bool {
    guard let id = pending?.ticket.command(for: action) else { return false }
    take(id)
    return true
  }

  private func take(_ id: UUID) {
    guard let pending else { return }
    let chosen: Edit
    if pending.ticket.id == id {
      chosen = pending.edit
    } else if pending.ticket.spellingUndoID == id, let undo = pending.spellingUndo {
      chosen = .spelling(undo)
    } else {
      return
    }
    hide()
    guard parts.now() < pending.until else { return }
    correct { session in
      switch chosen {
      case .layout(let edit):
        await session.apply(edit, via: pending.ticket.undo ? .undo : .shortcut)
      case .spelling(let edit): await session.apply(edit, isUndo: true)
      }
    }
  }

  private func correct(_ edit: @escaping @MainActor (SuggestionSession) async -> Void) {
    let end = parts.commands?.corrections.begin()
    // With the ticket consumed, a timer check could expire the empty history before Undo runs.
    busy { session in
      await edit(session)
      end?()
      await session.showSpelling()
    }
  }

  private enum Acceptance { case auto, shortcut, right, undo }

  private func commit(
    epoch: Int, revision: Int, layout: KeyboardLayout?, isAllowed: Bool,
    write: @MainActor (@escaping @Sendable () -> Bool) async -> SuggestionReader.Outcome
  ) async -> SuggestionReader.Outcome? {
    guard epoch == self.epoch, !input.suspended, !parts.secureInput(),
      parts.front()?.pid == app.pid, parts.coverage(app.pid, record.webEditors) != nil, isAllowed,
      layout == nil || parts.layout() == layout
    else { return nil }
    let history = input.keyHistory
    guard history.withLock({ $0?.revision == revision }) else { return nil }
    let outcome = await write {
      history.withLock { $0?.isOpen == true && $0?.revision == revision }
    }
    guard epoch == self.epoch else { return nil }
    guard outcome == .verified else {
      if outcome == .uncertain {
        parts.uncertain()
        input.note(.interruption)
      }
      return outcome
    }
    guard !parts.secureInput(), parts.front()?.pid == app.pid,
      layout == nil || parts.layout() == layout,
      history.withLock({ history in
        guard history?.revision == revision else { return false }
        history?.forget()
        return true
      })
    else { return nil }
    return .verified
  }

  private func apply(_ edit: SentenceEdit, via action: Acceptance) async {
    let accepted = action == .shortcut || action == .right
    let finish = accepted ? parts.beginAcceptance() : nil
    var status = SuggestionOutcome.lineCancelled
    defer { finish?(status) }
    guard !writing else { return }
    writing = true
    defer { writing = false }
    var adopt: (@MainActor (Bool) -> Void)?
    let outcome = await commit(
      epoch: edit.epoch, revision: edit.revision, layout: edit.layout,
      isAllowed: record.detection(in: parts.bundle(app.pid)) == mode
    ) { [reader] in
      if action == .shortcut {
        adopt = FocusedElement.withInputBudget { parts.commands?.prepareUndo(for: edit) }
      }
      return await reader.apply(edit, currentInput: $0)
    }
    guard outcome == .verified else {
      if outcome == .uncertain { status = .lineUncertain }
      if outcome == .stale {
        status = .lineStale
        // A new key can cancel the prefix before any write. Let the next batch verify the
        // longer word from scratch instead of discarding the keystrokes that just arrived.
        if action == .auto,
          input.keyHistory.withLock({ history in
            guard let history else { return false }
            return history.isOpen && !history.isSettled && history.revision != edit.revision
          })
        {
          latest = nil
          return
        }
        input.note(.interruption)
      }
      return
    }
    if action == .undo {
      parts.commands?.tookBack(edit.id)
      record.forget(edit)
    } else {
      record.remember(edit, in: app.name)
      if action == .right { record.count(.right, in: app.name) }
    }
    hide()
    latest = nil
    counted = []
    spelling?.commit(edit)
    let destination = accepted ? edit.layoutAfterPress : edit.destination
    let shouldSwitch =
      destination != edit.layout && (!accepted || parts.layout() == edit.layout)
    let switched = shouldSwitch && parts.select(destination)
    status = switched ? .lineSwitched : shouldSwitch ? .lineSwitchFailed : .lineKept
    if switched { input.note(.layout(destination)) }
    if let adopt { FocusedElement.withInputBudget { adopt(switched) } }
    if let revision = input.keyHistory.withLock({ $0?.revision }) {
      spelling?.revision = revision
      if action != .undo,
        let layout = switched && accepted ? destination : parts.layout()
      {
        offer(
          .layout(edit.reversed(revision: revision, layout: layout)), revision: revision,
          layout: layout, undo: true)
      }
    }
    await resetEngine()
  }

  private func apply(_ edit: SpellingEdit, isUndo: Bool) async {
    guard !writing else { return }
    writing = true
    defer { writing = false }
    let outcome = await commit(
      epoch: edit.epoch, revision: edit.revision, layout: nil,
      isAllowed: isUndo ? !spellingLanguages.isEmpty : spellingLanguages.contains(edit.language)
    ) { [reader] in await reader.apply(edit, currentInput: $0) }
    guard outcome == .verified else {
      if outcome == .stale { await recheckSpelling() }
      return
    }
    let previous = latest
    hide()
    latest = nil
    returnsAt = nil
    spelling?.commit(edit)
    counted = Self.moved(counted, by: edit)
    await resetEngine()
    guard edit.epoch == epoch, isCurrent(edit.revision) else { return }
    let undo = isUndo ? nil : edit.reversed()
    if let previous, previous.revision == edit.revision, previous.field == edit.field,
      !previous.ranges.isEmpty, let engine, let paragraph = spelling?.paragraph,
      let question = edit.updating(previous.question, in: previous.paragraph)
    {
      engineKnowsText = true
      let answer = await engine.analyze(question, wholeWords: true)
      guard edit.epoch == epoch, isCurrent(edit.revision) else { return }
      if let answer {
        latest = Latest(
          paragraph: paragraph, field: edit.field, revision: edit.revision,
          question: question, answer: answer)
        await showNext(spellingUndo: undo)
      }
    }
    if let undo, pending == nil, edit.epoch == epoch, isCurrent(edit.revision) {
      offer(
        .spelling(undo), revision: edit.revision, layout: parts.layout(), undo: true,
        shortcut: false)
    }
  }

  private static func moved(
    _ words: Set<SentenceEdit.Occurrence>, by edit: SpellingEdit
  ) -> Set<SentenceEdit.Occurrence> {
    let move = edit.replacement.utf16.count - edit.range.length
    return Set(
      words.map { word -> SentenceEdit.Occurrence in
        guard word.range.location >= NSMaxRange(edit.range) else { return word }
        let range = NSRange(location: word.range.location + move, length: word.range.length)
        return .init(range: range, word: word.word)
      })
  }

  // MARK: Spelling

  private var spellingLanguages: Set<SpellingLanguage> {
    record.spellingAllowed(in: parts.bundle(app.pid)) ? record.spellingLanguages : []
  }

  private func confirm(
    _ paragraph: SuggestionReader.Paragraph, field: UUID, revision: Int,
    layouts: [KeyboardLayout?]?
  ) {
    guard checksSpelling else { return }
    if spelling?.field != field {
      spelling = SpellingReview(field: field, paragraph: paragraph, revision: revision)
    }
    spelling?.follow(paragraph, layouts: layouts ?? [])
    spelling?.revision = revision
  }

  private func isCurrent(_ revision: Int) -> Bool {
    input.keyHistory.withLock { $0?.isOpen == true && $0?.revision == revision }
  }

  private func showSpelling() async {
    guard let review = spelling else { return }
    let epoch = epoch
    var found = await Self.misspellings(
      in: review, languages: spellingLanguages, outside: latest?.ranges ?? [],
      exceptions: record.exceptions)
    guard epoch == self.epoch, spelling?.field == review.field,
      spelling?.revision == review.revision
    else { return }
    let languages = spellingLanguages
    found.removeAll { !languages.contains($0.language) }
    spellingRestsAt = nil
    let lastKey = input.keyHistory.withLock { $0?.lastKeystroke } ?? typedAt
    if let rest = lastKey?.advanced(by: KeyHistory.rest), parts.now() < rest,
      found.contains(where: review.isUnfinished)
    {
      found.removeAll(where: review.isUnfinished)
      spellingRestsAt = rest
    }
    spelling?.show(found)
    await placeSpelling()
  }

  private nonisolated static func misspellings(
    in review: SpellingReview, languages: Set<SpellingLanguage>, outside blocked: [NSRange],
    exceptions: LayoutExceptions
  ) async -> [SpellingMatch] {
    review.misspellings(in: languages, outside: blocked, exceptions: exceptions)
  }

  private func placeSpelling() async {
    guard let spelling else { return }
    guard let target = spelling.target else {
      hideSpelling()
      if shown == nil, record.status == .shown { record.status = .nothingWrong }
      return
    }
    if let time = spellingReturnsAt, parts.now() < time { return }
    let epoch = epoch
    let place = await reader.place(target, screens: screens, requiringProse: true)
    guard epoch == self.epoch, let review = self.spelling, review.target == target,
      isCurrent(review.revision), spellingReturnsAt.map({ parts.now() >= $0 }) ?? true
    else { return }
    spellingReturnsAt = nil
    guard let scene = place?.scene, scene.active.contains(where: { $0.intersects(scene.field) })
    else { return hideSpelling() }
    let list = SpellingList(
      rows: review.items.map {
        SpellingRow(id: $0.id, typed: $0.typed, replacement: $0.replacement)
      }, scene: scene, avoiding: input.suggestionBox)
    if list != spellingList {
      spellingList = list
      input.spellingBox = spellingDisplay.show(
        list.rows, in: scene, avoiding: list.avoiding, writable: writable)
      guard input.spellingBox != nil else { return hideSpelling() }
    }
    record.status = .shown
  }

  private func hideSpelling() {
    input.spellingBox = nil
    guard spellingList != nil else { return }
    spellingList = nil
    spellingDisplay.hide()
  }

  private func recheckSpelling() async {
    guard spelling != nil,
      let revision = input.keyHistory.withLock({ $0?.isSettled == true ? $0?.revision : nil })
    else { return }
    let epoch = epoch
    let paragraph = await reader.prose()
    guard epoch == self.epoch, let review = spelling, isCurrent(revision) else { return }
    guard !parts.secureInput(), parts.front()?.pid == app.pid, let paragraph,
      paragraph.caret == review.paragraph.caret || !paragraph.hasSameText(as: review.paragraph)
    else { return input.note(.interruption) }
    spelling?.follow(paragraph)
    spelling?.revision = revision
    await showSpelling()
  }

  private func chose(_ action: SpellingAction, _ id: SpellingRow.ID) {
    guard let review = spelling, review.items.contains(where: { $0.id == id }) else { return }
    switch action {
    case .dismiss:
      spelling?.dismiss(id)
      enqueue { await $0.placeSpelling() }
    case .apply:
      let revision = review.revision
      guard writable, isCurrent(revision) else { return }
      enqueue { session in
        guard let review = session.spelling, review.revision == revision,
          let edit = review.edit(for: id, epoch: session.epoch)
        else { return }
        await session.apply(edit, isUndo: false)
        await session.showSpelling()
      }
    }
  }

  // MARK: The answer

  private func pressed(_ button: Int) {
    guard writable, let shown, shown.content.buttons.indices.contains(button),
      let pending, !pending.ticket.undo, parts.now() < pending.until,
      case .layout(let whole) = pending.edit,
      let edit = whole.visibleSuffix(shown.content.count)
    else { return }
    hide()
    correct { await $0.apply(edit, via: .right) }
  }
}
