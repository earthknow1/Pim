import CoreGraphics

enum VoiceInputAction: Sendable {
  case start, startHold, stop, edit, cancel, interrupt

  var startsSession: Bool { self == .start || self == .startHold }
}

/// One physical keyboard stream. All mutations happen under InputMonitor's tap lock.
struct VoiceKeyInput: Sendable {
  enum Effect {
    case arm(Int)
    case send(VoiceInputAction)
  }

  private enum Phase {
    case idle, pending, held, handsFree, finishing
  }

  // While Fn is down, macOS sends the arrows as Home, Page Up, End and Page Down.
  private static let editKeys: Set<Int64> = [51, 117, 123, 124, 125, 126, 115, 116, 119, 121]

  var shortcuts: VoiceShortcuts?
  private var phase = Phase.idle
  private var pressed: Shortcut?
  private var capturedKey: Int64?
  private var lastTap: ContinuousClock.Instant?
  private(set) var pressID = 0

  var active: Bool { listening || phase == .finishing }
  var listening: Bool { phase == .held || phase == .handsFree }

  private func isPlainEdit(_ key: Int64, flags: CGEventFlags) -> Bool {
    // Fn and numeric-pad flags can accompany plain arrows and Fn-held deletes.
    Self.editKeys.contains(key) && flags.intersection(Shortcut.modifierMask).isEmpty
  }

  mutating func reset() {
    pressed = nil
    lastTap = nil
    phase = .idle
  }

  /// Something of Pim opened while the key was held. The rest of the press is not for the app.
  mutating func ownsRest(of key: Int64, _ type: CGEventType, isRepeat: Bool) -> Bool {
    guard capturedKey == key else { return false }
    if type == .keyDown, isRepeat { return true }
    capturedKey = nil
    guard type == .keyUp else { return false }
    reset()
    return true
  }

  mutating func startHold(_ id: Int) -> Bool {
    guard id == pressID, phase == .pending else { return false }
    phase = .held
    return true
  }

  mutating func receive(
    _ type: CGEventType, key: Int64, flags: CGEventFlags, isRepeat: Bool,
    now: ContinuousClock.Instant
  ) -> (effect: Effect?, suppress: Bool) {
    guard let shortcuts else { return (nil, false) }
    if type == .keyUp {
      let captured = capturedKey == key
      if captured { capturedKey = nil }
      return (release(key, now: now), captured)
    }
    if type == .keyDown {
      // The key-up can be missed while Pim is paused or Secure Input is on.
      if !isRepeat, capturedKey == key { capturedKey = nil }
      if listening, capturedKey != key, isPlainEdit(key, flags: flags) {
        if phase == .handsFree { pressed = nil }
        return (.send(.edit), false)
      }
      if isRepeat { return (nil, capturedKey == key) }
      let shortcut = Shortcut(key: key, flags: flags)
      if shortcuts.contains(shortcut) {
        if phase == .pending, pressed?.modifiers == 0 { reset() }
        capturedKey = key
        return (press(shortcut), true)
      }
      let wasActive = active
      reset()
      guard wasActive else { return (nil, false) }
      return key == 53 ? (.send(.cancel), true) : (.send(.interrupt), false)
    }
    guard type == .flagsChanged else { return (nil, false) }
    if let pressed, pressed.modifiers != 0,
      !flags.contains(CGEventFlags(rawValue: pressed.modifiers))
    {
      return (release(pressed.key, now: now), false)
    }
    // A solo modifier ceases to be a voice gesture when it becomes part of a chord.
    if let pressed, pressed.modifiers == 0, pressed.key != key {
      let wasActive = active
      reset()
      return (wasActive ? .send(.interrupt) : nil, false)
    }
    let modifier: CGEventFlags
    switch key {
    case 61: modifier = .maskAlternate
    case 62: modifier = .maskControl
    case 63: modifier = .maskSecondaryFn
    default: return (nil, false)
    }
    if flags.contains(modifier) {
      guard flags.intersection(Shortcut.modifierMask.union(.maskSecondaryFn)) == modifier else {
        lastTap = nil
        return (nil, false)
      }
      let shortcut = Shortcut(key: key, flags: [])
      guard shortcuts.contains(shortcut) else { return (nil, false) }
      return (press(shortcut), false)
    }
    return (release(key, now: now), false)
  }

  private mutating func press(_ shortcut: Shortcut) -> Effect? {
    if phase == .handsFree {
      // Wait for release to distinguish a lone Fn from Fn+Delete or Fn+arrow.
      if shortcut == .fn {
        pressed = shortcut
        return nil
      }
      phase = .finishing
      return .send(.stop)
    }
    guard phase == .idle else { return nil }
    pressed = shortcut
    phase = .pending
    pressID += 1
    return shortcut == shortcuts?.hold ? .arm(pressID) : nil
  }

  private mutating func release(_ key: Int64, now: ContinuousClock.Instant) -> Effect? {
    guard let pressed, pressed.key == key else { return nil }
    self.pressed = nil
    if listening {
      phase = .finishing
      return .send(.stop)
    }
    // Count releases, so a second Fn used for a chord never opens the microphone.
    let doubleTap =
      pressed == shortcuts?.twice && lastTap.map { now - $0 <= .milliseconds(450) } == true
    if pressed == shortcuts?.single || doubleTap {
      lastTap = nil
      phase = .handsFree
      return .send(.start)
    }
    phase = .idle
    if pressed == shortcuts?.twice { lastTap = now }
    return nil
  }
}
