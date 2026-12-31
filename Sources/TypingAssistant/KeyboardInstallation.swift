import Foundation
import TypingAssistantCore

struct KeyboardInstallation: Sendable {
  let payload: URL
  let folder: URL
  let storage: URL
  let verify: @Sendable (URL) throws -> Void

  var installed: URL { folder.appending(path: "Pim Keyboard.app") }
  var disabled: URL { storage.appending(path: "Pim Keyboard.archived") }

  @MainActor var isInstalled: Bool {
    guard (try? directory(folder)) == true, (try? directory(installed)) == true else {
      return false
    }
    let info = NSDictionary(contentsOf: installed.appending(path: "Contents/Info.plist"))
    return info?["CFBundleIdentifier"] as? String == Keyboard.pimInputSourceID
  }

  @MainActor static func current() -> Self {
    let library = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library")
    let id = Keyboard.pimInputSourceID
    let team = BundledHelper.team
    return Self(
      payload: Bundle.main.bundleURL.appending(path: "Contents/Helpers/Pim Keyboard.app"),
      folder: library.appending(path: "Input Methods"),
      storage: library.appending(path: "Application Support/Pim Keyboard")
    ) { url in
      guard let team, !team.isEmpty else { throw KeyboardLabError.signature }
      do { try BundledHelper.check(url, identifier: id, team: team) } catch {
        throw KeyboardLabError.signature
      }
    }
  }

  private func directory(_ url: URL) throws -> Bool {
    let manager = FileManager.default
    if (try? manager.destinationOfSymbolicLink(atPath: url.path)) != nil {
      throw KeyboardLabError.signature
    }
    var isDirectory: ObjCBool = false
    guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
    guard isDirectory.boolValue else { throw KeyboardLabError.signature }
    return true
  }

  private func prepare(_ directoryURL: URL) throws {
    if try !directory(directoryURL) {
      try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }
  }

  private func identity(_ app: URL) throws -> String {
    guard try directory(app) else { throw KeyboardLabError.signature }
    try verify(app)
    guard let plist = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")),
      let build = plist["CFBundleVersion"] as? String,
      let commit = plist["TACommitHash"] as? String,
      let version = plist["CFBundleShortVersionString"] as? String
    else { throw KeyboardLabError.signature }
    return [version, build, commit].joined(separator: "/")
  }

  @discardableResult private func archive(_ source: URL) throws -> URL {
    let archives = storage.appending(path: "Archive")
    try prepare(archives)
    let destination = archives.appending(path: "Pim Keyboard \(UUID()).archived")
    try FileManager.default.moveItem(at: source, to: destination)
    return destination
  }

  func validateInstalled() async throws {
    guard try directory(folder), try directory(installed) else { return }
    _ = try identity(installed)
  }

  // Stage and verify outside Input Methods. Reuse the same signed copy across toggles.
  func install() async throws -> Bool {
    let manager = FileManager.default
    let wanted = try identity(payload)
    try prepare(folder)
    try prepare(storage)
    let exists = try directory(installed)
    if exists, try identity(installed) == wanted { return false }
    if try directory(disabled), try identity(disabled) != wanted { try archive(disabled) }
    if try !directory(disabled) {
      let stage = storage.appending(path: "Staging-\(UUID()).archived")
      do {
        try manager.copyItem(at: payload, to: stage)
        guard try identity(stage) == wanted else { throw KeyboardLabError.signature }
        try manager.moveItem(at: stage, to: disabled)
      } catch {
        if manager.fileExists(atPath: stage.path) { _ = try? archive(stage) }
        throw error
      }
    }
    let prior = exists ? try archive(installed) : nil
    do {
      try manager.moveItem(at: disabled, to: installed)
      return true
    } catch {
      if let prior, !manager.fileExists(atPath: installed.path) {
        try manager.moveItem(at: prior, to: installed)
      }
      throw error
    }
  }

  @discardableResult func remove() async throws -> String? {
    guard try directory(folder), try directory(installed) else { return nil }
    let version = try identity(installed)
    try prepare(storage)
    if try directory(disabled) {
      _ = try identity(disabled)
      try archive(disabled)
    }
    try FileManager.default.moveItem(at: installed, to: disabled)
    return version
  }

  func restoreArchivedCopy(_ version: String) async throws {
    guard try directory(storage), try directory(folder), try !directory(installed),
      try identity(disabled) == version
    else { throw KeyboardLabError.remove }
    try FileManager.default.moveItem(at: disabled, to: installed)
  }
}
