import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test @MainActor func voiceCancellationIgnoresLateResults() async throws {
  let field = TestField("Private draft 👩🏽‍💻 ")
  var events: [DiagnosticEvent] = []
  let session = VoiceSession(field: field, record: { events.append($0) })
  let id = try #require(session.begin(engine: .apple))
  await session.receive(.partial("ลับ 10:30"), for: id)
  #expect(field.view.string == "Private draft 👩🏽‍💻 ลับ 10:30")
  session.cancel()
  await session.receive(.final("late result"), for: id)
  #expect(field.view.string == "Private draft 👩🏽‍💻 ลับ 10:30")
  #expect(events.compactMap(\.status) == ["inserted", "cancelled"])
  #expect(events.allSatisfy { $0.traceID == id })
  let encoded = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
  for sample in ["Private", "ลับ", "10:30", "late result"] {
    #expect(!encoded.contains(sample))
  }
}

// The utterances and markers follow callback logs of on-device recognition with a pause in it.
@Test @MainActor func appleVoiceKeepsEarlierSpeechAfterAPause() async throws {
  let field = TestField("Note: ")
  let voice = VoiceSession(field: field)
  let id = try #require(voice.begin(engine: .apple))
  var transcript = AppleTranscript()
  let results: [(String, Range<TimeInterval>?)] = [
    ("Check the pipeline", nil), ("Check the pipeline.", 0.3..<1.4), ("Then", nil),
    ("Then merge it", nil),
  ]
  for (heard, spoken) in results {
    await voice.receive(.partial(transcript.add(heard, spoken: spoken)), for: id)
  }
  await voice.receive(.final(transcript.add("Then merge it.", spoken: 3.2..<4)), for: id)
  #expect(field.view.string == "Note: Check the pipeline. Then merge it.")
  #expect(await voice.undo())
  #expect(field.view.string == "Note: ")
}

@Test func appleTranscriptNeverRepeatsARevisedUtterance() {
  var transcript = AppleTranscript()
  for heard in ["ส่ง", "ส่งรายงาน", "ส่งรายงานวันนี้"] {
    #expect(transcript.add(heard, spoken: 0.3..<1.4) == heard)
  }
  #expect(transcript.add("", spoken: 0.3..<1.4) == "ส่งรายงานวันนี้")
  #expect(transcript.add("แล้วโทรหาผม", spoken: nil) == "ส่งรายงานวันนี้ แล้วโทรหาผม")
  // The final result can change the last words, or drop some.
  for final in ["แล้วโทรหาแม่", "แล้วโทร"] {
    _ = transcript.add("แล้วโทรหาผม", spoken: 3.2..<4)
    #expect(transcript.add(final, spoken: 3.2..<4.1) == "ส่งรายงานวันนี้ " + final)
  }
  // The next utterance can start with the same words. Only its time tells them apart.
  #expect(transcript.add("แล้วโทรหาเขาด้วย", spoken: nil) == "ส่งรายงานวันนี้ แล้วโทรหาเขาด้วย")
  #expect(
    transcript.add("แล้วโทรหาเขาด้วย", spoken: 5..<5.8) == "ส่งรายงานวันนี้ แล้วโทร แล้วโทรหาเขาด้วย")
  // An utterance too short for a partial result still counts.
  #expect(transcript.add("ครับ", spoken: 6..<6.2) == "ส่งรายงานวันนี้ แล้วโทร แล้วโทรหาเขาด้วย ครับ")
  // A repeated result counts once, also when its utterance has no length.
  transcript = AppleTranscript()
  for _ in 0..<2 { #expect(transcript.add("ครับ", spoken: 5..<5) == "ครับ") }
}

@Test(arguments: [false, true]) @MainActor
func voiceKeepsListeningWhenTheAppAnswersTooLate(afterEdit: Bool) async throws {
  let field = TestField("draft ")
  let voice = VoiceSession(field: field)
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.partial("first"), for: id)
  if afterEdit { voice.followCaret() }
  func check(late: Bool) {
    FocusedElement.withInputBudget {
      if late {
        _ = FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
          FocusedElement.query(AXUIElementCreateApplication(999_995)) { .cannotComplete }
        }
      }
      field.exposesContext = !late
      voice.validateContext()
      field.exposesContext = true
    }
  }
  check(late: true)
  try #require(voice.isActive)
  check(late: false)
  await voice.receive(.partial(afterEdit ? " second" : "first second"), for: id)
  #expect(field.view.string == "draft first second")
  field.origin = UUID()
  check(late: true)
  #expect(voice.isActive)
  check(late: false)
  #expect(!voice.isActive)
}

