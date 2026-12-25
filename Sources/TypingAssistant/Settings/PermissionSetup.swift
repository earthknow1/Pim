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

@MainActor final class PermissionSetup: NSObject, NSWindowDelegate {
  enum Launch { case setup, settings, background }

  private static let firstLaunchKey = "hasSeenPermissionSetup"

  static func firstLaunch(defaults: UserDefaults = .standard) -> Bool {
    !defaults.bool(forKey: firstLaunchKey)
  }

  static func launch(
    model: SettingsModel, requestedSettings: Bool, defaults: UserDefaults = .standard
  ) -> Launch {
    let first = firstLaunch(defaults: defaults)
    if first { defaults.set(true, forKey: firstLaunchKey) }
    if requestedSettings { return .settings }
    if model.readAccess() != .allApps { return first ? .setup : .settings }
    return model.inputStatus().running ? .background : .settings
  }

  private let model: SettingsModel
  private(set) var window: NSWindow?
  /// Called once when the window closes, after which it is cleared.
  var onClose: (() -> Void)?

  init(model: SettingsModel) {
    self.model = model
  }

  func show() {
    model.recheck()
    if window == nil {
      let window = NSWindow(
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
          window?.close()
        })
      host.sizingOptions = []
      host.safeAreaRegions = []
      window.contentView = host
      window.center()
      self.window = window
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  func windowDidBecomeKey(_ notification: Notification) { model.recheck() }

  func windowWillClose(_ notification: Notification) {
    window = nil
    let close = onClose
    onClose = nil
    close?()
  }
}

struct PermissionSetupView: View {
  let model: SettingsModel
  var height: CGFloat? = SettingsStyle.Setup.size.height
  let close: () -> Void
  @Environment(\.colorScheme) private var scheme

  private var heading: some View {
    let title = Localized("ตั้งค่าสิทธิ์ให้ Pim", "Set up Pim on your Mac").s
    return HStack(spacing: 0) {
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
    if model.screenAccess == .granted {
      return Localized("อนุญาตทั้งสองรายการแล้ว", "Both permissions are granted.").s
    }
    if model.screenAccess == .needsSettings {
      return Localized(
        "เปิดการบันทึกหน้าจอให้ Pim เพื่อแปลหรือคัดลอกข้อความจากหน้าจอ",
        "Turn on Screen Recording for Pim to translate or copy text from the screen."
      ).s
    }
    return Localized(
      "เปิดการบันทึกหน้าจอได้ภายหลัง หากต้องการแปลหรือคัดลอกข้อความจากหน้าจอ",
      "You can allow Screen Recording later to translate or copy text from the screen."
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
      Text(instruction)
        .font(SettingsStyle.label)
        .foregroundStyle(SettingsStyle.secondary)
        .padding(.top, SettingsStyle.controlGap)

      VStack(spacing: SettingsStyle.Setup.cardGap) {
        card(
          title: S.permissionGroup.s,
          detail: S.permissionDetail.s,
          id: "setup.accessibility", granted: model.trusted,
          needsSettings: model.awaitingPermission, action: model.openPermission
        ) {
          Image(systemName: "accessibility").resizable().scaledToFit()
            .padding(SettingsStyle.iconGap).foregroundStyle(.white)
            .background(
              .blue.gradient, in: RoundedRectangle(cornerRadius: SettingsStyle.Setup.badgeRadius))
        }
        card(
          title: S.screenPermission.s,
          detail: Localized(
            "เปิดเฉพาะเมื่อต้องการแปลหรือคัดลอกข้อความจากพื้นที่ที่เลือกบนหน้าจอ",
            "Optional. Translate a screen area or copy its text."
          ).s,
          id: "setup.screen", granted: model.screenAccess == .granted,
          needsSettings: model.screenAccess == .needsSettings, action: model.openScreenPermission
        ) {
          systemIcon("com.apple.screenshot.launcher", fallback: "camera.viewfinder")
        }
      }
      .padding(.top, SettingsStyle.Setup.topInset)
      .padding(.horizontal, SettingsStyle.Setup.horizontalInset)
      Spacer(minLength: SettingsStyle.controlGap)
      if model.awaitingPermission || model.access == .someApps
        || model.screenAccess == .needsSettings
      {
        HStack(spacing: SettingsStyle.controlGap) {
          Text(settingsHint).settingsDetail()
          Button(S.recheckPermission.s, action: model.recheck)
            .controlSize(.small).accessibilityIdentifier("setup.recheck")
        }
      } else {
        Text(
          Localized(
            "Pim จะขอใช้ไมโครโฟนเมื่อเริ่มพิมพ์ด้วยเสียงครั้งแรก",
            "Pim asks for microphone access the first time you dictate."
          ).s
        )
        .settingsDetail()
      }
      Spacer(minLength: SettingsStyle.controlGap)
      HStack {
        if !model.trusted {
          Button(Localized("ไว้ทีหลัง", "Set Up Later").s, action: close)
            .keyboardShortcut(.cancelAction).accessibilityIdentifier("setup.later")
        }
        Spacer()
        Button(S.done.s, action: close)
          .keyboardShortcut(.defaultAction).disabled(!model.trusted)
          .accessibilityIdentifier("setup.done")
      }.controlSize(.large).padding(SettingsStyle.cardInset)
    }
    .padding(.top, SettingsStyle.Setup.topInset)
    .frame(width: SettingsStyle.Setup.size.width, height: height)
    .background(.regularMaterial)
    .ignoresSafeArea()
  }

  private func systemIcon(_ id: String, fallback: String) -> some View {
    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    let image = url.map { Image(nsImage: NSWorkspace.shared.icon(forFile: $0.path)) }
    return (image ?? Image(systemName: fallback)).resizable().scaledToFit()
  }

  private func card(
    title: String, detail: String, id: String, granted: Bool, needsSettings: Bool,
    action: @escaping () -> Void, @ViewBuilder icon: () -> some View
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
        Button(
          needsSettings
            ? Localized("เปิดการตั้งค่า", "Open Settings").s
            : Localized("อนุญาต", "Allow").s,
          action: action
        )
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        .fixedSize().accessibilityLabel(Text(Localized("อนุญาต \(title)", "Allow \(title)").s))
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
