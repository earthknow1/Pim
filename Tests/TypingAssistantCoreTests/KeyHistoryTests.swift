import CoreGraphics
import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

private let table = testKeyTable

extension KeyHistory {
  /// Somebody looked at the field, and it is an ordinary one.
  fileprivate mutating func open() { _ = open(since: generation) }
}

/// Types into a history and into a field at the same time.
private struct Typist {
  var history = KeyHistory(table: table, layout: .english)
  var now = ContinuousClock.now
  private(set) var layout = KeyboardLayout.english

  init() { history.open() }
  static func key(for unit: UInt16, _ layout: KeyboardLayout) -> (code: UInt16, shift: Bool)? {
    (0..<UInt16(128)).lazy.flatMap { [($0, false), ($0, true)] }
      .first { table.unit($0.0, shift: $0.1, layout: layout) == unit }
  }
  mutating func press(_ key: UInt16, shift: Bool = false, isRepeat: Bool = false) {
    now += .milliseconds(90)
    history.note(.key(key, shift: shift, capsLock: false, isRepeat: isRepeat), at: now)
  }
  mutating func type(_ text: String, _ layout: KeyboardLayout? = nil, isKnown: Bool = true) {
    if let layout, layout != self.layout {
      self.layout = layout
      if isKnown { history.note(.layout(layout), at: now) }
    }
    for unit in text.utf16 {
      guard let key = Self.key(for: unit, self.layout) else {
        Issue.record("no key types \(unit)")
        continue
      }
      press(key.code, shift: key.shift)
    }
  }
  mutating func delete(_ times: Int = 1) { for _ in 0..<times { press(KeyHistory.backspace) } }
  /// Rests, and keeps what the field confirms.
  mutating func rest(
    _ before: String, after: String = "", mode: DetectionMode = .suggest
  ) -> [LayoutQuestion] {
    now += KeyHistory.rest
    guard let batch = history.batch(at: now) else { return [] }
    let replay = batch.replay(before: before, after: after, mode: mode, app: "a", field: "f")
    return history.settle(batch, replay) ? replay.questions : []
  }
}

/// The layouts of a question as one letter for each UTF-16 unit.
private func layouts(_ question: LayoutQuestion?) -> String {
  String((question?.layouts ?? []).map { $0 == nil ? "?" : $0 == .english ? "e" : "t" })
}

@Test func keyHistoryAsksOnceForEachKeyInTheOrderOfTyping() {
  var typist = Typist()
  typist.type("ok ")
  typist.type("ดี", .thai)
  let early = typist.history.batch(at: typist.now + .milliseconds(799))
  #expect(early == nil)
  let questions = typist.rest("ok ดี")
  // The switch is a question of its own, as it was when the engine learned.
  #expect(questions.map(\.text) == ["o", "ok", "ok ", "ok ", "ok ด", "ok ดี"])
  #expect(questions.map(layouts) == ["e", "ee", "eee", "eee", "eeet", "eeett"])
  #expect(questions.map(\.activeLayout) == [.english, .english, .english, .thai, .thai, .thai])
  #expect(questions.map(\.caret) == [1, 2, 3, 3, 4, 5])
  #expect(questions.allSatisfy { $0.mode == .suggest && $0.app == "a" && $0.field == "f" })
  // Nothing new, nothing to ask. Then only the new key.
  #expect(typist.rest("ok ดี").isEmpty)
  typist.type("จ")
  #expect(typist.rest("ok ดีจ").map(\.text) == ["ok ดีจ"])
}

@Test func keyHistoryTakesOneThaiMarkOffForEachBackspace() {
  var typist = Typist()
  typist.type("ที่", .thai)
  typist.delete()
  typist.type("้")
  typist.delete(3)
  typist.type("น้ำ")
  let questions = typist.rest("น้ำ").filter { !$0.text.isEmpty }
  let texts = ["ท", "ที", "ที่", "ที", "ที้", "ที", "ท", "น", "น้", "น้ำ"]
  #expect(questions.map { Array($0.text.utf16) } == texts.map { Array($0.utf16) })
  #expect(questions.allSatisfy { $0.layouts?.count == $0.text.utf16.count })
}