@Test @MainActor func voiceRevisesOnlyTheChangingSuffixAndIgnoresLateText() async throws {
  let field = TestField("เดิม  |ท้าย")
  field.view.setSelectedRange(NSRange(location: 6, length: 0))
  var events: [DiagnosticEvent] = []
  let session = VoiceSession(field: field, record: { events.append($0) })
  let id = try #require(session.begin(engine: .lomasub))
  await session.receive(.ready, for: id)
  await session.receive(.partial("รุ่น 2.3 👨‍👧 ส่"), for: id)
  let marker = NSAttributedString.Key("original")
  field.view.textStorage?.addAttribute(marker, value: true, range: NSRange(location: 7, length: 1))
  await session.receive(.partial("รุ่น 2.3 👨‍👧 ส่ง PDF"), for: id)
  await session.receive(.final("รุ่น 2.3 👨‍👧 ส่ง PDF 10:30"), for: id)
  await session.receive(.partial("late"), for: id)
  #expect(field.view.string == "เดิม  รุ่น 2.3 👨‍👧 ส่ง PDF 10:30|ท้าย")
  #expect(field.view.textStorage?.attribute(marker, at: 7, effectiveRange: nil) != nil)
  #expect(events.compactMap(\.status) == ["ready", "inserted", "replaced"])
}

@Test @MainActor func voiceRevisesFromTheLastExactCharacterBoundary() async throws {
  let prefix = "ลอง 👋 "
  for (old, new) in [
    ("", "ดี"), ("ก", "กิ"), ("กิ", "กิ้"), ("👨", "👨‍💻"), ("\r", "\r\n"),
    ("é", "e\u{301}!"), ("e\u{301}", "é"), ("cat", "dog"), ("ท้าย", ""),
  ] {
    let field = TestField("draft ")
    let voice = VoiceSession(field: field)
    let id = try #require(voice.begin(engine: .apple))
    await voice.receive(.partial(prefix + old), for: id)
    var writes: [NSRange] = []
    field.axWrite = { [unowned field] range, text in
      writes.append(range)
      field.view.insertText(text, replacementRange: range)
    }
    await voice.receive(.final(prefix + new), for: id)
    #expect(writes == [NSRange(location: ("draft " + prefix).utf16.count, length: old.utf16.count)])
    #expect(field.view.string.utf16.elementsEqual(("draft " + prefix + new).utf16))
  }
}

@Test @MainActor func voiceRejectsUnsafeTargetsAndUnverifiedWrites() async throws {
  for problem in ["secure", "selection", "unreadable", "changed", "unverified", "moved"] {
    let field = TestField("draft ")
    if problem == "secure" { field.protected = true }
    if problem == "selection" { field.selectText("draft") }
    if problem == "unreadable" { field.canReadRange = false }
    var events: [DiagnosticEvent] = []
    let session = VoiceSession(field: field, record: { events.append($0) })
    let start = session.begin(engine: .apple)
    if ["secure", "selection", "unreadable"].contains(problem) {
      #expect(start == nil)
      #expect(events.last?.status == "blocked")
      continue
    }
    let id = try #require(start)
    await session.receive(.partial("cat"), for: id)
    if problem == "moved" { field.origin = UUID() }
    if problem == "changed" {
      field.view.string = "draft hat"
      field.view.setSelectedRange(NSRange(location: 9, length: 0))
    }
    if problem == "unverified" {
      field.replacementDelay = .milliseconds(1)
      field.corruptsReplacement = true
    }
    await session.receive(.partial("cats"), for: id)
    field.replacementDelay = nil
    await session.receive(.final("catfish"), for: id)
    #expect(
      field.view.string
        == (problem == "changed" ? "draft hat" : problem == "moved" ? "draft cat" : "draft cats!"))
    #expect(events.last?.status == (problem == "unverified" ? "unverified" : "stale"))
  }
}

