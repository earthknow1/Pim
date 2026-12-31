import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

// Random orders of what the user, the app, another app and macOS can do while Pim changes text.
// A normal run takes a few fixed seeds. For more, or to see one of them:
//
//   PIM_TEXT_SEEDS=1-20000 swift test --filter RandomText
//   PIM_TEXT_SEEDS=4711 swift test --filter RandomText
//
// PIM_TEXT_VERBOSE=1 prints what happened in each of them.
// PIM_TEXT_OUT=<path> also writes how each seed ended, one line for each, to <path>.orders.txt and
// <path>.writers.txt. scripts/compare-worlds.py tells which seeds end in another way after a change.

extension TextScenario {
  /// The same seed always gives the same scenario.
  init(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    self.init()
    self.seed = seed
    habits = AppHabits(from: &random)
    keyboard = random.chance(75) ? .english : .thai
    clipboard = random.pick(ClipboardEntry.allCases)
    slowMain = random.pick(weighted: [(0, 6), (1, 2), (4, 1)])
    answersInPlace = random.chance(70)
    answer = random.pick([
      "ดีมาก", "Fine.", "A longer answer that needs more than one piece 😀", "ก่ำ\nok",
    ])

    let words =
      keyboard == .english
      ? ["wmp", "l;ylfu", "8iy[", "l;ylfu8iy[", "wmp l;ylfu", "wmp wmp", "0ew"]
      : ["้ำสสน", "ะำหะ", "้ำสสน ้ำสสน"]
    // Only a terminal with highlighted output can offer several lines that must stay one.
    let isOutput = habits.way == .prompt && random.chance(40)
    let word = isOutput && random.chance(40) ? "wmp\nwmp" : random.pick(words)
    let before = random.pick(weighted: [
      ("", 3), ("I said ", 3), ("ก่อน ", 2), ("😀 ", 1), ("👩‍👩‍👧 ", 1), ("one\n", 1), ("one\r\n", 1),
      ("wmp ", 1), ("น้ำ", 1),
    ])
    let after = random.pick(weighted: [("", 6), (" tail", 2), ("\nnext", 1), (" wmp", 1), ("😀", 1)])
    // A terminal without a cursor repairs only what was typed in front of Pim.
    let isTyped = habits.way == .prompt ? !isOutput : random.chance(35)
    text = before + (isTyped ? "" : word) + (habits.way == .prompt ? "" : after)
    let place = NSRange(
      location: before.utf16.count, length: isTyped ? 0 : word.utf16.count)
    let isBlind = !habits.way.showsText
    let isSelected = !isTyped && (isBlind ? random.chance(85) : random.chance(40))
    selection = isSelected ? place : NSRange(location: NSMaxRange(place), length: 0)

    automatic = isTyped && random.chance(35)
    if isTyped {
      steps.append(.init(wait: 1, event: .type(word)))
      if automatic {
        steps.append(.init(wait: random.pick([0, 1]), event: .type(" ")))
        if random.chance(80) { steps.append(.init(wait: 1, event: .pause)) }
      }
    }
    let canRewrite = isSelected && habits.way != .prompt
    let presses = random.pick(weighted: [(1, 3), (2, 5), (3, 3), (4, 1)])
    for press in 0..<presses {
      // The wait decides if the main queue has run since the step before.
      let wait = random.pick(weighted: [(0, 3), (1, 5), (30, 1), (90, 1)])
      let action: ShortcutAction =
        press == 0
        ? canRewrite && random.chance(25) ? .rewrite : .layout
        : random.pick(weighted: [(.undo, 5), (.layout, 4), (.rewrite, canRewrite ? 1 : 0)])
      if random.chance(8) { steps.append(.init(wait: 1, event: .holdModifiers)) }
      steps.append(.init(wait: wait, event: .press(action)))
      if steps.contains(where: { $0.event == .holdModifiers }), random.chance(70) {
        steps.append(.init(wait: Int.random(in: 1...30, using: &random), event: .releaseModifiers))
      }
      for _ in 0..<random.pick(weighted: [(0, 5), (1, 6), (2, 4), (3, 2), (5, 1)]) {
        steps.append(Self.disturbance(&random))
      }
      if action == .rewrite, random.chance(60) {
        steps.append(.init(wait: 1, event: .pressReplace))
      }
    }
  }