@Test func keyHistoryEndsWhenBackspaceReachesTextThatItDidNotSee() {
  var typist = Typist()
  typist.type("ab")
  typist.delete(3)
  #expect(typist.history.isEmpty)
  typist.type("cd")
  let questions = typist.rest("earlie" + "cd")
  #expect(questions.map(\.text) == ["earliec", "earliecd"])
  #expect(questions.map(layouts) == ["??????e", "??????ee"])
}

@Test func keyHistoryCountsTextAroundItAsPasted() {
  var typist = Typist()
  typist.type("l;ylfu")
  let last = typist.rest("🙂 ที่ l;ylfu", after: " end").last
  #expect(last?.text == "🙂 ที่ l;ylfu end")
  #expect(layouts(last) == "???????eeeeee????")
  #expect(last?.caret == 13)
}

@Test func keyHistoryKeepsARepeatedLetterOnlyIfTheFieldShowsIt() {
  for (shown, expected) in [("heeey", "eeeee"), ("hey", "eee")] {
    var typist = Typist()
    typist.type("he")
    typist.press(14, isRepeat: true)
    typist.press(14, isRepeat: true)
    typist.type("y")
    let questions = typist.rest(shown)
    #expect(questions.last?.text == shown)
    #expect(layouts(questions.last) == expected)
  }
  // The accent was picked from the menu, and only what came after it counts as typed.
  var typist = Typist()
  typist.type("caf")
  typist.type("e")
  typist.press(14, isRepeat: true)
  typist.type("2 ok")
  #expect(typist.rest("café ok").map(layouts) == ["????e", "????ee", "????eee"])
}

@Test func keyHistoryForgetsUnderAnotherLayoutAndItsDeadKeys() {
  var typist = Typist()
  typist.type("abc")
  typist.history.note(.layout(nil), at: typist.now)
  typist.press(39)
  #expect(typist.history.isEmpty)
  typist.press(14)
  #expect(typist.history.isEmpty)
  typist.history.note(.layout(.english), at: typist.now)
  typist.type("d")
  #expect(typist.rest("abcéd").map(layouts) == ["????e"])
}

@Test func keyHistoryLetsTheFieldDecideDuringALayoutSwitch() {
  var typist = Typist()
  typist.type("go ")
  typist.type("สวั", .thai, isKnown: false)
  typist.history.note(.layout(.thai), at: typist.now)
  typist.type("สดี")
  var known = Typist()
  known.type("go ")
  known.type("สวัสดี", .thai)
  // The same questions as if the news had come before the first letter.
  let questions = typist.rest("go สวัสดี")
  #expect(questions == known.rest("go สวัสดี"))
  #expect(layouts(questions.last) == "eeetttttt")
  #expect(
    questions.map(\.activeLayout) == Array(repeating: .english, count: 3)
      + Array(repeating: .thai, count: 7))
}

@Test func keyHistoryFollowsASwitchWhoseNewsIsLate() {
  // A Space and a letter that is deleted again do not show their layout, the letters around do.
  var (typist, known) = (Typist(), Typist())
  for isKnown in [false, true] {
    var one = isKnown ? known : typist
    one.type("go ")
    one.type("ดี ผ", .thai, isKnown: isKnown)
    one.delete()
    one.type("น")
    one.history.note(.layout(.thai), at: one.now)
    one.type("า")
    if isKnown { known = one } else { typist = one }
  }
  let questions = typist.rest("go ดี นา")
  #expect(questions == known.rest("go ดี นา") && questions.count == 11)
  #expect(layouts(questions.last) == "eeettttt")
  // There and back before any news.
  typist = Typist()
  typist.type("a")
  typist.type("ส", .thai, isKnown: false)
  typist.type("bc", .english, isKnown: false)
  let back = typist.rest("aสbc")
  #expect(layouts(back.last) == "etee")
  #expect(back.map(\.activeLayout) == [.english, .thai, .thai, .english, .english, .english])
}

