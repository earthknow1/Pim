import AppKit
import Observation
import SwiftUI
import TypingAssistantCore

struct SpellingRow: Equatable, Identifiable, Sendable, CustomReflectable, CustomStringConvertible {
  let id: UUID
  let typed: String
  let replacement: String

  var description: String { "SpellingRow" }
  var customMirror: Mirror { Mirror(self, children: []) }
}

enum SpellingAction: Equatable, Sendable {
  case apply
  case dismiss
}

@MainActor protocol SpellingDisplay: AnyObject {
  var onAction: (SpellingRow.ID, SpellingAction) -> Void { get set }
  func show(
    _ rows: [SpellingRow], in scene: SuggestionScene, avoiding: CGRect?, writable: Bool
  ) -> CGRect?
  func hide()
}

@MainActor enum SpellingPanelMetrics {
  static let cornerRadius: CGFloat = 14
  static let outerHorizontalPadding: CGFloat = 8
  static let outerVerticalPadding: CGFloat = 6
  static let rowHorizontalPadding: CGFloat = 8
  static let rowHeight: CGFloat = 34
  static let dividerHeight: CGFloat = 1
  static let maxVisibleRows = 4
  static let minWidth: CGFloat = 220
  static let maxWidth: CGFloat = 416
  static let spacing: CGFloat = 6
  static let arrow: CGFloat = 12
  static let minimumGap: CGFloat = 8
  static let controlSize: CGFloat = 24
  static let applyPadding: CGFloat = 9
  static let applySpacing: CGFloat = 4
  static let checkmark: CGFloat = 11

  private static let typedFont = NSFont.systemFont(ofSize: 13)
  private static let replacementFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
  private static let controlFont = NSFont.systemFont(ofSize: 12, weight: .medium)
  private static let readOnlyFont = NSFont.systemFont(ofSize: 11)

  static var singleRowHeight: CGFloat {
    rowHeight + outerVerticalPadding * 2
  }

  static func contentHeight(for rowCount: Int) -> CGFloat {
    guard rowCount > 0 else { return 0 }
    return CGFloat(rowCount) * rowHeight + CGFloat(rowCount - 1) * dividerHeight
      + outerVerticalPadding * 2
  }

  static func desiredSize(for rows: [SpellingRow], writable: Bool) -> CGSize {
    guard !rows.isEmpty else { return .zero }
    let controlsWidth = controlsWidth(writable: writable)
    let margins = 2 * (outerHorizontalPadding + rowHorizontalPadding)
    let gaps = 4 * spacing + minimumGap
    let widestRow =
      rows.map { row -> CGFloat in
        let typed = measuredWidth(row.typed, font: typedFont)
        let replacement = measuredWidth(row.replacement, font: replacementFont)
        return margins + typed + arrow + replacement + gaps + controlsWidth
      }.max() ?? minWidth
    let width = min(max(widestRow.rounded(.up), minWidth), maxWidth)
    let visibleCount = min(rows.count, maxVisibleRows)
    let height = contentHeight(for: visibleCount)
    return CGSize(width: width, height: height)
  }

  private static func controlsWidth(writable: Bool) -> CGFloat {
    let trailing = spacing + controlSize
    if writable {
      return measuredWidth(SpellingCopy.apply, font: controlFont) + checkmark + applySpacing
        + 2 * applyPadding + trailing
    }
    return measuredWidth(SpellingCopy.showsOnly, font: readOnlyFont) + trailing
  }

  private static func measuredWidth(_ text: String, font: NSFont) -> CGFloat {
    NSAttributedString(string: text, attributes: [.font: font]).size().width.rounded(.up) + 1
  }
}

@MainActor @Observable final class SpellingPanelModel {
  private(set) var rows: [SpellingRow] = []
  private(set) var writable = false
  private(set) var isScrollable = false
  private(set) var pendingUntil: [SpellingRow.ID: ContinuousClock.Instant] = [:]

  var onAction: (SpellingRow.ID, SpellingAction) -> Void = { _, _ in }
  private let cooldown = Duration.milliseconds(500)
  var now: () -> ContinuousClock.Instant = { .now }

  func update(rows: [SpellingRow], writable: Bool, isScrollable: Bool) {
    let validIDs = Set(rows.map(\.id))
    let current = now()
    pendingUntil = pendingUntil.filter { validIDs.contains($0.key) && current < $0.value }
    self.rows = rows
    self.writable = writable
    self.isScrollable = isScrollable
  }

