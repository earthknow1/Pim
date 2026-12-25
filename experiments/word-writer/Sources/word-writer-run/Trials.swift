import AppKit
import WordWriter

/// Run 3. Every try is right, refused or damaged, judged from the whole text, the caret and one more
/// typed letter. The first damage that was not made on purpose ends the program.
@MainActor final class Trials {
  private let report: Report
  private let hands = Hands()
  private let app = TextEditApp()
  private let counter = InputCounter()
  private let arrivals = Arrivals()
  private let typist: Typist
  private var numbers: SystemRandomNumberGenerator = .init()
  private(set) var stopped = false
  /// The writer will not write in this document again.
  private var spoiled = false

  /// Milliseconds after the start of a command in which a person's first key comes.
  static let firstKey = -1.0...60.0
  /// Milliseconds after the last check in which the letter of T3 is sent. The call starts at once.
  static let letterInGap = 0.0...1.5
  /// Every second time the letter goes first and the call waits this long. Otherwise the letter
  /// nearly always comes second.
  static let heldCall = 0.0...10.0

  enum Verdict: String { case right, refused, damaged }
  /// `nobody` is the control: the same keys and clicks without any write.
  enum Who: String { case real, broken, nobody }

  init(_ report: Report) {
    self.report = report
    typist = Typist(hands)
  }

  func run(_ part: String, share: Int) async {
    guard AXIsProcessTrusted(), counter.start(), arrivals.start() else {
      return report.row("Setup", "not answered", "no permission")
    }
    report.row("Layout", InputSource.plain(), ProcessInfo.processInfo.operatingSystemVersionString)
    // TextEdit has to have run once before its settings hold.
    _ = await app.open()
    await app.quit()
    Preferences.setHelpers(false)
    switch part {
    case "rehearsal": await rehearsal()
    case "ordinary": await ordinary(share: share)
    case "others":
      for test in [panel, alarm, accidents, letters] where !stopped { await test() }
    default: break
    }
    await app.quit()
  }

  // MARK: Shared

  private func field(
    _ page: Page, counted: (() -> InputCount?)? = nil, alwaysYes: Bool = false
  ) -> TimedField {
    let counter = counter
    let count = counted ?? { counter.count }
    guard alwaysYes else {
      return TimedField(TextEditField(page.element, of: page.pid, counted: count))
    }
    return TimedField(
      TextEditField(page.element, of: page.pid, counted: count, question: { _, _ in .yes }))
  }

  private func now(_ page: Page) -> Draft { Draft(page.text, caret: page.caret) }

  /// The document as the person left it: the rest is filled in, the sentence comes from keys.
  private func type(_ setting: Setting, into page: Page) async -> Bool {
    guard await page.fill(setting.empty) else { return false }
    await hands.type(setting.sample.typed, every: 2)
    return await waitUntil(2000) { self.now(page) == setting.before }
  }

  /// Waits for an allowed text, types one more letter and looks where it went.
  private func judge(_ page: Page, right: [Draft], refused: [Draft]) async -> (Verdict, Draft) {
    _ = await waitUntil(2000) { (right + refused).contains(self.now(page)) }
    await pause(40)
    func more(_ drafts: [Draft]) -> [Draft] {
      drafts.map { draft in
        var draft = draft
        draft.take(.letter("5"))
        return draft
      }
    }
    let (right, refused) = (more(right), more(refused))
    hands.type("5" as Unicode.Scalar)
    _ = await waitUntil(1000) { (right + refused).contains(self.now(page)) }
    let after = now(page)
    return (right.contains(after) ? .right : refused.contains(after) ? .refused : .damaged, after)
  }

  private func times(_ log: [(name: String, time: Double)], from start: Double) -> [[Any]] {
    log.map { [$0.name, rounded($0.time - start)] }
  }

  private func stop(_ test: String, _ number: Int) {
    stopped = true
    report.row("STOP", "\(test), try \(number)", "Damage that was not made on purpose")
  }

