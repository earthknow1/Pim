import Foundation
import Testing

@testable import TypingAssistantCore

// Corpus-derived held-out evaluation of Automatic detection. It replays real lines the way a user
// types them and calls `LayoutDetection` exactly as the app does (text before the Insertion point,
// cut to the read window), so one harness scores any engine behind that API. Prints a report and
// compares both Auto timing choices against the same held-out corpus.
//
//   TA_LAYOUT_EVAL=1 sh scripts/test.sh -c release -Xswiftc -enable-testing --filter layoutEvaluation
//
// Env: TA_CORPORA   corpus root holding th/*.txt and en/*.txt (one document per line)
//      TA_EVAL_SPLIT test (bucket 0, default) or dev (bucket 1); buckets 2-9 are training text
//      TA_EVAL_LINES lines sampled per file (default 300)
//      TA_EVAL_OUT   also write the report to this path

private let environment = ProcessInfo.processInfo.environment
private let defaultCorpora = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent(".scratch/ngram-handoff/corpora").path

@Test(.enabled(if: environment["TA_LAYOUT_EVAL"] == "1"))
@MainActor func layoutEvaluation() throws {
  let root = environment["TA_CORPORA"] ?? defaultCorpora
  let bucketWanted: UInt64 = environment["TA_EVAL_SPLIT"] == "dev" ? 1 : 0
  let perFile = Int(environment["TA_EVAL_LINES"] ?? "") ?? 300
  if let value = environment["TA_AUTO_MARGIN"].flatMap(Double.init) {
    LayoutDetection.autoMargin = value
  }
  if let value = environment["TA_SUGGEST_MARGIN"].flatMap(Double.init) {
    LayoutDetection.suggestMargin = value
  }
  if let value = environment["TA_CUT_PENALTY"].flatMap(Double.init) {
    LayoutDetection.cutPenalty = value
  }
  let started = Date()
  var tallies: [(autoConvertsOnSpace: Bool, tally: Tally)] = []
  var files = 0
  for autoConvertsOnSpace in [true, false] {
    var tally = Tally()
    for (language, path) in corpusFiles(root: root) {
      guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
      // Split on "\n" only, exactly as the model builder does, so both agree on each line's bucket.
      let lines = contents.split(separator: "\n").map(String.init).filter {
        corpusBucket($0) == bucketWanted
      }
      guard !lines.isEmpty else { continue }
      if autoConvertsOnSpace { files += 1 }
      let source = "\(language)/" + (path as NSString).lastPathComponent
      let step = max(1, lines.count / perFile)
      for index in stride(from: 0, to: lines.count, by: step).prefix(perFile) {
        replay(
          lines[index], source: source, autoConvertsOnSpace: autoConvertsOnSpace, into: &tally)
      }
    }
    tallies.append((autoConvertsOnSpace, tally))
  }
  try #require(files > 0, "No held-out corpus files at \(root)")
  let afterSpaceOver = tallies[0].tally.autoMistyped.values.reduce(0) { $0 + $1.over }
  let onPauseOver = tallies[1].tally.autoMistyped.values.reduce(0) { $0 + $1.over }
  #expect(afterSpaceOver <= onPauseOver)
  var out = "\n===== LAYOUT DETECTION EVAL (split \(bucketWanted == 0 ? "test" : "dev")) =====\n"
  out += String(
    format: "auto margin %.2f, suggest margin %.2f, cut penalty %.2f\n", LayoutDetection.autoMargin,
    LayoutDetection.suggestMargin, LayoutDetection.cutPenalty)
  out += "files \(files), lines/file ≤ \(perFile), "
  out += String(format: "%.1fs\n", Date().timeIntervalSince(started))
  for entry in tallies {
    out += "\n===== AUTO CONVERTS ON SPACE: \(entry.autoConvertsOnSpace) =====\n"
    out += entry.tally.render()
    out += decisionReport(entry.tally.decisions) {
      LayoutDetection.detect(
        before: $0 + " ", mode: .auto, autoConvertsOnSpace: entry.autoConvertsOnSpace) != nil
    }
  }
  out += handCaseReport()
  print(out)
  if let path = environment["TA_EVAL_OUT"] {
    try out.write(toFile: path, atomically: true, encoding: .utf8)
  }
}

