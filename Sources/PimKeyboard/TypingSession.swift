import Foundation
import TypingAssistantCore

struct KeyboardMark {
  let range: NSRange
  let text: String
  let document: String?
  var previousStart: Int?

  func resolvedRange(_ reported: NSRange, selection: NSRange?) -> NSRange {
    guard reported.location == previousStart, reported.length == range.length,
      selection == range
    else { return reported }
    return range
  }

  func matches(_ expected: NSRange, text: String, document current: String?) -> Bool {
    guard range == expected, self.text.utf16.elementsEqual(text.utf16) else { return false }
    if let current {
      return current.utf16.elementsEqual(text.utf16)
        || document?.utf16.elementsEqual(current.utf16) == true
    }
    return document == nil
  }

  static func isEmptyLine(
    _ range: NSRange, selection: NSRange?, text: String?, emptyDocument: Bool = false
  ) -> Bool {
    guard selection == NSRange(location: 0, length: 0), text == "\n" else { return false }
    return range == NSRange(location: 0, length: 1) || emptyDocument
  }
}

@MainActor protocol KeyboardTextClient: AnyObject {
  var selection: NSRange? { get }
  var marked: NSRange? { get }
  var sentMark: KeyboardMark? { get set }
  func text(in range: NSRange) -> String?
  func mark(_ text: String, at start: Int)
  func insert(_ text: String, replacing range: NSRange?)
  func show(_ choices: [KeyboardChoice])
}

@MainActor final class PimTypingSession {
  private(set) var layout: KeyboardLayout
  private(set) var work: Task<Void, Never>?
  private(set) var resting: Task<Void, Never>?
  private(set) var retrying: Task<Void, Never>?

  private weak var client: (any KeyboardTextClient)?
  private let engine: LayoutEngine?
  private var options: KeyboardPreferences
  var shortcuts: TypingShortcuts { options.shortcuts }
  private let bundle: String
  private let pause: @Sendable (Duration) async -> Void
  private let field = UUID()

  private var run: [Unit] = []
  private var anchor: Int?
  private var lead: UInt16?
  private var word: Word?

  private var layoutOffers: [Offer] = []
  private var spellingOffers: [Offer] = []
  private var shown: [KeyboardChoice] = []
  private var waiting: [Edit] = []
  private var history: [Edit] = []

  private var isJustCorrected = false
  /// What Auto writes if Return ends the word at this revision.
  private var atReturn: (typingRevision: Int, parts: [WordPart], layout: KeyboardLayout)?

  private var epoch = 0
  private var typingRevision = 0
  private var committedRevision = 0
  private var isRested = false
  private var engineKnowsText = false

  private static let longestWord = 64
  private static let longestRun = 1024
  private static let longestQuestion = 192
  private static let longestHistory = 16
  private static let retries = 5

  init(
    client: any KeyboardTextClient, engine: LayoutEngine?, layout: KeyboardLayout,
    options: KeyboardPreferences, bundle: String,
    pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  ) {
    self.client = client
    self.engine = engine
    self.layout = layout
    self.options = options
    self.bundle = bundle
    self.pause = pause
  }

  // An editor can keep its IMK session across switches to Settings. Finish the
  // current word with its original rules before taking a new preference snapshot.
  func refreshPreferences(_ read: () -> KeyboardPreferences?) -> Bool {
    guard word == nil || word?.endsInSpace == true else { return true }
    guard let next = read(), next.enabled else {
      finish()
      return false
    }
    if next.mode != options.mode || next.spelling != options.spelling
      || next.exceptions.words != options.exceptions.words || next.shortcuts != options.shortcuts
    {
      finish()
      options = next
    }
    return true
  }

  @discardableResult func type(_ character: String) -> Bool {
    guard let client else { return false }
    forgetLostMark()
    guard word != nil || client.marked == nil else { return false }
    guard options.enabled, client.selection != nil else {
      client.insert(character, replacing: nil)
      return true
    }
    guard let unit = character.utf16.first, character.utf16.count == 1, unit > 0x20, unit != 0xA0
    else {
      commitWord()
      client.insert(character, replacing: nil)
      append(character.utf16.map { Unit(code: $0, layout: nil) })
      evaluate(after: .key)
      return true
    }
    var committedEnd: Int?
    if let word,
      word.endsInSpace || (word.keys.count >= Self.longestWord && !Script.isDependent(unit))
    {
      if word.endsInSpace { committedEnd = word.start + word.text.utf16.count }
      commitWord()
      flush()
    }
    if word == nil, !begin(committedEnd: committedEnd) { return false }
    dropOffersInWord()
    word?.append(unit, typedIn: layout)
    markWord()
    evaluate(after: .key)
    return true
  }

