import SwiftUI
import TypingAssistantCore

struct RecentCorrectionRow: View {
  let model: SettingsModel
  let entry: LabsRecord.Correction
  @State private var draft: String?
  @State private var copied: Bool?

  private var original: String { entry.word.typed }
  private var excluded: Bool { model.exceptions.contains(LayoutExceptions.normalized(original)) }

  var body: some View {
    DisclosureGroup {
      VStack(alignment: .leading, spacing: SettingsStyle.controlGap) {
        HStack(spacing: SettingsStyle.controlGap) {
          TextField(
            Localized("แก้ไขสำเนา", "Edit a copy").s,
            text: Binding(
              get: { draft ?? entry.word.replacement },
              set: {
                draft = $0
                copied = nil
              })
          )
          .textFieldStyle(.roundedBorder)
          .accessibilityIdentifier("labs.correction.draft")
          Button(Localized("คัดลอก", "Copy").s) {
            copied = model.copyCorrection(draft ?? entry.word.replacement)
          }
          .disabled(draft?.isEmpty == true)
          .accessibilityIdentifier("labs.correction.copy")
        }
        if let copied {
          Text(copied ? Localized("คัดลอกแล้ว", "Copied").s : Localized("คัดลอกไม่ได้", "Copy failed").s)
            .settingsDetail()
        }
        if excluded || model.newException(original) != nil {
          Button(
            excluded
              ? Localized("เอาคำเดิมออกจากข้อยกเว้น", "Remove original from exceptions").s
              : Localized("อย่าแก้คำเดิมอีก", "Don’t correct the original again").s
          ) {
            if excluded {
              model.removeException(LayoutExceptions.normalized(original))
            } else {
              model.addException(original)
            }
          }
          .accessibilityIdentifier("labs.correction.exception")
        }
      }
      .controlSize(.small)
      .padding(.top, SettingsStyle.detailGap)
    } label: {
      HStack(spacing: SettingsStyle.controlGap) {
        Text(verbatim: original).foregroundStyle(.secondary)
        Image(systemName: "arrow.right").accessibilityHidden(true)
        Text(verbatim: entry.word.replacement).font(SettingsStyle.status)
        Spacer(minLength: 0)
        Text(verbatim: entry.app).font(SettingsStyle.footnote).foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .truncationMode(.middle)
    }
  }
}
