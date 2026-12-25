import AppKit
import Testing
import os

@testable import TypingAssistant

// Caps Lock as a shortcut in every order of quick presses. The keyboard and its light are a model,
// the lock of this Mac is neither read nor changed.

private let undoFlags: CGEventFlags = [.maskControl, .maskShift]

private enum CapsStep: CustomStringConvertible, Sendable {
  /// If Pim asks for it, macOS puts the lock back that many milliseconds after the press.
  case press(putBackAfter: Int)
  case release
  case modifiers(CGEventFlags)
  case letter
  case wait(Int)

  var description: String {
    switch self {
    case .press(let time): "press Caps Lock, macOS can put the lock back after \(time) ms"
    case .release: "release Caps Lock"
    case .modifiers(let flags):
      flags.isEmpty
        ? "release the modifiers"
        : "hold \(Shortcut(key: 0, flags: flags).label(thai: false).dropLast())"
    case .letter: "type a letter"
    case .wait(let time): "\(time) ms later"
    }
  }
}

@MainActor private final class CapsDesk {
  private let requests = OSAllocatedUnfairLock(initialState: [Bool]())
  private let input: InputMonitor
  private var light: Bool
  /// What the user's own presses, without a shortcut, made of the lock.
  private var chosen: Bool
  private var modifiers: CGEventFlags = []
  private var isHeld = false
  private var now = ContinuousClock.now
  private var putBack: (time: ContinuousClock.Instant, light: Bool)?
  private var asked: [ShortcutAction] = []
  private var done: [ShortcutAction] = []

  init(locked: Bool) {
    light = locked
    chosen = locked
    input = InputMonitor(
      secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil },
      readCapsLock: { locked }, keyboardID: { "com.apple.keylayout.ABC" }, mayRunTap: { true },
      restoreCapsLock: { [requests] enabled in requests.withLock { $0.append(enabled) } })
    input.onAction = { [unowned self] in done.append($0) }
  }

  private func send(_ type: CGEventType, _ key: CGKeyCode) -> Bool {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type != .keyUp)!
    event.type = type
    event.flags = light ? modifiers.union(.maskAlphaShift) : modifiers
    return input.handle(type, event, now: now) != nil
  }

  /// macOS changes the lock and reports it like a press of the key.
  private func finishPutBack() {
    guard let next = putBack else { return }
    putBack = nil
    guard next.light != light else { return }
    light = next.light
    _ = send(.flagsChanged, 57)
  }

  private func perform(_ step: CapsStep) throws {
    switch step {
    case .press(let delay):
      guard !isHeld else { return }
      finishPutBack()
      isHeld = true
      light.toggle()
      let action: ShortcutAction? =
        modifiers == undoFlags ? .undo : modifiers == .maskShift ? .layout : nil
      if let action { asked.append(action) } else { chosen.toggle() }
      let passed = send(.flagsChanged, 57)
      if passed != (action == nil) {
        throw BrokenRule(
          rule: action == nil
            ? "C4 a plain Caps Lock did not reach the app" : "C4 the shortcut reached the app")
      }
      let wanted = requests.withLock { requests in
        defer { requests.removeAll() }
        return requests.last
      }
      if let wanted { putBack = (now.advanced(by: .milliseconds(delay)), wanted) }
    case .release:
      guard isHeld else { return }
      isHeld = false
      _ = send(.flagsChanged, 57)
    case .modifiers(let flags):
      for (flag, key): (CGEventFlags, CGKeyCode) in [(.maskControl, 59), (.maskShift, 56)]
      where modifiers.contains(flag) != flags.contains(flag) {
        if flags.contains(flag) { modifiers.insert(flag) } else { modifiers.remove(flag) }
        _ = send(.flagsChanged, key)
      }
    case .letter:
      _ = send(.keyDown, 0)
      _ = send(.keyUp, 0)
    case .wait(let time):
      let end = now.advanced(by: .milliseconds(time))
      if let next = putBack, next.time <= end {
        now = next.time
        finishPutBack()
      }
      now = end
    }
  }

  func run(_ steps: [CapsStep]) async throws {
    for step in steps { try perform(step) }
    try perform(.wait(50))
    try perform(.release)
    try perform(.modifiers([]))
    try perform(.wait(400))
    await drainInputQueue()
    guard done == asked else {
      throw BrokenRule(
        rule: done.count < asked.count
          ? "C1 a press of the shortcut did nothing" : "C1 one press acted twice",
        detail: "asked \(asked.map(\.rawValue)), done \(done.map(\.rawValue))")
    }
    guard light == chosen else {
      throw BrokenRule(
        rule: "C2 the shortcut changed the lock", detail: "chosen \(chosen), now \(light)")
    }
    try perform(.letter)
    guard input.capsLocked == light else {
      throw BrokenRule(rule: "C3 Pim is wrong about the lock", detail: "it is \(light)")
    }
  }
}

