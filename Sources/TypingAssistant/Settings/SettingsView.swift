import AppKit
import SwiftUI
import TypingAssistantCore

struct SettingsView: View {
  @Bindable var model: SettingsModel
  weak var window: NSWindow?
  struct Confirmation {
    let title: String
    let message: String
    let actionTitle: String
    let role: ButtonRole?
    let confirm: @MainActor () -> Void
  }

  @State var pendingConfirmation: Confirmation?
  @State var showingAppleInfo = false
  @FocusState private var focus: Focus?
  @Namespace private var focusScope
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private enum Focus: Hashable { case search, sidebar }

  private struct PageContent: Equatable {
    let page: SettingsModel.Destination
    let ai: Bool
    let voice: Bool
  }

  var body: some View {
    GeometryReader { geometry in
      HStack(spacing: 0) {
        sidebar.frame(
          width: max(
            SettingsStyle.sidebarMinWidth,
            min(SettingsStyle.sidebarWidth, geometry.size.width - SettingsStyle.contentMinWidth))
        )
        .overlay(alignment: .trailing) { Divider() }
        VStack(spacing: 0) {
          navigation
          Divider()
          ZStack {
            ForEach(model.panes, id: \.self) { pane in
              page(pane)
                .opacity(model.pane == pane ? 1 : 0)
                .allowsHitTesting(model.pane == pane)
                .accessibilityHidden(model.pane != pane)
                .disabled(model.pane != pane)
            }
          }
        }
      }
    }
    .ignoresSafeArea(.container, edges: .top)
    .sheet(item: $model.dialog) { dialog in
      switch dialog {
      case .applications: AppRulesSheet(model: model)
      case .usage: UsageSheet()
      case .mistakes: MistakeSheet()
      case .exceptions: ExceptionsSheet(model: model)
      case .glossary: GlossarySheet()
      }
    }
    .task(id: PageContent(page: model.destination, ai: model.ai, voice: model.voice.enabled)) {
      if model.pane == .localModels { await model.refreshModelLibrary() }
      if model.pane == .ai, model.ai { await model.refreshAppleServices() }
      if model.pane == .voice, model.voice.enabled { model.refreshVoice() }
      if model.pane == .permissions { model.refreshVoiceAccess() }
      if model.pane == .labs {
        model.labs.refresh()
        model.keyboardLab.refresh(checkMenu: true)
      }
    }
    .alert(
      pendingConfirmation?.title ?? "",
      isPresented: Binding(
        get: { pendingConfirmation != nil }, set: { if !$0 { pendingConfirmation = nil } }
      ), presenting: pendingConfirmation
    ) { confirmation in
      Button(confirmation.actionTitle, role: confirmation.role, action: confirmation.confirm)
      Button(Localized("ยกเลิก", "Cancel").s, role: .cancel) {}
    } message: { confirmation in
      Text(confirmation.message)
    }
    .focusScope(focusScope)
    .defaultFocus($focus, .sidebar)
    .onChange(of: model.destination) { _, page in window?.title = page.title }
  }

