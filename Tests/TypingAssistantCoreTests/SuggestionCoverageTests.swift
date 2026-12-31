import AppKit
import Testing

@testable import TypingAssistantCore

@Suite struct SuggestionCoverageTests {
  private func editor(
    _ observed: ObservedEditor,
    _ change: @Sendable (inout PretendField.State) -> Void = { _ in }
  ) -> PretendField {
    let field = PretendField()
    field.edit {
      $0 = observed.state
      ($0.text, $0.caret) = ("hello", 5)
      change(&$0)
    }
    return field
  }

  private func reader(of editor: PretendField) -> SuggestionReader {
    SuggestionReader(app: { _ in editor }, watch: { _, _ in nil })
  }

  @Test func nativeDocumentEditorsWithMissingLabelsCanSuggestAndCheckSpelling() async {
    for editor in [editor(.textEdit), editor(.oneMarkdown)] {
      let reader = reader(of: editor)
      #expect(await reader.look(at: 1, coverage: .webOnly) == .closed)
      for coverage in [SuggestionReader.Coverage.native, .extended] {
        #expect(await reader.look(at: 1, coverage: coverage) == .open)
        #expect(await reader.paragraph()?.before == "hello")
        #expect(await reader.prose()?.before == "hello")
      }
      editor.edit {
        $0.names[.hint] = "PIN"
        $0.texts = []
      }
      #expect(await reader.prose() == nil)
      #expect(await reader.paragraph() == nil)
      #expect(editor.state.withLock { $0.texts.isEmpty })
    }
  }

  @Test func missingLabelsStayClosedOutsideTheKnownDocumentViews() async {
    for editor in [
      editor(.textEdit) { $0.names[.name] = "Other view" },
      editor(.textEdit) { $0.errors[.name] = .failure },
      editor(.textEdit) { $0.errors[.label] = .cannotComplete },
      editor(.oneMarkdown) { $0.bundle = "other.app" },
      editor(.oneMarkdown) { $0.ancestors = [.page] },
      editor(.oneMarkdown) { $0.ancestors = [.init(role: "AXGroup"), .window] },
      editor(.oneMarkdown) { $0.role = "AXTextField" },
      editor(.oneMarkdown) { $0.isProtected = true },
      editor(.oneMarkdown) { $0.subrole = "AXSecureTextField" },
      editor(.oneMarkdown) { $0.errors[.name] = .cannotComplete },
      editor(.oneMarkdown) { $0.errors[.protected] = .failure },
      editor(.oneMarkdown) { $0.errors[.title] = .failure },
    ] {
      let reader = reader(of: editor)
      for coverage in [SuggestionReader.Coverage.native, .extended, .webOnly] {
        #expect(await reader.look(at: 1, coverage: coverage) != .open)
        #expect(await reader.paragraph() == nil)
        #expect(await reader.prose() == nil)
      }
      #expect(editor.state.withLock { $0.texts.isEmpty })
    }
  }

  @Test func webEditorsRequireOptInAndBrowserChromeStaysClosed() async {
    let editor = editor(.webTextArea)
    let reader = reader(of: editor)
    #expect(await reader.look(at: 1) == .closed)
    for coverage in [SuggestionReader.Coverage.extended, .webOnly] {
      #expect(await reader.look(at: 1, coverage: coverage) == .open)
      #expect(await reader.paragraph()?.before == "hello")
    }
    editor.edit {
      $0.ancestors = [.window]
      $0.errors[.webName] = .noValue
    }
    #expect(await reader.paragraph() == nil)
    #expect(await reader.look(at: 1, coverage: .webOnly) == .closed)
    editor.edit { $0.errors[.webName] = nil }
    #expect(await reader.look(at: 1, coverage: .webOnly) == .closed)
    #expect(await reader.look(at: 1, coverage: .extended) == .open)
  }

  @Test func incompleteAncestryDoesNotGrantNativeAccess() async {
    let editor = editor(.webTextArea) {
      $0.ancestors = [.init()]
    }
    let reader = reader(of: editor)
    for coverage in [SuggestionReader.Coverage.native, .extended, .webOnly] {
      #expect(await reader.look(at: 1, coverage: coverage) == .silent)
      #expect(await reader.paragraph() == nil)
    }
    #expect(editor.state.withLock { $0.texts.isEmpty })
  }

  @Test func unsafeMetadataStopsReadsEvenWithoutAFocusChange() async {
    for label in [
      "Address and search bar", "xterm-helper-textarea", "Terminal input", "PIN",
      "PINField", "OTPInput", "CVVField", "PIN1", "PINNumber", "2FAInput", "2faField",
    ] {
      let editor = editor(.webTextArea)
      let reader = reader(of: editor)
      #expect(await reader.look(at: 1, coverage: .webOnly) == .open)
      editor.edit { $0.names[.label] = label }
      let target = SuggestionReader.Target(
        range: NSRange(location: 0, length: 5), typed: "hello", sentence: 0, caret: 5)
      #expect(await reader.change(of: target, mark: .zero) == .other, "\(label)")
      #expect(await reader.paragraph() == nil, "\(label)")
      #expect(await reader.look(at: 1, coverage: .extended) == .closed, "\(label)")
      #expect(editor.state.withLock { $0.texts.isEmpty }, "\(label)")
    }
  }

  @Test func webSecretFieldNameVariantsStayClosedWithoutBlockingOrdinaryWords() async {
    for label in [
      "PINField", "OTPInput", "OTPField", "CVVField", "CVCField", "PIN1", "PINNumber",
      "2FA", "2FAField", "2FAInput", "2fa1", "user2FA",
    ] {
      let editor = editor(.webTextArea)
      editor.edit {
        $0.text = "123456"
        $0.caret = 6
        $0.names[.name] = label
      }
      let reader = reader(of: editor)
      for coverage in [SuggestionReader.Coverage.webOnly, .extended] {
        #expect(await reader.look(at: 1, coverage: coverage) == .closed, "\(label) \(coverage)")
        #expect(await reader.paragraph() == nil, "\(label) \(coverage)")
      }
      #expect(editor.state.withLock { $0.texts.isEmpty }, "\(label)")
    }
    for label in ["Pinned", "Pinned notes", "Spinner", "Optical", "Codec", "Name"] {
      let editor = editor(.webTextArea)
      editor.edit { $0.names[.name] = label }
      let reader = reader(of: editor)
      #expect(await reader.look(at: 1, coverage: .webOnly) == .open, "\(label)")
      #expect(await reader.paragraph()?.before == "hello", "\(label)")
    }
  }
}
