import os

/// Content-free timing of the paths that talk to the frontmost app (section E of the real-use
/// recovery spec). Names are static strings: no text, length or bundle identifier is recorded.
/// Read with Instruments or `xctrace` using the "Points of Interest" and os_signpost instruments.
@MainActor enum Signposts {
  private static let signposter = OSSignposter(
    subsystem: "dev.earthknow.TypingAssistant", category: .pointsOfInterest)

  static func measure<T>(_ name: StaticString, _ work: () -> T) -> T {
    let state = signposter.beginInterval(name)
    defer { signposter.endInterval(name, state) }
    return work()
  }
}
