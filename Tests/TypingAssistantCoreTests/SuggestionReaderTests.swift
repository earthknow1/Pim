import AppKit
import Testing
import os

@testable import TypingAssistantCore

/// What is read of a field, and of which one.
@Suite struct SuggestionReaderTests {
  private func reader(_ text: String, caret: Int? = nil) -> (PretendField, SuggestionReader) {
    let field = PretendField()
    field.edit {
      $0.text = text
      $0.caret = caret ?? text.utf16.count
    }
    return (field, SuggestionReader(app: { _ in field }, watch: { _, _ in field }))
  }

  @Test func readerKeepsOnlyTheParagraphAtTheCaret() async throws {
    let text = "my secret plan\nto สวัสดี today\nand more"
    let caret = (text as NSString).range(of: " today").location
    let (field, reader) = reader(text, caret: caret)
    #expect(await reader.paragraph() == nil, "nobody has looked at the field")
    #expect(field.state.withLock { $0.asked.isEmpty })
    #expect(await reader.look(at: 1) == .open)
    let paragraph = try #require(await reader.paragraph())
    #expect(paragraph.before == "to สวัสดี" && paragraph.after == " today" && paragraph.start == 15)
    // Other ways to end a line.
    for end in ["\r", "\u{2028}", "\u{2029}"] {
      let (_, other) = self.reader("one\(end)two")
      #expect(await other.look(at: 1) == .open)
      #expect(await other.paragraph()?.before == "two")
    }
  }

  @Test func readerNeverTakesALongDocument() async throws {
    let word = "abcd "
    let text = String(repeating: word, count: 2000)
    let (field, reader) = reader(text, caret: 5000)
    #expect(await reader.look(at: 1) == .open)
    let paragraph = try #require(await reader.paragraph())
    #expect(paragraph.before.utf16.count <= 1000 && paragraph.after.utf16.count == 200)
    // Whole words, and a place that fits them.
    #expect(paragraph.before.hasPrefix("abcd") && paragraph.before.hasSuffix(word))
    #expect(paragraph.start + paragraph.before.utf16.count == 5000)
    #expect(field.state.withLock { $0.texts.map(\.utf16.count).max() } == 1000)
  }

  @Test func readerStopsWhenTheFieldIsNoLongerTheSame() async {
    for change in [
      { (state: inout PretendField.State) in state.identity += 1 },
      { $0.subrole = "AXSecureTextField" }, { $0.isProtected = true }, { $0.selected = 2 },
      { $0.isSilent = true }, { $0.names[.title] = "PIN" },
    ] as [@Sendable (inout PretendField.State) -> Void] {
      let (field, reader) = reader("to สวัสดี", caret: 3)
      #expect(await reader.look(at: 1) == .open)
      field.edit(change)
      #expect(await reader.paragraph() == nil)
      #expect(field.state.withLock { $0.texts.isEmpty })
    }
    let (field, reader) = reader("to สวัสดี")
    #expect(await reader.look(at: 1) == .open)
    await reader.forget()
    #expect(await reader.paragraph() == nil && field.state.withLock { $0.texts.isEmpty })
  }

  @Test func readerKnowsTheNamesOfSecretFields() {
    for name in [
      "Password", "PASSWord", "PassPhrase", "รหัสผ่าน", "New passcode", "Your PIN", "OTP",
      "Client secret",
      "Enter the 2FA code",
      "ใส่รหัส OTP", "CVV",
      "Verification code", "pinField", "smsCode", "Zugangscode",
      "PINField", "PINInput", "PINNumber", "PIN1", "pin1", "PIN1Field", "box1PIN",
      "OTPInput", "OTPField", "OTP1", "CVVField", "CVV2", "CVCField", "CVC2", "PWDField",
      "2FA", "2fa", "2FAField", "2FAInput", "2FACode", "2faField", "2faInput", "2FA1",
      "user2FA", "user2FAInput", "2fa-input", "2FA_FIELD",
    ] { #expect(SuggestionReader.isSecretName(name), "\(name)") }
    for name in [
      "Name", "Codec", "CodecField", "CODEC", "codeword", "Spinner", "SpinnerInput", "SPINNER",
      "Pinned", "Pinned notes", "PinnedNotes", "PINNED", "ชื่อเรื่อง", "Optical", "OpticalDrive",
      "OPTICAL", "2fast", "2Fast", "12FA", "Opinion", "Spin1", "",
    ] {
      #expect(!SuggestionReader.isSecretName(name), "\(name)")
    }
  }

  @Test func nativeReaderBlocksUppercaseAndDigitSecretFieldNames() async {
    for label in [
      "PINField", "OTPInput", "OTPField", "CVVField", "CVCField", "PIN1", "PINNumber",
      "2FA", "2FAField", "2FAInput", "2fa1", "user2FA",
    ] {
      let (field, reader) = reader("123456")
      field.edit { $0.names[.name] = label }
      #expect(await reader.look(at: 1) == .closed, "\(label)")
      #expect(await reader.paragraph() == nil, "\(label)")
      #expect(field.state.withLock { $0.texts.isEmpty }, "\(label)")
    }
    for label in ["Pinned", "Spinner", "Optical", "Codec", "Name"] {
      let (field, reader) = reader("hello")
      field.edit { $0.names[.name] = label }
      #expect(await reader.look(at: 1) == .open, "\(label)")
      #expect(await reader.paragraph()?.before == "hello", "\(label)")
    }
  }

  private func twoWordEdit(
    paragraph: SuggestionReader.Paragraph, field: UUID
  ) throws -> SentenceEdit {
    let text = paragraph.before + paragraph.after
    let first = (text as NSString).range(of: "l;ylfu")
    let second = (text as NSString).range(of: "l;ylfu", options: .backwards)
    let sentence = NSRange(location: 0, length: text.utf16.count)
    let question = LayoutQuestion(
      text: text, layouts: Array(repeating: .english, count: text.utf16.count),
      activeLayout: .english, caret: paragraph.before.utf16.count, mode: .suggest)
    let answer = LayoutAnswer(
      corrections: [
        LayoutCorrection(
          range: first, replacement: "สวัสดี", typedIn: .english, confidence: 1, isCertain: true,
          reason: "test", sentence: sentence),
        LayoutCorrection(
          range: second, replacement: "สวัสดี", typedIn: .english, confidence: 1, isCertain: true,
          reason: "test", sentence: sentence),
      ],
      nextLayout: nil, sentence: sentence, activeSentence: sentence)
    return try #require(
      SentenceEdit(
        question, answer, paragraph: paragraph, field: field, epoch: 1, revision: 1,
        exceptions: LayoutExceptions(), excluding: []))
  }

