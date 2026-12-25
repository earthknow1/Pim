import Foundation
import Testing

/// The same seed gives the same numbers on every Mac.
struct SeededDice: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
  mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
  mutating func number(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
  mutating func one<Item>(of items: [Item]) -> Item { items[number(0...(items.count - 1))] }
  /// The weights say how often an item comes up compared to the others.
  mutating func weighted<Item>(_ items: [(weight: Int, item: Item)]) -> Item {
    var rest = number(1...items.reduce(0) { $0 + $1.weight })
    for (weight, item) in items {
      rest -= weight
      if rest <= 0 { return item }
    }
    return items[items.count - 1].item
  }
}

/// What an order of events broke. The rule names one kind of fault, the detail one case of it.
struct BrokenRule: Error {
  let rule: String
  var detail = ""
}

/// Tries many orders of events and shortens each one that breaks a rule.
///
/// `PIM_RANDOM_SEQUENCES` and `PIM_RANDOM_FIRST_SEED` choose a longer run than the one in the suite,
/// and `PIM_RANDOM_STOP` ends it at the first broken rule. Orders that wait for real time run
/// `together` with others, each with objects of its own.
@MainActor enum RandomOrders {
  private static let environment = ProcessInfo.processInfo.environment

  static func check<Step: CustomStringConvertible & Sendable>(
    _ name: String, sequences: Int, together: Int = 1,
    make: @MainActor (inout SeededDice) -> [Step],
    run: @escaping @MainActor @Sendable ([Step]) async throws -> Void
  ) async {
    let count = environment["PIM_RANDOM_SEQUENCES"].flatMap(Int.init) ?? sequences
    let first = environment["PIM_RANDOM_FIRST_SEED"].flatMap(UInt64.init) ?? 1
    var found: [String: Int] = [:]
    var steps = 0
    var tried = 0
    let start = ContinuousClock.now
    var seeds = first..<(first + UInt64(count))
    search: while !seeds.isEmpty {
      let batch = seeds.prefix(together).map { seed in
        var dice = SeededDice(seed: seed)
        return (seed: seed, order: make(&dice))
      }
      seeds = seeds.dropFirst(together)
      steps += batch.reduce(0) { $0 + $1.order.count }
      tried += batch.count
      let results = await withTaskGroup(of: (Int, BrokenRule?).self) { group in
        for (index, item) in batch.enumerated() {
          group.addTask { (index, await rule(brokenBy: item.order, in: run)) }
        }
        var results: [Int: BrokenRule] = [:]
        for await (index, broken) in group { results[index] = broken }
        return results
      }
      for index in results.keys.sorted() {
        let (seed, order) = batch[index]
        let broken = results[index]!
        found[broken.rule, default: 0] += 1
        guard found[broken.rule] == 1 else { continue }
        let (shortest, last) = await shorten(order, breaking: broken, in: run)
        let list = shortest.enumerated().map { "  \($0 + 1). \($1)" }.joined(separator: "\n")
        let report = "\(name), seed \(seed): \(broken.rule)\n\(list)\n  \(last.detail)"
        print("BROKEN \(report)")
        Issue.record("\(report)")
        if environment["PIM_RANDOM_STOP"] != nil { break search }
      }
    }
    let time = start.duration(to: .now)
    print("RANDOM \(name): \(tried) sequences, \(steps) steps, \(time)")
    for (rule, times) in found.sorted(by: { $0.key < $1.key }) {
      print("RANDOM \(name): \(times) times \(rule)")
    }
  }

  /// Leaves out halves, quarters and at last single steps, as long as the same rule breaks.
  private static func shorten<Step: Sendable>(
    _ order: [Step], breaking broken: BrokenRule,
    in run: @escaping @MainActor @Sendable ([Step]) async throws -> Void
  ) async -> ([Step], BrokenRule) {
    var (shortest, last) = (order, broken)
    var size = max(1, order.count / 2)
    while true {
      var index = 0
      var removed = false
      while index < shortest.count {
        var shorter = shortest
        shorter.removeSubrange(index..<min(index + size, shortest.count))
        if let still = await rule(brokenBy: shorter, in: run), still.rule == broken.rule {
          (shortest, last, removed) = (shorter, still, true)
        } else {
          index += size
        }
      }
      if size == 1, !removed { return (shortest, last) }
      size = max(1, size / 2)
    }
  }

  private static func rule<Step: Sendable>(
    brokenBy steps: [Step], in run: @MainActor @Sendable ([Step]) async throws -> Void
  ) async -> BrokenRule? {
    do {
      try await run(steps)
      return nil
    } catch {
      return error as? BrokenRule ?? BrokenRule(rule: "The test itself failed", detail: "\(error)")
    }
  }
}