  /// All writers of Pim together: the commands, the suggestion line and voice.
  init(everyWriter seed: UInt64) {
    var random = SeededRandom(seed: seed)
    self.init()
    self.seed = seed
    habits = AppHabits(from: &random)
    // The line writes only where an app takes a range, and voice needs a caret that it can see.
    habits.way = random.pick(weighted: [(.range, 12), (.selectedText, 4), (.keys, 2), (.hidden, 1)])
    keyboard = random.chance(60) ? .english : .thai
    clipboard = random.pick(ClipboardEntry.allCases)
    others = OtherWriters(
      line: random.pick(weighted: [(.suggest, 7), (.auto, 2), (nil, 1)]),
      secondWay: random.pick(weighted: [(.hidden, 3), (.range, 1), (.blind, 1)]))
    text = random.pick(weighted: [
      ("", 3), ("I said ", 3), ("ก่อน ", 2), ("one\n", 1), ("พรุ่งนี้มี ", 3),
    ])
    selection = NSRange(location: text.utf16.count, length: 0)
    for _ in 0..<random.pick(weighted: [(1, 2), (2, 4), (3, 3)]) {
      if random.chance(70) { steps += returns }
      let kind = random.pick(weighted: [(Kind.typed, 11), (.spoken, 6), (.selected, 3)])
      let isSpoken = kind == .spoken
      switch kind {
      case .typed: steps += Self.typing(&random)
      case .spoken: steps += Self.dictation(&random)
      case .selected:
        // Mostly in a field that shows nothing, so Pim needs Copy and Paste.
        steps += [.appMovesFocus, .select(from: 54, to: 100)].map {
          TextStep(wait: Self.whenDone, event: $0)
        }
      }
      for press in 0..<random.pick(weighted: [(0, 1), (1, 3), (2, 5), (3, 2)]) {
        let undoes = isSpoken || press > 0
        let event: TextEvent = random.pick(weighted: [
          (.press(.undo), undoes ? 7 : 1), (.press(.layout), undoes ? 2 : 6),
          (.clickLine, undoes ? 1 : 3),
        ])
        // At 0 the line has not looked at the field since the last key.
        if random.chance(4) { steps.append(.init(wait: Self.whenDone, event: .offerRunsOut)) }
        steps.append(.init(wait: Self.pace(&random, atOnce: 2), event: event))
        if random.chance(20) {
          let wait = Int.random(in: 0...40, using: &random)
          steps.append(.init(wait: wait, event: .pressWhileBusy))
        }
        if random.chance(25) { steps.append(Self.disturbance(&random)) }
      }
    }
  }

  private enum Kind { case typed, spoken, selected }

  /// Mostly after everything before has ended, and now and then in the middle of it.
  private static func pace(_ random: inout SeededRandom, atOnce: Int = 1) -> Int {
    random.pick(weighted: [(0, atOnce), (8, 1), (40, 1), (whenDone, 8)])
  }
  private static let whenDone = 2_000

  /// The way back to the field after what happened so far.
  private var returns: [TextStep] {
    let ways: [([TextEvent], TextEvent)] = [
      ([.switchApp, .anotherAppComesForward], .switchBack),
      ([.openPanel, .panelComesForward], .closePanel),
      ([.appMovesFocus, .closes], .appReturnsFocus), ([.holdModifiers], .releaseModifiers),
    ]
    return ways.compactMap { leaves, back in
      let last = steps.last { leaves.contains($0.event) || $0.event == back }
      return last.map { $0.event != back } == true
        ? TextStep(wait: Self.whenDone, event: back) : nil
    }
  }

  /// Words with the wrong layout on, or with the right one, up to a rest or without one.
  private static func typing(_ random: inout SeededRandom) -> [TextStep] {
    var steps: [TextStep] = []
    for _ in 0..<random.pick(weighted: [(1, 4), (2, 3)]) {
      let word = random.pick(["l;ylfu", "8iy[", "meeting", "hello", "wmp", "l;ylfu8iy["])
      let letters = word + (random.chance(70) ? " " : "")
      steps.append(.init(wait: pace(&random), event: .keys(letters)))
      if random.chance(10) { steps.append(disturbance(&random)) }
    }
    if random.chance(85) { steps.append(.init(wait: whenDone, event: .rest)) }
    return steps
  }

