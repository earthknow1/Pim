import ApplicationServices
import Foundation
import Testing

@testable import TypingAssistantCore

@MainActor @Test func bulkProtectionAttributesRejectAXErrorsOtherThanAbsence() {
  for code in [
    AXError.cannotComplete, .invalidUIElement, .failure, .attributeUnsupported, .noValue,
  ] {
    var error = code
    let value = AXValueCreate(.axError, &error)!
    #expect(
      AccessibilityText.optionalAttributeIsAbsent(value)
        == (code == .attributeUnsupported || code == .noValue))
  }
  #expect(!AccessibilityText.optionalAttributeIsAbsent("false" as CFString))
  #expect(!AccessibilityText.optionalAttributeIsAbsent(kCFBooleanTrue))
}

@MainActor @Test func focusedElementOfAProcessWithoutAccessibilityIsNil() async {
  // launchd never exposes a focused element; the nudge must fail quietly and not repeat.
  #expect(FocusedElement.of(pid: 1) == nil)
  #expect(FocusedElement.of(pid: 1) == nil)
  #expect(await FocusedElement.ofAsync(pid: 1) == nil)
}

@MainActor @Test func unsupportedManualAccessibilityDoesNotPollOnSubsequentCommands() async {
  var requests = 0
  var reads = 0
  var waits = 0
  for _ in 0..<2 {
    let element = await FocusedElement.ofAsync(
      pid: 999_994,
      readFocus: {
        reads += 1
        return nil
      },
      enable: {
        requests += 1
        return .attributeUnsupported
      },
      wait: { waits += 1 })
    #expect(element == nil)
  }
  #expect(requests == 1)
  #expect(reads == 2)
  #expect(waits == 0)
}

@MainActor @Test func supportedManualAccessibilityPollsWhileTheTreeWarmsUp() async {
  let expected = AXUIElementCreateApplication(999_995)
  var requests = 0
  var waits = 0
  let element = await FocusedElement.ofAsync(
    pid: 999_995, readFocus: { waits == 0 ? nil : expected },
    enable: {
      requests += 1
      return .success
    },
    wait: { waits += 1 })
  #expect(element.map { CFEqual($0, expected) } == true)
  #expect(requests == 1)
  #expect(waits == 1)
}

@MainActor @Test func codexRequestsEnhancedAccessibilityOnceWithoutWaitingForTheTree() async {
  let focused = AXUIElementCreateApplication(999_996)
  var focus: AXUIElement?
  var attributes: [String] = []
  func probe() async -> AXUIElement? {
    await FocusedElement.ofAsync(
      pid: 999_996, readFocus: { focus },
      enable: {
        FocusedElement.requestAccessibility(
          bundleID: { "com.openai.codex" },
          set: { attribute in
            attributes.append(attribute)
            return attribute == "AXManualAccessibility" ? .attributeUnsupported : .notImplemented
          })
      },
      wait: { Issue.record("Codex activation must not delay the clipboard fallback") })
  }
  #expect(await probe() == nil)
  #expect(await probe() == nil)
  focus = focused
  #expect(await probe().map { CFEqual($0, focused) } == true)
  #expect(attributes == ["AXManualAccessibility", "AXEnhancedUserInterface"])
}

@MainActor @Test func enhancedAccessibilityIsOnlyRequestedForCodexAfterManualIsUnsupported() {
  for (bundleID, manual) in [
    ("org.example.editor", AXError.attributeUnsupported),
    ("com.openai.codex", .success),
  ] {
    var attributes: [String] = []
    let result = FocusedElement.requestAccessibility(
      bundleID: { bundleID },
      set: {
        attributes.append($0)
        return manual
      })
    #expect(result == manual)
    #expect(attributes == ["AXManualAccessibility"])
  }
}

@MainActor @Test func inputTimeoutAllowsOneCommandAttemptBeforeBackingOffThatProcess() {
  let element = AXUIElementCreateApplication(999_990)
  var calls = 0
  FocusedElement.withInputBudget {
    #expect(
      FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
        FocusedElement.query(element) {
          calls += 1
          return .cannotComplete
        }
      } == .cannotComplete)
    #expect(
      FocusedElement.query(element) {
        calls += 1
        return .success
      } == .cannotComplete)
  }
  #expect(calls == 1)
  #expect(
    FocusedElement.query(element) {
      calls += 1
      return .success
    } == .success)
  #expect(calls == 2)
  #expect(simulateAXTimeout(element) == .cannotComplete)
  #expect(
    FocusedElement.query(element) {
      calls += 1
      return .success
    } == .cannotComplete)
  #expect(calls == 2)
  // launchd is exercised by the unavailable-process test and can already be in backoff.
  FocusedElement.withInputBudget {
    #expect(
      FocusedElement.query(element) {
        calls += 1
        return .success
      } == .cannotComplete)
  }
  #expect(calls == 2)
  #expect(FocusedElement.query(AXUIElementCreateApplication(getppid())) { .success } == .success)
}

@MainActor @Test func indicatorTimeoutDoesNotBlockInputTypingQueries() {
  let element = AXUIElementCreateApplication(999_991)
  FocusedElement.withIndicatorBudget {
    #expect(simulateAXTimeout(element) == .cannotComplete)
    #expect(FocusedElement.query(element) { .success } == .cannotComplete)
  }
  #expect(FocusedElement.isIndicatorCoolingDown(pid: 999_991))
  #expect(!FocusedElement.isCoolingDown(pid: 999_991))
  FocusedElement.withInputBudget {
    #expect(FocusedElement.query(element) { .success } == .success)
  }
  #expect(!FocusedElement.isIndicatorCoolingDown(pid: 999_991))
}