@Test @MainActor func layoutEvaluationScoresBothMistypedWordsAsOnePrimaryKeySpan() throws {
  for (pair, script) in [("สวัสดี ครับ", "latin"), ("still fails", "thai")] {
    var tally = Tally()
    replay("🙂 hello \(pair)", source: "fixture", autoConvertsOnSpace: true, into: &tally)
    let outcome = try #require(tally.keyMistyped[Kind.spacedPair.rawValue + "|" + script])
    #expect(outcome.total == 1)
    #expect(outcome.exact == 1, "\(pair)")
  }
}

// MARK: - corpus

/// The split every corpus consumer shares: FNV-1a over the line's UTF-8, modulo 10.
/// Bucket 0 is test, 1 is dev, 2...9 train the model.
func corpusBucket(_ line: String) -> UInt64 {
  var hash: UInt64 = 0xcbf2_9ce4_8422_2325
  for byte in line.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
  return hash % 10
}

private func corpusFiles(root: String) -> [(language: String, path: String)] {
  ["th", "en"].flatMap { language in
    let directory = root + "/" + language
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
    return names.filter { $0.hasSuffix(".txt") }.sorted().map { (language, directory + "/" + $0) }
  }
}

// MARK: - replay

private enum Kind: String, CaseIterable {
  case spaced = "one mistyped chunk after a space"
  case spacedPair = "two mistyped chunks"
  case glued = "English on Thai layout glued to Thai"
  case gluedNatural = "corpus Thai+Latin chunk, Latin part mistyped"
}

private struct Expected {
  let kind: Kind
  let text: String  // what the field shows before the Insertion point, word completed
  let location: Int  // UTF-16 start of the mistyped span
  let converted: String  // the text the span should become (with the trailing space)
  let shownScript: KeyboardLayout
}

@MainActor private func replay(
  _ line: String, source: String, autoConvertsOnSpace: Bool, into tally: inout Tally
) {
  let tokens = line.split(separator: " ").prefix(40).map(String.init)
  var prefix = ""
  var scenarios = 0
  for (index, token) in tokens.enumerated() {
    let before = prefix.isEmpty ? "" : prefix + " "
    let typed = before + token
    let shown = tokenScript(token)
    // Genuine text: any candidate is a false conversion.
    if let mistyped = mistype(token) {
      tally.decisions.append((token, false, mistyped.script.opposite))
      tally.decisions.append((mistyped.shown, true, mistyped.script))
    }
    if shown == .english {
      let scalars = Array(token.unicodeScalars)
      if scalars.count >= 4 {
        var half = ""
        half.unicodeScalars.append(contentsOf: scalars[..<(scalars.count / 2)])
        tally.genuine(
          source: source, script: shown, before + half, check: .pause,
          autoConvertsOnSpace: autoConvertsOnSpace)
      }
      tally.genuine(
        source: source, script: shown, typed, check: .pause,
        autoConvertsOnSpace: autoConvertsOnSpace)
    }
    if shown != nil {
      for check in [GenuineCheck.completed, .suggested] {
        tally.genuine(
          source: source, script: shown, typed + " ", check: check,
          autoConvertsOnSpace: autoConvertsOnSpace)
      }
    }

    if scenarios < 6, let mistyped = mistype(token) {
      scenarios += 1
      tally.mistyped(
        source: source, autoConvertsOnSpace: autoConvertsOnSpace,
        Expected(
          kind: .spaced, text: before + mistyped.shown + " ", location: before.utf16.count,
          converted: token + " ", shownScript: mistyped.script))
      if index >= 1, index % 3 == 0, let previous = mistype(tokens[index - 1]),
        previous.script == mistyped.script
      {
        let earlier = tokens[..<(index - 1)].joined(separator: " ")
        let start = earlier.isEmpty ? "" : earlier + " "
        let pair = start + previous.shown + " " + mistyped.shown
        tally.mistyped(
          source: source, autoConvertsOnSpace: autoConvertsOnSpace,
          Expected(
            kind: .spacedPair, text: pair + " ", location: start.utf16.count,
            converted: tokens[index - 1] + " " + token + " ",
            shownScript: mistyped.script))
      }
      if mistyped.script == .thai, index >= 1, tokenScript(tokens[index - 1]) == .thai {
        let glued = prefix + mistyped.shown
        tally.mistyped(
          source: source, autoConvertsOnSpace: autoConvertsOnSpace,
          Expected(
            kind: .glued, text: glued + " ", location: prefix.utf16.count,
            converted: token + " ", shownScript: .thai))
      }
    }
    if let parts = thaiThenLatin(token), let mistyped = mistype(parts.latin) {
      let head = before + parts.thai
      tally.mistyped(
        source: source, autoConvertsOnSpace: autoConvertsOnSpace,
        Expected(
          kind: .gluedNatural, text: head + mistyped.shown + " ", location: head.utf16.count,
          converted: parts.latin + " ", shownScript: .thai))
    }
    prefix = typed
  }
}

