import AppKit
import WordWriter

/// Who writes in a try. Run 3 is about `real` alone.
enum Who: String {
  /// The control: the same keys and clicks without any write.
  case nobody
  /// Has the fault that the test has to notice.
  case broken
  /// The right call at once, without a look, a count or a question. It also stands in for the real
  /// writer when a path is rehearsed.
  case blind
  case real
}

/// Run 3. Every try is right, refused or damaged, judged from the whole text, the caret and one more
/// typed letter. The first damage that was not made on purpose ends the program.
/// This file: what all tests share, and T2b. The others are in `Accidents.swift` and `Letters.swift`.
@MainActor final class Trials {
  let report: Report
  let hands = Hands()
  let app = TextEditApp()
  let counter = InputCounter()
  let arrivals = Arrivals()
  let typist: Typist
  var numbers: SystemRandomNumberGenerator = .init()
  private(set) var stopped = false
  /// T3 needs a new document.
  var spoiled = false
  /// Writes before an Undo that said "unsure" over a right text.
  private var quietAlarms = 0

  /// Milliseconds after the start of a command in which a person's first key comes.
  static let firstKey = -1.0...60.0
  /// Milliseconds after the last check in which the letter of T3 is sent. The call starts at once.
  static let letterInGap = 0.0...1.5
  /// In two of three groups the letter goes first and the call waits this long. Otherwise the letter
  /// always comes second.
  static let heldCall = 0.0...30.0

  enum Verdict: String { case right, refused, damaged }

  init(_ report: Report) {
    self.report = report
    typist = Typist(hands)
  }

  func run(_ part: String, share: Int) async {
    guard AXIsProcessTrusted(), counter.start(), arrivals.start() else {
      return report.row("Setup", "not answered", "no permission", good: false)
    }
    report.row("Layout", InputSource.plain(), ProcessInfo.processInfo.operatingSystemVersionString)
    // TextEdit has to have run once before its settings hold.
    _ = await app.open()
    await app.quit()
    Preferences.setHelpers(.none)
    switch part {
    case "opening": await Opening(report, hands, app).run()
    case "rehearsal": await rehearsal()
    case "control": await control()
    case "ordinary": await ordinary(share: share)
    case "others":
      for test in [panel, alarm, accidents] where !stopped { await test() }
    case "letters": await letters()
    default: report.row("Part", "not answered", "There is no \(part).", good: false)
    }
    await app.quit()
  }

  // MARK: Shared

