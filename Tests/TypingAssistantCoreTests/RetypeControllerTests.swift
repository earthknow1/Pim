import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor final class RetypeHarness {
  var enabled = true
  var secureInput = false
  var panelHasKeyboard = false
  var pid: pid_t? = 42_424
  var flags: CGEventFlags = []
  var modifierReads = 0
  var keyboard: String?
  /// What a terminal line would hold: Backspace removes one character, other keys append.
  var line: String
  var events = 0
  var keyUps: [Int64] = []
  var onKeyDown: () -> Void = {}
  var onPIDRead: () -> Void = {}
  lazy var input = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil })

  var isTerminal = false

  init(line: String = "") { self.line = line }

  func controller(
    convert: @escaping @MainActor (String, KeyboardLayout) -> String? = {
      Keyboard.convert($0, from: $1)
    }
  ) -> RetypeController {
    RetypeController(
      enabled: { [unowned self] in enabled },
      hasPendingInput: { [unowned self] in input.hasPendingInput },
      environment: .init(
        secureInputEnabled: { [unowned self] in secureInput },
        frontmostPID: { [unowned self] in
          onPIDRead()
          return panelHasKeyboard ? nil : pid
        },
        frontAppPID: { [unowned self] in
          onPIDRead()
          return pid
        },
        typingField: { _ in nil }, isTerminal: { [unowned self] _ in isTerminal },
        selectKeyboard: { [unowned self] in
          keyboard = $0
          return true
        },
        modifiers: { [unowned self] in
          modifierReads += 1
          return flags
        },
        post: { [unowned self] event, _ in
          #expect(
            event.getIntegerValueField(.eventSourceUserData) == KeyboardReplacement.eventMarker)
          #expect(
            event.flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
              .isEmpty
          )
          events += 1
          if event.type == .keyUp {
            keyUps.append(event.getIntegerValueField(.keyboardEventKeycode))
            return
          }
          defer { onKeyDown() }
          if event.getIntegerValueField(.keyboardEventKeycode) == 51 {
            line.removeLast()
          } else {
            line += NSEvent(cgEvent: event)!.characters!
          }
        }), convert: convert)
  }

  func type(_ text: String, layout: KeyboardLayout, into controller: RetypeController) {
    for character in text {
      line.append(character)
      controller.typed(String(character), layout: layout)
    }
  }
}

@Test @MainActor func retypeDeletesTheTypingRunAndTypesTheConversion() async {
  let harness = RetypeHarness(line: "echo ")
  let controller = harness.controller()
  harness.type("l;ylfu ", layout: .english, into: controller)
  #expect(controller.hasRun)

  #expect(await controller.perform(.layout) == .replaced)
  #expect(harness.line == "echo สวัสดี ")
  #expect(harness.keyboard == KeyboardLayout.thai.rawValue)
  #expect(!controller.hasRun)

  // The run is spent: a second press must not delete anything else.
  harness.events = 0
  #expect(await controller.perform(.layout) == .nothingToConvert)
  #expect(harness.events == 0)
}

/// Backspace has no way back, so the check comes before the first one.
@Test @MainActor func retypeDeletesNothingWhenAPromptCannotTakeTheConversion() async {
  let harness = RetypeHarness(line: "echo ")
  harness.isTerminal = true
  let controller = harness.controller { _, _ in "one\ntwo" }
  harness.type("l;ylfu", layout: .english, into: controller)

  #expect(await controller.perform(.layout) == .failed)
  #expect(harness.events == 0)
  #expect(harness.line == "echo l;ylfu")
}

@Test @MainActor func retypeCanKeepTheKeyboardWhenRequested() async {
  let harness = RetypeHarness()
  let controller = harness.controller()
  harness.type("l;ylfu ", layout: .english, into: controller)
  #expect(await controller.perform(.layout, switchKeyboard: false) == .replaced)
  #expect(harness.line == "สวัสดี ")
  #expect(harness.keyboard == nil)
}

@Test(arguments: ["่", "ำ"]) @MainActor
func retypeNeverDeletesTheBaseOfALeadingThaiMark(mark: String) async {
  let harness = RetypeHarness(line: "echo ก")
  let controller = harness.controller()
  harness.type(mark + "ก", layout: .thai, into: controller)
  #expect(await controller.perform(.layout) == .noInsertionPoint)
  #expect(harness.events == 0)
  #expect(harness.line == "echo ก" + mark + "ก")
}