/// Thai or Latin letters plus ASCII punctuation, one script only (as `LayoutDetection` reads words).
private func tokenScript(_ token: String) -> KeyboardLayout? {
  var layout: KeyboardLayout?
  for scalar in token.unicodeScalars {
    if let script = InsertionPointText.script(of: scalar) {
      if let layout, layout != script { return nil }
      layout = script
    } else if !(0x21...0x7E).contains(scalar.value) {
      return nil
    }
  }
  return layout
}

/// The token as it appears when typed on the other layout, if every key round-trips.
@MainActor private func mistype(_ token: String) -> (shown: String, script: KeyboardLayout)? {
  guard let script = tokenScript(token),
    token.unicodeScalars.filter({ InsertionPointText.script(of: $0) != nil }).count >= 2,
    let shown = Keyboard.convert(token, from: script), tokenScript(shown) == script.opposite,
    Keyboard.convert(shown, from: script.opposite) == token
  else { return nil }
  return (shown, script.opposite)
}

/// A corpus chunk such as `เปิดfile`: Thai letters, then Latin letters, nothing else.
private func thaiThenLatin(_ token: String) -> (thai: String, latin: String)? {
  let scalars = Array(token.unicodeScalars)
  guard let split = scalars.firstIndex(where: { InsertionPointText.script(of: $0) == .english }),
    split > 0
  else { return nil }
  var thai = ""
  var latin = ""
  thai.unicodeScalars.append(contentsOf: scalars[..<split])
  latin.unicodeScalars.append(contentsOf: scalars[split...])
  guard tokenScript(thai) == .thai, tokenScript(latin) == .english,
    thai.unicodeScalars.contains(where: { InsertionPointText.script(of: $0) == .thai })
  else { return nil }
  return (thai, latin)
}

/// The app's read window: the last 512 UTF-16 units, truncated when cut.
private func readWindow(_ text: String) -> (text: String, truncated: Bool, cut: Int) {
  let window = InsertionPointText.window(text, caret: text.utf16.count)
  return (window.text, window.truncated, text.utf16.count - window.text.utf16.count)
}

// MARK: - tally

private struct Counter {
  var checks = 0
  var hits = 0
}

private enum GenuineCheck { case completed, pause, suggested }

private struct Outcome {
  var total = 0
  var exact = 0
  var under = 0
  var over = 0
  var wrong = 0
  var miss = 0
}

private struct Tally {
  var genuineChecks: [GenuineCheck: [String: Counter]] = [:]  // "source|thai" -> checks
  var falseConversions: [String: Int] = [:]
  var autoMistyped: [String: Outcome] = [:]  // "kind|shown"
  var suggestMistyped: [String: Outcome] = [:]
  var keyMistyped: [String: Outcome] = [:]
  var misses: [String: Int] = [:]
  var sourceMistyped: [String: Outcome] = [:]
  var decisions: [(shown: String, convert: Bool, script: KeyboardLayout)] = []

  @MainActor mutating func genuine(
    source: String, script: KeyboardLayout?, _ text: String, check: GenuineCheck,
    autoConvertsOnSpace: Bool
  ) {
    let window = readWindow(text)
    let found = LayoutDetection.detect(
      before: window.text, mode: check == .suggested ? .suggest : .auto,
      truncated: window.truncated,
      autoConvertsOnSpace: autoConvertsOnSpace)
    let key = source + "|" + (script == .thai ? "thai" : script == .english ? "latin" : "other")
    genuineChecks[check, default: [:]][key, default: Counter()].checks += 1
    guard let found else { return }
    genuineChecks[check, default: [:]][key, default: Counter()].hits += 1
    guard check != .suggested else { return }
    let word = text.split(separator: " ").last.map(String.init) ?? ""
    let shown = found.source.trimmingCharacters(in: .whitespaces)
    let context = word == shown ? "" : "  (in \(word))"
    let result = found.converted.trimmingCharacters(in: .whitespaces)
    falseConversions[shown + " → " + result + context, default: 0] += 1
  }