  func field(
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

  func now(_ page: Page) -> Draft { Draft(page.text, caret: page.caret) }

  /// The document as the person left it: the rest is filled in, the sentence comes from keys.
  func type(_ setting: Setting, into page: Page) async -> Bool {
    guard await page.fill(setting.empty) else { return false }
    await hands.type(setting.sample.typed, every: 2)
    return await waitUntil(2000) { self.now(page) == setting.before }
  }

  /// Waits for an allowed text, types one more letter and looks where it went.
  func judge(_ page: Page, right: [Draft], refused: [Draft]) async -> (Verdict, Draft) {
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

  func times(_ log: [(name: String, time: Double)], from start: Double) -> [[Any]] {
    log.map { [$0.name, rounded($0.time - start)] }
  }

  /// Every number has a line in the log, also when its try did not begin.
  func missing(_ test: String, _ number: Int, _ who: Who, _ why: String, _ page: Page?) {
    var line: [String: Any] = [
      "number": number, "writer": who.rawValue, "why": why, "text": page?.text ?? app.trouble,
    ]
    if why == "offer" { line["offer"] = "none" }
    report.attempt("\(test) not started", line)
  }

  /// Fixed before the first number: a wrong text after a call is always the writer's. Without a call,
  /// or when nobody can read the text, it is the setup's, and then this part says nothing.
  func damage(_ test: String, _ number: Int, called: Bool, _ last: Draft) {
    stopped = true
    if called, last != Draft("", caret: -1) {
      report.row(
        "STOP", "\(test), try \(number)", "Damage that was not made on purpose", good: false)
    } else {
      report.row(
        "VOID", "\(test), try \(number)",
        "Nobody wrote, or the text cannot be read. A fault of the setup. Counts anew from zero",
        good: false)
    }
  }

  func write(
    _ edit: WordEdit, by who: Who, _ writer: WordWriter,
    broken: (WordEdit) async -> WordOutcome
  ) async -> WordOutcome {
    switch who {
    case .nobody: .unchanged(.stopped)
    case .broken: await broken(edit)
    case .blind: await Broken.writesAtOnce(edit)
    case .real: await writer.apply(edit)
    }
  }

  /// The write before an Undo, while nobody types. It counts as damage like every other one.
  func quietly(
    _ edit: WordEdit, _ page: Page, _ before: Draft, _ writer: WordWriter, by who: Who,
    _ test: String, _ number: Int
  ) async -> (undo: WordEdit, before: Draft)? {
    let outcome = await write(
      edit, by: who == .real ? .real : .blind, writer, broken: Broken.writesAtOnce)
    let after = now(page)
    let wanted = before.with(edit.new, at: edit.word)
    if case .done(let undo?) = outcome, after == wanted { return (undo, wanted) }
    report.attempt(
      "\(test) quiet write",
      [
        "number": number, "writer": who.rawValue, "before": before.text, "wanted": wanted.text,
        "after": after.text, "caret": after.caret, "caret wanted": wanted.caret,
        "said": outcome.description,
      ])
    if case .unsure = outcome, after == wanted { quietAlarms += 1 }
    if who == .real, after != before, after != wanted {
      damage("\(test), quiet write", number, called: true, after)
    }
    return nil
  }

  struct Count {
    var tries = 0
    var right = 0
    var refused = 0
    var damaged = 0
    /// "Unsure" over a right text.
    var alarms = 0
    /// "Done" over a text without the word, or "unchanged" over a text with it.
    var wrongWords = 0
    var corrected = 0
    var notStarted = 0
    /// Tries with more than one call.
    var twice = 0
    /// Tries with a key that arrived between the answer of the last look and the end of the call.
    var inGap = 0
    var gaps: [Double] = []
    /// How much later than planned each key was sent.
    var late: [Double] = []

    @MainActor mutating func add(_ verdict: Verdict, _ outcome: WordOutcome, _ field: TimedField) {
      tries += 1
      switch verdict {
      case .right: right += 1
      case .refused: refused += 1
      case .damaged: damaged += 1
      }
      if field.calls > 1 { twice += 1 }
      guard verdict != .damaged else { return }
      switch outcome {
      case .done: if verdict != .right { wrongWords += 1 }
      case .unchanged: if verdict != .refused { wrongWords += 1 }
      case .unsure: alarms += 1
      }
    }

    var line: String {
      "\(right) right, \(refused) refused, \(damaged) damaged of \(tries); \(alarms) false alarms, "
        + "\(wrongWords) wrong words of the writer, \(twice) with more than one call, "
        + "\(corrected) with autocorrect at work, \(notStarted) not started. "
        + "\(inGap) with a key in the gap. Gap at most: \(spread(gaps)), "
        + "\(gaps.filter { $0 > 10 }.count) over 10 ms"
        + (late.isEmpty ? "" : ". Keys later than planned: \(spread(late))")
    }
  }

  func takeQuietAlarms() -> Int {
    defer { quietAlarms = 0 }
    return quietAlarms
  }

  // MARK: T2b, ordinary use

  private func ordinary(share: Int) async {
    let broken = await ordinary(100, from: share * 10_000, by: .broken)
    let fails = broken.damaged > 0
    report.row(
      "T2b, broken writer that selects and types", fails ? "caught" : "not caught", broken.line,
      good: fails)
    guard fails else { return }
    await counted("T2b, ordinary use, share \(share)", 1300, from: share * 10_000)
    guard !stopped else { return }
    await app.quit()
    Preferences.setHelpers(.spelling)
    await counted(
      "T2b, autocorrect on, share \(share)", 200, from: share * 10_000 + 5000, helped: true)
  }

  private func counted(
    _ name: String, _ tries: Int, from first: Int, helped: Bool = false
  ) async {
    let real = await ordinary(tries, from: first, by: .real, helped: helped)
    let isFull = real.tries == tries
    report.row(
      name, real.damaged > 0 ? "damaged" : isFull ? "counted" : "not answered", real.line,
      good: isFull && real.damaged == 0)
  }

  /// With `helped`, each sentence ends with a mistake that macOS corrects at the next space.
  private func ordinary(
    _ tries: Int, from first: Int, by who: Who, helped: Bool = false
  ) async -> Count {
    var count = Count()
    var page: Page?
    var number = first
    func skip(_ why: String) async {
      missing("T2b", number, who, why, page)
      count.notStarted += 1
      page = nil
      // A document with a word that macOS still thinks about can keep TextEdit from opening others.
      if helped { await app.quit() }
    }
    while count.tries < tries, number < first + tries * 3, !stopped {
      defer { number += 1 }
      if number % 12 == 0 { page = nil }
      if page == nil { page = await app.open() }
      // An Undo is every fourth number, and it needs all four places too.
      let setting = Setting(helped ? Sample(helped: number) : Sample(number), number / 4)
      guard let open = page else {
        await skip("no document")
        continue
      }
      guard await type(setting, into: open) else {
        await skip("sentence")
        continue
      }
      var before = setting.before
      if helped {
        for letter in " teh".unicodeScalars { before.take(.letter(letter)) }
        await hands.type(" teh", every: 2)
        // An offer belongs into a pause, and what macOS changes before it is not about the writer.
        guard await waitUntil(1000, { self.now(open) == before }),
          await !waitUntil(1000, { self.now(open) != before })
        else {
          await skip("changed by macOS before the offer")
          continue
        }
      }
      await pause(.random(in: 20...150, using: &numbers))
      let (steps, points) = self.steps(open, before, helped: helped)
      let field = field(open)
      let writer = WordWriter()
      let undoes = number % 4 == 3 && (who == .real || who == .blind)
      guard var edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) else {
        await skip("offer")
        continue
      }
      if undoes {
        field.begin()
        let quiet = await quietly(edit, open, before, writer, by: who, "T2b", number)
        count.alarms += takeQuietAlarms()
        guard let quiet else {
          await skip("quiet write")
          continue
        }
        (edit, before) = quiet
      }
      _ = arrivals.take()
      field.begin()
      let start = Machine.tick
      typist.send(zip(points, steps).map { (start + $0, $1) })
      let outcome = await write(edit, by: who, writer) {
        await Broken.selectsThenTypes($0, on: open, hands)
      }
      let answered = Machine.tick
      let sent = await typist.take()
      count.late += sent.map(\.late)
      if helped { _ = await waitUntil(700) { open.text.contains(" the ") } }
      let right = after(steps, before.with(edit.new, at: edit.word))
      let refused = after(steps, before)
      let (verdict, last) = await judge(open, right: right, refused: refused)
      let keys = arrivals.take()
      count.add(verdict, outcome, field)
      if helped && last.text.contains(" the ") { count.corrected += 1 }
      if field.calls > 0, field.hasLooked {
        count.gaps.append(field.gapAtMost)
        if keys.contains(where: { field.lookEnd <= $0.time && $0.time <= field.callEnd }) {
          count.inGap += 1
        }
      }
      var line: [String: Any] = [
        "number": number, "writer": who.rawValue, "undo": undoes, "autocorrect": helped,
        "place": setting.name,
        "before": before.text, "caret before": before.caret, "wanted": right.map(\.text),
        "if refused": refused.map(\.text), "after": last.text, "caret": last.caret,
        "caret wanted": right[0].caret + 1, "caret if refused": refused[0].caret + 1,
        "said": outcome.description, "judged": verdict.rawValue, "calls": field.calls,
        "sent": times(sent.map { ($0.name, $0.time) }, from: start),
        "sent too late": sent.map { rounded($0.late) }, "arrived": times(keys, from: start),
        "command ends": rounded(answered - start),
      ]
      if field.calls > 0 {
        if field.hasLooked {
          line["look"] = [rounded(field.lookStart - start), rounded(field.lookEnd - start)]
        }
        line["call"] = [rounded(field.callStart - start), rounded(field.callEnd - start)]
      }
      report.attempt("T2b", line)
      // The writer never writes again in a document after a doubt.
      if case .unsure = outcome { page = nil }
      if verdict == .damaged {
        page = nil
        if who == .real { damage("T2b", number, called: field.calls > 0, last) }
      }
    }
    return count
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

  // MARK: Before the first number

  /// Everything but the real writer. It shows whether the setup works, catches the broken writers, and
  /// goes every way that the count will go.
  private func rehearsal() async {
    let control = await ordinary(100, from: 0, by: .nobody)
    row("Control: keys and clicks, nobody writes", control, 100)
    let broken = await ordinary(100, from: 0, by: .broken)
    report.row(
      "T2b, broken writer that selects and types", broken.damaged > 0 ? "caught" : "not caught",
      broken.line, good: broken.damaged > 0)
    let blind = await ordinary(100, from: 0, by: .blind)
    report.row(
      "T2b, writer that checks nothing", "\(blind.damaged) damaged", "Only told. \(blind.line)")
    await rehearseAccidents()
    await rehearseLetters()
    await app.quit()
    Preferences.setHelpers(.spelling)
    let helped = await ordinary(60, from: 5000, by: .nobody, helped: true)
    row("Control: autocorrect on, nobody writes", helped, 60, corrected: 25)
  }

  /// As many tries as the count has, to see how often the setup itself changes a text.
  private func control() async {
    row("Long control: nobody writes", await ordinary(1300, from: 20_000, by: .nobody), 1300)
    await app.quit()
    Preferences.setHelpers(.spelling)
    row(
      "Long control: autocorrect on, nobody writes",
      await ordinary(200, from: 25_000, by: .nobody, helped: true), 200, corrected: 80)
  }

  private func row(_ name: String, _ count: Count, _ tries: Int, corrected: Int = 0) {
    let isGood = count.damaged == 0 && count.tries == tries && count.corrected >= corrected
    report.row(name, isGood ? "as expected" : "FAILED", count.line, good: isGood)
  }
}

extension Step {
  var isEnter: Bool { if case .enter = self { true } else { false } }
}
