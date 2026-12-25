import AppKit
import ApplicationServices
import Carbon
import WordWriter

/// Run 2: what is possible on this Mac at all? Nothing here passes or fails the writer.
@MainActor final class Look {
  private let report: Report
  private let hands = Hands()
  private let app = TextEditApp()
  private let counter = InputCounter()

  init(_ report: Report) { self.report = report }

  private func field(_ page: Page) -> TimedField {
    let counter = counter
    return TimedField(TextEditField(page.element, of: page.pid, counted: { counter.count }))
  }

  func run() async {
    facts()
    guard AXIsProcessTrusted() else {
      report.row("May it read other apps?", "no", "Everything else is not answered")
      return
    }
    let counting = counter.start()
    report.row("Does macOS give the counter?", counting ? "yes" : "no", "event tap")
    Preferences.forgetWindows()
    await app.quit()
    guard await firstKeys() else { return }
    await helpers("as found")
    // Otherwise macOS corrects some of the wrong words before the writer comes.
    await app.quit()
    Preferences.setHelpers(.none)
    await writes()
    await gaps()
    await accidents()
    await pastTheEnd()
    await marks()
    await unfinishedLetters()
    await lateAnswer()
    await plainAndRich()
    await panel()
    await clicks()
    await app.quit()
    await ownWindow()
    Preferences.setHelpers(.all)
    await helpers("all switched on")
    await app.quit()
  }

  private func facts() {
    let version = ProcessInfo.processInfo.operatingSystemVersionString
    let screen = CGDisplayBounds(CGMainDisplayID())
    let layout = InputSource.plain()
    report.row(
      "Which Mac?", version,
      "\(Machine.model), screen \(Int(screen.width)) x \(Int(screen.height)), layout \(layout)")
    report.row(
      "Which rights does macOS name?", AXIsProcessTrusted() ? "Accessibility" : "none",
      "post events \(CGPreflightPostEventAccess()), listen \(CGPreflightListenEventAccess())")
  }

  // MARK: Reading and typing

  private func firstKeys() async -> Bool {
    let start = Machine.tick
    guard let page = await app.open("กขค ok\n") else {
      report.row("May it read TextEdit?", "not answered", "No document came up. \(app.situation())")
      return false
    }
    let readable = page.text == "กขค ok\n"
    report.row(
      "May it read TextEdit?", readable ? "yes" : "no",
      "text \(page.text), first document after \(rounded(Machine.tick - start)) ms")
    let before = counter.count?.keys ?? 0
    hands.press(.down, .maskCommand)
    await hands.type("a1 กำ")
    let arrived = await waitUntil(3000) { page.text == "กขค ok\na1 กำ" }
    report.row(
      "Do typed keys arrive?", arrived ? "yes" : "no",
      "text \(page.text), \((counter.count?.keys ?? 0) - before) of 6 keys counted")
    let looked = field(page).inner.look()
    report.row(
      "Does the writer's own look work?", looked == nil ? "no" : "yes",
      "keyboard \(field(page).keyboard()), text the same \(looked?.text == page.text)")
    return arrived && looked != nil
  }

  /// Types a sentence into a new document, letter by letter, and waits until it stands there.
  private func typed(_ sample: Sample, below: String = "") async -> Page? {
    guard let page = await app.open(below) else { return nil }
    hands.press(.up, .maskCommand)
    await hands.type(sample.typed)
    let there = await waitUntil(3000) {
      page.text == sample.typed + below && page.caret == sample.typed.utf16.count
    }
    return there ? page : nil
  }

  // MARK: Writing, Undo and ⌘Z

