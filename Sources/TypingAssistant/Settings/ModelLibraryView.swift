import SwiftUI

extension SettingsView {
  func downloadConfirmation(for entry: LocalModel) -> Confirmation {
    let message = modelDownloadMessage(entry)
    let preservesFiles = model.models.hasStoredEntry(entry)
    return Confirmation(
      title: Localized("ดาวน์โหลด \(entry.title) หรือไม่", "Download \(entry.title)?").s,
      message: preservesFiles ? message + " " + modelRecoveryMessage : message,
      actionTitle: Localized("ดาวน์โหลด", "Download").s, role: nil
    ) { [model] in model.models.install(entry) }
  }

  var modelRecoveryMessage: String {
    Localized(
      "Pim เก็บไฟล์เดิมที่ตรวจสอบไม่ผ่านไว้ข้างไฟล์ใหม่ โดยขึ้นต้นชื่อด้วย Preserved-",
      "Pim keeps unverified originals beside the new files with names starting with Preserved-."
    ).s
  }

  private func trashConfirmation(
    title: String, bytes: Int64, impact: String?, confirm: @escaping @MainActor () -> Void
  ) -> Confirmation {
    let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    let message = Localized(
      "ย้ายไฟล์ขนาด \(size) พื้นที่จะคืนเมื่อเทถังขยะ",
      "Moves \(size) to the Trash. Empty the Trash to reclaim space."
    ).s
    return Confirmation(
      title: title, message: [message, impact].compactMap { $0 }.joined(separator: " "),
      actionTitle: Localized("ย้ายไปถังขยะ", "Move to Trash").s, role: .destructive,
      confirm: confirm)
  }

  private var voiceRemovalConfirmation: Confirmation {
    let fallback = Localized(
      "หลังย้ายไฟล์สำเร็จ Pim จะเลือก Apple Speech สำหรับพิมพ์ด้วยเสียง",
      "Pim will select Apple Speech for dictation after moving the files."
    ).s
    return trashConfirmation(
      title: Localized("ย้ายไฟล์ Lomasub ไปถังขยะหรือไม่", "Move the Lomasub files to the Trash?").s,
      bytes: model.voiceAssets.installedBytes,
      impact: model.voice.engine == .lomasub ? fallback : nil
    ) { [model] in Task { await model.removeVoiceAssets() } }
  }

  func removalConfirmation(for entry: LocalModel) -> Confirmation {
    let impact =
      model.selectedForWork(entry)
      ? Localized(
        "งานที่เลือกโมเดลนี้จะใช้ Apple ตามที่รองรับ",
        "Tasks using this model will use Apple where supported."
      ).s
      : model.models.isSavedForCustom(entry.id)
        ? Localized(
          "ตัวเลือกที่บันทึกในโหมดกำหนดเองจะกลับไปใช้ Apple",
          "Saved Custom choices for this model will switch to Apple."
        ).s : nil
    return trashConfirmation(
      title: Localized("ย้าย \(entry.title) ไปถังขยะหรือไม่", "Move \(entry.title) to the Trash?").s,
      bytes: model.models.installedBytes(entry) + model.models.partialBytes(entry), impact: impact
    ) { [model] in Task { await model.remove(entry) } }
  }

  private func modelDownloadMessage(_ entry: LocalModel) -> String {
    let size = ByteCountFormatter.string(
      fromByteCount: entry.bytes - model.models.partialBytes(entry), countStyle: .file)
    if model.models.cleanupCandidate(entry) {
      return Localized(
        "ใช้พื้นที่ \(size) เลือกโมเดลนี้ในโหมดกำหนดเองก่อนปิดการตั้งค่า หากไม่มีงานเลือกไว้ Pim จะย้ายไฟล์ที่ตรวจแล้วไปถังขยะ",
        "Requires \(size). Choose this model in Custom before closing Settings to keep it. Pim moves verified unassigned downloads to the Trash."
      ).s
    }
    if entry == .chinda4 && model.modelMode == .recommended {
      return Localized(
        "ใช้พื้นที่ \(size) เมื่อติดตั้งแล้ว Pim จะเลือกใช้โมเดลนี้เอง",
        "Requires \(size). Pim will use this model once it is installed."
      ).s
    }
    return Localized(
      "ใช้พื้นที่ \(size) เมื่อติดตั้งแล้วเลือกใช้ได้ในโหมดกำหนดเอง",
      "Requires \(size). After installation, choose this model in Custom."
    ).s
  }