  func space() -> Bool {
    forgetLostMark()
    guard let word else { return false }
    // A web editor also handles Backspace when the IME has no active composition.
    // Keep a trailing space in that composition until the next word starts.
    if let selection = client?.selection, selection == client?.marked,
      word.keys.count < Self.longestWord
    {
      self.word?.append(0x20, typedIn: layout)
      markWord()
      evaluate(after: .key)
      return true
    }
    commitWord(adding: " ")
    if !flush() { evaluate(after: .key) }
    return true
  }

  func backspace() -> Bool {
    forgetLostMark()
    guard word != nil else {
      guard !run.isEmpty else { return false }
      waiting = []
      layoutOffers = []
      spellingOffers = []
      typingRevision += 1
      committedRevision += 1
      isJustCorrected = false
      publish()
      rest()
      return false
    }
    dropOffersInWord()
    word?.removeLast()
    if let current = word, current.keys.isEmpty {
      word = nil
      client?.mark("", at: current.start)
    } else {
      markWord()
    }
    evaluate(after: .deletion)
    return true
  }

  /// Return ends the last word, and in a chat it also sends it. No answer is waited for.
  func finishAtReturn() {
    forgetLostMark()
    if let atReturn, atReturn.typingRevision == typingRevision, let word, !word.isAnswered {
      self.word?.convert(atReturn.parts, upTo: word.keys.count)
      if self.word?.isFlipped == true { layout = atReturn.layout }
    }
    commitAndClear()
  }

  func finish() {
    forgetLostMark()
    commitAndClear()
  }

  private func commitAndClear() {
    if let word { client?.insert(word.text, replacing: nil) }
    clear()
  }

  func invalidate() { clear() }

  func correct() {
    guard options.enabled else { return }
    forgetLostMark()
    if let offer = visibleOffers.first { return accept(offer) }
    if let word {
      guard canChangeWord else { return }
      if word.isFlipped { return keepKeys() }
      self.word?.convertAll()
      markWord()
      return evaluate(after: .edit)
    }
    sync()
    guard let range = lastTypedWord, let typedIn = run[range.lowerBound].layout else { return }
    if let last = history.last, isJustCorrected || NSMaxRange(last.range) == range.upperBound {
      _ = undo()
      return
    }
    let typed = run[range].map(\.code)
    let replacement = typed.map { Script.opposite($0, from: typedIn) }
    guard replacement != typed else { return }
    waiting.append(
      Edit(
        reason: .layout, range: NSRange(range), typed: typed, replacement: replacement,
        layout: typedIn.opposite, previous: typedIn))
    flush()
  }

  func undo() -> Bool {
    forgetLostMark()
    guard word == nil || canChangeWord else { return false }
    if word?.isFlipped == true {
      keepKeys()
      return true
    }
    sync()
    guard canEditRun, let last = history.popLast() else { return false }
    waiting.append(last)
    commitWord()
    if !flush() { evaluate(after: .edit) }
    return true
  }

  func choose(_ id: UUID, apply: Bool) {
    forgetLostMark()
    guard let offer = visibleOffers.first(where: { $0.id == id }) else { return }
    if apply { return accept(offer) }
    remove(offer)
    let isLayout = offer.edit.reason == .layout
    let range = offer.edit.range.location..<NSMaxRange(offer.edit.range)
    for index in range.clamped(to: run.indices) {
      run[index].keepsSpelling = true
      if isLayout { run[index].keepsLayout = true }
    }
    if range.upperBound > run.count {
      word?.keepsSpelling = true
      if isLayout { word?.isAnswered = true }
      dropOffersInWord()
    }
    publish()
    evaluate(after: .edit)
  }

  private func accept(_ offer: Offer) {
    remove(offer)
    guard word == nil || canChangeWord else { return publish() }
    let edit = offer.edit
    guard isInWord(edit.range) else {
      waiting.append(edit)
      commitWord()
      if !flush() { evaluate(after: .edit) }
      return
    }
    dropOffersInWord()
    if edit.reason == .layout {
      let part = (start: edit.range.location - run.count, text: edit.replacement)
      let count = word?.keys.count ?? 0
      word?.convert([part], upTo: count)
      word?.isAnswered = true
      markWord()
    } else {
      commitWord(changing: edit)
    }
    evaluate(after: .edit)
  }

