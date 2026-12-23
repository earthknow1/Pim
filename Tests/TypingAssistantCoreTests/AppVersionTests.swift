import AppKit
import Testing

@testable import TypingAssistant

@Test(arguments: ["46dc1a7", "46dc1a7-dirty.3f9a1c2"])
func versionShowsOnlyTheReleaseNumber(source: String) {
  #expect(
    AppVersion.display(info: [
      "CFBundleShortVersionString": "0.3.0", "CFBundleVersion": "46", "TACommitHash": source,
    ]) == "0.3.0")
}

@Test func versionCanBeReadWithoutBuildMetadata() {
  #expect(AppVersion.display(info: ["CFBundleShortVersionString": "1.2.3"]) == "1.2.3")
}

@Test func versionWithoutReleaseMetadataIsDev() {
  #expect(AppVersion.display(info: [:]) == "dev")
  #expect(
    AppVersion.display(info: ["CFBundleShortVersionString": "", "TACommitHash": "46dc1a7"]) == "dev"
  )
}

@Test @MainActor func versionCopiesReleaseAndBuild() {
  let pasteboard = NSPasteboard.withUniqueName()
  defer { pasteboard.releaseGlobally() }
  AppVersion.copy(
    info: [
      "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42",
      "TACommitHash": "46dc1a7-dirty.3f9a1c2",
    ], to: pasteboard)
  #expect(pasteboard.string(forType: .string) == "Pim 1.2.3 (Build 42)")
  AppVersion.copy(
    info: ["CFBundleShortVersionString": "1.2.3", "TACommitHash": "46dc1a7"], to: pasteboard)
  #expect(pasteboard.string(forType: .string) == "Pim 1.2.3")
}