  private var sidebar: some View {
    let panes = model.matchingPanes
    return VStack(alignment: .leading, spacing: SettingsStyle.controlGap) {
      searchField
        .padding(.horizontal, SettingsStyle.rowGap)
        .padding(.top, SettingsStyle.sidebarTop)

      if panes.isEmpty {
        Text(S.searchNoResults.s)
          .settingsDetail()
          .padding(SettingsStyle.rowGap)
          .accessibilityIdentifier("sidebar.empty")
      } else {
        List(
          selection: Binding<SettingsPane?>(
            get: { panes.contains(model.pane) ? model.pane : nil },
            set: { if let pane = $0 { model.select(pane) } }
          )
        ) {
          ForEach(panes, id: \.self) { pane in
            Label {
              Text(pane.title).accessibilityIdentifier(pane.sidebarID)
            } icon: {
              Image(systemName: pane.symbol)
                .accessibilityHidden(true)
            }
            .frame(minHeight: SettingsStyle.actionSize)
            .tag(pane)
          }
        }
        .id(panes)
        .listStyle(.sidebar)
        .tint(SettingsStyle.cherry)
        .scrollContentBackground(.hidden)
        .focused($focus, equals: .sidebar)
        .accessibilityLabel(Text(S.sectionsLabel.s))
        .accessibilityIdentifier("sidebar")
      }
      Spacer(minLength: 0)
      Button {
        AppVersion.copy()
      } label: {
        HStack(alignment: .lastTextBaseline, spacing: SettingsStyle.iconGap) {
          PimWordmark().frame(width: SettingsStyle.sidebarWordmarkWidth)
          Text(AppVersion.display).font(SettingsStyle.detail).foregroundStyle(
            SettingsStyle.secondary)
        }
        .fixedSize()
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text("Pim \(AppVersion.display)"))
      .help(S.copyVersion.s)
      .accessibilityIdentifier("version")
      .padding([.leading, .bottom], SettingsStyle.sidebarFooterInset)
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .background {
      if reduceTransparency {
        Color(nsColor: .windowBackgroundColor)
      } else {
        VisualEffectBackground(material: .sidebar, blendingMode: .behindWindow, state: .active)
      }
    }
  }

  @ViewBuilder private var searchField: some View {
    let field = HStack(spacing: SettingsStyle.iconGap) {
      Image(systemName: "magnifyingglass")
        .font(SettingsStyle.status)
        .accessibilityHidden(true)
      TextField(S.search.s, text: $model.query)
        .textFieldStyle(.plain)
        .frame(minWidth: 0, maxWidth: .infinity)
        .focused($focus, equals: .search)
        .accessibilityIdentifier("sidebar.search")
        .onSubmit(model.submitSearch)
        .onExitCommand { model.query = "" }
      if !model.query.isEmpty {
        Button {
          model.query = ""
          focus = .search
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(Localized("ล้างคำค้น", "Clear search").s))
        .accessibilityIdentifier("sidebar.clear")
      }
    }
    .foregroundStyle(SettingsStyle.secondary)
    .padding(.horizontal, SettingsStyle.rowGap)
    .padding(.vertical, SettingsStyle.iconGap)

    field.background {
      if !reduceTransparency, #available(macOS 26, *) {
        Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
      } else {
        Capsule().fill(.quaternary)
      }
    }
  }