  private func keepKeys() {
    dropOffersInWord()
    word?.keepKeys()
    markWord()
    evaluate(after: .edit)
  }

  private func begin(committedEnd: Int?) -> Bool {
    guard let client, client.marked == nil, let caret = client.selection else { return false }
    sync()
    let token = run.reversed().prefix { !$0.isSpace }.reversed().map(\.code)
    word = Word(
      base: layout, token: token, start: caret.location,
      followsCommit: committedEnd == caret.location && caret.length == 0)
    return true
  }

  private func markWord() {
    guard let word else { return }
    layout = word.isFlipped ? word.base.opposite : word.base
    client?.mark(word.text, at: word.start)
  }

  private var canChangeWord: Bool {
    guard let client, let word else { return false }
    let text = word.text
    let expected = NSRange(location: word.start, length: text.utf16.count)
    guard client.marked == expected, let selection = client.selection else { return false }
    // IMK may select the whole composition while substring queries still read the
    // document underneath it. Only the active source can vouch for that exact mark.
    // When one key commits a space and starts a word, the insertion point can still
    // be at the end of the commit until the next key reaches the editor.
    let committedCaret =
      word.followsCommit && word.keys.count == 1
      && selection == NSRange(location: word.start, length: 0)
    if selection == expected || committedCaret {
      return client.sentMark?.matches(expected, text: text, document: client.text(in: expected))
        == true
    }
    guard selection == NSRange(location: NSMaxRange(expected), length: 0),
      let value = client.text(in: expected)
    else { return false }
    return value.utf16.elementsEqual(text.utf16)
  }

  private func forgetLostMark() {
    if word != nil, !canChangeWord { clear() }
  }

  private func commitWord(changing edit: Edit? = nil, adding suffix: String = "") {
    guard let word else { return }
    var text = word.units.map(\.code)
    if let edit {
      let start = edit.range.location - run.count
      text.replaceSubrange(start..<(start + edit.range.length), with: edit.replacement)
    }
    client?.insert(String(decoding: text, as: UTF16.self) + suffix, replacing: nil)
    self.word = nil
    let start = run.count
    append(word.units)
    if word.isFlipped {
      remember(
        Edit(
          reason: .undo, range: NSRange(location: start, length: word.keys.count),
          typed: word.units.map(\.code), replacement: word.keys.map(\.raw), layout: word.base,
          previous: word.base.opposite))
    }
    if let edit { record(edit) }
    append(suffix.utf16.map { Unit(code: $0, layout: layout) })
    trim()
  }

  private func append(_ units: [Unit]) {
    guard !units.isEmpty else { return }
    run += units
    committedRevision += 1
  }

  private func trim() {
    guard run.count > Self.longestRun else { return }
    let cut = wordStart(from: run.count - Self.longestRun / 2)
    let last = run[cut - 1].code
    replace(NSRange(location: 0, length: cut), with: [])
    anchor = anchor.map { $0 + cut }
    lead = last
  }

  private func wordStart(from index: Int) -> Int {
    guard index > 0 else { return 0 }
    return (index..<run.count).first { run[$0 - 1].isSpace } ?? index
  }

  private func replace(_ range: NSRange, with units: [Unit]) {
    guard range.length > 0 || !units.isEmpty else { return }
    run.replaceSubrange(range.location..<NSMaxRange(range), with: units)
    committedRevision += 1
    let move = units.count - range.length
    func moved(_ edit: Edit) -> Edit? {
      if NSMaxRange(edit.range) <= range.location { return edit }
      guard edit.range.location >= NSMaxRange(range) else { return nil }
      var edit = edit
      edit.range.location += move
      return edit
    }
    func moved(_ offer: Offer) -> Offer? { moved(offer.edit).map { Offer(id: offer.id, edit: $0) } }
    history = history.compactMap(moved)
    waiting = waiting.compactMap(moved)
    layoutOffers = layoutOffers.compactMap(moved)
    spellingOffers = spellingOffers.compactMap(moved)
  }

  private func restart(at caret: Int?) {
    replace(NSRange(location: 0, length: run.count), with: [])
    history = []
    waiting = []
    layoutOffers = []
    spellingOffers = []
    anchor = caret
    lead = caret.flatMap {
      $0 > 0 ? client?.text(in: NSRange(location: $0 - 1, length: 1))?.utf16.last : nil
    }
  }

