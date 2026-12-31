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

  private func callee(_ call: FunctionCallExprSyntax) -> String {
    call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName.text
      ?? call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text
      ?? ""
  }

  private func usesFormStyleOrSitsInMenu(_ picker: FunctionCallExprSyntax) -> Bool {
    var node = Syntax(picker)
    while let member = node.parent?.as(MemberAccessExprSyntax.self),
      let modifier = member.parent?.as(FunctionCallExprSyntax.self)
    {
      if callee(modifier) == "settingsPicker" { return true }
      node = Syntax(modifier)
    }
    while let parent = node.parent {
      if let owner = parent.as(FunctionCallExprSyntax.self), callee(owner) == "Menu" { return true }
      node = parent
    }
    return false
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    let name = callee(call)
    if name == "Localized" {
      checkPair(call)
      return .skipChildren
    }
    guard settings else { return .visitChildren }

    if name == "Picker", !usesFormStyleOrSitsInMenu(call) {
      report(
        call, "Use SettingsView.choice for a fixed list or attach .settingsPicker() to this Picker."
      )
    }
    if name == "pickerStyle" || name == "toggleStyle",
      let style = call.arguments.first?.expression
    {
      let value = style.as(MemberAccessExprSyntax.self)?.declName.baseName.text
      if name == "pickerStyle" && value != "menu" || name == "toggleStyle" && value == "button" {
        report(
          style,
          "Use SettingsView.choice for one selection or a .switch for an independent setting.")
      }
    }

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

/// Names that few files may use, and what to use everywhere else. A listed file that no longer
/// uses its names is an error too, so the lists stay exact and can only shrink.
///
/// `name` matches anywhere, `.name` a member, `name(` a call, `name(label:` a call with that
/// first label, `label:` any argument with that label and `Base.name` a member of that base.
struct OnlyHere {
  let names: Set<String>
  let files: Set<String>
  let instead: String
}

let onlyHere: [OnlyHere] = [
  OnlyHere(
    names: [
      "AXIsProcessTrusted", "AXIsProcessTrustedWithOptions", "CGPreflightPostEventAccess",
    ],
    files: ["ControlAccess.swift"],
    instead: "Ask ControlAccess. A grant for some apps alone cannot run the keyboard listener."
  ),
  OnlyHere(
    names: [".processTrusted("], files: ["CompatibilityController.swift"],
    instead: "Take the answer from the caller. Every part must hear when the permission goes away."
  ),
  OnlyHere(
    names: ["AXUIElementSetAttributeValue", "AXUIElementPerformAction"],
    files: ["AccessibilityText.swift", "FocusedElement.swift"],
    instead: "Write with TextAccess.replace. It checks the field before and reads it back after."),
  OnlyHere(
    names: ["postToPid", "postToPSN", "tapPostEvent", "post(tap:", ".post(tap:"],
    files: ["AccessibilityText.swift", "CompatibilityController.swift"],
    instead: "Type with TextAccess.replace. It stops when the field, the app or the focus changes."),
  OnlyHere(
    names: ["atPrompt:"],
    files: ["CompatibilityController.swift", "FieldText.swift", "RetypeController.swift"],
    instead: "Use FieldText(text, for: field). It asks the field itself if it is a terminal."),
  OnlyHere(
    names: ["keyboardEventSource:"], files: ["KeyboardReplacement.swift"],
    instead: "Build key events with KeyboardReplacement, which marks them as typed by Pim."),
  OnlyHere(
    names: ["tapCreate", "tapEnable", "tapCreateForPid", "CGEventTapCreate"],
    files: ["InputMonitor.swift"],
    instead: "Add the case to InputMonitor. A second tap can freeze the keyboard of the whole Mac."),
  OnlyHere(
    names: [
      "AXUIElementCopyAttributeValue", "AXUIElementCopyAttributeValues",
      "AXUIElementCopyMultipleAttributeValues", "AXUIElementCopyParameterizedAttributeValue",
      "AXUIElementIsAttributeSettable", "AXUIElementSetMessagingTimeout",
    ],
    files: [
      "AccessibilityText.swift", "AppDelegate.swift", "CompatibilityController.swift",
      "FocusedElement.swift", "KeyboardFocus.swift", "SuggestionReader.swift",
    ],
    instead: "Ask through FocusedElement. It limits how long a slow app can hold up the keyboard."),
  OnlyHere(
    names: ["AXValueGetValue"], files: ["AccessibilityText.swift"],
    instead: "Read with the helpers in AccessibilityText. They refuse numbers that would crash Pim."
  ),
  OnlyHere(
    names: ["NSPasteboard"],
    files: [
      "AppDelegate.swift", "CaptureText.swift", "CompatibilityController.swift",
      "QuickActionsWindow.swift", "QuickInput.swift", "Strings.swift",
    ],
    instead: "Pass the text to a copy that exists. The clipboard belongs to the user."),
  OnlyHere(
    names: [
      "URLSession", "URLRequest", "NSURLConnection", "NWConnection", "CFSocketCreate",
      "CFStreamCreatePairWithSocketToHost", "WKWebView", "AsyncImage", "socket(",
    ],
    files: ["ModelDownload.swift"],
    instead: "Pim only goes online to download a model. Use ModelDownload."),
  OnlyHere(
    names: [
      "Data(contentsOf:", "NSData(contentsOf:", "String(contentsOf:", "NSImage(contentsOf:",
      "XMLParser(contentsOf:", "NSImage(byReferencing:", "URL.lines", ".resourceBytes",
    ],
    files: ["LayoutEngine.swift", "RustBridge.swift", "SmartFix.swift"],
    instead: "Take the bytes as a parameter. With a web address this call goes online."),
  OnlyHere(
    names: [
      "Process", "posix_spawn", "NSAppleScript", "NSUserAppleScriptTask", "system(", "popen",
    ],
    files: [
      "BundledHelper.swift", "CapsLockDelay.swift", "LocalModelRunner.swift", "LomasubVoice.swift",
      "OCRRecovery.swift", "TranslationModelSession.swift",
    ],
    instead: "Use a runner that exists. It ends its helper and limits how much it may answer."),
  OnlyHere(
    names: [".opposite"],
    files: [
      "KeyHistory.swift", "Layout.swift", "PimInputController.swift", "TranslationRules.swift",
      "TypingSession.swift",
    ],
    instead: "Ask layout.afterFix(behind:). It keeps the Thai keyboard behind Thai text."),
  OnlyHere(
    names: ["process.run"], files: ["BundledHelper.swift", "CapsLockDelay.swift"],
    instead: "Start it with BundledHelper.run. It checks the signature of Pim's own helpers."),
  // The job in LocalModelRunner is a type of its own, not a process.
  OnlyHere(
    names: ["job.run"], files: ["LocalModelRunner.swift"],
    instead: "Start it with BundledHelper.run. It checks the signature of Pim's own helpers."),
  OnlyHere(
    names: [
      "Logger", "OSLog", "os_log", "NSLog", "print(", "debugPrint(", "dump(", "fputs", "fopen",
      "FileHandle.standardError",
    ],
    files: ["AppDelegate.swift", "Diagnostics.swift"],
    instead: "Record a DiagnosticEvent with fixed values. Typed text must never reach a log."),
  OnlyHere(
    names: [
      ".createFile", "forWritingTo:", "forWritingAtPath:", "forUpdating:", "OutputStream",
      "NSKeyedArchiver", ".write(to:", ".write(toFile:", ".write(toFileAt:",
    ],
    files: ["Diagnostics.swift"],
    instead: "Keep it in memory. Only diagnostics go to a file, and never with the user's text."),
  OnlyHere(
    names: ["UserDefaults", "CFPreferencesSetAppValue", "AppStorage", "SceneStorage"],
    files: [
      "AIFloatingWindows.swift", "LabsRecord.swift", "LocalModels.swift", "MistakeCount.swift",
      "PermissionSetup.swift", "PersonalGlossary.swift", "Preferences.swift", "SettingsModel.swift",
      "Tutorial.swift", "UsageCount.swift", "VoicePreferences.swift", "VoiceStatusPanel.swift",
    ],
    instead: "Add the setting to Preferences. It must never hold text that the user typed."),
  OnlyHere(
    names: [
      "NSApp.activate", "shared.activate", ".activateIgnoringOtherApps", "ignoringOtherApps:",
      "current.activate", "NSAlert", ".runModal",
    ],
    files: ["PermissionSetup.swift", "SettingsWindow.swift", "Tutorial.swift"],
    instead: "Show a non-activating panel or a notice. The app of the user keeps the focus."),
  OnlyHere(
    names: [".styleMask"], files: [],
    instead: "Give the style where the panel is made, so that one place shows it takes no focus."),
  OnlyHere(
    names: ["main.sync"], files: [],
    instead: "Use async, or enqueue in InputMonitor. The key waits for as long as the main thread."
  ),
  OnlyHere(
    names: ["readToEnd", "readDataToEndOfFile", ".availableData"],
    files: ["LocalModelRunner.swift", "OCRRecovery.swift"],
    instead: "Use a runner that exists. It reads off the main thread and stops a slow helper."),
  OnlyHere(
    names: [".waitUntilExit"],
    files: ["CapsLockDelay.swift", "LocalModelRunner.swift", "OCRRecovery.swift"],
    instead: "Use a runner that exists. It waits off the main thread and stops a slow helper."),
  OnlyHere(
    names: [".localizedDescription"], files: [],
    instead: "Say what happened and what to do with Localized. This follows the language of macOS."
  ),
  OnlyHere(
    names: ["Thread", "sleep(", "usleep(", "DispatchGroup", ".sync", ".sync("],
    files: ["InputMonitor.swift"],
    instead: "Use async code and Task.sleep. A blocked main thread holds up every key on the Mac."),
  OnlyHere(
    names: ["DispatchSemaphore"], files: ["CapsLockDelay.swift", "InputMonitor.swift"],
    instead: "Use async code. Only tap teardown, startup and the final Caps Lock restore may wait."),
  OnlyHere(
    names: ["@unchecked"],
    files: [
      "InputMonitor.swift", "LayoutEngine.swift", "ModelDownload.swift", "RustBridge.swift",
      "VoiceCapture.swift",
    ],
    instead: "Use an actor, @MainActor or a lock that owns the value, so the compiler can check it."
  ),
  OnlyHere(
    names: ["nonisolated(unsafe)"], files: ["ControlAccess.swift", "RecognizedLine.swift"],
    instead: "Use an actor, @MainActor or a lock that owns the value, so the compiler can check it."
  ),
  OnlyHere(
    names: ["SFSpeechAudioBufferRecognitionRequest", "SFSpeechURLRecognitionRequest"],
    files: ["AppleVoice.swift"],
    instead: "Use AppleVoice. It sets requiresOnDeviceRecognition, so no recording leaves the Mac."),
  OnlyHere(
    names: ["processInfo.environment", "getenv", "setenv"], files: [],
    instead: "Use a parameter or a preference. Whoever starts Pim must not change what it does."),
  OnlyHere(
    names: [".custom(", "NSFont(name:", "Font(name:"], files: [],
    instead: "Use the system font. It has Thai letters and follows the settings of the Mac."),
]

/// Address and app names that only the file with the matching check may hold.
let textOnlyHere: [(pattern: String, files: Set<String>, instead: String)] = [
  (
    #"^https?://"#,
    ["LocalModels.swift", "MenuBarIcon.swift", "PimWordmark.swift", "VoiceAssets.swift"],
    "Pim opens no address of its own except the pinned model downloads."
  ),
  (
    #"^(com\.apple\.Terminal|com\.googlecode\.iterm2|com\.mitchellh\.ghostty|net\.kovidgoyal\.kitty|org\.alacritty|dev\.warp\..*|.*wezterm)$"#,
    ["AccessibilityText.swift"],
    "Ask AccessibilityText.isTerminal. A second list of terminals would miss the next one."
  ),
  (
    "^AXReplaceRangeWithText$", ["AccessibilityText.swift"],
    "Write with TextAccess.replace. It checks the field before and reads it back after."
  ),
]

/// Floating surfaces are English only, as Earth decided. Settings, menu and notices are bilingual.
let floating: Set = [
  "AIFloatingWindows.swift", "LiquidGlassStyle.swift", "QuickActionsWindow.swift",
  "QuickInput.swift", "SpellingPanel.swift", "SuggestionLine.swift",
]
/// Files that hold English on purpose: floating surfaces, instructions for a model, diagnostics,
/// model names, search words and the rule for a signature. A whole English sentence anywhere else
/// misses its Thai half.
let english: Set = floating.union([
  "AIOptions.swift", "AppleFoundationAI.swift", "BundledHelper.swift", "Diagnostics.swift",
  "EnglishCheck.swift", "ModelSummary.swift", "OCRPreparation.swift", "Preferences.swift",
  "RegionOverlay.swift",
  "ResultComparison.swift", "SettingsModel.swift", "Strings.swift", "TranslationWorkflow.swift",
  "Tutorial.swift", "VoiceSettings.swift",
])
/// Real windows, which may take the focus.
let windows: Set = ["PermissionSetup.swift", "SettingsWindow.swift", "Tutorial.swift"]
let thai = #/[\u{0E00}-\u{0E7F}]/#

/// Keep each risky system call in the file that has the checks around it.
final class Boundaries: SyntaxVisitor {
  private let location: SourceLocationConverter
  private let file: String
  private let app: Bool
  private var lines: Set<[Int]> = []
  private(set) var findings: [String] = []
  /// The rules that this file is listed for and needs.
  private(set) var used: Set<Int> = []

  init(_ tree: SourceFileSyntax, file: String) {
    self.location = SourceLocationConverter(fileName: file, tree: tree)
    self.file = String(file.split(separator: "/").last ?? "")
    self.app = !file.contains("TypingAssistantCore/") && !file.contains("PimOCR/")
    super.init(viewMode: .sourceAccurate)
  }

  private func report(_ node: some SyntaxProtocol, _ reason: String) {
    let start = node.startLocation(converter: location)
    findings.append("\(start.file):\(start.line):\(start.column): error: \(reason)")
  }

  private func use(_ keys: String..., at node: some SyntaxProtocol) {
    for (index, rule) in onlyHere.enumerated() {
      guard let key = keys.first(where: rule.names.contains) else { continue }
      if rule.files.contains(file) {
        used.insert(index)
      } else if lines.insert([index, node.startLocation(converter: location).line]).inserted {
        report(node, "\(key) does not belong in this file. \(rule.instead)")
      }
    }
  }

  override func visit(_ token: TokenSyntax) -> SyntaxVisitorContinueKind {
    if case .identifier(let name) = token.tokenKind {
      use(name.replacingOccurrences(of: "`", with: ""), at: token)
    }
    return .skipChildren
  }

  override func visit(_ attribute: AttributeSyntax) -> SyntaxVisitorContinueKind {
    use("@" + attribute.attributeName.trimmedDescription, at: attribute)
    return .visitChildren
  }

  override func visit(_ modifier: DeclModifierSyntax) -> SyntaxVisitorContinueKind {
    use(modifier.trimmedDescription, at: modifier)
    return .visitChildren
  }

  override func visit(_ macro: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
    use("#" + macro.macroName.text, at: macro)
    return .visitChildren
  }

  override func visit(_ argument: LabeledExprSyntax) -> SyntaxVisitorContinueKind {
    if let label = argument.label?.text { use(label + ":", at: argument) }
    return .visitChildren
  }

  override func visit(_ member: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
    let name = member.declName.baseName.text
    let base =
      member.base?.as(MemberAccessExprSyntax.self)?.declName.baseName.text
      ?? member.base?.trimmedDescription ?? ""
    use("." + name, base + "." + name, at: member.declName)
    // The lines of a web address have to be awaited. Those of a String or a view model do not.
    if name == "lines", base != "bytes",
      base.contains(#/(?i)url|address/#) || isAwaited(member)
    {
      use("URL.lines", at: member.declName)
    }
    if floating.contains(file), base == "S" {
      report(member, "Write this label in English. Floating surfaces are English only.")
    }
    return .visitChildren
  }

  private func isAwaited(_ node: some SyntaxProtocol) -> Bool {
    var child = Syntax(node)
    while let parent = child.parent, !parent.is(CodeBlockItemSyntax.self) {
      if parent.is(AwaitExprSyntax.self) { return true }
      if let loop = parent.as(ForStmtSyntax.self) {
        return loop.awaitKeyword != nil && loop.sequence.id == child.id
      }
      child = parent
    }
    return false
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    let member = call.calledExpression.as(MemberAccessExprSyntax.self)
    let plain = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName
    guard let callee = member?.declName.baseName ?? plain else { return .visitChildren }
    let name = (member == nil ? "" : ".") + callee.text + "("
    use(name, name + (call.arguments.first?.label?.text ?? "") + ":", at: callee)

    if let mask = call.arguments.first(where: { $0.label?.text == "styleMask" })?.expression {
      if !windows.contains(file), !keepsFocus(mask.trimmedDescription) {
        report(mask, "Add .nonactivatingPanel, or the app of the user loses its focus.")
      }
    } else if plain?.text == "NSPanel" || plain?.text == "NSWindow" {
      report(callee, "Give the window a styleMask with .nonactivatingPanel.")
    }
    if plain?.text == "FieldText",
      call.arguments.contains(where: { $0.expression.is(BooleanLiteralExprSyntax.self) })
    {
      report(
        callee, "Ask isTerminal for this field. A fixed answer lets a line break press Return.")
    }
    if plain?.text == "Localized" {
      if floating.contains(file) {
        report(callee, "Write this label in English. Floating surfaces are English only.")
      }
      checkLanguages(call)
    }
    return .visitChildren
  }

  /// Every choice has to name it, as in `large ? [.titled, .nonactivatingPanel] : [.borderless]`.
  private func keepsFocus(_ mask: String) -> Bool {
    let lists = mask.matches(of: #/\[[^\]]*\]/#).map(\.output)
    let rest = mask.replacing(#/\[[^\]]*\]/#, with: "")
    return mask.contains(".nonactivatingPanel")
      && lists.allSatisfy { $0.contains(".nonactivatingPanel") }
      && !rest.contains(#/\.(?:titled|borderless|closable|resizable|utilityWindow|hudWindow)\b/#)
  }

  /// `request.requiresOnDeviceRecognition = …` takes nothing but `true`.
  override func visit(_ sequence: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
    let parts = Array(sequence.elements)
    if parts.count > 2, parts[1].is(AssignmentExprSyntax.self),
      parts[0].as(MemberAccessExprSyntax.self)?.declName.baseName.text
        == "requiresOnDeviceRecognition",
      parts.count > 3 || parts[2].trimmedDescription != "true"
    {
      report(sequence, "Set this to true and nothing else, or the recording goes to Apple.")
    }
    return .visitChildren
  }

  private func checkLanguages(_ pair: FunctionCallExprSyntax) {
    let texts = pair.arguments.compactMap { argument in
      argument.expression.as(StringLiteralExprSyntax.self)?.segments
        .compactMap { $0.as(StringSegmentSyntax.self)?.content.text }.joined()
    }
    guard texts.count == 2 else { return }
    // An English text may hold a Thai example, such as a word that Pim corrects.
    if texts[1].matches(of: thai).count > texts[1].matches(of: #/[A-Za-z]/#).count {
      report(pair, "The second text is the English one. Put the Thai text first.")
    }
    if !texts[0].contains(thai), texts[0] != texts[1], texts[0].contains(#/[A-Za-z]{2}/#) {
      report(pair, "The first text is the Thai one, and this has no Thai in it.")
    }
  }

  override func visit(_ text: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    let value = text.segments.compactMap { $0.as(StringSegmentSyntax.self)?.content.text }.joined()
    for rule in textOnlyHere
    where !rule.files.contains(file)
      && value.range(of: rule.pattern, options: .regularExpression) != nil
    {
      report(text, rule.instead)
    }
    let call = text.parent?.parent?.parent?.as(FunctionCallExprSyntax.self)
    if app, !english.contains(file), call?.calledExpression.trimmedDescription != "Localized",
      value.contains(#/[A-Za-z]{2,} [A-Za-z]+ [A-Za-z]{2,}/#)
    {
      report(text, "Show this with Localized(thai, english). Pim speaks both languages.")
    }
    if floating.contains(file), value.contains(thai) {
      report(text, "Write this label in English. Floating surfaces are English only.")
    }
    return .visitChildren
  }
}

/// Tests run one after another in one process and share its settings with every later test.
final class SharedSettings: SyntaxVisitor {
  private static let writers = #/^(?:set[A-Z]|save|select|clear|migrate|remember|useLast)/#
  private static let restorers: Set = [
    "preserveDefaults", "prepareRecoveryPreferences", "overrideTutorialVoiceDefaults",
  ]
  private let location: SourceLocationConverter
  private(set) var findings: [String] = []

  init(_ tree: SourceFileSyntax, file: String) {
    self.location = SourceLocationConverter(fileName: file, tree: tree)
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ test: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    guard
      test.attributes.contains(where: {
        $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "Test"
      }), let body = test.body
    else { return .visitChildren }
    let calls = Calls(viewMode: .sourceAccurate)
    calls.walk(body)
    guard let write = calls.writes.first, !calls.saved.contains(where: { $0 < write.position })
    else { return .skipChildren }
    let start = write.startLocation(converter: location)
    findings.append(
      "\(start.file):\(start.line):\(start.column): error: \(test.name.text) changes the settings of "
        + "every later test. Pass defaults: with a suite of its own, or put this before the change: "
        + "let restore = preserveDefaults([key]); defer { restore() }"
    )
    return .skipChildren
  }

  private final class Calls: SyntaxVisitor {
    private(set) var writes: [FunctionCallExprSyntax] = []
    /// Where a helper saved the settings. In a `defer` it would save what the test has changed.
    private(set) var saved: [AbsolutePosition] = []
    /// The names of each SettingsModel, whose setters save. macOS keeps the login item.
    private var models: Set<String> = []

    override func visit(_ binding: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
      if let value = binding.initializer?.value, isModel(value) {
        models.insert(binding.pattern.trimmedDescription)
      }
      return .visitChildren
    }

    private func isModel(_ value: ExprSyntax) -> Bool {
      value.as(FunctionCallExprSyntax.self)?.calledExpression.trimmedDescription == "SettingsModel"
        || models.contains(value.trimmedDescription)
    }

    private func isDeferred(_ node: some SyntaxProtocol) -> Bool {
      var parent = node.parent
      while let current = parent, !current.is(DeferStmtSyntax.self) { parent = current.parent }
      return parent != nil
    }

    override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
      if let name = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text {
        if SharedSettings.restorers.contains(name), !isDeferred(call) {
          saved.append(call.position)
        }
      } else if let member = call.calledExpression.as(MemberAccessExprSyntax.self) {
        let name = member.declName.baseName.text
        let base = member.base?.trimmedDescription ?? ""
        let own = call.arguments.contains {
          $0.label?.text == "defaults" && !$0.expression.trimmedDescription.hasSuffix(".standard")
        }
        if base == "UserDefaults.standard" && ["set", "removeObject"].contains(name)
          || base == "Preferences" && !own && name.starts(with: SharedSettings.writers)
          || member.base.map(isModel) == true && name.contains(#/^set[A-Z]/#) && name != "setLogin"
        {
          // What a `defer` writes or removes is the repair of an earlier change.
          if !isDeferred(call) { writes.append(call) }
        }
      }
      return .visitChildren
    }
  }
}

/// A suite with a plain name is a file in ~/Library/Preferences of whoever runs the tests. macOS
/// leaves an empty one there even after removePersistentDomain, and 60,421 had gathered in five weeks.
final class SuiteNames: SyntaxVisitor {
  private let location: SourceLocationConverter
  private(set) var findings: [String] = []

  init(_ tree: SourceFileSyntax, file: String) {
    self.location = SourceLocationConverter(fileName: file, tree: tree)
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    guard call.calledExpression.trimmedDescription.hasSuffix("UserDefaults"),
      let argument = call.arguments.first(where: { $0.label?.text == "suiteName" })?.expression,
      let name = plainName(argument)
    else { return .visitChildren }
    let start = name.startLocation(converter: location)
    findings.append(
      "\(start.file):\(start.line):\(start.column): error: This suite leaves a file in "
        + "~/Library/Preferences of whoever runs the tests. Name it with TestSettings.suite(\"…\"), "
        + "which keeps it in a folder that goes away with the test run.")
    return .visitChildren
  }

  /// The text itself, or the text that the nearest declaration of this name gives it.
  private func plainName(_ value: ExprSyntax) -> ExprSyntax? {
    if value.is(StringLiteralExprSyntax.self) { return value }
    guard let name = value.as(DeclReferenceExprSyntax.self)?.baseName.text else { return nil }
    var node = value.parent
    while let scope = node {
      let declared =
        scope.as(CodeBlockItemListSyntax.self)?.compactMap { $0.item.as(VariableDeclSyntax.self) }
        ?? scope.as(MemberBlockItemListSyntax.self)?.compactMap {
          $0.decl.as(VariableDeclSyntax.self)
        } ?? []
      for binding in declared.flatMap(\.bindings) where binding.pattern.trimmedDescription == name {
        return binding.initializer?.value.as(StringLiteralExprSyntax.self).map(ExprSyntax.init)
      }
      node = scope.parent
    }
    return nil
  }
}

/// A limit that is long enough on the Mac of a developer is too short on a busy one, and CI refused
/// two good changes that way. One wait for all has one limit.
final class OwnClocks: SyntaxVisitor {
  /// The wait itself, the run loop of real windows, and a search that may use some time and no more.
  static let files: Set = ["Eventually.swift", "RandomTextTests.swift", "SettingsFixture.swift"]
  private let location: SourceLocationConverter
  private(set) var findings: [String] = []

  init(_ tree: SourceFileSyntax, file: String) {
    self.location = SourceLocationConverter(fileName: file, tree: tree)
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ sequence: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
    let parts = sequence.elements.map(\.trimmedDescription)
    guard isInLoop(sequence),
      zip(parts, parts.dropFirst()).contains(where: { left, right in
        isClock(left) && isComparison(right) || isComparison(left) && isClock(right)
      })
    else { return .visitChildren }
    let start = sequence.startLocation(converter: location)
    findings.append(
      "\(start.file):\(start.line):\(start.column): error: This loop has a time limit of its own, "
        + "which a busy Mac runs out of. Wait with #expect(await eventually { … }), or with "
        + "desk.wait { … } in a test of a line or a row.")
    return .visitChildren
  }

  private func isClock(_ part: String) -> Bool {
    part.contains(#/^((Continuous|Suspending)Clock|Date)?(\(\))?\.now$|^Date\(\)$/#)
  }
  private func isComparison(_ part: String) -> Bool { ["<", "<=", ">", ">="].contains(part) }

  private func isInLoop(_ node: some SyntaxProtocol) -> Bool {
    var parent = node.parent
    while let current = parent, !current.is(FunctionDeclSyntax.self) {
      if current.is(WhileStmtSyntax.self) || current.is(RepeatStmtSyntax.self) { return true }
      parent = current.parent
    }
    return false
  }
}

func check(_ source: String, file: String, settings: Bool) -> [String] {
  let tree = Parser.parse(source: source)
  let checker = UIChecks(tree, file: file, settings: settings)
  checker.walk(OperatorTable.standardOperators.foldAll(tree) { _ in })
  return checker.findings
}

func boundaries(_ source: String, file: String) -> Boundaries {
  let tree = Parser.parse(source: source)
  let checker = Boundaries(tree, file: file)
  checker.walk(tree)
  return checker
}

func sharedSettings(_ source: String, file: String) -> [String] {
  let tree = Parser.parse(source: source)
  let checker = SharedSettings(tree, file: file)
  checker.walk(tree)
  return checker.findings
}

func suiteNames(_ source: String, file: String) -> [String] {
  let tree = Parser.parse(source: source)
  let checker = SuiteNames(tree, file: file)
  checker.walk(tree)
  return checker.findings
}

func ownClocks(_ source: String, file: String) -> [String] {
  let tree = Parser.parse(source: source)
  let checker = OwnClocks(tree, file: file)
  checker.walk(tree)
  return checker.findings
}

// Keep the rule checks executable. A parser/toolchain change must not silently turn them off.
for example in [
  #"Text("Hardcoded")"#,
  #"Text(S.ready.s).font(.system(size: 13))"#,
  #"VStack(spacing: 8) { }"#,
  #"Button(S.done.s) {}.padding(.leading, 18)"#,
  #"Picker(title, selection: mode) { choices }"#,
  #"Picker(title, selection: mode) { choices }.settingsPicker().pickerStyle(.segmented)"#,
  #"Toggle(title, isOn: enabled).toggleStyle(.button)"#,
  #"Localized("ข้อความ %@", "Text")"#,
  #"Localized("แอป \(name)", "App \(differentName)")"#,
  #"Localized("", "Ready")"#,
] {
  precondition(!check(example, file: "rejected", settings: true).isEmpty, "Rule missed \(example)")
}
let allowed =
  #"Text(Localized("แอป \(name)", "App \(name)").s).font(SettingsStyle.label).frame(maxWidth: .infinity)"#
precondition(check(allowed, file: "accepted", settings: true).isEmpty)
for example in [
  #"Picker(title, selection: mode) { choices }.settingsPicker(width: SettingsStyle.Sheet.modeWidth)"#,
  #"Menu { Picker(title, selection: mode) { choices }.pickerStyle(.menu) } label: { icon }"#,
  #"Toggle(title, isOn: enabled).toggleStyle(.switch)"#,
] {
  precondition(check(example, file: "accepted", settings: true).isEmpty, "Rule rejected \(example)")
}
precondition(check("view.pickerStyle(.segmented)", file: "outside", settings: false).isEmpty)
for example in [
  "if AXIsProcessTrusted() { }",
  "AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString)",
  "AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &value)",
  "event.postToPid(pid)",
  "event.post(tap: .cghidEventTap)",
  "CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)",
  "let board = NSPasteboard.general",
  "let (data, _) = try await URLSession.shared.data(from: url)",
  "let make = Process.self",
  "try process.run()",
  #"print("typed: \(text)")"#,
  "try data.write(to: url)",
  "NSApp.activate(ignoringOtherApps: true)",
  "Thread.sleep(forTimeInterval: 1)",
  "let done = DispatchSemaphore(value: 0)",
  "final class Shared: @unchecked Sendable { }",
  "nonisolated(unsafe) var shared = 0",
  #"ProcessInfo.processInfo.environment["PIM"]"#,
  #"Text("a").font(.custom("Sarabun", size: 13))"#,
  #"let page = URL(string: "https://example.com")"#,
  #"if bundle == "com.apple.Terminal" { }"#,
  "NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)",
  "let text = FieldText(answer, atPrompt: false)",
  "guard environment.processTrusted() else { return }",
  "let title = try await page.lines.first { _ in true }",
  "for try await line in address.lines { }",
  "let lines = pageURL.lines",
  "let page = try Data(contentsOf: address)",
  "request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition",
  "NSRunningApplication.current.activate(options: .activateAllWindows)",
  "NSPanel(contentRect: .zero, styleMask: big ? [.titled, .nonactivatingPanel] : .borderless)",
  "panel.styleMask.remove(.nonactivatingPanel)",
  "DispatchQueue.main.sync { ask() }",
  "let answer = pipe.fileHandleForReading.readDataToEndOfFile()",
  "label = error.localizedDescription",
  #"Localized("Ready", "พร้อม")"#,
  #"item.toolTip = scope(all ? "Applies to every app" : "One app")"#,
] {
  precondition(
    !boundaries(example, file: "Rejected.swift").findings.isEmpty, "Rule missed \(example)")
}
for example in [#"Text("แปล")"#, "Text(S.ready.s)", #"Localized("แปล", "Translate").s"#] {
  precondition(
    !boundaries(example, file: "QuickInput.swift").findings.isEmpty, "Rule missed \(example)")
}
for example in [
  "// AXIsProcessTrusted() and NSPasteboard are named in this comment",
  "try await Task.sleep(for: .seconds(1))",
  "request.requiresOnDeviceRecognition = true",
  "ForEach(summary.lines) { line in Text(line) }",
  "let count = summary.lines.count",
  "NSPanel(contentRect: .zero, styleMask: big ? [.nonactivatingPanel] : [.nonactivatingPanel, .titled])",
  "NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)",
  #"Localized("เช่น กด ในประโยคไทย", "For example กด in a Thai sentence")"#,
  #"Localized("Pim", "Pim")"#,
  #"item.toolTip = Localized("ใช้กับทุกแอป", "Applies to every app").s"#,
] {
  let findings = boundaries(example, file: "Accepted.swift").findings
  precondition(findings.isEmpty, "Wrongly refused \(example): \(findings)")
}

for example in [
  #"@Test func a() { UserDefaults.standard.set(true, forKey: "a") }"#,
  "@Test(arguments: [1]) @MainActor func a(b: Int) async { Preferences.setLanguage(.thai) }",
  "@Test func a() { Preferences.save(key, for: .layout) }",
  "@Test @MainActor func a() { let model = SettingsModel(); model.setTone(.formal) }",
  "@Test @MainActor func a() { SettingsModel(models: store).setTone(.formal) }",
  "@Test func a() { Preferences.setLanguage(.thai, defaults: .standard) }",
  "@Test func a() { defer { preserveDefaults([key])() }; Preferences.setLanguage(.thai) }",
  "@Test func a() { Preferences.setLanguage(.thai); let restore = preserveDefaults([key]); defer { restore() } }",
] {
  precondition(!sharedSettings(example, file: "rejected").isEmpty, "Rule missed \(example)")
}
for example in [
  "@Test func a() { Preferences.setLanguage(.thai, defaults: own) }",
  "@Test func a() { let restore = preserveDefaults([key]); defer { restore() }; Preferences.setLanguage(.thai) }",
  "@Test func a() { #expect(Preferences.aiEnabled()) }",
  "@Test func a() { defer { UserDefaults.standard.removeObject(forKey: key) }; read(key) }",
  "@Test @MainActor func a() { let model = SettingsModel(); field.view.setSelectedRange(range); use(model) }",
  "func helper() { Preferences.setLanguage(.thai) }",
] {
  precondition(sharedSettings(example, file: "accepted").isEmpty, "Wrongly refused \(example)")
}

for example in [
  #"func a() { let name = "Tests.\(UUID())"; let own = UserDefaults(suiteName: name)! }"#,
  #"func a() { let own = UserDefaults(suiteName: "Tests.\(UUID())")! }"#,
  #"final class A { private let suite = "A.\(UUID())"; init() { own = UserDefaults(suiteName: suite)! } }"#,
  #"func a() { let name = TestSettings.suite("a"); do { let name = "b"; use(UserDefaults(suiteName: name)) } }"#,
] {
  precondition(!suiteNames(example, file: "rejected").isEmpty, "Rule missed \(example)")
}
for example in [
  #"func a() { let name = TestSettings.suite("a"); let own = UserDefaults(suiteName: name)! }"#,
  #"func a() { let name = "file.txt"; read(name) }; func b(name: String) { use(UserDefaults(suiteName: name)) }"#,
  #"func a() { let name = "b"; do { let name = TestSettings.suite("a"); use(UserDefaults(suiteName: name)) } }"#,
] {
  precondition(suiteNames(example, file: "accepted").isEmpty, "Wrongly refused \(example)")
}

for example in [
  "func a() async { while !ready(), ContinuousClock.now < deadline { await Task.yield() } }",
  "func a() async { while !isTrue() { guard ContinuousClock.now < end else { return false } } }",
  "func a() async { while !(await held.started), .now < deadline { await Task.yield() } }",
  "func a() async { repeat { look() } while !stable && ContinuousClock.now < deadline }",
  "func a() { while work.isValid && Date() < deadline { step() } }",
  "func a() { while deadline > ContinuousClock().now { step() } }",
] {
  precondition(!ownClocks(example, file: "rejected").isEmpty, "Rule missed \(example)")
}
for example in [
  "func a() async { #expect(await eventually { ready() }) }",
  "func a() { while desk.now < end { desk.now += .milliseconds(20) } }",
  "func a() { let keys = { ContinuousClock.now < release ? .maskAlternate : [] } }",
  "func a() { let before = ContinuousClock.now; for _ in 0..<9 { step() }; #expect(.now < before + limit) }",
] {
  precondition(ownClocks(example, file: "accepted").isEmpty, "Wrongly refused \(example)")
}

let root = URL(fileURLWithPath: "Sources", isDirectory: true)
guard let paths = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
  fatalError("Run from the repository root.")
}
var errors = [String]()
var files = 0
var needed = onlyHere.map { _ in Set<String>() }
for case let file as URL in paths where file.pathExtension == "swift" {
  let source = try String(contentsOf: file, encoding: .utf8)
  if file.pathComponents.contains("TypingAssistant") {
    errors += check(source, file: file.path, settings: file.pathComponents.contains("Settings"))
  }
  let checker = boundaries(source, file: file.path)
  errors += checker.findings
  for index in checker.used { needed[index].insert(file.lastPathComponent) }
  files += 1
}
guard files > 0 else { fatalError("No Swift app sources found.") }
let tests = FileManager.default.enumerator(atPath: "Tests")
while let file = tests?.nextObject() as? String {
  guard file.hasSuffix(".swift") else { continue }
  let source = try String(contentsOfFile: "Tests/" + file, encoding: .utf8)
  errors += sharedSettings(source, file: "Tests/" + file)
  errors += suiteNames(source, file: "Tests/" + file)
  if !OwnClocks.files.contains(String(file.split(separator: "/").last ?? "")) {
    errors += ownClocks(source, file: "Tests/" + file)
  }
  files += 1
}
for (rule, needed) in zip(onlyHere, needed) {
  for file in rule.files.subtracting(needed) {
    errors.append(
      "scripts/check-ui.swift: error: \(file) uses none of these any more, so take it out of their "
        + "list in onlyHere: \(rule.names.sorted().joined(separator: ", "))")
  }
}
if !errors.isEmpty {
  for error in errors.sorted() { print(error) }
  exit(1)
}
print("Swift rules passed for \(files) files")
