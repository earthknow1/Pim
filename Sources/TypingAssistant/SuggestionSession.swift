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
      guard let engine else {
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
    var keyTable: @MainActor () -> KeyTable? = { KeyTable.installed() }
    var layout: @MainActor () -> KeyboardLayout? = {
      Keyboard.currentID.flatMap(KeyboardLayout.init(sourceID:))
    }
    var uncertain: @MainActor () -> Void = {}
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
  }

  private struct Shown {
    let word: Suggestion.Word
    let content: SuggestionLineContent
    let width: CGFloat
    /// The word and the caret as they were at the rest.
    let target: SuggestionReader.Target
    let letters: Int
    var place: SuggestionReader.Place
    /// How many keys the place knows about.
    var keys: Int
    var isAnswered = false
  }

  private let engine: LayoutEngine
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
  private var observers: [NotificationObservers] = []
  private lazy var check = RepeatingCheck(
    every: 0.1, while: { [weak self] in self?.needsCheck ?? false },
    check: { [weak self] in self?.tick() })

  /// Is a word of the text left anywhere here?
  var holdsText: Bool {
    pending != nil || latest != nil || shown != nil || asksToKeep != nil || !answered.isEmpty
      || !counted.isEmpty
      || engineKnowsText
  }

  /// Counts the interruptions. Whatever began before the last one is worthless.
  private var epoch = 0
  private var keys = 0
  private var letters = 0
  private var app: (pid: pid_t, name: String) = (0, "")
  private var mode: DetectionMode?
  private var writable = false
  var ownsAuto: Bool {
    mode == .auto && writable && input.keyHistory.withLock { $0?.isOpen == true }
  }
  private var pending:
    (edit: SentenceEdit, ticket: InputMonitor.EditTicket, until: ContinuousClock.Instant)?
  private var writing = false
  private var latest: Latest?
  private var shown: Shown?
  private static let maxLagRetries = 4
  private var placement = SuggestionPlacement()
  private var answered: Set<SentenceEdit.Occurrence> = []
  private var counted: Set<Suggestion.Word> = []
  /// The words that the line is asking about, until there is an answer.
  private var asksToKeep: Suggestion.Word?
  /// When the line comes back after a scroll.
  private var returnsAt: ContinuousClock.Instant?
  private var tries = 0
  private var lagRetries = 0
  private var engineKnowsText = false
  private var isBusy = false
  private var isFollowing = false
  private var look: Task<Void, Never>?
  /// The engine needs its questions in order, so everything that asks it stands in one row.
  private var work: Task<Void, Never>?
  /// Reasons why nobody can be typing in a field.
  private var away: Set<String> = []

  init(engine: LayoutEngine, input: InputMonitor, record: LabsRecord, parts: Parts) {
    self.engine = engine
    self.input = input
    self.record = record
    self.parts = parts
    reader = parts.makeReader()
  }

  // MARK: Start and stop

  func start() {
    input.onSentenceCommand = { [weak self] id in self?.take(id) }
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
    forgetText()
    check.stop()
    // The session stays until the engine has forgotten the text, and then both go.
    Task {
      await work?.value
      await engine.reset()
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
    if mode == nil { lookSoon() }
    input.note(.layout(layout))
    if pending?.edit.layout != layout { clearOffer() }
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
      if shown?.isAnswered == true { dismissLine() }
      clearOffer()
      returnsAt = nil
    }
    keys += news.keys
    letters += news.letters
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
    writable = false
    forgetText()
    if engineKnowsText {
      enqueue { session in
        await session.engine.reset()
        session.engineKnowsText = false
      }
    }
    lookSoon()
  }

  private func forgetText() {
    hide()
    latest = nil
    returnsAt = nil
    lagRetries = 0
    answered = []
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
    guard let mode = record.detection(in: parts.bundle(front.pid)),
      let coverage = parts.coverage(front.pid, record.webEditors)
    else {
      record.status = .closedField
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
    guard epoch == self.epoch, !Task.isCancelled else { return .closed }
    record.status = look == .silent ? .silentField : .closedField
    guard look == .open, mode == .suggest || writable,
      !parts.secureInput(), parts.front()?.pid == front.pid,
      input.keyHistory.withLock({ $0?.open(since: generation) }) == true
    else { return look }
    self.mode = mode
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
    guard !isBusy, !writing else { return }
    let now = parts.now()
    if let pending, now >= pending.until { return input.note(.interruption) }
    if let batch = input.keyHistory.withLock({ $0?.batch(at: now, live: true) }) {
      return ask(batch)
    }
    // The keys were too old, or one came that nobody can follow. All that was known goes with them.
    guard !historyIsEmpty || pending != nil else { return input.note(.interruption) }
    if let time = returnsAt {
      guard now >= time else { return }
      returnsAt = nil
      return busy { await $0.showNext() }
    }
    if shown?.isAnswered == false, !isFollowing { watch() }
  }

  private func busy(_ job: @escaping @MainActor (SuggestionSession) async -> Void) {
    isBusy = true
    enqueue { session in
      await job(session)
      session.isBusy = false
    }
  }

  private func ask(_ batch: KeyBatch) {
    guard let mode else { return }
    let epoch = epoch
    busy { session in
      guard epoch == session.epoch else { return }
      let paragraph = await session.reader.paragraph()
      guard epoch == session.epoch else { return }
      guard !session.parts.secureInput(), session.parts.front()?.pid == session.app.pid else {
        return session.input.note(.interruption)
      }
      guard let paragraph else { return session.input.note(.interruption) }
      let field = await session.reader.identity
      let replay = await Self.replay(batch, in: paragraph, mode: mode, field: field)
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
      var last: (LayoutQuestion, LayoutAnswer)?
      for question in replay.questions {
        // The engine learns from the order of typing, so it gets every question, also when new
        // keys have come. Those wait for the next rest.
        guard epoch == session.epoch else { return }
        session.engineKnowsText = true
        last = await session.engine.analyze(question, wholeWords: mode == .suggest).map {
          (question, $0)
        }
      }
      guard epoch == session.epoch else { return }
      // Replay deletions and switches, but never start a correction while a person is erasing it.
      if !batch.endsWithTyping, mode == .auto || session.shown == nil {
        session.latest = nil
        return
      }
      session.tries = 0
      session.latest = last.map {
        Latest(
          paragraph: paragraph, field: field, revision: revision, question: $0.0, answer: $0.1)
      }
      await session.showNext()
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
  private func showNext() async {
    guard asksToKeep == nil, shown?.isAnswered != true else { return }
    guard let latest,
      let edit = SentenceEdit(
        latest.question, latest.answer, paragraph: latest.paragraph,
        field: latest.field, epoch: epoch, revision: latest.revision,
        exceptions: record.exceptions, excludingOccurrences: answered)
    else {
      hide()
      if historyIsEmpty == false { record.status = .nothingWrong }
      return
    }
    // A timer can see a key in the tap before its main-thread notification arrives.
    guard input.keyHistory.withLock({ $0?.revision == edit.revision }) else {
      return
    }
    if latest.question.mode == .auto {
      guard writable else { return }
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
    guard epoch == self.epoch, input.keyHistory.withLock({ $0?.revision == edit.revision }),
      asksToKeep == nil, shown?.isAnswered != true
    else { return }
    guard let place, place.marks.allSatisfy({ $0.intersects(place.scene.field) }) else {
      return stepAside()
    }
    let hasShortcut = writable && !place.marks.isEmpty
    let content = SuggestionLineContent.suggestion(
      next, room: SuggestionPlacement.room(in: place.scene),
      shortcut: hasShortcut ? Preferences.shortcut(.layout).label(thai: false) : nil,
      writable: writable)
    if content != shown?.content { placement.refresh() }
    shown = Shown(
      word: next.word, content: content, width: SuggestionLineView.width(of: content),
      target: target, letters: letters, place: place, keys: keys)
    guard draw(isResting: true) else { return }
    if writable, input.keyHistory.withLock({ $0?.revision == edit.revision }) {
      offer(edit, undo: false, shortcut: hasShortcut)
    }
    record.status = .shown
    if counted.insert(next.word).inserted { record.count(.shown, in: app.name) }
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
    asksToKeep = nil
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
    pending = nil
    input.editTicket.withLock { $0 = nil }
  }

  private func offer(_ edit: SentenceEdit, undo: Bool, shortcut: Bool = true) {
    let ticket = InputMonitor.EditTicket(revision: edit.revision, undo: undo)
    pending = (edit, ticket, parts.now().advanced(by: .seconds(60)))
    input.editTicket.withLock { $0 = shortcut ? ticket : nil }
    check.update()
  }

  func handle(_ action: ShortcutAction) -> Bool {
    guard let pending, pending.ticket.undo || shown?.place.marks.isEmpty == false,
      action == .layout || (action == .undo && pending.ticket.undo)
    else {
      return false
    }
    take(pending.ticket.id)
    return true
  }

  private func take(_ id: UUID) {
    guard let pending, pending.ticket.id == id else { return }
    hide()
    guard parts.now() < pending.until else { return }
    enqueue { session in
      await session.apply(pending.edit, via: pending.ticket.undo ? .undo : .shortcut)
    }
  }

  private enum Acceptance { case auto, shortcut, right, undo }

  private func apply(_ edit: SentenceEdit, via action: Acceptance) async {
    guard edit.epoch == epoch, !writing, !input.suspended, !parts.secureInput(),
      parts.front()?.pid == app.pid, parts.coverage(app.pid, record.webEditors) != nil,
      record.detection(in: parts.bundle(app.pid)) == mode,
      parts.layout() == edit.layout
    else { return }
    writing = true
    defer { writing = false }
    let history = input.keyHistory
    guard history.withLock({ $0?.revision == edit.revision }) else { return }
    let outcome = await reader.apply(edit) {
      history.withLock { $0?.isOpen == true && $0?.revision == edit.revision }
    }
    guard epoch == edit.epoch else { return }
    guard outcome == .verified else {
      if outcome == .uncertain { parts.uncertain() }
      return input.note(.interruption)
    }
    guard !parts.secureInput(), parts.front()?.pid == app.pid, parts.layout() == edit.layout,
      history.withLock({ history in
        guard history?.revision == edit.revision else { return false }
        history?.forget()
        return true
      })
    else { return }
    if action == .undo {
      record.forget(edit)
    } else {
      record.remember(edit, in: app.name)
      if action == .right { record.count(.right, in: app.name) }
    }
    if action != .right { hide() }
    latest = nil
    if edit.destination != edit.layout, parts.select(edit.destination) {
      input.note(.layout(edit.destination))
    }
    if action != .undo, let revision = history.withLock({ $0?.revision }),
      let layout = parts.layout()
    {
      offer(edit.reversed(revision: revision, layout: layout), undo: true)
    }
    await engine.reset()
    engineKnowsText = false
  }

  // MARK: The answers

  private func pressed(_ button: Int) {
    guard let shown, !shown.isAnswered, shown.content.buttons.indices.contains(button) else {
      return
    }
    if let word = asksToKeep {
      record.setKeepsWords(button == 0)
      record.keep(word, in: app.name)
    } else if writable && button == 0 {
      guard let pending, !pending.ticket.undo, parts.now() < pending.until,
        let edit = pending.edit.visibleSuffix(shown.content.pieces.filter(\.isNew).count)
      else { return }
      clearOffer()
      thank(shown, accepting: true)
      enqueue { session in await session.apply(edit, via: .right) }
      return
    } else {
      clearOffer()
      record.count(.wrong, in: app.name)
      answered.insert(.init(range: shown.target.range, word: shown.word))
      guard record.keepsWords != nil else { return askToKeep(shown) }
      record.keep(shown.word, in: app.name)
    }
    thank(shown)
  }

  /// The line stays where it is for as long as a second click can take. That click would otherwise
  /// land in the text behind it.
  private func thank(_ shown: Shown, accepting: Bool = false) {
    asksToKeep = nil
    self.shown = Shown(
      word: shown.word, content: .noted, width: shown.width, target: shown.target,
      letters: shown.letters, place: shown.place, keys: shown.keys, isAnswered: true)
    draw(isResting: false)
    let epoch = epoch
    Task { [weak self, parts] in
      await parts.pause(.seconds(NSEvent.doubleClickInterval))
      guard let self, epoch == self.epoch, self.shown?.isAnswered == true else { return }
      dismissLine()
      if !accepting { busy { await $0.showNext() } }
    }
  }

  /// Asked once. Without an answer nothing is kept, and the next wrong suggestion asks again.
  private func askToKeep(_ shown: Shown) {
    asksToKeep = shown.word
    placement.refresh()
    let content = SuggestionLineContent.question
    self.shown = Shown(
      word: shown.word, content: content, width: SuggestionLineView.width(of: content),
      target: shown.target, letters: shown.letters, place: shown.place, keys: shown.keys)
    draw(isResting: true)
  }
}
