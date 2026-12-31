import Foundation
import TypingAssistantCore

/// Settings, in-memory corrections and feedback for Labs.
///
/// That is whole numbers by app: how often a suggestion was shown and what the answers were. The two
/// words of a wrong suggestion go to a file on this Mac, but only after a clear yes, and only when
/// somebody says that the suggestion was wrong. Nothing goes to a log or to the network.
@MainActor @Observable final class LabsRecord {
  static let shared = LabsRecord()

  enum Status: Equatable {
    case off, loading, noEngine, noLayouts
    /// Waits for an ordinary text field.
    case waiting
    /// The field that has the keyboard is not one that Labs reads.
    case closedField
    case silentField
    case listening, nothingWrong, shown

    /// How it went in a field, and not how far Labs is on its way to one.
    var isAboutAField: Bool {
      switch self {
      case .off, .loading, .noEngine, .noLayouts, .waiting: false
      case .closedField, .silentField, .listening, .nothingWrong, .shown: true
      }
    }
  }

  enum Event: Int { case shown, right, wrong }

  struct Count: Equatable {
    var shown = 0
    var right = 0
    var wrong = 0
  }

  struct Correction: Identifiable {
    let id = UUID()
    let edit: UUID
    let app: String
    let word: Suggestion.Word
  }

  private(set) var recent: [Correction] = []

  func remember(_ edit: SentenceEdit, in app: String) {
    let changes = edit.words.map { Correction(edit: edit.id, app: app, word: $0) }
    recent = Array((changes.reversed() + recent).prefix(20))
  }

  func forget(_ edit: SentenceEdit) { recent.removeAll { $0.edit == edit.id } }

  func clearRecent() { recent.removeAll() }

  nonisolated static let switchKey = KeyboardPreferences.suggestKey
  static let spellingKey = KeyboardPreferences.thaiKey
  static let englishSpellingKey = KeyboardPreferences.englishKey
  static let webEditorsKey = "labsWebEditors"
  static let countsKey = "labsSuggestionCounts"
  static let keepsWordsKey = "labsKeepsWrongWords"
  /// Enough for months of answers, and a file that still opens at once.
  static let sizeLimit = 1 << 20

  private(set) var webEditors: Bool
  private(set) var isOn: Bool
  private(set) var spellingLanguages: Set<SpellingLanguage>
  var spellingEnabled: Bool { !spellingLanguages.isEmpty }
  private(set) var counts: [String: Count]
  /// Nil until the person has decided.
  private(set) var keepsWords: Bool?
  private(set) var hasFile = false
  private(set) var hasFailed = false
  /// What Labs does right now. In memory only, and never a word of the text.
  var status = Status.off

  let file: URL
  @ObservationIgnored private let defaults: UserDefaults

  init(
    defaults: UserDefaults = .standard,
    folder: URL = .applicationSupportDirectory
      .appending(path: "dev.earthknow.TypingAssistant/Labs", directoryHint: .isDirectory)
  ) {
    self.defaults = defaults
    file = folder.appending(path: "wrong-suggestions.txt", directoryHint: .notDirectory)
    webEditors = defaults.bool(forKey: Self.webEditorsKey)
    isOn = Preferences.mode(defaults: defaults) != "Auto" && defaults.bool(forKey: Self.switchKey)
    spellingLanguages = Set(
      SpellingLanguage.allCases.filter { defaults.bool(forKey: Self.key(for: $0)) })
    keepsWords = defaults.object(forKey: Self.keepsWordsKey) as? Bool
    let saved = defaults.dictionary(forKey: Self.countsKey) as? [String: [Int]] ?? [:]
    counts = saved.compactMapValues { numbers in
      guard numbers.count == 3 else { return nil }
      return Count(shown: numbers[0], right: numbers[1], wrong: numbers[2])
    }
    refresh()
  }

  var needsEngine: Bool {
    isOn || spellingEnabled || Preferences.mode(defaults: defaults) == "Auto"
      || Preferences.appModes(defaults: defaults).values.contains(.auto)
  }

  func detection(in bundle: String?) -> DetectionMode? {
    guard Preferences.assistantEnabled(in: bundle, defaults: defaults) else { return nil }
    if Preferences.mode(in: bundle, defaults: defaults) == "Auto" { return .auto }
    guard isOn, bundle.map({ Preferences.allowsSuggestions(in: $0, defaults: defaults) }) ?? true
    else { return nil }
    return .suggest
  }

  func spellingAllowed(in bundle: String?) -> Bool {
    guard spellingEnabled, Preferences.assistantEnabled(in: bundle, defaults: defaults)
    else { return false }
    guard let bundle else { return true }
    return Preferences.appModes(defaults: defaults)[bundle] != .manual
  }

  var exceptions: LayoutExceptions { Preferences.layoutSettings(defaults: defaults).exceptions }

  func setWebEditors(_ enabled: Bool) {
    webEditors = enabled
    defaults.set(enabled, forKey: Self.webEditorsKey)
  }

  func setOn(_ enabled: Bool) {
    isOn = enabled
    defaults.set(enabled, forKey: Self.switchKey)
  }

  private static func key(for language: SpellingLanguage) -> String {
    switch language {
    case .thai: spellingKey
    case .english: englishSpellingKey
    }
  }

  func setSpelling(_ language: SpellingLanguage, enabled: Bool) {
    if enabled { spellingLanguages.insert(language) } else { spellingLanguages.remove(language) }
    defaults.set(enabled, forKey: Self.key(for: language))
  }

  func count(_ event: Event, in app: String) {
    var count = counts[app] ?? Count()
    switch event {
    case .shown: count.shown += 1
    case .right: count.right += 1
    case .wrong: count.wrong += 1
    }
    counts[app] = count
    defaults.set(
      counts.mapValues { [$0.shown, $0.right, $0.wrong] }, forKey: Self.countsKey)
  }

  func clearCounts() {
    counts = [:]
    defaults.removeObject(forKey: Self.countsKey)
  }

  // MARK: The words of wrong suggestions

  func setKeepsWords(_ keeps: Bool) {
    keepsWords = keeps
    defaults.set(keeps, forKey: Self.keepsWordsKey)
  }

  func refresh() { hasFile = ModelFileStamp(file) != nil }

  /// Adds one line, and does nothing without the yes of the person.
  func keep(_ word: Suggestion.Word, in app: String, on day: Date = Date()) {
    guard keepsWords == true else { return }
    defer { refresh() }
    do {
      try append(Self.line(word, in: app, on: day))
      hasFailed = false
    } catch {
      hasFailed = true
    }
  }

  static func line(_ word: Suggestion.Word, in app: String, on day: Date) -> String {
    let style = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
    // One line each, whatever the words hold.
    return [day.formatted(style), app, word.typed, "→", word.replacement]
      .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
      .joined(separator: "  ") + "\n"
  }

  private func append(_ line: String) throws {
    var folder = file.deletingLastPathComponent()
    try ModelFileStamp.createDirectory(folder)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try folder.setResourceValues(values)
    // Never through a link, and nobody else on this Mac may read it.
    let descriptor = open(
      file.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
      info.st_size + Int64(line.utf8.count) <= Self.sizeLimit
    else { throw CocoaError(.fileWriteUnknown) }
    try handle.write(contentsOf: Data(line.utf8))
    try handle.close()
  }

  func deleteWords() {
    do {
      if ModelFileStamp(file) != nil { try FileManager.default.removeItem(at: file) }
      hasFailed = false
    } catch {
      hasFailed = true
    }
    refresh()
  }
}
