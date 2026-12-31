import AppKit
import ApplicationServices
import Foundation

/// The focused element of an app, requesting activation for an initially hidden AX tree.
///
/// Electron keeps its accessibility tree switched off until an assistive client asks for it,
/// and accepts `AXManualAccessibility`. The Chromium-based Codex app needs a different request.
@MainActor public enum FocusedElement {
  private struct ProcessState {
    var activation: AXError?
    var activationRetry: ContinuousClock.Instant?
    var chromium: Bool?
    var inputRetry: ContinuousClock.Instant?
    var indicatorRetry: ContinuousClock.Instant?
    var commandRetry: ContinuousClock.Instant?
    var lastInputTimeout: ContinuousClock.Instant?
  }

  // Another request can restart Chromium's two-second timer.
  private static let activationInterval = Duration.seconds(3)
  private static var processes: [pid_t: ProcessState] = [:]
  private static var inputDeadline: ContinuousClock.Instant?
  private static let chromiumBundleIDs: Set<String> = [
    "com.openai.codex", "com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser",
    "company.thebrowser.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi",
    "com.operasoftware.Opera", "org.chromium.Chromium", "ai.perplexity.comet", "com.t3tools.t3code",
  ]
  private static var commandTimeoutThreshold = Duration.milliseconds(500)
  private static var inputTimeoutThreshold = Duration.milliseconds(45)
  private static var isIndicatorQuery = false
  public private(set) static var timedOutInCurrentBudget = false
  public static var isInputQuery: Bool { inputDeadline != nil }
  /// Codex's first AX focus read was measured at 1.47 s; background/input probes use 80 ms.
  public static let messagingTimeout: Float = 2

  /// What an input or background probe may still use. A command has no such budget.
  static var inputSecondsLeft: Double? {
    guard let left = inputDeadline.map({ ContinuousClock.now.duration(to: $0).components })
    else { return nil }
    return Double(left.seconds) + Double(left.attoseconds) / 1e18
  }

  public static func clearCache(for pid: pid_t) {
    processes[pid] = nil
  }

  /// Input and background probes share a total budget, including repeated AX calls. A timed-out
  /// app gets a short pause. A user's command gets its longer timeout before it too backs off.
  public static func withInputBudget<T>(_ work: () -> T) -> T {
    withInputBudget(duration: .milliseconds(80), work)
  }

  static func withInputBudget<T>(duration: Duration, _ work: () -> T) -> T {
    withBudget(duration: duration, indicator: false, work)
  }

  /// Menu bar indicator polls use an isolated cooldown so transient AX hiccups never block typing.
  public static func withIndicatorBudget<T>(_ work: () -> T) -> T {
    withBudget(duration: .milliseconds(80), indicator: true, work)
  }

  private static func withBudget<T>(duration: Duration, indicator: Bool, _ work: () -> T) -> T {
    let previous = inputDeadline
    let previousIndicator = isIndicatorQuery
    if previous == nil {
      inputDeadline = .now.advanced(by: duration)
      timedOutInCurrentBudget = false
    }
    isIndicatorQuery = indicator
    defer {
      inputDeadline = previous
      isIndicatorQuery = previousIndicator
      if previous == nil { timedOutInCurrentBudget = false }
    }
    return work()
  }

  public static func isCoolingDown(pid: pid_t) -> Bool {
    isCommandCoolingDown(pid: pid) || (processes[pid]?.inputRetry.map { .now < $0 } ?? false)
  }

  static func withTimeoutThresholds<T>(
    command: Duration, input: Duration, _ work: () -> T
  ) -> T {
    let previous = (commandTimeoutThreshold, inputTimeoutThreshold)
    commandTimeoutThreshold = command
    inputTimeoutThreshold = input
    defer { (commandTimeoutThreshold, inputTimeoutThreshold) = previous }
    return work()
  }

  public static func isCommandCoolingDown(pid: pid_t) -> Bool {
    processes[pid]?.commandRetry.map { .now < $0 } ?? false
  }

  public static func isIndicatorCoolingDown(pid: pid_t) -> Bool {
    isCoolingDown(pid: pid) || (processes[pid]?.indicatorRetry.map { .now < $0 } ?? false)
  }

