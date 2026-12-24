import SwiftUI

extension View {
  func modelCard() -> some View {
    self.padding(.horizontal, SettingsStyle.cardInset)
      .padding(.vertical, SettingsStyle.headingGap)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        .background.secondary, in: RoundedRectangle(cornerRadius: SettingsStyle.cardRadius))
  }
}

extension SettingsView {
  var modelDivider: some View {
    Divider().padding(.leading, SettingsStyle.dividerInset)
  }

  func taskTitle(_ task: ModelTask, service: String? = nil) -> some View {
    let action = task.primary.action
    let color: Color = task == .translation ? .blue : .purple
    return HStack(spacing: SettingsStyle.rowGap) {
      Image(systemName: task == .translation ? "character.bubble" : "square.and.pencil")
        .foregroundStyle(color)
        .frame(width: SettingsStyle.iconSize, height: SettingsStyle.iconSize)
        .background(
          color.opacity(0.1), in: RoundedRectangle(cornerRadius: SettingsStyle.iconRadius)
        )
        .accessibilityHidden(true)
      Text(service ?? action.title).font(SettingsStyle.heading).accessibilityAddTraits(.isHeader)
      if service == nil, Preferences.resolvedLanguage == .thai {
        Text(action.floatingTitle).settingsDetail()
      }
    }
  }

