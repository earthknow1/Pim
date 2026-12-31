import AppKit
import SwiftUI

extension SettingsStyle {
  enum Setup {
    /// The first card says more from macOS 27.3.
    static var size: CGSize { CGSize(width: 600, height: S.accessMoved ? 530 : 482) }
    static let header = Font.system(size: 25, weight: .bold)
    static let name = Font.system(size: 15, weight: .semibold)
    static let icon: CGFloat = 70
    static let wordmarkWidth: CGFloat = 65
    static let badge: CGFloat = 40
    static let badgeRadius: CGFloat = 10
    static let cardHeight: CGFloat = 86
    static let horizontalInset: CGFloat = 46
    static let topInset: CGFloat = 32
    static let cardGap: CGFloat = 14
    static let shadow: CGFloat = 12
  }
}

/// A key that is still held down from the practice must not answer the question for permission.
@MainActor final class PermissionSetupWindow: NSWindow {
  override func sendEvent(_ event: NSEvent) {
    if event.type != .keyDown || !event.isARepeat { super.sendEvent(event) }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    event.type == .keyDown && event.isARepeat || super.performKeyEquivalent(with: event)
  }
}

@MainActor final class PermissionSetup: NSObject, NSWindowDelegate {
  enum Launch { case firstRun, settings, background }

  private static let firstLaunchKey = "hasSeenPermissionSetup"

  static func firstLaunch(defaults: UserDefaults = .standard) -> Bool {
    !defaults.bool(forKey: firstLaunchKey)
  }

  static func launch(
    model: SettingsModel, requestedSettings: Bool, defaults: UserDefaults = .standard
  ) -> Launch {
    let trusted = model.readAccess() == .allApps
    // Not marked yet, so a first run that is cut off begins again next time.
    if !requestedSettings, !trusted, firstLaunch(defaults: defaults) { return .firstRun }
    finishFirstRun(defaults: defaults)
    if requestedSettings || !trusted { return .settings }
    return model.inputStatus().running ? .background : .settings
  }

  static func finishFirstRun(defaults: UserDefaults = .standard) {
    defaults.set(true, forKey: firstLaunchKey)
  }

  private let model: SettingsModel
  private(set) var window: NSWindow?
  var activate: @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) }

  init(model: SettingsModel) {
    self.model = model
  }

  func show(firstRun: Bool = false) {
    model.setup = firstRun ? .firstRun : .all
    present()
  }

  /// Shows an open window again as it was left.
  @discardableResult func bringBack() -> Bool {
    guard let window else { return false }
    present()
    window.orderFrontRegardless()
    return true
  }

  private func present() {
    model.recheck()
    if window == nil {
      let window = PermissionSetupWindow(
        contentRect: NSRect(origin: .zero, size: SettingsStyle.Setup.size),
        styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.isRestorable = false
      window.titlebarAppearsTransparent = true
      window.titleVisibility = .hidden
      window.title = Localized("ตั้งค่า Pim", "Set Up Pim").s
      window.setAccessibilityIdentifier("permissions.window")
      window.standardWindowButton(.miniaturizeButton)?.isHidden = true
      window.standardWindowButton(.zoomButton)?.isHidden = true
      window.delegate = self
      let host = NSHostingView(
        rootView: PermissionSetupView(model: model) { [weak window] in
          window?.performClose(nil)
        })
      host.sizingOptions = []
      host.safeAreaRegions = []
      window.contentView = host
      window.center()
      self.window = window
    }
    activate()
    window?.makeKeyAndOrderFront(nil)
  }

  func windowDidBecomeKey(_ notification: Notification) { model.recheck() }

  /// The first close without the permission says once what works without it.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard model.setup == .firstRun, !model.trusted else { return true }
    model.setup = .declined
    Self.finishFirstRun()
    return false
  }

  func windowWillClose(_ notification: Notification) {
    window = nil
    guard model.setup != .all else { return }
    Self.finishFirstRun()
    model.setup = .all
  }
}

struct PermissionSetupView: View {
  let model: SettingsModel
  var height: CGFloat? = SettingsStyle.Setup.size.height
  let close: () -> Void
  @Environment(\.colorScheme) private var scheme

  private static let accessibilityCard = "setup.accessibility"
  private var firstRun: Bool { model.setup != .all }
  private var declined: Bool { model.setup == .declined && !model.trusted }

  private var title: String {
    if !firstRun { return Localized("ตั้งค่าสิทธิ์ให้ Pim", "Set up Pim on your Mac").s }
    if model.trusted {
      return model.missingKeyboard == nil && model.access != .stopped
        ? Localized("Pim พร้อมใช้แล้ว", "Pim is ready").s
        : Localized("Pim เกือบพร้อมแล้ว", "Pim is almost ready").s
    }
    return declined
      ? Localized("Pim ยังไม่ทำงานในแอปอื่น", "Pim isn’t on in other apps yet").s
      : Localized("ให้ Pim ช่วยในแอปอื่นด้วย", "Use Pim in your other apps").s
  }

