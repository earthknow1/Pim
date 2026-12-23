import SwiftUI

struct GlossarySheet: View {
  static let title = Localized("คลังศัพท์ส่วนตัว", "Personal Glossary")
  var glossary = PersonalGlossary.shared
  @Environment(\.dismiss) private var dismiss
  @FocusState private var editingTerm: Bool
  @State private var term = ""
  @State private var translation = ""

  private func add() {
    let entry = GlossaryEntry(term, translation)
    guard entry.isValid, !glossary.overlaps(entry) else { return }
    glossary.add(entry)
    term = ""
    translation = ""
    editingTerm = true
  }

  var body: some View {
    let entry = GlossaryEntry(term, translation)
    let duplicate = glossary.overlaps(entry)
    let matches = glossary.entries.filter {
      entry.term.isEmpty
        || $0.spellings.contains { $0.localizedCaseInsensitiveContains(entry.term) }
    }
    VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
      Text(Self.title.s).font(SettingsStyle.title).accessibilityAddTraits(.isHeader)
      Text(
        Localized(
          "เว้นช่องคำแปลเพื่อคงชื่อเดิม หรือใส่คู่คำ เช่น ทีมขาย ↔ Sales ใช้ได้ทั้งสองทางและแยกตัวพิมพ์เล็กใหญ่",
          "Leave the translation blank to keep a name. Pairs like ทีมขาย ↔ Sales work both ways. Case matters."
        ).s
      ).settingsDetail()
      HStack(spacing: SettingsStyle.controlGap) {
        TextField(Localized("ค้นหาหรือเพิ่มคำ", "Search or add a term").s, text: $term)
          .focused($editingTerm).accessibilityIdentifier("glossary.term")
        TextField(Localized("คำแปล (ถ้ามี)", "Translation (optional)").s, text: $translation)
          .accessibilityIdentifier("glossary.translation")
        Button(Localized("เพิ่ม", "Add").s, systemImage: "plus", action: add)
          .disabled(!entry.isValid || duplicate).accessibilityIdentifier("glossary.add")
      }
      .textFieldStyle(.roundedBorder).onSubmit(add)
      if duplicate {
        Text(Localized("มีคำนี้อยู่แล้ว", "This term is already on the list.").s)
          .settingsDetail().accessibilityIdentifier("glossary.duplicate")
      } else if !entry.term.isEmpty && !entry.isValid {
        Text(
          Localized(
            "ใช้ชื่อไม่เกิน 80 ตัวอักษร หรือใส่คำไทยคู่กับคำอังกฤษโดยไม่ใช้ตัวเลข ลิงก์ หรือรหัส",
            "Use a name up to 80 characters or a Thai and English pair without numbers, links or IDs."
          ).s
        ).settingsDetail().accessibilityIdentifier("glossary.invalid")
      }
      ScrollView {
        LazyVStack(spacing: SettingsStyle.controlGap) {
          ForEach(matches, id: \.self) { item in
            HStack(spacing: SettingsStyle.controlGap) {
              let label = item.spellings.joined(separator: " ↔ ")
              Text(label).lineLimit(1).truncationMode(.middle).help(label)
              Spacer(minLength: 0)
              Button("\(S.remove.s) \(label)", systemImage: "xmark.circle.fill") {
                glossary.remove(item)
              }
              .buttonStyle(.borderless).labelStyle(.iconOnly).foregroundStyle(.secondary)
              .accessibilityIdentifier("glossary.remove.\(item.term)")
            }
            .padding(.horizontal, SettingsStyle.rowGap)
            .frame(minHeight: SettingsStyle.Sheet.wordHeight)
            .background(
              .background.secondary, in: RoundedRectangle(cornerRadius: SettingsStyle.controlGap))
          }
        }.padding(.vertical, SettingsStyle.detailGap)
      }
      .overlay {
        if matches.isEmpty {
          Text(
            entry.term.isEmpty
              ? Localized("ยังไม่มีคำศัพท์", "No terms yet.").s
              : Localized("ไม่พบคำนี้ในรายการ", "No matching terms.").s
          ).settingsDetail().accessibilityIdentifier("glossary.empty")
        }
      }
      HStack {
        let count = glossary.entries.count
        Text(Localized("ทั้งหมด \(count) คำ", "\(count) \(count == 1 ? "term" : "terms")").s)
          .settingsDetail().accessibilityIdentifier("glossary.count")
        Spacer()
        Button(S.done.s) { dismiss() }.accessibilityIdentifier("glossary.done")
      }
    }
    .padding(SettingsStyle.inset)
    .frame(
      width: SettingsStyle.Sheet.exceptions.width, height: SettingsStyle.Sheet.exceptions.height
    )
    .onExitCommand { dismiss() }
  }
}
