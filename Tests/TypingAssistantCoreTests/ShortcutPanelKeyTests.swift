import AppKit
import Testing

@testable import TypingAssistant

// The keys that move the keyboard into a floating panel. None of these tests opens a window.

@MainActor private func press(
  _ key: CGKeyCode, _ flags: CGEventFlags = [], repeats: Bool = false, in monitor: InputMonitor
) throws -> Bool {
  let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
  down.flags = flags
  let passed = monitor.handle(.keyDown, down) != nil
  if repeats {
    down.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect((monitor.handle(.keyDown, down) != nil) == passed)
  }
  let up = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false))
  up.flags = flags
  // The app must never see half of a key press.
  #expect((monitor.handle(.keyUp, up) != nil) == passed)
  return passed
}

@MainActor private func visibleResult() -> InputMonitor.ScrollTargets {
  var targets = InputMonitor.ScrollTargets()
  targets.result = .init(id: UUID(), bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
  return targets
}

@Test @MainActor func tabMovesTheKeyboardIntoTheChooserOnce() async throws {
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  var keys: [InputMonitor.QuickKey] = []
  monitor.onQuickKey = { keys.append($0) }
  #expect(try press(48, in: monitor))
  monitor.quickMode = .menu
  #expect(try !press(48, in: monitor))
  #expect(try !press(97, .maskControl, in: monitor))
  await drainInputQueue()
  #expect(keys == [.enter, .enter])
  // Shift-Tab and Command-Tab are not for Pim. Once inside, Tab belongs to the controls.
  #expect(try press(48, .maskShift, in: monitor))
  #expect(try press(48, .maskCommand, in: monitor))
  monitor.quickMode = .editor
  #expect(try press(48, in: monitor))
  await drainInputQueue()
  #expect(keys == [.enter, .enter])
}

@Test @MainActor func controlF6EntersOnlyAVisibleResult() async throws {
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  var entered = 0
  monitor.onEnterResult = { entered += 1 }
  #expect(try press(97, .maskControl, in: monitor))
  monitor.scrollTargets = visibleResult()
  #expect(try press(97, in: monitor))
  #expect(try !press(97, .maskControl, repeats: true, in: monitor))
  await drainInputQueue()
  #expect(entered == 1)
}

@Test @MainActor func controlF6AlsoLeadsFromADraftToTheResult() async throws {
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  var entered = 0
  monitor.onEnterResult = { entered += 1 }
  monitor.quickMode = .editor
  #expect(try press(97, .maskControl, in: monitor))
  monitor.scrollTargets = visibleResult()
  #expect(try press(97, in: monitor))
  #expect(try !press(97, .maskControl, in: monitor))
  // Inside the result the key keeps its meaning in macOS.
  monitor.quickMode = nil
  monitor.resultHasKeyboard = true
  #expect(try press(97, .maskControl, in: monitor))
  await drainInputQueue()
  #expect(entered == 1)
}

@Test @MainActor func keysInTheResultPanelAreNotTypingInTheOtherApp() async throws {
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  monitor.scrollTargets = visibleResult()
  var typed = 0
  var moved = 0
  monitor.onTyping = { _, _, _ in typed += 1 }
  monitor.onInvalidate = { moved += 1 }
  monitor.resultHasKeyboard = true
  for key: CGKeyCode in [0, 48, 49, 125] { #expect(try press(key, in: monitor)) }
  #expect(try press(8, .maskCommand, in: monitor))
  await drainInputQueue()
  #expect(typed == 0 && moved == 0)
  monitor.resultHasKeyboard = false
  #expect(try press(125, in: monitor))
  await drainInputQueue()
  #expect(moved == 1)
}

@Test @MainActor func aKeyHeldWhileItsPanelClosesStaysOutOfTheApp() throws {
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  func event(_ down: Bool, repeats: Bool = false) throws -> Bool {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: down))
    event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
    return monitor.handle(down ? .keyDown : .keyUp, event) != nil
  }
  for open in [true, false] {
    // Return on Replace, or in the command menu, closes the panel at once.
    if open { monitor.quickMode = .editor } else { monitor.resultHasKeyboard = true }
    #expect(try event(true))
    #expect(try event(true, repeats: true))
    monitor.quickMode = nil
    monitor.resultHasKeyboard = false
    // Here it would replace the selected text with new lines.
    #expect(try !event(true, repeats: true))
    #expect(try !event(false))
    #expect(try event(true))
    #expect(try event(false))
  }
}

@Test @MainActor func tabRightAfterTranslateStaysWithTheApp() async throws {
  let restore = preserveDefaults(["shortcut.translation", "shortcut.quickActions", "aiEnabled"])
  defer { restore() }
  for key in ["shortcut.translation", "shortcut.quickActions"] {
    UserDefaults.standard.removeObject(forKey: key)
  }
  Preferences.setAIEnabled(true)
  let chord: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
  for (key, passes) in [(CGKeyCode(28), true), (29, false)] {
    let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
    #expect(try !press(key, chord, in: monitor))
    #expect(try press(48, in: monitor) == passes)
    await drainInputQueue()
    // Pim still reads the selection. A Tab that got through now would replace it.
    #expect(monitor.quickMode == .opening)
    #expect(try press(48, in: monitor) == passes)
    await drainInputQueue()
  }
}