@Test @MainActor func voiceKeepsSpeechDuringSilenceAndOnlyDropsIsolatedHesitations() async throws {
  for (raw, expected) in [
    ("เอ่อ ส่ง API 2.3  ตอน 10:30", "ส่ง API 2.3  ตอน 10:30"),
    ("น้ำเอ่อล้น เอ่อ อีกแล้ว", "น้ำเอ่อล้น อีกแล้ว"),
    ("เขาบอกว่า “เอ่อ ไปก่อน” และคำว่า เอ่อ", "เขาบอกว่า “เอ่อ ไปก่อน” และคำว่า เอ่อ"),
    ("น้ำ เอ่อ ล้น", "น้ำ เอ่อ ล้น"),
    ("พูดว่า \"ลอง เอ่อ คำนี้\" ได้ไหม", "พูดว่า \"ลอง เอ่อ คำนี้\" ได้ไหม"),
    ("เอ่อ", ""),
  ] {
    let field = TestField("Intro ")
    var events: [DiagnosticEvent] = []
    let session = VoiceSession(field: field, record: { events.append($0) })
    let id = try #require(session.begin(engine: .lomasub))
    await session.receive(.partial(raw), for: id)
    #expect(field.view.string == "Intro " + expected)
    await session.receive(.partial(""), for: id)
    await session.receive(.final(""), for: id)
    #expect(field.view.string == "Intro " + expected)
    #expect(events.last?.status == (expected.isEmpty ? "noText" : "replaced"))
  }
}

@Test @MainActor func voiceSerializesSlowReadbackAndPrefersTheFinalResult() async throws {
  let field = TestField("เดิม ")
  field.replacementDelay = .milliseconds(30)
  var observed: [String] = []
  field.onReplacement = { observed.append(field.view.string) }
  let session = VoiceSession(field: field)
  let id = try #require(session.begin(engine: .apple))
  let first = Task { await session.receive(.partial("Hello"), for: id) }
  for _ in 0..<100 where !field.replacementStarted { await Task.yield() }
  try #require(field.replacementStarted)
  await session.receive(.partial("Hello again"), for: id)
  await session.receive(.final("Hello Earth"), for: id)
  await session.receive(.partial("stale"), for: id)
  await first.value
  #expect(observed == ["เดิม Hello", "เดิม Hello Earth"])
  #expect(field.view.string == "เดิม Hello Earth")
}

@Test @MainActor func voiceFailureDuringReadbackStopsLateRecognition() async throws {
  let field = TestField("Draft ")
  field.replacementDelay = .milliseconds(30)
  var events: [DiagnosticEvent] = []
  let session = VoiceSession(field: field, record: { events.append($0) })
  let id = try #require(session.begin(engine: .apple))
  let first = Task { await session.receive(.partial("first"), for: id) }
  for _ in 0..<100 where !field.replacementStarted { await Task.yield() }
  try #require(field.replacementStarted)
  await session.receive(.failure(.microphoneUnavailable), for: id)
  session.followCaret()
  await session.receive(.partial("late"), for: id)
  await session.receive(.final("late final"), for: id)
  await first.value
  #expect(!session.isActive)
  #expect(field.view.string == "Draft first")
  #expect(events.last?.status == "microphoneUnavailable")
  #expect(session.failure == .microphoneUnavailable)

  field.replacementDelay = nil
  let next = try #require(session.begin(engine: .apple))
  await session.receive(.final(" next"), for: next)
  #expect(field.view.string == "Draft first next")
  #expect(session.failure == nil)
}

