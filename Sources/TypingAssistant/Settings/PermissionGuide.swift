import AppKit
import SwiftUI

@MainActor final class PermissionGuide: NSPanel {
  enum Access { case accessibility, screen }
  enum Action { case back, dismiss }

  let access: Access
  private let launchDeadline = ContinuousClock.now.advanced(by: .seconds(5))

  init(access: Access, appURL: URL, onAction: @escaping (Action) -> Void) {
    self.access = access
    let host = NSHostingView(
      rootView: PermissionGuideView(access: access, appURL: appURL, onAction: onAction))
    super.init(
      contentRect: NSRect(origin: .zero, size: host.fittingSize),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    contentView = host
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    isOpaque = false
    backgroundColor = .clear
    level = .floating
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
    setAccessibilityIdentifier("permissions.guide")
  }

  func update(granted: Bool, settingsFrame: NSRect?) -> Bool {
    guard !granted else { return false }
    guard let settingsFrame else {
      return !isVisible && ContinuousClock.now < launchDeadline
    }
    let inset = SettingsStyle.rowGap
    let origin = NSPoint(
      x: settingsFrame.maxX - frame.width - inset,
      y: settingsFrame.minY + inset)
    if frame.origin != origin { setFrameOrigin(origin) }
    if !isVisible { orderFrontRegardless() }
    return true
  }

  static func settingsFrame() -> NSRect? {
    guard let app = NSWorkspace.shared.frontmostApplication,
      app.bundleIdentifier == "com.apple.systempreferences",
      let top = NSScreen.screens.first?.frame.maxY,
      let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
        as? [[String: Any]]
    else { return nil }
    for window in windows {
      guard window[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
        window[kCGWindowLayer as String] as? Int == 0,
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
        rect.width >= SettingsStyle.contentMinWidth, rect.height > SettingsStyle.Setup.guideHeight
      else { continue }
      return NSRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }
    return nil
  }
}

extension SettingsStyle.Setup {
  static let guideWidth: CGFloat = 500
  static let guideHeight: CGFloat = 110
  static let appIcon: CGFloat = 28
}

private struct PermissionGuideView: View {
  let access: PermissionGuide.Access
  let appURL: URL
  let onAction: (PermissionGuide.Action) -> Void

  var body: some View {
    HStack(spacing: SettingsStyle.cardInset) {
      Button {
        onAction(.back)
      } label: {
        Image(systemName: "chevron.left").frame(
          width: SettingsStyle.actionSize, height: SettingsStyle.actionSize)
      }
      .buttonBorderShape(.circle)
      .accessibilityLabel(Text(Localized("กลับไปที่ Pim", "Back to Pim").s))
      .accessibilityIdentifier("guide.back")
      VStack(alignment: .leading, spacing: SettingsStyle.controlGap) {
        HStack(spacing: SettingsStyle.controlGap) {
          Image(systemName: "arrow.up.square.fill").font(SettingsStyle.Setup.header)
            .foregroundStyle(.white, .blue).accessibilityHidden(true)
          Text(
            access == .accessibility
              ? Localized(
                "เปิดการช่วยการเข้าถึงให้ Pim หรือลากแอปไปเพิ่มด้านบน",
                "Turn on Pim or drag it into the Accessibility list."
              ).s
              : Localized(
                "เปิดการบันทึกหน้าจอให้ Pim หรือลากแอปไปเพิ่มด้านบน",
                "Turn on Pim or drag it into the Screen Recording list."
              ).s
          ).font(SettingsStyle.label).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          Button {
            onAction(.dismiss)
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
              .frame(width: SettingsStyle.actionSize, height: SettingsStyle.actionSize)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(Localized("ปิดคำแนะนำ", "Dismiss guide").s))
          .accessibilityIdentifier("guide.dismiss")
        }
        HStack(spacing: SettingsStyle.iconGap) {
          Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path)).resizable()
            .frame(width: SettingsStyle.Setup.appIcon, height: SettingsStyle.Setup.appIcon)
          Text("Pim").font(SettingsStyle.label)
          Spacer()
          Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
        }
        .padding(SettingsStyle.iconGap)
        .background(.background, in: RoundedRectangle(cornerRadius: SettingsStyle.controlGap))
        .contentShape(Rectangle())
        .onDrag { NSItemProvider(object: appURL as NSURL) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("guide.app")
      }
    }
    .padding(SettingsStyle.cardInset)
    .frame(width: SettingsStyle.Setup.guideWidth)
    .frame(minHeight: SettingsStyle.Setup.guideHeight)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: SettingsStyle.cardRadius))
  }
}
