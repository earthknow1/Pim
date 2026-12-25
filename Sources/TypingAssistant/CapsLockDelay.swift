import AppKit
import Foundation
import IOKit.hid
import IOKit.hidsystem
import Observation

/// The pending change survives rebuilding the Settings window in another language.
@MainActor @Observable final class CapsLockSetting {
  var enabled = Preferences.capsLockNoDelay
  private(set) var failed = false
  @ObservationIgnored var apply: @MainActor (Bool) async -> Bool = {
    await CapsLockDelay.applyAsync(enabled: $0)
  }
  @ObservationIgnored private(set) var pending: Task<Void, Never>?

  func set(_ value: Bool) {
    let previous = enabled
    enabled = value
    failed = false
    Preferences.setCapsLockNoDelay(value)
    guard pending == nil else { return }
    pending = Task {
      defer { pending = nil }
      var applied = previous
      while applied != enabled {
        let requested = enabled
        if await apply(requested) {
          applied = requested
        } else if enabled == requested {
          enabled = applied
          Preferences.setCapsLockNoDelay(applied)
          failed = true
        }
      }
    }
  }

  func reapply() async -> Bool {
    while let pending, !Task.isCancelled { await pending.value }
    guard enabled, !Task.isCancelled else { return true }
    return await apply(true)
  }
}

/// Shortens the delay for the whole Mac and puts back what was there before. That value is stored
/// before the change, so the next start still knows it when Pim could not quit properly.
struct CapsLockOverride: Sendable {
  /// Holds the value from before while the Mac has the value of Pim, and is empty otherwise.
  static let key = "capsLockBeforePim"
  /// macOS uses its own delay. `hidutil` cannot take the property away again.
  static let none = -1
  static let quick = 0

  /// Nil when nobody has set the property since the Mac started.
  var read: @Sendable () -> Int?
  var write: @Sendable (Int) -> Bool
  /// A restart of the Mac removes every override, so a stored value from before it says nothing.
  var macSession = Self.bootSession

  private static let bootSession: String = {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0 else { return "" }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return "" }
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
  }()

  private func before(_ defaults: UserDefaults) -> Int? {
    let stored = defaults.dictionary(forKey: Self.key)
    return stored?["session"] as? String == macSession ? stored?["value"] as? Int : nil
  }

  private func store(_ value: Int?, _ defaults: UserDefaults) {
    let stored = value.map { ["value": $0, "session": macSession] as [String: Any] }
    defaults.set(stored ?? [:], forKey: Self.key)
  }

  func start(enabled: Bool, ranBefore: Bool, defaults: UserDefaults = .standard) {
    let current = read()
    if before(defaults) != nil, let current, current != Self.quick {
      // The person chose something else after a crash. Pim changed nothing that remains.
      store(nil, defaults)
    } else if enabled, ranBefore, current == Self.quick, defaults.object(forKey: Self.key) == nil {
      // Up to 0.29 Pim left its value behind without a note, unless its switch was off.
      store(Self.none, defaults)
    }
  }

  /// Also runs after waking up and when a keyboard connects, because both can lose the value.
  func apply(_ enabled: Bool, defaults: UserDefaults = .standard) -> Bool {
    guard enabled else { return giveBack(defaults: defaults) }
    let current = read()
    if before(defaults) != nil {
      // Another number means that the person changed it while Pim was running.
      return current == nil || current == Self.quick ? write(Self.quick) : true
    }
    store(current ?? Self.none, defaults)
    if write(Self.quick) { return true }
    store(nil, defaults)
    return false
  }

  func giveBack(defaults: UserDefaults = .standard) -> Bool {
    guard let before = before(defaults) else { return true }
    let current = read()
    // Nil means that the value got lost, for example with a keyboard that was connected again.
    if current == nil || current == Self.quick, current != before, !write(before) { return false }
    store(nil, defaults)
    return true
  }
}

@MainActor enum CapsLockDelay {
  private static let writes = DispatchQueue(label: "Pim.CapsLockDelay", qos: .userInitiated)
  private static var wakeObservers: NotificationObservers?
  private static var hid: (manager: IOHIDManager, isOpen: Bool)?
  private static var debounceTask: Task<Void, Never>?
  private static var activeSetting: CapsLockSetting?