  private func sync() {
    guard word == nil, let client, client.marked == nil else { return }
    guard let caret = client.selection else { return restart(at: nil) }
    guard caret.length == 0, let anchor, caret.location >= anchor,
      caret.location - anchor <= 2 * Self.longestRun
    else { return restart(at: caret.location) }
    let count = caret.location - anchor
    var now: [UInt16] = []
    if count > 0 {
      guard let text = client.text(in: NSRange(location: anchor, length: count)) else {
        if count != run.count { restart(at: caret.location) }
        return
      }
      now = Array(text.utf16)
    }
    let same = zip(run, now).prefix { Script.isSame($0.code, $1) }.count
    if same == now.count {
      if same < run.count { replace(NSRange(location: same, length: run.count - same), with: []) }
    } else if same == run.count, now[same...].allSatisfy(Script.isSpace) {
      append(now[same...].map { Unit(code: $0, layout: nil) })
    } else {
      restart(at: caret.location)
    }
  }

  private var lastTypedWord: Range<Int>? {
    guard let last = run.lastIndex(where: { !$0.isSpace }), let layout = run[last].layout
    else { return nil }
    var start = last
    while start > 0, !run[start - 1].isSpace, run[start - 1].layout == layout { start -= 1 }
    return start..<(last + 1)
  }

  private var canEditRun: Bool {
    guard let client, let anchor, client.selection != nil else { return false }
    return run.isEmpty || client.text(in: NSRange(location: anchor, length: run.count)) != nil
  }

  private var isVerified: Bool {
    guard word == nil, let client, let anchor, client.marked == nil,
      client.selection == NSRange(location: anchor + run.count, length: 0),
      let text = client.text(in: NSRange(location: anchor, length: run.count))
    else { return false }
    return text.utf16.count == run.count
      && zip(run, text.utf16).allSatisfy { Script.isSame($0.code, $1) }
  }

  /// Writes what waits, one word at a time. Browsers show a commit some milliseconds late, so a
  /// reading that does not fit is repeated a few times. The next key puts the rest off.
  @discardableResult private func flush(retries: Int = PimTypingSession.retries) -> Bool {
    retrying?.cancel()
    guard word == nil, !waiting.isEmpty else { return false }
    guard canEditRun else {
      waiting = []
      return false
    }
    var hasWritten = false
    while let edit = waiting.first {
      guard NSMaxRange(edit.range) <= run.count,
        run[edit.range.location..<NSMaxRange(edit.range)].map(\.code) == edit.typed
      else {
        waiting.removeFirst()
        continue
      }
      guard isVerified, let anchor else { break }
      waiting.removeFirst()
      client?.insert(
        String(decoding: edit.replacement, as: UTF16.self),
        replacing: NSRange(
          location: anchor + edit.range.location, length: edit.range.length))
      record(edit)
      hasWritten = true
    }
    if hasWritten { evaluate(after: .edit) }
    guard !waiting.isEmpty else { return hasWritten }
    guard retries > 0 else {
      waiting = []
      return hasWritten
    }
    let epoch = epoch
    retrying = Task { [weak self, pause] in
      await pause(.milliseconds(40))
      guard !Task.isCancelled, let self, self.epoch == epoch else { return }
      flush(retries: retries - 1)
    }
    return hasWritten
  }

  private func record(_ edit: Edit) {
    let units = edit.replacement.map {
      Unit(
        code: $0, layout: edit.layout, keepsLayout: true, keepsSpelling: edit.reason != .layout)
    }
    replace(edit.range, with: units)
    isJustCorrected = edit.reason != .undo
    if isJustCorrected { remember(edit.reversed) }
    let end = edit.range.location + units.count
    if edit.layout != edit.previous, run[end...].allSatisfy(\.isSpace) { layout = edit.layout }
  }

  private func remember(_ edit: Edit) {
    history.append(edit)
    if history.count > Self.longestHistory { history.removeFirst() }
  }

  private enum Change { case key, deletion, edit }

  private func evaluate(after change: Change) {
    typingRevision += 1
    if change != .edit {
      isRested = false
      isJustCorrected = false
    }
    let typingRevision = typingRevision
    let question = question(isTyping: change != .deletion)
    enqueue { session in
      if let question, let engine = session.engine {
        let epoch = session.epoch
        session.engineKnowsText = true
        let answer = await engine.analyze(question.asked)
        guard epoch == session.epoch else { return }
        await session.receive(answer, to: question)
        await session.prepareForReturn(question)
      }
      await session.review(typingRevision)
    }
    rest()
  }