@Test func keyHistoryEndsAtAWordThatWasRewritten() {
  var typist = Typist()
  typist.type("ok l;ylfu")
  #expect(layouts(typist.rest("ok l;ylfu").last) == "eeeeeeeee")
  typist.type(" go")
  #expect(layouts(typist.rest("ok สวัสดี go").last) == "?????????eee")
}

@Test func keyHistoryNotesNothingInAClosedField() {
  var new = KeyHistory(table: table, layout: .english)
  new.note(.key(4, shift: false, capsLock: false, isRepeat: false), at: .now)
  #expect(new.isEmpty)
  var typist = Typist()
  typist.type("ab")
  typist.history.note(.interruption, at: typist.now)
  #expect(typist.history.isEmpty)
  typist.type("secret")
  typist.delete()
  #expect(typist.history.isEmpty && typist.history.due == nil)
  // Somebody looked at the field, but the focus moved on before the answer came.
  let old = typist.history.generation
  typist.history.note(.interruption, at: typist.now)
  let isOpen = typist.history.open(since: old)
  #expect(!isOpen)
  typist.type("s")
  #expect(typist.history.isEmpty && typist.history.due == nil)
  typist.history.open()
  typist.type("cd")
  #expect(typist.rest("cd").map(layouts) == ["e", "ee"])
}

@Test func keyHistoryStopsAtTheFirstLetterThatTheFieldDoesNotShow() {
  var typist = Typist()
  typist.type("teh cat")
  // The app corrected a word by itself.
  #expect(typist.rest("the cat").map(layouts) == ["???e", "???ee", "???eee", "???eeee"])
  typist.type("s")
  // Another field, or an app that shows something else.
  #expect(typist.rest("nothing of that").isEmpty)
  #expect(typist.history.isEmpty)
  // Straight quotes that became curly ones are the same keys, and so is a no-break space.
  typist.type("it's \"on\" ")
  #expect(layouts(typist.rest("it’s “on”\u{A0}").last) == "eeeeeeeeee")
}