/// Presses a person can make, 50 to 120 ms long and as close as 80 ms. The lock is back before the
/// key is up, unless the Mac is very busy. Then the modifiers go up after each press, because one
/// that stays down still hides the next press, see KeyReleaseTests.swift.
private func capsOrder(_ dice: inout SeededDice, macOSIsLate: Bool) -> [CapsStep] {
  var steps: [CapsStep] = []
  for _ in 0..<dice.number(1...7) {
    let flags: CGEventFlags = dice.weighted([(5, .maskShift), (3, undoFlags), (3, [])])
    steps.append(.modifiers(flags))
    steps.append(.wait(dice.number(20...60)))
    // The same modifiers can stay down for the next press.
    for _ in 0..<(macOSIsLate ? 1 : dice.weighted([(6, 1), (3, 2), (1, 3)])) {
      steps.append(.press(putBackAfter: dice.number(1...(macOSIsLate ? 160 : 20))))
      let modifiersFirst = dice.chance(30)
      steps.append(.wait(dice.number(50...120)))
      if modifiersFirst { steps += [.modifiers([]), .wait(dice.number(5...40))] }
      steps.append(.release)
      let quick = macOSIsLate ? 160...250 : 80...200
      steps.append(.wait(dice.weighted([(6, dice.number(quick)), (2, dice.number(200...700))])))
      if macOSIsLate { steps.append(.modifiers([])) }
      if dice.chance(30) { steps += [.letter, .wait(dice.number(20...120))] }
      if modifiersFirst { break }
    }
  }
  return steps
}

@Test(arguments: [false, true]) @MainActor
func capsLockKeepsItsStateInEveryOrderOfQuickPresses(locked: Bool) async throws {
  let restore = preserveDefaults(["shortcut.layout", "shortcut.undo", "voice"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "voice")
  try #require(Preferences.save(Shortcut(key: 57, flags: .maskShift), for: .layout))
  try #require(Preferences.save(Shortcut(key: 57, flags: undoFlags), for: .undo))
  await RandomOrders.check(
    "Caps Lock, on \(locked)", sequences: 100, make: { capsOrder(&$0, macOSIsLate: false) },
    run: { try await CapsDesk(locked: locked).run($0) })
}

@Test(arguments: [false, true]) @MainActor
func capsLockKeepsItsStateWhenMacOSIsLate(locked: Bool) async throws {
  let restore = preserveDefaults(["shortcut.layout", "shortcut.undo", "voice"])
  defer { restore() }
  UserDefaults.standard.removeObject(forKey: "voice")
  try #require(Preferences.save(Shortcut(key: 57, flags: .maskShift), for: .layout))
  try #require(Preferences.save(Shortcut(key: 57, flags: undoFlags), for: .undo))
  await RandomOrders.check(
    "Caps Lock put back late, on \(locked)", sequences: 100,
    make: { capsOrder(&$0, macOSIsLate: true) },
    run: { try await CapsDesk(locked: locked).run($0) })
}