  func isPending(_ id: SpellingRow.ID) -> Bool {
    guard let until = pendingUntil[id] else { return false }
    return now() < until
  }

  func trigger(_ id: SpellingRow.ID, _ action: SpellingAction) {
    guard rows.contains(where: { $0.id == id }) else { return }
    guard writable || action != .apply else { return }
    let current = now()
    if let until = pendingUntil[id], current < until { return }
    let until = current.advanced(by: cooldown)
    pendingUntil[id] = until
    Task { [weak self, cooldown] in
      try? await Task.sleep(for: cooldown)
      guard let self, self.pendingUntil[id] == until else { return }
      self.pendingUntil.removeValue(forKey: id)
    }
    onAction(id, action)
  }

  func clear() {
    rows = []
    writable = false
    isScrollable = false
    pendingUntil = [:]
  }
}

@MainActor final class SpellingPanel: SpellingDisplay {
  private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }

  private let model = SpellingPanelModel()
  private var placement = SpellingPlacement()
  private var panel: SuggestionLine.Panel?

  var onAction: (SpellingRow.ID, SpellingAction) -> Void {
    get { model.onAction }
    set { model.onAction = newValue }
  }

  func show(
    _ rows: [SpellingRow], in scene: SuggestionScene, avoiding: CGRect?, writable: Bool
  ) -> CGRect? {
    guard !rows.isEmpty else {
      hide()
      return nil
    }
    let desired = SpellingPanelMetrics.desiredSize(for: rows, writable: writable)
    let minHeight = min(desired.height, SpellingPanelMetrics.singleRowHeight)
    guard
      let spot = placement.place(scene, size: desired, minHeight: minHeight, avoiding: avoiding)
    else {
      hide()
      return nil
    }

    let fullHeight = SpellingPanelMetrics.contentHeight(for: rows.count)
    model.update(
      rows: rows, writable: writable, isScrollable: spot.box.height < fullHeight - 0.5)

    let target = SuggestionLine.appKit(spot.box)
    let window: SuggestionLine.Panel
    let isNew = panel == nil
    if let panel {
      window = panel
    } else {
      let host = FirstMouseHostingView(rootView: SpellingListView(model: model))
      host.sizingOptions = []
      window = SuggestionLine.Panel(host)
      window.isFloatingPanel = true
      window.hasShadow = true
      window.setAccessibilityIdentifier("spelling.panel")
      panel = window
    }
    window.setAccessibilityLabel("Spelling suggestions")
    if isNew || window.frame != target {
      window.setFrame(target, display: true)
      window.invalidateShadow()
    }
    if isNew {
      let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      window.alphaValue = animate ? 0 : 1
      window.orderFrontRegardless()
      window.displayIfNeeded()
      if animate {
        NSAnimationContext.runAnimationGroup {
          $0.duration = 0.14
          $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
          window.animator().alphaValue = 1
        }
      }
    }
    return spot.box
  }

  func hide() {
    placement.hide()
    model.clear()
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }
}

private enum SpellingCopy {
  static let apply = "Apply"
  static let showsOnly = "Read only"
}

struct SpellingListView: View {
  let model: SpellingPanelModel
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(
      cornerRadius: SpellingPanelMetrics.cornerRadius, style: .continuous)
    content
      .background { Color.clear.liquidGlassSurface(in: shape) }
      .clipShape(shape)
  }

  var content: some View {
    Group {
      if model.isScrollable {
        ScrollView(.vertical) {
          rowsContent
            .padding(.horizontal, SpellingPanelMetrics.outerHorizontalPadding)
            .padding(.vertical, SpellingPanelMetrics.outerVerticalPadding)
        }
        .scrollIndicators(.visible)
      } else {
        rowsContent
          .padding(.horizontal, SpellingPanelMetrics.outerHorizontalPadding)
          .padding(.vertical, SpellingPanelMetrics.outerVerticalPadding)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var rowsContent: some View {
    VStack(spacing: 0) {
      ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
        if index > 0 {
          Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09))
            .frame(height: SpellingPanelMetrics.dividerHeight)
            .padding(.horizontal, SpellingPanelMetrics.rowHorizontalPadding)
            .accessibilityHidden(true)
        }
        SpellingRowView(
          row: row, writable: model.writable, isPending: model.isPending(row.id)
        ) { action in
          model.trigger(row.id, action)
        }
      }
    }
  }
}