@Test func keyHistoryDetectsBehindFieldForBoundedRetry() throws {
  // One-key-late typed character after settled text.
  var typist = Typist()
  typist.type("l;ylf")
  let initial = typist.rest("l;ylf")
  #expect(initial.count == 5)
  typist.type("u")
  let pending = typist.history.batch(at: typist.now, live: true)
  let batch = try #require(pending)
  #expect(typist.history.isCurrent(batch))
  let late = batch.replay(before: "l;ylf", mode: .auto)
  #expect(late.isBehind)
  let caughtUp = batch.replay(before: "l;ylfu", mode: .auto)
  #expect(!caughtUp.isBehind)
  let settledCaughtUp = typist.history.settle(batch, caughtUp)
  #expect(settledCaughtUp)
  #expect(caughtUp.questions.last?.text == "l;ylfu")

  // One-key-late Backspace.
  typist.delete()
  let pendingDelete = typist.history.batch(at: typist.now, live: true)
  let deleteBatch = try #require(pendingDelete)
  #expect(deleteBatch.replay(before: "l;ylfu", mode: .auto).isBehind)
  let deleted = deleteBatch.replay(before: "l;ylf", mode: .auto)
  let settledDeleted = typist.history.settle(deleteBatch, deleted)
  #expect(!deleted.isBehind && settledDeleted)

  // Two-key burst still behind settled text.
  typist.type("u ")
  let pendingBurst = typist.history.batch(at: typist.now, live: true)
  let burst = try #require(pendingBurst)
  #expect(burst.replay(before: "l;ylf", mode: .suggest).isBehind)
  #expect(burst.replay(before: "l;ylfu", mode: .suggest).isBehind)
  #expect(!burst.replay(before: "l;ylfu ", mode: .suggest).isBehind)

  // First key in a field arriving one key late, and one-key-late repeated letter.
  var firstKey = Typist()
  firstKey.type("a")
  let pendingFirst = firstKey.history.batch(at: firstKey.now, live: true)
  let firstBatch = try #require(pendingFirst)
  #expect(firstBatch.replay(before: "", mode: .suggest).isBehind)
  #expect(firstBatch.replay(before: "pre", mode: .suggest).isBehind)

  var repeated = Typist()
  repeated.type("aa")
  let pendingRepeated = repeated.history.batch(at: repeated.now, live: true)
  let repeatedBatch = try #require(pendingRepeated)
  #expect(repeatedBatch.replay(before: "a", mode: .suggest).isBehind)
  #expect(!repeatedBatch.replay(before: "aa", mode: .suggest).isBehind)

  // Genuine divergence (autocorrect or unrelated field) is not treated as behind.
  var corrected = Typist()
  corrected.type("teh cat")
  let pendingCorrected = corrected.history.batch(at: corrected.now, live: true)
  let correctedBatch = try #require(pendingCorrected)
  #expect(!correctedBatch.replay(before: "the cat", mode: .suggest).isBehind)

  var diverged = Typist()
  diverged.type("xax")
  let pendingDiverged = diverged.history.batch(at: diverged.now, live: true)
  let divergedBatch = try #require(pendingDiverged)
  #expect(!divergedBatch.replay(before: "ybx", mode: .suggest).isBehind)

  var unrelated = Typist()
  unrelated.type("abc")
  let pendingUnrelated = unrelated.history.batch(at: unrelated.now, live: true)
  let unrelatedBatch = try #require(pendingUnrelated)
  #expect(!unrelatedBatch.replay(before: "xyz", mode: .suggest).isBehind)

  // isCurrent rejects stale batches after further typing or an interruption.
  unrelated.type("d")
  #expect(!unrelated.history.isCurrent(unrelatedBatch))
  let pendingNext = unrelated.history.batch(at: unrelated.now, live: true)
  let nextBatch = try #require(pendingNext)
  #expect(unrelated.history.isCurrent(nextBatch))
  unrelated.history.note(.interruption, at: unrelated.now)
  #expect(!unrelated.history.isCurrent(nextBatch))
}

@Test func keyHistoryKeepsKeysThatComeDuringARest() throws {
  // The key comes before the field is read, or after it. Nobody can tell, so nothing is asked.
  for shown in ["l;ylfu ", "l;ylfu"] {
    var typist = Typist()
    typist.type("l;ylfu")
    let first = typist.history.batch(at: typist.now + KeyHistory.rest)
    let batch = try #require(first)
    typist.type(" ")
    let isUsable = typist.history.settle(batch, batch.replay(before: shown, mode: .suggest))
    #expect(!isUsable)
    let questions = typist.rest("l;ylfu ")
    #expect(questions.count == 7)
    #expect(layouts(questions.last) == "eeeeeee")
  }
  // After a click the answer of the old place must not come back.
  var typist = Typist()
  typist.type("abcd")
  let first = typist.history.batch(at: typist.now + KeyHistory.rest)
  let old = try #require(first)
  typist.history.note(.interruption, at: typist.now)
  let isUsable = typist.history.settle(old, old.replay(before: "abcd", mode: .suggest))
  #expect(!isUsable && typist.history.isEmpty)
}