@Test(arguments: ["", "ก่อน\n"]) @MainActor
func voiceRevisesAndUndoesAPlaceholderLine(prefix: String) async throws {
  let field = TestField(prefix + "\n")
  field.view.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
  field.forDictation = true
  field.keyboardEvents = { [unowned field] event in
    guard event.type == .keyDown else { return true }
    if event.getIntegerValueField(.keyboardEventKeycode) == 51 {
      field.view.deleteBackward(nil)
      if field.view.string == prefix {
        field.view.string = prefix + "\n"
        field.view.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
      }
    } else {
      if field.view.string == prefix + "\n" {
        field.view.setSelectedRange(NSRange(location: prefix.utf16.count, length: 1))
      }
      field.insert(NSEvent(cgEvent: event)!.characters!)
    }
    return true
  }
  let voice = VoiceSession(field: field)
  let id = try #require(voice.begin(engine: .lomasub))
  await voice.receive(.partial("รบกวนเช็ก API แล้วส่ง PDF"), for: id)
  try #require(voice.isActive)
  #expect(field.view.string == prefix + "รบกวนเช็ก API แล้วส่ง PDF")
  await voice.receive(.final("รบกวนเช็ก API แล้วส่ง PDF ให้ทีม"), for: id)
  #expect(field.view.string == prefix + "รบกวนเช็ก API แล้วส่ง PDF ให้ทีม")
  #expect(await voice.undo())
  #expect(field.view.string == prefix + "\n")
}

@Test(arguments: ["X", "ก่อน\n", "\n\n"]) @MainActor
func voiceRejectsTheLossOfARealSuffix(text: String) async throws {
  let field = TestField(text)
  let position = text == "ก่อน\n" ? "ก่อน".utf16.count : 0
  field.view.setSelectedRange(NSRange(location: position, length: 0))
  field.forDictation = true
  var submissions = 0
  field.keyboardEvents = { [unowned field] event in
    guard event.type == .keyDown else { return true }
    submissions += 1
    field.view.setSelectedRange(NSRange(location: position, length: 1))
    field.insert(NSEvent(cgEvent: event)!.characters!)
    return true
  }
  var events: [DiagnosticEvent] = []
  let voice = VoiceSession(field: field, record: { events.append($0) })
  let id = try #require(voice.begin(engine: .lomasub))
  await voice.receive(.partial("ทดสอบ"), for: id)
  await voice.receive(.final("ทดสอบอีกครั้ง"), for: id)
  #expect(events.map(\.status) == ["unverified"])
  #expect(submissions == 1)
  #expect(!voice.canUndo)
}

@Test(arguments: [false, true]) @MainActor
func voiceRechecksTheSessionWhenReleasingOption(cancel: Bool) async throws {
  let field = TestField("ก่อน\n")
  let voice = VoiceSession(field: field)
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.partial("keep draft"), for: id)
  field.forDictation = true
  var polls = 0
  field.keyboardModifiers = { [unowned voice] in
    polls += 1
    if polls == 1 { return .maskAlternate }
    if cancel { voice.cancel() }
    return []
  }
  var requests: [NSRange] = []
  field.beforeSelect = { requests.append($0) }
  var writes = 0
  field.keyboardEvents = { [unowned field] event in
    if event.type == .keyDown {
      writes += 1
      field.insert(NSEvent(cgEvent: event)!.characters!)
    }
    return true
  }
  await voice.receive(.partial("keep final"), for: id)
  #expect(!Task.isCancelled && polls == 2)
  #expect(voice.isActive == !cancel)
  #expect(requests == (cancel ? [] : [NSRange(location: "ก่อน\nkeep ".utf16.count, length: 5)]))
  #expect(writes == (cancel ? 0 : 1))
  #expect(voice.preview?.text == (cancel ? nil : "keep final"))
  voice.cancel()
  field.insert("x")
  #expect(field.view.string == (cancel ? "ก่อน\nkeep draftx" : "ก่อน\nkeep finalx"))
}

@Test @MainActor func voiceEscapeBeforeDirectSelectionKeepsTheDraftAtTheCaret() async throws {
  let field = TestField("ก่อน ")
  let voice = VoiceSession(field: field)
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.partial("keep draft"), for: id)
  #expect(field.view.string == "ก่อน keep draft")
  field.forDictation = true
  field.axRefusal = .selectedText
  field.keyboardEvents = { _ in
    Issue.record("A cancelled Voice revision cannot type")
    return false
  }
  var requests: [NSRange] = []
  field.beforeSelect = { requests.append($0) }
  field.readCharacterCount = { [unowned field, unowned voice] in
    if voice.isActive { voice.cancel() }
    return field.view.string.utf16.count
  }
  await voice.receive(.partial("keep final"), for: id)
  #expect(!voice.isActive && !Task.isCancelled)
  #expect(requests.isEmpty)
  field.insert("x")
  #expect(field.view.string == "ก่อน keep draftx")
}

