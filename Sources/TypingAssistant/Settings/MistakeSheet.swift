import SwiftUI

struct MistakeSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var totals = MistakeCount.summary()
  @State private var confirming = false

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
      HStack(alignment: .firstTextBaseline) {
        Text(Localized("เรื่องที่ผิดบ่อย", "Repeated mistakes").s)
          .font(SettingsStyle.title)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        if let date = totals.since {
          Text(Localized("ตั้งแต่ \(date)", "Since \(date)").s)
            .settingsDetail()
        }
      }
      if totals.rows.isEmpty {
        Text(
          Localized(
            "ยังไม่มีตัวเลข Pim เริ่มนับเมื่อคุณกด Replace ในหน้าต่าง Check",
            "Nothing counted yet. Counting starts when you press Replace on a Check result."
          ).s
        )
        .settingsDetail()
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: SettingsStyle.rowGap) {
            ForEach(totals.rows.indices, id: \.self) { index in
              let row = totals.rows[index]
              HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: SettingsStyle.detailGap) {
                  Text(row.kind.title.s)
                  Text(row.kind.example).settingsDetail()
                }
                Spacer()
                Text(row.count, format: .number)
                  .monospacedDigit()
                  .accessibilityIdentifier("mistakes.\(row.kind.rawValue)")
              }
            }
          }
        }
      }
      Text(
        Localized(
          "เก็บแค่ชนิด จำนวน และวันที่เริ่มนับบน Mac เครื่องนี้ ไม่เก็บข้อความ ถ้ากด Undo ใน Pim จำนวนจะลดกลับ",
          "Keeps only the kind, the number and the first day on this Mac, never the text. Undo in Pim takes a count back."
        ).s
      )
      .settingsDetail()
      HStack {
        if confirming {
          Text(
            Localized(
              "ล้างจำนวนเรื่องที่ผิดบน Mac นี้ทั้งหมดหรือไม่? เมื่อล้างแล้วจะกู้คืนไม่ได้",
              "Clear all repeated mistake counts on this Mac? This can’t be undone."
            ).s
          )
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("mistakes.resetWarning")
          Spacer()
          Button(S.cancel.s) { confirming = false }.keyboardShortcut(.cancelAction)
            .fixedSize()
            .accessibilityIdentifier("mistakes.cancelReset")
          Button(Localized("ล้างตัวเลข", "Clear counts").s, role: .destructive) {
            MistakeCount.reset()
            totals = MistakeCount.summary()
            confirming = false
          }.fixedSize().accessibilityIdentifier("mistakes.confirmReset")
        } else {
          Button(Localized("ล้างตัวเลข…", "Clear counts…").s) { confirming = true }
            .accessibilityIdentifier("mistakes.reset").disabled(!totals.canReset)
          Spacer()
          Button(S.done.s) { dismiss() }
            .accessibilityIdentifier("mistakes.done").keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(SettingsStyle.inset)
    .frame(width: SettingsStyle.Sheet.mistakes.width, height: SettingsStyle.Sheet.mistakes.height)
    .onExitCommand {
      if confirming {
        confirming = false
      } else {
        dismiss()
      }
    }
  }
}
