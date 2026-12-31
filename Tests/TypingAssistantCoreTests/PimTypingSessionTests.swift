import Foundation
import Testing

@testable import PimKeyboard
@testable import TypingAssistantCore

@MainActor private final class Field: KeyboardTextClient {
  private(set) var units: [UInt16]
  var caret: NSRange
  var mark: NSRange?
  var tellsPlaces = true
  var selectsComposition = false
  var sentMark: KeyboardMark?
  private(set) var replacements: [String] = []
  private(set) var choices: [KeyboardChoice] = []
  private(set) var writes = 0

  init(_ before: String = "", after: String = "") {
    units = Array((before + after).utf16)
    caret = NSRange(location: before.utf16.count, length: 0)
  }

  var string: String { String(decoding: units, as: UTF16.self) }

  var selection: NSRange? { tellsPlaces ? caret : nil }
  var marked: NSRange? { tellsPlaces ? mark : nil }

  func text(in range: NSRange) -> String? {
    if selectsComposition, let mark, NSIntersectionRange(mark, range).length > 0 {
      var document = units
      document.removeSubrange(mark.location..<NSMaxRange(mark))
      guard NSMaxRange(range) <= document.count else { return nil }
      return String(decoding: document[range.location..<NSMaxRange(range)], as: UTF16.self)
    }
    guard tellsPlaces, range.location >= 0, range.length > 0, NSMaxRange(range) <= units.count
    else { return nil }
    return String(decoding: units[range.location..<NSMaxRange(range)], as: UTF16.self)
  }

  func mark(_ text: String, at start: Int) {
    let range = NSRange(location: start, length: text.utf16.count)
    let document = self.text(in: range)
    write(text, over: mark ?? caret)
    let count = text.utf16.count
    mark = count == 0 ? nil : NSRange(location: caret.location - count, length: count)
    if selectsComposition, let mark {
      caret = mark
      sentMark = KeyboardMark(range: range, text: text, document: document)
    }
  }

  func insert(_ text: String, replacing range: NSRange?) {
    guard let range else {
      sentMark = nil
      write(text, over: mark ?? caret)
      mark = nil
      return
    }
    let old = String(decoding: units[range.location..<NSMaxRange(range)], as: UTF16.self)
    replacements.append("\(old)>\(text)")
    let place = caret.location
    write(text, over: range)
    if place >= NSMaxRange(range) {
      caret.location = place + text.utf16.count - range.length
    }
  }

  func show(_ choices: [KeyboardChoice]) { self.choices = choices }

  func write(_ text: String, over range: NSRange) {
    units.replaceSubrange(range.location..<NSMaxRange(range), with: text.utf16)
    caret = NSRange(location: range.location + text.utf16.count, length: 0)
    writes += 1
  }

  func deleteBackward() {
    write("", over: NSRange(location: caret.location - 1, length: 1))
  }
}

@MainActor private struct Typist {
  let field: Field
  let session: PimTypingSession
  private let rests: Bool

  init(
    _ field: Field, engine: LayoutEngine? = nil, layout: KeyboardLayout = .english,
    _ settings: [String: Any], rests: Bool = false
  ) throws {
    let name = TestSettings.suite("PimTypingSessionTests")
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    for (key, value) in settings { store.set(value, forKey: key) }
    self.field = field
    self.rests = rests
    session = PimTypingSession(
      client: field, engine: engine, layout: layout,
      options: KeyboardPreferences(bundle: "test.editor", defaults: store), bundle: "test.editor"
    ) { duration in
      if duration == KeyHistory.rest, !rests { try? await Task.sleep(for: .seconds(3600)) }
    }
  }

  static let auto: [String: Any] = ["layoutMode": "Auto"]
  static let suggest: [String: Any] = [KeyboardPreferences.suggestKey: true]
  static let spelling: [String: Any] = [
    KeyboardPreferences.suggestKey: false, KeyboardPreferences.thaiKey: true,
    KeyboardPreferences.englishKey: true,
  ]

  func press(_ keys: String) {
    for key in keys.utf16 {
      guard key != 0x20 else {
        space()
        continue
      }
      let cap = String(decoding: [key], as: UTF16.self)
      let typed =
        session.layout == .english
        ? cap : Keyboard.withShippedLayouts { Keyboard.convert(cap, from: .english) } ?? cap
      session.type(typed)
    }
  }

  func pressSlowly(_ keys: String) async {
    for key in keys {
      press(String(key))
      await settle()
    }
  }

  func write(_ text: String) {
    for unit in text.utf16 {
      if unit == 0x20 { space() } else { session.type(String(decoding: [unit], as: UTF16.self)) }
    }
  }