  private var heading: some View {
    HStack(spacing: 0) {
      if let name = title.range(of: "Pim") {
        Text(title[..<name.lowerBound])
        PimWordmark().frame(width: SettingsStyle.Setup.wordmarkWidth)
        Text(title[name.upperBound...])
      } else {
        Text(title)
      }
    }
    .font(SettingsStyle.Setup.header)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(title))
    .accessibilityAddTraits(.isHeader)
    .accessibilityIdentifier("setup.heading")
  }

  private var instruction: String {
    if model.access == .someApps {
      return Localized(
        "Pim ยังไม่ได้รับอนุญาตให้ใช้กับทุกแอป ปุ่มลัดจึงใช้ไม่ได้",
        "Pim isn’t allowed for all apps, so shortcuts won’t work."
      ).s
    }
    if !model.trusted {
      if S.accessMoved {
        return Localized(
          "เพิ่ม Pim ในการตั้งค่าระบบเพื่อเริ่มใช้งาน",
          "Add Pim in System Settings to start using it."
        ).s
      }
      return Localized(
        "เปิดการช่วยการเข้าถึงในการตั้งค่าระบบเพื่อเริ่มใช้ Pim",
        "Allow Accessibility in System Settings to start using Pim."
      ).s
    }
    if firstRun {
      if model.access == .stopped { return S.stopped.s }
      if model.missingKeyboard != nil {
        return Localized(
          "อนุญาตแล้ว เหลือเพิ่มแป้นพิมพ์ด้านล่าง", "Allowed. Now add the keyboard below."
        ).s
      }
      let shortcut = Preferences.shortcut(.layout)
      guard shortcut != .unassigned else {
        return Localized(
          "ตั้งปุ่มลัดแก้ข้อความได้ที่การตั้งค่า → ปุ่มลัด",
          "Set a shortcut to fix text in Settings → Shortcuts."
        ).s
      }
      return Localized(
        "พิมพ์ผิดแป้นเมื่อไหร่ กด %@ ตรงที่พิมพ์ได้เลย",
        "Typed in the wrong layout? Press %@ right where you type."
      )(shortcut.title)
    }
    guard model.usesScreen else {
      return Localized("Pim มีสิทธิ์ที่ต้องใช้แล้ว", "Pim has the access it needs.").s
    }
    if model.screenAccess == .granted {
      return Localized("อนุญาตทั้งสองรายการแล้ว", "Both permissions are granted.").s
    }
    if model.screenAccess == .needsSettings {
      return Localized(
        "เปิดการบันทึกหน้าจอให้ Pim เพื่ออ่านข้อความจากหน้าจอ",
        "Turn on Screen Recording so Pim can read text on the screen."
      ).s
    }
    return Localized(
      "เปิดการบันทึกหน้าจอได้ภายหลัง เมื่อต้องการให้ Pim อ่านข้อความจากหน้าจอ",
      "You can allow Screen Recording later, when you want Pim to read text on the screen."
    ).s
  }

  var settingsHint: String {
    // The steps for access to other apps would be wrong on the Screen Recording page.
    let onScreenPage = model.openedPermission == .screen && model.screenAccess == .needsSettings
    if !model.trusted, !onScreenPage {
      if model.access == .someApps { return S.addPimAgain.s }
      if S.accessMoved { return S.addPim.s }
    }
    return Localized(
      "เปิดสวิตช์ Pim แล้วเปิดแอปใหม่หาก macOS แจ้ง",
      "Turn on Pim and restart it if macOS asks."
    ).s
  }

  var body: some View {
    VStack(spacing: 0) {
      systemIcon("com.apple.systempreferences", fallback: "gearshape.fill")
        .frame(width: SettingsStyle.Setup.icon, height: SettingsStyle.Setup.icon)
        .accessibilityHidden(true)
      heading.padding(.top, SettingsStyle.detailGap)
      if declined {
        declinedText
        Spacer(minLength: SettingsStyle.controlGap)
      } else {
        steps
      }
      buttons
    }
    .padding(.top, SettingsStyle.Setup.topInset)
    .frame(width: SettingsStyle.Setup.size.width, height: height)
    .background(.regularMaterial)
    .ignoresSafeArea()
    .onChange(of: spoken) { _, text in
      if firstRun { Announcement.post(text, interrupts: false) }
    }
  }

  /// What VoiceOver reads when the step changes, because its cursor stays on a button.
  var spoken: String {
    let text =
      declined ? [title, withoutPermission] + stillWorks + [wayBack] : [title, instruction]
    // Between the names of two pages an arrow is no key.
    return Announcement.spoken(text.joined(separator: ". ").replacing(" → ", with: ", "))
  }

  private var withoutPermission: String {
    let text = Localized(
      "ถ้ายังไม่อนุญาต จะแก้ข้อความ แปล หรือพิมพ์ด้วยเสียงในแอปอื่นไม่ได้",
      "Without the permission, Pim can’t fix text, translate or dictate in other apps."
    ).s
    guard let keyboard = model.missingKeyboard else { return text }
    return text + " "
      + Localized(
        "การแก้ข้อความต้องมีแป้นพิมพ์ %@ ด้วย เพิ่มได้ที่การตั้งค่าระบบ → แป้นพิมพ์",
        "Fixing text also needs the %@ keyboard from System Settings → Keyboard."
      )(keyboard)
  }

  var stillWorks: [String] {
    var items = [
      Localized(
        "ฝึกแก้ข้อความที่พิมพ์ผิดแป้นได้ที่ “%@” ในเมนู P",
        "Practice fixing text typed in the wrong layout in “%@” in the P menu."
      )(Tutorial.windowTitle.s)
    ]
    if model.caps {
      items.append(
        Localized(
          "Caps Lock ไวขึ้นขณะเปิด Pim ปิดได้ที่การตั้งค่า → ทั่วไป",
          "Caps Lock is faster while Pim is open. Turn this off in Settings → General."
        ).s)
    }
    return items
  }

  var wayBack: String {
    Localized(
      "เปลี่ยนใจเมื่อไหร่ กด P บนแถบเมนู แล้วเลือก “%@”",
      "Changed your mind? Click P in the menu bar, then choose “%@”."
    )(S.openPermissionMenu.s)
  }

  private var declinedText: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.sectionGap) {
      Text(withoutPermission).accessibilityIdentifier("setup.declined")
      VStack(alignment: .leading, spacing: SettingsStyle.controlGap) {
        Text(Localized("ที่ยังใช้ได้", "What still works").s).font(SettingsStyle.heading)
        ForEach(stillWorks, id: \.self) { item in
          HStack(alignment: .firstTextBaseline, spacing: SettingsStyle.controlGap) {
            Image(systemName: "checkmark").accessibilityHidden(true)
            Text(item)
          }
        }
      }
      Text(wayBack).foregroundStyle(SettingsStyle.secondary)
    }
    .font(SettingsStyle.label)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, SettingsStyle.Setup.topInset)
    .padding(.horizontal, SettingsStyle.Setup.horizontalInset)
  }

  private var buttons: some View {
    HStack {
      if !model.trusted {
        Button(declined ? S.done.s : Localized("ไว้ทีหลัง", "Set Up Later").s, action: close)
          .keyboardShortcut(.cancelAction).accessibilityIdentifier("setup.later")
      }
      Spacer()
      if declined {
        Button(allowTitle(asked: model.awaitingPermission)) {
          model.setup = .firstRun
          model.openPermission()
        }
        .keyboardShortcut(.defaultAction).accessibilityIdentifier("setup.allow")
      } else if !firstRun || model.trusted {
        Button(S.done.s, action: close)
          .keyboardShortcut(.defaultAction).disabled(!model.trusted)
          .accessibilityIdentifier("setup.done")
      }
    }
    .controlSize(.large).padding(SettingsStyle.cardInset)
  }

  private func allowTitle(asked: Bool) -> String {
    asked
      ? Localized("เปิดการตั้งค่า", "Open Settings").s : Localized("อนุญาต", "Allow").s
  }

  private var footnote: String? {
    if !firstRun {
      guard model.voice.enabled else { return nil }
      return Localized(
        "Pim จะขอใช้ไมโครโฟนเมื่อเริ่มพิมพ์ด้วยเสียงครั้งแรก",
        "Pim asks for microphone access the first time you dictate."
      ).s
    }
    return model.trusted
      ? Localized(
        "พิมพ์ด้วยเสียง แปล และคัดลอกจากจอ เปิดเพิ่มได้ที่การตั้งค่า",
        "Dictation, translation and Capture Text can be turned on in Settings."
      ).s
      : Localized(
        "Pim แก้ข้อความบน Mac เครื่องนี้ ไม่ส่งออกไปไหน และไม่บันทึกสิ่งที่คุณพิมพ์ เว้นแต่คุณอนุญาตเอง",
        "Pim fixes text on this Mac. It never sends what you type, and saves it only if you say so."
      ).s
  }

  private var steps: some View {
    VStack(spacing: 0) {
      Text(instruction)
        .font(SettingsStyle.label)
        .foregroundStyle(SettingsStyle.secondary)
        .padding(.top, SettingsStyle.controlGap)

      VStack(spacing: SettingsStyle.Setup.cardGap) {
        card(
          title: S.permissionGroup.s,
          detail: S.permissionDetail.s,
          id: Self.accessibilityCard, granted: model.trusted,
          needsSettings: model.awaitingPermission, action: model.openPermission
        ) {
          Image(systemName: "accessibility").resizable().scaledToFit()
            .padding(SettingsStyle.iconGap).foregroundStyle(.white)
            .background(
              .blue.gradient, in: RoundedRectangle(cornerRadius: SettingsStyle.Setup.badgeRadius))
        }
        if let keyboard = model.missingKeyboard {
          card(
            title: Localized("แป้นพิมพ์ %@", "%@ keyboard")(keyboard),
            detail: Localized(
              "กด “แก้ไข…” ข้างแหล่งป้อนเข้า แล้วกด + เพื่อเพิ่ม",
              "Click Edit… next to Input Sources, then + to add it."
            ).s,
            id: "setup.keyboard", granted: false, needsSettings: true,
            label: Localized("เปิดการตั้งค่าแป้นพิมพ์", "Open Keyboard Settings").s,
            action: model.openKeyboardSettings
          ) {
            Image(systemName: "keyboard").resizable().scaledToFit()
              .padding(SettingsStyle.iconGap).foregroundStyle(.white)
              .background(
                .gray.gradient, in: RoundedRectangle(cornerRadius: SettingsStyle.Setup.badgeRadius))
          }
        }
        if !firstRun, model.usesScreen {
          card(
            title: S.screenPermission.s, detail: model.screenPermissionDetail,
            id: "setup.screen", granted: model.screenAccess == .granted,
            needsSettings: model.screenAccess == .needsSettings, action: model.openScreenPermission
          ) {
            systemIcon("com.apple.screenshot.launcher", fallback: "camera.viewfinder")
          }
        }
      }
      .padding(.top, SettingsStyle.Setup.topInset)
      .padding(.horizontal, SettingsStyle.Setup.horizontalInset)
      Spacer(minLength: SettingsStyle.controlGap)
      if model.awaitingPermission || model.access == .someApps
        || !firstRun && model.usesScreen && model.screenAccess == .needsSettings
        || model.trusted && model.missingKeyboard != nil
      {
        HStack(spacing: SettingsStyle.controlGap) {
          if !model.trusted || !firstRun { Text(settingsHint).settingsDetail() }
          Button(S.recheckPermission.s, action: model.recheck)
            .controlSize(.small).accessibilityIdentifier("setup.recheck")
        }
      } else if let footnote {
        Text(footnote).settingsDetail()
      }
      Spacer(minLength: SettingsStyle.controlGap)
    }
  }

  private func systemIcon(_ id: String, fallback: String) -> some View {
    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    let image = url.map { Image(nsImage: NSWorkspace.shared.icon(forFile: $0.path)) }
    return (image ?? Image(systemName: fallback)).resizable().scaledToFit()
  }

  private func card(
    title: String, detail: String, id: String, granted: Bool, needsSettings: Bool,
    label: String? = nil, action: @escaping () -> Void, @ViewBuilder icon: () -> some View
  ) -> some View {
    HStack(spacing: SettingsStyle.cardInset) {
      icon().frame(width: SettingsStyle.Setup.badge, height: SettingsStyle.Setup.badge)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: SettingsStyle.detailGap) {
        Text(title).font(SettingsStyle.Setup.name)
        Text(detail).font(SettingsStyle.label).foregroundStyle(SettingsStyle.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      if granted {
        HStack(spacing: SettingsStyle.detailGap) {
          Text(S.permissionGranted.s)
          Image(systemName: "checkmark").accessibilityHidden(true)
        }
        .font(SettingsStyle.heading).fixedSize()
        .accessibilityElement(children: .combine).accessibilityIdentifier(id + ".granted")
      } else {
        Button(allowTitle(asked: needsSettings), action: action)
          .keyboardShortcut(firstRun && id == Self.accessibilityCard ? .defaultAction : nil)
          .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
          .fixedSize().accessibilityLabel(
            Text(label ?? Localized("อนุญาต \(title)", "Allow \(title)").s)
          )
          .accessibilityIdentifier(id + ".allow")
      }
    }
    .padding(.horizontal, SettingsStyle.sectionGap)
    .padding(.vertical, SettingsStyle.controlGap)
    .frame(minHeight: SettingsStyle.Setup.cardHeight)
    .background {
      RoundedRectangle(cornerRadius: SettingsStyle.inset, style: .continuous)
        .fill(.background.secondary)
        .shadow(
          color: .black.opacity(scheme == .dark ? 0.24 : 0.12), radius: SettingsStyle.Setup.shadow,
          y: 3)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(id)
  }
}
