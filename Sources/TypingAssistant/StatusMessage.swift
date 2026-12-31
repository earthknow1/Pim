import AppKit

/// What a short message asks of the reader. Only a problem has to be read and acted on.
enum NoticeKind: Equatable {
  case done, undoable, problem, busy

  /// Time to find the message plus about 15 characters a second, which suits Thai and English.
  func readingTime(_ text: String) -> Duration {
    let reading = Double(text.count) / 15
    return self == .problem
      ? .seconds(min(max(reading + 2, 4), 10)) : .seconds(min(max(reading + 1, 2), 6))
  }
}

/// Keeps the newest problem for the P menu after its message fades. Memory only, and callers
/// pass Pim's own copy, never text from the user.
@MainActor final class MessageLog {
  struct Entry {
    let text: String
    let time: Date
  }

  private(set) var latest: Entry?
  private let announce: @MainActor (_ text: String, _ interrupts: Bool) -> Void

  init(
    announce: @escaping @MainActor (_ text: String, _ interrupts: Bool) -> Void = Announcement.post
  ) {
    self.announce = announce
  }

  /// Only a problem may cut off what VoiceOver is reading, such as the words being typed.
  func post(_ text: String, _ kind: NoticeKind) {
    keep(text, kind)
    say(Announcement.spoken(text), interrupts: kind == .problem)
  }

  /// For the menu only.
  func keep(_ text: String, _ kind: NoticeKind) {
    if kind == .busy { return }
    latest = kind == .problem ? Entry(text: text, time: Date()) : nil
  }

  /// Read aloud only. Nothing is shown and nothing is kept for the menu.
  func say(_ text: String, interrupts: Bool = false) { announce(text, interrupts) }

  /// A new command makes the last problem old news.
  func clear() { latest = nil }
}