  @MainActor mutating func mistyped(
    source: String, autoConvertsOnSpace: Bool, _ expected: Expected
  ) {
    let window = readWindow(expected.text)
    guard expected.location >= window.cut else { return }
    let location = expected.location - window.cut
    let bucket = expected.kind.rawValue + "|" + (expected.shownScript == .thai ? "thai" : "latin")
    for mode in [DetectionMode.auto, .suggest] {
      let found = LayoutDetection.detect(
        before: window.text, mode: mode, truncated: window.truncated,
        autoConvertsOnSpace: autoConvertsOnSpace)
      var outcome =
        mode == .auto
        ? autoMistyped[bucket, default: Outcome()]
        : suggestMistyped[
          bucket, default: Outcome()]
      outcome.total += 1
      let end = window.text.utf16.count
      if let found {
        if found.range.location == location, found.converted == expected.converted {
          outcome.exact += 1
        } else if found.range.location > location && NSMaxRange(found.range) == end {
          outcome.under += 1
        } else if found.range.location < location && NSMaxRange(found.range) == end {
          outcome.over += 1
        } else {
          outcome.wrong += 1
        }
      } else {
        outcome.miss += 1
        if mode == .auto {
          let span = (window.text as NSString).substring(from: location)
          misses[
            expected.kind.rawValue + ": " + span.trimmingCharacters(in: .whitespaces), default: 0] +=
            1
        }
      }
      if mode == .auto {
        autoMistyped[bucket] = outcome
        var perSource = sourceMistyped[source, default: Outcome()]
        perSource.total += 1
        if found?.range.location == location, found?.converted == expected.converted {
          perSource.exact += 1
        }
        sourceMistyped[source] = perSource
      } else {
        suggestMistyped[bucket] = outcome
      }
    }
    // The primary key right after the word, before any Space.
    let typed = readWindow(String(expected.text.dropLast()))
    guard expected.location >= typed.cut else { return }
    let keyLocation = expected.location - typed.cut
    var outcome = keyMistyped[bucket, default: Outcome()]
    outcome.total += 1
    if let range = LayoutDetection.conversionSpan(before: typed.text, truncated: typed.truncated)?
      .range
    {
      if range.location == keyLocation {
        outcome.exact += 1
      } else if range.location > keyLocation {
        outcome.under += 1
      } else {
        outcome.over += 1
      }
    } else {
      outcome.miss += 1
    }
    keyMistyped[bucket] = outcome
  }

  func render() -> String {
    var out = ""
    out += "\n## Auto on genuine text (false conversions; lower is better)\n"
    out += renderCounters(.completed, title: "after each word + Space")
    out += renderCounters(.pause, title: "pause while typing a Latin word")
    out += "\n## Suggest on genuine text (false suggestions)\n"
    out += renderCounters(.suggested, title: "after each word + Space")
    out += "\n## Auto on mistyped text (want exact)\n" + renderOutcomes(autoMistyped)
    out += "\n## Suggest on mistyped text\n" + renderOutcomes(suggestMistyped)
    out += "\n## Primary key span on mistyped text (want exact)\n" + renderOutcomes(keyMistyped)
    out += "\n## Auto exact rate on mistyped text by source\n"
    for (source, outcome) in sourceMistyped.sorted(by: { $0.key < $1.key }) {
      out += String(
        format: "  %-34@ n=%5d exact %5.1f%%\n", source as NSString, outcome.total,
        percent(outcome.exact, outcome.total))
    }
    out += "\n## Most frequent false conversions (Auto)\n"
    out += renderFrequency(falseConversions)
    out += "\n## Sample Auto misses\n"
    out += renderFrequency(misses)
    return out
  }

  private func renderFrequency(_ counts: [String: Int]) -> String {
    counts.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).prefix(40)
      .map { "  \($0.value)× \($0.key)\n" }.joined()
  }

  private func renderCounters(_ check: GenuineCheck, title: String) -> String {
    let counters = genuineChecks[check] ?? [:]
    var out = "  [\(title)]\n"
    var byScript: [String: Counter] = [:]
    for (key, counter) in counters.sorted(by: { $0.key < $1.key }) where counter.checks > 0 {
      let script = String(key.split(separator: "|").last ?? "")
      byScript[script, default: Counter()].checks += counter.checks
      byScript[script]!.hits += counter.hits
      out += String(
        format: "    %-40@ checks %6d  hits %5d  per 1k %6.2f\n", key as NSString, counter.checks,
        counter.hits, perMille(counter.hits, counter.checks))
    }
    for (script, counter) in byScript.sorted(by: { $0.key < $1.key }) {
      out += String(
        format: "    TOTAL %-34@ checks %6d  hits %5d  per 1k %6.2f\n", script as NSString,
        counter.checks, counter.hits, perMille(counter.hits, counter.checks))
    }
    return out
  }

  private func renderOutcomes(_ outcomes: [String: Outcome]) -> String {
    var out = ""
    for (key, o) in outcomes.sorted(by: { $0.key < $1.key }) {
      out += String(
        format:
          "  %-52@ n=%5d exact=%5d under=%5d over=%5d wrong=%5d miss=%5d\n",
        key as NSString, o.total, o.exact, o.under, o.over, o.wrong, o.miss)
    }
    return out
  }
}

