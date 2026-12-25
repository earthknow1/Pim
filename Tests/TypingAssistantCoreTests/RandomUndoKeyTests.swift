import AppKit
import Testing
import os

@testable import TypingAssistant
@testable import TypingAssistantCore

// Random typing with fixes, Undo, clicks and app switches. The keys go through the real event queue
// into the real session, the two apps are text fields without a window.

/// One key of the keyboard and what it types in both languages.
private struct Letter: Equatable, Sendable {
  let key: CGKeyCode
  let shift: Bool
  let english: String
  let thai: String

  func text(_ layout: KeyboardLayout) -> String { layout == .thai ? thai : english }
}

@MainActor private enum Letters {
  static let all: [Letter] = [false, true].flatMap { shift in
    (0...50).compactMap { letter(CGKeyCode($0), shift: shift) }
  }
  static let space = Letter(key: 49, shift: false, english: " ", thai: " ")

  private static func letter(_ key: CGKeyCode, shift: Bool) -> Letter? {
    guard let english = text(key, shift: shift, .english), let thai = text(key, shift: shift, .thai)
    else { return nil }
    return Letter(key: key, shift: shift, english: english, thai: thai)
  }
  private static func text(_ key: CGKeyCode, shift: Bool, _ layout: KeyboardLayout) -> String? {
    guard let text = Keyboard.character(keyCode: key, shift: shift, in: layout),
      text.utf16.count == 1, text.unicodeScalars.allSatisfy({ $0.value > 32 })
    else { return nil }
    return text
  }

  /// The keys of a word, whichever of the two languages it is written in.
  static func keys(of word: String) -> [Letter] {
    word.unicodeScalars.compactMap { scalar in
      scalar == " " ? space : all.first { [$0.english, $0.thai].contains(String(scalar)) }
    }
  }
}

private enum TypingStep: CustomStringConvertible, Sendable {
  case type(Letter)
  case backspace, left, fix, undo, otherApp, minuteLater
  case click(end: Bool)
  case language(KeyboardLayout)
  /// The app inserts what was typed only at the next `appHandles`.
  case appIsSlow, appHandles
  case wait(Int)

  var description: String {
    switch self {
    case .type(let letter): return "type \(letter.english) (\(letter.thai))"
    case .backspace: return "press Backspace"
    case .left: return "press Left"
    case .fix: return "press the shortcut for the wrong language"
    case .undo: return "press Undo"
    case .otherApp: return "switch to the other app"
    case .minuteLater: return "a minute later"
    case .click(let end): return end ? "click behind the text" : "click into the text"
    case .language(let layout): return "choose \(layout == .thai ? "Thai" : "English")"
    case .appIsSlow: return "the app gets slow"
    case .appHandles: return "the app catches up"
    case .wait(let time): return time == 0 ? "the main queue runs" : "\(time) ms later"
    }
  }
}

@MainActor private final class TypingDesk {
  private struct Cell {
    let letter: Letter
    var shown: String
  }
  /// Whether Undo may still turn the last fix back.
  private enum Fix { case open, done, unknown }
  private struct App {
    var cells: [Cell] = []
    var caret = 0
    var origin = UUID()
    /// What Undo may bring back: the cells of the last fix and what they showed before.
    var fix: [(index: Int, before: String, after: String)] = []
    var state = Fix.done
  }

  private let h: SessionHarness
  private let input: InputMonitor
  private let automatic: Bool
  private var apps = [App(), App()]
  private var front = 0
  private var late: [() -> Void] = []
  private var isSlow = false
  /// The shortcuts that Pim works on in the app in front.
  private var asked: [ShortcutAction: Int] = [:]
  private var typedHere = false
  /// The automatic fix comes a quarter of a second after the last letter.
  private var waitsForAutomatic = false
  private var visit = 0
  private var commands: [Task<Void, Never>] = []
  private var broken: BrokenRule?

