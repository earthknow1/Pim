import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

/// What Labs writes down: numbers, and two words after a clear yes.
@Suite @MainActor final class LabsRecordTests {
  private let suite = TestSettings.suite("LabsRecordTests")
  private let defaults: UserDefaults
  private let folder: URL
  private let word = Suggestion.Word(typed: "ทำำะรืเ", replacement: "meeting")

  init() {
    defaults = UserDefaults(suiteName: suite)!
    folder = FileManager.default.temporaryDirectory.appending(
      path: "LabsRecordTests-\(UUID())", directoryHint: .isDirectory)
  }
  deinit {
    UserDefaults.standard.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: folder)
  }

  private func record() -> LabsRecord { LabsRecord(defaults: defaults, folder: folder) }
  private func mode(_ url: URL) throws -> Int {
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
    return (mode as? Int ?? 0) & 0o777
  }

  @Test func legacyModesNeverOptIntoReadingAndAutoWinsConflicts() {
    defaults.set("Suggest", forKey: "layoutMode")
    #expect(!record().isOn)
    record().setOn(true)
    #expect(record().isOn)
    Preferences.setAutoMode(true, defaults: defaults)
    #expect(!record().isOn)
  }

  @Test func spellingIsItsOwnChoiceAndNeedsTheEngine() {
    #expect(!record().spellingEnabled && !record().needsEngine)
    record().setSpelling(.thai, enabled: true)
    let next = record()
    #expect(next.spellingEnabled && next.needsEngine)
    #expect(!next.isOn && next.detection(in: nil) == nil)
    Preferences.setAutoMode(true, defaults: defaults)
    #expect(record().spellingEnabled)
    Preferences.setAutoMode(false, defaults: defaults)
    next.setSpelling(.thai, enabled: false)
    #expect(!record().spellingEnabled && !record().needsEngine)
  }

  @Test func eachSpellingLanguageIsItsOwnChoice() {
    defaults.set(true, forKey: "labsThaiSpelling")
    #expect(record().spellingLanguages == [.thai])
    record().setSpelling(.english, enabled: true)
    #expect(record().spellingLanguages == [.thai, .english])
    #expect(defaults.bool(forKey: "labsEnglishSpelling"))
    record().setSpelling(.thai, enabled: false)
    let next = record()
    #expect(next.spellingLanguages == [.english] && next.spellingEnabled && next.needsEngine)
    #expect(next.spellingAllowed(in: "test.editor") && !next.isOn)
    next.setSpelling(.english, enabled: false)
    #expect(next.spellingLanguages.isEmpty && !next.spellingEnabled)
    #expect(!record().spellingEnabled && !record().needsEngine)
  }

  @Test func suggestionsRespectExplicitAppModes() {
    let app = "test.editor"
    for mode in [AppMode.auto, .manual, .inherited] {
      Preferences.setAppMode(mode, for: app, defaults: defaults)
      #expect(Preferences.allowsSuggestions(in: app, defaults: defaults) == (mode == .inherited))
    }
  }

  @Test func spellingHonorsManualAndDisabledAppsButWorksWithAuto() {
    let app = "test.editor"
    let record = record()
    #expect(!record.spellingAllowed(in: app))
    record.setSpelling(.thai, enabled: true)
    #expect(record.spellingAllowed(in: app) && record.detection(in: app) == nil)
    Preferences.setAppMode(.manual, for: app, defaults: defaults)
    #expect(!record.spellingAllowed(in: app))
    Preferences.setAppMode(.auto, for: app, defaults: defaults)
    #expect(record.spellingAllowed(in: app) && record.detection(in: app) == .auto)
    Preferences.setAssistantEnabled(false, for: app, defaults: defaults)
    #expect(!record.spellingAllowed(in: app))
  }

  @Test func labsIsOffAndEmptyUntilSomebodyDecides() {
    let record = record()
    #expect(!record.isOn && record.keepsWords == nil && record.counts.isEmpty && !record.hasFile)
    record.keep(word, in: "TextEdit")
    #expect(!record.hasFile && !record.hasFailed)
    record.setKeepsWords(false)
    record.keep(word, in: "TextEdit")
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    // The decisions last, and so do the numbers.
    record.setOn(true)
    record.count(.shown, in: "TextEdit")
    record.count(.shown, in: "TextEdit")
    record.count(.wrong, in: "TextEdit")
    let next = self.record()
    #expect(next.isOn && next.keepsWords == false)
    #expect(next.counts == ["TextEdit": .init(shown: 2, wrong: 1)])
    next.clearCounts()
    #expect(self.record().counts.isEmpty && defaults.object(forKey: LabsRecord.countsKey) == nil)
  }

  @Test func theFileHoldsOneLineForEachWrongWordAndIsForThisPersonOnly() throws {
    let record = record()
    record.setKeepsWords(true)
    let day = Date(timeIntervalSince1970: 1_798_156_800)
    record.keep(word, in: "TextEdit", on: day)
    record.keep(.init(typed: "gik\nl;y", replacement: "เรา\tสวั"), in: "My\nApp", on: day)
    let text = try String(contentsOf: record.file, encoding: .utf8)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    #expect(lines.count == 3 && lines[2].isEmpty)
    #expect(lines[0].hasSuffix("  TextEdit  ทำำะรืเ  →  meeting"))
    #expect(lines[1].hasSuffix("  My App  gik l;y  →  เรา สวั"))
    #expect(lines[0].prefix(8) == "2026-12-")
    #expect(try mode(record.file) == 0o600 && mode(folder) == 0o700)
    let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
    // Deleted means gone, and not moved somewhere else.
    #expect(record.hasFile)
    record.deleteWords()
    #expect(!record.hasFile && !record.hasFailed)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    // Somebody who changes the answer keeps nothing from then on.
    record.setKeepsWords(false)
    record.keep(word, in: "TextEdit")
    #expect(!record.hasFile)
  }

  @Test func theFileIsNeverWrittenThroughALinkOrWithoutEnd() throws {
    let files = FileManager.default
    let record = record()
    record.setKeepsWords(true)
    record.keep(word, in: "TextEdit")
    record.deleteWords()
    let other = folder.appending(path: "somebody-elses.txt")
    try Data("mine".utf8).write(to: other)
    try files.createSymbolicLink(at: record.file, withDestinationURL: other)
    record.keep(word, in: "TextEdit")
    #expect(record.hasFailed)
    try files.removeItem(at: record.file)
    try files.linkItem(at: other, to: record.file)
    record.keep(word, in: "TextEdit")
    #expect(record.hasFailed && files.contents(atPath: other.path) == Data("mine".utf8))
    try files.removeItem(at: record.file)
    try Data(count: LabsRecord.sizeLimit - 10).write(to: record.file)
    record.keep(word, in: "TextEdit")
    #expect(record.hasFailed)
    #expect(files.contents(atPath: record.file.path)?.count == LabsRecord.sizeLimit - 10)
    record.deleteWords()
    #expect(!record.hasFailed && !record.hasFile)
  }
}