  func modelSelection(_ group: SettingsModel.Group) -> some View {
    VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
      if let master = group.items.first(where: { $0.id == .ai }) {
        row(master).id(master.id).padding(.horizontal, SettingsStyle.cardInset)
      }
      HStack(spacing: SettingsStyle.rowGap) {
        VStack(alignment: .leading, spacing: SettingsStyle.detailGap) {
          Text(group.title).font(SettingsStyle.heading).accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("settings.section.0")
          Label(Localized("ประมวลผลบน Mac เครื่องนี้", "Runs on this Mac").s, systemImage: "lock")
            .settingsDetail()
        }
        Spacer(minLength: 0)
        Picker(
          group.title, selection: Binding(get: { model.modelMode }, set: { model.setModelMode($0) })
        ) {
          ForEach(ModelMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
        }
        .labelsHidden().pickerStyle(.menu).settingsPicker()
        .accessibilityIdentifier("ai.models.mode")
      }
      .padding(.horizontal, SettingsStyle.cardInset)
      .id(SettingsItem.ID.modelMode)
      if model.modelMode == .recommended && model.modelID(for: .thaiToEnglish) == LocalModel.appleID
      {
        missingChinda
      }
      VStack(alignment: .leading, spacing: SettingsStyle.rowGap) {
        taskSummary(.translation)
        modelDivider
        taskSummary(.rewrite)
        if model.modelMode == .custom {
          Button {
            model.navigate(to: .languages)
          } label: {
            HStack(spacing: SettingsStyle.detailGap) {
              Text(Localized("เลือกแยกตามภาษา", "Choose by language").s)
              Image(systemName: "chevron.right").accessibilityHidden(true)
            }
          }.buttonStyle(.link).padding(.leading, SettingsStyle.dividerInset)
            .accessibilityIdentifier("ai.models.languages")
        }
      }.modelCard()
      VStack(alignment: .leading, spacing: SettingsStyle.rowGap) {
        ForEach(group.items) { item in
          if item.id == .manageModels {
            Button {
              model.select(.localModels)
            } label: {
              HStack(spacing: SettingsStyle.rowGap) {
                Image(systemName: "square.3.layers.3d")
                  .frame(width: SettingsStyle.iconSize, height: SettingsStyle.iconSize)
                  .background(
                    .quaternary, in: RoundedRectangle(cornerRadius: SettingsStyle.iconRadius)
                  )
                  .accessibilityHidden(true)
                Text(item.title).font(SettingsStyle.label)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(
                  true)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("ai.models.manage").id(item.id)
            modelDivider
          } else if item.id == .modelName {
            row(item).id(item.id)
          }
        }
      }.modelCard()
      if !model.ai {
        Text(
          Localized(
            "คำสั่งด่วนและปุ่มลอยจะใช้ได้เมื่อเปิด AI",
            "Enable AI to use Quick Actions and the floating button."
          ).s
        ).settingsDetail().accessibilityIdentifier("settings.aiDisabled")
      }
    }
  }

  private var missingChinda: some View {
    HStack(spacing: SettingsStyle.controlGap) {
      let text: String = {
        guard model.models.runtimeAvailable else {
          return Localized(
            "Pim ใช้โมเดลเสริมไม่ได้ เพราะไฟล์ของแอปไม่ครบ ลองติดตั้ง Pim ใหม่",
            "Add-on models can’t run because part of Pim is missing. Try installing Pim again."
          ).s
        }
        switch model.models.state(of: .chinda4) {
        case .failed:
          return Localized(
            "ดาวน์โหลดหรือตรวจไฟล์ ChindaMT 4B ไม่สำเร็จ", "ChindaMT 4B download or verification failed."
          ).s
        case .spaceNeeded:
          return Localized("พื้นที่ไม่พอสำหรับ ChindaMT 4B", "Not enough space for ChindaMT 4B.").s
        case .downloading, .verifying:
          return Localized("กำลังเตรียม ChindaMT 4B", "Preparing ChindaMT 4B").s
        default:
          if !model.apple.foundation.available
            && !ModelTask.translation.routes.contains(where: { model.apple.pair($0).available })
          {
            return Localized(
              "ติดตั้ง ChindaMT 4B เพื่อแปลและเรียบเรียงใหม่ทั้งไทยและอังกฤษ",
              "Install ChindaMT 4B to translate and rewrite Thai and English."
            ).s
          }
          return Localized(
            "ตอนนี้ใช้ Apple เพราะยังไม่มี ChindaMT 4B", "Using Apple until ChindaMT 4B is installed."
          ).s
        }
      }()
      Text(text).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if model.models.runtimeAvailable {
        modelControls(.chinda4, compact: true)
          .controlSize(.small).buttonStyle(.borderedProminent).tint(SettingsStyle.tint).fixedSize()
      }
    }.modelCard()
  }

  private func taskSummary(_ task: ModelTask) -> some View {
    let summary = model.summary(for: task)
    return VStack(alignment: .leading, spacing: SettingsStyle.iconGap) {
      taskTitle(task)
      VStack(alignment: .leading, spacing: SettingsStyle.iconGap) {
        if let label = summary.pickerLabel {
          HStack {
            Text(label)
            Spacer()
            modelPicker(task.primary, task: task)
          }
        }
        ForEach(Array(summary.lines.enumerated()), id: \.offset) { _, line in
          HStack(spacing: SettingsStyle.iconGap) {
            Text(line.label).fixedSize(horizontal: false, vertical: true)
            if let extra = line.qualifier { Text(extra).settingsDetail() }
            Spacer(minLength: 0)
            Text(line.model).font(SettingsStyle.label.weight(.semibold))
              .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
            if line.appleDetails {
              Button {
                showingAppleInfo.toggle()
              } label: {
                Image(systemName: "info.circle")
              }
              .buttonStyle(.plain).foregroundStyle(.secondary)
              .accessibilityLabel(
                Localized("วิธีแปลจากภาษาอื่น", "How other languages are translated").s
              )
              .popover(isPresented: $showingAppleInfo) {
                Text(
                  Localized(
                    "ถ้า Apple Foundation Models พร้อมและรองรับทั้งสองภาษา Pim จะลองใช้ก่อน ถ้าใช้ไม่ได้จะลอง Apple Translation ตามชุดภาษาที่มี ปลายทางเลือกได้เป็นไทยหรืออังกฤษ",
                    "Pim tries Apple Foundation Models when available for both languages, then Apple Translation with available packs. The target can be Thai or English."
                  ).s
                )
                .frame(width: SettingsStyle.sidebarWidth).fixedSize(
                  horizontal: false, vertical: true
                )
                .padding(SettingsStyle.cardInset)
              }
            }
          }
        }
        if let note = summary.note { Text(note).settingsDetail() }
      }.padding(.leading, SettingsStyle.dividerInset)
    }.accessibilityElement(children: .contain)
      .accessibilityIdentifier("models.summary.\(task.rawValue)")
  }

  private func modelPicker(_ route: ModelRoute, task: ModelTask? = nil) -> some View {
    let selected = task.map(model.taskModel) ?? model.modelID(for: route)
    let choices = model.models.choices(for: route, selectedID: selected)
    let canInherit = task == nil && route.task != nil
    let inherited = canInherit && model.followsTask(route)
    let label = task == nil ? route.title : route.action.title
    return Picker(
      label,
      selection: Binding<String?>(
        get: { inherited ? nil : selected },
        set: { id in
          if let task, let id {
            model.setTaskModel(id, for: task)
          } else {
            model.setModelID(id, for: route)
          }
        }
      )
    ) {
      if canInherit {
        Text(Localized("ใช้โมเดลหลัก", "Use main model").s).tag(nil as String?)
          .disabled(!model.canInheritModel(for: route))
      }
      Text(model.modelTitle(LocalModel.appleID, for: route)).tag(Optional(LocalModel.appleID))
        .disabled(!model.appleChoiceAvailable(for: route))
      ForEach(choices, id: \.id) { entry in
        Text(model.modelTitle(entry.id, for: route)).tag(Optional(entry.id))
          .disabled(!model.accepts(entry.id, for: route))
      }
    }
    .controlSize(.small).labelsHidden().settingsPicker()
    .disabled(model.modelMode != .custom || (!canInherit && choices.isEmpty))
    .accessibilityIdentifier(task.map { "ai.task.\($0.rawValue)" } ?? "ai.model.\(route.rawValue)")
  }

  var modelLanguages: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
      Text(
        Localized(
          "เลือก “ใช้โมเดลหลัก” ถ้าไม่ต้องการแยกโมเดลให้ภาษานั้น",
          "Choose “Use main model” if a language doesn’t need its own model."
        ).s
      ).settingsDetail()
      VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
        ForEach(ModelTask.allCases, id: \.self) { task in
          if task == .rewrite { modelDivider }
          HStack {
            taskTitle(task)
            Spacer()
            let name = model.modelTitle(model.taskModel(task), for: task.primary)
            Text(Localized("โมเดลหลัก · \(name)", "Main model · \(name)").s).settingsDetail()
          }
          ForEach(task.routes, id: \.self) {
            route in
            HStack {
              Text(route.languageLabel)
              Spacer()
              modelPicker(route)
            }.padding(.leading, SettingsStyle.dividerInset)
              .background { if model.reveal == .aiModel(route) { Color.accentColor.opacity(0.13) } }
              .id(SettingsItem.ID.aiModel(route))
          }
        }
      }.modelCard()
      HStack {
        Button(Localized("คืนค่ารายภาษา", "Reset language choices").s, action: model.resetOverrides)
          .buttonStyle(.link).disabled(!model.hasOverrides || !model.canResetOverrides)
          .accessibilityIdentifier(
            "ai.models.reset")
        Spacer()
        Button(Localized("เสร็จสิ้น", "Done").s, action: model.goBack)
          .buttonStyle(.borderedProminent).tint(SettingsStyle.tint).accessibilityIdentifier(
            "ai.models.done")
      }
    }
  }
}