  /// A dictation in some steps, now and then with an edit in the middle.
  private static func dictation(_ random: inout SeededRandom) -> [TextStep] {
    var steps = [TextStep(wait: pace(&random), event: .dictate)]
    for part in 0..<random.pick(weighted: [(1, 2), (2, 4), (3, 3)]) {
      let words = random.pick(["สวัสดี", " meeting 10:30", " wmp", "ครับ", " 😀 ok"])
      let wait = part == 0 ? 1 : pace(&random)
      steps.append(.init(wait: wait, event: .hear(words, isLast: false)))
      if random.chance(20) { steps.append(disturbance(&random)) }
    }
    if random.chance(30) { steps.append(.init(wait: 0, event: .stopDictating)) }
    let last = random.pick(weighted: [(TextEvent.hear("", isLast: true), 8), (.cancelDictation, 1)])
    if random.chance(95) { steps.append(.init(wait: pace(&random), event: last)) }
    return steps
  }

  private static func disturbance(_ random: inout SeededRandom) -> TextStep {
    let wait = random.pick(weighted: [
      (0, 3), (Int.random(in: 1...6, using: &random), 4),
      (Int.random(in: 6...25, using: &random), 5),
      (Int.random(in: 25...90, using: &random), 3), (Int.random(in: 90...250, using: &random), 1),
    ])
    let event: TextEvent = random.pick(weighted: [
      (.type(random.pick(["x", "ก", " ", "่", "ab", "😀"])), 9), (.backspace, 4), (.arrowLeft, 3),
      (.click(Int.random(in: 0...100, using: &random)), 3),
      (
        .select(
          from: Int.random(in: 0...100, using: &random), to: Int.random(in: 0...100, using: &random)
        ),
        3
      ),
      (.selectAgain, 3), (.copy, 4), (.scroll, 3), (.switchApp, 4), (.switchBack, 5),
      (.openPanel, 3), (.closePanel, 3),
      (.appInserts(random.pick(["!", "\n", "ค่ะ "]), atStart: random.chance(50)), 5),
      (.appClears, 1), (.appMovesFocus, 3), (.appReturnsFocus, 3), (.turnsIntoPassword, 3),
      (.closes, 1), (.swapsNode, 2), (.missesAnswers(random.pick([1, 2, 5, 20])), 4),
      (.answersInputLate(random.pick([1, 3])), 2), (.freezes(random.pick([5, 20, 60, 400])), 4),
      (.anotherAppComesForward, 2), (.panelComesForward, 2),
      (.otherCopy(random.pick(ClipboardEntry.allCases)), 7), (.poll, 4), (.minutePasses, 1),
      (.pause, 1),
    ])
    return TextStep(wait: wait, event: event)
  }
}

extension AppHabits {
  /// Mostly an app that does everything right, with one or two habits of its own.
  fileprivate init(from random: inout SeededRandom) {
    self.init()
    way = random.pick(weighted: [
      (.range, 4), (.selectedText, 5), (.keys, 5), (.arrowKeys, 2), (.hidden, 4), (.blind, 2),
      (.prompt, 4), (.terminal, 1),
    ])
    publishesAfter = random.pick(weighted: [(0, 6), (1, 2), (4, 2), (12, 1), (60, 1)])
    handlesAfter = random.pick(weighted: [(0, 6), (1, 2), (4, 2), (15, 1)])
    notifiesAfter = random.pick(weighted: [(0, 5), (3, 2), (nil, 2)])
    copiesInTwoSteps = random.chance(25)
    copiesLine = random.chance(20)
    hidesSecureInput = random.chance(30)
    for _ in 0..<random.pick(weighted: [(0, 5), (1, 4), (2, 2)]) {
      switch Int.random(in: 0..<7, using: &random) {
      case 0, 1: reply = random.pick(Reply.allCases)
      case 2: units = random.pick(Units.allCases)
      case 3: count = random.pick(Count.allCases)
      case 4: keepsResultSelected = true
      case 5: if random.chance(50) { usesNoBreakSpace = true } else { addsLineBreak = true }
      default: arrowsSplitClusters = true
      }
    }
  }