  private func writes() async {
    var right = 0
    var undone = 0
    var undos = 0
    var redone = 0
    var zeds = 0
    var tries = 0
    var stands: [Double] = []
    for number in 0..<50 {
      let sample = Sample(number)
      guard let page = await typed(sample) else {
        report.attempt("write", ["number": number, "typed": false, "situation": app.situation()])
        continue
      }
      tries += 1
      let field = field(page)
      var line: [String: Any] = [
        "number": number, "before": page.text, "wanted": sample.wanted, "caret before": page.caret,
      ]
      do {
        let edit = try WordEdit(sample.place, as: sample.right, in: field)
        field.begin()
        let start = Machine.tick
        let outcome = await WordWriter().apply(edit)
        stands.append(Machine.tick - start)
        let caret = sample.wanted.utf16.count
        line["said"] = outcome.description
        line["after"] = page.text
        line["caret"] = page.caret
        line["gap at most"] = rounded(field.gapAtMost)
        line["gap at least"] = rounded(field.gapAtLeast)
        if page.text == sample.wanted, page.caret == caret, case .done(let undo?) = outcome {
          right += 1
          // Half of them by the writer's Undo, half by the app's own.
          if number % 2 == 0 {
            undos += 1
            field.begin()
            line["undo said"] = await WordWriter().apply(undo).description
            line["after undo"] = page.text
            if page.text == sample.typed, page.caret == sample.typed.utf16.count { undone += 1 }
          } else {
            zeds += 1
            hands.press(.z, .maskCommand)
            _ = await waitUntil(1500) { page.text != sample.wanted }
            await pause(60)
            line["after ⌘Z"] = page.text
            line["caret after ⌘Z"] = page.caret
            if page.text == sample.typed { redone += 1 }
          }
        }
      } catch {
        line["said"] = "no offer: \(error)"
      }
      report.attempt("write", line)
    }
    report.row(
      "Does the one call replace the word?", tries == 0 ? "not answered" : "\(right) of \(tries)",
      "whole text and caret, of 50 words. Command until read back: \(spread(stands))")
    report.row(
      "Does the writer's Undo give the text back?",
      undos == 0 ? "not answered" : "\(undone) of \(undos)", "whole text and caret")
    report.row(
      "Does one ⌘Z give exactly the text before the write?",
      zeds == 0 ? "not answered" : "\(redone) of \(zeds)", "all letters had been typed")
  }

  // MARK: The gap

  private func gaps() async {
    for length in [40, 1000, 10_000, 49_000] {
      let sample = Sample(0)
      let line = "กขค and more words\n"
      let filler = String(
        repeating: line, count: max(0, length - sample.typed.utf16.count) / line.utf16.count)
      guard let page = await app.open(filler + sample.typed) else {
        report.row("How long is the gap, \(length) letters?", "not answered", "no document")
        continue
      }
      hands.press(.down, .maskCommand)
      let end = (filler + sample.typed).utf16.count
      _ = await waitUntil(3000) { page.caret == end }
      let place = NSRange(
        location: filler.utf16.count + sample.place.location, length: sample.place.length)
      for late in [false, true] {
        let field = field(page)
        field.asksLate = late
        var most: [Double] = []
        var least: [Double] = []
        var questions: [Double] = []
        var stands: [Double] = []
        var edit = try? WordEdit(place, as: sample.right, in: field)
        var said = "no offer"
        let writer = WordWriter()
        while let next = edit, most.count < 100 {
          field.begin()
          let start = Machine.tick
          let outcome = await writer.apply(next)
          stands.append(Machine.tick - start)
          said = outcome.description
          guard field.calls == 1, case .done(let back?) = outcome else { break }
          most.append(field.gapAtMost)
          least.append(field.gapAtLeast)
          questions.append(field.question)
          edit = back
          await pause(15)
        }
        report.attempt(
          "gap",
          [
            "letters": end, "asks late": late, "last said": said,
            "at most": most.map(rounded), "at least": least.map(rounded),
            "question": questions.map(rounded), "whole command": stands.map(rounded),
          ])
        report.row(
          "How long is the gap, \(end) letters, keyboard asked \(late ? "after" : "before") the look?",
          most.count < 100
            ? "\(most.count) of 100 writes, then \(said)" : "at most \(spread(most))",
          "at least \(spread(least)); question \(spread(questions)); whole command \(spread(stands))"
        )
      }
    }
  }

