// This file imports nothing on purpose: without Foundation, os or AppKit there is no way from here
// to a file, a log, the defaults or the network. KeyHistoryTests checks that it stays so.

/// What each key types in both layouts. Looked up once on the main thread, because the event tap
/// cannot ask macOS while somebody types.
public struct KeyTable: Sendable {
  private static let keys = 128
  /// Zero where a key does not type exactly one printable UTF-16 unit.
  private var units = [UInt16](repeating: 0, count: keys * 8)

  init(unit: (_ key: UInt16, _ shift: Bool, _ capsLock: Bool, KeyboardLayout) -> UInt16) {
    for key in 0..<UInt16(Self.keys) {
      for modifiers in 0..<4 {
        for layout in [KeyboardLayout.english, .thai] {
          let (shift, capsLock) = (modifiers & 1 != 0, modifiers & 2 != 0)
          let index = Self.index(key, shift: shift, capsLock: capsLock, layout)
          units[index] = unit(key, shift, capsLock, layout)
        }
      }
    }
  }

  /// Nil unless both layouts are installed.
  @MainActor public static func installed() -> KeyTable? {
    let table = KeyTable { key, shift, capsLock, layout in
      let text = Keyboard.character(keyCode: key, shift: shift, capsLock: capsLock, in: layout)
      guard let text, text.utf16.count == 1, let unit = text.utf16.first else { return 0 }
      // Return, Tab, arrows and function keys arrive as control or private characters.
      return unit < 0x20 || (0x7F..<0xA0).contains(unit) || (0xE000..<0xF900).contains(unit)
        ? 0 : unit
    }
    let letters = [KeyboardLayout.english, .thai].map { table.unit(0, layout: $0) }
    return letters.contains(0) ? nil : table
  }

  private static func index(_ key: UInt16, shift: Bool, capsLock: Bool, _ layout: KeyboardLayout)
    -> Int
  {
    Int(key) * 8 + (shift ? 1 : 0) + (capsLock ? 2 : 0) + (layout == .thai ? 4 : 0)
  }

  package func unit(
    _ key: UInt16, shift: Bool = false, capsLock: Bool = false, layout: KeyboardLayout
  )
    -> UInt16
  {
    guard key < Self.keys else { return 0 }
    return units[Self.index(key, shift: shift, capsLock: capsLock, layout)]
  }
}

/// The keys of the text that somebody is typing right now, each with its layout, in memory only.
///
/// The event tap notes the keys. When the hands rest, `batch` hands over everything since the last
/// rest, `KeyBatch.replay` compares it with the field and rebuilds one question for each key, and
/// `settle` keeps what the field confirmed. Whatever makes the place of the next letter uncertain
/// forgets everything. The text is then still in the field, but it no longer counts as typed.
public struct KeyHistory: Sendable {
  public enum Event: Sendable {
    case key(UInt16, shift: Bool, capsLock: Bool, isRepeat: Bool)
    /// The layout that macOS reports, nil for any other than the two that Pim converts.
    case layout(KeyboardLayout?)
    /// A click, a shortcut, Paste, another app, Pause, sleep, Secure Input, a write by Pim: anything
    /// after which the next letter may stand somewhere else, or must not be seen. It closes the
    /// history until somebody has looked at the field and calls `open`.
    case interruption
  }

  struct Letter: Sendable {
    var unit: UInt16
    /// What the same key types in the opposite layout.
    var other: UInt16
    var layout: KeyboardLayout
    var isRepeat = false
    /// The field showed it at a rest, so its layout is certain.
    var isSeen = false

    var opposite: Letter {
      var letter = self
      (letter.unit, letter.other, letter.layout) = (other, unit, layout.opposite)
      return letter
    }
  }

  struct Step: Sendable {
    enum Change: Sendable {
      case typed(Letter)
      case deleted, switched
    }
    var change: Change
    var active: KeyboardLayout
  }

  /// Letters that stay, and keys between two rests. The oldest go first.
  public static let capacity = 512
  public static let rest = Duration.milliseconds(800)
  public static let lifetime = Duration.seconds(60)
  public static let backspace: UInt16 = 51

  private let table: KeyTable
  private var layout: KeyboardLayout?
  public private(set) var isOpen = false
  public private(set) var revision = 0
  /// The letters as they stood at the last rest, and what happened since.
  private(set) var settled: [Letter] = []
  private(set) var steps: [Step] = []
  /// How many letters stand there now.
  private(set) var count = 0
  private var last: ContinuousClock.Instant?
  /// Changes whenever a batch that was handed out no longer belongs to what is noted here.
  private(set) public var generation = 0

