import Foundation

/// Settings of its own for a test, kept in a folder that goes away with the test run.
///
/// Open the suite with `UserDefaults(suiteName:)`, as often as the test starts the app again.
/// A suite with a plain name is a file in ~/Library/Preferences instead, and macOS leaves an empty
/// one there even after `removePersistentDomain`. scripts/check-ui.swift refuses such a name.
enum TestSettings {
  private static let folder: URL = {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "pim-test-settings-\(getpid())", directoryHint: .isDirectory)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    atexit { try? FileManager.default.removeItem(at: TestSettings.folder) }
    return folder
  }()

  /// A new name each time. macOS takes a path in place of a name and keeps the file there.
  static func suite(_ purpose: String) -> String {
    folder.appending(path: "\(purpose).\(UUID())", directoryHint: .notDirectory).path
  }
}
