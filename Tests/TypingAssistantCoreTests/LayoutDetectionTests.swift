import Foundation
import Testing

@testable import TypingAssistantCore

@Test @MainActor func completedLayoutDetectionMatchesTheRustFixture() throws {
  let url = try #require(Bundle.module.url(forResource: "layout-detection", withExtension: "tsv"))
  let rows = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline)
    .filter { !$0.hasPrefix("#") }
  #expect(!rows.isEmpty)
  for row in rows {
    let fields = row.split(separator: "\t", maxSplits: 2)
    try #require(fields.count >= 2, "Missing detection input: \(row)")
    let modes: [DetectionMode]
    switch fields[0] {
    case "auto": modes = [.auto]
    case "suggest": modes = [.suggest]
    case "both": modes = [.auto, .suggest]
    default: throw FixtureError.unknownMode(String(fields[0]))
    }
    let expected = fields.count == 3 ? String(fields[2]) + " " : nil
    for mode in modes {
      let found = LayoutDetection.detect(before: String(fields[1]) + " ", mode: mode)
      #expect(found?.converted == expected, "\(row), mode=\(mode)")
    }
  }
}

private enum FixtureError: Error {
  case unknownMode(String)
}

@Test @MainActor func modelsShipInTheResourceBundle() {
  #expect(LayoutDetection.isAvailable)
}

@Test @MainActor func autoDetectsTheWholeMistypedPhraseAndStopsAtGenuineWords() {
  let found = LayoutDetection.detect(
    before: "hello l;ylfu 8iy[", mode: .auto, autoConvertsOnSpace: false)
  #expect(found?.range == NSRange(location: 6, length: 11))
  #expect(found?.source == "l;ylfu 8iy[")
  #expect(found?.converted == "สวัสดี ครับ")
  #expect(found?.layout == .english)
  let completed = LayoutDetection.detect(before: "l;ylfu 8iy[ ", mode: .auto)
  #expect(completed?.range == NSRange(location: 0, length: 12))
  #expect(LayoutDetection.detect(before: "hello", mode: .auto) == nil)
  #expect(LayoutDetection.detect(before: "l;ylfu hello", mode: .auto) == nil)
}

@Test @MainActor func autoWaitsForEnglishPrefixesAndThaiSpaces() {
  for afterSpace in [true, false] {
    for text in ["hel", "้ำสสน"] {
      #expect(
        LayoutDetection.detect(before: text, mode: .auto, autoConvertsOnSpace: afterSpace) == nil)
    }
  }
  for text in ["l;", "l;ylf"] {
    #expect(LayoutDetection.detect(before: text, mode: .auto) == nil)
    #expect(
      LayoutDetection.detect(before: text, mode: .auto, autoConvertsOnSpace: false) != nil)
  }
  #expect(
    LayoutDetection.detect(before: "l;ylfu", mode: .auto, autoConvertsOnSpace: false)?.converted
      == "สวัสดี")
  #expect(
    LayoutDetection.detect(before: "wmp ", mode: .auto, autoConvertsOnSpace: false)?.converted
      == "ไทย ")
  #expect(LayoutDetection.detect(before: "้ำสสน", mode: .auto) == nil)
}

@Test @MainActor func suggestNeedsACompletedWordThatReadsBetterOnTheOtherLayout() {
  #expect(LayoutDetection.detect(before: "l;ylfu 8iy[", mode: .suggest) == nil)
}

@Test @MainActor func autoLeavesNamesAndCodesThatDoNotReadBetterOnTheOtherLayout() {
  for text in ["Xq7zk", "zqxjv ", "AB-9981", "kjhg"] {
    #expect(LayoutDetection.detect(before: text, mode: .auto) == nil, "\(text)")
  }
  #expect(
    LayoutDetection.detect(
      before: "12:30 l;ylfu", mode: .auto, autoConvertsOnSpace: false)?.range.location == 6)
}

