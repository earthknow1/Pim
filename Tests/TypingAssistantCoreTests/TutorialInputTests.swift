import AppKit
import Testing

@testable import TypingAssistant

@Test @MainActor func tutorialPhysicalKeysFollowPressAndRelease() throws {
  let shortcuts = TutorialShortcuts(
    layout: Shortcut(key: 51, flags: .maskShift),
    translation: Shortcut(key: 28, flags: [.maskAlternate, .maskCommand, .maskControl]),
    voice: VoiceShortcuts(hold: .fn, twice: .fn, single: .unassigned))
  var keys = TutorialPhysicalKeys()
  var events = [DiagnosticEvent]()
  try CommandTrace.$current.withValue(CommandTrace { events.append($0) }) {
    func key(
      _ type: CGEventType, _ code: Int64, _ flags: CGEventFlags = [],
      _ lesson: TutorialLesson = .layout, repeatKey: Bool = false
    ) -> TutorialPhysicalKeys.Action {
      keys.receive(
        type, key: code, flags: flags, repeated: repeatKey, lesson: lesson, shortcuts: shortcuts)
    }
    #expect(key(.keyDown, 51) == .pass)
    #expect(key(.keyUp, 51) == .pass)
    #expect(key(.flagsChanged, 60, .maskShift) == .pass)
    #expect(keys.down == [56])
    #expect(key(.keyDown, 51, .maskShift) == .practice)
    #expect(keys.down == [56, 51])
    #expect(key(.keyDown, 51, .maskShift, repeatKey: true) == .consume)
    #expect(key(.keyUp, 51, .maskShift) == .pass)
    #expect(keys.down == [56])
    #expect(key(.flagsChanged, 60) == .pass)
    #expect(keys.down.isEmpty)
    #expect(key(.keyDown, 28, [.maskCommand, .maskControl], .translation) == .pass)
    #expect(
      key(.keyDown, 28, [.maskCommand, .maskAlternate, .maskControl], .translation) == .practice)
    #expect(keys.down == [59, 58, 55, 28])
    keys = TutorialPhysicalKeys()
    #expect(keys.down.isEmpty)
    let arm = key(.flagsChanged, 63, .maskSecondaryFn, .dictation)
    guard case .hold(let id) = arm else {
      Issue.record("Expected a hold timer")
      return
    }
    #expect(keys.down == [63])
    _ = key(.flagsChanged, 63, [], .dictation)
    #expect(keys.down.isEmpty)
    let started = keys.startHold(id)
    #expect(!started)
    keys = TutorialPhysicalKeys()
    guard case .hold(let held) = key(.flagsChanged, 63, .maskSecondaryFn, .dictation) else {
      Issue.record("Expected a second hold timer")
      return
    }
    let listening = keys.startHold(held)
    #expect(listening)
    #expect(key(.flagsChanged, 63, [], .dictation) == .stop)
    #expect(keys.down.isEmpty)
    let typed = try #require(TutorialPhysicalKeys.convert("hello"))
    #expect(typed == "้ำสสน")
    #expect(TutorialPhysicalKeys.convert(typed) == "hello")
    #expect(TutorialPhysicalKeys.convert("") == nil)
  }
  #expect(events.isEmpty)
}