  var modelLibrary: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
      HStack {
        Text(Localized("บริการของ Apple", "Apple services").s).font(SettingsStyle.heading)
        Spacer()
        let refresh = Localized("ตรวจโมเดลทั้งหมดอีกครั้ง", "Refresh all models").s
        Button(refresh, systemImage: "arrow.clockwise") {
          Task { await model.refreshModelLibrary() }
        }
        .labelStyle(.iconOnly)
        .help(refresh)
        .disabled(model.apple.checking)
        .accessibilityIdentifier("models.refresh")
      }
      VStack(alignment: .leading, spacing: SettingsStyle.headingGap) {
        if model.ai {
          translationService
          modelDivider
          foundationService
        }
        if model.ai && model.voice.enabled { modelDivider }
        if model.voice.enabled { speechService }
      }.modelCard().id(SettingsItem.ID.appleModelInfo)
      HStack {
        Text(Localized("โมเดลเสริม", "Add-on models").s).font(SettingsStyle.heading).fixedSize()
        Spacer()
        Text(model.storage).settingsDetail().multilineTextAlignment(.trailing)
      }.padding(.top, SettingsStyle.controlGap)
      if model.ai && model.models.cleanupFailed {
        Text(
          Localized(
            "Pim ลบไฟล์โมเดลที่ไม่ได้ใช้บางรุ่นไม่สำเร็จ",
            "Pim couldn’t remove one or more unused models."
          ).s
        )
        .settingsDetail().accessibilityIdentifier("models.cleanup")
      }
      let installed = Set(model.installedModels.map(\.id))
      let options = model.addOns()
      let installedItems = options.filter {
        if case .model(let id) = $0.id { return installed.contains(id) }
        return $0.id == .lomasubModel && model.voiceAssets.hasStoredFiles
      }
      if !installedItems.isEmpty {
        inventoryRows(
          Localized("ในเครื่องนี้", "On this Mac").s, items: installedItems
        ).modelCard()
      }
      let available = options.filter { item in !installedItems.contains { $0.id == item.id } }
      if !available.isEmpty {
        inventoryRows(
          Localized("ดาวน์โหลดและนำเข้า", "Downloads and imports").s, items: available
        ).modelCard()
      }
    }
  }

  private var speechService: some View {
    HStack {
      VStack(alignment: .leading, spacing: SettingsStyle.detailGap) {
        Label(VoiceEngine.apple.title, systemImage: "mic")
          .font(SettingsStyle.label)
        Text(model.appleSpeechDescription).settingsDetail()
      }
      Spacer()
      Button(Localized("ตั้งค่าเสียง…", "Voice Settings…").s) { model.select(.voice) }
        .accessibilityIdentifier("models.apple.speech.settings")
    }
    .accessibilityElement(children: .contain).accessibilityIdentifier("models.apple.speech")
  }

  @ViewBuilder var voiceAssetControls: some View {
    let assets = model.voiceAssets
    if assets.status == .downloading {
      ProgressView().controlSize(.small).accessibilityLabel(
        Localized("กำลังดาวน์โหลด", "Downloading").s)
      Button(Localized("ยกเลิก", "Cancel").s) { assets.cancel() }
        .help(
          Localized(
            "ลบเฉพาะไฟล์ที่ยังไม่เสร็จ เก็บไฟล์เสียงที่เสร็จแล้วไว้",
            "Remove only unfinished files and keep completed voice files."
          ).s
        )
        .accessibilityIdentifier("voice.assets.cancel")
    } else {
      if [.notInstalled, .failed, .spaceNeeded].contains(assets.status) {
        let action = downloadAction(
          retry: assets.status != .notInstalled, resume: assets.partialBytes > 0)
        Button(assets.hasStoredFiles ? "\(action)…" : action) {
          if assets.hasStoredFiles {
            pendingConfirmation = Confirmation(
              title: Localized("ดาวน์โหลดไฟล์ Lomasub หรือไม่", "Download Lomasub files?").s,
              message: modelRecoveryMessage, actionTitle: action, role: nil
            ) { assets.prepare() }
          } else {
            assets.prepare()
          }
        }
        .accessibilityIdentifier("voice.assets.download")
        .disabled(assets.isBusy)
      }
      if assets.installedBytes > 0 {
        Button(Localized("ย้ายไปถังขยะ", "Move to Trash").s) {
          pendingConfirmation = voiceRemovalConfirmation
        }
        .accessibilityIdentifier("voice.assets.remove")
        .disabled(assets.isBusy)
      }
    }
  }

  func downloadAction(retry: Bool, resume: Bool) -> String {
    if retry { return Localized("ลองอีกครั้ง", "Retry").s }
    return resume
      ? Localized("ดาวน์โหลดต่อ", "Resume").s : Localized("ดาวน์โหลด", "Download").s
  }

  private func inventoryRows(_ title: String, items: [SettingsItem]) -> some View {
    VStack(alignment: .leading, spacing: SettingsStyle.rowGap) {
      Text(title).font(SettingsStyle.heading).accessibilityAddTraits(.isHeader)
      ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
        if index > 0 { modelDivider }
        row(item)
          .background { if model.reveal == item.id { Color.accentColor.opacity(0.13) } }
          .id(item.id)
      }
    }
  }

  private func serviceStatus(_ text: String, available: Bool) -> some View {
    HStack(spacing: SettingsStyle.detailGap) {
      Image(systemName: available ? "checkmark.circle" : "exclamationmark.circle")
        .foregroundStyle(available ? .green : .orange).accessibilityHidden(true)
      Text(text).font(SettingsStyle.status)
    }
  }

  private func serviceLine(_ name: String, _ status: String) -> some View {
    HStack {
      Text(name)
      Spacer()
      Text(status).font(SettingsStyle.status).multilineTextAlignment(.trailing)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func settingsButton(_ title: String, _ pane: String) -> some View {
    Button(title) {
      if let url = URL(string: "x-apple.systempreferences:\(pane)") {
        NSWorkspace.shared.open(url)
      }
    }
  }

  private var translationService: some View {
    let apple = model.apple
    let pairs = ModelTask.translation.routes.map(apple.pair)
    let ready = pairs.allSatisfy(\.available)
    let pending = pairs.allSatisfy { $0.standard == .checking }
    let old = pairs.first?.standard == .oldSystem
    let status: String = {
      if apple.checking && !ready { return AppleServices.Pack.checking.title }
      if ready {
        if pairs.allSatisfy({ $0.fast != .ready && $0.standard == .ready }) {
          return Localized("พร้อมแปลแบบปกติ", "Standard ready").s
        }
        return Localized("พร้อมแปล", "Ready").s
      }
      if pairs.contains(where: \.available) { return Localized("พร้อมทิศทางเดียว", "One way only").s }
      return pairs.first?.standard.title ?? AppleServices.Pack.unknown.title
    }()
    return VStack(alignment: .leading, spacing: SettingsStyle.iconGap) {
      HStack {
        taskTitle(.translation, service: SettingsModel.appleTranslation)
        Spacer()
        if pending || (apple.checking && !ready) {
          Text(status).settingsDetail()
        } else {
          serviceStatus(status, available: ready)
        }
      }
      VStack(alignment: .leading, spacing: SettingsStyle.iconGap) {
        if old {
          Text(
            Localized(
              "ต้องใช้ macOS 15 ขึ้นไป ตรวจหาการอัปเดตหรือเลือกโมเดลเสริม",
              "Requires macOS 15 or later. Check for updates or choose an add-on."
            ).s
          ).settingsDetail()
        } else {
          if !pending {
            ForEach(ModelTask.translation.routes, id: \.self) { route in
              serviceLine(route.languageLabel, apple.pair(route).title)
            }
          }
          if pairs.contains(where: { $0.standard == .unsupported }) {
            Text(
              Localized(
                "หาก Apple ไม่รองรับคู่ภาษานี้ ให้เลือก ChindaMT 4B",
                "Choose ChindaMT 4B for pairs Apple doesn’t support."
              ).s
            ).settingsDetail()
          } else if pairs.first?.fast == .oldSystem {
            Text(
              Localized(
                "การแปลแบบเร็วต้องใช้ macOS 26.4 ขึ้นไป",
                "Fast translation requires macOS 26.4 or later."
              ).s
            ).settingsDetail()
          }
          if apple.preparationFailed {
            Text(
              Localized(
                "ยังเตรียมชุดภาษาไม่ได้ ตรวจอีกครั้งหรือลองใหม่ภายหลัง",
                "Couldn’t prepare the languages. Check again or retry later."
              ).s
            ).settingsDetail()
          }
        }
        HStack(spacing: SettingsStyle.controlGap) {
          if old {
            settingsButton(
              Localized("รายการอัปเดตซอฟต์แวร์…", "Software Update…").s,
              "com.apple.Software-Update-Settings.extension")
          } else if let request = apple.missing {
            Button(
              request.fast
                ? Localized("เตรียมการแปลแบบเร็ว…", "Prepare fast translation…").s
                : Localized("ดาวน์โหลดชุดภาษา…", "Download language packs…").s
            ) {
              Task { await apple.prepare(request) }
            }.disabled(apple.preparing != nil).accessibilityIdentifier("models.translation.prepare")
          } else {
            settingsButton(
              Localized("จัดการชุดภาษา…", "Manage languages…").s,
              "com.apple.systempreferences.InternationalSettingsExtension"
            )
            .help(
              Localized("ภาษาและภูมิภาค → การแปลภาษา", "Language & Region → Translation Languages").s)
          }
          if apple.preparing != nil {
            Text(Localized("กำลังเตรียม…", "Preparing…").s).settingsDetail()
          }
        }.controlSize(.small)
      }.padding(.leading, SettingsStyle.dividerInset)
    }.accessibilityElement(children: .contain).accessibilityIdentifier("models.apple.translation")
  }

  private var foundationService: some View {
    let status = model.apple.foundation
    let supported = { (value: Bool) in
      value
        ? Localized("รองรับ", "Supported").s
        : Localized("Apple ยังไม่ระบุว่ารองรับ", "Not listed by Apple").s
    }
    return VStack(alignment: .leading, spacing: SettingsStyle.iconGap) {
      HStack {
        taskTitle(.rewrite, service: SettingsModel.appleFoundation)
        Spacer()
        serviceStatus(status.title, available: status.available)
      }
      VStack(alignment: .leading, spacing: SettingsStyle.iconGap) {
        if case .ready(let thai, let english) = status {
          let variant = AppleFoundationAI.modelDisplayName
          if variant != SettingsModel.appleFoundation {
            serviceLine(Localized("โมเดลบนเครื่อง", "On-device model").s, variant)
          }
          serviceLine(ModelRoute.rewriteEnglish.languageLabel, supported(english))
          serviceLine(ModelRoute.rewriteThai.languageLabel, supported(thai))
        }
        Text(status.detail).settingsDetail()
        HStack(spacing: SettingsStyle.controlGap) {
          if status == .ineligible || status == .oldSystem {
            Button(Localized("ดูโมเดลเสริม", "View add-ons").s) {
              model.revealRow(.model(LocalModel.chinda4.id))
            }
          } else {
            settingsButton(
              Localized("ตั้งค่า Apple Intelligence…", "Apple Intelligence settings…").s,
              "com.apple.Siri-Settings.extension")
          }
        }.controlSize(.small)
      }.padding(.leading, SettingsStyle.dividerInset)
    }.accessibilityElement(children: .contain).accessibilityIdentifier("models.apple.foundation")
  }
}