@Test(arguments: ["otherField", "secure"])
@MainActor func voiceDoesNotResumeAfterLosingTheTargetDuringReadback(change: String) async throws {
  let field = TestField("draft ")
  let origin = field.origin
  field.replacementDelay = .milliseconds(30)
  let voice = VoiceSession(field: field)
  let id = try #require(voice.begin(engine: .apple))
  let first = Task { await voice.receive(.partial("first"), for: id) }
  for _ in 0..<100 where !field.replacementStarted { await Task.yield() }
  try #require(field.replacementStarted)
  if change == "secure" { field.protected = true } else { field.origin = UUID() }
  voice.validateContext()
  field.protected = false
  field.origin = origin
  await first.value
  await voice.receive(.final("late"), for: id)
  #expect(field.view.string == "draft first")
  #expect(!voice.canUndo)
}

@Test @MainActor func voiceCaretMoveCannotHideAnUnverifiedWrite() async throws {
  let field = TestField("draft ")
  field.replacementDelay = .milliseconds(10)
  field.dropsReplacement = true
  var events: [DiagnosticEvent] = []
  let voice = VoiceSession(field: field, record: { events.append($0) })
  let id = try #require(voice.begin(engine: .lomasub))
  let first = Task { await voice.receive(.partial("missing"), for: id) }
  for _ in 0..<100 where !field.replacementStarted { await Task.yield() }
  try #require(field.replacementStarted)
  voice.followCaret()
  field.view.moveLeft(nil)
  field.replacementDelay = nil
  await voice.receive(.final("next"), for: id)
  await first.value
  #expect(field.view.string == "draft ")
  #expect(events.compactMap(\.status) == ["unverified"])
  #expect(!voice.canUndo)
}

@Test @MainActor func voiceEscapeDuringWriteKeepsTheDraftAndSubsequentEdits() async throws {
  for edited in [true, false] {
    let field = TestField("original ")
    field.replacementDelay = .milliseconds(20)
    let session = VoiceSession(field: field)
    let id = try #require(session.begin(engine: .apple))
    let first = Task { await session.receive(.partial("spoken"), for: id) }
    for _ in 0..<100 where !field.replacementStarted { await Task.yield() }
    try #require(field.replacementStarted)
    if edited { field.onReplacement = { field.insert(" typed") } }
    session.cancel()
    await first.value
    #expect(field.view.string == (edited ? "original spoken typed" : "original spoken"))
  }
}

@Test @MainActor func voiceUndoOnlyRemovesTheFinishedUtteranceWhileItIsStillCurrent() async throws {
  for changed in [true, false] {
    let field = TestField("ร่างเดิม ")
    let voice = VoiceSession(field: field)
    let id = try #require(voice.begin(engine: .apple))
    await voice.receive(.partial("ฉัน"), for: id)
    await voice.receive(.final("ฉันเป็น Earth"), for: id)
    if changed { field.insert("!") }
    #expect(await voice.undo() == !changed)
    #expect(field.view.string == (changed ? "ร่างเดิม ฉันเป็น Earth!" : "ร่างเดิม "))
    #expect(await !voice.undo())
  }
}

@Test @MainActor func voiceStopsAtPrivacyBoundariesAndReportsFailuresOnce() async throws {
  for reason in ["return", "failure", "secure", "tap"] {
    let field = TestField("Hello")
    var events: [DiagnosticEvent] = []
    let session = VoiceSession(
      field: field, record: { events.append($0) }, mayWrite: { reason != "tap" })
    let id = try #require(session.begin(engine: .apple))
    switch reason {
    case "return": session.interrupt()
    case "failure": await session.receive(.failure(.microphonePermission), for: id)
    case "secure":
      field.protected = true
      session.validateContext()
      field.protected = false
    default: break
    }
    await session.receive(.final("late"), for: id)
    #expect(field.view.string == "Hello")
    #expect(!session.isActive)
    #expect(events.compactMap(\.status) == [reason == "failure" ? "microphonePermission" : "stale"])
  }
}