private struct SpellingRowView: View {
  let row: SpellingRow
  let writable: Bool
  let isPending: Bool
  let onAction: (SpellingAction) -> Void

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  private var replacementColor: Color {
    switch (colorScheme, contrast == .increased) {
    case (.dark, true): Color(red: 0.66, green: 0.83, blue: 1.0)
    case (.dark, false): Color(red: 0.51, green: 0.76, blue: 1.0)
    case (_, true): Color(red: 0.0, green: 0.27, blue: 0.62)
    case (_, false): Color(red: 0.024, green: 0.36, blue: 0.75)
    }
  }

  var body: some View {
    HStack(spacing: SpellingPanelMetrics.spacing) {
      HStack(spacing: SpellingPanelMetrics.spacing) {
        Text(row.typed)
          .font(.system(size: 13))
          .foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.78))
          .lineLimit(1)
          .truncationMode(.tail)
        Image(systemName: "arrow.right")
          .frame(width: SpellingPanelMetrics.arrow)
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
        Text(row.replacement)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(replacementColor)
          .lineLimit(1)
          .truncationMode(.tail)
          .layoutPriority(1)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Typed \(row.typed), suggested \(row.replacement)")

      Spacer(minLength: SpellingPanelMetrics.minimumGap)

      if writable {
        Button {
          onAction(.apply)
        } label: {
          HStack(spacing: SpellingPanelMetrics.applySpacing) {
            Image(systemName: "checkmark")
              .frame(width: SpellingPanelMetrics.checkmark)
              .font(.system(size: 10, weight: .semibold))
              .accessibilityHidden(true)
            Text(SpellingCopy.apply)
              .font(.system(size: 12, weight: .medium))
          }
        }
        .buttonStyle(SpellingControlButtonStyle(kind: .apply))
        .fixedSize()
        .disabled(isPending)
        .help("Replace with \(row.replacement)")
        .accessibilityLabel("Change \(row.typed) to \(row.replacement)")
        .accessibilityIdentifier("spelling.row.apply")
      } else {
        Text(SpellingCopy.showsOnly)
          .font(.system(size: 11))
          .fixedSize()
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Button {
        onAction(.dismiss)
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 10, weight: .semibold))
          .frame(width: SpellingPanelMetrics.controlSize, height: SpellingPanelMetrics.controlSize)
      }
      .buttonStyle(SpellingControlButtonStyle(kind: .dismiss))
      .disabled(isPending)
      .help("Dismiss this suggestion")
      .accessibilityLabel("Dismiss suggestion for \(row.typed)")
      .accessibilityIdentifier("spelling.row.dismiss")
    }
    .padding(.horizontal, SpellingPanelMetrics.rowHorizontalPadding)
    .frame(height: SpellingPanelMetrics.rowHeight)
    .opacity(isPending ? 0.55 : 1)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("spelling.row")
  }
}

private struct SpellingControlButtonStyle: ButtonStyle {
  enum Kind { case apply, dismiss }

  let kind: Kind

  func makeBody(configuration: Configuration) -> some View {
    SpellingControlButtonBody(kind: kind, isPressed: configuration.isPressed) {
      configuration.label
    }
  }
}

private struct SpellingControlButtonBody<Label: View>: View {
  let kind: SpellingControlButtonStyle.Kind
  let isPressed: Bool
  @ViewBuilder let label: Label

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovering = false

  private var fillOpacity: Double {
    switch (kind, colorScheme == .dark) {
    case (.apply, true): isPressed ? 0.28 : hovering ? 0.20 : 0.13
    case (.apply, false): isPressed ? 0.18 : hovering ? 0.125 : 0.075
    case (.dismiss, true): isPressed ? 0.24 : hovering ? 0.16 : 0.07
    case (.dismiss, false): isPressed ? 0.16 : hovering ? 0.11 : 0.05
    }
  }

  var body: some View {
    let shape = Capsule(style: .continuous)
    label
      .foregroundStyle(Color.primary.opacity(kind == .apply || contrast == .increased ? 1 : 0.72))
      .padding(.horizontal, kind == .apply ? SpellingPanelMetrics.applyPadding : 0)
      .frame(minHeight: SpellingPanelMetrics.controlSize)
      .background(shape.fill(Color.primary.opacity(fillOpacity)))
      .overlay {
        if contrast == .increased {
          shape.strokeBorder(Color.primary.opacity(PanelContrast.edge)).allowsHitTesting(false)
        }
      }
      .scaleEffect(isPressed && !reduceMotion ? 0.96 : 1)
      .contentShape(shape)
      .onHover { hovering = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isPressed)
  }
}