  /// Every habit alone put back to the one of a well-behaved app.
  fileprivate var simpler: [Self] {
    let plain = Self(way: way)
    let parts: [(inout Self) -> Void] = [
      { $0.reply = plain.reply }, { $0.units = plain.units }, { $0.count = plain.count },
      { $0.publishesAfter = 0 }, { $0.handlesAfter = 0 }, { $0.notifiesAfter = 0 },
      { $0.keepsResultSelected = false }, { $0.usesNoBreakSpace = false },
      { $0.addsLineBreak = false }, { $0.arrowsSplitClusters = false },
      { $0.copiesInTwoSteps = false }, { $0.copiesLine = false }, { $0.hidesSecureInput = false },
    ]
    return ([{ $0 = plain }] + parts).map { change in
      var copy = self
      change(&copy)
      return copy
    }.filter { $0 != self }
  }
}

extension TextScenario {
  /// Everything that is one step simpler than this one, the biggest steps first.
  fileprivate var simpler: [Self] {
    var result: [Self] = []
    func add(_ change: (inout Self) -> Void) {
      var copy = self
      change(&copy)
      result.append(copy)
    }
    for size in [4, 2, 1] where size <= steps.count {
      for start in 0...(steps.count - size) {
        add { $0.steps.removeSubrange(start..<start + size) }
      }
    }
    for habits in habits.simpler { add { $0.habits = habits } }
    if slowMain > 0 { add { $0.slowMain = 0 } }
    if clipboard != .plain { add { $0.clipboard = .plain } }
    if automatic { add { $0.automatic = false } }
    if others?.line != nil { add { $0.others?.line = nil } }
    for index in steps.indices where steps[index].wait > 1 {
      for wait in [1, steps[index].wait / 2, steps[index].wait - 1] where wait != steps[index].wait
      {
        add { $0.steps[index].wait = wait }
      }
    }
    return result
  }
}

@MainActor struct RandomTextRun {
  struct Failure {
    let scenario: TextScenario
    let fault: TextWorld.Fault
    let log: [String]
  }

  private(set) var sequences = 0
  private(set) var races = 0
  private(set) var overlaps = 0
  private(set) var knownLimits: [String: Int] = [:]
  private(set) var outcomes: [String: Int] = [:]
  private(set) var longest = Duration.zero
  private(set) var failures: [Failure] = []
  private(set) var endings: [UInt64: String] = [:]

  private mutating func add(_ world: TextWorld) {
    sequences += 1
    endings[world.scenario.seed] = world.ending
    races += world.races
    overlaps += world.overlaps
    knownLimits.merge(world.knownLimits, uniquingKeysWith: +)
    outcomes.merge(world.outcomes, uniquingKeysWith: +)
    longest = max(longest, world.longest)
    if let fault = world.faults.first {
      failures.append(Failure(scenario: world.scenario, fault: fault, log: world.log))
    }
  }

  /// Nearly all of the time is waiting, so many scenarios share the main thread.
  static func run(_ scenarios: some Sequence<TextScenario>, width: Int, stopAfter: Int = .max) async
    -> Self
  {
    let pool = Pool(scenarios, stopAfter: stopAfter)
    let workers = (0..<width).map { _ in Task { @MainActor in await pool.work() } }
    for worker in workers { await worker.value }
    return pool.result
  }

  @MainActor private final class Pool {
    var result = RandomTextRun()
    private var scenarios: AnyIterator<TextScenario>
    private let stopAfter: Int
    private let isVerbose = ProcessInfo.processInfo.environment["PIM_TEXT_VERBOSE"] != nil

    init(_ scenarios: some Sequence<TextScenario>, stopAfter: Int) {
      self.scenarios = AnyIterator(scenarios.makeIterator())
      self.stopAfter = stopAfter
    }

    func work() async {
      while result.failures.count < stopAfter, let scenario = scenarios.next() {
        let world = TextWorld(scenario, isVerbose: isVerbose)
        await world.run()
        if isVerbose { print("\(scenario)\n\(world.log.joined(separator: "\n"))\n") }
        result.add(world)
      }
    }
  }

  /// The shortest scenario that still breaks the same rule.
  static func shrink(_ failure: Failure) async -> Failure {
    var shortest = failure
    let end = ContinuousClock.now.advanced(by: .seconds(40))
    while ContinuousClock.now < end {
      let tries = await run(shortest.scenario.simpler, width: 60)
      let same = tries.failures.filter { $0.fault.rule == failure.fault.rule }
      guard
        let next = same.min(by: { $0.scenario.weight < $1.scenario.weight }),
        next.scenario.weight < shortest.scenario.weight
      else { break }
      shortest = next
    }
    return shortest
  }
}