  func space() {
    if !session.space() { field.write(" ", over: field.caret) }
  }

  func backspace() {
    if !session.backspace() { field.deleteBackward() }
  }

  func settle() async {
    for _ in 0..<32 {
      let work = session.work
      let retrying = session.retrying
      let resting = rests ? session.resting : nil
      await resting?.value
      await retrying?.value
      await work?.value
      let isSame =
        work == session.work && retrying == session.retrying
        && (!rests || resting == session.resting)
      if isSame { return }
    }
    session.invalidate()
    Issue.record("The keyboard kept scheduling work after typing stopped")
  }

  var offered: [String] { field.choices.map { "\($0.typed)>\($0.replacement)" } }

  func choose(_ typed: String, apply: Bool = true) throws {
    let choice = try #require(field.choices.first { $0.typed == typed })
    session.choose(choice.id, apply: apply)
  }
}

private let below = "\nexample below"

@MainActor @Suite struct PimTypingSessionTests {
  private func engine() throws -> LayoutEngine { try #require(LayoutEngine.shipped()) }

  @Test(arguments: [true, false])
  func selectedCompositionIsSeparateFromTheDocument(auto: Bool) async throws {
    let field = Field("🙂\n", after: below)
    field.selectsComposition = true
    let typist = try Typist(field, engine: engine(), auto ? Typist.auto : Typist.suggest)
    await typist.pressSlowly("l;ylfu")
    if !auto {
      #expect(field.choices.first?.replacement == "สวัสดี")
      typist.session.correct()
    }
    #expect(field.string == "🙂\nสวัสดี" + below)
    typist.press("8iy[")
    typist.session.finish()
    #expect(field.string == "🙂\nสวัสดีครับ" + below)
    #expect(field.caret == NSRange(location: 13, length: 0))
    #expect(field.replacements.isEmpty)
  }

  @Test func webShortcutKeepsTheSpaceAndNextWord() async throws {
    let field = Field(after: below)
    field.selectsComposition = true
    let typist = try Typist(field, engine: engine(), Typist.suggest)
    typist.press("l;ylfu ")
    await typist.settle()
    try #require(field.mark != nil)
    typist.session.correct()
    #expect(field.string == "สวัสดี " + below)
    typist.press("8iy[")
    typist.session.finish()
    #expect(field.string == "สวัสดี ครับ" + below)
    #expect(field.caret == NSRange(location: 11, length: 0))
  }

  @Test func webEditorReportsTheCommittedCaretDuringTheNextKey() throws {
    let field = Field(after: below)
    field.selectsComposition = true
    let typist = try Typist(field, Typist.suggest)
    typist.press("l;ylfu ")
    typist.session.correct()
    typist.press("8")
    try #require(field.mark == NSRange(location: 7, length: 1))
    field.caret = NSRange(location: 7, length: 0)
    typist.press("iy[")
    typist.session.finish()
    #expect(field.string == "สวัสดี ครับ" + below)
    #expect(field.caret == NSRange(location: 11, length: 0))
  }

  @Test func movingToTheBeginningOfAWordStillCancelsIt() throws {
    let field = Field("example ", after: below)
    field.selectsComposition = true
    let typist = try Typist(field, Typist.suggest)
    typist.press("l;ylfu")
    let writes = field.writes
    field.caret = NSRange(location: 8, length: 0)
    typist.session.correct()
    typist.session.finish()
    #expect(field.writes == writes)
    #expect(field.string == "example l;ylfu" + below)
  }

  @Test func deletingBackToOneLetterCannotReuseTheCommittedCaret() throws {
    let field = Field(after: below)
    field.selectsComposition = true
    let typist = try Typist(field, Typist.suggest)
    typist.press("hello wo")
    typist.backspace()
    let writes = field.writes
    field.caret = NSRange(location: 6, length: 0)
    typist.session.correct()
    #expect(field.writes == writes)
    #expect(field.string == "hello w" + below)
  }

  @Test func clearingAWebEditorCanLeaveAnOldMarkedOffset() {
    let caret = NSRange(location: 0, length: 0)
    let old = NSRange(location: 7, length: 1)
    #expect(KeyboardMark.isEmptyLine(old, selection: caret, text: "\n", emptyDocument: true))
    #expect(!KeyboardMark.isEmptyLine(old, selection: caret, text: "x", emptyDocument: true))
    #expect(!KeyboardMark.isEmptyLine(old, selection: old, text: "\n", emptyDocument: true))
    #expect(!KeyboardMark.isEmptyLine(old, selection: caret, text: "\n"))

    let range = NSRange(location: 0, length: 2)
    let sent = KeyboardMark(range: range, text: "l;", document: nil, previousStart: 7)
    let stale = NSRange(location: 7, length: 2)
    #expect(sent.resolvedRange(stale, selection: range) == range)
    #expect(sent.resolvedRange(stale, selection: caret) == stale)
    #expect(sent.resolvedRange(old, selection: range) == old)
    let foreign = NSRange(location: 8, length: 2)
    #expect(sent.resolvedRange(foreign, selection: range) == foreign)
    #expect(!sent.matches(range, text: "l;", document: "no"))
  }

  @Test func losingTheCompositionReleasesItsReceiptWithoutChangingTheField() throws {
    let field = Field()
    field.selectsComposition = true
    let typist = try Typist(field, Typist.suggest)
    typist.press("l;ylfu")
    let mark = try #require(field.mark)
    try #require(field.sentMark != nil)
    field.write("", over: mark)
    field.mark = mark
    let writes = field.writes
    typist.session.correct()
    #expect(field.sentMark == nil)
    #expect(field.string.isEmpty && field.writes == writes)
  }

  @Test func aReusedEditorReadsNewPreferencesBeforeTheNextWord() async throws {
    let field = Field()
    field.selectsComposition = true
    let typist = try Typist(field, engine: engine(), Typist.suggest)
    let name = TestSettings.suite("PimKeyboardPreferenceChange")
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    func read() -> KeyboardPreferences { .init(bundle: "test.editor", defaults: store) }

    typist.press("hello")
    store.set("Auto", forKey: "layoutMode")
    #expect(
      typist.session.refreshPreferences {
        Issue.record("Settings changed in the middle of a word")
        return read()
      })
    typist.space()
    #expect(typist.session.refreshPreferences(read))
    await typist.pressSlowly("l;ylfu")
    #expect(field.string == "hello สวัสดี")
    #expect(typist.session.layout == .thai)
    typist.session.finish()
    store.set(["test.editor": false], forKey: "appOverrides")
    #expect(!typist.session.refreshPreferences(read))
    #expect(field.string == "hello สวัสดี")
  }

