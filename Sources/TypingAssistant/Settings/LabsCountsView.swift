import SwiftUI

extension LabsRecord.Count {
  @MainActor fileprivate var summary: String {
    let wrong = wrong.formatted()
    let right = right.formatted()
    let shown = shown.formatted()
    return Localized(
      "ผิด \(wrong) · ถูก \(right) · แสดง \(shown)",
      "\(wrong) wrong · \(right) right · \(shown) shown"
    ).s
  }
}

struct LabsCountsSummary: Equatable {
  struct Row: Identifiable, Equatable {
    let app: String
    let count: LabsRecord.Count
    var id: String { app }
  }

  let counts: [String: LabsRecord.Count]
  var isEmpty: Bool { counts.isEmpty }
  var appCount: Int { counts.count }

  var totals: LabsRecord.Count {
    counts.values.reduce(into: LabsRecord.Count()) { total, count in
      total.shown += count.shown
      total.right += count.right
      total.wrong += count.wrong
    }
  }

  var rows: [Row] {
    counts.map { Row(app: $0.key, count: $0.value) }.sorted { lhs, rhs in
      if lhs.count.wrong != rhs.count.wrong { return lhs.count.wrong > rhs.count.wrong }
      if lhs.count.shown != rhs.count.shown { return lhs.count.shown > rhs.count.shown }
      if lhs.count.right != rhs.count.right { return lhs.count.right > rhs.count.right }
      let order = lhs.app.compare(rhs.app, options: [.caseInsensitive, .numeric], locale: .current)
      return order == .orderedSame ? lhs.app < rhs.app : order == .orderedAscending
    }
  }

  @MainActor var appsLabel: String {
    Localized("\(appCount) แอป", "\(appCount) \(appCount == 1 ? "app" : "apps")").s
  }

  @MainActor var rowSummary: String {
    isEmpty
      ? Localized("ยังไม่เคยแสดง", "Nothing shown yet.").s
      : "\(totals.summary) · \(appsLabel)"
  }
}

struct LabsCountsButton: View {
  let labs: LabsRecord
  let help: String
  @State private var showingPopover = false

  var body: some View {
    Button(Localized("รายละเอียด", "Details").s) {
      showingPopover.toggle()
    }
    .help(help)
    .accessibilityIdentifier("labs.countsDetails")
    .popover(isPresented: $showingPopover) {
      LabsCountsView(labs: labs)
    }
  }
}

struct LabsCountsView: View {
  let labs: LabsRecord
  @State var confirmingClear = false
  @Environment(\.dismiss) private var dismiss

  private typealias Size = SettingsStyle.Counts

  var body: some View {
    let summary = LabsCountsSummary(counts: labs.counts)
    VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
      HStack(alignment: .firstTextBaseline) {
        Text(Localized("จำนวนครั้ง", "Counts").s)
          .font(SettingsStyle.heading)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        if !summary.isEmpty {
          Text(summary.appsLabel).settingsDetail().monospacedDigit()
        }
      }

      if summary.isEmpty {
        Text(Localized("ยังไม่เคยแสดงคำแนะนำ", "Nothing shown yet.").s)
          .settingsDetail()
      } else {
        table(summary)
        footer
      }
    }
    .padding(SettingsStyle.cardInset)
    .frame(width: Size.width)
    .onChange(of: summary.isEmpty) { _, empty in
      if empty { confirmingClear = false }
    }
    .onExitCommand {
      if confirmingClear { confirmingClear = false } else { dismiss() }
    }
  }

  private func table(_ summary: LabsCountsSummary) -> some View {
    VStack(spacing: 0) {
      row(
        Localized("แอป", "App").s, Localized("ผิด", "Wrong").s,
        Localized("ถูก", "Right").s, Localized("แสดง", "Shown").s
      )
      .font(SettingsStyle.status)
      .foregroundStyle(SettingsStyle.secondary)
      .accessibilityHidden(true)
      Divider()
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(summary.rows) { app in
            values(app.app, app.count)
          }
        }
      }
      .frame(height: CGFloat(min(summary.appCount, Size.visibleRows)) * Size.rowHeight)
      .accessibilityIdentifier("labs.counts.list")
      Divider()
      values(Localized("รวม", "Total").s, summary.totals).fontWeight(.semibold)
    }
    .font(SettingsStyle.label)
    .monospacedDigit()
  }

  private func row(_ app: String, _ wrong: String, _ right: String, _ shown: String) -> some View {
    HStack(spacing: SettingsStyle.controlGap) {
      Text(verbatim: app)
        .truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(app)
      Text(wrong).frame(width: Size.column, alignment: .trailing)
      Text(right).frame(width: Size.column, alignment: .trailing)
      Text(shown).frame(width: Size.column, alignment: .trailing)
    }
    .lineLimit(1)
    .frame(height: Size.rowHeight)
    .padding(.trailing, SettingsStyle.rowGap)
  }

  private func values(_ app: String, _ count: LabsRecord.Count) -> some View {
    row(app, count.wrong.formatted(), count.right.formatted(), count.shown.formatted())
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(app))
      .accessibilityValue(Text(count.summary))
  }

  @ViewBuilder private var footer: some View {
    if confirmingClear {
      Text(
        Localized(
          "ล้างจำนวนครั้งทั้งหมดบน Mac นี้ใช่ไหม ย้อนกลับไม่ได้",
          "Clear all counts on this Mac? This can’t be undone."
        ).s
      )
      .settingsDetail()
      HStack(spacing: SettingsStyle.controlGap) {
        Spacer()
        Button(S.cancel.s) { confirmingClear = false }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("labs.counts.cancelClear")
        Button(Localized("ล้างจำนวนครั้ง", "Clear counts").s, role: .destructive) {
          labs.clearCounts()
          confirmingClear = false
        }
        .accessibilityIdentifier("labs.counts.confirmClear")
      }
    } else {
      HStack(spacing: SettingsStyle.controlGap) {
        Text(Localized("เก็บเฉพาะตัวเลข ไม่เก็บข้อความ", "Numbers only, never text.").s)
          .settingsDetail()
        Spacer()
        Button(Localized("ล้าง…", "Clear…").s) { confirmingClear = true }
          .accessibilityIdentifier("labs.counts.clear")
      }
    }
  }
}