  public init(table: KeyTable, layout: KeyboardLayout?) {
    self.table = table
    self.layout = layout
    // Room for folding, so that noting a key never asks for memory.
    settled.reserveCapacity(Self.capacity * 2)
    steps.reserveCapacity(Self.capacity)
  }

  public var isEmpty: Bool { settled.isEmpty && steps.isEmpty }
  package var isSettled: Bool { steps.isEmpty }
  package var lastKeystroke: ContinuousClock.Instant? { last }

  /// When the host has to look again: at the rest, or when everything is too old to keep.
  public var due: ContinuousClock.Instant? {
    guard !isEmpty else { return nil }
    return last?.advanced(by: steps.isEmpty ? Self.lifetime : Self.rest)
  }

  public mutating func note(_ event: Event, at now: ContinuousClock.Instant) {
    if let last, now >= last.advanced(by: Self.lifetime) { forget() }
    if case .layout(let new) = event, new == layout { return }
    revision &+= 1
    switch event {
    case .interruption:
      forget()
      isOpen = false
    case .layout(let new):
      layout = new
      // The engine is told about a switch at once, also before the next letter.
      if let new, count > 0 { add(Step(change: .switched, active: new)) }
    case .key where !isOpen: break
    case .key(Self.backspace, _, _, _):
      // Fields take off one typed letter, also a Thai mark. Before the first letter that was noted
      // stands text that nobody noted, so its change cannot be followed.
      guard count > 0, let layout else { return forget() }
      count -= 1
      last = now
      add(Step(change: .deleted, active: layout))
    case .key(let key, let shift, let capsLock, let isRepeat):
      // Another layout can have dead keys, and a key without a letter can do anything.
      guard let layout else { return forget() }
      let unit = table.unit(key, shift: shift, capsLock: capsLock, layout: layout)
      let other = table.unit(key, shift: shift, capsLock: capsLock, layout: layout.opposite)
      guard unit != 0 else { return forget() }
      count += 1
      last = now
      let letter = Letter(unit: unit, other: other, layout: layout, isRepeat: isRepeat)
      add(Step(change: .typed(letter), active: layout))
    }
  }

  /// Begins to note keys, once the field turned out to be an ordinary one. A new history is closed,
  /// and nothing is ever noted in a closed one, such as a password field.
  ///
  /// `generation` is the one from before the look. False means that something came after it, so the
  /// field that was looked at may not be the one that has the keyboard now.
  public mutating func open(since generation: Int) -> Bool {
    guard generation == self.generation else { return false }
    isOpen = true
    return true
  }

  /// Leaves nothing behind, also not in the memory that it goes on using.
  public mutating func forget() {
    generation &+= 1
    count = 0
    last = nil
    // Every blank is a letter, because a step without one would leave the old letter in its place.
    let blank = Letter(unit: 0, other: 0, layout: .english)
    Self.wipe(&settled, with: blank)
    Self.wipe(&steps, with: Step(change: .typed(blank), active: .english))
  }

  /// Everything since the last rest, once the hands have rested. Forgets what is too old.
  ///
  /// It stays noted until `settle`. A host that cannot read the field notes an interruption.
  public mutating func batch(at now: ContinuousClock.Instant, live: Bool = false) -> KeyBatch? {
    if let last, now >= last.advanced(by: Self.lifetime) { forget() }
    guard !steps.isEmpty, let due, live || now >= due else { return nil }
    // Copies, so that the next key does not have to make one inside the event tap.
    return KeyBatch(
      settled: settled.map { $0 }, steps: steps.map { $0 }, generation: generation)
  }

  package func isCurrent(_ batch: KeyBatch) -> Bool {
    batch.generation == generation && steps.count == batch.steps.count
  }

  /// Keeps the letters that the field confirmed.
  ///
  /// False means that the questions are worthless and nobody should ask them: the place has
  /// changed, or a new key may have reached the field before it was read. The next rest tries again.
  public mutating func settle(_ batch: KeyBatch, _ replay: KeyBatch.Replay) -> Bool {
    guard isCurrent(batch) else { return false }
    let time = last
    forget()
    settled.append(contentsOf: replay.kept.suffix(Self.capacity))
    count = settled.count
    last = time
    return true
  }