  @Test func anOpenEditorShowsTheCurrentShortcutForTheFirstOffer() async throws {
    let field = Field()
    let typist = try Typist(field, Typist.suggest, rests: true)
    let name = TestSettings.suite("KeyboardShortcutChange")
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    func read() -> KeyboardPreferences { .init(bundle: "test.editor", defaults: store) }
    store.set(true, forKey: KeyboardPreferences.englishKey)
    #expect(typist.session.refreshPreferences(read))
    let custom = KeyboardShortcut(key: 40, flags: [.maskAlternate, .maskControl])
    for binding in [custom, .unassigned] {
      store.set(try JSONEncoder().encode(binding), forKey: "shortcut.layout")
      #expect(typist.session.refreshPreferences(read))
      #expect(typist.session.shortcuts.correct == binding)
      typist.press("speling ")
      await typist.settle()
      let first = try #require(field.choices.first)
      #expect(first.shortcutHint == (binding == .unassigned ? nil : "⌃⌥K"))
      #expect(field.choices.dropFirst().allSatisfy { $0.shortcutHint == nil })
    }
    #expect(field.string == "speling speling ")
  }

  @Test func changingTheSpellingMenuRechecksOnlyNewWords() async throws {
    let field = Field()
    let typist = try Typist(field, Typist.suggest, rests: true)
    let name = TestSettings.suite("PimKeyboardSpellingChange")
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    func read() -> KeyboardPreferences { .init(bundle: "test.editor", defaults: store) }
    store.set(true, forKey: KeyboardPreferences.englishKey)
    #expect(typist.session.refreshPreferences(read))
    typist.press("speling ")
    await typist.settle()
    #expect(typist.offered == ["speling>spelling"])
    #expect(typist.session.refreshPreferences(read))
    #expect(typist.offered == ["speling>spelling"])
    store.set(false, forKey: KeyboardPreferences.englishKey)
    #expect(typist.session.refreshPreferences(read))
    typist.press("speling ")
    await typist.settle()
    #expect(typist.offered.isEmpty)
    #expect(field.string == "speling speling ")
  }

  @Test(arguments: [nil, "change"])
  func selectedCompositionRequiresTheOriginalReceipt(receipt: String?) async throws {
    let field = Field(after: below)
    field.selectsComposition = true
    let typist = try Typist(field, engine: engine(), Typist.auto)
    typist.press("l;ylfu")
    let writes = field.writes
    field.sentMark = receipt.map {
      KeyboardMark(range: NSRange(location: 0, length: 6), text: $0, document: nil)
    }
    await typist.settle()
    typist.session.correct()
    typist.session.finish()
    #expect(field.string == "l;ylfu" + below)
    #expect(field.writes == writes)
  }