  init(automatic: Bool) {
    self.automatic = automatic
    final class Box { weak var field: TestField? }
    let box = Box()
    input = InputMonitor(
      secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil },
      readCapsLock: { false }, keyboardID: { box.field?.keyboardID }, mayRunTap: { true },
      restoreCapsLock: { _ in })
    h = SessionHarness("", input: input)
    box.field = h.field
    h.field.origin = apps[0].origin
    h.field.beforeWrite = { [unowned self] in absorb() }
    // Before each command Pim asks the app for its focus, and that takes at least one turn of main.
    h.prepareTarget = { [unowned self] in
      if isSlow { try? await Task.sleep(for: .milliseconds(20)) }
      await drainInputQueue()
    }
    h.onActiveWork = { [unowned self] in input.hasActiveSessionWork = $0 }
    input.trackPendingInput(for: h.commands)
    input.isWriting = { [unowned self] in h.session.isWriting }
    input.onTyping = { [unowned self] text, layout, mode in
      FocusedElement.withInputBudget {
        h.session.typed(text, layout: layout, mode: mode, asynchronous: true)
      }
    }
    input.onInvalidate = { [unowned self] in h.session.contextChanged() }
    input.onActionAtPoint = { [unowned self] action, _, _ in
      let command = h.session.handle(action, settings: .init())
      commands.append(Task { [visit] in await self.finish(command, action, in: visit) })
    }
    input.activateApp(enabled: true, bundle: "test.0")
  }

  private var shown: String { apps[front].cells.map(\.shown).joined() }

  private func fail(_ rule: String, _ detail: String = "") {
    if broken == nil { broken = BrokenRule(rule: rule, detail: detail) }
  }

  // MARK: What Pim wrote

  /// Compares the field with what the keys put there. The rest came from Pim.
  private func absorb() {
    guard broken == nil, h.text != shown else { return }
    let now = h.text.utf16.map { String(utf16CodeUnits: [$0], count: 1) }
    var app = apps[front]
    guard now.count == app.cells.count,
      zip(app.cells, now).allSatisfy({ [$0.letter.english, $0.letter.thai].contains($1) })
    else { return fail("U1 a letter got lost", "typed \(shown), now \(h.text)") }
    let changed = now.indices.filter { now[$0] != app.cells[$0].shown }
    let restores =
      app.fix.map(\.index) == changed && app.fix.allSatisfy { now[$0.index] == $0.before }
    let mayFix = asked[.layout, default: 0] > 0 || automatic && typedHere
    if !mayFix {
      if asked[.undo, default: 0] == 0 {
        return fail("U5 Pim changed text that no command was for", "\(shown) to \(h.text)")
      }
      if !restores {
        return fail("U3 Undo made another text", "\(shown) to \(h.text), fix \(app.fix)")
      }
      if app.state == .done {
        return fail("U2 Undo changed an old fix", "\(shown) to \(h.text)")
      }
    }
    app.fix = changed.map { ($0, app.cells[$0].shown, now[$0]) }
    // The same shortcut fixes again or takes back, and only Pim knows which of them it did.
    app.state = !restores ? .open : mayFix ? .unknown : .done
    for index in changed { app.cells[index].shown = now[index] }
    // As in any app, Undo leaves the cursor behind the text that it brings back. That text can end
    // with a space or a digit, which looks the same in both languages.
    let caret = h.range.location
    if restores, let first = changed.first, let last = changed.last, app.caret > first,
      caret > last, caret >= app.caret
    {
      app.caret = caret
    }
    apps[front] = app
  }

  private func finish(
    _ command: Task<Void, Never>, _ action: ShortcutAction, in visit: Int
  ) async {
    await command.value
    absorb()
    if visit == self.visit { asked[action, default: 1] -= 1 }
  }

  // MARK: The app

  private func app(_ work: @escaping () -> Void) {
    if isSlow { late.append(work) } else { work() }
  }
  private func catchUp() {
    let work = late
    late.removeAll()
    for step in work { step() }
  }

  private func insert(_ letter: Letter) {
    absorb()
    let text = letter.text(KeyboardLayout(sourceID: h.keyboard) ?? .english)
    h.field.insert(text)
    apps[front].cells.insert(Cell(letter: letter, shown: text), at: apps[front].caret)
    moveFix(from: apps[front].caret, by: 1)
    // The field keeps the cursor out of the middle of a letter with its marks.
    apps[front].caret = h.range.location
    h.session.textDidChange(valueChanged: true)
  }
  private func deleteLast() {
    absorb()
    let caret = apps[front].caret
    guard caret > 0 else { return }
    let range = NSRange(location: caret - 1, length: 1)
    h.field.view.insertText("", replacementRange: range)
    h.range = NSRange(location: caret - 1, length: 0)
    apps[front].cells.remove(at: caret - 1)
    if apps[front].fix.contains(where: { $0.index == caret - 1 }) { apps[front].fix = [] }
    moveFix(from: caret, by: -1)
    apps[front].caret = h.range.location
    h.session.textDidChange(valueChanged: true)
  }
  private func moveFix(from index: Int, by count: Int) {
    for item in apps[front].fix.indices where apps[front].fix[item].index >= index {
      apps[front].fix[item].index += count
    }
  }
  private func moveCaret(to caret: Int) {
    absorb()
    h.range = NSRange(location: min(max(caret, 0), apps[front].cells.count), length: 0)
    apps[front].caret = h.range.location
    h.session.textDidChange()
  }

  // MARK: Fingers

  private func press(_ key: CGKeyCode, _ flags: CGEventFlags = []) -> Bool {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true)!
    event.flags = flags
    let passed = input.handle(.keyDown, event) != nil
    event.type = .keyUp
    _ = input.handle(.keyUp, event)
    return passed
  }
  private func click() {
    let event = CGEvent(
      mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
      mouseButton: .left)!
    _ = input.handle(.leftMouseDown, event)
  }

  private func perform(_ step: TypingStep) async {
    let waiting = asked.values.reduce(0, +)
    switch step {
    case .type(let letter):
      typedHere = true
      waitsForAutomatic = automatic
      _ = press(letter.key, letter.shift ? .maskShift : [])
      app { [unowned self] in insert(letter) }
    case .backspace:
      _ = press(51)
      app { [unowned self] in deleteLast() }
    case .left:
      _ = press(123)
      app { [unowned self] in moveCaret(to: apps[front].caret - 1) }
      await drainInputQueue()
      moved(waiting)
    case .click(let end):
      click()
      app { [unowned self] in
        moveCaret(to: end ? apps[front].cells.count : apps[front].cells.count / 2)
      }
      await drainInputQueue()
      moved(waiting)
    case .fix, .undo:
      let action: ShortcutAction = if case .undo = step { .undo } else { .layout }
      asked[action, default: 0] += 1
      let shortcut = action.defaultShortcut
      if press(CGKeyCode(shortcut.key), CGEventFlags(rawValue: shortcut.modifiers)) {
        fail("T6 a shortcut went past Pim", "\(action)")
      }
    case .language(let layout): h.field.keyboardID = layout.rawValue
    case .appIsSlow: isSlow = true
    case .appHandles:
      isSlow = false
      catchUp()
    case .otherApp: switchApp()
    case .minuteLater:
      await settle()
      for timer in h.timers where timer.isValid { timer.fire() }
      apps[front].state = .done
      if h.commands.hasUndo || h.commands.hasTypingRun {
        fail("U2 Undo or the typed text outlived its minute")
      }
    case .wait(let time):
      await drainInputQueue()
      // Only an automatic fix comes later by itself.
      let pause = automatic ? time : min(time, 30)
      if pause > 0 { try? await Task.sleep(for: .milliseconds(pause)) }
      absorb()
    }
  }

  private func moved(_ waiting: Int) {
    // The first of two commands can miss the move. Written down in KeyReleaseTests.swift.
    guard waiting < 2 else { return }
    guard !h.commands.hasTypingRun, !h.commands.canRepeatLayout else {
      return fail("U4 the typed text or the repeat outlived a move")
    }
  }

  private func switchApp() {
    catchUp()
    absorb()
    asked.removeAll()
    typedHere = false
    visit += 1
    for index in apps.indices { apps[index].state = .done }
    front = 1 - front
    h.field.origin = apps[front].origin
    h.text = shown
    h.range = NSRange(location: apps[front].caret, length: 0)
    input.activateApp(enabled: true, bundle: "test.\(front)")
    h.session.invalidate(preservingAIResult: true)
    if h.commands.hasUndo || h.commands.hasTypingRun || h.commands.canRepeatLayout {
      fail("U2 something outlived the app switch")
    }
  }

  /// Everything that was asked for has come to its end.
  private func settle() async {
    isSlow = false
    catchUp()
    await drainInputQueue()
    if waitsForAutomatic { try? await Task.sleep(for: .milliseconds(270)) }
    waitsForAutomatic = false
    for command in commands { await command.value }
    commands.removeAll()
    for _ in 0..<200 where h.commands.hasSubmittedWrite {
      try? await Task.sleep(for: .milliseconds(2))
    }
    await drainInputQueue()
    absorb()
    guard broken == nil else { return }
    if h.range != NSRange(location: apps[front].caret, length: 0) {
      fail("U1 the cursor is at another place", "\(h.range), was \(apps[front].caret) in \(shown)")
    }
  }

  func run(_ steps: [TypingStep]) async throws {
    defer { h.close() }
    for step in steps {
      await perform(step)
      if let broken { throw broken }
    }
    await settle()
    // A move ends what was typed, and an app switch ends everything. Then Undo has nothing to do.
    await perform(.click(end: true))
    await settle()
    switchApp()
    switchApp()
    await perform(.undo)
    await settle()
    if let broken { throw broken }
    if input.pendingTypingUnits != 0 || input.hasPendingInput {
      throw BrokenRule(rule: "T8 Pim still waits at the end")
    }
  }
}

