import AppKit
import SwiftUI

@MainActor final class PermissionGuide: NSPanel {
  enum Access { case accessibility, screen }
  enum Action { case back, dismiss }

  let access: Access
  let someApps: Bool
  private let hasSteps: Bool
  private let launchDeadline = ContinuousClock.now.advanced(by: .seconds(5))
  private var lastUsed = ContinuousClock.now

  init(
    access: Access, someApps: Bool = false, appURL: URL, onAction: @escaping (Action) -> Void
  ) {
    self.access = access
    self.someApps = someApps
    hasSteps = access == .accessibility && S.accessMoved
    let host = NSHostingView(
      rootView: PermissionGuideView(
        access: access, steps: hasSteps ? Self.steps(someApps: someApps) : [], appURL: appURL,
        onAction: onAction))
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

  /// The steps from macOS 27.3, where the page has no switch and takes no dragged app.
  static func steps(someApps: Bool) -> [Localized] {
    let remove = Localized(
      "ถ้ามี Pim ในรายการ ให้เลือกแล้วกด −", "If Pim is in the list, select it and click −.")
    return (someApps ? [remove] : []) + [
      Localized(
        "กด + แล้วเลือก Pim ถ้าไม่เห็น ให้กด Choose App…",
        "Click +, then choose Pim. If it isn’t listed, click Choose App…"),
      Localized(
        "กด Override System Protections ถ้าเลือก Choose Apps ปุ่มลัดของ Pim จะใช้ไม่ได้",
        "Click Override System Protections. With Choose Apps, Pim’s shortcuts won’t work."),
      Localized(
        "อ่านคำเตือนแล้วกด OK ทีละข้อ จากนั้นกด Allow System & App Protection Override",
        "Read each warning and click OK, then click Allow System & App Protection Override."),
    ]
  }

  func update(
    granted: Bool, settingsFrame: NSRect?, settingsIsOpen: Bool = false,
    now: ContinuousClock.Instant = .now
  ) -> Bool {
    guard !granted else { return false }
    guard let settingsFrame else {
      // A password window can take the place of System Settings while steps are left.
      if hasSteps, settingsIsOpen, now < lastUsed.advanced(by: .seconds(120)) {
        orderOut(nil)
        return true
      }
      return !isVisible && now < launchDeadline
    }
    lastUsed = now
    let inset = SettingsStyle.rowGap
    let screen = NSScreen.screens.first { $0.frame.intersects(settingsFrame) }
    let origin =
      hasSteps
      ? Self.origin(
        for: frame.size, beside: settingsFrame, in: screen?.visibleFrame ?? settingsFrame)
      : NSPoint(x: settingsFrame.maxX - frame.width - inset, y: settingsFrame.minY + inset)
    if frame.origin != origin { setFrameOrigin(origin) }
    if !isVisible { orderFrontRegardless() }
    return true
  }

  /// The buttons to click are along the bottom of System Settings, so stay outside it if there is
  /// room.
  static func origin(for size: NSSize, beside settings: NSRect, in screen: NSRect) -> NSPoint {
    let gap = SettingsStyle.rowGap
    let right = settings.maxX + gap
    let left = settings.minX - gap - size.width
    let x =
      right + size.width <= screen.maxX
      ? right : left >= screen.minX ? left : screen.maxX - size.width - gap
    let y = min(max(settings.maxY - size.height, screen.minY), screen.maxY - size.height)
    return NSPoint(x: x, y: y)
  }

  static var settingsIsOpen: Bool {
    !NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.apple.systempreferences"
    ).isEmpty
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
  static let stepsWidth: CGFloat = 340
  static let guideHeight: CGFloat = 110
  static let appIcon: CGFloat = 28
}

private struct PermissionGuideView: View {
  let access: PermissionGuide.Access
  let steps: [Localized]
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
        HStack(
          alignment: steps.isEmpty ? .center : .top, spacing: SettingsStyle.controlGap
        ) {
          if steps.isEmpty {
            Image(systemName: "arrow.up.square.fill").font(SettingsStyle.Setup.header)
              .foregroundStyle(.white, .blue).accessibilityHidden(true)
          }
          Text(
            !steps.isEmpty
              ? S.permissionDetail.s
              : access == .accessibility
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
        if steps.isEmpty { dragRow } else { stepList }
      }
    }
    .padding(SettingsStyle.cardInset)
    .frame(
      width: steps.isEmpty ? SettingsStyle.Setup.guideWidth : SettingsStyle.Setup.stepsWidth
    )
    .frame(minHeight: SettingsStyle.Setup.guideHeight)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: SettingsStyle.cardRadius))
  }

  private var stepList: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.controlGap) {
      ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
        HStack(alignment: .firstTextBaseline, spacing: SettingsStyle.detailGap) {
          Text(verbatim: "\(index + 1).").monospacedDigit()
          Text(step.s).fixedSize(horizontal: false, vertical: true)
        }
        .font(SettingsStyle.label)
        .accessibilityElement(children: .combine)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("guide.steps")
  }

  private var dragRow: some View {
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
