import AppKit
import Foundation
import SwiftUI
import Testing
import TypingAssistantCore

@testable import TypingAssistant

@MainActor private final class FakeKeyboardSources: KeyboardSourceSystem {
  var selected: String? = KeyboardLayout.english.rawValue
  var isEnabled = false
  var isRegistered = false
  var stopContinuation: CheckedContinuation<Void, Never>?
  var holdStop = false

  func menuStatus() async -> Keyboard.InputMenuStatus { isEnabled ? .enabled : .disabled }

  func register(_ app: URL) throws {
    isRegistered = true
  }

  func enable() throws {
    isEnabled = true
  }

  func selectAlternative(preferred: String?) throws {
    selected = preferred ?? KeyboardLayout.english.rawValue
  }

  func disable() throws {
    isEnabled = false
  }

  func stop(_ app: URL) async throws {
    if holdStop {
      await withCheckedContinuation { stopContinuation = $0 }
    }
  }
}

@Suite @MainActor final class KeyboardLabRowTests {
  private let suite = TestSettings.suite("KeyboardLabRowTests")
  private let defaults: UserDefaults
  private let folder: URL

  init() {
    defaults = UserDefaults(suiteName: suite)!
    folder = FileManager.default.temporaryDirectory.appending(
      path: "KeyboardLabRowTests-\(UUID())", directoryHint: .isDirectory)
  }

  deinit {
    UserDefaults.standard.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: folder)
  }

  private func makeLab(
    sources: FakeKeyboardSources = FakeKeyboardSources(), payloadExists: Bool = false
  ) throws -> (KeyboardLab, FakeKeyboardSources) {
    let payload = folder.appending(path: "Pim Keyboard.app")
    if payloadExists {
      let contents = payload.appending(path: "Contents")
      try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
      let plist: NSDictionary = [
        "CFBundleVersion": "1",
        "TACommitHash": "test",
        "CFBundleShortVersionString": "1.0",
      ]
      plist.write(to: contents.appending(path: "Info.plist"), atomically: true)
    }
    let installation = KeyboardInstallation(
      payload: payload,
      folder: folder.appending(path: "Input Methods"),
      storage: folder.appending(path: "Support"),
      verify: { _ in }
    )
    return (
      KeyboardLab(sources: sources, installation: installation, restore: .init(defaults)), sources
    )
  }

  private func makeModel(lab: KeyboardLab) -> SettingsModel {
    SettingsModel(
      labs: LabsRecord(defaults: defaults, folder: folder.appending(path: "Labs")),
      keyboardLab: lab)
  }

  @Test func pimKeyboardRowAppearsAtTopOfLabsWithTightLocalizedCopy() throws {
    let restore = preserveDefaults(["appLanguage"])
    defer { restore() }
    let (lab, sources) = try makeLab()
    let model = makeModel(lab: lab)

    for language in [AppLanguage.thai, .english] {
      Preferences.setLanguage(language)
      let groups = model.groups(for: .labs)
      let firstGroup = try #require(groups.first)
      let item = try #require(firstGroup.items.first)

      #expect(firstGroup.title == (language == .thai ? "แป้นพิมพ์" : "Keyboard"))
      #expect(item.id == .labsPimKeyboard)
      #expect(item.id.rowID == "row.labs.pimKeyboard")
      #expect(item.id.systemSymbol == "keyboard")
      #expect(item.title == "Pim Keyboard")

      let detail = try #require(item.detail)
      #expect(!detail.contains("⌥⇧Space"))
      #expect(detail.contains(language == .thai ? "เมนูภาษา" : "Input menu"))
      #expect(item.help.contains(language == .thai ? "แป้นเดิม" : "regular keyboard"))
      sources.isEnabled = true
      lab.refresh()
      let active = try #require(model.labsGroups.first?.items.first?.detail)
      #expect(active.contains("Pim Keyboard") && active.contains("⌥⇧Space"))
      #expect(active.contains(language == .thai ? "อนุญาต" : "Allow"))
      sources.isEnabled = false
      lab.refresh()
    }
  }

  @Test func searchFindsPimKeyboardInBothLanguages() throws {
    let restore = preserveDefaults(["appLanguage"])
    defer { restore() }
    let (lab, _) = try makeLab()
    let model = makeModel(lab: lab)

    let queries = [
      "Pim Keyboard",
      "แป้นพิมพ์ Pim",
      "คีย์บอร์ด Pim",
      "เมนูภาษา",
      "input menu",
      "Option-Shift-Space",
      "Option Shift Space",
    ]

    for language in [AppLanguage.thai, .english] {
      Preferences.setLanguage(language)
      for query in queries {
        model.select(.general)
        model.query = query
        model.submitSearch()
        #expect(model.pane == .labs, "\(language) \(query)")
        #expect(model.reveal == .labsPimKeyboard, "\(language) \(query)")
      }
    }
  }

  @Test func refreshSystemAndRestoreNavigationKeepKeyboardLabInSync() throws {
    let (lab, sources) = try makeLab()
    let model = makeModel(lab: lab)
    #expect(!model.keyboardLab.isEnabled)

    sources.isEnabled = true
    model.refreshSystem()
    #expect(model.keyboardLab.isEnabled)

    sources.isEnabled = false
    model.refreshSystem()
    #expect(!model.keyboardLab.isEnabled)

    let (otherLab, _) = try makeLab()
    let rebuilt = makeModel(lab: otherLab)
    rebuilt.restoreNavigation(from: model)
    #expect(rebuilt.keyboardLab === model.keyboardLab)
  }

  @Test func pimKeyboardRowShowsLocalizedFailureOnlyWhenPresent() async throws {
    let restore = preserveDefaults(["appLanguage"])
    defer { restore() }
    let (lab, sources) = try makeLab(payloadExists: false)
    let model = makeModel(lab: lab)
    #expect(model.keyboardLab.errorMessage == nil)

    func rowHeight() throws -> CGFloat {
      let item = try #require(model.groups(for: .labs).first?.items.first)
      let host = NSHostingView(rootView: SettingsView(model: model, window: nil).row(item))
      host.frame = NSRect(x: 0, y: 0, width: SettingsStyle.pageWidth, height: 200)
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }

    Preferences.setLanguage(.english)
    let cleanHeight = try rowHeight()
    #expect(cleanHeight > 0)

    model.keyboardLab.setEnabled(true)
    await model.keyboardLab.operation?.value

    let englishError = try #require(model.keyboardLab.errorMessage)
    #expect(!englishError.isEmpty)
    let errorHeight = try rowHeight()
    #expect(errorHeight > cleanHeight)

    Preferences.setLanguage(.thai)
    let thaiError = try #require(model.keyboardLab.errorMessage)
    #expect(!thaiError.isEmpty && thaiError != englishError)

    sources.isEnabled = true
    model.refreshSystem()
    #expect(model.keyboardLab.errorMessage == nil)
  }

  @Test func busyStateTracksInFlightKeyboardChange() async throws {
    let (lab, sources) = try makeLab(payloadExists: true)
    let model = makeModel(lab: lab)
    model.keyboardLab.setEnabled(true)
    await model.keyboardLab.operation?.value
    #expect(model.keyboardLab.isEnabled && !model.keyboardLab.isBusy)

    sources.holdStop = true
    model.keyboardLab.setEnabled(false)
    #expect(model.keyboardLab.isBusy)

    for _ in 0..<20 where sources.stopContinuation == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    let continuation = try #require(sources.stopContinuation)
    continuation.resume()
    await model.keyboardLab.operation?.value
    #expect(!model.keyboardLab.isBusy && !model.keyboardLab.isEnabled)
  }
}
