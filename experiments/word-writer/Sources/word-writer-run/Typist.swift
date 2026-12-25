@preconcurrency import CoreGraphics
import Foundation

/// One thing that a person does with the keyboard or the mouse.
enum Step {
  case letter(Unicode.Scalar)
  case backspace
  case enter
  case deleteWord
  case deleteLine
  case undo
  /// A click behind the end of a line, counted from 0.
  case click(CGPoint, line: Int)

  var name: String {
    switch self {
    case .letter(let letter): String(Character(letter))
    case .backspace: "⌫"
    case .enter: "↩"
    case .deleteWord: "⌥⌫"
    case .deleteLine: "⌘⌫"
    case .undo: "⌘Z"
    case .click(_, let line): "click behind line \(line)"
    }
  }

  func send(_ hands: Hands) {
    switch self {
    case .letter(let letter): hands.type(letter)
    case .backspace: hands.press(.delete)
    case .enter: hands.press(.enter)
    case .deleteWord: hands.press(.delete, .maskAlternate)
    case .deleteLine: hands.press(.delete, .maskCommand)
    case .undo: hands.press(.z, .maskCommand)
    case .click(let point, _): hands.click(point)
    }
  }
}

/// Sends steps at exact times from a thread of its own, while the main thread works for the writer.
final class Typist: @unchecked Sendable {
  private let hands: Hands
  private let queue = DispatchQueue(label: "typist", qos: .userInteractive)
  private let lock = NSLock()
  private var log: [Sent] = []

  /// `late` is the time behind the plan, which a sleeping thread cannot always keep.
  struct Sent {
    let name: String
    let time: Double
    let late: Double
  }

  init(_ hands: Hands) { self.hands = hands }

  /// Times in milliseconds of `Machine.tick`, in rising order.
  func send(_ steps: [(time: Double, step: Step)]) {
    queue.async { [self] in
      for (time, step) in steps {
        while true {
          let left = time - Machine.tick
          if left <= 0 { break }
          // GitHub's Macs wake a thread up to 14 ms late. So the last 20 ms are not slept.
          if left > 20 { usleep(useconds_t(min(left - 20, 2) * 1000)) }
        }
        let start = Machine.tick
        step.send(hands)
        lock.withLock { log.append(Sent(name: step.name, time: start, late: start - time)) }
      }
    }
  }

  /// Waits until everything has been sent, and forgets it.
  func take() async -> [Sent] {
    await withCheckedContinuation { done in queue.async { done.resume() } }
    return lock.withLock {
      defer { log = [] }
      return log
    }
  }
}

/// When keys and clicks came through macOS on their way to the app. Only made-up text is typed here.
final class Arrivals: @unchecked Sendable {
  private let lock = NSLock()
  private var log: [(name: String, time: Double)] = []

  func start() -> Bool {
    let types: [CGEventType] = [.keyDown, .leftMouseDown]
    let callback: CGEventTapCallBack = { _, type, event, me in
      let time = Machine.tick
      let arrivals = Unmanaged<Arrivals>.fromOpaque(me!).takeUnretainedValue()
      var name = "click"
      if type == .keyDown {
        var units = [UniChar](repeating: 0, count: 8)
        var count = 0
        event.keyboardGetUnicodeString(
          maxStringLength: 8, actualStringLength: &count, unicodeString: &units)
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        name = "\(code) \(String(decoding: units[..<count], as: UTF16.self))"
      }
      arrivals.lock.withLock { arrivals.log.append((name, time)) }
      return Unmanaged.passUnretained(event)
    }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
        eventsOfInterest: types.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) },
        callback: callback, userInfo: Unmanaged.passRetained(self).toOpaque())
    else { return false }
    Thread.detachNewThread {
      CFRunLoopAddSource(
        CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
      CFRunLoopRun()
    }
    return true
  }

  func take() -> [(name: String, time: Double)] {
    lock.withLock {
      defer { log = [] }
      return log
    }
  }
}
