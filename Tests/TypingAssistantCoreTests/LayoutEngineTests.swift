import Foundation
import Testing

@testable import TypingAssistantCore

private func shippedEngine() throws -> LayoutEngine { try #require(LayoutEngine.shipped()) }

private func shippedData() throws -> Data {
  let url = LayoutDetection.resourceBundle.url(
    forResource: "engine", withExtension: "bin", subdirectory: "LayoutEngine")
  return try Data(contentsOf: #require(url))
}

private struct RecordedRow {
  let question: LayoutQuestion
  let answer: LayoutAnswer
}

/// Nil stands for a new session. The columns are described at the top of the file.
private func recordedRows() throws -> [RecordedRow?] {
  let url = try #require(Bundle.module.url(forResource: "layout-engine", withExtension: "tsv"))
  let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
  return try lines.filter { !$0.hasPrefix("#") }.map { line in
    guard line != "reset" else { return nil }
    let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    let layouts = fields[5] == "-" ? nil : fields[5].map { layout(String($0)) }
    let question = LayoutQuestion(
      text: unescaped(fields[6]), layouts: layouts, activeLayout: try #require(layout(fields[1])),
      caret: Int(fields[2]), mode: fields[0] == "auto" ? .auto : .suggest, app: fields[3],
      field: fields[4])
    let corrections = try stride(from: 10, to: fields.count, by: 7).map {
      try recordedCorrection(fields, at: $0)
    }
    return RecordedRow(
      question: question,
      answer: LayoutAnswer(
        corrections: corrections, nextLayout: layout(fields[7]),
        sentence: try #require(range(fields[8])), activeSentence: range(fields[9])))
  }
}

private func recordedCorrection(_ fields: [String], at start: Int) throws -> LayoutCorrection {
  let wordRange = try #require(range(fields[start]))
  let typedIn = try #require(layout(fields[start + 1]))
  let confidence = try #require(Double(fields[start + 2]))
  let sentence = try #require(range(fields[start + 4]))
  return LayoutCorrection(
    range: wordRange, replacement: unescaped(fields[start + 6]), typedIn: typedIn,
    confidence: confidence, isCertain: fields[start + 3] == "1", reason: fields[start + 5],
    sentence: sentence)
}

private func layout(_ name: String) -> KeyboardLayout? {
  switch name {
  case "en", "e": .english
  case "th", "t": .thai
  default: nil
  }
}

private func range(_ text: String) -> NSRange? {
  let ends = text.components(separatedBy: "..").compactMap(Int.init)
  return ends.count == 2 ? NSRange(location: ends[0], length: ends[1] - ends[0]) : nil
}

private func unescaped(_ text: String) -> String {
  var scalars = String.UnicodeScalarView()
  var iterator = text.unicodeScalars.makeIterator()
  while let scalar = iterator.next() {
    guard scalar == "\\", let next = iterator.next() else {
      scalars.append(scalar)
      continue
    }
    switch next {
    case "t": scalars.append("\t")
    case "n": scalars.append("\n")
    case "r": scalars.append("\r")
    default: scalars.append(next)
    }
  }
  return String(scalars)
}

/// `String` equality ignores how a letter is composed, positions do not.
private func isSame(_ actual: LayoutAnswer, as wanted: LayoutAnswer) -> Bool {
  actual.nextLayout == wanted.nextLayout && actual.sentence == wanted.sentence
    && actual.activeSentence == wanted.activeSentence
    && actual.corrections.count == wanted.corrections.count
    && zip(actual.corrections, wanted.corrections).allSatisfy { actual, wanted in
      actual.range == wanted.range && actual.typedIn == wanted.typedIn
        && Array(actual.replacement.utf16) == Array(wanted.replacement.utf16)
        && abs(actual.confidence - wanted.confidence) < 1e-9
        && actual.isCertain == wanted.isCertain && actual.reason == wanted.reason
        && actual.sentence == wanted.sentence
    }
}

@Test func layoutEngineAnswersLikeTheFrozenEngine() async throws {
  let engine = try shippedEngine()
  var asked = 0
  for (index, row) in try recordedRows().enumerated() {
    guard let row else {
      await engine.reset()
      continue
    }
    let answer = try #require(await engine.analyze(row.question), "row \(index)")
    #expect(isSame(answer, as: row.answer), "row \(index): \(row.question) gave \(answer)")
    asked += 1
  }
  #expect(asked > 1000)
}

@Test func layoutEngineVersionNamesTheFrozenEngine() throws {
  let url = try #require(Bundle.module.url(forResource: "layout-engine", withExtension: "tsv"))
  let head = try #require(String(contentsOf: url, encoding: .utf8).split(separator: "\n").first)
  let version = try shippedEngine().version
  let frozen = try #require(version.split(separator: "(").last?.dropLast())
  #expect(frozen.count == 12 && head.contains(frozen))
}

@Test func layoutEngineIsOffWithoutIntactData() throws {
  #expect(LayoutEngine(data: Data()) == nil)
  #expect(LayoutEngine(data: Data("PIML".utf8)) == nil)
  var data = try shippedData()
  #expect(LayoutEngine(data: data.dropLast()) == nil)
  data[data.count / 3] ^= 1
  #expect(LayoutEngine(data: data) == nil)
  data[data.count / 3] ^= 1
  #expect(LayoutEngine(data: data) != nil)
  let elsewhere = try #require(Bundle(path: "/System/Library/Frameworks/Foundation.framework"))
  #expect(LayoutEngine.shipped(in: elsewhere) == nil)
}

@Test(arguments: [
  // Before the wrong text, the wrong text, what was meant, and the layout it was typed in.
  ("", "l;ylfu", "สวัสดี", KeyboardLayout.english),
  ("🙂 ", "l;ylfu", "สวัสดี", .english),
  ("👩🏽‍💻👨‍👩‍👧 ", "ohemujouh", "น้ำที่นี้", .english),
  ("cafe\u{301} e\u{301}\u{302} ", "l;ylfu", "สวัสดี", .english),
  ("ที่นี่ ผู้ใหญ่ ", "l;ylfu", "สวัสดี", .english),
  ("ok ", "้ฟอำ", "have", .thai),
  ("🇹🇭 ", "ะ้ฟืาห", "thanks", .thai),
])
func layoutEnginePositionsAreUTF16(
  before: String, wrong: String, meant: String, typedIn: KeyboardLayout
) async throws {
  let engine = try shippedEngine()
  let text = before + wrong
  let place = NSRange(location: before.utf16.count, length: wrong.utf16.count)
  for mode in [DetectionMode.auto, .suggest] {
    let layouts =
      Array(repeating: KeyboardLayout?.none, count: before.utf16.count)
      + Array(repeating: typedIn, count: wrong.utf16.count)
    let question = LayoutQuestion(
      text: text, layouts: layouts, activeLayout: typedIn, mode: mode, app: "a", field: "f")
    let answer = try #require(await engine.analyze(question))
    let correction = try #require(answer.corrections.first)
    #expect(answer.corrections.count == 1)
    #expect(correction.range == place)
    #expect(correction.typedIn == typedIn)
    #expect(correction.replacement.utf16.count == place.length)
    // A mark at the start belongs to the letter before it for `Character`, but not here.
    let replaced = (text as NSString).replacingCharacters(in: place, with: correction.replacement)
    #expect(Array(replaced.utf16) == Array((before + meant).utf16))
    var native = text
    native.replaceSubrange(
      try #require(Range(correction.range, in: text)), with: correction.replacement)
    #expect(Array(native.utf16) == Array(replaced.utf16))
  }
}

@Test func layoutEngineKeepsPositionsBehindHalfAnEmoji() async throws {
  // Accessibility can hand over half a surrogate pair. Swift turns it into one other unit.
  let units: [unichar] = [0xD83D, 0x20] + Array("l;ylfu".utf16)
  let text = NSString(characters: units, length: units.count) as String
  let engine = try shippedEngine()
  let answer = try #require(
    await engine.analyze(LayoutQuestion(text: text, activeLayout: .english, mode: .auto)))
  #expect(answer.corrections.map(\.range) == [NSRange(location: 2, length: 6)])
}

@Test func layoutEngineRefusesContradictingQuestions() async throws {
  let engine = try shippedEngine()
  let question = LayoutQuestion(text: "ที่ l;ylfu", activeLayout: .english, mode: .suggest)
  var wrong = question
  wrong.caret = -1
  #expect(await engine.analyze(wrong) == nil)
  wrong.caret = question.text.utf16.count + 1
  #expect(await engine.analyze(wrong) == nil)
  wrong.caret = question.text.utf16.count
  #expect(await engine.analyze(wrong) != nil)
  // One entry for each `Character` instead of each unit.
  wrong.layouts = Array(repeating: .english, count: question.text.count)
  #expect(question.text.count != question.text.utf16.count)
  #expect(await engine.analyze(wrong) == nil)
}

@Test func layoutEnginesKeepTheirHistoriesApart() async throws {
  // Typed key by key at the same time, each answer depends on the keys before it.
  let texts = ["l;ylfu8iy[ hello", "ohemujouh git", "please gik0twx"]
  @Sendable func type(_ text: String, on engine: LayoutEngine) async -> [LayoutAnswer?] {
    var answers: [LayoutAnswer?] = []
    for count in 1...text.count {
      let question = LayoutQuestion(
        text: String(text.prefix(count)), activeLayout: .english, mode: .suggest)
      answers.append(await engine.analyze(question))
      await Task.yield()
    }
    return answers
  }
  var alone: [[LayoutAnswer?]] = []
  for text in texts { alone.append(await type(text, on: try shippedEngine())) }
  #expect(alone.allSatisfy { $0.last??.corrections.isEmpty == false })
  let engines = try texts.map { _ in try shippedEngine() }
  let together = await withTaskGroup(of: (Int, [LayoutAnswer?]).self) { group in
    for index in texts.indices {
      group.addTask { (index, await type(texts[index], on: engines[index])) }
    }
    return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
  }
  for index in texts.indices { #expect(together[index] == alone[index]) }
}
