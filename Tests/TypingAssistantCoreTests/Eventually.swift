/// How long a test waits for something that has to come. A passing test never gets near it, so it
/// is long: a busy Mac of GitHub has taken over three seconds for what takes 20 ms here.
let patience: Duration = .seconds(10)

/// True as soon as it holds, false when patience ends. Each caller has to look at the answer, or a
/// test would pass without the event that it is about.
///
/// Every test that waits comes here. `scripts/check-ui.swift` refuses a loop with a clock of its own.
@MainActor func eventually(
  within limit: Duration = patience, _ holds: @MainActor () async throws -> Bool
) async rethrows -> Bool {
  let end = ContinuousClock.now.advanced(by: limit)
  while try await !holds() {
    // The sleep of a cancelled test returns at once, and this loop would only burn time.
    guard ContinuousClock.now < end, !Task.isCancelled else { return try await holds() }
    try? await Task.sleep(for: .milliseconds(2))
  }
  return true
}
