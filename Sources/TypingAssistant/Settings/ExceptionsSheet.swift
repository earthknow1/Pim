import SwiftUI
import TypingAssistantCore

struct ExceptionsSheet: View {
  let model: SettingsModel
  @State private var input = ""
  @Environment(\.dismiss) private var dismiss
  @FocusState private var editing: Bool

  private func add() {
    guard model.newException(input) != nil else { return }
    model.addException(input)
    input = ""
    editing = true
  }

  var body: some View {
    let word = LayoutExceptions.normalized(input)
    let matches = model.exceptions.filter { word.isEmpty || $0.contains(word) }.sorted()
    VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
      Text(S.exceptions.s).font(SettingsStyle.title).accessibilityAddTraits(.isHeader)
      Text(
        Localized(
          "Auto และ Smart Fix เว้นคำทั้งคำโดยไม่แยกตัวพิมพ์ เช่น คง df ใน df -h แต่ยังแก้เป็น กด ในประโยคไทยได้",
          "Auto and Smart Fix ignore case and match whole words. Pim keeps df in df -h but can correct it to กด in Thai."
        ).s
      ).settingsDetail()
      HStack(spacing: SettingsStyle.controlGap) {
        TextField(Localized("ค้นหาคำหรือพิมพ์คำใหม่ทีละคำ", "Search or add one word").s, text: $input)
          .textFieldStyle(.roundedBorder).focused($editing).onSubmit(add)
          .accessibilityIdentifier("exceptions.word")
        Button(Localized("เพิ่ม", "Add").s, systemImage: "plus", action: add)
          .disabled(model.newException(input) == nil).accessibilityIdentifier("exceptions.add")
      }
      if model.exceptions.contains(word) {
        Text(Localized("มีคำนี้อยู่แล้ว", "This word is already on the list.").s)
          .settingsDetail().accessibilityIdentifier("exceptions.duplicate")
      }
      ScrollView {
        LazyVGrid(
          columns: [
            GridItem(
              .adaptive(minimum: SettingsStyle.Sheet.wordWidth), spacing: SettingsStyle.controlGap)
          ], spacing: SettingsStyle.controlGap
        ) {
          ForEach(matches, id: \.self) { entry in
            HStack(spacing: SettingsStyle.detailGap) {
              Text(entry).lineLimit(1).truncationMode(.middle).help(entry)
              Spacer(minLength: 0)
              Button("\(S.remove.s) \(entry)", systemImage: "xmark.circle.fill") {
                model.removeException(entry)
              }
              .buttonStyle(.borderless).labelStyle(.iconOnly)
              .foregroundStyle(.secondary)
              .accessibilityIdentifier("exceptions.remove.\(entry)")
            }
            .padding(.horizontal, SettingsStyle.rowGap).frame(
              minHeight: SettingsStyle.Sheet.wordHeight
            )
            .background(
              .background.secondary, in: RoundedRectangle(cornerRadius: SettingsStyle.controlGap))
          }
        }
        .padding(.vertical, SettingsStyle.detailGap)
      }
      .overlay {
        if matches.isEmpty {
          Text(emptyMessage(for: word)).settingsDetail().accessibilityIdentifier("exceptions.empty")
        }
      }
      HStack {
        Text(
          Localized(
            "ทั้งหมด \(model.exceptions.count) คำ",
            "\(model.exceptions.count) \(model.exceptions.count == 1 ? "word" : "words")"
          ).s
        ).settingsDetail().accessibilityIdentifier("exceptions.count")
        Spacer()
        Button(S.done.s) { dismiss() }.accessibilityIdentifier("exceptions.done")
      }
    }
    .padding(SettingsStyle.inset)
    .frame(
      width: SettingsStyle.Sheet.exceptions.width, height: SettingsStyle.Sheet.exceptions.height
    )
    .onExitCommand { dismiss() }
  }

  private func emptyMessage(for word: String) -> String {
    if word.isEmpty {
      return Localized(
        "ยังไม่มีคำยกเว้น พิมพ์คำแล้วกดเพิ่ม", "No exceptions yet. Type a word and click Add."
      ).s
    }
    if word.contains(where: \.isWhitespace) {
      return Localized("เพิ่มได้ครั้งละหนึ่งคำ", "Enter one word at a time.").s
    }
    return Localized("ไม่พบคำนี้ในรายการ", "No matching words.").s
  }
}