private func percent(_ part: Int, _ whole: Int) -> Double {
  whole == 0 ? 0 : 100 * Double(part) / Double(whole)
}

private func perMille(_ part: Int, _ whole: Int) -> Double {
  whole == 0 ? 0 : 1000 * Double(part) / Double(whole)
}

// MARK: - single-word decisions

/// Every qualifying corpus word as shown (leave) and as mistyped (convert), at natural token
/// frequency, decided alone. Comparable with the prototype report's synthetic split.
@MainActor private func decisionReport(
  _ items: [(shown: String, convert: Bool, script: KeyboardLayout)],
  decide: (String) -> Bool
) -> String {
  var out = "\n## Single-word decisions on corpus words (natural frequency)\n"
  for script in [KeyboardLayout.english, .thai] {
    var tp = 0
    var fp = 0
    var tn = 0
    var fn = 0
    for item in items where item.script == script {
      switch (decide(item.shown), item.convert) {
      case (true, true): tp += 1
      case (true, false): fp += 1
      case (false, false): tn += 1
      case (false, true): fn += 1
      }
    }
    out += String(
      format:
        "  shown %@: leave n=%d false-convert %.2f%%  leave-precision %.3f | convert n=%d recall %.3f\n",
      script == .english ? "Latin" : "Thai ", tn + fp, percent(fp, tn + fp),
      tn + fn == 0 ? 0 : Double(tn) / Double(tn + fn), tp + fn, Double(tp) / Double(max(1, tp + fn))
    )
  }
  return out
}

// MARK: - hand cases

/// The decisive cases from eval-cases.md, completed with a Space as the user types them.
@MainActor private func handCaseReport() -> String {
  let cases: [(shown: String, convert: Bool)] = [
    ("แสฟีกำ", true), ("ฉสฟีกำ", true), ("ะ้ำ", true), ("ดรสำ", true), ("fu", true), (".o", true),
    ("l;ylfu", true), ("l;ylfu 8iy[", true), ("แสฟีกำ แนกำ", true), ("เปิดดรสำ", true),
    ("claude", false), ("API", false), ("AI", false), ("SQL", false), ("OK", false), ("PR", false),
    ("okr", false), ("kpi", false), ("api", false), ("sql", false), ("url", false), ("npm", false),
    ("was", false), ("shift", false), ("fee", false), ("menu", false), ("type", false),
    ("test", false), ("code", false), ("data", false), ("user", false), ("file", false),
    ("จอห์น", false), ("โน้ต", false), ("ปอนด์", false), ("ก๊อป", false), ("นา", false),
    ("ผมไปนา", false), ("มาดูนาไป", false), ("ดีมาก", false), ("ไม่เป็นไร", false),
    ("เควิน", false), ("แคทรีน", false), ("อีลอน", false), ("มัสก์", false), ("ซาร่า", false),
    ("เจนนี่", false), ("ก้องภพ", false), ("ปุณณ์", false), ("ผมชื่อจอห์น", false),
  ]
  var out = "\n## Hand cases (Auto, word completed with Space)\n"
  var pass = 0
  var fails: [String] = []
  for item in cases {
    let found = LayoutDetection.detect(before: item.shown + " ", mode: .auto)
    if (found != nil) == item.convert {
      pass += 1
    } else {
      let got = found.map { "\($0.source.trimmingCharacters(in: .whitespaces))→\($0.converted)" }
      fails.append("\(item.shown) want \(item.convert ? "convert" : "leave") got \(got ?? "leave")")
    }
  }
  out += "  \(pass)/\(cases.count)\n"
  for fail in fails { out += "  FAIL \(fail)\n" }
  for text in ["จอห์น", "ผมชื่อจอห์น", "เปิดดรสำ", "okr"] {
    let range = LayoutDetection.conversionSpan(before: text, truncated: false)?.range
    let span = range.map { (text as NSString).substring(with: $0) } ?? "nil"
    out += "  primary key on \(text): converts \(span)\n"
  }
  return out
}