@Test @MainActor func detectionRespectsBoundariesSpacesAndTheReadLimit() {
  #expect(
    LayoutDetection.detect(
      before: "helloครับ l;ylfu", mode: .auto, autoConvertsOnSpace: false)?.range.location == 10)
  #expect(
    LayoutDetection.detect(
      before: "ylfu l;ylfu", mode: .auto, autoConvertsOnSpace: false)?.range.location == 0)
  let truncated = LayoutDetection.detect(
    before: "ylfu l;ylfu", mode: .auto, truncated: true, autoConvertsOnSpace: false)
  #expect(truncated?.range.location == 5)
  #expect(LayoutDetection.detect(before: "l;ylfu  ", mode: .auto) == nil)
  #expect(LayoutDetection.detect(before: "l;ylfu\t", mode: .auto) == nil)
  #expect(LayoutDetection.detect(before: "l;ylfu\n", mode: .suggest) == nil)
  #expect(LayoutDetection.detect(before: "", mode: .auto) == nil)
  #expect(LayoutDetection.detect(before: "l", mode: .auto) == nil)
  #expect(LayoutDetection.detect(before: String(repeating: "l", count: 513), mode: .auto) == nil)
}

@Test @MainActor func thaiRunsGlueAMistypedEnglishWordToThaiWords() {
  // `user` on the Thai layout is `ีหำพ`; without a space it joins the Thai word before it.
  let glued = LayoutDetection.detect(before: "ไม่ทำงานอีกีหำพ ", mode: .auto)
  #expect(glued?.range == NSRange(location: ("ไม่ทำงานอีก" as NSString).length, length: 5))
  #expect(glued?.source == "ีหำพ ")
  #expect(LayoutDetection.detect(before: "ไม่ทำงาน ีหำพ ", mode: .auto)?.source == "ีหำพ ")
}

@Test @MainActor func primaryKeySpanTrimsThaiButConvertsGenuineThaiWhole() {
  let glued = "ไม่ทำงานอีกีหำพ"
  #expect(
    LayoutDetection.conversionSpan(before: glued, truncated: false)?.range
      == NSRange(location: ("ไม่ทำงานอีก" as NSString).length, length: 4))
  // The user asked explicitly: a run that reads as Thai still converts as a whole.
  #expect(
    LayoutDetection.conversionSpan(before: "prefix ไม่ทำงาน", truncated: false)?.range
      == NSRange(location: 7, length: ("ไม่ทำงาน" as NSString).length))
  // `อีกดรสำ` could be read as Thai syllables, yet `ดรสำ` reads far better as `file`.
  #expect(LayoutDetection.conversionSpan(before: "อีกดรสำ", truncated: false)?.range.location == 3)
  #expect(LayoutDetection.detect(before: "เปิดดรสำ ", mode: .auto)?.range.location == 4)
  // A Thai cut after the window start is complete even when the window is truncated.
  #expect(LayoutDetection.conversionSpan(before: glued, truncated: true)?.range.location == 11)
  #expect(LayoutDetection.conversionSpan(before: "ฟหกด", truncated: true) == nil)
  #expect(LayoutDetection.conversionSpan(before: "l;ylfu ", truncated: false)?.range.length == 7)
  // A Thai name has no English tail, so the key converts the run whole instead of mangling it.
  #expect(
    LayoutDetection.conversionSpan(before: "ผมชื่อจอห์น", truncated: false)?.range
      == NSRange(location: 0, length: ("ผมชื่อจอห์น" as NSString).length))
}

@Test @MainActor func wordsThatSplitIntoShortThaiSyllablesStillReadAsEnglish() {
  // `claude` on the Thai layout is `แสฟีกำ`: three two-letter Thai words, one English word.
  #expect(LayoutDetection.detect(before: "แสฟีกำ", mode: .auto) == nil)
  let afterThai = LayoutDetection.detect(before: "ถาม แสฟีกำ ", mode: .auto)
  #expect(afterThai?.range == NSRange(location: 4, length: 7))
  #expect(afterThai?.converted == "claude ")
  let typedOnABC = Keyboard.convert("มาดูนาไป", from: .thai)! + " "
  #expect(LayoutDetection.detect(before: typedOnABC, mode: .auto)?.converted == "มาดูนาไป ")
}