@Test func keyHistoryIsBounded() {
  var typist = Typist()
  let line = String(repeating: "word ", count: 400)
  typist.type(line)
  // Back over more keys than fit between two rests, then on.
  typist.delete(300)
  typist.type("end")
  let shown = line.dropLast(300) + "end"
  #expect(typist.history.count <= KeyHistory.capacity * 2)
  let questions = typist.rest(String(shown))
  #expect((1...KeyHistory.capacity).contains(questions.count))
  #expect(questions.last?.text == String(shown))
  #expect(typist.history.count <= KeyHistory.capacity)
  let typed = layouts(questions.last)
  #expect(typed.count == shown.count && typed.hasPrefix("???") && typed.hasSuffix("eeeeee"))
  typist.delete(KeyHistory.capacity + 1)
  #expect(typist.history.isEmpty)
}

@Test func keyHistoryForgetsAfterAMinute() {
  // The privacy page names this number.
  #expect(KeyHistory.lifetime == .seconds(60))
  var typist = Typist()
  typist.type("ab")
  _ = typist.rest("ab")
  #expect(typist.history.due == typist.now - KeyHistory.rest + KeyHistory.lifetime)
  var other = typist
  typist.now += KeyHistory.lifetime
  let batch = typist.history.batch(at: typist.now)
  #expect(batch == nil && typist.history.isEmpty)
  // Also keys that no field ever confirmed.
  var unread = Typist()
  unread.type("ab")
  let late = unread.history.batch(at: unread.now + KeyHistory.lifetime)
  #expect(late == nil && unread.history.isEmpty)
  // The next key finds out as well.
  other.now += KeyHistory.lifetime
  other.type("c")
  #expect(other.rest("abc").map(layouts) == ["??e"])
}

@Test func keyHistoryAsksWhatLiveWatchingAsks() {
  // Random typing, next to a simple model that asks its question at every key.
  struct Live: Equatable {
    var units: [UInt16], layouts: [KeyboardLayout?], active: KeyboardLayout
  }
  var seed: UInt64 = 0x1e37_79b9_7f4a_7c15
  func below(_ limit: Int) -> Int {
    seed ^= seed << 13
    seed ^= seed >> 7
    seed ^= seed << 17
    return Int((seed >> 11) % UInt64(limit))
  }
  let keys = (0..<UInt16(51)).filter { key in
    let units = [KeyboardLayout.english, .thai].map { table.unit(key, layout: $0) }
    return units[0] != 0 && units[1] != 0
  }
  var asked = 0
  for _ in 0..<400 {
    var history = KeyHistory(table: table, layout: .english)
    var now = ContinuousClock.now
    history.open()
    var live = Live(units: [], layouts: [], active: .english)
    var wanted: [Live] = []
    var typed = 0
    var late = 0
    // The first letters typed before the news of a switch, by their place. Once such a letter is
    // deleted nothing tells that it belonged to the new layout, so none is deleted here.
    var unsure: Set<Int> = []
    var isLateSeen = false
    func forget() {
      wanted = []
      unsure = []
      typed = 0
      live.layouts = live.layouts.map { _ in nil }
    }
    for _ in 0..<below(140) {
      now += .milliseconds(80)
      switch below(20) {
      case 0 where late == 0:
        live.active = live.active.opposite
        if typed > 0 { wanted.append(live) }
        // The news of the switch comes at once, or some letters later.
        late = below(4)
        isLateSeen = false
        if late == 0 { history.note(.layout(live.active), at: now) }
      case 1 where late == 0:
        history.note(.interruption, at: now)
        history.open()
        forget()
      case 2...4 where late == 0 && !unsure.contains(live.units.count):
        history.note(
          .key(KeyHistory.backspace, shift: false, capsLock: false, isRepeat: false), at: now)
        guard !live.units.isEmpty else {
          forget()
          continue
        }
        live.units.removeLast()
        live.layouts.removeLast()
        if typed == 0 {
          forget()
        } else {
          typed -= 1
          wanted.append(live)
        }
      case 5 where late == 0:
        now += KeyHistory.rest
        guard let batch = history.batch(at: now) else {
          #expect(wanted.isEmpty)
          continue
        }
        let field = String(decoding: live.units, as: UTF16.self)
        let replay = batch.replay(before: field, after: " after", mode: .suggest)
        let isUsable = history.settle(batch, replay)
        #expect(isUsable)
        let questions = replay.questions.map { question in
          Live(
            units: Array(question.text.utf16.dropLast(6)),
            layouts: Array((question.layouts ?? []).dropLast(6)), active: question.activeLayout)
        }
        #expect(questions == wanted)
        #expect(replay.questions.allSatisfy { $0.caret == $0.text.utf16.count - 6 })
        asked += questions.count
        wanted = []
        unsure = []
      default:
        let (key, shift) = (keys[below(keys.count)], below(6) == 0)
        let unit = table.unit(key, shift: shift, layout: live.active)
        let other = table.unit(key, shift: shift, layout: live.active.opposite)
        // A Space right behind a switch without news belongs to the old layout for all we know.
        guard unit != 0, other != 0, unit != other || late == 0 || isLateSeen else { continue }
        history.note(.key(key, shift: shift, capsLock: false, isRepeat: false), at: now)
        live.units.append(unit)
        live.layouts.append(live.active)
        typed += 1
        wanted.append(live)
        if late > 0 {
          if !isLateSeen { unsure.insert(live.units.count) }
          isLateSeen = true
          late -= 1
          if late == 0 { history.note(.layout(live.active), at: now) }
        }
      }
    }
  }
  #expect(asked > 5000, "\(asked)")
}