  public static func query(_ element: AXUIElement, _ work: () -> AXError) -> AXError {
    var pid: pid_t = 0
    _ = AXUIElementGetPid(element, &pid)
    if isCommandCoolingDown(pid: pid) {
      if inputDeadline != nil { timedOutInCurrentBudget = true }
      return .cannotComplete
    }
    if let seconds = inputSecondsLeft {
      let coolingDown =
        isIndicatorQuery ? isIndicatorCoolingDown(pid: pid) : isCoolingDown(pid: pid)
      guard !coolingDown else {
        timedOutInCurrentBudget = true
        return .cannotComplete
      }
      guard seconds > 0.001 else {
        timedOutInCurrentBudget = true
        return .cannotComplete
      }
      let timeoutStatus = AXUIElementSetMessagingTimeout(element, Float(seconds))
      guard timeoutStatus == .success else { return timeoutStatus }
    }
    defer { if inputDeadline != nil { AXUIElementSetMessagingTimeout(element, 0) } }
    let started = ContinuousClock.now
    let remainingBudget = inputDeadline.map { started.duration(to: $0) }
    let status = work()
    if status == .cannotComplete {
      let now = ContinuousClock.now
      let elapsed = started.duration(to: now)
      let timedOut =
        if let remainingBudget {
          elapsed >= min(inputTimeoutThreshold, remainingBudget / 2)
        } else {
          elapsed >= commandTimeoutThreshold
        }
      guard timedOut else { return status }
      var process = processes[pid] ?? ProcessState()
      if inputDeadline == nil {
        process.commandRetry = now.advanced(by: .seconds(2))
      } else if isIndicatorQuery {
        timedOutInCurrentBudget = true
        process.indicatorRetry = now.advanced(by: .seconds(2))
      } else {
        timedOutInCurrentBudget = true
        let backoff: Duration =
          if let previous = process.lastInputTimeout, now < previous.advanced(by: .seconds(3)) {
            .seconds(2)
          } else {
            .milliseconds(300)
          }
        process.lastInputTimeout = now
        process.inputRetry = now.advanced(by: backoff)
      }
      processes[pid] = process
    } else if status == .success, !isIndicatorQuery, var process = processes[pid] {
      if inputDeadline == nil { process.inputRetry = nil }
      process.lastInputTimeout = nil
      process.indicatorRetry = nil
      processes[pid] = process
    }
    return status
  }