  private mutating func add(_ step: Step) {
    if steps.count == Self.capacity { fold() }
    steps.append(step)
  }

  /// Somebody types without a rest: the older half goes on as text without questions of its own.
  private mutating func fold() {
    generation &+= 1
    let half = Self.capacity / 2
    for step in steps[..<half] { step.apply(to: &settled) }
    steps.removeFirst(half)
    let surplus = settled.count - Self.capacity
    guard surplus > 0 else { return }
    settled.removeFirst(surplus)
    count -= surplus
  }

  /// Overwrites all the room there is, because letters that moved up left copies behind them.
  private static func wipe<Element>(_ array: inout [Element], with blank: Element) {
    array.removeAll(keepingCapacity: true)
    array.append(contentsOf: repeatElement(blank, count: array.capacity))
    array.removeAll(keepingCapacity: true)
  }
}

extension KeyHistory.Step {
  func apply(to letters: inout [KeyHistory.Letter]) {
    switch change {
    case .typed(let letter): letters.append(letter)
    case .deleted: letters.removeLast()
    case .switched: break
    }
  }
}

/// The keys between two rests, on their way to the engine.
public struct KeyBatch: Sendable {
  let settled: [KeyHistory.Letter]
  let steps: [KeyHistory.Step]
  let generation: Int

  public var endsWithTyping: Bool {
    if case .typed = steps.last?.change { return true }
    return false
  }

  public struct Replay: Sendable {
    /// One for each key, in the order of typing. The last one is about the field as it is.
    public let questions: [LayoutQuestion]
    let kept: [KeyHistory.Letter]
    /// True when the field still matches the history from just before trailing unshown steps.
    package let isBehind: Bool
  }

  private static let maxLagSteps = 8

  /// Rebuilds the questions from what stands in the field in front of the caret and behind it.
  ///
  /// The field decides. A new letter that stands there in the other layout was typed during a
  /// switch that Pim had not heard of yet. At the first letter that does not fit the history ends,
  /// and all text before it counts as pasted. The questions hold the letters as they were typed: a
  /// curly quote or a no-break space that the field made of one does not appear in them.
  ///
  /// Hand over the paragraph and not a long document, because each question carries all of it.
  public func replay(
    before: String, after: String = "", mode: DetectionMode, app: String = "", field: String = ""
  ) -> Replay {
    let front = Array(before.utf16)
    var fit = Fit(self, front: front)
    // While a letter is held, macOS can offer its accents instead of repeating it.
    if !fit.isWhole, let single = withoutRepeats() {
      let other = Fit(single, front: front)
      if other.isWhole { fit = other }
    }
    let behind = Array(after.utf16)
    var letters = fit.start
    let questions = fit.steps.map { step in
      step.apply(to: &letters)
      let typed = fit.pasted + letters.map(\.unit)
      return LayoutQuestion(
        text: String(decoding: typed + behind, as: UTF16.self),
        layouts: Array(repeating: nil, count: fit.pasted.count) + letters.map(\.layout)
          + Array(repeating: nil, count: behind.count),
        activeLayout: step.active, caret: typed.count, mode: mode, app: app, field: field)
    }
    let isBehind = !fit.isWhole && isBehind(front: front, matched: fit.matched)
    return Replay(questions: questions, kept: letters, isBehind: isBehind)
  }

  /// True when the field still matches the history from just before trailing unshown steps,
  /// as happens when the event tap runs ahead of the app's accessibility value.
  private func isBehind(front: [UInt16], matched currentMatched: Int) -> Bool {
    var prefix = steps
    var dropped = 0
    while dropped < Self.maxLagSteps, let last = prefix.popLast() {
      if case .switched = last.change { continue }
      dropped += 1
      let earlier = KeyBatch(settled: settled, steps: prefix, generation: generation)
      let fit = Fit(earlier, front: front)
      guard fit.isWhole else { continue }
      if currentMatched == 0 {
        if fit.matched > 0 || dropped == 1 || front.isEmpty { return true }
      } else if fit.matched > currentMatched || (dropped == 1 && fit.matched == currentMatched) {
        return true
      }
    }
    return false
  }

  private func withoutRepeats() -> KeyBatch? {
    var steps: [KeyHistory.Step] = []
    var dropped = false
    for step in self.steps {
      if case .typed(let letter) = step.change, letter.isRepeat {
        dropped = true
      } else {
        steps.append(step)
      }
    }
    return dropped ? KeyBatch(settled: settled, steps: steps, generation: generation) : nil
  }