@Test @MainActor func thaiMarksCountAsLettersWhenMeasuringAWord() {
  // `the` on the Thai layout is `ะ้ำ`, a single grapheme cluster of three scalars.
  #expect(LayoutDetection.detect(before: "ะ้ำ", mode: .auto) == nil)
}

@MainActor private func mistyped(_ intended: String, on layout: KeyboardLayout) -> String {
  Keyboard.convert(intended, from: layout.opposite)!
}

@Test @MainActor func primaryKeySpanExtendsBackOverMistypedWordSpans() throws {
  // Every row converted only its last word before.
  for (intended, layout) in [
    ("the build still fails on your machine", KeyboardLayout.thai),
    ("please review my pull request when you have time", .thai),
    ("git status", .thai),
    ("can you send me the updated file before noon", .thai),
    ("วันนี้ประชุมกี่โมง แล้วต้องเตรียมอะไรบ้าง", .english),
    ("ขอบคุณครับ เดี๋ยวส่งให้พรุ่งนี้", .english),
  ] {
    let text = mistyped(intended, on: layout)
    let span = try #require(LayoutDetection.conversionSpan(before: text, truncated: false))
    #expect(span.range == NSRange(location: 0, length: text.utf16.count), "\(intended)")
    #expect(span.extended)
  }
}

@Test @MainActor func primaryKeySpanLeavesCorrectWordsNumbersAndOtherScriptsAlone() throws {
  func source(_ text: String, truncated: Bool = false) -> String? {
    LayoutDetection.conversionSpan(before: text, truncated: truncated).map {
      (text as NSString).substring(with: $0.range)
    }
  }
  let tail = mistyped("still fails", on: .thai)
  // Words that already read as their own script stop the walk.
  #expect(source("ประชุมวันนี้ \(tail)") == tail)
  #expect(source("hello \(tail)") == tail)
  // A standalone number stops the walk and keeps its value.
  let before = mistyped("the build", on: .thai)
  #expect(source("\(before) 12:30 \(tail)") == tail)
  // A word span that mixes scripts stops the walk.
  #expect(source("abcกขค \(tail)") == tail)
  // One trailing Space is kept; two mean nothing to convert.
  #expect(source("\(tail) ") == "\(tail) ")
  #expect(source("\(tail)  ") == nil)
  // The last word span converts even when it reads fine, and alone: nothing before it is wrong.
  let genuine = try #require(
    LayoutDetection.conversionSpan(before: "hello world", truncated: false))
  #expect(genuine == .init(range: NSRange(location: 6, length: 5), extended: false))
  // A last word span that reads fine still lets mistyped word spans before it convert.
  #expect(source("\(tail) ครับ") == "\(tail) ครับ")
  // A Thai cut of the last word span converts only the tail, without walking further.
  #expect(source("\(tail) อีกีหำพ") == "ีหำพ")
  // A Thai cut met during the walk is included from the cut, and the walk stops there.
  let glued = "ไม่ทำงานอีก" + mistyped("start", on: .thai)
  #expect(source("\(before) \(glued) \(tail)") == "\(mistyped("start", on: .thai)) \(tail)")
  // The first word span of a truncated window may be cut mid-word, so it is never included.
  #expect(source("\(before) \(tail)", truncated: true) == "\(mistyped("build", on: .thai)) \(tail)")
}

@Test @MainActor func detectionSharesTheWalkWithThePrimaryKey() {
  // Auto and Suggest results are unchanged by sharing the walk.
  let text = mistyped("the build still fails", on: .thai) + " "
  #expect(
    LayoutDetection.detect(before: text, mode: .suggest)?.converted == "the build still fails ")
  #expect(
    LayoutDetection.detect(before: "hello l;ylfu 8iy[ ", mode: .auto)?.converted == "สวัสดี ครับ ")
}