@Test(arguments: [115, 116, 119, 121, 123, 124, 125, 126] as [CGKeyCode]) @MainActor
func retypeEndsAtNavigationKeys(code: CGKeyCode) async throws {
  let harness = RetypeHarness(line: "prefix ")
  let controller = harness.controller()
  harness.type("wmp", layout: .english, into: controller)
  let monitor = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil })
  monitor.onTyping = { text, layout, _ in controller.typed(text, layout: layout) }
  monitor.onInvalidate = { controller.invalidate() }
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
  event.flags = []
  #expect(monitor.handle(.keyDown, event) != nil)
  await withCheckedContinuation { continuation in
    DispatchQueue.main.async { continuation.resume() }
  }
  #expect(!controller.hasRun)
  #expect(await controller.perform(.layout) == .nothingToConvert)
  #expect(harness.events == 0)
}

@Test @MainActor func retypeForgetsTheRunWhenAnotherLayoutTypes() async throws {
  let harness = RetypeHarness()
  let controller = harness.controller()
  harness.type("wmp", layout: .english, into: controller)
  let monitor = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil },
    keyboardID: { "com.apple.keylayout.Russian" })
  monitor.onTyping = { text, layout, _ in controller.typed(text, layout: layout) }
  monitor.onInvalidate = { controller.invalidate() }
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  event.flags = []
  #expect(monitor.handle(.keyDown, event) != nil)
  await withCheckedContinuation { continuation in
    DispatchQueue.main.async { continuation.resume() }
  }
  harness.line += "ф"
  #expect(await controller.perform(.layout) == .nothingToConvert)
  #expect(harness.line == "wmpф")
}

/// U.S. and Canadian type like ABC, so their text belongs to the run.
@Test(arguments: ["com.apple.keylayout.US", "com.apple.keylayout.Canadian"])
@MainActor func retypeKeepsTheRunOnALayoutEqualToABC(id: String) async throws {
  let harness = RetypeHarness()
  let controller = harness.controller()
  harness.type("wmp", layout: .english, into: controller)
  let monitor = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil },
    keyboardID: { id })
  monitor.onTyping = { text, layout, _ in
    harness.type(text, layout: layout, into: controller)
  }
  monitor.onInvalidate = { controller.invalidate() }
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
  event.flags = []
  #expect(monitor.handle(.keyDown, event) != nil)
  await withCheckedContinuation { continuation in
    DispatchQueue.main.async { continuation.resume() }
  }
  #expect(harness.line == "wmpa")
  #expect(await controller.perform(.layout) == .replaced)
  #expect(harness.line == "ไทยฟ")
}

@Test @MainActor func retypePostsNothingWhenItCannotCountOrTheAppChanged() async {
  // A Thai mark shares a cluster with its base; terminals disagree on what Backspace removes.
  let marks = RetypeHarness()
  let marked = marks.controller()
  marks.type("้ำสสน", layout: .thai, into: marked)
  #expect(await marked.perform(.layout) == .noInsertionPoint)
  #expect(marks.events == 0)

  let switched = RetypeHarness()
  let other = switched.controller()
  switched.type("l;ylfu", layout: .english, into: other)
  switched.pid = 7
  #expect(await other.perform(.layout) == .stale)
  #expect(switched.events == 0)

  let unlisted = RetypeHarness()
  unlisted.enabled = false
  let off = unlisted.controller()
  unlisted.type("l;ylfu", layout: .english, into: off)
  #expect(await off.perform(.layout) == .nothingToConvert)
  #expect(await off.perform(.translation) != .replaced)
  #expect(unlisted.events == 0)
}

@Test(arguments: [false, true]) @MainActor
func retypeStopsAfterTheCurrentKeyIfTheAppChangesOrBecomesSecure(secure: Bool) async {
  let harness = RetypeHarness()
  let controller = harness.controller()
  harness.type("wmp", layout: .english, into: controller)
  harness.onKeyDown = { [unowned harness] in
    if secure { harness.secureInput = true } else { harness.pid = 7 }
  }
  #expect(await controller.perform(.layout) == .unverified)
  #expect(harness.events == 2)
  #expect(harness.line == "wm")
  #expect(harness.keyboard == nil)
  #expect(!controller.hasRun)
}

