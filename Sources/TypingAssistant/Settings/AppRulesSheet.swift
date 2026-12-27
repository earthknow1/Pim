import AppKit
import SwiftUI
import TypingAssistantCore

enum SettingsDialog: String, Identifiable {
  case applications, usage, exceptions, glossary
  var id: String { rawValue }
}

struct AppRulesSheet: View {
  let model: SettingsModel
  @State private var query = ""
  @State private var visibleApp: String?
  @Environment(\.dismiss) private var dismiss

  private var matches: [(bundle: String, name: String)] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return model.configuredApps.map { (bundle: $0, name: SettingsModel.displayName($0)) }
      .filter {
        term.isEmpty || $0.bundle.localizedCaseInsensitiveContains(term)
          || $0.name.localizedCaseInsensitiveContains(term)
      }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  var body: some View {
    let apps = matches
    VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
      HStack(spacing: SettingsStyle.cardInset) {
        Text(S.perAppKeyboardGroup.s).font(SettingsStyle.title).accessibilityAddTraits(.isHeader)
        Spacer()
        TextField(Localized("ค้นหาแอป", "Search apps").s, text: $query)
          .textFieldStyle(.roundedBorder).frame(width: SettingsStyle.Sheet.searchWidth)
          .accessibilityIdentifier("perApp.search")
      }
      VStack(alignment: .leading, spacing: SettingsStyle.detailGap) {
        Text(S.perAppKeyboardSummary.s).settingsDetail()
        Text(S.perAppKeyboardDetail.s).settingsDetail().accessibilityIdentifier(
          "perApp.assistanceDetail")
      }
      HStack(spacing: SettingsStyle.headingGap) {
        Text(Localized("แอป", "App").s).frame(maxWidth: .infinity, alignment: .leading)
        Text("Pim").frame(width: SettingsStyle.Sheet.assistantWidth)
        Text(Localized("โหมด", "Mode").s).frame(width: SettingsStyle.Sheet.modeWidth)
        Text(Localized("คีย์บอร์ด", "Keyboard").s).frame(width: SettingsStyle.Sheet.keyboardWidth)
        Text(Localized("AI", "AI").s).frame(width: SettingsStyle.actionSize)
        Color.clear.frame(width: SettingsStyle.actionSize, height: 0)
      }
      .font(SettingsStyle.status).foregroundStyle(SettingsStyle.secondary)
      .padding(.horizontal, SettingsStyle.headingGap)
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(apps, id: \.bundle) { item in
            VStack(spacing: 0) {
              if item.bundle != apps.first?.bundle {
                Divider().padding(
                  .leading,
                  SettingsStyle.headingGap + SettingsStyle.actionSize + SettingsStyle.controlGap)
              }
              rule(item.bundle, name: item.name)
            }
          }
        }
        .scrollTargetLayout()
      }
      .scrollPosition(id: $visibleApp, anchor: .center)
      .overlay {
        if apps.isEmpty {
          Text(
            model.configuredApps.isEmpty
              ? S.perAppKeyboardEmpty.s
              : Localized("ไม่พบแอปที่ตรงกับคำค้น", "No matching apps.").s
          )
          .settingsDetail().accessibilityIdentifier("perAppKeyboard.empty")
        }
      }
      .background(
        .background.secondary, in: RoundedRectangle(cornerRadius: SettingsStyle.Sheet.radius)
      )
      .onChange(of: model.configuredApps) { old, new in
        if let added = Self.firstAddedApp(from: old, to: new) {
          query = ""
          visibleApp = added
        }
      }
      HStack {
        Button(S.perAppKeyboardAdd.s, systemImage: "plus", action: model.addApp)
          .accessibilityIdentifier("perAppKeyboard.add")
        Spacer()
        Button(S.done.s) { dismiss() }
          .keyboardShortcut(.defaultAction)
          .accessibilityIdentifier("perApp.done")
      }
    }
    .padding(SettingsStyle.inset)
    .frame(width: SettingsStyle.Sheet.apps.width, height: SettingsStyle.Sheet.apps.height)
    .onExitCommand { dismiss() }
  }

  // SettingsModel.configuredApps returns sorted, unique bundle IDs in both snapshots.
  static func firstAddedApp(from old: [String], to new: [String]) -> String? {
    var index = 0
    for app in new {
      while index < old.count, old[index] < app { index += 1 }
      guard index < old.count, old[index] == app else { return app }
      index += 1
    }
    return nil
  }

  private func rule(_ bundle: String, name: String) -> some View {
    let enabled = model.overrides[bundle] ?? true
    return HStack(spacing: SettingsStyle.headingGap) {
      HStack(spacing: SettingsStyle.controlGap) {
        AppIcon(bundle: bundle)
        Text(name).lineLimit(1).truncationMode(.middle).accessibilityIdentifier("row.title")
      }
      .frame(maxWidth: .infinity, alignment: .leading).help("\(name) · \(bundle)")
      Toggle(
        "\(S.perAppAssistant.s) · \(name)",
        isOn: Binding(get: { enabled }, set: { model.setAssistant($0, for: bundle) })
      )
      .toggleStyle(.switch).tint(SettingsStyle.tint).labelsHidden().frame(
        width: SettingsStyle.Sheet.assistantWidth
      )
      .accessibilityIdentifier("perAppAssistant.\(bundle)").help(S.perAppKeyboardDetail.s)
      Picker(
        Localized("โหมด · \(name)", "Mode · \(name)").s,
        selection: Binding(
          get: { model.modes[bundle] ?? .inherited },
          set: { model.setMode($0, for: bundle) })
      ) {
        ForEach(AppMode.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .labelsHidden().settingsPicker(width: SettingsStyle.Sheet.modeWidth).disabled(!enabled)
      .accessibilityIdentifier("perAppMode.\(bundle)")
      Picker(
        "\(S.perAppKeyboardRow.s) · \(name)",
        selection: Binding(
          get: { model.keyboard(for: bundle) }, set: { model.setKeyboard($0, for: bundle) }
        )
      ) {
        ForEach(AppKeyboard.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .labelsHidden().settingsPicker(width: SettingsStyle.Sheet.keyboardWidth)
      .accessibilityIdentifier("perAppKeyboard.\(bundle)")
      aiMenu(bundle, name: name).disabled(!enabled || !model.ai)
      let removeLabel = Localized(
        "ลบการตั้งค่าของ \(name) รวมถึงภาษาที่จำไว้",
        "Remove settings for \(name), including its saved keyboard language."
      ).s
      Button(removeLabel, systemImage: "minus.circle") {
        model.setAssistant(nil, for: bundle)
      }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
      .frame(width: SettingsStyle.actionSize, height: SettingsStyle.actionSize)
      .help(removeLabel).accessibilityIdentifier("perAppKeyboardRemove.\(bundle)")
    }
    .padding(.horizontal, SettingsStyle.headingGap).frame(minHeight: SettingsStyle.Sheet.appHeight)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("row.app.\(bundle)")
  }

  private func aiMenu(_ bundle: String, name: String) -> some View {
    let binding = Binding(
      get: { model.appAIRule(for: bundle) },
      set: { model.setAppAIRule($0, for: bundle) })
    let inherit = Localized("ตามค่ากลาง", "Use global setting").s
    let title = Localized("ตั้งค่า AI สำหรับ \(name)", "AI settings for \(name)").s
    return Menu {
      Picker(Localized("สำนวน", "Rewrite tone").s, selection: binding.tone) {
        Text(inherit).tag(nil as RewriteTone?)
        ForEach(RewriteTone.allCases, id: \.self) { tone in
          Text(tone.title(thai: Preferences.resolvedLanguage == .thai)).tag(Optional(tone))
        }
      }
      .pickerStyle(.menu)
      Picker(Localized("หลังเรียบเรียงใหม่", "After rewriting").s, selection: binding.rewrite) {
        Text(inherit).tag(nil as AIResultMode?)
        ForEach(AIResultMode.allCases, id: \.self) { mode in
          Text(mode.title).tag(Optional(mode))
        }
      }
      .pickerStyle(.menu)
    } label: {
      Image(
        systemName: binding.wrappedValue == AppAIRule() ? "ellipsis.circle" : "ellipsis.circle.fill"
      )
    }
    .menuStyle(.borderlessButton).menuIndicator(.hidden)
    .frame(width: SettingsStyle.actionSize, height: SettingsStyle.actionSize)
    .help(title).accessibilityLabel(title).accessibilityIdentifier("perAppAI.\(bundle)")
  }
}

struct AppIcon: View {
  let bundle: String

  var body: some View {
    Group {
      if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
      } else {
        Image(systemName: "app.dashed").foregroundStyle(.secondary)
      }
    }
    .frame(width: SettingsStyle.actionSize, height: SettingsStyle.actionSize).accessibilityHidden(
      true)
  }
}