  private func enqueue(_ job: @escaping @MainActor (PimTypingSession) async -> Void) {
    let epoch = epoch
    work = Task { [weak self, work] in
      await work?.value
      guard let self, self.epoch == epoch else { return }
      await job(self)
    }
  }

  private func rest() {
    resting?.cancel()
    let typingRevision = typingRevision
    resting = Task { [weak self, pause] in
      await pause(KeyHistory.rest)
      guard !Task.isCancelled, let self, self.typingRevision == typingRevision else { return }
      isRested = true
      let committedRevision = committedRevision
      sync()
      if committedRevision != self.committedRevision { return evaluate(after: .deletion) }
      enqueue { await $0.review(typingRevision) }
    }
  }

  private func question(isTyping: Bool) -> Question? {
    guard engine != nil, let mode = options.mode, word != nil || !run.isEmpty else { return nil }
    let offset = wordStart(from: run.count - Self.longestQuestion)
    let keys = word?.keys.map(\.raw) ?? []
    let base = word?.base ?? layout
    let units = run[offset...].map(\.code) + keys
    let asked = LayoutQuestion(
      text: String(decoding: units, as: UTF16.self),
      layouts: run[offset...].map(\.layout) + Array(repeating: base, count: keys.count),
      activeLayout: base, caret: units.count, mode: mode, app: bundle, field: field.uuidString)
    return Question(
      asked: asked, offset: offset, committedRevision: committedRevision,
      typingRevision: typingRevision, word: word?.id,
      keys: keys.count, isTyping: isTyping)
  }

  private func edits(
    _ answer: LayoutAnswer?, to question: Question
  ) -> (found: [Edit], destination: KeyboardLayout?) {
    let edit = answer.flatMap {
      SentenceEdit(
        question.asked, $0, paragraph: .init(before: question.asked.text, after: "", start: 0),
        field: field, epoch: epoch, revision: question.typingRevision,
        exceptions: options.exceptions)
    }
    var found: [Edit] = []
    if let edit {
      for (range, word) in zip(edit.ranges, edit.words) {
        guard let typedIn = question.asked.layouts?[range.location] else { continue }
        found.append(
          Edit(
            reason: .layout,
            range: NSRange(location: range.location + question.offset, length: range.length),
            typed: Array(word.typed.utf16), replacement: Array(word.replacement.utf16),
            layout: typedIn.opposite, previous: typedIn))
      }
    }
    found.removeAll { !beginsHere($0.range, in: $0.previous) }
    return (found, edit?.destination)
  }

  private func parts(of edits: [Edit]) -> [WordPart] {
    edits.map { (start: $0.range.location - run.count, text: $0.replacement) }
  }

  /// Auto leaves a word alone that can still go on. Would it, if Return ended the word here?
  private func prepareForReturn(_ question: Question) async {
    func isCurrent() -> Bool {
      question.typingRevision == typingRevision && question.committedRevision == committedRevision
        && question.word == word?.id
    }
    guard question.asked.mode == .auto, question.isTyping, isCurrent(), let engine, let word,
      !word.isConverted, !word.isAnswered
    else { return }
    let epoch = epoch
    let answer = await engine.answerAtReturn(question.asked)
    guard epoch == self.epoch, isCurrent() else { return }
    let (found, destination) = edits(answer, to: question)
    // What stands before the word is committed, and there is no time to change that too.
    guard !found.isEmpty, found.allSatisfy({ isInWord($0.range) }) else { return }
    atReturn = (typingRevision, parts(of: found), destination ?? layout)
  }

  private func receive(_ answer: LayoutAnswer?, to question: Question) async {
    guard question.committedRevision == committedRevision,
      question.word == nil || question.word == word?.id
    else { return }
    var (found, destination) = edits(answer, to: question)
    let active = question.asked.activeLayout
    let isAuto = question.asked.mode == .auto
    let inWord = found.filter { isInWord($0.range) }
    found.removeAll { NSMaxRange($0.range) > run.count || keepsLayout($0) }
    guard isAuto else {
      guard question.typingRevision == typingRevision else { return }
      if let word, !word.isAnswered, !word.isLink { found += inWord }
      layoutOffers = Self.offers(found, keeping: layoutOffers)
      return
    }
    if !inWord.isEmpty, destination != active {
      await convertWord(parts(of: inWord), for: question)
      guard question.committedRevision == committedRevision else { return }
    }
    guard question.isTyping else { return }
    waiting += found.filter { new in
      !waiting.contains { NSIntersectionRange($0.range, new.range).length > 0 }
    }
    if !waiting.isEmpty, word?.endsInSpace == true, canChangeWord { commitWord() }
    flush()
  }

