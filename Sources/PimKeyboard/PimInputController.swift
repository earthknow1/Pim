import AppKit
import Carbon
import InputMethodKit
import PimInputKit
import TypingAssistantCore

@objc(PimInputController)
@MainActor final class PimInputController: PimInputHost, KeyboardTextClient {
  private static let table = Keyboard.withShippedLayouts { KeyTable.installed() }
  private static let engine = LayoutEngine.shipped()
  private static weak var active: PimInputController?
  private static var language: KeyboardLayout = .english

  private var session: PimTypingSession?
  var sentMark: KeyboardMark?
  private var host: IMKTextInput?
  private var appID: String?
  private let panel = CorrectionPanel()
  private let here = NSRange(location: NSNotFound, length: 0)

  override func activateServer(_ sender: Any!) { activate() }

  private func activate() {
    Self.active?.detach()
    guard !IsSecureEventInputEnabled(), let input = client() else { return }
    let bundle = input.bundleIdentifier()
    guard let options = KeyboardPreferences.current(for: bundle), options.enabled else { return }
    Self.active = self
    host = input
    appID = bundle
    session = PimTypingSession(
      client: self, engine: Self.engine, layout: Self.language, options: options,
      bundle: bundle ?? "")
  }

  private func detach() {
    if Self.active === self {
      Self.language = session?.layout ?? Self.language
      Self.active = nil
    }
    session?.invalidate()
    session = nil
    host = nil
    appID = nil
    panel.hide()
  }

  override func deactivateServer(_ sender: Any!) {
    session?.finish()
    detach()
  }

  override func commitComposition(_ sender: Any!) {
    session?.finish()
  }

  override func hidePalettes() {
    panel.hide()
  }

  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    guard let event, event.type == .keyDown else { return false }
    guard !IsSecureEventInputEnabled() else {
      detach()
      return false
    }
    if Self.active !== self {
      activate()
    } else if let session, !session.refreshPreferences({ KeyboardPreferences.current(for: appID) })
    {
      detach()
      return false
    }
    guard let session else { return false }
    switch PimKey(
      code: event.keyCode, flags: event.modifierFlags, layout: session.layout, table: Self.table,
      shortcuts: session.shortcuts)
    {
    case .type(let character): return session.type(character)
    case .space: return session.space()
    case .backspace: return session.backspace()
    case .correct:
      if !event.isARepeat { session.correct() }
    case .undo: return session.undo()
    case .toggleLanguage:
      if !event.isARepeat { switchTo(session.layout.opposite) }
    case .enter:
      session.finishAtReturn()
      return false
    case .pass:
      session.finish()
      return false
    }
    return true
  }

  private func switchTo(_ layout: KeyboardLayout) {
    session?.finish()
    detach()
    Self.language = layout
    activate()
  }

  override func menu() -> NSMenu! {
    let menu = NSMenu()
    let current = session?.layout ?? Self.language
    for (layout, title, action) in [
      (KeyboardLayout.english, "English", #selector(english(_:))),
      (.thai, "ไทย", #selector(thai(_:))),
    ] {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.state = current == layout ? .on : .off
    }
    return menu
  }

  @objc private func english(_ sender: Any) { switchTo(.english) }
  @objc private func thai(_ sender: Any) { switchTo(.thai) }

  private var target: IMKTextInput? {
    guard Self.active === self, !IsSecureEventInputEnabled() else { return nil }
    return host
  }

  var selection: NSRange? {
    guard let range = target?.selectedRange(), range.location >= 0, range.location != NSNotFound,
      range.length >= 0, range.length <= NSNotFound - range.location
    else { return nil }
    return range
  }

  var marked: NSRange? {
    guard let range = target?.markedRange(), range.location >= 0,
      range.location != NSNotFound,
      range.length > 0, range.length <= NSNotFound - range.location
    else { return nil }
    if let sentMark {
      if sentMark.range == range { return range }
      return sentMark.resolvedRange(range, selection: selection)
    }
    // Some web editors retain the last mark's offset after clearing the field.
    // Only disregard it at the insertion point of a verified empty line.
    let origin = NSRange(location: 0, length: 1)
    guard let caret = selection, caret == NSRange(location: 0, length: 0) else { return range }
    let empty =
      range != origin && target?.length() == 0
      && text(in: NSRange(location: 0, length: 2)) == nil
    return KeyboardMark.isEmptyLine(
      range, selection: caret, text: text(in: origin), emptyDocument: empty) ? nil : range
  }

  func text(in range: NSRange) -> String? {
    guard range.location >= 0, range.location != NSNotFound, range.length > 0,
      range.length <= NSNotFound - range.location,
      let value = target?.attributedSubstring(from: range), value.length == range.length
    else { return nil }
    return value.string
  }

  func mark(_ text: String, at start: Int) {
    guard let target else { return }
    let range = NSRange(location: start, length: text.utf16.count)
    let previous = sentMark?.previousStart ?? target.markedRange().location
    sentMark =
      text.isEmpty
      ? nil
      : KeyboardMark(
        range: range, text: text, document: self.text(in: range), previousStart: previous)
    target.setMarkedText(
      text, selectionRange: NSRange(location: text.utf16.count, length: 0), replacementRange: here)
  }

  func insert(_ text: String, replacing range: NSRange?) {
    sentMark = nil
    target?.insertText(text, replacementRange: range ?? here)
  }

  func show(_ choices: [KeyboardChoice]) {
    guard !choices.isEmpty, let target, let session else { return panel.hide() }
    var rect = NSRect.zero
    _ = target.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
    guard rect.height > 0, rect.origin.x.isFinite, rect.origin.y.isFinite else {
      return panel.hide()
    }
    panel.show(choices, at: rect) { [weak self, weak session] id, apply in
      guard let self, let session, self.session === session, self.target != nil,
        self.appID == NSWorkspace.shared.frontmostApplication?.bundleIdentifier
      else { return }
      session.choose(id, apply: apply)
    }
  }
}
