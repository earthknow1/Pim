import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor private func clickFloatingControl(_ id: String, in windowID: String) throws -> NSWindow {
  let panel = try #require(
    NSApp.windows.first { $0.accessibilityIdentifier() == windowID && $0.isVisible })
  let control = try #require(SettingsAX.application.windows.first { $0.id == windowID }?.find(id))
  try control.click(in: panel)
  return panel
}

@MainActor private func markerRange(_ start: UInt8, _ end: UInt8) -> AXTextMarkerRange {
  AXTextMarkerRangeCreate(
    nil, AXTextMarkerCreate(nil, [start], 1), AXTextMarkerCreate(nil, [end], 1))
}

@MainActor private func markerSelection(
  _ startByte: UInt8, _ endByte: UInt8, element: AXUIElement
) -> AccessibilityText.DragSelection {
  .init(
    element: element, focus: element, window: element, range: nil,
    marker: markerRange(startByte, endByte),
    bounds: CGRect(x: 100, y: 80, width: 40, height: 20))
}

@Test(arguments: [true, false]) @MainActor
func floatingMenuRejectsSelectionDriftDuringFocusWarmup(moved: Bool) async throws {
  launchTestApp()
  let field = TestField("same same")
  field.selectText("same")
  let original = field.context
  var generated: [String] = []
  let commands = CommandController(field: field) { _, source, _ in
    generated.append(source)
    return "rewritten"
  }
  let clipboard = CompatibilityHarness()
  let session = CommandSession(
    commands: commands, compatibility: clipboard.controller(),
    prepareTarget: {
      if moved { field.view.setSelectedRange(NSRange(location: 5, length: 4)) }
    },
    target: { _ in .init(method: .clipboardFree) },
    resultMode: { _ in .replaceWhenPossible }, emit: { _ in })
  let button = SelectionButton()
  defer {
    button.hide()
    session.invalidate()
  }
  var work: Task<Void, Never>?
  button.onCommand = { action, anchor, invocation in
    work = session.handle(action, settings: .init(), anchor: anchor, invocation: invocation)
  }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let point = NSPoint(x: screen.midX, y: screen.midY)
  button.show(
    .init(
      position: .mouse, mouse: point,
      selection: NSRect(origin: point, size: NSSize(width: 40, height: 18)), visible: screen)
  ) { field.context == original }
  _ = try clickFloatingControl("ai.selection.button", in: "ai.selection.window")
  #expect(generated.isEmpty && field.rangeReadCount == 0)
  _ = try clickFloatingControl("ai.commands.rewrite", in: "ai.commands.window")
  let operation = try #require(work)
  await operation.value
  #expect(generated == (moved ? [] : ["same"]))
  #expect(field.view.string == (moved ? "same same" : "rewritten same"))
  #expect(clipboard.copies == 0)
}

@Test @MainActor func floatingMenuDismissesStaleBadgeAndChoiceAndRecovers() throws {
  launchTestApp()
  let button = SelectionButton()
  defer { button.hide() }
  let field = TestField("example")
  field.selectText("example")
  var actions: [ShortcutAction] = []
  button.onCommand = { action, _, _ in actions.append(action) }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let point = NSPoint(x: screen.midX, y: screen.midY)
  let anchor = AIResultAnchor(position: .mouse, mouse: point, selection: nil, visible: screen)
  func showBadge() {
    let original = field.context
    button.show(anchor) { field.context == original }
  }

  showBadge()
  field.origin = UUID()
  let badge = try clickFloatingControl("ai.selection.button", in: "ai.selection.window")
  #expect(!badge.isVisible && !button.isMenuVisible)

  showBadge()
  _ = try clickFloatingControl("ai.selection.button", in: "ai.selection.window")
  field.protected = true
  _ = try clickFloatingControl("ai.commands.translation", in: "ai.commands.window")
  #expect(!badge.isVisible && !button.isMenuVisible && actions.isEmpty)

  field.protected = false
  showBadge()
  _ = try clickFloatingControl("ai.selection.button", in: "ai.selection.window")
  _ = try clickFloatingControl("ai.commands.translation", in: "ai.commands.window")
  #expect(actions == [.translation])
  #expect(field.rangeReadCount == 0)
}