  /// Browsers show marked text some milliseconds late, so the word may have to be read again.
  private func convertWord(_ parts: [WordPart], for question: Question) async {
    for _ in 0..<Self.retries where !canChangeWord {
      guard question.typingRevision == typingRevision else { return }
      await pause(.milliseconds(40))
    }
    guard question.committedRevision == committedRevision, let word, word.id == question.word,
      !word.isAnswered,
      question.isTyping || word.isConverted, canChangeWord
    else { return }
    let before = word.text
    self.word?.convert(parts, upTo: question.keys)
    if self.word?.text.utf16.elementsEqual(before.utf16) == false { markWord() }
  }

  private func keepsLayout(_ edit: Edit) -> Bool {
    let range = edit.range.location..<NSMaxRange(edit.range)
    if run[range].contains(where: \.keepsLayout) { return true }
    guard edit.previous == .english else { return false }
    let start = run[..<range.lowerBound].lastIndex(where: \.isSpace).map { $0 + 1 } ?? 0
    let end = run[range.upperBound...].firstIndex(where: \.isSpace) ?? run.count
    return Script.isLink(run[start..<end].map(\.code))
  }

  private func beginsHere(_ range: NSRange, in layout: KeyboardLayout) -> Bool {
    guard range.location == 0, let lead else { return true }
    return layout == .english ? !(0x21...0x7E).contains(lead) : !Script.isThai(lead)
  }

  private func review(_ typingRevision: Int) async {
    guard typingRevision == self.typingRevision else { return }
    let units = run + (word?.units ?? [])
    var eligible: [SpellingLanguage: IndexSet] = [:]
    for (index, unit) in units.enumerated() where !unit.keepsSpelling {
      guard let layout = unit.layout else { continue }
      let language: SpellingLanguage = layout == .thai ? .thai : .english
      if options.spelling.contains(language) { eligible[language, default: []].insert(index) }
    }
    let blocked = layoutOffers.map(\.edit.range) + waiting.map(\.range)
    for range in blocked {
      let places = IndexSet(integersIn: range.location..<NSMaxRange(range))
      eligible = eligible.mapValues { $0.subtracting(places) }
    }
    var matches: [SpellingMatch] = []
    if !eligible.isEmpty {
      matches = await Self.misspellings(
        String(decoding: units.map(\.code), as: UTF16.self), caret: units.count,
        eligible: eligible, exceptions: options.exceptions)
      guard typingRevision == self.typingRevision else { return }
    }
    let isInsideWord = isInsideWord
    let found = matches.compactMap { match -> Edit? in
      let layout: KeyboardLayout = match.language == .thai ? .thai : .english
      let isLast = match.language == .english && NSMaxRange(match.range) == units.count
      guard beginsHere(match.range, in: layout), !isLast || (isRested && !isInsideWord)
      else { return nil }
      return Edit(
        reason: .spelling, range: match.range, typed: Array(match.typed.utf16),
        replacement: Array(match.replacement.utf16), layout: layout, previous: layout)
    }
    let earlier = spellingOffers.map(\.edit).filter { old in
      NSMaxRange(old.range) < run.count
        && !(found.map(\.range) + blocked).contains {
          NSIntersectionRange($0, old.range).length > 0
        }
    }
    spellingOffers = Self.offers(earlier + found, keeping: spellingOffers)
    publish()
  }

  private nonisolated static func misspellings(
    _ text: String, caret: Int, eligible: [SpellingLanguage: IndexSet],
    exceptions: LayoutExceptions
  ) async -> [SpellingMatch] {
    SpellingMatch.all(in: text, caret: caret, eligible: eligible, exceptions: exceptions)
  }

  private var isInsideWord: Bool {
    guard let client, let anchor else { return false }
    let caret = anchor + run.count + (word?.keys.count ?? 0)
    guard client.selection == NSRange(location: caret, length: 0),
      let next = client.text(in: NSRange(location: caret, length: 1))?.utf16.first
    else { return false }
    return Script.isLatinLetter(next)
  }