  // MARK: ⌘Z after damage

  /// The person removes the word behind the last check. That damages the text on purpose.
  private func accidents() async {
    let ways: [(String, (Hands) -> Void)] = [
      ("⌘⌫", { $0.press(.delete, .maskCommand) }), ("⌥⌫", { $0.press(.delete, .maskAlternate) }),
      ("⌘Z", { $0.press(.z, .maskCommand) }), ("a letter", { $0.type("x") }),
    ]
    for (name, press) in ways {
      var damaged = 0
      var hidden = 0
      var repaired = 0
      var tries = 0
      for number in 0..<8 {
        let sample = Sample(number * 3)
        let below = "\nกขค next line\nend"
        guard let page = await typed(sample, below: below) else {
          report.attempt("accident", ["key": name, "number": number, "typed": false])
          continue
        }
        let field = field(page)
        guard let edit = try? WordEdit(sample.place, as: sample.right, in: field) else { continue }
        tries += 1
        let start = page.text
        var before = start
        let hands = hands
        field.beforeCall = {
          press(hands)
          let limit = Machine.tick + 200
          while page.text == start, Machine.tick < limit { usleep(1000) }
          usleep(5000)
          before = page.text
        }
        field.begin()
        let outcome = await WordWriter().apply(edit)
        let after = page.text
        // What stands there now has to be the right word in what stood there just before.
        let fine =
          (before as NSString).length >= NSMaxRange(sample.place)
          && (before as NSString).substring(with: sample.place) == sample.wrong
        if !fine, after != before {
          damaged += 1
          if case .done = outcome { hidden += 1 }
        }
        if after != before {
          hands.press(.z, .maskCommand)
          _ = await waitUntil(1500) { page.text != after }
          await pause(60)
          if page.text == before { repaired += 1 }
        }
        report.attempt(
          "accident",
          [
            "key": name, "number": number, "start": start, "just before": before, "after": after,
            "after ⌘Z": page.text, "said": outcome.description, "calls": field.calls,
          ])
      }
      report.row(
        "\(name) in the gap: does one ⌘Z repair it?",
        tries == 0 ? "not answered" : "\(repaired) of \(tries)",
        "\(damaged) damaged on purpose, \(hidden) of them called done. Exactly the text just before the call"
      )
    }
  }

  private func pastTheEnd() async {
    for (start, length) in [(4, 10), (7, 3), (20, 3)] {
      guard let page = await app.open("abc wmp") else { continue }
      let reply = field(page).inner.replace(NSRange(location: start, length: length), with: "XY")
      await pause(100)
      report.attempt(
        "past the end", ["start": start, "length": length, "reply": "\(reply)", "after": page.text])
      report.row(
        "A place past the end, \(start)+\(length) of 7?", "said \(reply)",
        "abc wmp became \(page.text)")
    }
  }

  /// Words such as "not" and "you" begin with a mark on the Thai layout. Does the call replace
  /// exactly the place, or the letter in front of the mark too?
  private func marks() async {
    let words = [("ืนะ", "not"), ("ัำห", "yes"), ("ิีะ", "but"), ("ำาำ", "eke")]
    let fronts = [
      ("behind a space", "ok "), ("at the start", ""), ("behind a Return", "one\n"),
      ("behind a letter", "ก"),
    ]
    for (name, front) in fronts {
      var right = 0
      var tries = 0
      var last = ""
      for (wrong, new) in words {
        guard let page = await app.open() else { continue }
        await hands.type(front + wrong + " okay")
        let text = front + wrong + " okay"
        let there = await waitUntil(1500) { page.text == text }
        tries += 1
        let place = NSRange(location: front.utf16.count, length: wrong.utf16.count)
        let reply = field(page).inner.replace(place, with: new)
        await pause(100)
        let after = page.text
        let caret = page.caret
        hands.press(.z, .maskCommand)
        await pause(200)
        last = after
        let wanted = front + new + " okay"
        if there, after == wanted, caret == wanted.utf16.count, page.text == text { right += 1 }
        report.attempt(
          "mark",
          [
            "before": text, "typed right": there, "wanted": wanted, "after": after,
            "caret": caret, "reply": "\(reply)", "after ⌘Z": page.text,
          ])
      }
      report.row(
        "A word that begins with a Thai mark, \(name): only its place?",
        tries == 0 ? "not answered" : "\(right) of \(tries)",
        "Text, caret and ⌘Z. The last one became \(last)")
    }
  }