  private var navigation: some View {
    HStack(spacing: SettingsStyle.rowGap) {
      navigationButtons
      Text(model.destination.title)
        .font(SettingsStyle.title)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("settings.title")
      Spacer()
    }
    .padding(.horizontal, SettingsStyle.inset)
    .frame(height: SettingsStyle.navigationHeight)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(S.navigation.s))
  }

  @ViewBuilder private var navigationButtons: some View {
    let controls = HStack(spacing: SettingsStyle.detailGap) {
      Button(S.back.s, systemImage: "chevron.left", action: model.goBack)
        .accessibilityIdentifier("navigation.back")
        .help(S.back.s)
        .disabled(!model.canGoBack)
      Button(S.forward.s, systemImage: "chevron.right", action: model.goForward)
        .accessibilityIdentifier("navigation.forward")
        .help(S.forward.s)
        .disabled(!model.canGoForward)
    }
    .buttonStyle(.borderless)
    .labelStyle(.iconOnly)
    .padding(.horizontal, SettingsStyle.controlGap)
    .padding(.vertical, SettingsStyle.iconGap)

    if !reduceTransparency, #available(macOS 26, *) {
      controls.glassEffect(.regular.interactive(), in: Capsule())
    } else {
      controls
    }
  }

  private func page(_ pane: SettingsPane) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: SettingsStyle.sectionGap) {
          if pane == .localModels {
            modelLibrary
          } else if pane == .ai && model.destination == .languages {
            modelLanguages
          } else {
            if pane == .shortcuts {
              Text(S.shortcutInstruction.s).settingsDetail()
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(model.groups(for: pane).enumerated()), id: \.offset) { index, group in
              if pane == .ai && index == 0 {
                modelSelection(group)
              } else {
                VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
                  Text(group.title).font(SettingsStyle.heading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings.section.\(index)")
                  VStack(alignment: .leading, spacing: SettingsStyle.rowGap) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { itemIndex, item in
                      if let title = item.subsection {
                        Text(title)
                          .font(SettingsStyle.status).foregroundStyle(SettingsStyle.secondary)
                          .padding(.top, itemIndex == 0 ? 0 : SettingsStyle.headingGap)
                          .accessibilityAddTraits(.isHeader)
                          .accessibilityIdentifier("settings.subsection.\(item.id.rowID)")
                      } else if itemIndex > 0 {
                        Divider()
                          .opacity(0.45)
                          .padding(.leading, SettingsStyle.dividerInset)
                      }
                      row(item)
                        .background {
                          if model.reveal == item.id {
                            Color.accentColor.opacity(0.13)
                          }
                        }
                        .id(item.id)
                    }
                  }
                }
                .padding(SettingsStyle.cardInset)
                .background(
                  .background.secondary,
                  in: RoundedRectangle(cornerRadius: SettingsStyle.cardRadius, style: .continuous)
                )
                .overlay {
                  RoundedRectangle(cornerRadius: SettingsStyle.cardRadius, style: .continuous)
                    .strokeBorder(
                      Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06),
                      lineWidth: SettingsStyle.hairline
                    )
                    .allowsHitTesting(false)
                }
              }
            }
            if pane == .permissions {
              Button(S.openPermissionSetup.s) { model.onShowPermissionSetup() }
                .accessibilityIdentifier("permissions.setup")
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
          }
        }
        .frame(maxWidth: SettingsStyle.pageWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SettingsStyle.inset)
        .padding(.vertical, pane == .ai ? SettingsStyle.cardInset : SettingsStyle.inset)
      }
      .id(pane == .ai ? model.destination : .root(pane))
      .accessibilityIdentifier("settings.page.\(pane.rawValue)")
      .onChange(of: model.revealCount, initial: true) { _, count in
        guard model.pane == pane, let id = model.reveal else { return }
        proxy.scrollTo(id, anchor: .center)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
          if model.revealCount == count { model.clearReveal() }
        }
      }
    }
  }

  func row(_ item: SettingsItem) -> some View {
    HStack(alignment: .top, spacing: SettingsStyle.rowGap) {
      Group {
        if let symbol = item.id.systemSymbol {
          Image(systemName: symbol).foregroundStyle(Color.accentColor)
        } else {
          Image(nsImage: MenuBarIcon.selectionMark).renderingMode(.template)
            .foregroundStyle(colorScheme == .dark ? SettingsStyle.blush : SettingsStyle.cherry)
        }
      }
      .frame(width: SettingsStyle.iconSize, height: SettingsStyle.iconSize)
      .background(
        (item.id == .selectionButton ? SettingsStyle.tint : Color.accentColor).opacity(0.1),
        in: RoundedRectangle(cornerRadius: SettingsStyle.iconRadius)
      )
      .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: SettingsStyle.detailGap) {
        SettingsRowHeader {
          Text(item.title)
            .font(SettingsStyle.label)
            .foregroundStyle(itemEnabled(item.id) ? .primary : .secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilitySortPriority(4)
            .accessibilityIdentifier("row.title")
          HStack(spacing: SettingsStyle.controlGap) {
            controls(item)
          }
          .controlSize(.small)
          .disabled(!itemEnabled(item.id))
        }
        if let detail = item.detail {
          Text(detail).settingsDetail()
            .accessibilitySortPriority(3)
            .accessibilityIdentifier("row.detail")
        }
        if item.id == .labsPimKeyboard, let error = model.keyboardLab.errorMessage {
          Text(error).settingsDetail().accessibilityIdentifier("labs.pimKeyboard.error")
        }
        if item.id == .labsCorrections, model.pane == .labs {
          ForEach(model.labs.recent) { entry in
            Divider().padding(.vertical, SettingsStyle.detailGap)
            RecentCorrectionRow(model: model, entry: entry)
          }
        }
        if item.id == .voiceMicrophone, let access = model.deniedVoiceAccess {
          Button(access.actionTitle) { access.open() }
            .controlSize(.small).accessibilityIdentifier("voice.permission")
        }
        if item.id == .permission {
          permissionRecovery
        }
        if item.id == .screenPermission, model.screenAccess == .needsSettings {
          HStack(spacing: SettingsStyle.controlGap) {
            Text(
              Localized(
                "เปิดสิทธิ์ให้ Pim ในการตั้งค่าระบบ แล้วเปิด Pim ใหม่หาก macOS แจ้ง",
                "Enable Pim in System Settings. Restart Pim if macOS asks."
              ).s
            ).settingsDetail()
            Spacer(minLength: 0)
            Button(S.recheckPermission.s, action: model.recheckScreenAccess)
              .fixedSize().accessibilityIdentifier("screenPermission.row.recheck")
          }
          .controlSize(.small)
          .padding(.top, SettingsStyle.detailGap)
        }
        if let error = model.shortcutError, error.id == item.id {
          Text(error.message).settingsDetail().accessibilityIdentifier("shortcut.error")
        }
        if item.id == .voiceShortcuts || item.id == .voiceShortcut(.twice) {
          voiceShortcutWarning
        }
        if item.id == .voiceShortcut(.single) {
          voiceShortcutHelp
        }
        if case .model(let id) = item.id,
          let entry = model.libraryModel(id)
        {
          modelFootnote(entry)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(item.id.rowID)
  }

  private func itemEnabled(_ id: SettingsItem.ID) -> Bool {
    if case .notice = id { model.noticesEnabled } else { true }
  }

  @ViewBuilder private func controls(_ item: SettingsItem) -> some View {
    switch item.id {
    case .voiceEnabled:
      toggle(item, "voice.enabled", model.voice.enabled, model.setVoiceEnabled)
    case .voiceModelName:
      toggle(item, "voice.modelName", model.showsVoiceModelName, model.setShowsVoiceModelName)
    case .voiceEngine, .voiceLanguage, .voiceMicrophone, .voiceAssets, .voiceShortcuts:
      voiceControl(item)
    case .lomasubModel:
      voiceAssetControls
    case .voiceShortcut(let gesture):
      voiceShortcutControl(gesture, item: item)
    case .labsPimKeyboard, .labsStatus, .labsWebEditors, .labsCorrections, .labsCounts,
      .labsFile:
      labsControl(item)
    case .caps:
      toggle(item, "capsNoDelay", model.caps, model.setCaps)
    case .auto:
      choice(item.title, model.typingMode, set: model.setTypingMode) { $0.title }
        .help(item.help).accessibilityIdentifier("typingMode")
    case .spelling:
      spellingMenu(item)
    case .captureText:
      toggle(item, "captureText.enabled", model.captureText, model.setCaptureText)
    case .captureShortcut:
      Button(S.openShortcuts.s) {
        model.select(.shortcuts)
        model.revealRow(.shortcut(.captureText))
      }.accessibilityIdentifier("captureText.shortcut")
    case .exceptions:
      Button(Localized("แก้ไข…", "Edit…").s) { model.dialog = .exceptions }
        .accessibilityIdentifier("exceptions.open")
    case .glossary:
      Button(Localized("แก้ไข…", "Edit…").s) { model.dialog = .glossary }
        .accessibilityIdentifier("glossary.open")
    case .ai:
      toggle(item, "aiEnabled", model.ai, model.setAI)
    case .selectionButton:
      toggle(item, "ai.selectionButton", model.selectionButton, model.setSelectionButton)
    case .modelName:
      toggle(item, "ai.modelName", model.showsModelName, model.setShowsModelName)
    case .resultPosition:
      choice(item.title, model.resultPosition, set: model.setResultPosition) { $0.title }
        .help(item.help).accessibilityIdentifier("ai.resultPosition")
    case .resultMode(let action):
      choice(
        item.title, model.resultMode(for: action), set: { model.setResultMode($0, for: action) }
      ) {
        $0.title
      }
      .accessibilityIdentifier("ai.resultMode.\(action.rawValue)")
    case .comparison(let action):
      choice(
        item.title, model.comparison(for: action), set: { model.setComparison($0, for: action) }
      ) {
        $0.title
      }
      .accessibilityIdentifier("ai.comparison.\(action.rawValue)")
    case .tone:
      choice(item.title, model.tone, set: model.setTone) {
        $0.title(thai: Preferences.resolvedLanguage == .thai)
      }
      .help(item.help).accessibilityIdentifier("ai.rewriteTone")
    case .checkEnglish:
      toggle(item, "ai.checkEnglish", model.checksEnglish, model.setChecksEnglish)
    case .countMistakes:
      toggle(item, "ai.countMistakes", model.countsMistakes, model.setCountsMistakes)
    case .mistakes:
      Button(Localized("ดูเรื่องที่ผิดบ่อย…", "View repeated mistakes…").s) { model.dialog = .mistakes }
        .accessibilityIdentifier("mistakes.open")
    case .translationTarget:
      TranslationTargetPicker(
        title: item.title,
        thai: Preferences.resolvedLanguage == .thai,
        target: Binding(get: { model.translationTarget }, set: { model.setTranslationTarget($0) })
      )
      .settingsPicker().accessibilityIdentifier("ai.translationTarget")
    case .noticesMaster:
      toggle(item, "notice.enabled", model.noticesEnabled, model.setNoticesEnabled)
    case .notice(let action):
      toggle(item, "notice.\(action.rawValue)", model.showsNotice(for: action)) {
        model.setShowsNotice($0, for: action)
      }
    case .aiModel, .modelMode, .manageModels, .appleModelInfo:
      EmptyView()  // The model pages have their own layout.
    case .model(let id):
      if let entry = model.libraryModel(id) {
        modelControls(entry)
      }
    case .shortcuts:
      Button(S.openShortcuts.s) { model.select(.shortcuts) }
        .accessibilityIdentifier("general.shortcuts")
    case .tutorial:
      Button(Localized("เปิด…", "Open…").s) { model.onShowTutorial() }
        .accessibilityIdentifier("tutorial.open")
    case .apps:
      Button(Localized("จัดการ…", "Manage…").s) { model.dialog = .applications }
        .accessibilityIdentifier("perApp.manage")
        .help(item.help)
    case .usage:
      Button(Localized("ดูสถิติ…", "View statistics…").s) { model.dialog = .usage }
        .accessibilityIdentifier("usage.open")
    case .login:
      toggle(item, "login", model.login, model.setLogin)
    case .language:
      choice(item.title, model.language, set: model.setLanguage) { $0.label.s }
        .help(item.help).accessibilityIdentifier("language")
    case .voicePermission(let access):
      let id = "permission." + access.rawValue
      switch model.voiceAccess[access] {
      case .authorized, .denied:
        permissionControls(
          id: id, granted: model.voiceAccess[access] == .authorized,
          requestTitle: S.openPermission.s, manageLabel: access.actionTitle, action: access.open)
      case .restricted:
        Text(Localized("ถูกจำกัด", "Restricted").s)
          .font(SettingsStyle.status).accessibilityIdentifier(id + ".status")
      case .notDetermined, nil:
        Text(Localized("ขอเมื่อเริ่มใช้", "On first use").s)
          .font(SettingsStyle.status).foregroundStyle(SettingsStyle.secondary)
          .accessibilityIdentifier(id + ".status")
      }
    case .permission:
      permissionControls(
        id: "permission", granted: model.trusted, someApps: model.access == .someApps,
        requestTitle: S.openPermission.s,
        manageLabel: S.accessMoved
          ? Localized(
            "จัดการ System & App Protection Override", "Manage System & App Protection Override"
          ).s
          : Localized("จัดการสิทธิ์การช่วยการเข้าถึง", "Manage Accessibility permission").s,
        action: model.openPermission)
    case .screenPermission:
      permissionControls(
        id: "screenPermission", granted: model.screenAccess == .granted,
        requestTitle: model.screenAccess == .missing
          ? S.requestScreenPermission.s : S.openPermission.s,
        manageLabel: Localized("จัดการสิทธิ์บันทึกหน้าจอ", "Manage Screen Recording permission").s,
        action: model.openScreenPermission)
    case .shortcut(let action):
      let title = model.shortcutTitle(action)
      if model.recording == item.id, Preferences.shortcut(action) != .unassigned {
        Button(S.turnOffShortcut.s) { model.assign(.unassigned, to: item.id) }
          .accessibilityIdentifier(action.rawValue + ".off")
      }
      Button(title) { model.record(item.id) }
        .accessibilityLabel(Text(S.shortcutFor(item.title)))
        .accessibilityValue(
          Text(title == Shortcut.unassigned.title ? Localized("ยังไม่ได้ตั้ง", "Not set").s : title)
        )
        .accessibilityIdentifier(action.rawValue)
        .help(
          model.recording == item.id && model.shortcutError != nil
            ? S.shortcutRejectedHelp.s : item.help)
    case .reset:
      Button(S.resetShortcuts.s) {
        pendingConfirmation = Confirmation(
          title: Localized("คืนค่าปุ่มลัดทั้งหมดใช่ไหม", "Reset all shortcuts?").s,
          message: Localized(
            "ปุ่มที่ตั้งเองและคำสั่งที่ปิดปุ่มลัดไว้จะกลับไปใช้ค่าเริ่มต้น รวมถึงพิมพ์ด้วยเสียง ย้อนกลับไม่ได้",
            "Shortcuts you changed or turned off go back to their defaults, including Voice. You can’t undo this."
          ).s,
          actionTitle: Localized("คืนค่า", "Reset").s, role: .destructive,
          confirm: model.resetShortcuts)
      }
      .accessibilityIdentifier("shortcuts.reset")
    }
  }

  private func removeModelButton(_ entry: LocalModel) -> some View {
    Button(Localized("ย้ายไปถังขยะ", "Move to Trash").s) {
      pendingConfirmation = removalConfirmation(for: entry)
    }
    .disabled(model.models.isBusy(entry))
    .accessibilityIdentifier("models.remove.\(entry.id)")
  }

  @ViewBuilder func modelControls(_ entry: LocalModel, compact: Bool = false) -> some View {
    let id = entry.id
    let state = model.models.state(of: entry)
    HStack(spacing: SettingsStyle.controlGap) {
      switch state {
      case .installed:
        removeModelButton(entry)
        if entry.isPack { importModelButton(entry) }
      case .downloading(let fraction):
        ProgressView(value: fraction)
          .frame(width: SettingsStyle.progressWidth)
          .accessibilityLabel(Text(Localized("กำลังดาวน์โหลด", "Downloading").s))
        Button(Localized("ยกเลิก", "Cancel").s) { model.models.cancel(entry) }
          .accessibilityIdentifier("models.cancel.\(id)")
      case .verifying:
        Text(Localized("กำลังตรวจสอบไฟล์", "Verifying file").s).foregroundStyle(.secondary)
        Button(Localized("ยกเลิก", "Cancel").s) { model.models.cancel(entry) }
          .accessibilityIdentifier("models.cancel.\(id)")
      case .available, .failed, .spaceNeeded:
        let partial = model.models.partialBytes(entry)
        if model.models.installedURL(for: entry) != nil || (partial > 0 && !compact) {
          removeModelButton(entry)
        }
        if entry.isPack {
          importModelButton(entry)
        } else {
          let action = downloadAction(retry: state != .available, resume: partial > 0)
          let size = ByteCountFormatter.string(
            fromByteCount: entry.bytes - partial, countStyle: .file)
          Button(compact ? "\(action) · \(size)…" : "\(action)…") {
            if compact { model.revealRow(.model(entry.id)) }
            pendingConfirmation = downloadConfirmation(for: entry)
          }
          .accessibilityIdentifier("models.download.\(id)")
          .disabled(!model.models.runtimeAvailable || model.models.isBusy(entry))
        }
      }
    }
  }

  private func importModelButton(_ entry: LocalModel) -> some View {
    Button(
      model.models.hasStoredEntry(entry)
        ? Localized("นำเข้าอีกครั้ง…", "Reimport…").s : Localized("นำเข้า…", "Import…").s
    ) { choosePack(entry) }
    .accessibilityIdentifier("models.import.\(entry.id)")
    .disabled(!model.models.runtimeAvailable || model.models.isBusy(entry))
  }

  private func choosePack(_ entry: LocalModel) {
    guard let window else { return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    let instructions = Localized(
      "เลือกโฟลเดอร์ \(entry.id).pimmodel เพื่อคัดลอกและตรวจสอบบน Mac เครื่องนี้",
      "Select the \(entry.id).pimmodel folder to copy and verify on this Mac."
    ).s
    panel.message =
      model.models.hasStoredEntry(entry)
      ? instructions + " " + modelRecoveryMessage : instructions
    panel.prompt = Localized("นำเข้า", "Import").s
    panel.beginSheetModal(for: window) { response in
      guard response == .OK, let url = panel.url else { return }
      model.models.importPack(entry, from: url)
    }
  }

  @ViewBuilder private func modelFootnote(_ entry: LocalModel) -> some View {
    let id = entry.id
    let state = model.models.state(of: entry)
    VStack(alignment: .leading, spacing: SettingsStyle.detailGap) {
      if let status = model.modelLibraryStatus(entry) {
        Text(status).settingsDetail().accessibilityIdentifier("models.status.\(id)")
      }
      HStack(spacing: SettingsStyle.controlGap) {
        Link(entry.license, destination: entry.licenseURL)
          .accessibilityLabel(
            Localized(
              "สัญญาอนุญาต \(entry.title) · \(entry.license)",
              "\(entry.title) license · \(entry.license)"
            ).s
          )
          .accessibilityIdentifier("models.license.\(id)")
        if entry == .chinda4 {
          Link("GGUF Q4_K_M", destination: LocalModel.chinda4Source)
            .accessibilityLabel(Localized("ที่มาของไฟล์ GGUF", "GGUF source").s)
        } else {
          Text(verbatim: entry.isPack ? "Core ML" : "GGUF Q4_K_M")
            .foregroundStyle(SettingsStyle.secondary)
        }
      }.font(SettingsStyle.footnote)
      if !model.models.runtimeAvailable {
        Text(
          Localized(
            "Pim ใช้โมเดลเสริมไม่ได้ เพราะไฟล์ของแอปไม่ครบ ลองติดตั้ง Pim ใหม่",
            "Add-on models can’t run because part of Pim is missing. Try installing Pim again."
          ).s
        )
        .settingsDetail()
      } else if state == .failed {
        Text(
          entry.isPack
            ? Localized(
              "ตรวจสอบโมเดลไม่ผ่าน โปรดนำเข้าไฟล์ต้นฉบับอีกครั้ง",
              "The model could not be verified. Import the original pack again."
            ).s
            : Localized(
              "ดาวน์โหลดหรือตรวจสอบไฟล์ไม่สำเร็จ ลองอีกครั้ง", "Download or verification failed. Try again."
            ).s
        )
        .settingsDetail()
      } else if state == .spaceNeeded {
        Text(
          Localized("พื้นที่ไม่พอ เพิ่มพื้นที่ว่างแล้วลองอีกครั้ง", "Free up space on this Mac and try again.").s
        )
        .settingsDetail()
      } else if model.removalError == id {
        Text(
          Localized(
            "ย้ายโมเดลไปถังขยะไม่สำเร็จ ลองอีกครั้ง", "Couldn’t move the model to the Trash. Try again."
          ).s
        )
        .settingsDetail()
      }
    }
  }

  private func spellingMenu(_ item: SettingsItem) -> some View {
    Menu(model.spellingSummary) {
      ForEach(SpellingLanguage.allCases, id: \.self) { language in
        Toggle(
          language.title,
          isOn: Binding(
            get: { model.isSpellingEnabled(language) },
            set: { model.setSpelling(language, enabled: $0) }
          )
        )
      }
    }
    .settingsMenu()
    .accessibilityLabel(Text(item.title))
    .accessibilityValue(Text(model.spellingSummary))
    .accessibilityIdentifier("spelling")
  }

  func choice<Value: CaseIterable & Hashable>(
    _ title: String, _ get: @autoclosure @escaping @MainActor () -> Value,
    set: @escaping @MainActor (Value) -> Void,
    label: @escaping (Value) -> String
  ) -> some View where Value.AllCases: RandomAccessCollection {
    Picker(title, selection: Binding(get: { get() }, set: { set($0) })) {
      ForEach(Value.allCases, id: \.self) { Text(label($0)).tag($0) }
    }
    .settingsPicker()
  }

  func toggle(
    _ item: SettingsItem, _ id: String, _ isOn: Bool, _ set: @escaping @MainActor (Bool) -> Void
  ) -> some View {
    Toggle(item.title, isOn: Binding(get: { isOn }, set: { set($0) }))
      .toggleStyle(.switch)
      .tint(SettingsStyle.tint)
      .labelsHidden()
      .accessibilityIdentifier(id)
      .help(item.help)
  }

  private func permissionControls(
    id: String, granted: Bool, someApps: Bool = false, requestTitle: String, manageLabel: String,
    action: @escaping @MainActor () -> Void
  ) -> some View {
    let status =
      granted ? S.permissionGranted.s : someApps ? S.permissionSomeApps.s : S.permissionMissing.s
    let color: Color = granted ? .green : .orange
    return HStack(spacing: SettingsStyle.controlGap) {
      HStack(spacing: SettingsStyle.detailGap) {
        Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
          .foregroundStyle(color).accessibilityHidden(true)
        Text(status)
      }
      .font(SettingsStyle.status)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(Text(status))
      .accessibilitySortPriority(2)
      .accessibilityIdentifier("\(id).status")
      Button(granted ? Localized("จัดการ…", "Manage…").s : requestTitle, action: action)
        .accessibilityLabel(Text(granted ? manageLabel : requestTitle))
        .accessibilityIdentifier("\(id).row.open")
    }.fixedSize()
  }

  @ViewBuilder private var permissionRecovery: some View {
    let status = model.access
    if status != .granted {
      HStack(spacing: SettingsStyle.controlGap) {
        switch status {
        case .missing, .someApps:
          Text(
            status == .someApps
              ? S.someAppsOnly.s
              : S.accessMoved
                ? S.addPim.s
                : Localized(
                  "เปิดใช้ Pim ในการตั้งค่าระบบ แล้วกลับมาที่นี่",
                  "Turn on Pim in System Settings, then return here."
                ).s
          ).settingsDetail().accessibilityIdentifier("permission.steps")
          if model.awaitingPermission {
            Spacer(minLength: 0)
            Button(S.recheckPermission.s, action: model.recheck)
              .fixedSize().accessibilityIdentifier("permission.row.recheck")
          }
        case .paused, .stopped:
          Text(
            status == .paused
              ? Localized("พัก Pim อยู่", "Pim is paused").s
              : Localized(
                "ได้รับสิทธิ์แล้ว แต่ปุ่มลัดยังไม่ทำงาน",
                "Access is granted, but shortcuts aren’t working."
              ).s
          )
          .settingsDetail().accessibilityIdentifier("permission.service")
          Spacer(minLength: 0)
          Button(status == .paused ? S.resume.s : Localized("ลองเริ่มอีกครั้ง", "Retry").s) {
            model.recoverInput(ifStill: status)
          }.fixedSize().accessibilityIdentifier(
            status == .paused ? "permission.resume" : "permission.retry")
        case .granted: EmptyView()
        }
      }
      .controlSize(.small)
      .padding(.top, SettingsStyle.detailGap)
    }
  }
}

extension View {
  func settingsDetail() -> some View {
    font(SettingsStyle.detail).foregroundStyle(SettingsStyle.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  func settingsPicker(width: CGFloat = SettingsStyle.pickerWidth) -> some View {
    labelsHidden().pickerStyle(.menu).settingsMenu(width: width)
  }

  @ViewBuilder func settingsMenu(width: CGFloat = SettingsStyle.pickerWidth) -> some View {
    let menu = controlSize(.small)
    if #available(macOS 26, *) {
      menu.buttonSizing(.flexible).frame(width: width, alignment: .trailing)
    } else {
      menu.frame(width: width, alignment: .trailing)
    }
  }
}

/// A row keeps a single set of native controls, even when a long label moves them below it.
private struct SettingsRowHeader: Layout {
  private func measurements(_ width: CGFloat?, _ views: Subviews)
    -> (size: CGSize, label: CGSize, control: CGSize, stacked: Bool)
  {
    let control = views[1].sizeThatFits(.unspecified)
    let ideal = views[0].sizeThatFits(.unspecified)
    let required = ideal.width + SettingsStyle.headingGap + control.width
    let available = width.flatMap { $0.isFinite ? $0 : nil } ?? required
    let stacked = required > available
    let label = stacked ? views[0].sizeThatFits(.init(width: available, height: nil)) : ideal
    let height =
      stacked
      ? label.height + SettingsStyle.controlGap + control.height
      : max(label.height, control.height)
    return (
      CGSize(width: available, height: max(height, SettingsStyle.iconSize)), label, control, stacked
    )
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    measurements(proposal.width, subviews).size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let (_, label, control, stacked) = measurements(bounds.width, subviews)
    let labelY = stacked ? bounds.minY : bounds.midY - label.height / 2
    let x = stacked ? bounds.minX : bounds.maxX - control.width
    let y = stacked ? bounds.maxY - control.height : bounds.midY - control.height / 2
    subviews[0].place(at: CGPoint(x: bounds.minX, y: labelY), proposal: .init(label))
    subviews[1].place(at: CGPoint(x: x, y: y), proposal: .init(control))
  }
}
