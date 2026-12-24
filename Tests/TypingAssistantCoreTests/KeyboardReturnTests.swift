import Foundation
import Testing

@testable import TypingAssistant

// How a command waits until the app in front has its keyboard back. No window, no Accessibility.

@Test @MainActor func aCommandWaitsUntilTheAppHasItsKeyboardBack() async throws {
  let keyboard = KeyboardReturn()
  var answers = [false, false, true]
  var steps: [String] = []
  keyboard.isBack = { _ in
    steps.append("asked")
    return answers.removeFirst()
  }
  keyboard.onFinish = { steps.append("back") }
  keyboard.start(then: { steps.append("command") })
  // An app can still answer from before the panel gave the keyboard up.
  #expect(steps.isEmpty && keyboard.isHoldingWork && keyboard.expectsFocusEvents)
  try await waitForQuickInput { !keyboard.isHoldingWork }
  #expect(steps == ["asked", "asked", "asked", "back", "command"])
  // Its focus event can come late. It must not cancel the command that just started.
  #expect(keyboard.expectsFocusEvents)
  try await Task.sleep(for: .milliseconds(350))
  #expect(!keyboard.expectsFocusEvents)
}

@Test @MainActor func escapeOrANewerCommandDropsTheOneThatWaits() async throws {
  let keyboard = KeyboardReturn()
  var finished = 0
  var ran: [String] = []
  var holding: [Bool] = []
  keyboard.onFinish = { finished += 1 }
  keyboard.onHoldingChange = { [unowned keyboard] in holding.append(keyboard.isHoldingWork) }
  keyboard.start(then: { ran.append("dropped") })
  keyboard.dropWork()
  #expect(holding == [true, false])
  // The app still gets its keyboard back, so Pim must go on watching its selection.
  try await waitForQuickInput { finished == 1 }
  keyboard.start(then: { ran.append("older") })
  keyboard.start(then: { ran.append("newer") })
  try await waitForQuickInput { finished == 2 }
  #expect(ran == ["newer"])
  // The panel takes the keyboard again before the app had it back.
  keyboard.start(then: { ran.append("late") })
  keyboard.stop()
  try await Task.sleep(for: .milliseconds(60))
  #expect(ran == ["newer"] && finished == 2 && !keyboard.expectsFocusEvents)
}

@Test @MainActor func aPanelThatClosesMeanwhileDropsItsCommand() async throws {
  let keyboard = KeyboardReturn()
  var ran = false
  var finished = false
  keyboard.onFinish = { [unowned keyboard] in
    finished = true
    keyboard.dropWork()
  }
  keyboard.start(then: { ran = true })
  try await waitForQuickInput { finished }
  #expect(!ran && !keyboard.isHoldingWork)
}