  /// How much of the end of the history stands in front of the caret.
  private struct Fit {
    /// Text of the field that does not count as typed.
    var pasted: [UInt16] = []
    /// The letters before the first of `steps`.
    var start: [KeyHistory.Letter] = []
    var steps: [KeyHistory.Step] = []
    var matched = 0
    var isWhole = false

    init(_ batch: KeyBatch, front: [UInt16]) {
      var steps = batch.steps
      let start = batch.settled
      // Where each letter that stands there now came from: a settled one, or a step behind them.
      var standing = Array(start.indices)
      var heights: [Int] = []
      for (index, step) in steps.enumerated() {
        switch step.change {
        case .typed: standing.append(start.count + index)
        case .deleted:
          guard !standing.isEmpty else {
            pasted = front
            return
          }
          standing.removeLast()
        case .switched: break
        }
        heights.append(standing.count)
      }
      for (origin, unit) in zip(standing.reversed(), front.reversed()) {
        if origin < start.count {
          guard KeyBatch.isSame(start[origin].unit, unit) else { break }
        } else if case .typed(var letter) = steps[origin - start.count].change {
          if !KeyBatch.isSame(letter.unit, unit) { letter = letter.opposite }
          guard KeyBatch.isSame(letter.unit, unit) else { break }
          letter.isSeen = true
          steps[origin - start.count].change = .typed(letter)
        }
        matched += 1
      }
      pasted = Array(front.dropLast(matched))
      isWhole = matched == standing.count
      if isWhole {
        (self.start, self.steps) = (start, steps)
      } else {
        // Begin behind the last moment at which only text that does not fit stood there.
        let lost = standing.count - matched
        if let from = heights.lastIndex(where: { $0 <= lost }) {
          self.steps = Array(steps[(from + 1)...])
        } else {
          self.start = Array(start[lost...])
          self.steps = steps
        }
      }
      moveLateSwitches()
    }

    /// Puts the news of a switch in front of the first letter that was typed after it, where the
    /// engine would have heard of it.
    private mutating func moveLateSwitches() {
      var result: [KeyHistory.Step] = []
      var height = start.count
      var late: KeyboardLayout?
      for var step in steps {
        switch step.change {
        case .typed(let letter):
          height += 1
          if letter.layout == late { break }
          if letter.layout != step.active {
            late = letter.layout
            if height > 1 { result.append(.init(change: .switched, active: letter.layout)) }
          } else if late != nil, letter.isSeen, letter.unit != letter.other {
            // Switched back before the news came.
            late = nil
            result.append(.init(change: .switched, active: letter.layout))
          } else if late != nil, letter.other != 0 {
            // A Space looks the same in both layouts, and the field no longer shows a deleted letter.
            step.change = .typed(letter.opposite)
          }
        case .deleted: height -= 1
        case .switched:
          defer { late = nil }
          if step.active == late { continue }
        }
        step.active = late ?? step.active
        result.append(step)
      }
      steps = result
    }

  }

  /// Fields turn straight quotes into curly ones and publish a Space as a no-break space.
  static func isSame(_ typed: UInt16, _ shown: UInt16) -> Bool {
    switch typed {
    case 0x20: shown == typed || shown == 0xA0
    case 0x27: shown == typed || shown == 0x2018 || shown == 0x2019
    case 0x22: shown == typed || shown == 0x201C || shown == 0x201D
    default: shown == typed
    }
  }

  static func isSame(typed: String, shown: String) -> Bool {
    typed.utf16.count == shown.utf16.count && zip(typed.utf16, shown.utf16).allSatisfy(isSame)
  }
}

// Reflection would show the letters to anything that prints a value, such as a failed assertion.
extension KeyHistory: CustomReflectable, CustomStringConvertible {
  public var description: String { "KeyHistory" }
  public var customMirror: Mirror { Mirror(self, children: []) }
}
extension KeyBatch: CustomReflectable, CustomStringConvertible {
  public var description: String { "KeyBatch" }
  public var customMirror: Mirror { Mirror(self, children: []) }
}
extension KeyBatch.Replay: CustomReflectable, CustomStringConvertible {
  public var description: String { "KeyBatch.Replay" }
  public var customMirror: Mirror { Mirror(self, children: []) }
}
extension LayoutQuestion: CustomReflectable, CustomStringConvertible {
  public var description: String { "LayoutQuestion" }
  public var customMirror: Mirror { Mirror(self, children: []) }
}
