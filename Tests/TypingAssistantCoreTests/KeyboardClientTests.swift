import AppKit
import Testing
import TypingAssistantCore

@testable import PimKeyboard

@MainActor private final class DetachedEditor: KeyboardTextClient {
  let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 180))
  let here = NSRange(location: NSNotFound, length: 0)
  var choices: [KeyboardChoice] = []
  var replaced: [NSRange] = []

  init(prefix: String, suffix: String) {
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isContinuousSpellCheckingEnabled = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.string = prefix + suffix
    view.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
  }

  var sentMark: KeyboardMark?
  var selection: NSRange? { view.selectedRange() }
  var marked: NSRange? { view.hasMarkedText() ? view.markedRange() : nil }

  func text(in range: NSRange) -> String? {
    var actual = NSRange()
    guard let value = view.attributedSubstring(forProposedRange: range, actualRange: &actual),
      range == actual
    else { return nil }
    return value.string
  }

  func mark(_ text: String, at start: Int) {
    view.setMarkedText(
      text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: here)
  }

  func insert(_ text: String, replacing range: NSRange?) {
    if let range { replaced.append(range) }
    view.insertText(text, replacementRange: range ?? here)
  }

  func show(_ choices: [KeyboardChoice]) { self.choices = choices }
}

@MainActor struct KeyboardClientTests {
  private func makeSession(
    _ editor: DetachedEditor, layout: KeyboardLayout, auto: Bool = false
  ) throws -> PimTypingSession {
    let name = TestSettings.suite("PimKeyboardTests")
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(true, forKey: KeyboardPreferences.thaiKey)
    defaults.set(true, forKey: KeyboardPreferences.englishKey)
    defaults.set(auto ? "Auto" : "Manual", forKey: "layoutMode")
    let options = KeyboardPreferences(bundle: "fixture", defaults: defaults)
    let engine = try #require(LayoutEngine.shipped())
    return PimTypingSession(
      client: editor, engine: engine, layout: layout,
      options: options,
      bundle: "fixture")
  }

  @Test(arguments: [true, false])
  func correctBeforeAnotherParagraph(auto: Bool) async throws {
    let editor = DetachedEditor(prefix: "", suffix: "\nexample")
    let session = try makeSession(editor, layout: .english, auto: auto)
    for code: UInt16 in [37, 41, 16, 37, 3, 32] {
      let key = PimKey(code: code, flags: [], layout: session.layout, table: testKeyTable)
      guard case .type(let character) = key else {
        Issue.record("A printable key did not reach the input method.")
        return
      }
      session.type(character)
      await session.work?.value
    }
    if !auto {
      #expect(editor.view.string == "l;ylfu\nexample")
      #expect(editor.choices.first?.replacement == "สวัสดี")
      session.correct()
    }
    #expect(editor.view.string == "สวัสดี\nexample")
    #expect(session.layout == .thai)
    #expect(session.space())
    #expect(editor.view.string == "สวัสดี \nexample")
    #expect(editor.selection == NSRange(location: 7, length: 0))
    #expect(editor.marked == nil)
    session.invalidate()
  }

  @Test func correctCommittedSpellingOutOfOrder() async throws {
    let prefix = "👩🏽‍💻\n"
    let suffix = "\nexample"
    let editor = DetachedEditor(prefix: prefix, suffix: suffix)
    let session = try makeSession(editor, layout: .thai)
    for letter in "พรุ้งนี้จะไปกินข้าวไกล้บ้าน".unicodeScalars {
      session.type(String(letter))
    }
    #expect(session.space())
    await session.work?.value
    #expect(editor.marked == nil)
    for correct in ["ใกล้", "พรุ่งนี้"] {
      let choice = try #require(editor.choices.first(where: { $0.replacement == correct }))
      session.choose(choice.id, apply: true)
      await session.work?.value
    }
    let final = prefix + "พรุ่งนี้จะไปกินข้าวใกล้บ้าน "
    #expect(editor.view.string == final + suffix)
    #expect(editor.selection == NSRange(location: final.utf16.count, length: 0))
    #expect(editor.replaced.map(\.length) == [4, 8])
    session.type("ก")
    session.finish()
    #expect(editor.view.string == final + "ก" + suffix)
    #expect(editor.view.window == nil)
  }

  @Test func aChangedFieldRejectsAnEarlierSpellingChoice() async throws {
    let editor = DetachedEditor(prefix: "", suffix: "")
    let session = try makeSession(editor, layout: .english)
    for character in "speling" { session.type(String(character)) }
    #expect(session.space())
    await session.work?.value
    let choice = try #require(editor.choices.first(where: { $0.replacement == "spelling" }))
    editor.view.string = "writing "
    editor.view.setSelectedRange(NSRange(location: 8, length: 0))
    session.choose(choice.id, apply: true)
    await session.work?.value
    #expect(editor.replaced.isEmpty)
    #expect(editor.view.string == "writing ")
    session.invalidate()
  }
}
