import Testing

@testable import TypingAssistantCore

@Test(arguments: [
  "\n", "\r", "\r\n", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}", "\t", "\u{1b}",
])
func aPromptTakesNoKeysInItsText(key: String) {
  #expect(FieldText("echo one\(key)two", atPrompt: true) == nil)
  #expect(FieldText("echo one\(key)two", atPrompt: false) != nil)
}

@Test(arguments: ["", "echo one", "สวัสดี น้ำ", "a\u{a0}b", "👩‍👩‍👧"])
func aPromptTakesOrdinaryText(text: String) {
  #expect(FieldText(text, atPrompt: true)?.string == text)
}
