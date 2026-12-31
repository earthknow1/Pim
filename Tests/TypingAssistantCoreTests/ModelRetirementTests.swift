import Foundation
import Testing

@testable import TypingAssistant

@Test @MainActor func retiredTextModelsStayOnDiskAndOutOfSettingsAndModelChoices() async throws {
  let root = try makeTemporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = LocalModelStore(directory: root, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
  let settings = SettingsModel(models: store)
  let packs = ["ChindaMT-4B-ANE", "ChindaMT-4B-ANE-V4"]
  let downloads = ["Qwen3.5-4B", "ChindaMT-2B", "Gemma-SEA-LION-v5-E2B"]
  #expect(LocalModel.catalog == [.chinda4])
  #expect(LocalModel.packs.allSatisfy { $0 == .gemmaANE })
  #if arch(arm64)
    if #available(macOS 15, *) { #expect(LocalModel.packs == [.gemmaANE]) }
  #endif
  #expect(LocalModel.gemmaANE.supports(.rewrite) && !LocalModel.gemmaANE.supports(.translation))
  #expect(LocalModel.chinda4.supports(.translation) && LocalModel.chinda4.supports(.rewrite))
  #expect(!LocalModel.chinda4.supports(route: .otherTranslation))
  for id in packs + downloads {
    #expect(!settings.modelOptions(forSearch: true).contains { $0.id == .model(id) })
    let file: URL
    if packs.contains(id) {
      let folder = root.appending(path: id + ".pimmodel")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      file = folder.appending(path: "weights")
    } else {
      file = root.appending(path: id + ".gguf")
    }
    try Data("old".utf8).write(to: file)
    #expect(settings.libraryModel(id) == nil)
    #expect(!settings.modelOptions().contains { $0.id == .model(id) })
    #expect(!settings.modelOptions(forSearch: true).contains { $0.id == .model(id) })
    for route in ModelRoute.allCases {
      #expect(!store.choices(for: route, selectedID: id).contains { $0.id == id })
    }
    await store.removeUnused(
      trash: { _ in Issue.record("Unexpected cleanup") }, isSelected: { _ in false })
    #expect(try Data(contentsOf: file) == Data("old".utf8))
  }
  #expect(settings.installedModels.isEmpty)
  #expect(
    settings.modelOptions().map(\.id)
      == ([LocalModel.chinda4] + LocalModel.packs).map {
        SettingsItem.ID.model($0.id)
      })
}

@Test @MainActor func retiredModelDefaultsResolveToAppleWithoutChangingOtherChoices() throws {
  let name = TestSettings.suite("PimTests.retiredPacks")
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let store = LocalModelStore(directory: URL.temporaryDirectory.appending(path: name))
  #expect(Preferences.modelMode(defaults: defaults) == .apple)
  defaults.set("ChindaMT-4B-ANE", forKey: ModelTask.rewrite.key)
  defaults.set("ChindaMT-4B-ANE-V4", forKey: "aiModel.translation")
  defaults.set("Qwen3.5-4B", forKey: "aiModel.translation.other")
  defaults.set("Gemma-SEA-LION-v5-E2B", forKey: "aiModel.rewrite.en")
  Preferences.setModelID(LocalModel.chinda4.id, for: .englishToThai, defaults: defaults)
  for prefs in [defaults, try #require(UserDefaults(suiteName: name))] {
    #expect(Preferences.modelMode(defaults: prefs) == .custom)
    #expect(Preferences.taskModel(.rewrite, defaults: prefs) == LocalModel.appleID)
    #expect(store.selectedID(for: .rewriteThai, defaults: prefs) == LocalModel.appleID)
    #expect(store.selectedID(for: .rewriteEnglish, defaults: prefs) == LocalModel.appleID)
    #expect(store.selectedID(for: .otherTranslation, defaults: prefs) == LocalModel.appleID)
    #expect(store.selectedID(for: .thaiToEnglish, defaults: prefs) == LocalModel.appleID)
    #expect(store.selectedID(for: .englishToThai, defaults: prefs) == LocalModel.chinda4.id)
  }
}