@Test @MainActor func floatingMenuDistinguishesAXOriginsAndDocumentMarkers() {
  let first = AXUIElementCreateApplication(999_980)
  let second = AXUIElementCreateApplication(999_981)
  let bounds = CGRect(x: 100, y: 80, width: 40, height: 20)
  func identity(_ element: AXUIElement, _ window: AXUIElement?, _ start: Int)
    -> AccessibilityText.DragSelection
  {
    .init(
      element: element, focus: element, window: window, range: NSRange(location: start, length: 4),
      marker: nil, bounds: bounds)
  }
  let original = identity(first, first, 0)
  #expect(original == identity(first, first, 0))
  #expect(original != identity(second, first, 0))
  #expect(original != identity(first, second, 0))
  #expect(original != identity(first, first, 5))

  func document(_ end: UInt8) -> AccessibilityText.DragSelection {
    .init(
      element: first, focus: first, window: first, range: nil,
      marker: markerRange(1, end), bounds: bounds)
  }
  #expect(document(2) == document(2))
  #expect(document(2) != document(3))
}

@Test @MainActor func floatingMenuRejectsValueChangeAtSameRangeDuringFocusWarmup() async throws {
  launchTestApp()
  let field = TestField("same same")
  field.selectText("same")
  let original = field.context
  var generated: [String] = []
  let commands = CommandController(field: field) { _, source, _ in
    generated.append(source)
    return "rewritten"
  }
  let clipboard = CompatibilityHarness()
  final class Observer {
    weak var session: CommandSession?
  }
  let observer = Observer()
  let session = CommandSession(
    commands: commands, compatibility: clipboard.controller(),
    prepareTarget: {
      field.view.string = "next same"
      field.view.setSelectedRange(NSRange(location: 0, length: 4))
      observer.session?.textDidChange(valueChanged: true)
    },
    target: { _ in .init(method: .clipboardFree) },
    resultMode: { _ in .replaceWhenPossible }, emit: { _ in })
  observer.session = session
  let button = SelectionButton()
  defer {
    button.hide()
    session.invalidate()
  }
  var work: Task<Void, Never>?
  button.onCommand = { action, anchor, invocation in
    work = session.handle(action, settings: .init(), anchor: anchor, invocation: invocation)
  }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let point = NSPoint(x: screen.midX, y: screen.midY)
  button.show(
    .init(
      position: .mouse, mouse: point,
      selection: NSRect(origin: point, size: NSSize(width: 40, height: 18)), visible: screen)
  ) { field.context == original }
  _ = try clickFloatingControl("ai.selection.button", in: "ai.selection.window")
  #expect(generated.isEmpty && field.rangeReadCount == 0)
  _ = try clickFloatingControl("ai.commands.rewrite", in: "ai.commands.window")
  let operation = try #require(work)
  await operation.value
  #expect(generated.isEmpty)
  #expect(field.view.string == "next same")
  #expect(clipboard.copies == 0)
}

@Test(arguments: [true, false]) @MainActor
func floatingMenuRejectsTransientReadOnlyMarkerChange(transientMarkerB: Bool) async throws {
  launchTestApp()
  let field = TestField("")
  field.canReadRange = false
  let element = AXUIElementCreateApplication(999_982)
  let selectionA = markerSelection(1, 2, element: element)
  let selectionB = markerSelection(3, 4, element: element)
  var active = selectionA
  var generated: [String] = []
  var results: [CommandSession.AIResult] = []
  var openedEditor = false
  let commands = CommandController(field: field) { _, source, _ in
    generated.append(source)
    return "translated \(source)"
  }
  let clipboard = CompatibilityHarness()
  let session = CommandSession(
    commands: commands, compatibility: clipboard.controller(),
    prepareTarget: {
      if transientMarkerB { active = selectionB }
    },
    target: { _ in
      let captured = active == selectionA ? "alpha" : "beta"
      if transientMarkerB { active = selectionA }
      return .init(
        method: .clipboardFree, hasSelection: true, readableSelection: captured,
        canReplaceAI: { false })
    },
    resultMode: { _ in .suggestFirst },
    emit: { effect in
      if case .showAIResult(let result) = effect { results.append(result) }
      if case .showQuickActions = effect { openedEditor = true }
    })
  let button = SelectionButton()
  defer {
    button.hide()
    session.invalidate()
  }
  var work: Task<Void, Never>?
  button.onCommand = { action, anchor, invocation in
    work = session.handle(action, settings: .init(), anchor: anchor, invocation: invocation)
  }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let point = NSPoint(x: screen.midX, y: screen.midY)
  button.show(
    .init(
      position: .mouse, mouse: point,
      selection: NSRect(origin: point, size: NSSize(width: 40, height: 18)), visible: screen)
  ) { active == selectionA }
  _ = try clickFloatingControl("ai.selection.button", in: "ai.selection.window")
  #expect(generated.isEmpty)
  _ = try clickFloatingControl("ai.commands.translation", in: "ai.commands.window")
  let operation = try #require(work)
  await operation.value
  #expect(!openedEditor)
  #expect(clipboard.copies == 0)
  if transientMarkerB {
    #expect(generated.isEmpty)
    #expect(results.isEmpty)
  } else {
    #expect(generated == ["alpha"])
    #expect(results.count == 1)
    #expect(results.first?.canReplace == false)
  }
}