@Test(arguments: [true, false]) @MainActor
func voiceUndoRechecksInvalidationAfterWaitingForModifiers(interrupted: Bool) async throws {
  let field = TestField("prefix\n")
  let session = VoiceSession(field: field)
  let id = try #require(session.begin(engine: .apple))
  await session.receive(.final("spoken"), for: id)
  field.forDictation = true
  var waiting = false
  field.keyboardModifiers = { [unowned session] in
    if waiting {
      if interrupted { session.invalidateUndo() }
      return []
    }
    waiting = true
    return .maskCommand
  }
  field.keyboardEvents = { [unowned field] event in
    if event.type == .keyDown { field.view.deleteBackward(nil) }
    return true
  }
  #expect(await session.undo() == !interrupted)
  #expect(waiting)
  #expect(field.view.string == (interrupted ? "prefix\nspoken" : "prefix\n"))
  #expect(!session.canUndo)
}

@Test @MainActor func repeatedVoiceUndoKeepsTheFirstDeletionWhileModifiersAreHeld() async throws {
  let field = TestField("prefix\n")
  let session = VoiceSession(field: field)
  let id = try #require(session.begin(engine: .apple))
  await session.receive(.final("spoken"), for: id)
  field.forDictation = true
  var waiting = false
  let held = Changing(true)
  var deletions = 0
  field.keyboardModifiers = {
    waiting = true
    return held.value ? .maskCommand : []
  }
  field.keyboardEvents = { [unowned field] event in
    if event.type == .keyDown {
      deletions += 1
      field.view.deleteBackward(nil)
    }
    return true
  }
  let first = Task { await session.undo() }
  let deadline = ContinuousClock.now.advanced(by: .seconds(1))
  while !waiting && ContinuousClock.now < deadline { await Task.yield() }
  try #require(waiting)
  // AppDelegate routes another Undo to Voice only while it retains the request.
  if session.canUndo {
    #expect(await session.undo())
  } else {
    session.invalidateUndo()
  }
  held.value = false
  #expect(await first.value)
  #expect(deletions == 1 && field.view.string == "prefix\n")
  #expect(!session.canUndo)
}

@Test(arguments: ["timeout", "expired", "unverified"]) @MainActor
func voiceUndoRetriesOnlyAnUnsentDeletionWithinItsOriginalDeadline(outcome: String) async throws {
  let field = TestField("prefix\n")
  let duration: Duration = outcome == "expired" ? .milliseconds(30) : .seconds(60)
  let session = VoiceSession(field: field, undoDuration: duration)
  let id = try #require(session.begin(engine: .apple))
  await session.receive(.final("spoken"), for: id)
  field.forDictation = true
  var deletions = 0
  field.keyboardModifiers = { outcome == "unverified" ? [] : .maskCommand }
  field.keyboardEvents = { [unowned field] event in
    if event.type == .keyDown {
      deletions += 1
      if outcome != "unverified" { field.view.deleteBackward(nil) }
    }
    return event.type == .keyDown || outcome != "unverified"
  }
  #expect(await !session.undo())
  #expect(field.view.string == "prefix\nspoken")
  #expect(deletions == (outcome == "unverified" ? 1 : 0))
  #expect(session.canUndo == (outcome == "timeout"))
  field.keyboardModifiers = { [] }
  #expect(await session.undo() == (outcome == "timeout"))
  #expect(await !session.undo())
  #expect(deletions == (outcome == "expired" ? 0 : 1))
  #expect(field.view.string == (outcome == "timeout" ? "prefix\n" : "prefix\nspoken"))
}

@Test @MainActor func dictationNeverPressesReturnInATerminal() async throws {
  let field = TestField("% ")
  field.isTerminal = true
  field.forDictation = true
  field.useKeyboardTransport()
  let session = VoiceSession(field: field)
  let id = try #require(session.begin(engine: .lomasub))
  await session.receive(.partial("echo one\n"), for: id)
  #expect(field.view.string == "% echo one ")
  await session.receive(.final("echo one\necho two"), for: id)
  #expect(field.view.string == "% echo one echo two")
}

@Test @MainActor func voiceUndoExpiresWithoutAdditionalInput() async throws {
  let field = TestField("Test ")
  let session = VoiceSession(field: field, undoDuration: .milliseconds(30))
  let id = try #require(session.begin(engine: .apple))
  await session.receive(.final("done"), for: id)
  #expect(session.canUndo)
  try await Task.sleep(for: .milliseconds(70))
  #expect(!session.canUndo)
  #expect(await !session.undo())
  #expect(field.view.string == "Test done")
}

