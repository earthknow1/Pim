import CoreGraphics
import Foundation

/// Counts keys and clicks on their way to the apps. It keeps numbers, never a letter.
public final class InputCounter: @unchecked Sendable {
  // The tap has a thread of its own.
  private let lock = NSLock()
  private var seen = InputCount()
  private var running = false
  private var port: CFMachPort?

  public init() {}

  /// Nil while nobody listens. macOS can also switch the tap off without telling it.
  public var count: InputCount? {
    if let port, !CGEvent.tapIsEnabled(tap: port) { return nil }
    return lock.withLock { running ? seen : nil }
  }

  /// Repeats of a held key count too. Modifiers alone, key-ups, scrolls and moves change no text.
  func saw(_ type: CGEventType) {
    lock.withLock {
      switch type {
      case .keyDown: seen.keys += 1
      case .leftMouseDown, .rightMouseDown, .otherMouseDown: seen.others += 1
      // What came while the tap was off is unknown.
      case .tapDisabledByTimeout, .tapDisabledByUserInput: seen.others += 1
      default: break
      }
    }
  }

  func setRunning(_ on: Bool) {
    lock.withLock {
      running = on
      seen.others += 1
    }
  }

  /// False when macOS does not give the tap.
  public func start() -> Bool {
    let ready = DispatchSemaphore(value: 0)
    let thread = Thread { [self] in
      let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
      let callback: CGEventTapCallBack = { _, type, event, me in
        let counter = Unmanaged<InputCounter>.fromOpaque(me!).takeUnretainedValue()
        counter.saw(type)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput, let port = counter.port
        {
          CGEvent.tapEnable(tap: port, enable: true)
          if !CGEvent.tapIsEnabled(tap: port) { counter.setRunning(false) }
        }
        return Unmanaged.passUnretained(event)
      }
      port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
        eventsOfInterest: types.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) },
        callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
      guard let port else {
        ready.signal()
        return
      }
      CFRunLoopAddSource(
        CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
      CGEvent.tapEnable(tap: port, enable: true)
      setRunning(true)
      ready.signal()
      // The tap points to this counter, so the thread keeps it for good.
      withExtendedLifetime(self) { CFRunLoopRun() }
    }
    thread.qualityOfService = .userInteractive
    thread.start()
    ready.wait()
    return count != nil
  }
}
