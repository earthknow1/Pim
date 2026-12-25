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
