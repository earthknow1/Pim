import Foundation
import SwiftOperators
import SwiftParser
import SwiftSyntax

/// Parse the same Swift the compiler sees. Ignore comments, tests and user content.
final class UIChecks: SyntaxVisitor {
  private let location: SourceLocationConverter
  private let settings: Bool
  private(set) var findings: [String] = []

  init(_ tree: SourceFileSyntax, file: String, settings: Bool) {
    self.location = SourceLocationConverter(fileName: file, tree: tree)
    self.settings = settings
    super.init(viewMode: .sourceAccurate)
  }

  private func report(_ node: some SyntaxProtocol, _ reason: String) {
    let start = node.startLocation(converter: location)
    findings.append("\(start.file):\(start.line):\(start.column): error: \(reason)")
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    let name =
      call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName.text
      ?? call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text
      ?? ""
    if name == "Localized" {
      checkPair(call)
      return .skipChildren
    }
    guard settings else { return .visitChildren }

    if name == "font", let font = call.arguments.first?.expression,
      !font.trimmedDescription.hasPrefix("SettingsStyle.")
    {
      report(font, "Choose the font role from SettingsStyle.")
    }
    let measured = [
      "padding", "frame", "cornerRadius", "lineSpacing", "offset", "fixed", "settingsPicker",
    ].contains(name)
    let visible = [
      "Text", "TextField", "Toggle", "Button", "Label", "Picker", "Menu", "Link", "help",
      "accessibilityLabel", "accessibilityHint", "accessibilityValue",
    ].contains(name)
    for (index, arg) in call.arguments.enumerated() {
      let label = arg.label?.text ?? ""
      if measured || ["spacing", "cornerRadius", "lineWidth", "minimum", "maximum"].contains(label)
      {
        for token in arg.expression.tokens(viewMode: .sourceAccurate) {
          switch token.tokenKind {
          case .integerLiteral(let value), .floatLiteral(let value):
            if Double(value) != 0 { report(token, "Move this measurement into SettingsStyle.") }
          default: break
          }
        }
      }
      if (visible && index == 0) || ["title", "detail", "help", "prompt"].contains(label),
        let literal = arg.expression.as(StringLiteralExprSyntax.self)
      {
        // Only the static part of an interpolation is copy. Brand and model metadata
        // are shown verbatim in both languages.
        let words = literal.segments.compactMap { $0.as(StringSegmentSyntax.self)?.content.text }
          .joined().trimmingCharacters(in: .whitespacesAndNewlines)
        if words.rangeOfCharacter(from: .letters) != nil,
          !["Smart Fix", "Pim", "GGUF Q4_K_M"].contains(words)
        {
          report(literal, "Use a paired Localized string or a shared S key for Settings copy.")
        }
      }
    }
    return .visitChildren
  }

  private func checkPair(_ call: FunctionCallExprSyntax) {
    let strings = call.arguments.compactMap { $0.expression.as(StringLiteralExprSyntax.self) }
    guard strings.count == 2 else {
      report(call, "Localized needs Thai and English string literals.")
      return
    }
    if placeholders(strings[0]) != placeholders(strings[1]) {
      report(call, "Thai and English must carry the same format arguments and interpolated values.")
    }
  }

  private func placeholders(_ text: StringLiteralExprSyntax) -> [String] {
    var values: [String] = []
    var copy = ""
    for segment in text.segments {
      if let literal = segment.as(StringSegmentSyntax.self) {
        copy += literal.content.text
      } else if let interpolation = segment.as(ExpressionSegmentSyntax.self) {
        let argument = interpolation.expressions
        // A grammatical singular/plural choice adds no data to the translated string.
        if let choice = argument.first?.expression.as(TernaryExprSyntax.self),
          choice.thenExpression.is(StringLiteralExprSyntax.self),
          choice.elseExpression.is(StringLiteralExprSyntax.self)
        {
          continue
        }
        values.append(argument.trimmedDescription)
      }
    }
    if copy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && values.isEmpty {
      report(text, "An empty translation is not visible or accessible.")
    }
    let formats = copy.replacingOccurrences(of: "%%", with: "")
      .matches(of: #/%([0-9]+\$)?[-+0-9.]*[lhz]*[diouxXfFeEgGcCsSp@]/#)
      .map { String($0.0) }
    return formats + values.sorted()
  }
}

func check(_ source: String, file: String, settings: Bool) -> [String] {
  let tree = Parser.parse(source: source)
  let checker = UIChecks(tree, file: file, settings: settings)
  checker.walk(OperatorTable.standardOperators.foldAll(tree) { _ in })
  return checker.findings
}

// Keep the rule checks executable. A parser/toolchain change must not silently turn them off.
for example in [
  #"Text("Hardcoded")"#,
  #"Text(S.ready.s).font(.system(size: 13))"#,
  #"VStack(spacing: 8) { }"#,
  #"Button(S.done.s) {}.padding(.leading, 18)"#,
  #"Localized("ข้อความ %@", "Text")"#,
  #"Localized("แอป \(name)", "App \(differentName)")"#,
  #"Localized("", "Ready")"#,
] {
  precondition(!check(example, file: "rejected", settings: true).isEmpty, "Rule missed \(example)")
}
let allowed =
  #"Text(Localized("แอป \(name)", "App \(name)").s).font(SettingsStyle.label).frame(maxWidth: .infinity)"#
precondition(check(allowed, file: "accepted", settings: true).isEmpty)

let root = URL(fileURLWithPath: "Sources/TypingAssistant", isDirectory: true)
guard let paths = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
  fatalError("Run from the repository root.")
}
var errors = [String]()
var files = 0
for case let file as URL in paths where file.pathExtension == "swift" {
  let source = try String(contentsOf: file, encoding: .utf8)
  errors += check(source, file: file.path, settings: file.pathComponents.contains("Settings"))
  files += 1
}
guard files > 0 else { fatalError("No Swift app sources found.") }
if !errors.isEmpty {
  for error in errors.sorted() { print(error) }
  exit(1)
}
print("UI rules passed for \(files) Swift files")
