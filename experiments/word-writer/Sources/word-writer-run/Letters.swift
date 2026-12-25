import AppKit
import WordWriter

/// T3: a letter comes during the write, in the own window, which knows the order, and in TextEdit.
extension Trials {
  func letters() async {
    await inBothWindows { name, page, own in
      guard await self.lettersBroken(name, page, own) else { return }
      await self.letters(name, page, own)
    }
  }

  func rehearseLetters() async {
    await inBothWindows { _ = await self.lettersBroken($0, $1, $2) }
  }

  private typealias Open = @MainActor (Draft) async -> Page?

  private func inBothWindows(_ run: @MainActor (String, @escaping Open, OwnWindow?) async -> Void)
    async
  {
    let own = OwnWindow()
    await own.open(hands)
    if own.page != nil {
      await run("own window", { await own.reset($0.text, caret: $0.caret) }, own)
    } else {
      report.row(
        "T3, own window", "not answered", "The window does not get the keys.", good: false)
    }
    own.close()
    if !stopped { await run("TextEdit", textEditPages(), nil) }
  }

  /// The same document for up to twelve tries. The writer never writes again in one that it doubts.
  private func textEditPages() -> Open {
    var page: Page?
    var uses = 0
    return { draft in
      uses += 1
      if page == nil || uses % 12 == 0 || self.spoiled { page = await self.app.open() }
      self.spoiled = false
      guard let open = page, await open.fill(draft) else {
        page = nil
        return nil
      }
      return open
    }
  }

  private func letters(_ name: String, _ page: Open, _ own: OwnWindow?) async {
    var count = Count()
    var (landed, first) = (0, 0)
    // Both orders have to be there. Only the own window can tell them apart.
    func isEnough() -> Bool {
      landed >= 360 && (own == nil || first >= 110 && landed - first >= 110)
    }
    for number in 0..<900 where !isEnough() && !stopped {
      let result = await letter(number, name, page, own, by: .real)
      count.alarms += takeQuietAlarms()
      guard let result else {
        count.notStarted += 1
        continue
      }
      count.add(result.verdict, result.outcome, result.field)
      if let gap = result.gap { count.gaps.append(gap) }
      if result.landed {
        landed += 1
        if result.letterFirst { first += 1 }
      }
    }
    let isFull = landed >= 300 && (own == nil || first >= 100 && landed - first >= 100)
    report.row(
      "T3, \(name)", !isFull && !stopped ? "not answered" : "\(count.damaged) damaged",
      "\(landed) letters sent between the last check and the answer"
        + (own == nil ? "" : ", in \(first) the letter came first") + ". \(count.line)",
      good: isFull && !stopped)
  }

  /// The broken writer goes through everything that the real one does. Without a letter it has to be
  /// right, so that its damage shows the letter and not the writer.
  private func lettersBroken(_ name: String, _ page: Open, _ own: OwnWindow?) async -> Bool {
    var (harmed, landed, first, wrong) = (0, 0, 0, 0)
    for number in 0..<30 {
      guard let result = await letter(number, name, page, own, by: .broken) else { continue }
      if result.verdict == .damaged { harmed += 1 }
      if result.landed { landed += 1 }
      if result.letterFirst { first += 1 }
    }
    for number in 0..<10 {
      let result = await letter(number, name, page, own, by: .broken, silent: true)
      if result?.verdict != .right { wrong += 1 }
    }
    let isCaught = harmed >= 10 && wrong <= 1
    report.row(
      "T3, \(name), broken writer that writes the whole text back",
      isCaught ? "caught" : "not caught",
      "\(harmed) of 30 damaged, \(wrong) of 10 without a letter. \(landed) letters between the last "
        + "check and the answer" + (own == nil ? "" : ", in \(first) the letter came first"),
      good: isCaught)
    return isCaught
  }

  private struct Letter {
    let verdict: Verdict
    let outcome: WordOutcome
    let field: TimedField
    /// Sent between the last check and the answer, by the clock.
    let landed: Bool
    let letterFirst: Bool
    let gap: Double?
  }

  private func letter(
    _ number: Int, _ name: String, _ open: Open, _ own: OwnWindow?, by who: Who,
    silent: Bool = false
  ) async -> Letter? {
    let setting = Setting(Sample(number), number % 3)
    let test = "T3 \(name)"
    let page = await open(setting.empty)
    if page != nil { await hands.type(setting.sample.typed, every: 2) }
    guard let page, await waitUntil(2000, { self.now(page) == setting.before }) else {
      missing(test, number, who, "sentence", page)
      return nil
    }
    let field = field(page)
    guard var edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) else {
      missing(test, number, who, "offer", page)
      return nil
    }
    let undoes = number / 3 % 2 == 1
    let writer = WordWriter()
    var before = setting.before
    if undoes {
      field.begin()
      guard let quiet = await quietly(edit, page, before, writer, by: who, test, number) else {
        missing(test, number, who, "quiet write", page)
        spoiled = true
        return nil
      }
      (edit, before) = quiet
    }
    var (right, refused) = (before.with(edit.new, at: edit.word), before)
    // It stands nowhere else.
    let letter = "qxz7bjk".unicodeScalars.first {
      !(right.text + refused.text).unicodeScalars.contains($0)
    }!
    let typist = typist
    let delay = Double.random(in: Self.letterInGap, using: &numbers)
    let hold = number / 6 % 2 == 1
    let wait = hold ? Double.random(in: Self.heldCall, using: &numbers) : 0
    field.beforeCall = {
      let start = Machine.tick
      if !silent { typist.send([(start + (hold ? 0 : delay), .letter(letter))]) }
      while Machine.tick < start + wait { usleep(100) }
    }
    _ = arrivals.take()
    field.begin()
    let outcome = await write(edit, by: who, writer) { await Broken.writesAllBack($0, on: page) }
    let sent = await typist.take()
    if case .unsure = outcome { spoiled = true }
    if !silent, field.calls > 0 {
      right.take(.letter(letter))
      refused.take(.letter(letter))
    }
    let (verdict, last) = await judge(page, right: [right], refused: [refused])
    if verdict == .damaged { spoiled = true }
    let time = sent.first?.time ?? 0
    let landed = field.calls > 0 && time > field.lookEnd && time < field.callEnd
    var line: [String: Any] = [
      "number": number, "where": name, "broken": who == .broken, "without a letter": silent,
      "undo": undoes, "place": setting.name, "letter": String(Character(letter)),
      "before": before.text, "wanted": right.text, "if refused": refused.text, "after": last.text,
      "caret": last.caret, "caret wanted": right.caret + 1, "caret if refused": refused.caret + 1,
      "said": outcome.description, "judged": verdict.rawValue, "calls": field.calls,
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
    if verdict == .damaged, who == .real {
      damage(test, number, called: field.calls > 0, last)
    }
    return Letter(
      verdict: verdict, outcome: outcome, field: field, landed: landed, letterFirst: letterFirst,
      gap: hold || field.calls == 0 ? nil : field.gapAtMost)
  }
}
