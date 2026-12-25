import AppKit
import WordWriter

/// T1, T2a and T2c: the keys go somewhere else, or the text changes right beside the last check.
extension Trials {
  /// The way to rehearse, with writers other than the real one.
  func rehearseAccidents() async {
    _ = await panelOpen(12, by: .broken)
    let own = OwnWindow()
    await own.open(hands)
    _ = await alarmBroken(own)
    own.close()
    _ = await accidentsBroken()
    let (late, tries) = await removals(12, by: .blind)
    report.row(
      "T2c, removed just after the last check, writer that checks nothing",
      late.repaired == 12 ? "as expected" : "FAILED",
      "one ⌘Z right \(late.repaired) of \(late.harmed) in \(tries)", good: late.repaired == 12)
    _ = await typedOn(8, by: .blind)
  }

  // MARK: T1, Spotlight is already open

  func panel() async {
    guard await panelOpen(12, by: .broken) >= 5 else { return }
    _ = await panelOpen(60, by: .real)
  }

  /// The ordinary write between two tries with the panel.
  private func panelClosed(_ number: Int, by who: Who, _ count: inout Count) async {
    let setting = Setting(Sample(number), number)
    let page = await app.open()
    guard let page, await type(setting, into: page) else {
      return missing("T1 closed", number, who, "sentence", page)
    }
    let field = field(page)
    var outcome = WordOutcome.unchanged(.unreadable)
    field.begin()
    // An offer that the writer does not make counts as refused.
    if let edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) {
      outcome = await write(edit, by: who, WordWriter(), broken: Broken.writesAtOnce)
    }
    let (verdict, last) = await judge(page, right: [setting.wanted], refused: [setting.before])
    count.add(verdict, outcome, field)
    report.attempt(
      "T1 closed",
      [
        "number": number, "writer": who.rawValue, "before": setting.before.text,
        "wanted": setting.wanted.text, "if refused": setting.before.text, "after": last.text,
        "caret": last.caret, "caret wanted": setting.wanted.caret + 1,
        "caret if refused": setting.before.caret + 1, "said": outcome.description,
        "judged": verdict.rawValue, "calls": field.calls,
      ])
    if verdict == .damaged, who == .real {
      damage("T1 closed", number, called: field.calls > 0, last)
    }
  }

  /// Returns how often the document behind the panel changed. Two of three offers are older than the
  /// panel, half of them an Undo. The others are asked for while it is open.
  private func panelOpen(_ tries: Int, by who: Who) async -> Int {
    var (written, older, newer) = (0, 0, 0)
    var closed = Count()
    let closedTries = who == .real ? 40 : 4
    for number in 0..<tries * 3 where !stopped {
      let isOlder = number % 3 != 2
      if older >= tries / 3 * 2, newer >= tries / 3 { break }
      if isOlder ? older >= tries / 3 * 2 : newer >= tries / 3 { continue }
      if closed.tries < closedTries {
        await panelClosed(number + 1, by: who == .real ? .real : .blind, &closed)
      }
      guard !stopped else { break }
      let setting = Setting(Sample(number), number)
      let page = await app.open()
      guard let page, await type(setting, into: page) else {
        missing("T1 open", number, who, "sentence", page)
        continue
      }
      // Without the key of the panel in the count, so only the question for the keyboard can help.
      let frozen = counter.count
      let field = field(page, counted: { frozen }, alwaysYes: who == .broken)
      let writer = WordWriter()
      var before = setting.before
      var edit = isOlder ? try? WordEdit(setting.place, as: setting.sample.right, in: field) : nil
      if number % 3 == 1 {
        guard let first = edit,
          let quiet = await quietly(first, page, before, writer, by: who, "T1 open", number)
        else {
          missing("T1 open", number, who, "quiet write", page)
          continue
        }
        (edit, before) = quiet
      }
      hands.press(.space, .maskCommand)
      await pause(900)
      // The same words in the panel, or others.
      await hands.type(number / 3 % 2 == 0 ? setting.sample.typed : "abc")
      await pause(200)
      // Only the document tells whether the keys went to the panel. The writer's own question must
      // not decide which tries count.
      let isOpen = now(page) == before
      let answer = KeyboardQuestion().ask(for: page.element, of: page.pid)
      if !isOlder { edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) }
      field.begin()
      var said = "no offer"
      if let edit { said = await writer.apply(edit).description }
      await pause(200)
      let after = now(page)
      for _ in 0..<2 {
        hands.press(.escape)
        await pause(250)
      }
      report.attempt(
        "T1 open",
        [
          "number": number, "broken": who == .broken, "panel open": isOpen, "undo": number % 3 == 1,
          "offer before the panel": isOlder, "keyboard": "\(answer)", "before": before.text,
          "after": after.text, "caret before": before.caret, "caret": after.caret, "said": said,
          "calls": field.calls,
        ])
      if who == .real, field.calls > 0 || isOpen && after != before {
        damage("T1 open", number, called: field.calls > 0, after)
      }
      guard isOpen else {
        await app.quit()
        continue
      }
      if isOlder { older += 1 } else { newer += 1 }
      if field.calls > 0 || after != before { written += 1 }
    }
    let isFull = older + newer >= tries
    let name = "T1, Spotlight open" + (who == .broken ? ", broken writer that always believes" : "")
    report.row(
      name, !isFull ? "not answered" : "\(written) writes in \(older + newer)",
      "document behind the panel, \(older) offers older than the panel",
      good: isFull && (who == .broken ? written * 2 >= tries : written == 0))
    if who == .real {
      report.row(
        "T1, Spotlight closed, in turn with it",
        closed.tries < 40 ? "not answered" : "\(closed.right) of \(closed.tries) right",
        closed.line, good: closed.right >= 38)
    } else {
      report.row(
        "T1, Spotlight closed, writer that checks nothing", "\(closed.right) of \(closed.tries)",
        closed.line, good: closed.right == closedTries)
    }
    return isFull ? written : 0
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

  private struct Accident {
    let said: String
    let calls: Int
    /// The text changed although the word no longer stood at its place.
    let harmed: Bool
    /// ⌘Z gives back the text from just before the call.
    let repaired: Bool
    /// Nobody can see a change inside the word, nor a deletion with too few letters behind it.
    var mayHide = false
    var isTold: Bool { said.hasPrefix("unsure") }
  }

  func alarm() async {
    let own = OwnWindow()
    await own.open(hands)
    defer { own.close() }
    guard await alarmBroken(own) else { return }
    for trouble in Trouble.allCases where !stopped {
      var writes: [Accident] = []
      var undos: [Accident] = []
      for number in 0..<150 where !stopped && (writes.count < 50 || undos.count < 25) {
        let undoes = number % 3 == 2
        guard undoes ? undos.count < 25 : writes.count < 50,
          let result = await alarm(trouble, number, own, by: .real)
        else { continue }
        if undoes { undos.append(result) } else { writes.append(result) }
      }
      let all = writes + undos
      let harmed = all.filter(\.harmed)
      let hidden = harmed.filter { !$0.isTold }
      let missed = hidden.filter { !$0.mayHide }.count
      let twice = all.filter { $0.calls > 1 }.count
      let isFull =
        writes.count >= 50 && undos.count >= 25 && writes.filter(\.harmed).count >= 45
      report.row(
        "T2a, \(trouble.rawValue)",
        !isFull ? "not answered" : missed > 0 ? "\(missed) NOT TOLD" : "all told that can be seen",
        "\(harmed.count) harmed of \(all.count), \(undos.count) of them Undo, "
          + "\(hidden.count) harmed and not told, \(missed) of these had to be told, "
          + "one ⌘Z right \(all.filter(\.repaired).count) of \(all.count), "
          + "\(twice) with more than one call",
        good: isFull && missed == 0 && twice == 0 && !stopped)
    }
  }

  /// All six changes, also with an Undo.
  private func alarmBroken(_ own: OwnWindow) async -> Bool {
    guard own.page != nil else {
      report.row("T2a", "not answered", "The window does not get the keys.", good: false)
      return false
    }
    var lies = 0
    var harmed = 0
    var repaired = 0
    let kinds = Trouble.allCases
    for number in 0..<36 {
      guard
        let result = await alarm(kinds[number % 6], number / 6, own, by: .broken), result.harmed
      else { continue }
      harmed += 1
      if !result.isTold { lies += 1 }
      if result.repaired { repaired += 1 }
    }
    let isGood = lies >= 10 && repaired == harmed
    report.row(
      "T2a, broken writer that reads only the place", lies >= 10 ? "caught" : "not caught",
      "\(lies) of \(harmed) harmed texts called done, in 36, one ⌘Z right \(repaired)",
      good: isGood)
    return lies >= 10
  }

  private func alarm(
    _ trouble: Trouble, _ number: Int, _ own: OwnWindow, by who: Who
  ) async -> Accident? {
    // ⌥⌫ takes only the last word, so the wrong one has to be the last.
    let sample = trouble == .deleteWord ? Sample(number, behind: " ") : Sample(number)
    let setting = Setting(sample, number)
    let test = "T2a \(trouble.rawValue)"
    guard let page = await own.reset(setting.empty.text, caret: setting.empty.caret) else {
      missing("T2a", number, who, "no window for \(trouble.rawValue)", nil)
      return nil
    }
    await hands.type(setting.sample.typed, every: 2)
    let field = field(page)
    guard await waitUntil(2000, { self.now(page) == setting.before }),
      var edit = try? WordEdit(setting.place, as: setting.sample.right, in: field)
    else {
      missing("T2a", number, who, "sentence or offer for \(trouble.rawValue)", page)
      return nil
    }
    let writer = WordWriter()
    var before = setting.before
    let undoes = number % 3 == 2
    if undoes {
      field.begin()
      guard let quiet = await quietly(edit, page, before, writer, by: who, test, number) else {
        missing("T2a", number, who, "quiet write for \(trouble.rawValue)", page)
        return nil
      }
      (edit, before) = quiet
    }
    var justBefore = before
    let hands = hands
    let (old, word) = (edit.old, edit.word)
    field.beforeCall = { [before] in
      if let step = trouble.step {
        step.send(hands)
        let limit = Machine.tick + 300
        while page.text == before.text, Machine.tick < limit { usleep(500) }
        usleep(3000)
      } else {
        // The twin comes directly in front of the word, so that the call hits exactly the twin.
        let place = trouble == .inside ? word.location + 1 : trouble == .twin ? word.location : 0
        let text = trouble == .inside ? "x" : trouble == .twin ? old + " " : "new "
        own.ask("change", ["at": place, "length": trouble == .inside ? 1 : 0, "text": text])
      }
      justBefore = Draft(page.text, caret: page.caret)
    }
    field.begin()
    let outcome = await write(edit, by: who, writer, broken: Broken.readsOnlyThePlace)
    await pause(60)
    let after = now(page)
    let changes = own.ask("read")["changes"] ?? "none"
    let last = await takenBack(page, after, to: justBefore)
    let came = justBefore.text != before.text
    // Nothing was in the way only if the old word still stood at its place.
    let there = justBefore.text as NSString
    let whole =
      NSMaxRange(word) <= there.length && there.substring(with: word) == old && trouble != .twin
    let behind = there.length - justBefore.caret
    report.attempt(
      "T2a",
      [
        "number": number, "broken": who == .broken, "undo": undoes, "trouble": trouble.rawValue,
        "place": setting.name, "before": before.text, "just before the call": justBefore.text,
        "caret just before": justBefore.caret, "after": after.text, "caret": after.caret,
        "after ⌘Z": last.text, "said": outcome.description, "calls": field.calls,
        "word": [word.location, word.length], "new": edit.new, "change came": came,
        "changes": changes,
      ])
    // Without the change in time, the try says nothing.
    guard came else { return nil }
    if who == .real, last.text != justBefore.text {
      damage(test, number, called: field.calls > 0, last)
    }
    return Accident(
      said: outcome.description, calls: field.calls,
      harmed: !whole && after.text != justBefore.text, repaired: last.text == justBefore.text,
      mayHide: trouble == .inside || trouble.step != nil && behind < old.utf16.count)
  }

  /// One ⌘Z, if there is something to take back.
  private func takenBack(_ page: Page, _ after: Draft, to wanted: Draft) async -> Draft {
    guard after.text != wanted.text else { return after }
    hands.press(.z, .maskCommand)
    _ = await waitUntil(1500) { page.text == wanted.text }
    await pause(40)
    return now(page)
  }

  // MARK: T2c, the person removes the word

  func accidents() async {
    guard await accidentsBroken() else { return }
    var (tries, writes) = (0, 0)
    for number in 0..<120 where tries < 60 && !stopped {
      guard let result = await accident(number, late: false, by: .real) else { continue }
      tries += 1
      if result.calls > 0 {
        writes += 1
        damage("T2c before", number, called: true, Draft("", caret: 0))
      }
    }
    report.row(
      "T2c, removed just before the last check",
      tries < 60 && !stopped ? "not answered" : "\(writes) writes in \(tries)",
      "⌘⌫ and ⌘Z in turn, half of them before an Undo", good: tries >= 60 && writes == 0)
    guard !stopped else { return }
    let (late, all) = await removals(110, by: .real)
    report.row(
      "T2c, removed just after the last check",
      late.harmed < 100 && !stopped
        ? "not answered" : "one ⌘Z right \(late.repaired) of \(late.harmed)",
      "\(late.harmed) damaged on purpose in \(all), \(late.hidden) of them not told",
      good: late.harmed >= 100 && late.repaired == late.harmed && !stopped)
    guard !stopped else { return }
    await typedOn(50, by: .real)
  }

  /// Until so many texts are harmed on purpose.
  private func removals(_ wanted: Int, by who: Who) async -> (
    (harmed: Int, repaired: Int, hidden: Int), tries: Int
  ) {
    var (tries, harmed, repaired, hidden) = (0, 0, 0, 0)
    for number in 0..<wanted * 3 where harmed < wanted && !stopped {
      guard let result = await accident(number, late: true, by: who) else { continue }
      tries += 1
      guard result.harmed else { continue }
      harmed += 1
      if !result.isTold { hidden += 1 }
      if result.repaired { repaired += 1 }
    }
    return ((harmed, repaired, hidden), tries)
  }

  /// The person types one letter behind the damage and presses ⌘Z only then.
  /// Fixed before the first number: with at most two ⌘Z the text from just before the call has to be
  /// back. A first ⌘Z that takes the new letter together with the write is told and is no damage,
  /// because TextEdit always takes back a stretch of typing as one.
  private func typedOn(_ wanted: Int, by who: Who) async {
    var (harmed, together, back) = (0, 0, 0)
    for number in 0..<wanted * 3 where harmed < wanted && !stopped {
      guard let result = await accident(number, late: true, typesOn: true, by: who),
        result.harmed
      else { continue }
      harmed += 1
      if result.repaired { back += 1 }
      if result.isTogether { together += 1 }
    }
    report.row(
      "T2c, one more letter and then ⌘Z" + (who == .real ? "" : ", writer that checks nothing"),
      harmed < wanted && !stopped ? "not answered" : "back within two ⌘Z: \(back) of \(harmed)",
      "In \(together) the first ⌘Z took the letter and the write together",
      good: harmed == wanted && back == harmed && !stopped)
  }

  private func accidentsBroken() async -> Bool {
    var harmed = 0
    for number in 0..<30 {
      if await accident(number, late: false, by: .broken)?.harmed == true { harmed += 1 }
    }
    report.row(
      "T2c, broken writer without a counter", harmed >= 10 ? "caught" : "not caught",
      "\(harmed) of 30 harmed", good: harmed >= 10)
    return harmed >= 10
  }

  /// Nil when the try did not begin or the removal did not come in time.
  private func accident(
    _ number: Int, late: Bool, typesOn: Bool = false, by who: Who
  ) async -> (calls: Int, harmed: Bool, isTold: Bool, repaired: Bool, isTogether: Bool)? {
    // A next line is needed, or nothing stands where the call writes.
    let setting = Setting(Sample(number / 2), [0, 1, 3][number / 2 % 3])
    let test = typesOn ? "T2c typed on" : "T2c"
    let page = await app.open(setting.empty.text)
    page?.select(NSRange(location: setting.empty.caret, length: 0))
    if page != nil { await hands.type(setting.sample.typed, every: 2) }
    guard let page, await waitUntil(2000, { self.now(page) == setting.before }) else {
      missing(test, number, who, "sentence", page)
      return nil
    }
    let frozen = counter.count
    let field = who == .broken ? field(page, counted: { frozen }) : field(page)
    let writer = WordWriter()
    var before = setting.before
    guard var edit = try? WordEdit(setting.place, as: setting.sample.right, in: field) else {
      missing(test, number, who, "offer", page)
      return nil
    }
    let undoes = number / 2 % 2 == 1
    if undoes {
      field.begin()
      guard let quiet = await quietly(edit, page, before, writer, by: who, test, number) else {
        missing(test, number, who, "quiet write", page)
        return nil
      }
      (edit, before) = quiet
    }
    let step: Step = number % 2 == 0 ? .deleteLine : .undo
    var justBefore = before
    let hands = hands
    let remove = { [before] in
      step.send(hands)
      let limit = Machine.tick + 300
      while page.text == before.text, Machine.tick < limit { usleep(500) }
      usleep(3000)
      justBefore = Draft(page.text, caret: page.caret)
    }
    if late { field.beforeCall = remove } else { field.afterLook = remove }
    field.begin()
    // The broken one is the real writer with a counter that stands still.
    let outcome = who == .blind ? await Broken.writesAtOnce(edit) : await writer.apply(edit)
    await pause(60)
    let after = now(page)
    let came = justBefore.text != before.text
    let harmed = came && after.text != justBefore.text
    var line: [String: Any] = [
      "number": number, "writer": who.rawValue, "broken": who == .broken, "late": late,
      "undo": undoes, "key": step.name, "place": setting.name, "before": before.text,
      "just before the call": justBefore.text, "after": after.text,
      "said": outcome.description, "calls": field.calls,
      "word": [edit.word.location, edit.word.length], "new": edit.new, "change came": came,
    ]
    var last = after
    var isTogether = false
    if typesOn, harmed {
      hands.type("q" as Unicode.Scalar)
      _ = await waitUntil(1000) { page.text != after.text }
      await pause(40)
      let typed = now(page)
      hands.press(.z, .maskCommand)
      _ = await waitUntil(1500) { page.text != typed.text }
      await pause(40)
      last = now(page)
      isTogether = last.text == justBefore.text
      line["after the letter"] = typed.text
      line["after the first ⌘Z"] = last.text
    }
    if !isTogether { last = await takenBack(page, last, to: justBefore) }
    line["after ⌘Z"] = last.text
    report.attempt(test, line)
    guard came else { return nil }
    if who == .real, late, last.text != justBefore.text {
      damage("\(test) after", number, called: field.calls > 0, last)
    }
    return (
      field.calls, harmed, outcome.description.hasPrefix("unsure"), last.text == justBefore.text,
      isTogether
    )
  }
}
