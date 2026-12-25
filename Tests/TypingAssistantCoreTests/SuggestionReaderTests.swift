import AppKit
import Testing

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
      "Password", "รหัสผ่าน", "New passcode", "Your PIN", "OTP", "Client secret",
      "Enter the 2FA code",
      "ใส่รหัส OTP", "CVV",
      "Verification code", "pinField", "smsCode", "Zugangscode",
    ] { #expect(SuggestionReader.isSecretName(name), "\(name)") }
    for name in ["Name", "Codec", "codeword", "Spinner", "Pinned notes", "ชื่อเรื่อง", "Optical", ""] {
      #expect(!SuggestionReader.isSecretName(name), "\(name)")
    }
  }
}
