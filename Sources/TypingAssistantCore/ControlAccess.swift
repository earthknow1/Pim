import ApplicationServices
import os

/// How much of the Mac macOS lets Pim read and control.
public enum ControlAccess: Equatable, Sendable {
  case missing
  /// macOS trusts Pim, but not for all apps, so its event tap hears no keys. From macOS 27.3 a
  /// person can allow Pim for single apps. The answer can look the same for a while after Pim was
  /// removed, so the texts must not claim that Pim is still in the list.
  case someApps
  case allApps

  /// Whether this macOS lets a person allow an app for single apps only.
  public static let canBePartial: Bool = {
    if #available(macOS 27.3, *) { true } else { false }
  }()

  @TaskLocal public static var check = ControlAccessCheck.system

  /// Asks macOS each time. Apple calls the answer advisory and says that it can change at any time.
  public static var current: Self { check.answer }
  public static var isFull: Bool { current == .allApps }

  public static func request() {
    guard let prompt = ControlAccessCheck.constant("kAXTrustedCheckOptionPrompt") else { return }
    _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
  }
}

public struct ControlAccessCheck: Sendable {
  private let trusted: @Sendable () -> Bool
  private let trustedForAllApps: (@Sendable () -> Bool)?
  private let mayPostEvents: @Sendable () -> Bool
  private let hasSaidYes = OSAllocatedUnfairLock(initialState: false)

  /// `trustedForAllApps` is nil where macOS has no such question.
  public init(
    trusted: @escaping @Sendable () -> Bool,
    trustedForAllApps: (@Sendable () -> Bool)?,
    mayPostEvents: @escaping @Sendable () -> Bool
  ) {
    self.trusted = trusted
    self.trustedForAllApps = trustedForAllApps
    self.mayPostEvents = mayPostEvents
  }

  public var answer: ControlAccess {
    guard trusted() else { return .missing }
    guard let trustedForAllApps else { return .allApps }
    if trustedForAllApps() {
      hasSaidYes.withLock { $0 = true }
      return .allApps
    }
    // Only access to all apps lets Pim post keys anywhere. If macOS allows that while the new
    // question has never said yes, do not let the new question alone switch Pim off.
    if !hasSaidYes.withLock({ $0 }), mayPostEvents() { return .allApps }
    return .someApps
  }

  static let system = ControlAccessCheck(
    trusted: { AXIsProcessTrusted() }, trustedForAllApps: allAppsQuestion(),
    mayPostEvents: { CGPreflightPostEventAccess() })

  static func allAppsQuestion(
    canBePartial: Bool = ControlAccess.canBePartial, constant: (String) -> CFString? = constant
  ) -> (@Sendable () -> Bool)? {
    guard canBePartial, let target = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
      let allApps = constant("kAXTrustedCheckTargetAllApplications")
    else { return nil }
    nonisolated(unsafe) let options = [target: allApps] as CFDictionary
    return { AXIsProcessTrustedWithOptions(options) }
  }

  /// Looked up by name, so that Pim builds with an SDK from before macOS 27.3 and runs on older
  /// systems.
  static func constant(_ name: String) -> CFString? {
    let everyLoadedImage = UnsafeMutableRawPointer(bitPattern: -2)
    guard let value = dlsym(everyLoadedImage, name)?.load(as: CFTypeRef?.self),
      CFGetTypeID(value) == CFStringGetTypeID()
    else { return nil }
    return unsafeDowncast(value, to: CFString.self)
  }
}