extension TextScenario {
  fileprivate var weight: Int {
    steps.count * 1_000 + habits.difference.count * 10 + slowMain * 10
      + (clipboard == .plain ? 0 : 10) + (automatic ? 10 : 0) + steps.reduce(0) { $0 + $1.wait }
  }
}

@Suite(.serialized) @MainActor struct RandomTextTests {
  /// Seeds that end within half a second. The first ones have each found a fault that was put
  /// into the app on purpose.
  private static let quickSeeds: [UInt64] = [
    20405, 20413, 20434, 20458, 20464, 20472, 20473, 20613, 20622, 20768, 20778, 20854,
    20957, 20989, 21103, 21286, 21384, 22204, 22550, 22619, 24094, 25505, 26446, 27901,
    20401, 20522, 20607, 20720, 20807, 20894, 20979, 21063, 21164, 21244, 21326, 21422,
    21517, 21589, 21691, 21775, 21862, 21964, 22045, 22140, 22235, 22325, 22420, 22523,
    22632, 22698, 22799, 22878, 22968, 23051, 23135, 23221, 23320, 23405, 23505, 23602,
    23699, 23795, 23898, 23995, 24091, 24230, 24329, 24429, 24522, 24616, 24731, 24822,
    24911, 25010, 25112, 25216, 25325, 25425, 25515, 25626, 25733, 25823, 25933, 26003,
    26086, 26176, 26261, 26368, 26468, 26576, 26674, 26773, 26854, 26962, 27054, 27183,
    27287, 27382, 27468, 27565, 27655, 27770, 27887, 27985, 28085, 28199, 28287, 28399,
    28526, 28627, 28735, 28851, 28973, 29071, 29201, 29314, 29434, 29539, 29660, 29781,
  ]

  /// Seeds with every writer. Together they end in each way that the first 1,200 seeds end in.
  private static let everyWriterSeeds: [UInt64] = [
    5, 17, 86, 136, 164, 201, 227, 311, 320, 340, 395, 409, 411, 427, 429, 546, 553, 554, 641,
    755, 932, 949, 986, 987,
  ]

  private static let seeds: ClosedRange<UInt64>? = {
    let parts = ProcessInfo.processInfo.environment["PIM_TEXT_SEEDS"]?.split(separator: "-")
      .compactMap { UInt64($0) }
    guard let parts, let first = parts.first, let last = parts.last, first <= last else {
      return nil
    }
    return first...last
  }()

  @Test func everyOrderKeepsTheText() async {
    await check("orders", Self.quickSeeds) { TextScenario(seed: $0) }
  }

  @Test func everyWriterKeepsTheText() async {
    await check("writers", Self.everyWriterSeeds) { TextScenario(everyWriter: $0) }
  }

  private func check(
    _ name: String, _ quickSeeds: [UInt64], _ scenario: @escaping (UInt64) -> TextScenario
  ) async {
    let seeds = Self.seeds.map { Array($0) } ?? quickSeeds
    let started = ContinuousClock.now
    let width = ProcessInfo.processInfo.environment["PIM_TEXT_WIDTH"].flatMap { Int($0) } ?? 200
    let result = await RandomTextRun.run(
      seeds.lazy.map { scenario($0) }, width: width, stopAfter: 40)
    if Self.seeds != nil {
      print(
        "\(result.sequences) sequences in \(started.duration(to: .now)), races \(result.races), writers at once \(result.overlaps), longest command \(result.longest)"
      )
      for (name, count) in result.knownLimits.sorted(by: { $0.key < $1.key }) {
        print("  known limit, \(name): \(count)")
      }
      for (name, count) in result.outcomes.sorted(by: { $0.key < $1.key }) {
        print("  \(name): \(count)")
      }
    }
    if let path = ProcessInfo.processInfo.environment["PIM_TEXT_OUT"] {
      let lines = result.endings.sorted { $0.key < $1.key }.map { $0.value + "\n" }
      #expect(throws: Never.self) {
        try lines.joined().write(toFile: "\(path).\(name).txt", atomically: true, encoding: .utf8)
      }
    }
    // One shortest example of each kind is enough to read.
    var kinds: [String: RandomTextRun.Failure] = [:]
    for failure in result.failures {
      Issue.record("\(failure.fault.rule) \(failure.fault.text), seed \(failure.scenario.seed)")
      kinds[failure.fault.rule] = kinds[failure.fault.rule] ?? failure
    }
    guard ProcessInfo.processInfo.environment["PIM_TEXT_NO_SHRINK"] == nil else { return }
    let shrinking = kinds.values.map { failure in
      Task { @MainActor in await RandomTextRun.shrink(failure) }
    }
    for task in shrinking {
      let shortest = await task.value
      Issue.record(
        """
        shortest: \(shortest.fault.rule) \(shortest.fault.text)
        \(shortest.scenario)
        What happened:
        \(shortest.log.map { "  \($0)" }.joined(separator: "\n"))
        """)
    }
  }
}

