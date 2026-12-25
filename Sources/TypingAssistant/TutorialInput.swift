import AppKit
import SwiftUI
import TypingAssistantCore

struct TutorialPhysicalKeys {
  private(set) var down: Set<Int64> = []
  private var voice = VoiceKeyInput()
  enum Action: Equatable {
    case pass, consume, practice, stop, cancel, interrupt
    case hold(Int)
  }

  mutating func startHold(_ id: Int) -> Bool { voice.startHold(id) }

  mutating func receive(
    _ type: CGEventType, key: Int64, flags: CGEventFlags, repeated: Bool,
    lesson: TutorialLesson, shortcuts: TutorialShortcuts
  ) -> Action {
    let targets = shortcuts.keyCodes(for: lesson)
    let modifiers: [Int64: CGEventFlags] = [
      55: .maskCommand, 56: .maskShift, 58: .maskAlternate, 59: .maskControl, 61: .maskAlternate,
      62: .maskControl, 63: .maskSecondaryFn, 57: .maskAlphaShift,
    ]
    for code in targets {
      if let mask = modifiers[code] {
        if !flags.contains(mask) {
          down.remove(code)
        } else if code != 61 && code != 62 || key == code {
          down.insert(code)
        }
      } else if code == key {
        if type == .keyDown { down.insert(code) }
        if type == .keyUp { down.remove(code) }
      }
    }
    if lesson == .dictation {
      voice.shortcuts = shortcuts.voice
      let reply = voice.receive(type, key: key, flags: flags, isRepeat: repeated, now: .now)
      switch reply.effect {
      case .arm(let id): return .hold(id)
      case .send(.start): return .practice
      case .send(.stop): return .stop
      case .send(.cancel): return .cancel
      case .send(.interrupt), .send(.edit): return .interrupt
      default: return reply.suppress ? .consume : .pass
      }
    }
    let shortcut = shortcuts.shortcut(for: lesson)
    guard key == shortcut.key,
      flags.intersection(Shortcut.modifierMask).rawValue == shortcut.modifiers,
      type == .keyDown || (key == 57 && type == .flagsChanged)
    else { return .pass }
    return repeated ? .consume : .practice
  }

  /// What the shortcut does in other apps to this text before the insertion point.
  @MainActor static func fix(_ text: String) -> String? {
    Keyboard.withShippedLayouts {
      let keyboard = Keyboard.currentID
      guard
        let span = LayoutDetection.conversionSpan(
          before: text, truncated: false,
          activeLayout: keyboard.flatMap(KeyboardLayout.init(sourceID:))),
        let result = LayoutDetection.manualConversion(
          (text as NSString).substring(with: span.range), activeKeyboardID: keyboard,
          preservingLiterals: true, isSelection: false)
      else { return nil }
      return (text as NSString).replacingCharacters(in: span.range, with: result.text)
    }
  }
}

/// Keep key handling inside this window, before AppKit interprets a shortcut as a text command.
@MainActor final class TutorialWindow: NSWindow {
  weak var editor: TutorialTextView?
  weak var live: TutorialLive?
  override func close() {
    live?.cancel()
    editor?.resetKeys()
    super.close()
  }
  override func sendEvent(_ event: NSEvent) {
    if isKeyWindow, let editor, firstResponder === editor, !editor.hasMarkedText(),
      [.keyDown, .keyUp, .flagsChanged].contains(event.type), editor.handle(event)
    {
      return
    }
    super.sendEvent(event)
  }

  override func resignKey() {
    editor?.resetKeys()
    if live?.phase.holdsSpeech == true { live?.cancel() }
    super.resignKey()
  }
}

@MainActor final class TutorialTextView: NSTextView {
  var handle: (NSEvent) -> Bool = { _ in false }
  var resetKeys: () -> Void = {}
  var edit: (String) -> Void = { _ in }
  var example: String?
  var expanded = false
  private var reveal: Task<Void, Never>?