  nonisolated static func restoreLock(_ enabled: Bool) {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    guard service != 0 else { return }
    defer { IOObjectRelease(service) }
    var connection: io_connect_t = 0
    guard
      IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection)
        == KERN_SUCCESS
    else { return }
    defer { IOServiceClose(connection) }
    _ = IOHIDSetModifierLockState(connection, Int32(kIOHIDCapsLockState), enabled)
  }

  nonisolated private static let override = CapsLockOverride(read: currentDelay, write: setDelay)

  /// Startup, wake, Settings and quitting must not run competing hidutil processes.
  static func applyAsync(enabled: Bool) async -> Bool {
    await withCheckedContinuation { continuation in
      writes.async { continuation.resume(returning: override.apply(enabled)) }
    }
  }

  static func start(enabled: Bool, ranBefore: Bool) {
    writes.async {
      override.start(enabled: enabled, ranBefore: ranBefore)
      _ = override.apply(enabled)
    }
  }

  /// The process ends right after this, so it waits. If hidutil hangs, the next start does it.
  static func giveBackBeforeQuitting() {
    let done = DispatchSemaphore(value: 0)
    writes.async {
      _ = override.giveBack()
      done.signal()
    }
    _ = done.wait(timeout: .now() + 2)
  }

  nonisolated private static func currentDelay() -> Int? {
    let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    let key = "CapsLockDelayOverride" as CFString
    if let value = IOHIDEventSystemClientCopyProperty(client, key) as? Int { return value }
    let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
    return services.lazy
      .filter { IOHIDServiceClientConformsTo($0, 1, 6) != 0 }
      .compactMap { IOHIDServiceClientCopyProperty($0, key) as? Int }.first
  }

  nonisolated private static func setDelay(_ value: Int) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
    process.arguments = ["property", "--set", "{\"CapsLockDelayOverride\":\(value)}"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
  }

  /// Re-applies `CapsLockDelayOverride = 0` automatically after Mac/screen wake and when
  /// external keyboards reconnect.
  static func startObserving(setting: CapsLockSetting) {
    stopObserving()
    activeSetting = setting
    wakeObservers = NotificationObservers(
      [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification],
      in: NSWorkspace.shared.notificationCenter
    ) { _ in MainActor.assumeIsolated { scheduleReapply() } }
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatching(
      manager,
      [kIOHIDDeviceUsagePageKey: 1, kIOHIDDeviceUsageKey: 6] as CFDictionary)
    IOHIDManagerRegisterDeviceMatchingCallback(
      manager,
      { _, _, _, _ in
        DispatchQueue.main.async { CapsLockDelay.scheduleReapply() }
      }, nil)
    IOHIDManagerScheduleWithRunLoop(
      manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    let isOpen = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess
    hid = (manager, isOpen)
  }

  static func stopObserving() {
    debounceTask?.cancel()
    debounceTask = nil
    activeSetting = nil
    wakeObservers = nil
    if let (manager, _) = hid {
      IOHIDManagerUnscheduleFromRunLoop(
        manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
      IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
      hid = nil
    }
  }

  private static func scheduleReapply() {
    debounceTask?.cancel()
    debounceTask = Task { @MainActor in
      guard let setting = activeSetting else { return }
      await reapply(
        setting: setting,
        keyboardPresent: {
          guard let hid, hid.isOpen else { return true }
          return (IOHIDManagerCopyDevices(hid.manager).map(CFSetGetCount) ?? 0) > 0
        },
        wait: { try await Task.sleep(for: $0) })
    }
  }

  static func reapply(
    setting: CapsLockSetting, keyboardPresent: () -> Bool, wait: (Duration) async throws -> Void
  ) async {
    await reapply(
      isEnabled: { setting.enabled || setting.pending != nil }, keyboardPresent: keyboardPresent,
      apply: { await setting.reapply() }, wait: wait)
  }

  static func reapply(
    isEnabled: () -> Bool, keyboardPresent: () -> Bool, apply: () async -> Bool,
    wait: (Duration) async throws -> Void
  ) async {
    for delay: Duration in [.milliseconds(300), .seconds(1), .seconds(3)] {
      do { try await wait(delay) } catch { return }
      guard !Task.isCancelled, isEnabled() else { return }
      if delay == .seconds(3) || keyboardPresent(), await apply() { return }
    }
  }
}