@Test(arguments: [1, 7, 11]) @MainActor
func retypeStopsAtTheMatchingKeyUpWhenCancelled(event: Int) async {
  let harness = RetypeHarness()
  let controller = harness.controller()
  harness.type("wmp", layout: .english, into: controller)
  harness.onKeyDown = { [unowned harness] in
    if harness.events == event { withUnsafeCurrentTask { $0?.cancel() } }
  }
  let press = Task { @MainActor in await controller.perform(.layout) }
  #expect(await press.value == .unverified)
  #expect(press.isCancelled)
  #expect(harness.events == event + 1)
  #expect(harness.keyUps.last == (event == 1 ? 51 : 0))
  #expect(harness.keyboard == nil)
  #expect(!controller.hasRun)
}

@Test @MainActor func retypeWaitsForTheShortcutModifiersAndStopsIfTheRunChanges() async {
  let harness = RetypeHarness()
  let controller = harness.controller()
  harness.type("l;ylfu", layout: .english, into: controller)
  harness.flags = .maskCommand
  let press = Task { @MainActor in await controller.perform(.layout) }
  try? await Task.sleep(for: .milliseconds(30))
  harness.type("x", layout: .english, into: controller)
  harness.flags = []

  #expect(await press.value == .stale)
  #expect(harness.events == 0)
  #expect(harness.line == "l;ylfux")

  let held = RetypeHarness()
  let holding = held.controller()
  held.type("l;ylfu", layout: .english, into: holding)
  held.flags = .maskCommand
  #expect(await holding.perform(.layout) == .failed)
  #expect(held.events == 0)
}

@Test @MainActor func appOverridesKeepLegacyKeyboardRulesIndependentOfAssistance() throws {
  let name = "retype-\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let bundle = "com.github.wez.wezterm"

  defaults.set([bundle], forKey: "retypeApps")
  Preferences.setPerAppKeyboard(.english, for: bundle, defaults: defaults)
  #expect(Preferences.assistantEnabled(in: bundle, defaults: defaults))
  Preferences.setAssistantEnabled(false, for: bundle, defaults: defaults)
  #expect(!Preferences.assistantEnabled(in: bundle, defaults: defaults))
  #expect(Preferences.perAppKeyboards(defaults: defaults)[bundle] == .english)
  Preferences.setPerAppKeyboard(nil, for: bundle, defaults: defaults)
  #expect(!Preferences.assistantEnabled(in: bundle, defaults: defaults))
  Preferences.setAssistantEnabled(nil, for: bundle, defaults: defaults)
  #expect(Preferences.assistantEnabled(in: bundle, defaults: defaults))
}

@Test @MainActor func retypeRequiresATextFieldOrTerminalWindow() {
  #expect(AccessibilityText.allowsRetype(role: "AXWindow", bundle: "com.github.wez.wezterm"))
  #expect(AccessibilityText.allowsRetype(role: "AXTextArea", bundle: "example.editor"))
  for role in ["AXWindow", "AXButton", "AXList", "AXGroup", ""] {
    #expect(!AccessibilityText.allowsRetype(role: role, bundle: "com.apple.finder"))
  }
}

@Test @MainActor func retypeUsesUnmodifiedEventsWhileShiftIsHeld() async {
  let harness = RetypeHarness()
  let controller = harness.controller()
  harness.type("l;ylfu", layout: .english, into: controller)
  harness.flags = .maskShift
  #expect(await controller.perform(.layout) == .replaced)
  #expect(harness.line == "สวัสดี")
}

@Test @MainActor func retypeFinishesInTheSameAppWhenAPanelOpensAfterTheFirstKey() async {
  let h = RetypeHarness()
  let controller = h.controller()
  h.type("wmp", layout: .english, into: controller)
  h.onKeyDown = { [unowned h] in h.panelHasKeyboard = true }
  #expect(await controller.perform(.layout) == .replaced)
  #expect(h.line == "ไทย" && h.keyUps.count == 6)
}
