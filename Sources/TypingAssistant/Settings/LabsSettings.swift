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
      Localized("ไม่มีคำแนะนำในประโยคล่าสุด", "No suggestions for the last sentence.").s
    case .shown: Localized("แสดงคำแนะนำในช่องที่พิมพ์แล้ว", "Suggestions shown in the text field.").s
    }
  }
}

extension SettingsModel {
  private var keyboardDetail: String {
    if keyboardLab.needsApproval {
      return Localized(
        "ติดตั้งแล้ว แต่แป้นยังไม่อยู่ในเมนูภาษา กดอนุญาตใน macOS หรือปิดแล้วเปิดสวิตช์นี้เพื่อลองอีกครั้ง",
        "Installed, but missing from the Input menu. Click Allow in macOS or turn this off and back on to retry."
      ).s
    }
    if keyboardLab.isEnabled {
      return Localized(
        "ถ้า macOS ถาม ให้กดอนุญาต แล้วเลือก Pim Keyboard ในเมนูภาษา กด ⌥⇧Space เพื่อสลับภาษา",
        "If macOS asks, click Allow. Choose Pim Keyboard in the Input menu. Press ⌥⇧Space to switch languages."
      ).s
    }
    return Localized(
      "เพิ่มแป้นไทยและอังกฤษในเมนูภาษาของ macOS ปิดสวิตช์เพื่อเอาแป้นออกได้ทุกเมื่อ",
      "Add a Thai and English keyboard to the macOS Input menu. Turn it off to remove it."
    ).s
  }

  /// The line has no Wrong button any more. A file from before can still be opened and deleted.
  private var keptWords: [SettingsItem] {
    guard labs.hasFile else { return [] }
    return [
      .init(
        id: .labsFile, title: Localized("ไฟล์คำที่ตอบว่าผิด", "File of wrong suggestions").s,
        detail: labs.hasFailed
          ? Localized("ลบไฟล์ไม่สำเร็จ", "Couldn’t delete the file.").s
          : Localized("มีคำที่เก็บไว้", "Holds the words you kept.").s)
    ]
  }

  var labsGroups: [Group] {
    [
      (
        Localized("แป้นพิมพ์", "Keyboard").s,
        [
          .init(
            id: .labsPimKeyboard,
            title: Localized("Pim Keyboard", "Pim Keyboard").s,
            detail: keyboardDetail,
            help: Localized(
              "ถ้ากำลังใช้ Pim Keyboard อยู่ เมื่อปิดจะสลับกลับไปแป้นเดิมก่อนเอาออก",
              "If Pim Keyboard is active, turning it off switches back to a regular keyboard first."
            ).s,
            keywords: [
              "แป้นพิมพ์ Pim", "คีย์บอร์ด Pim", "แป้นพิมพ์", "คีย์บอร์ด", "เมนูภาษา",
              "keyboard", "input menu", "input source", "IME", "Option-Shift-Space",
              "Option Shift", "Space",
            ])
        ]
      ),
      (
        Localized("คำแนะนำขณะพิมพ์", "Suggestions as you type").s,
        [
          .init(
            id: .labsStatus, title: Localized("ตอนนี้", "Right now").s, detail: labs.status.text),
          .init(
            id: .labsWebEditors,
            title: Localized("ทดลองใช้ในช่องพิมพ์บนเว็บและ Electron", "Try web and Electron editors").s,
            detail: Localized(
              "อนุญาตให้ตรวจผิดแป้นและตรวจคำสะกดในช่องที่รองรับตามที่เปิดไว้ในหน้าทั่วไป",
              "Allow the layout and spelling checks enabled in General to read supported editors as you type."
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
            id: .labsCounts, title: Localized("จำนวนครั้ง", "Counts").s,
            detail: LabsCountsSummary(counts: labs.counts).rowSummary,
            help: Localized(
              "เก็บเฉพาะตัวเลขแยกตามแอป ไม่เก็บข้อความ",
              "Only numbers for each app, never text."
            ).s)
        ] + keptWords
      ),
    ]
  }
}

extension SettingsView {
  @ViewBuilder func labsControl(_ item: SettingsItem) -> some View {
    switch item.id {
    case .labsPimKeyboard:
      toggle(item, "labs.pimKeyboard", model.keyboardLab.isEnabled, model.keyboardLab.setEnabled)
        .disabled(model.keyboardLab.isBusy)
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
      LabsCountsButton(labs: model.labs, help: item.help)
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
