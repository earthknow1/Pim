import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test(arguments: [false, true])
@MainActor func firstPressExplainsAMissingFieldWithoutRetryingTheWrite(blocked: Bool) async {
  let h = SessionHarness("l;ylfu")
  defer { h.close() }
  h.sourceBundle = "com.google.Chrome"
  h.allowsClipboardFallback = !blocked
  h.blocked = blocked ? .unavailable : nil
  h.field.exposesContext = false
  h.session.typed("l;ylfu", layout: .english, mode: "Manual")
  await h.perform(.layout)
  #expect(h.notice == (blocked ? CommandStatus.unavailable.message : S.fieldNotReady.s))
  #expect(h.text == "l;ylfu" && h.keyboard == KeyboardLayout.english.rawValue)
  #expect(h.clipboard.copies == 0 && !h.commands.hasUndo)
  #expect(h.counted == ["layout clipboardFree unavailable"])
  guard !blocked else { return }
  h.field.exposesContext = true
  await h.perform(.layout)
  #expect(h.text == "สวัสดี" && h.keyboard == KeyboardLayout.thai.rawValue)
  #expect(h.counted.count == 2 && h.commands.hasUndo)
}