@MainActor @Test func inputTimeoutUsesShortInitialBackoffAndEscalatesOnRepeatedTimeout()
  async throws
{
  let element = AXUIElementCreateApplication(999_992)
  FocusedElement.withInputBudget {
    #expect(simulateAXTimeout(element) == .cannotComplete)
  }
  #expect(FocusedElement.isCoolingDown(pid: 999_992))
  try await Task.sleep(for: .milliseconds(350))
  #expect(!FocusedElement.isCoolingDown(pid: 999_992))
  FocusedElement.withInputBudget {
    #expect(simulateAXTimeout(element) == .cannotComplete)
  }
  #expect(FocusedElement.isCoolingDown(pid: 999_992))
  try await Task.sleep(for: .milliseconds(350))
  #expect(FocusedElement.isCoolingDown(pid: 999_992))
}

@MainActor @Test func timedOutInCurrentBudgetTracksInputTimeoutAndResetsOnExit() {
  let element = AXUIElementCreateApplication(999_993)
  #expect(!FocusedElement.timedOutInCurrentBudget)
  FocusedElement.withInputBudget {
    #expect(!FocusedElement.timedOutInCurrentBudget)
    #expect(simulateAXTimeout(element) == .cannotComplete)
    #expect(FocusedElement.timedOutInCurrentBudget)
  }
  #expect(!FocusedElement.timedOutInCurrentBudget)
}

@MainActor @Test func chromiumBundlesAndFrameworksRequestEnhancedAccessibility() {
  for (bundle, framework) in [
    ("com.t3tools.t3code", false), ("com.google.Chrome", false), ("org.example.editor", true),
  ] {
    var requests: [String] = []
    let status = FocusedElement.requestAccessibility(
      bundleID: { bundle }, hasChromiumFramework: { framework },
      set: {
        requests.append($0)
        return $0 == "AXManualAccessibility" ? .attributeUnsupported : .success
      })
    #expect(status == .attributeUnsupported)
    #expect(requests == ["AXManualAccessibility", "AXEnhancedUserInterface"])
  }
}

@MainActor @Test func clearedProcessCacheAllowsFreshFocusAndAccessibilityActivation() async {
  let pid: pid_t = 23101
  var requests = 0
  let probe = {
    await FocusedElement.ofAsync(
      pid: pid, readFocus: { nil },
      enable: {
        requests += 1
        return .attributeUnsupported
      },
      wait: { Issue.record("Unsupported activation should not poll") })
  }
  _ = await probe()
  _ = await probe()
  #expect(requests == 1)
  FocusedElement.withInputBudget {
    _ = simulateAXTimeout(AXUIElementCreateApplication(pid))
  }
  FocusedElement.clearCache(for: pid)
  #expect(!FocusedElement.isCoolingDown(pid: pid))
  #expect(!FocusedElement.isIndicatorCoolingDown(pid: pid))
  _ = await probe()
  #expect(requests == 2)
  FocusedElement.clearCache(for: pid)
}

@MainActor private func simulateAXTimeout(_ element: AXUIElement) -> AXError {
  FocusedElement.withTimeoutThresholds(command: .zero, input: .zero) {
    FocusedElement.query(element) { .cannotComplete }
  }
}

@MainActor @Test func immediateCannotCompleteLeavesFocusQueriesAvailableAtProductionThresholds() {
  let pid: pid_t = 999_989
  let element = AXUIElementCreateApplication(pid)
  defer { FocusedElement.clearCache(for: pid) }
  #expect(FocusedElement.query(element) { .cannotComplete } == .cannotComplete)
  FocusedElement.withInputBudget {
    #expect(FocusedElement.query(element) { .cannotComplete } == .cannotComplete)
    #expect(!FocusedElement.timedOutInCurrentBudget)
    #expect(FocusedElement.query(element) { .success } == .success)
  }
  FocusedElement.withIndicatorBudget {
    #expect(FocusedElement.query(element) { .cannotComplete } == .cannotComplete)
    #expect(!FocusedElement.timedOutInCurrentBudget)
  }
  let secureField = AXUIElementCreateSystemWide()
  let focus = FocusedElement.of(
    pid: pid,
    readFocus: {
      FocusedElement.query(element) { .success } == .success ? secureField : nil
    },
    enable: {
      Issue.record("An already exposed password field should not need accessibility activation")
      return .failure
    })
  #expect(focus.map { CFEqual($0, secureField) } == true)
  #expect(!FocusedElement.isCommandCoolingDown(pid: pid))
  #expect(!FocusedElement.isCoolingDown(pid: pid))
  #expect(!FocusedElement.isIndicatorCoolingDown(pid: pid))
}

@MainActor @Test func nearDeadlineCannotCompleteOnlyBacksOffAfterSpendingHalfTheBudget() {
  let pid: pid_t = 999_987
  let element = AXUIElementCreateApplication(pid)
  defer { FocusedElement.clearCache(for: pid) }

  FocusedElement.withInputBudget(duration: .milliseconds(12)) {
    var queried = false
    #expect(
      FocusedElement.query(element) {
        queried = true
        return .cannotComplete
      } == .cannotComplete)
    #expect(queried)
    #expect(!FocusedElement.timedOutInCurrentBudget)
  }
  #expect(!FocusedElement.isCoolingDown(pid: pid))
  FocusedElement.withInputBudget(duration: .milliseconds(30)) {
    #expect(
      FocusedElement.query(element) {
        Thread.sleep(forTimeInterval: 0.018)
        return .cannotComplete
      } == .cannotComplete)
    #expect(FocusedElement.timedOutInCurrentBudget)
  }
  #expect(FocusedElement.isCoolingDown(pid: pid))
}
