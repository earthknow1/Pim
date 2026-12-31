import Foundation
import TypingAssistantCore

/// Usage count: how often each command ran, with which write method, in which app, and how it
/// ended. Whole numbers only. No text, text length or per-use time is stored, and nothing leaves
/// this Mac. Read and reset with `scripts/usage-count.swift`.
enum UsageCount {
  static let countsKey = "usageCounts"
  static let sinceKey = "usageCountsSince"

  enum Category: String, CaseIterable {
    case layout, auto, translation, rewrite, check, undo, quickActions, other

    init(command: String, status: CommandStatus) {
      switch (command, status) {
      case (_, .undone): self = .undo
      case ("selectionLayout", _), ("accept", _): self = .layout
      default: self = Self(rawValue: command) ?? .other
      }
    }

    @MainActor var title: String {
      switch self {
      case .layout: Localized("แก้ด้วยปุ่มลัด", "Manual").s
      case .auto: Localized("แก้อัตโนมัติ", "Auto").s
      case .translation: ShortcutAction.translation.title
      case .rewrite: ShortcutAction.rewrite.title
      case .check: ShortcutAction.check.title
      case .undo: Localized("คืนข้อความเดิม", "Undo").s
      case .quickActions: ShortcutAction.quickActions.title
      case .other: Localized("คำสั่งอื่น", "Other commands").s
      }
    }
  }

  struct Summary {
    var commands: [Category: Int] = [:]
    var apps: [String: Int] = [:]
    var failures = 0
    let since: String?
    let canReset: Bool
  }

  // A damaged counter must not prevent opening Statistics to reset it.
  private static func add(_ count: Int, to total: inout Int) {
    let (sum, overflow) = total.addingReportingOverflow(count)
    total = overflow ? .max : sum
  }

  static func summary(defaults: UserDefaults = .standard) -> Summary {
    let counts = defaults.dictionary(forKey: countsKey) ?? [:]
    let since = defaults.string(forKey: sinceKey)
    // Older versions stored cancelled attempts even though they do not appear in totals.
    var result = Summary(since: since, canReset: since != nil || !counts.isEmpty)
    for (key, value) in counts {
      let parts = key.components(separatedBy: "|")
      guard parts.count == 4, let n = value as? Int, n > 0,
        let status = CommandStatus(rawValue: parts[3]), status != .cancelled
      else { continue }
      let command = Category(command: parts[0], status: status)
      add(n, to: &result.commands[command, default: 0])
      add(n, to: &result.apps[parts[2], default: 0])
      if ![.resultReady, .replaced, .undone, .noSmartFix].contains(status) {
        add(n, to: &result.failures)
      }
    }
    return result
  }

  static func reset(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: countsKey)
    defaults.removeObject(forKey: sinceKey)
  }

  @MainActor static func record(
    action: ShortcutAction?, target: CommandSession.Target, status: CommandStatus,
    defaults: UserDefaults = .standard
  ) {
    record(
      action: action, method: target.method, bundle: target.bundle, status: status,
      defaults: defaults, applyingPreview: target.applyingPreview)
  }

  @MainActor static func recordScreenOutcome(
    _ event: DiagnosticEvent, defaults: UserDefaults = .standard
  ) {
    guard let action = event.action.flatMap(ShortcutAction.init(rawValue:)), action.isScreenCapture,
      let outcome = event.status.flatMap(CommandTrace.Outcome.init(rawValue:))
    else { return }
    // Quick Input already counts generation. A successful scan is only an intermediate step.
    let status: CommandStatus
    switch (event.stage, outcome) {
    case (.copyText, .copied) where action == .captureText:
      status = .resultReady
    case (.copyText, .copyFailed), (.copyText, .busy), (.copyText, .changed), (.copyText, .blocked):
      guard action == .captureText else { return }
      status = .failed
    case (.permission, .permissionDenied), (.permission, .busy), (.region, .noDisplay),
      (.region, .busy), (.capture, .captureFailed), (.capture, .changed), (.ocr, .noText),
      (.ocr, .unreadable), (.ocr, .tooLong), (.ocr, .tooLarge):
      status = .failed
    default: return
    }
    let copying = action == .captureText
    record(
      action: copying ? .captureText : .translation, method: copying ? .standard : .clipboardFree,
      bundle: copying ? event.app : Preferences.ownBundle, status: status, defaults: defaults)
  }

  /// `action` is nil for a Replacement that Auto made by itself.
  static func key(
    action: ShortcutAction?, method: ReplacementMethod, bundle: String?, status: CommandStatus
  ) -> String {
    [action?.rawValue ?? "auto", method.rawValue, bundle ?? "unknown", status.rawValue]
      .joined(separator: "|")
  }

  static func record(
    action: ShortcutAction?, method: ReplacementMethod, bundle: String?, status: CommandStatus,
    defaults: UserDefaults = .standard, today: Date = Date(), applyingPreview: Bool = false
  ) {
    guard status != .cancelled else { return }
    let stored = defaults.dictionary(forKey: countsKey) ?? [:]
    var counts =
      stored as? [String: Int]
      ?? stored.compactMapValues { value -> Int? in
        guard let count = value as? Int, count > 0 else { return nil }
        return count
      }
    let outcome = key(action: action, method: method, bundle: bundle, status: status)
    if applyingPreview {
      // Move the preview's count to its final outcome. A reset must not resurrect a result.
      let preview = key(action: action, method: method, bundle: bundle, status: .resultReady)
      guard let n = counts[preview], n > 0 else { return }
      // A full destination cannot accept a preview, so leave both counts intact.
      guard preview == outcome || counts[outcome] != Int.max else { return }
      counts[preview] = n == 1 ? nil : n - 1
    }
    var current = max(0, counts[outcome] ?? 0)
    add(1, to: &current)
    counts[outcome] = current
    defaults.set(counts, forKey: countsKey)
    if defaults.string(forKey: sinceKey) == nil {
      // The day counting started, not a time of use.
      let day = ISO8601DateFormatter()
      day.formatOptions = [.withFullDate]
      defaults.set(day.string(from: today), forKey: sinceKey)
    }
  }
}
