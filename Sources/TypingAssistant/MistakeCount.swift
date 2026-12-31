import Foundation
import TypingAssistantCore

/// How often each kind of English mistake was replaced from a Check result. A suggestion that nobody
/// took is no mistake, so only Replace counts, and Undo takes it back. The settings of this Mac hold
/// the kind, its number and the day the first one was counted, never a word of the text.
@MainActor enum MistakeCount {
  static let switchKey = "countsMistakes"
  static let countsKey = "mistakeCounts"
  static let sinceKey = "mistakeCountsSince"

  struct Summary {
    let rows: [(kind: GrammarRule.Kind, count: Int)]
    let since: String?
    let canReset: Bool
  }

  static func isOn(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: switchKey)
  }

  static func setOn(_ enabled: Bool, defaults: UserDefaults = .standard) {
    defaults.set(enabled, forKey: switchKey)
  }

  /// Returns what it counted, so that Undo takes back this much and no more.
  static func add(
    _ mistakes: [GrammarRule.Kind], defaults: UserDefaults = .standard, now: Date = Date(),
    timeZone: TimeZone = .current
  ) -> [GrammarRule.Kind] {
    guard isOn(defaults: defaults) else { return [] }
    var counts = counts(defaults)
    let kinds = mistakes.filter { kind in
      guard counts[kind] != .max else { return false }
      counts[kind, default: 0] += 1
      return true
    }
    guard !kinds.isEmpty else { return [] }
    store(counts, defaults)
    if since(defaults) == nil {
      let day = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
      defaults.set(now.formatted(day), forKey: sinceKey)
    }
    return kinds
  }

  static func takeBack(_ kinds: [GrammarRule.Kind], defaults: UserDefaults = .standard) {
    guard !kinds.isEmpty else { return }
    var counts = counts(defaults)
    for kind in kinds { counts[kind] = counts[kind].flatMap { $0 > 1 ? $0 - 1 : nil } }
    if counts.isEmpty { reset(defaults: defaults) } else { store(counts, defaults) }
  }

  static func summary(defaults: UserDefaults = .standard) -> Summary {
    let counts = counts(defaults)
    // The sort keeps the order of the list for kinds with the same number.
    let rows = GrammarRule.Kind.allCases.compactMap { kind in
      counts[kind].map { (kind: kind, count: $0) }
    }.sorted { $0.count > $1.count }
    return Summary(
      rows: rows, since: since(defaults),
      canReset: [countsKey, sinceKey].contains { defaults.object(forKey: $0) != nil })
  }

  static func reset(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: countsKey)
    defaults.removeObject(forKey: sinceKey)
  }

  /// Without damaged values, so that the numbers still open and can be cleared.
  private static func counts(_ defaults: UserDefaults) -> [GrammarRule.Kind: Int] {
    (defaults.dictionary(forKey: countsKey) ?? [:]).reduce(into: [:]) { counts, stored in
      guard let kind = GrammarRule.Kind(rawValue: stored.key), let count = stored.value as? Int,
        count > 0
      else { return }
      counts[kind] = count
    }
  }

  private static func store(_ counts: [GrammarRule.Kind: Int], _ defaults: UserDefaults) {
    let stored = Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) })
    defaults.set(stored, forKey: countsKey)
  }

  private static func since(_ defaults: UserDefaults) -> String? {
    defaults.object(forKey: sinceKey) as? String
  }
}
