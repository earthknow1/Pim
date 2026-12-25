import AppKit

/// Why TextEdit sometimes opens no further document once macOS corrects words. Each round starts a new
/// TextEdit, leaves one document in some state and asks for a second one.
@MainActor struct Opening {
  private let report: Report
  private let hands: Hands
  private let app: TextEditApp

  init(_ report: Report, _ hands: Hands, _ app: TextEditApp) {
    (self.report, self.hands, self.app) = (report, hands, app)
  }

  private enum End: String, CaseIterable {
    case open = "in the middle of a wrong word"
    case space = "behind a space"
    case escape = "in the middle of a wrong word, then Escape"
  }

  func run() async {
    // These four sentences stood in front of a TextEdit that opened nothing more.
    let old = [5104, 5106, 5109, 5129].map { Setting(Sample($0), $0 / 3) }
    let new = (0..<4).map { Setting(Sample(helped: $0), $0) }
    for (helpers, name, settings) in [
      (Preferences.Helpers.all, "all helpers", old), (.spelling, "only spelling", new),
      (.none, "no helpers", old),
    ] {
      for end in End.allCases {
        var (rounds, failed) = (0, 0)
        for (number, setting) in settings.enumerated() {
          guard let opens = await round(setting, number, helpers, name, end) else { continue }
          rounds += 1
          if !opens { failed += 1 }
        }
        report.row(
          "Second document, \(name), first one left \(end.rawValue)",
          "\(rounds - failed) of \(rounds) opened", "")
      }
    }
  }

  private func round(
    _ setting: Setting, _ number: Int, _ helpers: Preferences.Helpers, _ name: String, _ end: End
  ) async -> Bool? {
    await app.quit()
    Preferences.setHelpers(helpers)
    guard let page = await app.open(), await page.fill(setting.empty) else { return nil }
    await hands.type(setting.sample.typed + " teh", every: 2)
    await pause(1000)
    if end == .space { hands.type(" " as Unicode.Scalar) }
    if end == .escape { hands.press(.escape) }
    if end != .open { await pause(300) }
    let shown = Self.shown()
    let start = Machine.tick
    let second = await app.open(within: 8000, elseQuit: false)
    var line: [String: Any] = [
      "number": number, "helpers": name, "left": end.rawValue, "text": page.text,
      "on the screen": shown, "opened": second != nil, "after ms": rounded(Machine.tick - start),
    ]
    if second == nil {
      line["trouble"] = app.trouble
      line["on the screen then"] = Self.shown()
      // Which of these lets it go on?
      for (what, key) in [("Escape", Hands.Key.escape), ("a space", .space)] {
        hands.press(key)
        let count = app.windows
        if await waitUntil(3000, { app.windows > count }) {
          line["opened after"] = what
          break
        }
      }
    }
    report.attempt("second document", line)
    return second != nil
  }

  /// Everything of TextEdit and of the spelling helpers that is on the screen.
  private static func shown() -> [String] {
    let all =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return all.compactMap { window in
      let owner = window[kCGWindowOwnerName as String] as? String ?? "?"
      guard !["Dock", "Window Server", "Finder", "Wallpaper"].contains(owner) else { return nil }
      let layer = window[kCGWindowLayer as String] as? Int ?? 0
      let area = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
      return "\(owner), layer \(layer), \(Int(area["Width"] ?? 0)) x \(Int(area["Height"] ?? 0))"
    }
  }
}