  private static func offers(_ edits: [Edit], keeping old: [Offer]) -> [Offer] {
    edits.map { edit in
      let same = old.first {
        $0.edit.range == edit.range && $0.edit.typed == edit.typed
          && $0.edit.replacement == edit.replacement
      }
      return Offer(id: same?.id ?? UUID(), edit: edit)
    }
  }

  private func isInWord(_ range: NSRange) -> Bool { word != nil && range.location >= run.count }

  private var visibleOffers: [Offer] {
    guard !layoutOffers.isEmpty || !spellingOffers.isEmpty else { return [] }
    let canEditRun = canEditRun
    let layout = layoutOffers.sorted { $0.edit.range.location > $1.edit.range.location }
    let spelling = spellingOffers.sorted { $0.edit.range.location < $1.edit.range.location }
    let ownsMark = canChangeWord
    return (layout + spelling).filter { isInWord($0.edit.range) ? ownsMark : canEditRun }
  }

  private func dropOffersInWord() {
    layoutOffers.removeAll { NSMaxRange($0.edit.range) > run.count }
    spellingOffers.removeAll { NSMaxRange($0.edit.range) > run.count }
  }

  private func remove(_ offer: Offer) {
    layoutOffers.removeAll { $0.id == offer.id }
    spellingOffers.removeAll { $0.id == offer.id }
  }

  private func publish() {
    let choices =
      visibleOffers
      .enumerated().map { index, offer in
        KeyboardChoice(
          id: offer.id, typed: String(decoding: offer.edit.typed, as: UTF16.self),
          replacement: String(decoding: offer.edit.replacement, as: UTF16.self),
          shortcutHint: index == 0 && shortcuts.correct != .unassigned
            ? shortcuts.correct.label(thai: false) : nil)
      }
    guard !choices.isEmpty || !shown.isEmpty else { return }
    shown = choices
    client?.show(choices)
  }

  private func clear() {
    epoch += 1
    typingRevision += 1
    resting?.cancel()
    retrying?.cancel()
    client?.sentMark = nil
    word = nil
    atReturn = nil
    restart(at: nil)
    publish()
    guard engineKnowsText else { return }
    engineKnowsText = false
    work = Task { [engine, work] in
      await work?.value
      await engine?.reset()
    }
  }
}

private struct Unit {
  let code: UInt16
  let layout: KeyboardLayout?
  var keepsLayout = false
  var keepsSpelling = false

  var isSpace: Bool { Script.isSpace(code) }
}

/// New letters for the keys of a word from `start` on.
private typealias WordPart = (start: Int, text: [UInt16])

@MainActor private struct Word {
  struct Key {
    let raw: UInt16
    let other: UInt16
    var new: UInt16?
  }

  private(set) var id = UUID()
  let base: KeyboardLayout
  private(set) var keys: [Key] = []
  private(set) var isConverted = false
  private(set) var isLink = false
  var isAnswered = false
  var keepsSpelling = false
  private let token: [UInt16]
  let start: Int
  private(set) var followsCommit: Bool

  init(base: KeyboardLayout, token: [UInt16], start: Int, followsCommit: Bool) {
    self.base = base
    self.token = token
    self.start = start
    self.followsCommit = followsCommit
  }

  var endsInSpace: Bool { keys.last?.raw == 0x20 }

  var isFlipped: Bool { isConverted && (isAnswered || !isLink) }

  var units: [Unit] {
    let isFlipped = isFlipped
    return keys.map { key in
      let new = isFlipped ? key.new : nil
      return Unit(
        code: new ?? key.raw, layout: new == nil ? base : base.opposite,
        keepsLayout: isFlipped || isAnswered, keepsSpelling: keepsSpelling)
    }
  }

  var text: String { String(decoding: units.map(\.code), as: UTF16.self) }

  mutating func append(_ unit: UInt16, typedIn layout: KeyboardLayout) {
    let opposite = Script.opposite(unit, from: layout)
    let (raw, other) = layout == base ? (unit, opposite) : (opposite, unit)
    keys.append(Key(raw: raw, other: other, new: isConverted ? other : nil))
    checkLink()
  }

  mutating func removeLast() {
    keys.removeLast()
    followsCommit = false
    id = UUID()
    checkLink()
  }