  public static func of(pid: pid_t) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    return of(
      pid: pid, readFocus: { focused(app) },
      enable: { requestAccessibility(app, pid: pid) })
  }

  /// The same without switching anything on in an app that builds its tree only when asked.
  public static func current(pid: pid_t) -> AXUIElement? {
    focused(AXUIElementCreateApplication(pid))
  }

  typealias Answer = (status: AXError, value: CFTypeRef?)

  /// Whether a password field has the focus, also true when the app gives no clear answer.
  /// Unlike `AccessibilityText`, this reads while Secure Input is on: the kind of the field, never
  /// its text.
  public static func mayBeInPasswordField(pid: pid_t) -> Bool {
    withIndicatorBudget {
      mayBePassword(
        bundle: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
        focus: { AXUIElementCreateApplication(pid).attribute(kAXFocusedUIElementAttribute) },
        subrole: { $0.attribute(kAXSubroleAttribute) })
    }
  }

  static func mayBePassword(
    bundle: String?, focus: () -> Answer, subrole: (AXUIElement) -> Answer
  ) -> Bool {
    // A terminal asks for passwords and keeps Secure Input on without a password field.
    if AccessibilityText.isTerminal(bundle: bundle) { return true }
    let absent: [AXError] = [.noValue, .attributeUnsupported]
    let focus = focus()
    guard focus.status == .success, let field = focus.value,
      CFGetTypeID(field) == AXUIElementGetTypeID()
    else { return !absent.contains(focus.status) }
    let subrole = subrole(unsafeDowncast(field, to: AXUIElement.self))
    guard subrole.status == .success else { return !absent.contains(subrole.status) }
    return subrole.value as? String == kAXSecureTextFieldSubrole
  }

  static func of(pid: pid_t, readFocus: () -> AXUIElement?, enable: () -> AXError) -> AXUIElement? {
    if let element = readFocus() { return element }
    guard processes[pid]?.activation == nil,
      activateManualAccessibility(pid: pid, enable: enable) == .success
    else { return nil }
    return readFocus()
  }

  /// Non-blocking Electron tree warmup for user-initiated commands. Polls via `Task.sleep` so the
  /// main thread and global event tap never stall on `Thread.sleep`.
  public static func ofAsync(pid: pid_t, layout: Bool = false) async -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    func retry(_ old: AXError) -> AXError { requestAccessibility(app, pid: pid, retrying: old) }
    return await ofAsync(
      pid: pid, readFocus: { focused(app) },
      enable: { requestAccessibility(app, pid: pid) },
      retry: layout ? retry : nil,
      wait: { try await Task.sleep(for: .milliseconds(30)) })
  }

  static func ofAsync(
    pid: pid_t, readFocus: () -> AXUIElement?, enable: () -> AXError,
    at time: ContinuousClock.Instant? = nil, retry: (@MainActor (AXError) -> AXError)? = nil,
    wait: () async throws -> Void
  ) async -> AXUIElement? {
    if let element = readFocus() { return element }
    var status = activateManualAccessibility(pid: pid, at: time, enable: enable)
    if let retry, let next = processes[pid]?.activationRetry, (time ?? .now) >= next {
      status = withInputBudget { retry(status) }
      processes[pid]?.activationRetry = (time ?? .now) + activationInterval
    }
    guard status == .success else { return nil }
    if let element = readFocus() { return element }
    for _ in 0..<10 {
      guard !Task.isCancelled else { return nil }
      do {
        try await wait()
      } catch { return nil }
      if let element = readFocus() { return element }
    }
    return nil
  }

  private static func activateManualAccessibility(
    pid: pid_t, at time: ContinuousClock.Instant? = nil, enable: () -> AXError
  ) -> AXError {
    if let status = processes[pid]?.activation { return status }
    let status = enable()
    // Retry transient failures such as a process still registering its accessibility connection.
    if status == .success || status == .attributeUnsupported {
      processes[pid, default: ProcessState()].activation = status
      processes[pid]?.activationRetry = (time ?? .now) + activationInterval
    }
    return status
  }

  private static func requestAccessibility(
    _ app: AXUIElement, pid: pid_t, retrying previous: AXError? = nil
  ) -> AXError {
    requestAccessibility(
      bundleID: { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier },
      hasChromiumFramework: { hasChromiumFramework(pid: pid) }, retrying: previous,
      set: { attribute in
        query(app) { AXUIElementSetAttributeValue(app, attribute as CFString, kCFBooleanTrue) }
      })
  }

  private static func hasChromiumFramework(pid: pid_t) -> Bool {
    if let cached = processes[pid]?.chromium { return cached }
    let directory = NSRunningApplication(processIdentifier: pid)?.bundleURL?
      .appendingPathComponent("Contents/Frameworks", isDirectory: true)
    let present =
      directory.map { directory in
        ["Chromium Embedded Framework.framework", "Electron Framework.framework"].contains { name in
          FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
        }
      } ?? false
    processes[pid, default: ProcessState()].chromium = present
    return present
  }

  static func requestAccessibility(
    bundleID: () -> String?, hasChromiumFramework: () -> Bool = { false },
    retrying previous: AXError? = nil, set: (String) -> AXError
  ) -> AXError {
    func isChromium() -> Bool {
      bundleID().map(chromiumBundleIDs.contains) == true || hasChromiumFramework()
    }
    if let previous {
      guard isChromium() else { return .attributeUnsupported }
      // The cache holds the manual reply even when the enhanced request started the tree.
      if previous == .success { return set("AXManualAccessibility") }
      let enhanced = set("AXEnhancedUserInterface")
      return enhanced == .notImplemented ? .success : enhanced
    }
    let manual = set("AXManualAccessibility")
    guard manual == .attributeUnsupported, isChromium() else { return manual }
    switch set("AXEnhancedUserInterface") {
    case .success, .notImplemented, .attributeUnsupported:
      // Codex can schedule activation despite .notImplemented. Later focus reads see the tree;
      // the current command can use clipboard fallback while Chromium's two-second timer runs.
      return manual
    case let transient:
      return transient
    }
  }

  private static func focused(_ app: AXUIElement) -> AXUIElement? {
    guard let value = app.attribute(kAXFocusedUIElementAttribute).value,
      CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
  }
}

@MainActor extension AXUIElement {
  func attribute(_ name: String) -> (status: AXError, value: CFTypeRef?) {
    copyValue { AXUIElementCopyAttributeValue(self, name as CFString, &$0) }
  }

  func parameterizedAttribute(_ name: String, _ parameter: CFTypeRef)
    -> (status: AXError, value: CFTypeRef?)
  {
    copyValue {
      AXUIElementCopyParameterizedAttributeValue(self, name as CFString, parameter, &$0)
    }
  }

  /// One value of a list, without the others.
  func value(_ name: String, at index: Int) -> CFTypeRef? {
    var values: CFArray?
    let status = FocusedElement.query(self) {
      AXUIElementCopyAttributeValues(self, name as CFString, index, 1, &values)
    }
    return status == .success ? (values as? [CFTypeRef])?.first : nil
  }

  private func copyValue(_ copy: (inout CFTypeRef?) -> AXError)
    -> (status: AXError, value: CFTypeRef?)
  {
    var value: CFTypeRef?
    let status = FocusedElement.query(self) { copy(&value) }
    return (status, status == .success ? value : nil)
  }
}