  func finishReveal() {
    reveal?.cancel()
    reveal = nil
    layoutManager?.removeTemporaryAttribute(
      .foregroundColor, forCharacterRange: NSRange(location: 0, length: string.utf16.count))
  }

  func revealSample() {
    guard let layoutManager, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      return
    }
    let text = string
    layoutManager.addTemporaryAttribute(
      .foregroundColor, value: NSColor.clear,
      forCharacterRange: NSRange(location: 0, length: text.utf16.count))
    reveal = Task { @MainActor [weak self] in
      var offset = 0
      for character in text {
        do { try await Task.sleep(for: .milliseconds(22)) } catch { return }
        guard let self, self.string == text else { return }
        let size = character.utf16.count
        self.layoutManager?.removeTemporaryAttribute(
          .foregroundColor, forCharacterRange: NSRange(location: offset, length: size))
        offset += size
      }
    }
  }

  override func didChangeText() {
    finishReveal()
    super.didChangeText()
    edit(string)
  }
  /// Tab goes to the buttons. The practice text has no use for a tab character.
  override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
  override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window = window as? TutorialWindow else { return }
    window.editor = self
    window.initialFirstResponder = self
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window else { return }
      window.makeFirstResponder(self)
      self.selectAll(nil)
    }
  }
  override func resignFirstResponder() -> Bool {
    resetKeys()
    return super.resignFirstResponder()
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
      switch event.keyCode {
      case 0: selectAll(nil)
      case 6: undoManager?.undo()
      case 7: cut(nil)
      case 8: copy(nil)
      case 9: pasteAsPlainText(nil)
      default: return super.performKeyEquivalent(with: event)
      }
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

struct TutorialEditor: NSViewRepresentable {
  let sample: String
  let draft: String?
  let expanded: Bool
  /// VoiceOver reads this after the text of the field.
  let help: String
  let edit: (String) -> Void
  let handle: (NSEvent) -> Bool
  let resetKeys: () -> Void

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    let editor = TutorialTextView(frame: .zero)
    editor.isRichText = false
    editor.allowsUndo = true
    editor.drawsBackground = false
    editor.isVerticallyResizable = true
    editor.isHorizontallyResizable = false
    editor.autoresizingMask = [.width]
    editor.textContainer?.widthTracksTextView = true
    editor.textContainer?.lineFragmentPadding = 0
    editor.textColor = NSColor(TutorialStyle.charcoal)
    editor.insertionPointColor = NSColor(SettingsStyle.cherry)
    editor.selectedTextAttributes = [
      .backgroundColor: NSColor(SettingsStyle.blush),
      .foregroundColor: NSColor(TutorialStyle.charcoal),
    ]
    editor.appearance = NSAppearance(named: .aqua)
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.setAccessibilityIdentifier("tutorial.editor")
    editor.setAccessibilityLabel(Localized("ช่องสำหรับฝึก", "Practice field").s)
    scroll.documentView = editor
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let editor = scroll.documentView as? TutorialTextView else { return }
    editor.edit = edit
    editor.handle = handle
    editor.resetKeys = resetKeys
    editor.setAccessibilityHelp(help)
    guard !editor.hasMarkedText() else { return }
    let text = draft ?? sample
    let changed = editor.example != sample || editor.expanded != expanded
    editor.expanded = expanded
    if changed, draft != nil, !expanded, editor.string == text {
      editor.example = sample
      editor.font = .systemFont(ofSize: 19, weight: .medium)
      return
    }
    if changed || editor.string != text {
      editor.finishReveal()
      editor.example = sample
      editor.string = text
      editor.font = .systemFont(ofSize: expanded ? 24 : 19, weight: .medium)
      if expanded || sample.isEmpty {
        editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
      } else {
        editor.selectAll(nil)
      }
      editor.scrollRangeToVisible(editor.selectedRange())
      if expanded && draft == nil { editor.revealSample() }
    }
  }
}
