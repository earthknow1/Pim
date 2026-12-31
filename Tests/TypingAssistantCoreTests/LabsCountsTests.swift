import AppKit
import Foundation
import SwiftUI
import Testing

@testable import TypingAssistant

@Suite @MainActor final class LabsCountsTests {
  private let suite = TestSettings.suite("LabsCountsTests")
  private let defaults: UserDefaults
  private let folder: URL

  init() {
    defaults = UserDefaults(suiteName: suite)!
    folder = FileManager.default.temporaryDirectory.appending(
      path: "LabsCountsTests-\(UUID())", directoryHint: .isDirectory)
  }

  deinit {
    UserDefaults.standard.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: folder)
  }

  private func makeRecord() -> LabsRecord {
    LabsRecord(defaults: defaults, folder: folder)
  }

  private func labsItem(_ id: SettingsItem.ID, in record: LabsRecord) throws -> SettingsItem {
    let model = SettingsModel(labs: record)
    return try #require(model.labsGroups.flatMap(\.items).first { $0.id == id })
  }

  @Test func emptyCountsUseConciseCopyInBothLanguages() throws {
    let restore = preserveDefaults(["appLanguage"])
    defer { restore() }
    let record = makeRecord()
    let summary = LabsCountsSummary(counts: record.counts)
    #expect(summary.isEmpty)
    #expect(summary.appCount == 0)
    #expect(summary.rows.isEmpty)
    #expect(summary.totals == LabsRecord.Count(shown: 0, right: 0, wrong: 0))

    for language in [AppLanguage.thai, .english] {
      Preferences.setLanguage(language)
      let detail = try #require(try labsItem(.labsCounts, in: record).detail)
      #expect(detail == summary.rowSummary)
      #expect(detail == (language == .thai ? "ยังไม่เคยแสดง" : "Nothing shown yet."))
      #expect(!detail.contains("\n"))
    }
  }

  @Test func sortingPrioritizesMostWrongWithDeterministicTieBreaks() {
    let input: [String: LabsRecord.Count] = [
      "Synthetic App 10": .init(shown: 6, right: 2, wrong: 1),
      "Synthetic App 2": .init(shown: 6, right: 2, wrong: 1),
      "Synthetic Higher Right": .init(shown: 6, right: 4, wrong: 1),
      "Synthetic Higher Shown": .init(shown: 12, right: 0, wrong: 1),
      "Synthetic Most Wrong": .init(shown: 3, right: 0, wrong: 5),
      "Synthetic Clean Busy": .init(shown: 50, right: 40, wrong: 0),
      "alpha": .init(shown: 4, right: 1, wrong: 2),
      "Alpha": .init(shown: 4, right: 1, wrong: 2),
    ]

    let summary = LabsCountsSummary(counts: input)
    #expect(
      summary.rows.map(\.app) == [
        "Synthetic Most Wrong",
        "Alpha",
        "alpha",
        "Synthetic Higher Shown",
        "Synthetic Higher Right",
        "Synthetic App 2",
        "Synthetic App 10",
        "Synthetic Clean Busy",
      ])
    #expect(summary.totals == .init(shown: 91, right: 50, wrong: 13))

    let reversed = LabsCountsSummary(counts: Dictionary(uniqueKeysWithValues: input.reversed()))
    #expect(reversed.rows == summary.rows)
  }

  @Test func eightyFiveSyntheticAppsStayCompactInRowAndBoundedOffscreen() throws {
    let restore = preserveDefaults(["appLanguage"])
    defer { restore() }
    let emptyRecord = makeRecord()
    let record = makeRecord()

    var expectedShown = 0
    var expectedRight = 0
    var expectedWrong = 0

    for index in 1...85 {
      let name: String
      switch index {
      case 1:
        name = "Synthetic Long Workspace Name With Extra Context For Middle Truncation Check 01"
      case 2:
        name = "แอปจำลองชื่อยาวพิเศษสำหรับตรวจสอบการตัดคำและการแสดงผลสองบรรทัดในป๊อปโอเวอร์ 02"
      default:
        name = String(format: "Synthetic App %02d", index)
      }
      let shown = (index % 7) + 1
      let right = index % 4
      let wrong = index == 1 ? 14 : (index % 5)
      for _ in 0..<shown { record.count(.shown, in: name) }
      for _ in 0..<right { record.count(.right, in: name) }
      for _ in 0..<wrong { record.count(.wrong, in: name) }
      expectedShown += shown
      expectedRight += right
      expectedWrong += wrong
    }

    let summary = LabsCountsSummary(counts: record.counts)
    #expect(summary.appCount == 85)
    #expect(
      summary.totals
        == LabsRecord.Count(shown: expectedShown, right: expectedRight, wrong: expectedWrong))
    #expect(
      summary.rows.first?.app
        == "Synthetic Long Workspace Name With Extra Context For Middle Truncation Check 01")
    #expect(summary.rows.first?.count.wrong == 14)

    for language in [AppLanguage.thai, .english] {
      Preferences.setLanguage(language)
      let detail = try #require(try labsItem(.labsCounts, in: record).detail)
      #expect(!detail.contains("\n"))
      #expect(!detail.contains("Synthetic App"))
      #expect(!detail.contains("Synthetic Long Workspace"))

      let wrongToken = language == .thai ? "ผิด" : "wrong"
      let rightToken = language == .thai ? "ถูก" : "right"
      let shownToken = language == .thai ? "แสดง" : "shown"
      let wrongRange = try #require(detail.range(of: wrongToken))
      let rightRange = try #require(detail.range(of: rightToken))
      let shownRange = try #require(detail.range(of: shownToken))
      #expect(wrongRange.lowerBound < rightRange.lowerBound)
      #expect(rightRange.lowerBound < shownRange.lowerBound)

      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let populated = NSHostingView(rootView: LabsCountsView(labs: record))
        populated.appearance = NSAppearance(named: appearance)
        let populatedSize = populated.fittingSize
        populated.frame.size = populatedSize
        populated.layoutSubtreeIfNeeded()

        let empty = NSHostingView(rootView: LabsCountsView(labs: emptyRecord))
        empty.appearance = NSAppearance(named: appearance)
        let emptySize = empty.fittingSize
        empty.frame.size = emptySize
        empty.layoutSubtreeIfNeeded()

        let confirming = NSHostingView(
          rootView: LabsCountsView(labs: record, confirmingClear: true))
        confirming.appearance = NSAppearance(named: appearance)
        let confirmingSize = confirming.fittingSize
        confirming.frame.size = confirmingSize
        confirming.layoutSubtreeIfNeeded()

        let expectedWidth = SettingsStyle.Counts.width
        #expect(abs(populatedSize.width - expectedWidth) <= 1)
        #expect(abs(emptySize.width - expectedWidth) <= 1)
        #expect(abs(confirmingSize.width - expectedWidth) <= 1)

        #expect(populatedSize.height > emptySize.height)
        #expect(populatedSize.height < SettingsStyle.contentMinHeight)
        #expect(confirmingSize.height >= populatedSize.height)
        #expect(confirmingSize.height < SettingsStyle.contentMinHeight)
        #expect(emptySize.height > 0)
      }
    }
  }

  @Test func clearingCountsResetsSingleModelAndPreservesWrongWordConsent() throws {
    let restore = preserveDefaults(["appLanguage"])
    defer { restore() }
    let record = makeRecord()
    record.setKeepsWords(true)
    record.count(.shown, in: "Synthetic Editor A")
    record.count(.wrong, in: "Synthetic Editor A")
    record.count(.shown, in: "Synthetic Editor B")
    record.count(.right, in: "Synthetic Editor B")

    #expect(LabsCountsSummary(counts: record.counts).appCount == 2)

    record.clearCounts()
    #expect(record.counts.isEmpty)
    #expect(record.keepsWords == true)
    #expect(defaults.object(forKey: LabsRecord.countsKey) == nil)
    #expect(makeRecord().counts.isEmpty)

    for language in [AppLanguage.thai, .english] {
      Preferences.setLanguage(language)
      let detail = try #require(try labsItem(.labsCounts, in: record).detail)
      #expect(detail == (language == .thai ? "ยังไม่เคยแสดง" : "Nothing shown yet."))
    }
  }

  @Test func webOptInRemovesThaiOnlyWording() throws {
    let restore = preserveDefaults(["appLanguage"])
    defer { restore() }
    let record = makeRecord()

    for language in [AppLanguage.thai, .english] {
      Preferences.setLanguage(language)
      let webItem = try labsItem(.labsWebEditors, in: record)
      let webDetail = try #require(webItem.detail)
      #expect(!webDetail.contains("ไทย"))
      #expect(!webDetail.localizedCaseInsensitiveContains("Thai"))
      #expect(webDetail.contains(language == .thai ? "ตรวจคำสะกด" : "spelling"))
    }
  }
}
