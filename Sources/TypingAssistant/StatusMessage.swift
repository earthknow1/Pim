import AppKit

/// What a short message asks of the reader. Only a problem has to be read and acted on.
enum NoticeKind: Equatable {
  case done, undoable, problem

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
  private let announce: @MainActor (String) -> Void

  init(announce: @escaping @MainActor (String) -> Void = MessageLog.speak) {
    self.announce = announce
  }

  func post(_ text: String, _ kind: NoticeKind) {
    latest = kind == .problem ? Entry(text: text, time: Date()) : nil
    announce(text)
  }

  /// A new command makes the last problem old news.
  func clear() { latest = nil }

  /// Notices never take focus, so VoiceOver would otherwise pass over them.
  static func speak(_ text: String) {
    guard let app = NSApp else { return }
    NSAccessibility.post(
      element: app.mainWindow ?? app, notification: .announcementRequested,
      userInfo: [
        .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }
}