  @Test func aSameLengthHostEditTakesPriorityOverAnOldSelection() throws {
    let field = Field(after: below)
    field.selectsComposition = true
    let typist = try Typist(field, Typist.suggest)
    typist.press("l;ylfu")
    let range = try #require(field.mark)
    field.write("change", over: range)
    field.caret = range
    field.selectsComposition = false
    let writes = field.writes
    typist.session.correct()
    typist.session.finish()
    #expect(field.string == "change" + below)
    #expect(field.writes == writes)
  }

  @Test func aForeignMarkCannotBeTheEmptyLine() throws {
    let range = NSRange(location: 0, length: 1)
    let caret = NSRange(location: 0, length: 0)
    #expect(KeyboardMark.isEmptyLine(range, selection: caret, text: "\n"))
    #expect(!KeyboardMark.isEmptyLine(range, selection: range, text: "\n"))
    #expect(!KeyboardMark.isEmptyLine(range, selection: caret, text: "x"))
    #expect(!KeyboardMark.isEmptyLine(range, selection: caret, text: nil))
    #expect(
      !KeyboardMark.isEmptyLine(NSRange(location: 1, length: 1), selection: caret, text: "\n"))
    let field = Field("x")
    field.mark = range
    field.caret = range
    let typist = try Typist(field, Typist.suggest)
    #expect(!typist.session.type("k"))
    typist.session.finish()
    #expect(field.writes == 0)
    #expect(field.string == "x")
  }

  @Test(arguments: ["done ", "done more "])
  func lateAutoMayCorrectAnEarlierWordAtTheNextBoundary(tail: String) async throws {
    let field = Field(after: below)
    field.selectsComposition = true
    let typist = try Typist(field, engine: engine(), Typist.auto)
    typist.press("l;ylfu " + tail)
    await typist.settle()
    typist.session.finish()
    #expect(field.string == "สวัสดี " + tail + below)
    #expect(field.replacements == ["l;ylfu>สวัสดี"])
    #expect(field.caret.location == 7 + tail.utf16.count)
  }

  @Test func aTrailingSpacePreservesALinkDuringComposition() async throws {
    let field = Field(after: below)
    field.selectsComposition = true
    let typist = try Typist(field, engine: engine(), Typist.auto)
    await typist.pressSlowly("ohemujouj.org ")
    typist.session.finish()
    #expect(field.string == "ohemujouj.org " + below)
    #expect(typist.session.layout == .english)
  }

  @Test func autoCorrectsWhileTypingAndGoesOnInThai() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    await typist.pressSlowly("l;ylfu")
    #expect(field.string == "สวัสดี" + below)
    #expect(field.mark == NSRange(location: 0, length: 6))
    #expect(typist.session.layout == .thai)
    await typist.pressSlowly("8iy[ ")
    #expect(field.string == "สวัสดีครับ " + below)
    #expect(field.mark == nil)
    #expect(field.caret == NSRange(location: 11, length: 0))
    #expect(field.replacements.isEmpty, "a composed word needs no edit of committed text")
  }

  @Test func autoCorrectsKeysThatCameBeforeTheAnswer() async throws {
    let field = Field("🙂 เดิม\n", after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    typist.press("l;ylfu")
    #expect(field.string == "🙂 เดิม\nl;ylfu" + below)
    await typist.settle()
    #expect(field.string == "🙂 เดิม\nสวัสดี" + below)
    #expect(typist.session.layout == .thai)
  }

  @Test func aLateAnswerCorrectsOnlyTheWordBeforeTheSpace() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    typist.press("l;ylfu ")
    await typist.settle()
    #expect(field.string == "สวัสดี " + below)
    #expect(field.replacements == ["l;ylfu>สวัสดี"])
    #expect(field.caret == NSRange(location: 7, length: 0))
    #expect(typist.session.layout == .thai)
  }

  @Test func autoCorrectsEnglishTypedInThai() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), layout: .thai, Typist.auto)
    await typist.pressSlowly("meeting ")
    #expect(field.string == "meeting " + below)
    #expect(typist.session.layout == .english)
  }

  @Test(arguments: [
    ("ohemujouj@example.com", "ohemujouj@example.com"), ("ohemujouj.txt", "ohemujouj.txt"),
    ("ohemujouj.org", "ohemujouj.org"),
    ("https://example.com/l;ylfu", "https://example.com/l;ylfu"), ("console.log", "console.log"),
    ("hello", "hello"), ("-v.sh", "ขอให้"), ("me'ko.odi6'gmr", "ทำงานในกรุงเทพ"),
    (".=jws,", "ใช่ไหม"),
  ]) func autoKeepsNamesAndCorrectsThaiWithTheSameKeys(keys: String, text: String) async throws {
    for isSlow in [true, false] {
      let field = Field(after: below)
      let typist = try Typist(field, engine: engine(), Typist.auto)
      if isSlow { await typist.pressSlowly(keys) } else { typist.press(keys) }
      await typist.settle()
      #expect(field.string == text + below, "slow: \(isSlow)")
      #expect(typist.session.layout == (text == keys ? .english : .thai))
    }
  }

  /// "meet" on the Thai keyboard, which Auto leaves alone while the word can still go on.
  @Test(arguments: ["return", "arrow", "too soon", "suggest", "kept"])
  func returnEndsTheLastWordInAuto(_ what: String) async throws {
    let field = Field(after: below)
    let typist = try Typist(
      field, engine: engine(), layout: .thai, what == "suggest" ? Typist.suggest : Typist.auto)
    await typist.pressSlowly("mee")
    typist.press("t")
    if what != "too soon" { await typist.settle() }
    #expect(field.string == "ทำำะ" + below)
    if what == "kept" {
      typist.session.correct()
      typist.session.correct()
      await typist.settle()
    }
    if what == "arrow" { typist.session.finish() } else { typist.session.finishAtReturn() }
    #expect(field.string == (what == "return" ? "meet" : "ทำำะ") + below)
    #expect(field.mark == nil && field.caret == NSRange(location: 4, length: 0))
    #expect(field.replacements.isEmpty)
    // Nothing of the old line comes back in the next one.
    let text = field.string
    typist.session.finishAtReturn()
    await typist.settle()
    #expect(field.string == text)
  }

  @Test func suggestWaitsForShiftDelete() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.suggest)
    await typist.pressSlowly("l;ylfu")
    #expect(field.string == "l;ylfu" + below)
    #expect(typist.offered == ["l;ylfu>สวัสดี"])
    #expect(typist.session.layout == .english)
    typist.session.correct()
    await typist.settle()
    #expect(field.string == "สวัสดี" + below)
    #expect(field.mark == NSRange(location: 0, length: 6))
    #expect(field.choices.isEmpty)
    #expect(typist.session.layout == .thai)
    await typist.pressSlowly("8iy[")
    #expect(field.string == "สวัสดีครับ" + below)
  }

  @Test func suggestStillOffersTheWordAfterTheSpace() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.suggest)
    await typist.pressSlowly("l;ylfu ")
    #expect(field.string == "l;ylfu " + below)
    try typist.choose("l;ylfu")
    await typist.settle()
    #expect(field.string == "สวัสดี " + below)
    #expect(field.replacements == ["l;ylfu>สวัสดี"])
    #expect(field.choices.isEmpty)
    #expect(typist.session.layout == .thai)
  }

  @Test func aDismissedSuggestionStaysAway() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.suggest)
    await typist.pressSlowly("l;ylfu")
    try typist.choose("l;ylfu", apply: false)
    await typist.settle()
    #expect(field.choices.isEmpty)
    await typist.pressSlowly(" ")
    #expect(field.string == "l;ylfu " + below)
    #expect(field.choices.isEmpty)
  }

  private func misspelled(_ field: Field) async throws -> Typist {
    let typist = try Typist(field, layout: .thai, Typist.spelling)
    typist.write("อนุญาติ ")
    typist.press("occured")
    typist.session.correct()
    typist.press(" untill ")
    await typist.settle()
    return typist
  }

  @Test func everyMisspellingHasItsOwnAnswer() async throws {
    let field = Field(after: below)
    let typist = try await misspelled(field)
    #expect(field.string == "อนุญาติ occured untill " + below)
    #expect(typist.offered == ["อนุญาติ>อนุญาต", "occured>occurred", "untill>until"])

    try typist.choose("occured")
    await typist.settle()
    #expect(field.string == "อนุญาติ occurred untill " + below)
    #expect(field.caret == NSRange(location: 24, length: 0))
    #expect(typist.offered == ["อนุญาติ>อนุญาต", "untill>until"])

    try typist.choose("อนุญาติ")
    await typist.settle()
    #expect(field.string == "อนุญาต occurred untill " + below)
    #expect(field.caret == NSRange(location: 23, length: 0))
    #expect(typist.offered == ["untill>until"])

    try typist.choose("untill", apply: false)
    await typist.settle()
    #expect(field.string == "อนุญาต occurred untill " + below)
    #expect(field.choices.isEmpty)
    #expect(field.replacements == ["occured>occurred", "อนุญาติ>อนุญาต"])
  }

  @Test func choicesInARowNeedNoPauseBetweenThem() async throws {
    let field = Field("ก่อน\n", after: below)
    let typist = try await misspelled(field)
    let ids = field.choices.map(\.id)
    for id in ids { typist.session.choose(id, apply: true) }
    await typist.settle()
    #expect(field.string == "ก่อน\nอนุญาต occurred until " + below)
    #expect(field.choices.isEmpty)
  }

  @Test func acceptingAnEarlierWordKeepsTheWordAtTheCaret() async throws {
    let field = Field(after: below)
    let typist = try await misspelled(field)
    typist.press("next")
    await typist.settle()
    try typist.choose("อนุญาติ")
    await typist.settle()
    #expect(field.string == "อนุญาต occured untill next" + below)
    typist.press("s ")
    #expect(field.string == "อนุญาต occured untill nexts " + below)
  }

  @Test func anUnfinishedEnglishWordIsOfferedOnlyAtRest() async throws {
    for rests in [false, true] {
      let field = Field(after: below)
      let typist = try Typist(field, Typist.spelling, rests: rests)
      typist.press("untill")
      await typist.settle()
      #expect(typist.offered == (rests ? ["untill>until"] : []))
      guard rests else { continue }
      try typist.choose("untill")
      #expect(field.string == "until" + below)
      #expect(field.replacements.isEmpty)
      #expect(typist.session.undo())
      await typist.settle()
      #expect(field.string == "untill" + below)
    }
  }

  @Test func spellingIsOffUnlessItIsTurnedOn() async throws {
    let field = Field()
    let typist = try Typist(field, [KeyboardPreferences.suggestKey: false], rests: true)
    typist.press("untill occured ")
    await typist.settle()
    #expect(field.choices.isEmpty)
    #expect(field.string == "untill occured ")
  }

  @Test(arguments: [true, false]) func nothingHappensAfterTheSessionEnds(isCommit: Bool)
    async throws
  {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    typist.press("l;ylfu")
    if isCommit { typist.session.finish() } else { typist.session.invalidate() }
    let writes = field.writes
    await typist.settle()
    #expect(field.writes == writes)
    #expect(field.string == "l;ylfu" + below)
    #expect((field.mark == nil) == isCommit)
    #expect(field.choices.isEmpty)
    #expect(typist.session.layout == .english)
  }

  @Test(arguments: [true, false]) func aClickOnAnOldSuggestionIsHarmless(isCommit: Bool)
    async throws
  {
    let field = Field(after: below)
    let typist = try await misspelled(field)
    let ids = field.choices.map(\.id)
    try #require(ids.count == 3)
    if isCommit { typist.session.finish() } else { typist.session.invalidate() }
    #expect(field.choices.isEmpty)
    for id in ids { typist.session.choose(id, apply: true) }
    await typist.settle()
    #expect(field.string == "อนุญาติ occured untill " + below)
    #expect(field.replacements.isEmpty)
    #expect(!typist.session.undo())
  }

  @Test func anAnswerAboutDeletedKeysIsIgnored() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    typist.press("l;ylfu")
    typist.backspace()
    await typist.settle()
    #expect(field.string == "l;ylf" + below, "deleting must not start a correction")
    #expect(typist.session.layout == .english)
  }

  private enum Surprise: CaseIterable { case caret, selection, text, mark }

  @Test(arguments: Surprise.allCases) private func aChangedFieldIsLeftAlone(surprise: Surprise)
    async throws
  {
    let field = Field(after: below)
    let typist = try await misspelled(field)
    switch surprise {
    case .caret: field.caret.location = 3
    case .selection: field.caret = NSRange(location: 8, length: 7)
    case .text:
      field.write("x", over: NSRange(location: 0, length: 1))
      field.caret.location = 23
    case .mark: field.mark = NSRange(location: 8, length: 7)
    }
    let text = field.string
    let ids = field.choices.map(\.id)
    for id in ids { typist.session.choose(id, apply: true) }
    await typist.settle()
    #expect(field.string == text)
    #expect(field.replacements.isEmpty)
  }

  @Test func aChangedMarkIsLeftAlone() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.suggest)
    await typist.pressSlowly("l;ylfu")
    let mark = try #require(field.mark)
    let id = try #require(field.choices.first).id
    field.write("changed", over: mark)
    field.mark = NSRange(location: 0, length: 7)
    typist.session.choose(id, apply: true)
    typist.session.correct()
    #expect(!typist.session.undo())
    await typist.settle()
    typist.session.finish()
    #expect(field.string == "changed" + below)
  }

  private enum NextKey: CaseIterable { case letter, space, delete, finish }

  @Test(arguments: NextKey.allCases) private func noKeyOverwritesAForeignMark(key: NextKey)
    throws
  {
    let field = Field(after: below)
    let typist = try Typist(field, Typist.suggest)
    typist.press("l;ylfu")
    field.write("change", over: try #require(field.mark))
    let writes = field.writes
    switch key {
    case .letter: #expect(!typist.session.type("k"))
    case .space: _ = typist.session.space()
    case .delete: _ = typist.session.backspace()
    case .finish: typist.session.finish()
    }
    #expect(field.writes == writes)
    #expect(field.string == "change" + below)
  }

  @Test func identicalTextInAnotherMarkIsNotOurs() throws {
    let field = Field(after: "\nl;ylfu")
    let typist = try Typist(field, Typist.suggest)
    typist.press("l;ylfu")
    field.mark = NSRange(location: 7, length: 6)
    field.caret = NSRange(location: 13, length: 0)
    let writes = field.writes
    typist.session.correct()
    typist.session.finish()
    #expect(field.writes == writes)
    #expect(field.string == "l;ylfu\nl;ylfu")
  }

  @Test func anUnreportedMarkCannotMoveTheCorrection() async throws {
    let field = Field(after: below)
    field.tellsPlaces = false
    let typist = try Typist(field, engine: engine(), Typist.auto)
    typist.press("l;ylfu")
    field.mark = nil
    field.caret.location = field.units.count
    let writes = field.writes
    await typist.settle()
    typist.session.finish()
    #expect(field.writes == writes)
    #expect(field.string == "l;ylfu" + below)
  }

  @Test func aLateAnswerDoesNotOverwriteAChangedMark() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    typist.press("l;ylfu")
    field.write("change", over: try #require(field.mark))
    field.mark = NSRange(location: 0, length: 6)
    await typist.settle()
    #expect(field.string == "change" + below)
    #expect(typist.session.layout == .english)
  }

  @Test func aFieldWithoutPlacesGetsPlainTyping() async throws {
    let field = Field(after: below)
    field.tellsPlaces = false
    let typist = try Typist(
      field, engine: engine(), Typist.auto.merging(Typist.spelling) { old, _ in old }, rests: true)
    await typist.pressSlowly("l;ylfu ")
    #expect(field.string == "l;ylfu " + below)
    typist.write("อนุญาติ ")
    await typist.settle()
    #expect(field.string == "l;ylfu อนุญาติ " + below)
    #expect(field.choices.isEmpty, "a committed word cannot be verified here")
    #expect(!typist.session.undo())
    #expect(field.replacements.isEmpty)
  }

  @Test func aWordThatTheAppEndedIsNotTouchedAgain() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    typist.press("l;ylfu")
    field.mark = nil
    field.caret.location = field.units.count
    await typist.settle()
    #expect(field.string == "l;ylfu" + below)
    typist.press("ok")
    #expect(field.string == "l;ylfu" + below + "ok")
    typist.session.finish()
    typist.session.finish()
    #expect(field.string == "l;ylfu" + below + "ok")
  }

  @Test func halfAWordThatWasThereBeforeIsNoMistake() async throws {
    let field = Field("un", after: below)
    let typist = try Typist(field, Typist.spelling, rests: true)
    typist.press("teh ")
    await typist.settle()
    #expect(field.choices.isEmpty)
    typist.press("teh ")
    await typist.settle()
    #expect(typist.offered == ["teh>the"])
  }

  @Test func aShortcutCommitsTheWordOnceAndForgetsIt() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    await typist.pressSlowly("l;ylfu")
    typist.session.finish()
    typist.session.finish()
    #expect(field.string == "สวัสดี" + below)
    #expect(field.mark == nil)
    #expect(!typist.session.space())
    #expect(!typist.session.backspace())
    #expect(!typist.session.undo())
    typist.session.correct()
    await typist.settle()
    #expect(field.string == "สวัสดี" + below)
    #expect(typist.session.layout == .thai)
  }

  @Test func undoReturnsTheKeysAndTheLayout() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    await typist.pressSlowly("l;ylfu")
    #expect(typist.session.undo())
    await typist.settle()
    #expect(field.string == "l;ylfu" + below)
    #expect(typist.session.layout == .english)
    await typist.pressSlowly("8 ")
    #expect(field.string == "l;ylfu8 " + below, "Auto must not repeat what was undone")
  }

  @Test func undoAfterTheSpaceChangesOnlyThatWord() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), Typist.auto)
    await typist.pressSlowly("l;ylfu ")
    #expect(typist.session.undo())
    await typist.settle()
    #expect(field.string == "l;ylfu " + below)
    #expect(field.replacements == ["สวัสดี>l;ylfu"])
    #expect(typist.session.layout == .english)
    #expect(!typist.session.undo())
  }

  @Test func shiftDeleteConvertsAndReturns() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, [KeyboardPreferences.suggestKey: false])
    typist.press("me")
    typist.session.correct()
    #expect(field.string == "ทำ" + below)
    #expect(typist.session.layout == .thai)
    typist.session.correct()
    #expect(field.string == "me" + below)
    typist.space()
    typist.session.correct()
    #expect(field.string == "ทำ " + below)
    #expect(typist.session.layout == .thai)
    typist.session.correct()
    #expect(field.string == "me " + below)
    #expect(typist.session.layout == .english)
    typist.session.finish()
    typist.session.correct()
    #expect(field.string == "me " + below)
  }

  @Test func shiftDeleteTakesTheFirstChoiceAndThenReturnsIt() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, Typist.spelling)
    typist.press("untill it ")
    await typist.settle()
    #expect(typist.offered == ["untill>until"])
    typist.session.correct()
    await typist.settle()
    #expect(field.string == "until it " + below)
    typist.session.correct()
    await typist.settle()
    #expect(field.string == "untill it " + below)
    #expect(field.choices.isEmpty)
    #expect(field.caret == NSRange(location: 10, length: 0))
  }

  @Test func anOldCorrectionDoesNotStandInTheWayOfTheLastWord() async throws {
    let field = Field(after: below)
    let typist = try Typist(field, Typist.spelling)
    typist.press("untill ")
    await typist.settle()
    typist.session.correct()
    typist.press("me ")
    await typist.settle()
    typist.session.correct()
    #expect(field.string == "until ทำ " + below)
  }

  @Test func undoTakesSpellingBack() async throws {
    let field = Field(after: below)
    let typist = try await misspelled(field)
    try typist.choose("อนุญาติ")
    await typist.settle()
    #expect(typist.session.undo())
    await typist.settle()
    #expect(field.string == "อนุญาติ occured untill " + below)
    #expect(field.caret == NSRange(location: 23, length: 0))
    #expect(typist.offered == ["occured>occurred", "untill>until"])
    #expect(typist.session.layout == .english)
  }

  @Test func backspaceTakesOneThaiMark() async throws {
    let field = Field("ก", after: below)
    let typist = try Typist(field, layout: .thai, Typist.spelling)
    typist.write("สี่")
    typist.backspace()
    #expect(field.string == "กสี" + below)
    typist.backspace()
    typist.backspace()
    #expect(field.string == "ก" + below)
    #expect(field.mark == nil)
    #expect(!typist.session.backspace())
  }

  @Test func aCorrectionStillWorksAfterDeletingIntoTheText() async throws {
    let field = Field(after: below)
    let typist = try await misspelled(field)
    for _ in 0..<3 { typist.backspace() }
    #expect(field.string == "อนุญาติ occured unti" + below)
    typist.press("l ")
    await typist.settle()
    #expect(typist.offered == ["อนุญาติ>อนุญาต", "occured>occurred"])
    try typist.choose("อนุญาติ")
    await typist.settle()
    #expect(field.string == "อนุญาต occured until " + below)
  }

  @Test func aLongThaiTextWithoutSpacesStaysWhole() async throws {
    let text = String(repeating: "ที่นี่ผู้ใหญ่น้ำ", count: 40)
    let field = Field(after: below)
    let typist = try Typist(field, engine: engine(), layout: .thai, Typist.auto)
    typist.write(text)
    await typist.settle()
    #expect(field.string.utf16.elementsEqual((text + below).utf16))
    #expect(try #require(field.mark).length < 80)
    typist.session.finish()
    #expect(field.string.utf16.elementsEqual((text + below).utf16))
  }

  @Test func anExcludedAppGetsItsKeysUnchanged() async throws {
    let field = Field(after: below)
    let typist = try Typist(
      field, engine: engine(),
      Typist.auto.merging(["appOverrides": ["test.editor": false]]) { old, _ in old }, rests: true)
    typist.press("l;ylfu ")
    typist.session.correct()
    await typist.settle()
    #expect(field.string == "l;ylfu " + below)
    #expect(field.mark == nil)
    #expect(field.choices.isEmpty)
  }
}
