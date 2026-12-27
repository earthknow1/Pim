import AppKit
import Testing

@testable import TypingAssistantCore

@Suite struct SuggestionCoverageTests {
  private final class Editor: ReadOnlyElement, Sendable {
    let field = PretendField(identity: 0)
    let parent = PretendField(identity: 1)

    init() {
      parent.edit { $0.role = "AXWebArea" }
      field.edit {
        $0.isWeb = true
        $0.text = "hello"
        $0.caret = 5
      }
    }

    func ask(_ attribute: ReadOnlyAttribute) -> (status: AXError, value: CFTypeRef?) {
      field.ask(attribute)
    }

    func ask(_ question: ReadOnlyQuestion, about argument: CFTypeRef) -> CFTypeRef? {
      field.ask(question, about: argument)
    }

    func element(_ attribute: ReadOnlyAttribute) -> (any ReadOnlyElement)? {
      switch attribute {
      case .focused: return self
      case .parent: return parent
      default: return field.element(attribute)
      }
    }

    func isSame(as other: any ReadOnlyElement) -> Bool { self === (other as? Editor) }

    var reader: SuggestionReader {
      SuggestionReader(app: { _ in self }, watch: { _, _ in nil })
    }
  }

  @Test func webEditorsRequireOptInAndBrowserChromeStaysClosed() async {
    let editor = Editor()
    let reader = editor.reader
    #expect(await reader.look(at: 1) == .closed)
    for coverage in [SuggestionReader.Coverage.extended, .webOnly] {
      #expect(await reader.look(at: 1, coverage: coverage) == .open)
      #expect(await reader.paragraph()?.before == "hello")
    }
    editor.parent.edit { $0.role = "AXWindow" }
    #expect(await reader.paragraph() == nil)
    #expect(await reader.look(at: 1, coverage: .webOnly) == .closed)
    editor.field.edit { $0.isWeb = false }
    #expect(await reader.look(at: 1, coverage: .webOnly) == .closed)
    #expect(await reader.look(at: 1, coverage: .extended) == .open)
  }

  @Test func incompleteAncestryDoesNotGrantNativeAccess() async {
    let editor = Editor()
    editor.field.edit { $0.isWeb = false }
    editor.parent.edit { $0.role = nil }
    let reader = editor.reader
    for coverage in [SuggestionReader.Coverage.native, .extended, .webOnly] {
      #expect(await reader.look(at: 1, coverage: coverage) == .silent)
      #expect(await reader.paragraph() == nil)
    }
    #expect(editor.field.state.withLock { $0.texts.isEmpty })
  }

  @Test func unsafeMetadataStopsReadsEvenWithoutAFocusChange() async {
    for label in [
      "Address and search bar", "xterm-helper-textarea", "Terminal input", "PIN",
      "PINField", "OTPInput", "CVVField", "PIN1", "PINNumber", "2FAInput", "2faField",
    ] {
      let editor = Editor()
      let reader = editor.reader
      #expect(await reader.look(at: 1, coverage: .webOnly) == .open)
      editor.field.edit { $0.names[.label] = label }
      let target = SuggestionReader.Target(
        range: NSRange(location: 0, length: 5), typed: "hello", sentence: 0, caret: 5)
      #expect(await reader.change(of: target, mark: .zero) == .other, "\(label)")
      #expect(await reader.paragraph() == nil, "\(label)")
      #expect(await reader.look(at: 1, coverage: .extended) == .closed, "\(label)")
      #expect(editor.field.state.withLock { $0.texts.isEmpty }, "\(label)")
    }
  }

  @Test func webSecretFieldNameVariantsStayClosedWithoutBlockingOrdinaryWords() async {
    for label in [
      "PINField", "OTPInput", "OTPField", "CVVField", "CVCField", "PIN1", "PINNumber",
      "2FA", "2FAField", "2FAInput", "2fa1", "user2FA",
    ] {
      let editor = Editor()
      editor.field.edit {
        $0.text = "123456"
        $0.caret = 6
        $0.names[.name] = label
      }
      let reader = editor.reader
      for coverage in [SuggestionReader.Coverage.webOnly, .extended] {
        #expect(await reader.look(at: 1, coverage: coverage) == .closed, "\(label) \(coverage)")
        #expect(await reader.paragraph() == nil, "\(label) \(coverage)")
      }
      #expect(editor.field.state.withLock { $0.texts.isEmpty }, "\(label)")
    }
    for label in ["Pinned", "Pinned notes", "Spinner", "Optical", "Codec", "Name"] {
      let editor = Editor()
      editor.field.edit { $0.names[.name] = label }
      let reader = editor.reader
      #expect(await reader.look(at: 1, coverage: .webOnly) == .open, "\(label)")
      #expect(await reader.paragraph()?.before == "hello", "\(label)")
    }
  }
}
