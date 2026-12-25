import AppKit
import Carbon
import TypingAssistantCore

/// Starts and stops Labs. While the switch is off there is no engine, no key history, no observer,
/// no timer and no panel, and nothing reads a field.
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

  /// Follows the switch. The engine loads off the main thread.
  func update() {
    guard record.isOn else { return stop() }
    guard session == nil, starting == nil else { return }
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

/// Looks at the sentence when the hands rest and shows the word that the engine would write.
/// It only shows. It holds no way to change a field, to post a key or to reach the clipboard.
///
/// Every interruption that the event tap knows, a click, a shortcut, Return, another app, ends all
/// that is known: the key history, the line, the engine's memory and the last text. Then the field
/// is looked at again, and only an ordinary one opens the history.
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
    var secureInput: @MainActor () -> Bool = { IsSecureEventInputEnabled() }
    /// Nil for Pim itself, and while a panel such as Spotlight has the keyboard. A silent
    /// macOS costs this question its own pause, never the commands and the typing.
    var front: @MainActor () -> (pid: pid_t, name: String)? = {
      guard let app = FocusedElement.withIndicatorBudget({ KeyboardFocus.app }),
        app.processIdentifier != ProcessInfo.processInfo.processIdentifier
      else { return nil }
      return (app.processIdentifier, app.localizedName ?? app.bundleIdentifier ?? "?")
    }
    var isLeftOut: @MainActor (pid_t) -> Bool = { pid in
      let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL
      return isLeftOut(bundle.flatMap(Bundle.init(url:)))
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

    /// Terminals, and every app that opens web links. The address bar of a browser is an ordinary
    /// field of a Mac app, and what somebody types there is nobody's business.
    @MainActor static func isLeftOut(_ app: Bundle?) -> Bool {
      let types = app?.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]] ?? []
      let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
      return schemes.contains { ["http", "https"].contains($0.lowercased()) }
        || AccessibilityText.isTerminal(bundle: app?.bundleIdentifier)
    }
  }

  /// The last answer of the engine, and the text it is about.
  private struct Latest {
    let question: LayoutQuestion
    let answer: LayoutAnswer
    /// Where the text begins in the field.
    let start: Int
    let keys: Int
    let letters: Int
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
    latest != nil || shown != nil || asksToKeep != nil || !answered.isEmpty || !counted.isEmpty
      || engineKnowsText
  }

  /// Counts the interruptions. Whatever began before the last one is worthless.
  private var epoch = 0
  private var keys = 0
  private var letters = 0
  private var app: (pid: pid_t, name: String) = (0, "")
  private var latest: Latest?
  private var shown: Shown?
  private var placement = SuggestionPlacement()
  private var answered: Set<Suggestion.Word> = []
  private var counted: Set<Suggestion.Word> = []
  /// The words that the line is asking about, until there is an answer.
  private var asksToKeep: Suggestion.Word?
  /// When the line comes back after a scroll.
  private var returnsAt: ContinuousClock.Instant?
  private var tries = 0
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

  func layoutChanged() { input.note(.layout(parts.layout())) }

  /// The Mac sleeps, the screen is locked, or another user has it.
  func setAway(_ reason: String, _ isAway: Bool) {
    if isAway { away.insert(reason) } else { away.remove(reason) }
    input.note(.interruption, at: parts.now())
  }

  // MARK: What the event tap says

  private func heard(_ news: InputMonitor.KeyNews) {
    defer { check.update() }
    if news.isInterrupted { return interrupted() }
    keys += news.keys
    letters += news.letters
    if news.hasScrolled { return stepAside() }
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
    guard !parts.secureInput(), let front = parts.front() else { return .silent }
    guard !parts.isLeftOut(front.pid) else {
      record.status = .closedField
      return .closed
    }
    let epoch = epoch
    // Without news of the focus, keys for the next field could still be noted for this one.
    let isWatched = await reader.watchFocus(of: front.pid) { [weak self] in
      self?.input.note(.interruption)
    }
    let look = isWatched ? await reader.look(at: front.pid) : .silent
    guard epoch == self.epoch, !Task.isCancelled else { return .closed }
    record.status = look == .silent ? .silentField : .closedField
    guard look == .open, !parts.secureInput(),
      input.keyHistory.withLock({ $0?.open(since: generation) }) == true
    else { return look }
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
    guard !isBusy else { return }
    let now = parts.now()
    if let batch = input.keyHistory.withLock({ $0?.batch(at: now) }) { return ask(batch) }
    // The keys were too old, or one came that nobody can follow. All that was known goes with them.
    guard !historyIsEmpty else { return input.note(.interruption) }
    if let time = returnsAt {
      guard now >= time else { return }
      returnsAt = nil
      return busy { await $0.showNext() }
    }
    if shown != nil, !isFollowing { watch() }
  }

  private func busy(_ job: @escaping @MainActor (SuggestionSession) async -> Void) {
    isBusy = true
    enqueue { session in
      await job(session)
      session.isBusy = false
    }
  }

  private func ask(_ batch: KeyBatch) {
    let (epoch, keys, letters) = (epoch, keys, letters)
    busy { session in
      guard epoch == session.epoch else { return }
      let paragraph = await session.reader.paragraph()
      guard epoch == session.epoch else { return }
      guard let paragraph else { return session.input.note(.interruption) }
      let replay = await Self.replay(batch, in: paragraph)
      guard epoch == session.epoch,
        session.input.keyHistory.withLock({ $0?.settle(batch, replay) }) == true
      else { return }
      var last: (LayoutQuestion, LayoutAnswer)?
      for question in replay.questions {
        // The engine learns from the order of typing, so it gets every question, also when new
        // keys have come. Those wait for the next rest.
        guard epoch == session.epoch else { return }
        session.engineKnowsText = true
        if let answer = await session.engine.analyze(question) { last = (question, answer) }
      }
      guard epoch == session.epoch else { return }
      session.tries = 0
      session.latest = last.map {
        Latest(
          question: $0.0, answer: $0.1, start: paragraph.start, keys: keys, letters: letters)
      }
      await session.showNext()
    }
  }

  /// Comparing a long paragraph takes longer than a key may wait, so it does not run on main.
  private nonisolated static func replay(
    _ batch: KeyBatch, in paragraph: SuggestionReader.Paragraph
  ) async -> KeyBatch.Replay {
    batch.replay(before: paragraph.before, after: paragraph.after, mode: .suggest)
  }

  // MARK: The line

  /// Shows the nearest word without an answer, or takes the line away.
  private func showNext() async {
    guard asksToKeep == nil, shown?.isAnswered != true else { return }
    guard let latest,
      let next = Suggestion(latest.question, latest.answer, except: answered)
    else {
      hide()
      if historyIsEmpty == false { record.status = .nothingWrong }
      return
    }
    // Somebody types on, and the next rest speaks about all of it.
    guard keys == latest.keys else { return }
    let caret = latest.question.caret ?? latest.question.text.utf16.count
    let target = SuggestionReader.Target(
      range: NSRange(location: latest.start + next.range.location, length: next.range.length),
      typed: next.word.typed, sentence: latest.start + next.sentence, caret: latest.start + caret)
    let epoch = epoch
    let place = await reader.place(target, screens: screens)
    guard epoch == self.epoch, keys == latest.keys, asksToKeep == nil, shown?.isAnswered != true
    else { return }
    guard let place else { return stepAside() }
    let content = SuggestionLineContent.suggestion(
      next, room: SuggestionPlacement.room(in: place.scene))
    if content != shown?.content { placement.refresh() }
    shown = Shown(
      word: next.word, content: content, width: SuggestionLineView.width(of: content),
      target: target, letters: latest.letters, place: place, keys: keys)
    guard draw(isResting: true) else { return }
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
    guard !isFollowing, let shown else { return }
    isFollowing = true
    let (epoch, keys) = (epoch, keys)
    let target = shown.target.moved(to: caret(of: shown))
    Task {
      let place = await reader.follow(target, screens: screens)
      isFollowing = false
      guard epoch == self.epoch, self.shown?.target == shown.target else { return }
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
    guard let shown, let mark = shown.place.marks.first else { return }
    let (epoch, keys) = (epoch, keys)
    let target = shown.target.moved(to: caret(of: shown))
    busy { session in
      let change = await session.reader.change(of: target, mark: mark)
      guard epoch == session.epoch, keys == session.keys, session.shown != nil else { return }
      switch change {
      case .none: break
      case .moved: session.stepAside()
      // Something else than a key changed the text or moved the caret.
      case .other: session.input.note(.interruption)
      }
    }
  }

  // MARK: The answers

  private func pressed(_ button: Int) {
    guard let shown, !shown.isAnswered else { return }
    if let word = asksToKeep {
      record.setKeepsWords(button == 0)
      record.keep(word, in: app.name)
    } else {
      record.count(button == 0 ? .right : .wrong, in: app.name)
      answered.insert(shown.word)
      if button != 0 {
        guard record.keepsWords != nil else { return askToKeep(shown) }
        record.keep(shown.word, in: app.name)
      }
    }
    thank(shown)
  }

  /// The line stays where it is for as long as a second click can take. That click would otherwise
  /// land in the text behind it.
  private func thank(_ shown: Shown) {
    asksToKeep = nil
    self.shown = Shown(
      word: shown.word, content: .noted, width: shown.width, target: shown.target,
      letters: shown.letters, place: shown.place, keys: shown.keys, isAnswered: true)
    draw(isResting: false)
    let epoch = epoch
    Task { [weak self, parts] in
      await parts.pause(.seconds(NSEvent.doubleClickInterval))
      guard let self, epoch == self.epoch, self.shown?.isAnswered == true else { return }
      hide()
      busy { await $0.showNext() }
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
