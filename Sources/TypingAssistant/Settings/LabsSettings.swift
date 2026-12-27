import AppKit
import SwiftUI
import TypingAssistantCore

extension LabsRecord.Status {
  /// What the person can do about it, where there is something to do. Never a word of the text.
  @MainActor var text: String {
    switch self {
    case .off: Localized("ปิดอยู่", "Off").s
    case .loading: Localized("กำลังเปิด", "Starting").s
    case .noEngine:
      Localized(
        "เปิดไม่ได้ เพราะข้อมูลของตัวตรวจเสียหาย ติดตั้ง Pim ใหม่",
        "Can’t start because the engine’s data is damaged. Install Pim again."
      ).s
    case .noLayouts:
      Localized(
        "ต้องเปิดแป้น ABC และแป้นไทยในการตั้งค่าคีย์บอร์ดของ macOS ก่อน",
        "Turn on both the ABC and the Thai keyboard in the macOS keyboard settings first."
      ).s
    case .waiting: Localized("รอช่องพิมพ์", "Waiting for a text field").s
    case .closedField:
      Localized(
        "ช่องล่าสุดไม่ใช่ช่องที่ใช้ได้ Pim ไม่ได้อ่านช่องนั้น",
        "Pim does not read the last field. It isn’t one that Labs works in."
      ).s
    case .silentField:
      Localized(
        "แอปล่าสุดยังไม่ตอบ คลิกในช่องพิมพ์อีกครั้ง",
        "The last app didn’t answer. Click in the text field again."
      ).s
    case .listening: Localized("พร้อมในช่องล่าสุด", "Ready in the last field").s
    case .nothingWrong:
      Localized("ตรวจประโยคล่าสุดแล้ว ไม่พบคำที่ผิดแป้น", "Checked the last sentence and found nothing.").s
    case .shown: Localized("พบคำที่น่าจะผิดแป้นและแสดงให้ดูแล้ว", "Found a word and showed it.").s
    }
  }
}

extension SettingsModel {
  var labsGroups: [Group] {
    [
      (
        Localized("แสดงคำข้างประโยค", "Words beside the sentence").s,
        [
          .init(
            id: .labsStatus, title: Localized("ตอนนี้", "Right now").s, detail: labs.status.text),
          .init(
            id: .labsWebEditors,
            title: Localized("ทดลองใช้ในช่องพิมพ์บนเว็บและ Electron", "Try web and Electron editors").s,
            detail: Localized(
              "ให้ Auto และ Suggest อ่านช่องที่รองรับขณะพิมพ์ ถ้าแก้ข้อความไม่ได้ Suggest จะแสดงคำแนะนำอย่างเดียว",
              "Allow Auto and Suggest to read supported editors as you type. If Pim can’t edit, Suggest only shows suggestions."
            ).s),
        ]
      ),
      (
        Localized("ประวัติการแก้คำ", "Correction history").s,
        [
          .init(
            id: .labsCorrections, title: Localized("คำที่แก้ล่าสุด", "Recent corrections").s,
            detail: labs.recent.isEmpty
              ? Localized("ยังไม่มีคำที่แก้ในรอบนี้", "No corrections this session.").s
              : Localized(
                "แสดง 20 คำล่าสุดจาก Auto และ Suggest จนกว่าจะปิด Pim กดที่คำเพื่อแก้ไขสำเนาหรือเพิ่มคำยกเว้น",
                "Up to 20 words from Auto and Suggest until you quit Pim. Select a word to edit a copy or add an exception."
              ).s,
            keywords: ["history", "ประวัติ", "corrected"])
        ]
      ),
      (
        Localized("คำตอบของคุณ", "Your answers").s,
        [
          .init(
            id: .labsCounts, title: Localized("จำนวนครั้ง", "Counts").s, detail: labsCountsText,
            help: Localized(
              "เก็บเฉพาะตัวเลขแยกตามแอป ไม่เก็บข้อความ",
              "Only numbers for each app, never text."
            ).s),
          .init(
            id: .labsKeepsWords,
            title: Localized("เก็บคำที่ตอบว่าผิด", "Keep the words of wrong suggestions").s,
            detail: Localized(
              "เมื่อกด Wrong Pim จะเก็บคำที่พิมพ์กับคำที่เสนอไว้ในไฟล์บนเครื่องนี้ ไม่ส่งออกไปไหน",
              "When you press Wrong, Pim adds the typed word and the suggested one to a file on this Mac. It is never sent anywhere."
            ).s),
          .init(
            id: .labsFile, title: Localized("ไฟล์คำที่ตอบว่าผิด", "File of wrong suggestions").s,
            detail: labs.hasFailed
              ? Localized("เขียนหรือลบไฟล์ไม่สำเร็จ", "Couldn’t write or delete the file.").s
              : labs.hasFile
                ? Localized("มีคำที่เก็บไว้", "Holds the words you kept.").s
                : Localized("ยังไม่มีไฟล์", "No file yet.").s),
        ]
      ),
    ]
  }

  private var labsCountsText: String {
    guard !labs.counts.isEmpty else {
      return Localized("ยังไม่เคยแสดง", "Nothing shown yet.").s
    }
    return labs.counts.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
      .map { app, count in
        Localized(
          "\(app): แสดง \(count.shown) ถูก \(count.right) ผิด \(count.wrong)",
          "\(app): \(count.shown) shown, \(count.right) right, \(count.wrong) wrong"
        ).s
      }
      .joined(separator: "\n")
  }
}

extension SettingsView {
  @ViewBuilder func labsControl(_ item: SettingsItem) -> some View {
    switch item.id {
    case .labsWebEditors:
      toggle(item, "labs.webEditors", model.labs.webEditors) { enabled in
        model.labs.setWebEditors(enabled)
        model.onModeChange()
      }
    case .labsCorrections:
      Button(Localized("ล้างประวัติ", "Clear history").s, action: model.labs.clearRecent)
        .disabled(model.labs.recent.isEmpty)
        .accessibilityIdentifier("labs.clearCorrections")
    case .labsCounts:
      Button(Localized("ล้าง", "Clear").s, action: model.labs.clearCounts)
        .disabled(model.labs.counts.isEmpty)
        .help(item.help)
        .accessibilityIdentifier("labs.clearCounts")
    case .labsKeepsWords:
      toggle(item, "labs.keepsWords", model.labs.keepsWords == true, model.labs.setKeepsWords)
    case .labsFile:
      Button(Localized("เปิด", "Open").s) { NSWorkspace.shared.open(model.labs.file) }
        .disabled(!model.labs.hasFile)
        .accessibilityIdentifier("labs.openFile")
      Button(Localized("ลบ…", "Delete…").s) {
        pendingConfirmation = Confirmation(
          title: Localized("ลบไฟล์คำที่ตอบว่าผิดใช่ไหม", "Delete the file of wrong suggestions?").s,
          message: Localized(
            "คำที่เก็บไว้ทั้งหมดจะหายไปทันที ไม่ไปที่ถังขยะ ย้อนกลับไม่ได้",
            "All the words you kept go at once and don’t go to the Trash. You can’t undo this."
          ).s,
          actionTitle: Localized("ลบ", "Delete").s, role: .destructive,
          confirm: model.labs.deleteWords)
      }
      .disabled(!model.labs.hasFile)
      .accessibilityIdentifier("labs.deleteFile")
    default: EmptyView()
    }
  }
}