/// Words that were typed in the wrong language, right words, and what comes in between.
@MainActor private func typingOrder(_ dice: inout SeededDice) -> [TypingStep] {
  let words = ["ไทย", "สวัสดี", "ครับ", "ผม", "hello", "keyboard", "the", "work", "wmp", "it"]
  var steps: [TypingStep] = []
  if dice.chance(50) { steps.append(.language(.thai)) }
  for _ in 0..<dice.number(2...7) {
    if dice.chance(20) { steps.append(.appIsSlow) }
    let kind = dice.weighted([
      (30, 0), (22, 1), (18, 2), (6, 3), (5, 4), (7, 5), (6, 6), (3, 7), (5, 8),
    ])
    switch kind {
    case 0:
      for letter in Letters.keys(of: dice.one(of: words)) + (dice.chance(70) ? [Letters.space] : [])
      {
        steps.append(.type(letter))
        if dice.chance(8) { steps.append(.wait(0)) }
        if dice.chance(3) { steps.append(dice.one(of: [.fix, .undo, .left, .backspace])) }
      }
    case 1: steps.append(.fix)
    case 2: steps.append(.undo)
    case 3: steps.append(.click(end: dice.chance(60)))
    case 4: steps.append(.left)
    case 5: steps.append(.otherApp)
    case 6: steps.append(.backspace)
    case 7: steps.append(.minuteLater)
    default: steps.append(.language(dice.chance(50) ? .thai : .english))
    }
    if dice.chance(60) { steps.append(.wait(dice.weighted([(5, 0), (3, 5), (3, 30), (1, 280)]))) }
    if dice.chance(30) { steps.append(.appHandles) }
  }
  return steps
}

@Test(arguments: [false, true]) @MainActor
func noOrderOfTypingAndUndoLosesALetter(automatic: Bool) async {
  let keys =
    ShortcutAction.allCases.map { "shortcut.\($0.rawValue)" } + ["layoutMode", "appModes", "voice"]
  let restore = preserveDefaults(keys)
  defer { restore() }
  for key in keys { UserDefaults.standard.removeObject(forKey: key) }
  Preferences.setAutoMode(automatic)
  await RandomOrders.check(
    automatic ? "typing, automatic" : "typing", sequences: automatic ? 1 : 8, together: 30,
    make: typingOrder
  ) { steps in try await TypingDesk(automatic: automatic).run(steps) }
}