@MainActor private func runFloatingCommand(
  _ action: ShortcutAction, on original: AccessibilityText.DragSelection,
  session: CommandSession, isCurrent: @escaping () -> Bool, beforeCommand: () -> Void
) async throws {
  let button = SelectionButton()
  defer {
    button.hide()
    session.invalidate()
  }
  var work: Task<Void, Never>?
  button.onCommand = { [weak button] action, anchor, invocation in
    button?.hide()
    work = session.handle(action, settings: .init(), anchor: anchor, invocation: invocation)
  }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let point = NSPoint(x: screen.midX, y: screen.midY)
  button.show(
    .init(position: .mouse, mouse: point, selection: original.bounds, visible: screen),
    selection: original, isCurrent: isCurrent)
  _ = try clickFloatingControl("ai.selection.button", in: "ai.selection.window")
  beforeCommand()
  _ = try clickFloatingControl("ai.commands.\(action.rawValue)", in: "ai.commands.window")
  let operation = try #require(work)
  await operation.value
}

@Test(arguments: [true, false], [false, true]) @MainActor
func floatingMenuBindsReadableSelectionToTheOriginalSource(
  sourceMatches: Bool, hasIndexedField: Bool
) async throws {
  launchTestApp()
  let field = TestField(hasIndexedField ? "other" : "")
  if hasIndexedField { field.selectText("other") }
  let element = AXUIElementCreateApplication(999_983)
  let original = markerSelection(1, 2, element: element)
  let acquired = sourceMatches ? original : markerSelection(3, 4, element: element)
  var generated: [String] = []
  var results: [CommandSession.AIResult] = []
  let commands = CommandController(field: field) { _, source, _ in
    generated.append(source)
    return "translated \(source)"
  }
  let clipboard = CompatibilityHarness()
  let session = CommandSession(
    commands: commands, compatibility: clipboard.controller(),
    target: { _ in
      .init(
        method: .clipboardFree, hasSelection: true, readableSelection: "alpha",
        canReplaceAI: { false }, sourceSelection: acquired)
    },
    resultMode: { _ in .suggestFirst },
    emit: { effect in
      if case .showAIResult(let result) = effect { results.append(result) }
    })
  try await runFloatingCommand(
    .translation, on: original, session: session, isCurrent: { true },
    beforeCommand: { #expect(generated.isEmpty && field.rangeReadCount == 0) })
  #expect(field.rangeReadCount == 0)
  #expect(clipboard.copies == 0)
  #expect(!field.replacementStarted)
  if sourceMatches {
    #expect(generated == ["alpha"])
    #expect(results.count == 1)
    #expect(results.first?.canReplace == false)
  } else {
    #expect(generated.isEmpty)
    #expect(results.isEmpty)
  }
}

private enum FloatingReadChange: CaseIterable {
  case none, beforePreflight, beforeIndexedRead, duplicate, edited, missingIdentity
}

@Test(arguments: FloatingReadChange.allCases) @MainActor
private func floatingMenuBindsIndexedReadToTheDrag(change: FloatingReadChange) async throws {
  launchTestApp()
  let field = TestField("alpha beta alpha")
  field.selectText("alpha")
  let element = AXUIElementCreateApplication(999_984)
  func selection() -> AccessibilityText.DragSelection {
    .init(
      element: element, focus: element, window: element, range: field.view.selectedRange(),
      marker: nil, bounds: CGRect(x: 100, y: 80, width: 40, height: 20))
  }
  let original = selection()
  var generated: [String] = []
  var results: [CommandSession.AIResult] = []
  let commands = CommandController(field: field) { _, source, _ in
    generated.append(source)
    return "processed"
  }
  let clipboard = CompatibilityHarness()
  let session = CommandSession(
    commands: commands, compatibility: clipboard.controller(),
    target: { _ in
      if change == .beforePreflight { field.selectText("beta") }
      let acquired = selection()
      let text = (field.view.string as NSString).substring(with: field.view.selectedRange())
      switch change {
      case .beforeIndexedRead: field.selectText("beta")
      case .duplicate: field.view.setSelectedRange(NSRange(location: 11, length: 5))
      case .edited:
        field.view.string = "omega beta alpha"
        field.selectText("omega")
      default: break
      }
      return .init(
        method: .clipboardFree, hasSelection: true, readableSelection: text,
        canReplaceAI: {
          // A temporary selection can disappear before the final geometry check.
          if selection() != original {
            field.selectText("alpha")
            return false
          }
          return true
        }, sourceSelection: change == .missingIdentity ? nil : acquired)
    },
    resultMode: { _ in .replaceWhenPossible },
    emit: { effect in
      if case .showAIResult(let result) = effect { results.append(result) }
    })
  try await runFloatingCommand(
    change == .edited ? .rewrite : .translation, on: original, session: session,
    isCurrent: { selection() == original },
    beforeCommand: { #expect(generated.isEmpty && field.rangeReadCount == 0) })
  #expect(generated == (change == .none ? ["alpha"] : []))
  #expect(results.count == (change == .none ? 1 : 0))
  if change == .none { #expect(results.first?.canReplace == true) }
  #expect(!field.replacementStarted)
  #expect(field.view.string == (change == .edited ? "omega beta alpha" : "alpha beta alpha"))
  #expect(clipboard.copies == 0)
}

@Test(arguments: [false, true]) @MainActor
func floatingMenuTracksFreshSelectionDuringWarmup(changed: Bool) async throws {
  launchTestApp()
  let field = TestField("same same")
  let panel = AIFloatingPanel()
  panel.alphaValue = 0
  panel.setContentSize(NSSize(width: 280, height: 80))
  panel.setAccessibilityIdentifier("floating.source")
  field.view.setAccessibilityIdentifier("floating.field")
  field.view.isVerticallyResizable = false
  field.view.frame = NSRect(x: 0, y: 0, width: 280, height: 80)
  panel.contentView?.addSubview(field.view)
  field.view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
  field.selectText("same")
  panel.orderFrontRegardless()
  defer { panel.orderOut(nil) }
  let window = try #require(SettingsAX.application.windows.first { $0.id == "floating.source" })
  let control = try #require(window.find("floating.field"))
  func selection() -> AccessibilityText.DragSelection {
    let range = field.view.selectedRange()
    let bounds = field.view.firstRect(forCharacterRange: range, actualRange: nil)
    return .init(
      element: control.element, focus: control.element, window: window.element, range: range,
      marker: nil, bounds: bounds)
  }
  let original = selection()
  try #require(!original.bounds.isEmpty)
  var generated: [String] = []
  let commands = CommandController(field: field) { _, source, _ in
    generated.append(source)
    return "rewritten"
  }
  let clipboard = CompatibilityHarness()
  var isCurrent: (() -> Bool)?
  let session = CommandSession(
    commands: commands, compatibility: clipboard.controller(),
    prepareTarget: {
      #expect(field.rangeReadCount == 0)
      if changed {
        field.insert("next")
        field.selectText("next")
        try? await waitForQuickInput { isCurrent?() == false }
      }
      #expect(selection() == original)
    },
    target: { _ in
      .init(method: .clipboardFree, hasSelection: true, sourceSelection: selection())
    },
    resultMode: { _ in .replaceWhenPossible }, emit: { _ in })
  let button = SelectionButton()
  defer {
    button.hide()
    session.invalidate()
  }
  var work: Task<Void, Never>?
  button.onCommand = { [weak button] action, anchor, invocation in
    if case .floating(_, let check) = invocation { isCurrent = check }
    button?.hide()
    work = session.handle(action, settings: .init(), anchor: anchor, invocation: invocation)
  }
  let screen = try #require(NSScreen.main?.visibleFrame)
  let point = NSPoint(x: screen.midX, y: screen.midY)
  button.show(
    .init(position: .mouse, mouse: point, selection: original.bounds, visible: screen),
    selection: original
  ) { selection() == original }
  _ = try clickFloatingControl("ai.selection.button", in: "ai.selection.window")
  #expect(generated.isEmpty && field.rangeReadCount == 0)
  _ = try clickFloatingControl("ai.commands.rewrite", in: "ai.commands.window")
  let operation = try #require(work)
  await operation.value
  #expect(generated == (changed ? [] : ["same"]))
  #expect(field.view.string == (changed ? "next same" : "rewritten same"))
  #expect(field.replacementStarted == !changed)
  #expect(clipboard.copies == 0)
}

private enum DocumentRead: CaseIterable {
  case stable, moved, transientText, child, attributed, selectedOnly, transientFallback, unreadable
  case placeholder, fallbackMoved, emptyMarkerText
  case changedWindow, changedFocus, changedBounds, childBecameSecure, childGainedSelection,
    indexedParent, indexedFallback, indexedMoved
}

@Test(arguments: DocumentRead.allCases) @MainActor
private func floatingMenuAcquiresTheOriginalDocumentSelection(change: DocumentRead) async throws {
  launchTestApp()
  let document = AXUIElementCreateApplication(999_985)
  let child = AXUIElementCreateApplication(999_986)
  let window = AXUIElementCreateApplication(999_987)
  let application = AXUIElementCreateApplication(999_988)
  let a = markerRange(1, 2)
  let b = markerRange(3, 4)
  let indexed = [DocumentRead.indexedParent, .indexedFallback, .indexedMoved].contains(change)
  let mixed =
    indexed
    || [DocumentRead.child, .childBecameSecure, .childGainedSelection, .changedFocus]
      .contains(change)
  let value = "alpha bravo" as NSString
  let initialRange = value.range(of: "alpha")
  var selectedRange = initialRange
  let access = AccessibilityText()
  var acquiring = false
  var marker = a
  var reads: [String] = []
  func selection(matching original: AccessibilityText.DragSelection? = nil)
    -> AccessibilityText.AISelectionAccess
  {
    let focus = mixed && !(acquiring && change == .changedFocus) ? child : document
    let query = AccessibilityText.SelectionQuery(
      application: application, focused: focus,
      window: acquiring && change == .changedWindow ? application : window,
      field: { element in
        #expect(element == document || element == child)
        let range: NSRange? =
          if indexed && element == document {
            selectedRange
          } else if change == .placeholder { NSRange(location: 0, length: 0) } else { nil }
        return .init(
          element: element, app: .current, role: element == child ? "AXStaticText" : "AXWebArea",
          secure: acquiring && change == .childBecameSecure && element == child, enabled: true,
          selection: range)
      },
      parent: { $0 == child ? document : nil }, active: { true },
      rangeBounds: { _, _ in CGRect(x: 100, y: 80, width: 40, height: 20) },
      readRange: { range, element in
        #expect(element == document && range == initialRange)
        reads.append("range")
        if change == .indexedMoved { selectedRange = value.range(of: "bravo") }
        return change == .indexedParent ? value.substring(with: range) : nil
      },
      attribute: { element, name in
        switch name {
        case "AXSelectedTextMarkerRange":
          if element == child { return acquiring && change == .childGainedSelection ? b : nil }
          if indexed { return nil }
          if acquiring { reads.append(marker == a ? "A" : "B") }
          return marker
        case kAXSelectedTextAttribute:
          if element == child {
            reads.append("child text")
            return "alpha" as CFString
          }
          if indexed {
            reads.append("selected")
            return value.substring(with: selectedRange) as CFString
          }
          let transient = change == .transientText || change == .transientFallback
          let beta = marker == b || (transient && !reads.contains("selected"))
          reads.append("selected")
          marker = change == .fallbackMoved ? b : a
          if change == .unreadable { return nil }
          return (beta ? "beta" : "alpha") as CFString
        default: return nil
        }
      },
      parameterized: { element, name, value in
        if name == "AXBoundsForTextMarkerRange" {
          let x: CGFloat = acquiring && change == .changedBounds ? 300 : 100
          var rect = CGRect(x: x, y: 80, width: 40, height: 20)
          return AXValueCreate(.cgRect, &rect)
        }
        #expect(element == document)
        #expect(CFEqual(value, a))
        let attributed = name == "AXAttributedStringForTextMarkerRange"
        reads.append(attributed ? "attributed" : "plain")
        if change == .emptyMarkerText { return "" as CFString }
        if [DocumentRead.selectedOnly, .transientFallback, .unreadable, .fallbackMoved].contains(
          change)
        {
          return nil
        }
        if change == .attributed { return attributed ? NSAttributedString(string: "alpha") : nil }
        return "alpha" as CFString
      })
    return access.aiSelection(in: query, includeText: original != nil, matching: original)
  }

  let original = try #require(selection().dragSelection)
  #expect(original.element == document)
  if !indexed { #expect(original.marker == a) }
  let field = TestField("other")
  field.selectText("other")
  var generated: [String] = []
  var results: [CommandSession.AIResult] = []
  let commands = CommandController(field: field) { _, source, _ in
    generated.append(source)
    return "processed"
  }
  let clipboard = CompatibilityHarness()
  let session = CommandSession(
    commands: commands, compatibility: clipboard.controller(),
    target: { request in
      #expect(reads.isEmpty)
      #expect(request.drag == original)
      acquiring = true
      if change == .moved { marker = b }
      let captured = selection(matching: request.drag)
      selectedRange = initialRange
      marker = a
      acquiring = false
      return .init(
        method: .clipboardFree, hasSelection: captured.hasSelection,
        readableSelection: captured.text,
        canReplaceAI: captured.destination ?? { false }, sourceSelection: captured.dragSelection)
    },
    resultMode: { _ in .replaceWhenPossible },
    emit: { effect in
      if case .showAIResult(let result) = effect { results.append(result) }
      if case .showQuickActions = effect { Issue.record("Unexpected editor") }
    })
  try await runFloatingCommand(
    change == .child ? .rewrite : .translation, on: original, session: session,
    isCurrent: { selection().dragSelection == original },
    beforeCommand: { #expect(reads.isEmpty) })
  let valid = [
    DocumentRead.stable, .transientText, .child, .indexedParent, .attributed, .selectedOnly,
    .placeholder, .emptyMarkerText, .indexedFallback,
  ].contains(change)
  #expect(generated == (valid ? ["alpha"] : []))
  #expect(results.count == (valid ? 1 : 0))
  if valid { #expect(results.first?.canReplace == false) }
  #expect(!field.replacementStarted && field.rangeReadCount == 0 && clipboard.copies == 0)
  let textReads = reads.filter { $0 != "A" }
  if valid && !indexed { #expect(reads.first == "A" && reads.last == "A") }
  switch change {
  case .stable, .transientText, .child, .placeholder: #expect(textReads == ["plain"])
  case .attributed: #expect(textReads == ["plain", "attributed"])
  case .selectedOnly, .transientFallback, .unreadable, .emptyMarkerText, .fallbackMoved:
    #expect(reads.first == "A" && textReads.starts(with: ["plain", "attributed"]))
    #expect(reads.contains("selected"))
    if change == .fallbackMoved { #expect(reads.last == "B") }
  case .indexedParent: #expect(reads == ["range"])
  case .indexedFallback: #expect(reads == ["range", "selected", "selected"])
  case .indexedMoved: #expect(reads == ["range"])
  case .moved: #expect(reads == ["B"])
  case .changedBounds: #expect(reads == ["A"])
  case .childBecameSecure, .changedWindow, .changedFocus, .childGainedSelection:
    #expect(reads.isEmpty)
  }
}

private enum SelectionGeometry: CaseIterable {
  case indexed, indexedWithMarker, markerWithIndex, markerOnly

  var hasIndex: Bool { self != .markerOnly }
  var hasMarker: Bool { self != .indexed }
  var indexedBounds: Bool { self == .indexed || self == .indexedWithMarker }
}

private enum FallbackRead: CaseIterable {
  case stable, transientText, reorderedMarks, movedAfterFirst, movedAfterSecond
  case movedBeforeRange, movedDuringRange, movedDuringPlain, movedDuringAttributed
  case movedMarker, movedRangeAndMarker, markerText, shortMarker, oversizedMarker

  func applies(to geometry: SelectionGeometry) -> Bool {
    switch self {
    case .movedBeforeRange, .movedDuringRange: geometry.hasIndex
    case .movedDuringPlain, .movedDuringAttributed, .markerText: geometry.hasMarker
    case .movedMarker, .movedRangeAndMarker, .shortMarker, .oversizedMarker:
      geometry.hasMarker && geometry.hasIndex
    default: true
    }
  }
}

@Test(arguments: SelectionGeometry.allCases, [false, true]) @MainActor
private func floatingMenuChecksDocumentFallbacks(geometry: SelectionGeometry, parent: Bool) throws {
  let document = AXUIElementCreateApplication(999_985)
  let child = AXUIElementCreateApplication(999_986)
  let a = markerRange(1, 2)
  let b = markerRange(3, 4)
  let access = AccessibilityText()
  for change in FallbackRead.allCases where change.applies(to: geometry) {
    var acquiring = false
    var moved = false
    var marker = a
    var reads: [String] = []
    var selectedReads = 0
    func bounds() -> CGRect {
      if acquiring && change == .movedBeforeRange { moved = true }
      return CGRect(x: 100, y: 80, width: 40, height: 20)
    }
    let query = AccessibilityText.SelectionQuery(
      application: document, focused: parent ? child : document, window: nil,
      field: { element in
        let indexed = element == document && geometry.hasIndex
        return .init(
          element: element, app: .current, role: element == child ? "AXStaticText" : "AXDocument",
          secure: false, enabled: true,
          selection: indexed ? NSRange(location: moved ? 6 : 0, length: 5) : nil)
      },
      parent: { $0 == child ? document : nil }, active: { true },
      rangeBounds: { _, _ in geometry.indexedBounds ? bounds() : nil },
      readRange: { range, element in
        #expect(element == document && range == NSRange(location: 0, length: 5))
        reads.append("range")
        if change == .movedBeforeRange { moved = false }
        if change == .movedDuringRange || change == .movedRangeAndMarker { moved = true }
        if change == .movedMarker || change == .movedRangeAndMarker { marker = b }
        return nil
      },
      attribute: { element, name in
        if name == "AXSelectedTextMarkerRange" {
          guard element == document && geometry.hasMarker else { return nil }
          return !geometry.hasIndex && moved ? b : marker
        }
        guard name == kAXSelectedTextAttribute else { return nil }
        #expect(element == document)
        reads.append("selected")
        selectedReads += 1
        if [.markerText, .movedMarker, .movedRangeAndMarker].contains(change) { return nil }
        if change == .transientText && selectedReads == 1 { return "bravo" as CFString }
        if change == .reorderedMarks {
          // Equal as Swift strings, distinct UTF-16 responses of the same length.
          return (selectedReads == 1 ? "a\u{301}\u{327}bc" : "a\u{327}\u{301}bc") as CFString
        }
        if change == .movedAfterFirst && selectedReads == 1 { moved = true }
        if change == .movedAfterSecond && selectedReads == 2 { moved = true }
        return "alpha" as CFString
      },
      parameterized: { element, name, value in
        #expect(element == document)
        if name == "AXBoundsForTextMarkerRange" {
          var rect = bounds()
          return AXValueCreate(.cgRect, &rect)
        }
        let plain = name == "AXStringForTextMarkerRange"
        reads.append(plain ? "plain" : "attributed")
        switch change {
        case .markerText, .movedMarker, .movedRangeAndMarker:
          return (CFEqual(value, a) ? "alpha" : "bravo") as CFString
        case .movedDuringPlain: moved = plain
        case .movedDuringAttributed: moved = !plain
        case .shortMarker: return "bad" as CFString
        case .oversizedMarker: return String(repeating: "a", count: 16_385) as CFString
        default: break
        }
        return nil
      })
    let original = try #require(access.aiSelection(in: query, includeText: false).dragSelection)
    #expect(reads.isEmpty)
    acquiring = true
    let captured = access.aiSelection(in: query, includeText: true, matching: original)
    let valid = [FallbackRead.stable, .markerText, .shortMarker, .oversizedMarker].contains(change)
    #expect(captured.text == (valid ? "alpha" : nil), "\(change) \(reads)")
    #expect((captured.dragSelection == original) == valid, "\(change) \(reads)")
    #expect(captured.destination == nil)
  }
}