@Test @MainActor func voiceDiagnosticsMeasureFirstInsertionWithoutExportingSpeech() async throws {
  let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let log = DiagnosticLog(directory: folder)
  let field = TestField("privateDraft")
  var events: [DiagnosticEvent] = []
  let voice = VoiceSession(field: field, record: { events.append($0) })
  let id = try #require(voice.begin(engine: .lomasub))
  await voice.receive(.ready, for: id)
  try await Task.sleep(for: .milliseconds(20))
  await voice.receive(.partial("privateSpeech"), for: id)
  await voice.receive(.final("privateSpeech 2"), for: id)
  #expect(events.map(\.model) == ["lomasub", "lomasub", "lomasub"])
  #expect((events.first(where: { $0.status == "inserted" })?.milliseconds ?? 0) >= 15)
  let now = Date()
  for event in events { try await log.append(event, now: now) }
  try await log.export(to: folder.appending(path: "export.jsonl"), now: now)
  let files = try FileManager.default.contentsOfDirectory(
    at: folder, includingPropertiesForKeys: nil)
  #expect(files.count == 2)
  for file in files {
    let contents = try String(contentsOf: file, encoding: .utf8)
    #expect(!contents.contains("private"))
    #expect(contents.contains("inserted") && contents.contains("replaced"))
  }
}

@Test(arguments: ["selection", "other", "protected", "unreadable"])
@MainActor func voiceEditsNeverFollowAnUnsafeCaret(reason: String) async throws {
  let field = TestField("keep ")
  let session = VoiceSession(field: field)
  let id = try #require(session.begin(engine: .apple))
  await session.receive(.partial("เสียง"), for: id)
  session.followCaret()
  switch reason {
  case "selection": field.selectText("keep")
  case "other": field.origin = UUID()
  case "protected": field.protected = true
  default: field.canReadRange = false
  }
  await session.receive(.final("late"), for: id)
  #expect(field.view.string == "keep เสียง")
  #expect(!session.isActive)
  #expect(!session.canUndo)
}

@Test @MainActor func voicePreservesThaiVerbBetweenWords() async throws {
  let field = TestField("intro ")
  let voice = VoiceSession(field: field)
  let id = try #require(voice.begin(engine: .lomasub))
  await voice.receive(.final("น้ำตา เอ่อ เต็มตา"), for: id)
  #expect(field.view.string == "intro น้ำตา เอ่อ เต็มตา")
}

@Test @MainActor func voiceFillerRevisionRetractsOnlyItsOwnPartial() async throws {
  let field = TestField("intro |")
  field.view.moveLeft(nil)
  var events: [DiagnosticEvent] = []
  let voice = VoiceSession(field: field, record: { events.append($0) })
  let id = try #require(voice.begin(engine: .apple))
  await voice.receive(.partial("เอ"), for: id)
  #expect(field.view.string == "intro เอ|")
  await voice.receive(.final("เอ่อ"), for: id)
  #expect(field.view.string == "intro |")
  #expect(events.map(\.status) == ["inserted", "noText"])
  #expect(!voice.canUndo)
}

@Test @MainActor func voiceRestartCannotFollowAnUnverifiedWriteAcrossAnEdit() async throws {
  let field = TestField("draft ")
  field.replacementDelay = .milliseconds(10)
  field.dropsReplacement = true
  var events: [DiagnosticEvent] = []
  let voice = VoiceSession(field: field, record: { events.append($0) })
  let old = try #require(voice.begin(engine: .apple))
  let write = Task { await voice.receive(.partial("missing"), for: old) }
  for _ in 0..<100 where !field.replacementStarted { await Task.yield() }
  try #require(field.replacementStarted)
  voice.cancel()
  let next = try #require(voice.begin(engine: .apple))
  voice.followCaret()
  field.view.moveLeft(nil)
  field.replacementDelay = nil
  await voice.receive(.final("next"), for: next)
  await write.value
  #expect(events.map(\.status) == ["cancelled", "unverified"])
  #expect(field.view.string == "draft ")
  #expect(!voice.canUndo)
}