/// Invented sentences as somebody types them: words in the right layout, in the wrong one,
/// corrected with Backspace, and with a switch in the middle. No switch comes right before a Space,
/// because nothing shows the layout of a Space that was typed before the news.
private let sentences: [[(text: String, layout: KeyboardLayout, deleted: Int)]] = [
  [("พรุ่งนี้มี ", .thai, 0), ("ทำำะรืเ ", .thai, 0), ("ตอนบ่าย", .thai, 0)],
  [("please send the ", .english, 0), ("กนแีทำืะ ", .thai, 0), ("to me", .english, 0)],
  [("l;ylfu ", .english, 0), ("ครับ ", .thai, 3), ("ับ วันนี้ ", .thai, 0), ("meeting", .english, 0)],
  [
    ("run git statsu", .english, 2), ("us ", .english, 0), ("c]h;", .english, 0),
    ("ไปต่อ", .thai, 0),
  ],
  [("ไปซื้อของที่ ", .thai, 0), ("ทฟพาำะ", .thai, 0), (" กับเพื่อน", .thai, 3), ("ื่อน", .thai, 0)],
  [
    ("see you at ", .english, 0), ("ืนนื", .thai, 4), ("noon ", .english, 0), ("[hko ", .english, 0),
  ],
  [
    ("ช่วยเปิด ", .thai, 0), ("ดรสำ ", .thai, 0), ("readme ", .english, 0), ("oujsojvp ", .english, 0),
  ],
]