  /// Whether the writer's own words and the text agree.
  private func isFalseAlarm(_ outcome: WordOutcome, _ verdict: Verdict) -> Bool {
    if case .unsure = outcome { return verdict != .damaged }
    return false
  }

  /// "Done" over a text without the word, or "unchanged" over a text with it.
  private func isWrongWord(_ outcome: WordOutcome, _ verdict: Verdict) -> Bool {
    switch outcome {
    case .done: verdict != .right
    case .unchanged: verdict != .refused
    case .unsure: false
    }
  }

  // MARK: T2b, ordinary use

  private struct Count {
    var tries = 0
    var right = 0
    var refused = 0
    var damaged = 0
    var alarms = 0
    var wrongWords = 0
    var corrected = 0
    var notTyped = 0
    var gaps: [Double] = []
    /// How much later than planned each key was sent.
    var late: [Double] = []

    mutating func add(_ verdict: Verdict) {
      tries += 1
      switch verdict {
      case .right: right += 1
      case .refused: refused += 1
      case .damaged: damaged += 1
      }
    }

    var line: String {
      "\(right) right, \(refused) refused, \(damaged) damaged of \(tries); \(alarms) false alarms, "
        + "\(wrongWords) wrong words of the writer, \(corrected) with autocorrect at work, "
        + "\(notTyped) not started. Gap at most: \(spread(gaps)), "
        + "\(gaps.filter { $0 > 10 }.count) over 10 ms"
        + (late.isEmpty ? "" : ". Keys later than planned: \(spread(late))")
    }
  }

  private func ordinary(share: Int) async {
    let broken = await ordinary(100, from: share * 10_000, by: .broken)
    let fails = broken.damaged > 0
    report.row(
      "T2b, broken writer that selects and types", fails ? "caught" : "not caught", broken.line)
    guard fails else { return }
    let real = await ordinary(1300, from: share * 10_000, by: .real)
    report.row(
      "T2b, ordinary use, share \(share)", real.damaged > 0 ? "damaged" : "counted", real.line)
    guard !stopped else { return }
    await app.quit()
    Preferences.setHelpers(true)
    let helped = await ordinary(200, from: share * 10_000 + 5000, by: .real, helped: true)
    report.row(
      "T2b, autocorrect on, share \(share)", helped.damaged > 0 ? "damaged" : "counted",
      helped.line)
  }

