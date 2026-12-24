import SwiftUI

struct UsageSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var totals = UsageCount.summary()
  @State private var confirming = false

  @State private var exporting = false
  @State private var exportError: String?

  private func exportLog() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Pim-diagnostics-\(Date().ISO8601Format().prefix(10)).jsonl"
    panel.message =
      Localized(
        "ตรวจไฟล์ก่อนส่งให้นักพัฒนา มีเวลา แอปที่ใช้ คู่ภาษา รุ่นโมเดล และผลของคำสั่ง",
        "Review before sharing. Includes timestamps, app IDs, language pairs, models and command status."
      ).s
    exporting = true
    panel.begin { result in
      guard result == .OK, let url = panel.url else {
        exporting = false
        return
      }
      Task {
        defer { exporting = false }
        do {
          try await DiagnosticLog.shared.export(to: url)
          NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch DiagnosticLog.ExportError.empty {
          exportError = Localized("ยังไม่มีข้อมูลให้ส่งออก", "No diagnostics to export yet.").s
        } catch {
          exportError =
            Localized("บันทึกไฟล์ไม่ได้ ลองเลือกโฟลเดอร์อื่น", "Couldn’t save the file. Try another folder.")
            .s
        }
      }
    }
  }

  private var commands: [UsageCount.Category] {
    UsageCount.Category.allCases.filter { category in
      switch category {
      case .quickActions, .other: totals.commands[category] != nil
      default: true
      }
    }
  }

  private var appIDs: [String] {
    totals.apps.keys.sorted {
      let a = totals.apps[$0, default: 0]
      let b = totals.apps[$1, default: 0]
      return a == b ? $0 < $1 : a > b
    }
  }

  private func appName(_ id: String) -> String {
    if id == Preferences.ownBundle { return ShortcutAction.quickActions.title }
    if id == "unknown" { return Localized("ไม่ระบุแอป", "Unknown app").s }
    return SettingsModel.displayName(id)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
      HStack(alignment: .firstTextBaseline) {
        Text(S.statistics.s).font(SettingsStyle.title).accessibilityAddTraits(.isHeader)
        Spacer()
        if let date = totals.since {
          Text(Localized("ตั้งแต่ \(date)", "Since \(date)").s)
            .settingsDetail()
        }
      }
      HStack(alignment: .top, spacing: SettingsStyle.cardInset) {
        VStack(alignment: .leading, spacing: SettingsStyle.controlGap) {
          Text(Localized("คำสั่ง", "Commands").s).font(SettingsStyle.heading).accessibilityAddTraits(
            .isHeader)
          ForEach(commands, id: \.self) { command in
            HStack {
              Text(command.title)
              Spacer()
              Text(totals.commands[command, default: 0], format: .number)
                .monospacedDigit().accessibilityIdentifier("usage.\(command.rawValue)")
            }
          }
          Divider()
          HStack {
            Text(Localized("ในจำนวนนี้ไม่สำเร็จ", "Failed attempts").s)
            Spacer()
            Text(totals.failures, format: .number)
              .monospacedDigit().accessibilityIdentifier("usage.failed")
          }
          Spacer(minLength: 0)
        }
        .padding(SettingsStyle.cardInset).frame(width: SettingsStyle.Sheet.commandsWidth)
        .background(
          .background.secondary, in: RoundedRectangle(cornerRadius: SettingsStyle.Sheet.radius))
        VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
          Text(Localized("การใช้งานตามแอป", "Usage by app").s).font(SettingsStyle.heading)
            .accessibilityAddTraits(.isHeader)
          ScrollView {
            LazyVStack(spacing: SettingsStyle.rowGap) {
              ForEach(appIDs, id: \.self) { id in
                HStack(spacing: SettingsStyle.controlGap) {
                  AppIcon(bundle: id)
                  Text(appName(id)).lineLimit(1).truncationMode(.middle).help(id)
                  Spacer()
                  Text(totals.apps[id, default: 0], format: .number)
                    .monospacedDigit().accessibilityIdentifier("usage.app.\(id)")
                }
              }
            }
          }
          .overlay {
            if totals.apps.isEmpty {
              Text(Localized("ยังไม่มีสถิติการใช้งาน", "No commands yet").s)
                .settingsDetail()
            }
          }
        }
        .padding(SettingsStyle.cardInset).frame(maxWidth: .infinity)
        .background(
          .background.secondary, in: RoundedRectangle(cornerRadius: SettingsStyle.Sheet.radius))
      }
      Text(
        Localized(
          "บันทึกวินิจฉัยไว้ช่วยหาปัญหา เก็บบน Mac นี้ไม่เกิน 30 วัน มีเวลา แอปที่ใช้ ภาษา โมเดล และผลของคำสั่ง แต่ไม่มีข้อความหรือรูปภาพ การล้างสถิติไม่ลบบันทึกนี้",
          "Diagnostic logs help track down problems. They stay on this Mac for up to 30 days and include times, apps, languages, models and results, but no text or images. Clearing statistics doesn’t delete them."
        ).s
      ).settingsDetail()
      HStack {
        if confirming {
          Text(
            Localized(
              "ล้างสถิติบน Mac นี้ทั้งหมดหรือไม่? เมื่อล้างแล้วจะกู้คืนไม่ได้",
              "Clear all usage statistics on this Mac? This can’t be undone."
            ).s
          )
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("usage.resetWarning")
          Spacer()
          Button(S.cancel.s) { confirming = false }.keyboardShortcut(.cancelAction)
            .fixedSize()
            .accessibilityIdentifier("usage.cancelReset")
          Button(Localized("ล้างสถิติ", "Clear statistics").s, role: .destructive) {
            UsageCount.reset()
            totals = UsageCount.summary()
            confirming = false
          }.fixedSize().accessibilityIdentifier("usage.confirmReset")
        } else {
          Button(Localized("ล้างสถิติ…", "Clear statistics…").s) { confirming = true }
            .accessibilityIdentifier("usage.reset").disabled(!totals.canReset)
          Spacer()
          Button(Localized("ส่งออกบันทึกวินิจฉัย…", "Export Diagnostics…").s, action: exportLog)
            .accessibilityIdentifier("usage.export").disabled(exporting)
          Button(S.done.s) { dismiss() }
            .accessibilityIdentifier("usage.done").keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(SettingsStyle.inset)
    .frame(width: SettingsStyle.Sheet.usage.width, height: SettingsStyle.Sheet.usage.height)
    .alert(
      Localized("ส่งออกไม่ได้", "Export failed").s,
      isPresented: Binding(
        get: { exportError != nil }, set: { if !$0 { exportError = nil } }
      )
    ) {
      Button(Localized("ตกลง", "OK").s) { exportError = nil }
    } message: {
      Text(exportError ?? "")
    }
    .onExitCommand { if confirming { confirming = false } else { dismiss() } }
  }
}