@Test(arguments: [2, 5, 9, 40], [false, true])
func keyHistoryAnswersLikeLiveWatching(restAfter keys: Int, isNewsLate: Bool) async throws {
  // One engine sees every key at once, the other gets the rebuilt questions at each rest. Its last
  // answer has to be the same.
  let (live, late) = (try #require(LayoutEngine.shipped()), try #require(LayoutEngine.shipped()))
  var (rests, offers, mixed) = (0, 0, 0)
  for mode in [DetectionMode.auto, .suggest] {
    for sentence in sentences {
      var typist = Typist()
      var (text, typed): ([UInt16], [KeyboardLayout]) = ([], [])
      var (sinceRest, active) = (0, KeyboardLayout.english)
      var answer: LayoutAnswer?
      await live.reset()
      await late.reset()
      func ask() async {
        answer = await live.analyze(
          LayoutQuestion(
            text: String(decoding: text, as: UTF16.self), layouts: typed, activeLayout: active,
            caret: text.count, mode: mode, app: "a", field: "f"))
        sinceRest += 1
      }
      for (index, part) in sentence.enumerated() {
        if part.layout != active {
          active = part.layout
          if !text.isEmpty { await ask() }
        }
        let steps =
          part.text.utf16.map { Optional($0) } + Array(repeating: nil, count: part.deleted)
        for (place, unit) in steps.enumerated() {
          if let unit {
            let isKnown = !isNewsLate || place > 1
            if isKnown { typist.history.note(.layout(active), at: typist.now) }
            typist.type(String(decoding: [unit], as: UTF16.self), active, isKnown: isKnown)
            (text, typed) = (text + [unit], typed + [active])
          } else {
            typist.delete()
            text.removeLast()
            typed.removeLast()
          }
          await ask()
          // No rest while the news of a switch is under way.
          let isEnd = index == sentence.count - 1 && place == steps.count - 1
          guard isEnd || sinceRest >= keys && (!isNewsLate || place > 1) else { continue }
          sinceRest = 0
          var rebuilt: LayoutAnswer?
          for question in typist.rest(String(decoding: text, as: UTF16.self), mode: mode) {
            rebuilt = await late.analyze(question)
          }
          #expect(rebuilt != nil && rebuilt == answer)
          rests += 1
          if answer?.corrections.isEmpty == false { offers += 1 }
          if Set(typed).count == 2 { mixed += 1 }
        }
      }
    }
  }
  // So that the sentences cannot stop saying anything without somebody noticing.
  #expect(rests >= 14 && offers >= 6 && mixed >= 8, "\(rests) rests, \(offers), \(mixed)")
}

@Test func keyHistoryLeavesNoTrace() throws {
  /// Thai letters in all the room of the history, also behind its end. Each key notes one, because
  /// it notes what the key types in both layouts.
  func leftovers(_ history: KeyHistory) -> Int {
    func count<Element>(_ array: [Element]) -> Int {
      array.withUnsafeBufferPointer { buffer in
        guard let start = buffer.baseAddress else { return 0 }
        let size = array.capacity * MemoryLayout<Element>.stride
        return UnsafeRawBufferPointer(start: start, count: size).bindMemory(to: UInt16.self)
          .count { (0x0E01...0x0E5B).contains($0) }
      }
    }
    return count(history.settled) + count(history.steps)
  }
  var typist = Typist()
  typist.type("l;ylfu gikgvk")
  let first = typist.history.batch(at: typist.now + KeyHistory.rest)
  let batch = try #require(first)
  let replay = batch.replay(before: "l;ylfu gikgvk", mode: .suggest)
  let question = try #require(replay.questions.last)
  // Nobody can write it down by accident: printing a value shows its name only.
  for value in [typist.history, batch, replay, question] as [Any] {
    var dumped = ""
    dump(value, to: &dumped)
    let shown = [String(describing: value), String(reflecting: value), dumped, "\(value)"]
    #expect(shown.allSatisfy { !$0.contains("108") && !$0.contains("gik") && $0.count < 40 })
    #expect(!(value is any Encodable))
  }
  // Settled letters, deleted ones, and more than there is room for: nothing stays behind.
  _ = typist.rest("l;ylfu gikgvk")
  typist.type("more")
  typist.delete(2)
  #expect(leftovers(typist.history) > 12)
  typist.history.forget()
  #expect(leftovers(typist.history) == 0)
  typist.type(String(repeating: "word ", count: 250))
  #expect(leftovers(typist.history) > 500)
  typist.press(36)
  #expect(leftovers(typist.history) == 0 && typist.history.count == 0 && typist.history.due == nil)
  // The file has no way to a disk, a log or the network, because it imports nothing.
  let source = try String(
    contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../Sources/TypingAssistantCore/KeyHistory.swift"), encoding: .utf8)
  let code = source.split(separator: "\n").filter {
    !$0.drop { $0 == " " }.hasPrefix("//")
  }.joined(separator: "\n")
  let ways = [
    "import ", "print(", "dump(", "fatalError(", "precondition", "assert", "Logger", "Diagnostic",
    "UserDefaults", "FileManager", "write(", "Pasteboard", "Task", "static var",
  ]
  for way in ways { #expect(!code.contains(way), "KeyHistory.swift contains \(way)") }
}

@Test @MainActor func inputMonitorNotesKeysOnlyWithATableAndNeverInSecureInput() throws {
  final class Flag: @unchecked Sendable { var isOn = false }
  let secure = Flag()
  let monitor = InputMonitor(
    secureInputEnabled: { secure.isOn }, isOwnAppFrontmost: { false }, keyTable: table)
  let off = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  monitor.note(.layout(.english))
  // Another program posted it unless its sender is 0, as for a real key.
  func press(
    _ key: CGKeyCode, _ flags: CGEventFlags = [], mark: Int64 = 0, sender: Int64 = 0
  ) {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true)!
    event.flags = flags
    event.setIntegerValueField(.eventSourceUserData, value: mark)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: sender)
    _ = monitor.handle(.keyDown, event)
    _ = off.handle(.keyDown, event)
  }
  func count() -> Int? { monitor.keyHistory.withLock { $0?.count } }
  func typeThree() { for key in [4, 14, 37] as [CGKeyCode] { press(key) } }
  func open() { monitor.keyHistory.withLock { $0?.open() } }

  typeThree()
  #expect(count() == 0, "nobody has opened a field yet")
  open()
  typeThree()
  #expect(count() == 3)
  press(51)
  #expect(count() == 2)
  press(4, .maskShift)
  #expect(count() == 3)
  let letter = monitor.keyHistory.withLock { history -> String? in
    let batch = history?.batch(at: .now + .seconds(1))
    return batch?.replay(before: "heH", mode: .suggest).questions.last.map(layouts)
  }
  #expect(letter == "eee")
  let scroll = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
  _ = monitor.handle(.scrollWheel, scroll)
  #expect(count() == 3)
  // A program can post a whole word as one key, here the key of the letter A.
  let word = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  word.keyboardSetUnicodeString(stringLength: 4, unicodeString: Array("visa".utf16))
  word.setIntegerValueField(.eventSourceUnixProcessID, value: 0)

  // Paste, Return, Tab, an arrow, Escape, other ways to delete, a Globe shortcut, a posted word, a
  // posted letter, keys that Pim sends, a click, Pause, a tap that was off, another app.
  let click = try #require(
    CGEvent(
      mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
      mouseButton: .left))
  let ends: [() throws -> Void] = [
    { press(9, .maskCommand) }, { press(36) }, { press(48) }, { press(123) },
    { press(53) }, { press(51, .maskAlternate) }, { press(51, .maskShift) },
    { press(4, .maskSecondaryFn) }, { _ = monitor.handle(.keyDown, word) },
    { press(4, sender: 4242) }, { press(51, mark: KeyboardReplacement.eventMarker) },
    { _ = monitor.handle(.leftMouseDown, click) },
    {
      monitor.paused = true
      monitor.paused = false
    },
    { _ = monitor.handle(.tapDisabledByTimeout, click) },
    { monitor.activateApp(enabled: true, bundle: "another.app") },
    // Return belongs to a screen capture.
    {
      monitor.awaitsRegion = true
      press(36)
      monitor.awaitsRegion = false
    },
  ]
  monitor.note(.interruption)
  for (index, end) in ends.enumerated() {
    open()
    typeThree()
    #expect(count() == 3, "before \(index)")
    try end()
    #expect(count() == 0, "after \(index)")
    // The field is closed until somebody has looked at it.
    typeThree()
    #expect(count() == 0, "closed after \(index)")
  }

  open()
  typeThree()
  #expect(count() == 3)
  secure.isOn = true
  press(4)
  #expect(count() == 0)
  typeThree()
  press(51)
  #expect(count() == 0)
  #expect(off.keyHistory.withLock { $0 == nil })
}