@Test @MainActor func manualBridgeRequiresSingleSpacesAndConfirmedAnchors() {
  let ambiguous = [
    "me", "ok", "a", "I", "in", "to", "is", "on", "of", "at", "no", "so", "do", "go", "we", "it",
    "my", "lo", "mo",
  ]
  for middle in ambiguous + ["]'", "=,"] {
    let text = "l;ylfu \(middle)\u{00A0}8iy["
    let span = LayoutDetection.conversionSpan(before: text, truncated: false)
    #expect(span?.range.location == 0, "\(text)")
    #expect(span?.extended == true, "\(text)")
  }
  for middle in ambiguous {
    let text = mistyped("send \(middle) file", on: .thai)
    let span = LayoutDetection.conversionSpan(before: text, truncated: false)
    #expect(span?.range.location == 0, "\(text)")
    #expect(span?.extended == true, "\(text)")
  }

  for middle in [
    "hello", "me ok", "12:30", "/goal", "$scrutinize", "@file", "helloครับ", " me", "me ", "me\t",
  ] {
    let prefix = "l;ylfu \(middle) "
    let span = LayoutDetection.conversionSpan(before: prefix + "8iy[", truncated: false)
    #expect(span?.range.location == prefix.utf16.count, "\(prefix)")
    #expect(span?.extended == false, "\(prefix)")
  }
  let prefix = "l;ylfu me "
  #expect(
    LayoutDetection.conversionSpan(before: prefix + "hello", truncated: false)?.range.location
      == prefix.utf16.count)
  #expect(
    LayoutDetection.conversionSpan(before: mistyped("send me file", on: .thai), truncated: true)?
      .range.location == mistyped("send me ", on: .thai).utf16.count)
}

@Test @MainActor func richEditorBoundariesAndAccuracyGuardsReachSwiftDetection() {
  for marker in ["\u{200B}", "\u{FFFC}", "\u{FEFF}"] {
    let prefix = "🙂 l;ylfu \(marker)"
    let text = prefix + "8iy[\u{00A0}"
    let span = LayoutDetection.conversionSpan(before: text, truncated: true)
    #expect(span?.range == NSRange(location: prefix.utf16.count, length: 5))
    #expect(span?.extended == false)
    for mode in [DetectionMode.auto, .suggest] {
      let candidate = LayoutDetection.detect(before: text, mode: mode, truncated: true)
      #expect(candidate?.range == span?.range)
      #expect(candidate?.converted == "ครับ\u{00A0}")
    }
  }
  for ending in ["  ", " \u{00A0}", "\u{00A0} ", "\u{00A0}\u{00A0}"] {
    #expect(LayoutDetection.detect(before: "l;ylfu" + ending, mode: .auto) == nil)
    #expect(LayoutDetection.conversionSpan(before: "l;ylfu" + ending, truncated: false) == nil)
  }
}

@Test @MainActor func typedQuotesPreservesQuotesWithCombiningMarks() {
  let text = "‘\u{301} ’\u{0E48} ‘งาน’"
  #expect(LayoutDetection.typedQuotes(text) == "‘\u{301} ’\u{0E48} 'งาน'")
}

@Test(arguments: [
  ("‘ko ", "งาน "),
  ("l’lyp ", "สงสัย "),
  ("’’ ", "งง "),
  ("-v’", "ของ"),
  ("it’s l;ylfu ", "it’s สวัสดี "),
  ("don’t 8iy[ ", "don’t ครับ "),
  // Quotes around a word look the same as ง at both ends, with curly and with straight quotes.
  ("‘l;ylfu’", "งสวัสดีง"),
])
@MainActor func manualConversionReadsSmartQuotesAsTheKeyThatTypedThem(
  typed: String, expected: String
) async {
  // macOS turns the typed `'`, the key for ง, into a curly quote after a Space or a pause.
  let (field, commands) = commandFixture(typed)
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == expected)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == typed)
}

@Test(arguments: [
  ("mew’ko 8iy[", KeyboardLayout.english, "ทำไงาน ครับ"),
  ("“l;ylfu”", .english, "“สวัสดี”"),
  ("ไนพา’", .thai, "work’"),
  ("hello’ ครับ 8iy[", .english, "hello’ ครับ ครับ"),
])
@MainActor func selectionReadsOnlySmartSingleQuotesFromTheEnglishLayoutAsKeys(
  typed: String, layout: KeyboardLayout, expected: String
) {
  let result = LayoutDetection.manualConversion(
    typed, activeKeyboardID: layout.rawValue, preservingLiterals: true, isSelection: true)
  #expect(result?.text == expected)
}
