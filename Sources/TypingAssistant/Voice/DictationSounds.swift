import AppKit

/// Dictation starts and stops with a picture only. Spoken words would be written down, so someone
/// who uses VoiceOver hears a short sound instead.
@MainActor struct DictationSounds {
  enum Sound: String, CaseIterable {
    case start = "Tink"
    case stop = "Pop"
  }

  /// A sound that macOS agreed to play. It can begin later than that.
  struct Playing {
    /// How far macOS has come, in seconds, or nil when it does not play any more.
    let position: () -> TimeInterval?
    let stop: () -> Void
  }

  /// Silent, and without a question to macOS. Only the app itself uses `voiceOver`.
  var isOn: () -> Bool = { false }
  var play: (Sound) -> Playing? = { _ in nil }

  static let voiceOver = Self(
    isOn: { NSWorkspace.shared.isVoiceOverEnabled },
    play: {
      guard let sound = NSSound(named: $0.rawValue) else { return nil }
      // The silent rest of the last one still plays when a dictation follows quickly.
      sound.stop()
      guard sound.play() else { return nil }
      return Playing(
        position: { sound.isPlaying ? sound.currentTime : nil }, stop: { sound.stop() })
    })
}