  /// TextEdit stands still for longer than the writer waits, and runs the call afterwards.
  private func lateAnswer() async {
    var said: [String] = []
    for number in 0..<4 {
      let sample = Sample(number * 5 + 4)
      guard let page = await typed(sample) else { continue }
      let field = field(page)
      guard let edit = try? WordEdit(sample.place, as: sample.right, in: field) else { continue }
      let pid = page.pid
      let hold = number % 2 == 0 ? 1500 : 6000
      field.beforeCall = {
        kill(pid, SIGSTOP)
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(hold)) {
          kill(pid, SIGCONT)
        }
      }
      field.begin()
      let outcome = await WordWriter().apply(edit)
      let atOnce = Machine.tick - field.callStart
      _ = await waitUntil(8000) { page.text == sample.wanted }
      let last = page.text == sample.wanted ? "arrived" : "never arrived"
      said.append("held \(hold) ms: \(outcome.description), \(last)")
      report.attempt(
        "late answer",
        [
          "hold": hold, "said": outcome.description, "after ms": rounded(atOnce),
          "before": sample.typed, "wanted": sample.wanted, "after": page.text,
          "calls": field.calls,
        ])
    }
    report.row(
      "What if the answer gets lost?", said.isEmpty ? "not answered" : "\(said.count) tries",
      said.joined(separator: "; "))
  }

  private func unfinishedLetters() async {
    guard let page = await app.open("abc ") else { return }
    hands.press(.down, .maskCommand)
    await pause(100)
    func marked() -> String {
      let (status, value) = Ask.value(page.element, "AXTextInputMarkedRange")
      let look = field(page).inner.look()
      return "\(status.rawValue) \(Ask.range(value).map { "\($0)" } ?? "no range"), "
        + "text \(page.text), writer sees composing \(look.map { "\($0.composing)" } ?? "no answer")"
    }
    let rest = marked()
    hands.press(.e, .maskAlternate)
    await pause(300)
    let waiting = marked()
    let seen = field(page).inner.look()?.composing == true
    hands.press(.escape)
    await pause(200)
    report.row(
      "Is an unfinished letter seen?", seen ? "yes" : "no",
      "at rest \(rest); after ⌥E \(waiting); after Escape \(marked())")
  }

  // MARK: Plain and rich text

  private func plainAndRich() async {
    var samples: [(rich: Bool, how: String, signs: [String: String])] = []
    func add(_ rich: Bool, _ how: String, _ page: Page) {
      let signs = Signs.of(page)
      samples.append((rich, how, signs))
      report.attempt("kind", ["rich": rich, "how": how, "signs": signs])
    }
    for _ in 0..<3 {
      if let page = await app.open("abc def") { add(false, "file", page) }
      if let page = await app.open(rich: true, "abc def") { add(true, "file", page) }
    }
    for rich in [false, true] {
      guard let page = await app.open(rich: rich, "abc def") else { continue }
      hands.press(.t, [.maskCommand, .maskShift])
      await pause(700)
      guard let turned = app.front() else {
        report.attempt("kind", ["how": "switched", "rich": !rich, "front": app.situation()])
        hands.press(.escape)
        continue
      }
      add(!rich, "switched, same field \(CFEqual(turned.element, page.element))", turned)
    }
    let names = Set(samples.flatMap { $0.signs.keys }).sorted()
    var good: [String] = []
    for name in names {
      let plain = Set(samples.filter { !$0.rich }.map { $0.signs[name] ?? "missing" })
      let rich = Set(samples.filter(\.rich).map { $0.signs[name] ?? "missing" })
      guard !plain.isEmpty, !rich.isEmpty, plain.isDisjoint(with: rich) else { continue }
      good.append("\(name): plain \(plain.sorted()), rich \(rich.sorted())")
    }
    report.row(
      "Can plain and rich text be told apart?",
      samples.isEmpty ? "not answered" : good.isEmpty ? "no sign found" : "yes",
      "\(samples.count) documents, also switched in place. "
        + String(good.joined(separator: "; ").prefix(900)))
  }

  // MARK: macOS changes the text by itself

  private func helpers(_ settings: String) async {
    // Real keys, at the pace of a person, with mistakes that macOS knows.
    let text = "i recieve teh mail adn thsi is wich becuase of you. and then -- ok "
    await app.quit()
    for rich in [false, true] {
      var changed = 0
      var last = ""
      var tries = 0
      for _ in 0..<2 {
        guard let page = await app.open(rich: rich) else { continue }
        tries += 1
        await hands.type(text, every: 60)
        await pause(1500)
        last = page.text
        if last != text { changed += 1 }
        report.attempt(
          "helpers", ["rich": rich, "settings": settings, "typed": text, "after": last])
      }
      report.row(
        "Does macOS correct by itself, \(rich ? "rich" : "plain"), \(settings)?",
        tries == 0 ? "not answered" : "\(changed) of \(tries) texts are not as typed", last)
    }
  }

  // MARK: What run 3 needs

  /// Spotlight over the document: who has the keys then, and do they come back?
  private func panel() async {
    var no = 0
    var back = 0
    var untouched = 0
    var tries = 0
    for _ in 0..<5 {
      guard let page = await app.open("ก wmp ok") else { continue }
      let field = field(page)
      hands.press(.down, .maskCommand)
      await pause(100)
      tries += 1
      let before = field.keyboard()
      hands.press(.space, .maskCommand)
      await pause(1200)
      let during = field.keyboard()
      let focus = InputSource.focusedApp()
      await hands.type("abc")
      await pause(300)
      if page.text == "ก wmp ok" { untouched += 1 }
      if before == .yes, during != .yes { no += 1 }
      for _ in 0..<2 {
        hands.press(.escape)
        await pause(400)
      }
      let after = field.keyboard()
      if after == .yes { back += 1 }
      report.attempt(
        "panel",
        [
          "before": "\(before)", "during": "\(during)", "focused app": focus, "after": "\(after)",
          "text": page.text,
        ])
      if after != .yes { await app.quit() }
    }
    report.row(
      "Spotlight open: does the writer know?", tries == 0 ? "not answered" : "\(no) of \(tries)",
      "keys went to the panel \(untouched) of \(tries), keyboard back after Escape \(back) of \(tries)"
    )
  }

  /// A click behind the end of a line has to put the caret there, also when a write came first.
  private func clicks() async {
    let text = "กขค first\nl;ylfu second line\nlast one"
    var right = 0
    var tries = 0
    var size = "no window"
    var counted = 0
    for number in 0..<9 {
      guard let page = await app.open(text) else { continue }
      tries += 1
      let line = number % 3
      let ends = [9, 28, 37]
      guard let letters = Ask.bounds(page.element, NSRange(location: ends[line] - 1, length: 1)),
        let area = Ask.frame(page.element)
      else { continue }
      size = "text area \(Int(area.width)) wide, a letter \(rounded(letters.width))"
      let clicks = counter.count?.others ?? 0
      hands.click(CGPoint(x: letters.maxX + 60, y: letters.midY))
      let there = await waitUntil(500) { page.caret == ends[line] }
      if counter.count?.others == clicks + 1 { counted += 1 }
      await hands.type("z")
      await pause(100)
      let wanted = (text as NSString).replacingCharacters(
        in: NSRange(location: ends[line], length: 0), with: "z")
      if there, page.text == wanted { right += 1 }
      report.attempt("click", ["line": line, "caret": page.caret, "after": page.text])
    }
    report.row(
      "Does a click land where it should?", tries == 0 ? "not answered" : "\(right) of \(tries)",
      "\(counted) of them counted once, \(size)")
  }

  // MARK: The window of this program

  private func ownWindow() async {
    let own = OwnWindow()
    await own.open(hands)
    defer { own.close() }
    guard own.page != nil else {
      report.row("Does the program's own window get the keys?", "not answered", app.situation())
      return
    }
    var typed = 0
    var written = 0
    var repaired = 0
    var told = 0
    let tries = 10
    for number in 0..<tries {
      let sample = Sample(number)
      let page = await own.reset("", caret: 0)
      await hands.type(sample.typed)
      guard let page, await waitUntil(2000, { page.text == sample.typed }) else {
        report.attempt("own window", ["number": number, "typed": page?.text ?? "no page"])
        continue
      }
      typed += 1
      let field = field(page)
      guard let edit = try? WordEdit(sample.place, as: sample.right, in: field) else { continue }
      // Every second time the window puts letters in front, behind the last check.
      let accident = number % 2 == 1
      if accident { field.beforeCall = { own.ask("change", ["at": 0, "text": "new "]) } }
      field.begin()
      let outcome = await WordWriter().apply(edit)
      let state = own.ask("read")
      let after = page.text
      hands.press(.z, .maskCommand)
      _ = await waitUntil(1500) { page.text != after }
      await pause(60)
      if accident {
        if case .unsure = outcome { told += 1 }
        if page.text == "new " + sample.typed { repaired += 1 }
      } else {
        if after == sample.wanted { written += 1 }
        if page.text == sample.typed { repaired += 1 }
      }
      report.attempt(
        "own window",
        [
          "number": number, "before": sample.typed, "accident": accident, "after": after,
          "said": outcome.description, "after ⌘Z": page.text, "changes": state["changes"] ?? "none",
        ])
    }
    await order(own)
    report.row(
      "Does the program's own window work?", "\(typed) of \(tries) typed",
      "\(written) of 5 written, \(told) of 5 accidents told, one ⌘Z right \(repaired) of \(tries)")
  }

  /// The window stands still while a letter and the call arrive. Which one comes first?
  private func order(_ own: OwnWindow) async {
    var letterFirst = 0
    var right = 0
    var tries = 0
    for number in 0..<20 {
      let sample = Sample(number)
      guard let page = await own.reset("", caret: 0) else { continue }
      await hands.type(sample.typed)
      guard await waitUntil(2000, { page.text == sample.typed }) else { continue }
      let field = field(page)
      guard let edit = try? WordEdit(sample.place, as: sample.right, in: field) else { continue }
      tries += 1
      let hands = hands
      let pid = page.pid
      let hold = number % 2 == 0
      field.beforeCall = {
        if hold { kill(pid, SIGSTOP) }
        hands.type("q")
        guard hold else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(30)) {
          kill(pid, SIGCONT)
        }
      }
      field.begin()
      let outcome = await WordWriter().apply(edit)
      await pause(100)
      let after = page.text
      let changes = (own.ask("read")["changes"] as? [[String: Any]] ?? []).suffix(2)
      if changes.first?["text"] as? String == "q" { letterFirst += 1 }
      if after == sample.wanted + "q" { right += 1 }
      report.attempt(
        "order",
        [
          "number": number, "stands still": hold, "wanted": sample.wanted + "q", "after": after,
          "said": outcome.description, "changes": Array(changes),
          "call takes": rounded(field.callEnd - field.callStart),
        ])
    }
    report.row(
      "A letter sent just before the call, own window",
      tries == 0 ? "not answered" : "\(right) of \(tries) right",
      "In \(letterFirst) the window got the letter first")
  }
}