  private static func armOnThirdHint(
    _ field: PretendField, perform: @escaping @Sendable () -> Void
  ) {
    field.edit {
      $0.beforeLastName = {
        field.edit {
          $0.beforeLastName = {
            field.edit {
              $0.beforeLastName = perform
            }
          }
        }
      }
    }
  }

  @Test func applyRevalidatesInterveningGapAfterFinalMetadataChecks() async throws {
    let (field, reader) = reader("l;ylfu l;ylfu")
    #expect(await reader.look(at: 1) == .open)
    let paragraph = try #require(await reader.paragraph())
    let forward = try twoWordEdit(paragraph: paragraph, field: await reader.identity)
    #expect(await reader.apply(forward) { true } == .verified)
    #expect(field.state.withLock { $0.text == "สวัสดี สวัสดี" && $0.writes.count == 1 })

    let undo = forward.reversed(revision: 2, layout: .english)
    // Reproduce the mid-validation change during the final metadata check before writing.
    Self.armOnThirdHint(field) {
      field.edit { $0.text = "สวัสดี/สวัสดี" }
    }
    #expect(await reader.apply(undo) { true } == .stale)
    #expect(field.state.withLock { $0.text == "สวัสดี/สวัสดี" && $0.writes.count == 1 })
  }

  /// A slow app must not hold up the keyboard. That is why the line has a reader and a writer of its
  /// own instead of the ones of the commands, which work on the main thread.
  @Test func theLineReadsAndWritesAwayFromTheMainThread() async throws {
    let (field, reader) = reader("l;ylfu l;ylfu")
    let threads = OSAllocatedUnfairLock(initialState: [String: Set<Bool>]())
    let note: @Sendable (String) -> Void = { step in
      let isMain = Thread.isMainThread
      threads.withLock { _ = $0[step, default: []].insert(isMain) }
    }
    field.edit { state in
      state.beforeAnswer = { note("read") }
      state.duringWrite = { note("write") }
    }
    #expect(await reader.look(at: 1) == .open)
    let paragraph = try #require(await reader.paragraph())
    let edit = try twoWordEdit(paragraph: paragraph, field: await reader.identity)
    #expect(await reader.apply(edit) { true } == .verified)
    #expect(threads.withLock { $0 } == ["read": [false], "write": [false]])
  }

  @Test func applyRejectsLateSelectionParagraphAndGuardChanges() async throws {
    let cases: [@Sendable (PretendField) -> Void] = [
      { $0.edit { $0.selected = 1 } },
      { $0.edit { $0.caret = 6 } },
      { $0.edit { $0.text = "x สวัสดี สวัสดี" } },
      { $0.edit { $0.hasKeyboard = false } },
      { $0.edit { $0.identity += 1 } },
      { $0.edit { $0.names[.hint] = "PINField" } },
      { $0.edit { $0.subrole = "AXSecureTextField" } },
      { $0.edit { $0.isProtected = true } },
    ]
    for mutate in cases {
      let (field, reader) = reader("a l;ylfu l;ylfu")
      #expect(await reader.look(at: 1) == .open)
      let paragraph = try #require(await reader.paragraph())
      let forward = try twoWordEdit(paragraph: paragraph, field: await reader.identity)
      #expect(await reader.apply(forward) { true } == .verified)
      let undo = forward.reversed(revision: 2, layout: .english)
      Self.armOnThirdHint(field) {
        mutate(field)
        field.edit { $0.texts = [] }
      }
      #expect(await reader.apply(undo) { true } == .stale)
      #expect(field.state.withLock { $0.writes.count == 1 })
      let isOpen = field.state.withLock {
        $0.subrole == nil && !$0.isProtected && $0.names[.hint] == nil
      }
      // A field that turned into a secret one is not read again to check it.
      #expect(isOpen || field.state.withLock { $0.texts.isEmpty })
    }

    // Normal undo still verifies cleanly when nothing changes.
    let (field, reader) = reader("l;ylfu l;ylfu")
    #expect(await reader.look(at: 1) == .open)
    let paragraph = try #require(await reader.paragraph())
    let forward = try twoWordEdit(paragraph: paragraph, field: await reader.identity)
    #expect(await reader.apply(forward) { true } == .verified)
    let undo = forward.reversed(revision: 2, layout: .english)
    #expect(await reader.apply(undo) { false } == .stale)
    #expect(field.state.withLock { $0.writes.count == 1 })
    #expect(await reader.apply(undo) { true } == .verified)
    #expect(field.state.withLock { $0.text == "l;ylfu l;ylfu" && $0.writes.count == 2 })
  }
}