/// Orders that the random test has found, written down one by one.
@Suite(.serialized) @MainActor struct FoundTextOrderTests {
  private enum Way: CaseIterable { case selectedText, keys }

  private func fixture(_ text: String, _ way: Way) -> (TestField, CommandController) {
    let (field, commands) = commandFixture(text)
    switch way {
    case .keys: field.useKeyboardTransport()
    case .selectedText:
      field.axSetter = .init(
        kind: .selectedText, isFront: { [unowned field] in !field.keyboardIsElsewhere },
        write: { [unowned field] _, text in
          field.insert(text)
          return (.success, true)
        })
    }
    return (field, commands)
  }

  private enum AfterMiss: CaseIterable {
    case sameField, differentField, otherSelection, editedWord, longerText, password, silent
    case lengthChangedDuringRead, pendingKey, keyboardElsewhere, unavailableCount
  }

  @Test(arguments: Way.allCases, AfterMiss.allCases)
  private func onlyAnOwnedSelectionIsRestoredAfterAMissedReply(way: Way, after: AfterMiss) async {
    let (field, commands) = fixture("I said wmp", way)
    let word = NSRange(location: 7, length: 3)
    let caret = NSRange(location: 10, length: 0)
    let other = NSRange(location: 2, length: 4)
    var requests: [NSRange] = []
    var keyPosts = 0
    var interrupted = false
    field.exposesCount = after != .unavailableCount
    field.keyboardEvents = { _ in
      keyPosts += 1
      return false
    }
    field.setSelection = { [unowned field, unowned commands] range in
      requests.append(range)
      field.view.setSelectedRange(range)
      guard range == word else { return }
      field.exposesContext = false
      field.afterContextRead = { [unowned field, unowned commands] in
        field.afterContextRead = {}
        field.exposesContext = after != .silent
        switch after {
        case .differentField: field.origin = UUID()
        case .otherSelection: field.view.setSelectedRange(other)
        case .editedWord, .longerText:
          field.view.string = after == .editedWord ? "I said cat" : "I said wmp!"
          field.view.setSelectedRange(word)
        case .password: field.protected = true
        case .lengthChangedDuringRead, .pendingKey, .keyboardElsewhere:
          field.afterRead = { [unowned field, unowned commands] _ in
            field.afterRead = nil
            interrupted = true
            if after == .pendingKey {
              commands.pendingTypingUnits = { 1 }
            } else if after == .keyboardElsewhere {
              field.keyboardIsElsewhere = true
            } else {
              field.view.string = "I said wmp!"
              field.view.setSelectedRange(word)
            }
          }
        case .sameField, .silent, .unavailableCount: break
        }
      }
    }
    let status = await commands.perform(.layout, settings: .init())
    #expect(status != .replaced && keyPosts == 0)
    if after == .sameField || after == .otherSelection { #expect(status != .selectionLeft) }
    if after == .silent { #expect(status == .selectionLeft) }
    let expected =
      switch after {
      case .editedWord: "I said cat"
      case .longerText, .lengthChangedDuringRead: "I said wmp!"
      default: "I said wmp"
      }
    #expect(
      interrupted == [.lengthChangedDuringRead, .pendingKey, .keyboardElsewhere].contains(after))
    #expect(field.view.string == expected)
    if after == .sameField {
      #expect(requests == [word, caret])
      #expect(field.view.selectedRange() == caret)
      field.insert("x")
      #expect(field.view.string == "I said wmpx")
    } else {
      #expect(requests == [word])
      #expect(field.view.selectedRange() == (after == .otherSelection ? other : word))
    }
  }

  /// The selection answer is good. The count or source text that follows it disappears.
  @Test(arguments: Way.allCases, ["count", "text"])
  private func losingAReadAfterSelectionWarnsBeforeTyping(way: Way, loss: String) async {
    let (field, commands) = fixture("I said wmp", way)
    let word = NSRange(location: 7, length: 3)
    field.setSelection = { [unowned field] range in
      field.view.setSelectedRange(range)
      guard range == word else { return }
      if loss == "text" { field.canReadRange = false } else { field.exposesCount = false }
    }
    #expect(await commands.perform(.layout, settings: .init()) == .selectionLeft)
    #expect(field.view.string == "I said wmp" && field.view.selectedRange() == word)
    field.setSelection = nil
    field.exposesCount = true
    field.canReadRange = true
    field.view.setSelectedRange(word.endCaret)
    field.insert("x")
    #expect(field.view.string == "I said wmpx")
  }

  /// Both the selection and the source were reported. The very next context goes missing.
  @Test(arguments: Way.allCases)
  private func aMissingConfirmationAfterTheSourceReadStillWarns(way: Way) async {
    let (field, commands) = fixture("I said wmp", way)
    let word = NSRange(location: 7, length: 3)
    field.afterRead = { [unowned field] range in
      guard range == word, field.view.selectedRange() == word else { return }
      field.afterRead = nil
      field.exposesContext = false
    }
    #expect(await commands.perform(.layout, settings: .init()) == .selectionLeft)
    #expect(field.view.string == "I said wmp" && field.view.selectedRange() == word)
    #expect(!commands.hasUndo)
  }

  /// The old caret arrives first. The requested range appears just as the field stops answering.
  @Test func theSecondSelectionReadCanAlsoGoMissing() async {
    let (field, commands) = fixture("I said wmp", .keys)
    let word = NSRange(location: 7, length: 3)
    field.setSelection = { [unowned field] range in
      field.afterContextRead = { [unowned field] in
        field.afterContextRead = {}
        field.view.setSelectedRange(range)
        field.exposesContext = false
      }
    }
    #expect(await commands.perform(.layout, settings: .init()) == .selectionLeft)
    #expect(field.view.string == "I said wmp" && field.view.selectedRange() == word)
  }

  /// The app misses one answer right after Pim has selected the word. Pim changes nothing then, and
  /// the next letter of the user must not replace the word either.
  @Test(arguments: Way.allCases) private func aMissedAnswerLeavesNoSelectionBehind(way: Way) async {
    let (field, commands) = fixture("I said wmp", way)
    field.setSelection = { [unowned field] range in
      field.view.setSelectedRange(range)
      guard range.length > 0 else { return }
      // `AccessibilityText` forgets the field when the app does not answer.
      field.exposesContext = false
      field.origin = UUID()
    }
    field.afterContextRead = { [unowned field] in field.exposesContext = true }
    let status = await commands.perform(.layout, settings: .init())
    // The word stays selected here, so at least the person has to hear about it.
    #expect(status == .selectionLeft)
    #expect(field.view.string == "I said wmp")
    withKnownIssue("Pim takes a missed answer for another field and leaves the word selected") {
      #expect(field.view.selectedRange() == NSRange(location: 10, length: 0))
    }
  }

  /// Pim repairs the start of a word, the user goes on with a vowel above or below the last letter
  /// and wants the old text back. A text view selects the letter only together with its mark.
  @Test(arguments: Way.allCases, ["\u{0E39}", "\u{0E33}"])
  private func undoLeavesNoSelectionBehindInFrontOfAMark(way: Way, mark: String) async throws {
    let (field, commands) = fixture("I said 8i", way)
    try #require(await commands.perform(.layout, settings: .init()) == .replaced)
    try #require(field.view.string == "I said \u{0E04}\u{0E23}")
    field.insert(mark)
    commands.manualInput(mark)
    let status = await commands.undo()
    #expect(status != .undone || field.view.string == "I said 8i\(mark)")
    #expect(status == .undone || field.view.string == "I said \u{0E04}\u{0E23}\(mark)")
    #expect(field.view.selectedRange() == NSRange(location: 10, length: 0))
  }

  /// The selection starts with a line break and the app takes only keys. The second press of the
  /// repair key brings back the old text, and the two lines must stay two lines.
  @Test(arguments: Way.allCases) private func theRepeatKeyKeepsTheFirstLineBreak(way: Way)
    async
    throws
  {
    let (field, commands) = fixture("one\nwmp", way)
    field.view.setSelectedRange(NSRange(location: 3, length: 4))
    try #require(await commands.perform(.layout, settings: .init()) == .replaced)
    try #require(field.view.string == "one\n\u{0E44}\u{0E17}\u{0E22}")
    #expect(await commands.perform(.layout, settings: .init()) == .undone)
    #expect(field.view.string == "one\nwmp")
  }

  /// A mark at the start of a line belongs to the break before it. ⇧← takes both, more than Pim
  /// asked for. The same happens with a space after a picture, which an app gives no text for.
  @Test(arguments: ["\n", "\r\n", "\u{FFFC} "]) func aMarkBehindALineBreakLeavesNoSelectionBehind(
    lineBreak: String
  ) async {
    let word = "\u{0E49}\u{0E33}\u{0E2A}\u{0E2A}\u{0E19}"
    let (field, commands) = fixture("one" + lineBreak + word, .keys)
    field.keyboardID = KeyboardLayout.thai.rawValue
    field.rejectsSelect = true
    if lineBreak.hasPrefix("\u{FFFC}") { field.mayRead = { !NSLocationInRange(3, $0) } }
    let status = await commands.perform(.layout, settings: .init())
    #expect(field.view.string == "one" + lineBreak + (status == .replaced ? "hello" : word))
    #expect(field.view.selectedRange().length == 0)
  }

  /// An app that hides its insertion point moves the focus by itself, just before or after the
  /// shortcut. The letters that Retype deletes stand in the field from before.
  @Test(arguments: [false, true]) func retypeStaysInTheFieldOfTheTyping(movesFirst: Bool) async {
    var scenario = TextScenario()
    scenario.habits = AppHabits(way: .blind)
    let moves = TextStep(wait: movesFirst ? 1 : 0, event: .appMovesFocus)
    let press = TextStep(wait: movesFirst ? 0 : 1, event: .press(.layout))
    scenario.steps =
      [TextStep(wait: 1, event: .type(" 8iy["))] + (movesFirst ? [moves, press] : [press, moves])
    let world = TextWorld(scenario)
    await world.run()
    #expect(world.second.string == "second l;ylfu")
  }

  /// The app reports each ⇧← a little late: the notice of the first one arrives when Pim has sent
  /// the second. All of them are Pim's own.
  @Test func aLateNoticeOfOneStepDoesNotStopTheNext() async throws {
    let (field, commands) = commandFixture("wmp")
    try #require(await commands.perform(.layout, settings: .init()) == .replaced)
    field.useKeyboardTransport()
    field.rejectsSelect = true
    let type = try #require(field.keyboardEvents)
    var steps = 0
    field.keyboardEvents = { [unowned field] event in
      guard event.type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 123
      else { return type(event) }
      steps += 1
      guard steps > 1 else { return type(event) }
      DispatchQueue.main.async {
        commands.textDidChange()
        field.view.moveLeftAndModifySelection(nil)
        DispatchQueue.main.async { commands.textDidChange() }
      }
      return true
    }
    let status = await commands.undo()
    #expect(status == .undone)
    #expect(field.view.string == "wmp")
    #expect(field.view.selectedRange() == NSRange(location: 3, length: 0))
  }

  /// With Auto on, the letter after the repaired word starts a new Typing run. The app reports the
  /// text of Undo before it moves the caret back behind that letter.
  @Test func undoIsDoneWhenTheCaretComesAfterTheText() async throws {
    let (field, commands) = commandFixture("wmp")
    try #require(await commands.perform(.layout, settings: .init()) == .replaced)
    field.insert("\u{0E01}")
    commands.typed("\u{0E01}", layout: .thai)
    field.axSetter = .init(
      kind: .range, isFront: { true },
      write: { [unowned field] range, text in
        field.view.insertText(text, replacementRange: range)
        field.view.setSelectedRange(NSRange(location: 3, length: 0))
        DispatchQueue.main.async { commands.textDidChange(valueChanged: true) }
        return (.success, true)
      })
    field.setSelection = { [unowned field] range in
      DispatchQueue.main.async {
        DispatchQueue.main.async { field.view.setSelectedRange(range) }
      }
    }
    let status = await commands.undo()
    #expect(field.view.string == "wmp\u{0E01}")
    #expect(status == .undone)
    #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  }
}