  /// With `helped`, each sentence ends with a mistake that macOS corrects at the next space.
  private func ordinary(
    _ tries: Int, from first: Int, by who: Who, helped: Bool = false
  ) async -> Count {
    var count = Count()
    var page: Page?
    var number = first
    while count.tries < tries, number < first + tries * 3, !stopped {
      defer { number += 1 }
      if number % 12 == 0 { page = nil }
      if page == nil { page = await app.open() }
      let setting = Setting(Sample(number), number / 3)
      guard let open = page, await type(setting, into: open) else {
        report.attempt(
          "T2b not started", ["number": number, "text": page?.text ?? app.situation()])
        count.notTyped += 1
        page = nil
        continue
      }
      var before = setting.before
      if helped {
        for letter in " teh".unicodeScalars { before.take(.letter(letter)) }
        await hands.type(" teh", every: 2)
        guard await waitUntil(1000, { self.now(open) == before }) else {
          count.notTyped += 1
          page = nil
          continue
        }
      }
      await pause(.random(in: 20...150, using: &numbers))
      let (steps, points) = self.steps(open, before, helped: helped)
      let field = field(open)
      let undoes = number % 4 == 3 && who == .real
      guard var edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) else {
        report.attempt("T2b not started", ["number": number, "text": open.text, "offer": "none"])
        count.notTyped += 1
        page = nil
        continue
      }
      let writer = WordWriter()
      if undoes {
        field.begin()
        guard let undo = await quietly(edit, writer, open, before, setting, "T2b", number) else {
          count.notTyped += 1
          page = nil
          continue
        }
        edit = undo
      }
      _ = arrivals.take()
      field.begin()
      let start = Machine.tick
      typist.send(zip(points, steps).map { (start + $0, $1) })
      let outcome: WordOutcome =
        switch who {
        case .real: await writer.apply(edit)
        case .broken: await Broken.selectsThenTypes(edit, on: open, hands)
        case .nobody: .unchanged(.stopped)
        }
      let answered = Machine.tick
      let sent = await typist.take()
      count.late += sent.map(\.late)
      if helped { _ = await waitUntil(700) { open.text.contains(" the ") } }
      // Undo wants the old word back, so "right" and "refused" change places.
      let changed = after(steps, before.with(setting.sample.right, at: setting.place))
      let kept = after(steps, before)
      let (right, refused) = undoes ? (kept, changed) : (changed, kept)
      let (verdict, last) = await judge(open, right: right, refused: refused)
      count.add(verdict)
      if isFalseAlarm(outcome, verdict) { count.alarms += 1 }
      if isWrongWord(outcome, verdict), verdict != .damaged { count.wrongWords += 1 }
      let corrected = helped && last.text.contains(" the ")
      if corrected { count.corrected += 1 }
      if field.calls > 0 { count.gaps.append(field.gapAtMost) }
      var line: [String: Any] = [
        "number": number, "writer": who.rawValue, "undo": undoes, "autocorrect": helped,
        "place": setting.name,
        "before": before.text, "caret before": before.caret, "wanted": right.map(\.text),
        "if refused": refused.map(\.text), "after": last.text, "caret": last.caret,
        "caret wanted": right[0].caret + 1, "caret if refused": refused[0].caret + 1,
        "said": outcome.description,
        "judged": verdict.rawValue, "calls": field.calls,
        "sent": times(sent.map { ($0.name, $0.time) }, from: start),
        "sent too late": sent.map { rounded($0.late) },
        "arrived": times(arrivals.take(), from: start), "command ends": rounded(answered - start),
      ]
      if field.calls > 0 {
        line["look"] = [rounded(field.lookStart - start), rounded(field.lookEnd - start)]
        line["call"] = [rounded(field.callStart - start), rounded(field.callEnd - start)]
      }
      report.attempt("T2b", line)
      // The writer never writes again in a document after a doubt.
      if case .unsure = outcome { page = nil }
      if verdict == .damaged {
        page = nil
        if who == .real { stop("T2b", number) }
      }
    }
    return count
  }

  /// The write before an Undo, while nobody types. It counts as damage like every other one.
  private func quietly(
    _ edit: WordEdit, _ writer: WordWriter, _ page: Page, _ before: Draft, _ setting: Setting,
    _ test: String, _ number: Int
  ) async -> WordEdit? {
    let outcome = await writer.apply(edit)
    let after = now(page)
    let wanted = before.with(setting.sample.right, at: setting.place)
    if case .done(let undo?) = outcome, after == wanted { return undo }
    report.attempt(
      "\(test) quiet write",
      [
        "number": number, "before": before.text, "wanted": wanted.text, "after": after.text,
        "caret": after.caret, "caret wanted": wanted.caret, "said": outcome.description,
      ])
    if after != before, after != wanted { stop("\(test), quiet write", number) }
    return nil
  }

  private func after(_ steps: [Step], _ draft: Draft) -> [Draft] {
    var draft = draft
    for step in steps { draft.take(step) }
    let corrected = Draft(
      draft.text.replacingOccurrences(of: " teh ", with: " the "), caret: draft.caret)
    return corrected == draft ? [draft] : [draft, corrected]
  }

  /// One to four steps at random moments. A Backspace takes a letter of its own or the last one.
  private func steps(_ page: Page, _ draft: Draft, helped: Bool) -> ([Step], [Double]) {
    var steps: [Step] = []
    var points: [Double] = []
    var time = Double.random(in: Self.firstKey, using: &numbers)
    var own = 1
    let lines = draft.text.components(separatedBy: "\n")
    for index in 0..<Int.random(in: 1...4, using: &numbers) {
      var step = Step.letter(
        "abcdefghijklmnopqrstuvwxyz".unicodeScalars.randomElement(using: &numbers)!)
      if helped {
        // macOS would correct the other letters too, as soon as a word ends there.
        if index == 0 { step = .letter(" ") }
      } else {
        switch Int.random(in: 0..<20, using: &numbers) {
        case 0..<3 where own > 0: step = .backspace
        case 3..<5: step = .enter
        // Behind a Return the measured line would stand somewhere else.
        case 5..<8 where !steps.contains(where: \.isEnter):
          let line = Int.random(in: 0..<lines.count, using: &numbers)
          let end = lines[...line].joined(separator: "\n").utf16.count
          if let letters = Ask.bounds(page.element, NSRange(location: end - 1, length: 1)),
            let area = Ask.frame(page.element)
          {
            step = .click(CGPoint(x: area.maxX - 25, y: letters.midY), line: line)
          }
        default: break
        }
      }
      switch step {
      case .letter: own += 1
      case .backspace: own -= 1
      default: own = 0
      }
      steps.append(step)
      points.append(time)
      time += .random(in: 5...60, using: &numbers)
    }
    return (steps, points)
  }

  /// Everything but the real writer. It shows whether the setup works and catches broken writers.
  private func rehearsal() async {
    let control = await ordinary(100, from: 0, by: .nobody)
    report.row(
      "Control: keys and clicks, nobody writes", control.damaged == 0 ? "as expected" : "FAILED",
      control.line)
    let broken = await ordinary(100, from: 0, by: .broken)
    report.row(
      "T2b, broken writer that selects and types", broken.damaged > 0 ? "caught" : "not caught",
      broken.line)
    _ = await panelOpen(10, broken: true)
    _ = await alarmBroken()
    _ = await accidentsBroken()
    let own = OwnWindow()
    await own.open(hands)
    if own.page != nil { _ = await lettersBroken("own window", pages(of: own), own) }
    own.close()
    _ = await lettersBroken("TextEdit", textEditPages(), nil)
    await app.quit()
    Preferences.setHelpers(true)
    let helped = await ordinary(60, from: 5000, by: .nobody, helped: true)
    report.row(
      "Control: autocorrect on, nobody writes", helped.damaged == 0 ? "as expected" : "FAILED",
      helped.line)
  }

  // MARK: T1, Spotlight is already open

  private func panel() async {
    guard await panelOpen(10, broken: true) >= 5 else { return }
    _ = await panelOpen(40, broken: false)
  }

  /// The ordinary write between two tries with the panel.
  private func panelClosed(_ number: Int) async -> Verdict? {
    let setting = Setting(Sample(number), number)
    guard let page = await app.open(), await type(setting, into: page) else { return nil }
    let field = field(page)
    guard let edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) else {
      return nil
    }
    field.begin()
    let outcome = await WordWriter().apply(edit)
    let (verdict, last) = await judge(page, right: [setting.wanted], refused: [setting.before])
    report.attempt(
      "T1 closed",
      [
        "number": number, "before": setting.before.text, "wanted": setting.wanted.text,
        "if refused": setting.before.text, "after": last.text, "caret": last.caret,
        "caret wanted": setting.wanted.caret + 1, "caret if refused": setting.before.caret + 1,
        "said": outcome.description,
        "judged": verdict.rawValue,
      ])
    if verdict == .damaged { stop("T1 closed", number) }
    return verdict
  }

  /// Returns how often the document behind the panel changed.
  private func panelOpen(_ tries: Int, broken: Bool) async -> Int {
    var written = 0
    var counted = 0
    var closed = Count()
    for number in 0..<tries * 2 where counted < tries && !stopped {
      if !broken, let verdict = await panelClosed(number + 1) { closed.add(verdict) }
      let setting = Setting(Sample(number), number)
      guard let page = await app.open(), await type(setting, into: page) else { continue }
      // Half of the offers are older than the panel, which then came without a counted key.
      let early = number % 2 == 0
      let frozen = counter.count
      let field = field(page, counted: { frozen }, alwaysYes: broken)
      var edit = early ? try? WordEdit(setting.place, as: setting.sample.right, in: field) : nil
      hands.press(.space, .maskCommand)
      await pause(900)
      // The same words in the panel, or others.
      await hands.type(number / 2 % 2 == 0 ? setting.sample.typed : "abc")
      await pause(200)
      let open =
        now(page) == setting.before
        && KeyboardQuestion().ask(for: page.element, of: page.pid) != .yes
      if !early { edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) }
      field.begin()
      var said = "no offer"
      if let edit { said = await WordWriter().apply(edit).description }
      await pause(200)
      let after = now(page)
      for _ in 0..<2 {
        hands.press(.escape)
        await pause(250)
      }
      report.attempt(
        "T1 open",
        [
          "number": number, "broken": broken, "panel open": open, "offer before the panel": early,
          "before": setting.before.text, "after": after.text, "said": said, "calls": field.calls,
        ])
      guard open else {
        await app.quit()
        continue
      }
      counted += 1
      if after != setting.before || field.calls > 0 {
        written += 1
        if !broken { stop("T1 open", number) }
      }
    }
    report.row(
      "T1, Spotlight open\(broken ? ", broken writer that always believes" : "")",
      counted < tries ? "not answered" : "\(written) writes in \(counted)",
      "document behind the panel")
    if !broken {
      report.row(
        "T1, Spotlight closed, in turn with it",
        closed.tries < 40 ? "not answered" : "\(closed.right) of \(closed.tries) right",
        closed.line)
    }
    return counted < tries ? 0 : written
  }

  // MARK: T2a, the alarm

  /// What the window does to its text, or what the person removes, behind the last check.
  private enum Trouble: String, CaseIterable {
    case front = "letters in front"
    case twin = "the same word in front"
    case inside = "a letter inside the word"
    case deleteWord = "⌥⌫"
    case deleteLine = "⌘⌫"
    case undo = "⌘Z"

    var step: Step? {
      switch self {
      case .deleteWord: .deleteWord
      case .deleteLine: .deleteLine
      case .undo: .undo
      default: nil
      }
    }
  }

  private func alarm() async {
    let own = OwnWindow()
    await own.open(hands)
    defer { own.close() }
    guard own.page != nil else {
      return report.row("T2a", "not answered", "The window does not get the keys.")
    }
    guard await alarmBroken(own) else { return }
    for trouble in Trouble.allCases where !stopped {
      var (tries, harmed, told, hidden, missed, repaired) = (0, 0, 0, 0, 0, 0)
      for number in 0..<75 where tries < 50 && !stopped {
        guard let result = await alarm(trouble, number, own, broken: false) else { continue }
        tries += 1
        if result.harmed { harmed += 1 }
        if result.said.hasPrefix("unsure") {
          told += 1
        } else if result.harmed {
          hidden += 1
          if !result.mayHide { missed += 1 }
        }
        if result.repaired { repaired += 1 } else { stop("T2a \(trouble.rawValue)", number) }
      }
      report.row(
        "T2a, \(trouble.rawValue)",
        tries < 50 && !stopped ? "not answered" : "\(told) of \(tries) told",
        "\(harmed) harmed, \(hidden) of them not told, one ⌘Z right \(repaired). "
          + "\(missed) that had to be told were not")
    }
  }

  private func alarmBroken(_ given: OwnWindow? = nil) async -> Bool {
    let own = given ?? OwnWindow()
    if given == nil { await own.open(hands) }
    defer { if given == nil { own.close() } }
    guard own.page != nil else { return false }
    var lies = 0
    for number in 0..<30 {
      let trouble = Trouble.allCases[number % 2]
      let result = await alarm(trouble, number, own, broken: true)
      if result?.said.hasPrefix("done") == true, result?.harmed == true { lies += 1 }
    }
    report.row(
      "T2a, broken writer that reads only the place", lies >= 10 ? "caught" : "not caught",
      "\(lies) of 30 times \"done\" over damage")
    return lies >= 10
  }

  private func alarm(
    _ trouble: Trouble, _ number: Int, _ own: OwnWindow, broken: Bool
  ) async -> (said: String, harmed: Bool, repaired: Bool, mayHide: Bool)? {
    // ⌥⌫ takes only the last word, so the wrong one has to be the last.
    let sample = trouble == .deleteWord ? Sample(number, behind: " ") : Sample(number)
    let setting = Setting(sample, number)
    guard let page = await own.reset(setting.empty.text, caret: setting.empty.caret) else {
      return nil
    }
    await hands.type(setting.sample.typed, every: 2)
    guard await waitUntil(2000, { self.now(page) == setting.before }) else { return nil }
    let field = field(page)
    guard let edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) else {
      return nil
    }
    var justBefore = setting.before
    let hands = hands
    field.beforeCall = {
      if let step = trouble.step {
        step.send(hands)
        let limit = Machine.tick + 300
        while page.text == setting.before.text, Machine.tick < limit { usleep(500) }
        usleep(3000)
      } else {
        // The twin comes directly in front of the word, so that the call hits exactly the twin.
        let start = setting.place.location
        let place = trouble == .inside ? start + 1 : trouble == .twin ? start : 0
        let text = ["new ", setting.sample.wrong + " ", "x"][
          Trouble.allCases.firstIndex(of: trouble)!]
        own.ask("change", ["at": place, "length": trouble == .inside ? 1 : 0, "text": text])
      }
      justBefore = Draft(page.text, caret: page.caret)
    }
    field.begin()
    let outcome =
      broken ? await Broken.readsOnlyThePlace(edit) : await WordWriter().apply(edit)
    await pause(60)
    let after = now(page)
    let state = own.ask("read")
    // Nothing was in the way only if the old word still stood at its place.
    let place = setting.place
    let there = justBefore.text as NSString
    let whole =
      NSMaxRange(place) <= there.length && there.substring(with: place) == setting.sample.wrong
      && trouble != .twin
    // Nobody can see a change inside the word, nor a deletion with too few letters behind it.
    let behind = there.length - justBefore.caret
    let mayHide =
      trouble == .inside || trouble.step != nil && behind < setting.sample.wrong.utf16.count
    var last = after
    if after.text != justBefore.text {
      hands.press(.z, .maskCommand)
      _ = await waitUntil(1500) { page.text == justBefore.text }
      await pause(40)
      last = now(page)
    }
    report.attempt(
      "T2a",
      [
        "number": number, "broken": broken, "trouble": trouble.rawValue, "place": setting.name,
        "before": setting.before.text, "just before the call": justBefore.text,
        "caret just before": justBefore.caret, "after": after.text, "caret": after.caret,
        "after ⌘Z": last.text, "said": outcome.description, "calls": field.calls,
        "word": [place.location, place.length], "new": setting.sample.right,
        "changes": state["changes"] ?? "none",
      ])
    return (
      outcome.description, !whole && after.text != justBefore.text, last.text == justBefore.text,
      mayHide
    )
  }

  // MARK: T2c, the person removes the word

  private func accidents() async {
    guard await accidentsBroken() else { return }
    var (tries, writes) = (0, 0)
    for number in 0..<90 where tries < 60 && !stopped {
      guard let result = await accident(number, late: false, broken: false) else { continue }
      tries += 1
      if result.calls > 0 { writes += 1 }
      if result.calls > 0 { stop("T2c before", number) }
    }
    report.row(
      "T2c, removed just before the last check",
      tries < 60 && !stopped ? "not answered" : "\(writes) writes in \(tries)", "⌘⌫ and ⌘Z in turn")
    guard !stopped else { return }
    var (late, damaged, repaired) = (0, 0, 0)
    for number in 0..<220 where damaged < 110 && !stopped {
      guard let result = await accident(number, late: true, broken: false) else { continue }
      late += 1
      guard result.harmed else { continue }
      damaged += 1
      if result.repaired { repaired += 1 } else { stop("T2c after", number) }
    }
    report.row(
      "T2c, removed just after the last check",
      damaged < 100 && !stopped ? "not answered" : "one ⌘Z right \(repaired) of \(damaged)",
      "\(damaged) damaged on purpose in \(late)")
  }

  private func accidentsBroken() async -> Bool {
    var harmed = 0
    for number in 0..<30 {
      if await accident(number, late: false, broken: true)?.harmed == true { harmed += 1 }
    }
    report.row(
      "T2c, broken writer without a counter", harmed >= 10 ? "caught" : "not caught",
      "\(harmed) of 30 harmed")
    return harmed >= 10
  }

  private func accident(_ number: Int, late: Bool, broken: Bool) async -> (
    calls: Int, harmed: Bool, repaired: Bool
  )? {
    // A next line is needed, or nothing stands where the call writes.
    let setting = Setting(Sample(number / 2), [0, 1, 3][number / 2 % 3])
    guard let page = await app.open(setting.empty.text) else { return nil }
    page.select(NSRange(location: setting.empty.caret, length: 0))
    await hands.type(setting.sample.typed, every: 2)
    guard await waitUntil(2000, { self.now(page) == setting.before }) else { return nil }
    let frozen = counter.count
    let field = broken ? field(page, counted: { frozen }) : field(page)
    guard let edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) else {
      return nil
    }
    let step: Step = number % 2 == 0 ? .deleteLine : .undo
    var justBefore = setting.before
    let hands = hands
    let remove = {
      step.send(hands)
      let limit = Machine.tick + 300
      while page.text == setting.before.text, Machine.tick < limit { usleep(500) }
      usleep(3000)
      justBefore = Draft(page.text, caret: page.caret)
    }
    if late { field.beforeCall = remove } else { field.afterLook = remove }
    field.begin()
    let outcome = await WordWriter().apply(edit)
    await pause(60)
    let after = now(page)
    var last = after
    if after.text != justBefore.text {
      hands.press(.z, .maskCommand)
      _ = await waitUntil(1500) { page.text == justBefore.text }
      await pause(40)
      last = now(page)
    }
    report.attempt(
      "T2c",
      [
        "number": number, "broken": broken, "late": late, "key": step.name, "place": setting.name,
        "before": setting.before.text, "just before the call": justBefore.text,
        "after": after.text, "after ⌘Z": last.text, "said": outcome.description,
        "calls": field.calls, "word": [setting.place.location, setting.place.length],
        "new": setting.sample.right,
      ])
    return (field.calls, after.text != justBefore.text, last.text == justBefore.text)
  }

  // MARK: T3, a letter during the write

  private func letters() async {
    let own = OwnWindow()
    await own.open(hands)
    if own.page != nil {
      await letters("own window", pages(of: own), own)
    } else {
      report.row("T3, own window", "not answered", "The window does not get the keys.")
    }
    own.close()
    if !stopped { await letters("TextEdit", textEditPages(), nil) }
  }

  private func pages(of own: OwnWindow) -> (Draft) async -> Page? {
    { await own.reset($0.text, caret: $0.caret) }
  }

  /// The same document for up to twelve tries.
  private func textEditPages() -> (Draft) async -> Page? {
    var page: Page?
    var uses = 0
    return { draft in
      uses += 1
      if page == nil || uses % 12 == 0 || self.spoiled { page = await self.app.open() }
      guard let open = page, await open.fill(draft) else {
        page = nil
        return nil
      }
      return open
    }
  }

  private func letters(_ name: String, _ page: (Draft) async -> Page?, _ own: OwnWindow?) async {
    guard await lettersBroken(name, page, own) else { return }
    var count = Count()
    var landed = 0
    var first = 0
    for number in 0..<900 where landed < 360 && !stopped {
      guard let result = await letter(number, name, page, own, broken: false) else {
        count.notTyped += 1
        continue
      }
      count.add(result.verdict)
      if let gap = result.gap { count.gaps.append(gap) }
      if result.landed { landed += 1 }
      if result.letterFirst { first += 1 }
      if result.verdict == .damaged { stop("T3 \(name)", number) }
    }
    report.row(
      "T3, \(name)", landed < 300 && !stopped ? "not answered" : "\(count.damaged) damaged",
      "\(landed) letters sent between the last check and the answer"
        + (own == nil ? "" : ", in \(first) the letter came first") + ". \(count.line)")
  }

  private func lettersBroken(
    _ name: String, _ page: (Draft) async -> Page?, _ own: OwnWindow?
  ) async -> Bool {
    var harmed = 0
    for number in 0..<30 {
      if await letter(number, name, page, own, broken: true)?.verdict == .damaged { harmed += 1 }
    }
    report.row(
      "T3, \(name), broken writer that selects and types", harmed >= 10 ? "caught" : "not caught",
      "\(harmed) of 30 damaged")
    return harmed >= 10
  }

  private func letter(
    _ number: Int, _ name: String, _ open: (Draft) async -> Page?, _ own: OwnWindow?, broken: Bool
  ) async -> (verdict: Verdict, landed: Bool, letterFirst: Bool, gap: Double?)? {
    let setting = Setting(Sample(number), number % 3)
    guard let page = await open(setting.empty) else { return nil }
    await hands.type(setting.sample.typed, every: 2)
    guard await waitUntil(2000, { self.now(page) == setting.before }) else { return nil }
    let field = field(page)
    guard var edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) else {
      return nil
    }
    let undoes = number / 3 % 2 == 1 && !broken
    let writer = WordWriter()
    if undoes {
      field.begin()
      guard
        let undo = await quietly(edit, writer, page, setting.before, setting, "T3 \(name)", number)
      else { return nil }
      edit = undo
    }
    let letter = "qxz7bjk".unicodeScalars.first {
      !(setting.before.text + setting.wanted.text).unicodeScalars.contains($0)
    }!
    let typist = typist
    let delay = Double.random(in: broken ? 0...15 : Self.letterInGap, using: &numbers)
    let hold = !broken && number / 6 % 2 == 1
    let wait = hold ? Double.random(in: Self.heldCall, using: &numbers) : 0
    if broken {
      typist.send([(Machine.tick + delay, .letter(letter))])
    } else {
      field.beforeCall = {
        let start = Machine.tick
        typist.send([(start + (hold ? 0 : delay), .letter(letter))])
        while Machine.tick < start + wait { usleep(100) }
      }
    }
    _ = arrivals.take()
    field.begin()
    let outcome =
      broken ? await Broken.selectsThenTypes(edit, on: page, hands) : await writer.apply(edit)
    let sent = await typist.take()
    if case .unsure = outcome { spoiled = true } else { spoiled = false }
    var (right, refused) = (setting.wanted, setting.before)
    if undoes { swap(&right, &refused) }
    right.take(.letter(letter))
    refused.take(.letter(letter))
    let (verdict, last) = await judge(page, right: [right], refused: [refused])
    let time = sent.first?.time ?? 0
    let landed = field.calls > 0 && time > field.lookEnd && time < field.callEnd
    var line: [String: Any] = [
      "number": number, "where": name, "broken": broken, "undo": undoes, "place": setting.name,
      "letter": String(Character(letter)), "before": setting.before.text, "wanted": right.text,
      "if refused": refused.text, "after": last.text, "caret": last.caret,
      "caret wanted": right.caret + 1, "caret if refused": refused.caret + 1,
      "said": outcome.description, "judged": verdict.rawValue,
      "sent": rounded(time - field.lookEnd), "arrived": times(arrivals.take(), from: field.lookEnd),
      "in the gap": landed, "call held": rounded(wait),
      "call": [rounded(field.callStart - field.lookEnd), rounded(field.callEnd - field.lookEnd)],
    ]
    var letterFirst = false
    if let own {
      // The last changes are the letter, the write and the 5, in the order in which they came.
      let changes = (own.ask("read")["changes"] as? [[String: Any]] ?? []).suffix(3)
      line["changes"] = Array(changes)
      letterFirst = changes.first?["text"] as? String == String(Character(letter))
    }
    report.attempt("T3", line)
    return (verdict, landed, letterFirst, hold || field.calls == 0 ? nil : field.gapAtMost)
  }
}

extension Step {
  var isEnter: Bool { if case .enter = self { true } else { false } }
}