  mutating func convert(_ parts: [WordPart], upTo count: Int) {
    for index in keys.indices { keys[index].new = index < count ? nil : keys[index].other }
    for part in parts {
      for (index, unit) in zip(part.start..., part.text) { keys[index].new = unit }
    }
    isConverted = true
  }

  mutating func convertAll() {
    convert([], upTo: 0)
    isAnswered = true
  }

  mutating func keepKeys() {
    for index in keys.indices { keys[index].new = nil }
    isConverted = false
    isAnswered = true
    keepsSpelling = true
  }

  private mutating func checkLink() {
    isLink = base == .english && Script.isLink(token + keys.prefix { $0.raw != 0x20 }.map(\.raw))
  }
}

private struct Edit {
  enum Reason { case layout, spelling, undo }

  let reason: Reason
  var range: NSRange
  let typed: [UInt16]
  let replacement: [UInt16]
  let layout: KeyboardLayout
  let previous: KeyboardLayout

  var reversed: Edit {
    Edit(
      reason: .undo, range: NSRange(location: range.location, length: replacement.count),
      typed: replacement, replacement: typed, layout: previous, previous: layout)
  }
}

private struct Offer {
  let id: UUID
  let edit: Edit
}

private struct Question: Sendable {
  let asked: LayoutQuestion
  let offset: Int
  let committedRevision: Int
  let typingRevision: Int
  let word: UUID?
  let keys: Int
  let isTyping: Bool
}

@MainActor private enum Script {
  private static let opposites: [KeyboardLayout: [UInt16: UInt16]] = Keyboard.withShippedLayouts {
    var result: [KeyboardLayout: [UInt16: UInt16]] = [:]
    let units = Array(UInt16(0x21)...0x7E) + Array(UInt16(0x0E01)...0x0E5B)
    for layout in [KeyboardLayout.english, .thai] {
      for unit in units {
        let text = String(decoding: [unit], as: UTF16.self)
        guard let other = Keyboard.convert(text, from: layout)?.utf16, other.count == 1
        else { continue }
        result[layout, default: [:]][unit] = other.first
      }
    }
    return result
  }

  static func opposite(_ unit: UInt16, from layout: KeyboardLayout) -> UInt16 {
    opposites[layout]?[unit] ?? unit
  }

  nonisolated static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0xA0 }

  /// Web editors publish a Space as a no-break space.
  nonisolated static func isSame(_ typed: UInt16, _ shown: UInt16) -> Bool {
    typed == shown || (isSpace(typed) && isSpace(shown))
  }

  nonisolated static func isThai(_ unit: UInt16) -> Bool { (0x0E01...0x0E5B).contains(unit) }

  nonisolated static func isLatinLetter(_ unit: UInt16) -> Bool {
    (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
  }

  nonisolated static func isDependent(_ unit: UInt16) -> Bool {
    (0x0E30...0x0E3A).contains(unit) || (0x0E47...0x0E4E).contains(unit)
  }

  static func isLink(_ units: [UInt16]) -> Bool {
    let token = String(decoding: units, as: UTF16.self)
    if token.contains("@") || token.contains("://") { return true }
    guard token.contains("."),
      token.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_+\-]*(?:\.[A-Za-z0-9_+\-]+)+/) != nil,
      TranslationRules.hasLink(token)
    else { return false }
    return TranslationRules.isDetectedLink(token)
      || !token.split(separator: ".").dropFirst().allSatisfy(readsAsThai)
  }

  private static let maiMuan = [
    "ใกล้", "ใคร", "ใคร่", "ใจ", "ใช่", "ใช้", "ใด", "ใต้", "ใน", "ใบ", "ใบ้", "ใฝ่", "ใภ้", "ใย",
    "ใส", "ใส่", "ให้", "ใหญ่", "ใหม่", "ใหล",
  ].map { Array($0.utf16) }

  private static func readsAsThai(_ part: Substring) -> Bool {
    let word = [0x0E43] + part.utf16.map { opposite($0, from: .english) }
    return maiMuan.contains { known in
      if known.starts(with: word) { return true }
      return word.starts(with: known) && !isDependent(word[known.count])
    }
  }
}

// Reflection would show the text to anything that prints a session, such as a failed assertion.
extension PimTypingSession: CustomReflectable, CustomStringConvertible {
  nonisolated var description: String { "PimTypingSession" }
  nonisolated var customMirror: Mirror { Mirror(self, children: []) }
}
