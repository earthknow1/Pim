import AppKit

struct KeyboardChoice: Identifiable, Equatable, Sendable, CustomReflectable,
  CustomStringConvertible
{
  let id: UUID
  let typed: String
  let replacement: String
  let shortcutHint: String?

  var description: String { "KeyboardChoice" }
  var customMirror: Mirror { Mirror(self, children: []) }
}

@MainActor final class CorrectionPanel {
  private var panel: FloatingPanel?
  private var surface: SurfaceView?
  private var onAction: (@MainActor (UUID, Bool) -> Void)?
  private var visibleRowIDs: Set<UUID> = []

  init() {}

  func show(
    _ rows: [KeyboardChoice], at caret: NSRect,
    onAction: @escaping @MainActor (UUID, Bool) -> Void
  ) {
    guard !rows.isEmpty,
      let screen = Self.screen(for: caret),
      let layout = Placement.place(rows: rows, caret: caret, visibleFrame: screen.visibleFrame)
    else {
      hide()
      return
    }

    self.onAction = onAction
    self.visibleRowIDs = Set(rows.map(\.id))

    let isNew = panel == nil
    let window: FloatingPanel
    let container: SurfaceView
    if let existingPanel = panel, let existingSurface = surface {
      window = existingPanel
      container = existingSurface
    } else {
      let madeSurface = SurfaceView()
      let madePanel = FloatingPanel(contentView: madeSurface)
      panel = madePanel
      surface = madeSurface
      window = madePanel
      container = madeSurface
    }

    container.update(rows: rows, size: layout.frame.size, isScrollable: layout.isScrollable) {
      [weak self] id, apply in
      self?.trigger(id, apply: apply)
    }

    if isNew || window.frame != layout.frame {
      window.setFrame(layout.frame, display: true)
      window.invalidateShadow()
    }

    if isNew {
      let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      window.alphaValue = animate ? 0 : 1
      window.orderFrontRegardless()
      window.displayIfNeeded()
      if animate {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.14
          context.timingFunction = CAMediaTimingFunction(name: .easeOut)
          window.animator().alphaValue = 1
        }
      }
    } else if !window.isVisible {
      window.alphaValue = 1
      window.orderFrontRegardless()
      window.displayIfNeeded()
    }
  }

  func hide() {
    onAction = nil
    visibleRowIDs.removeAll()
    surface?.clear()
    surface = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }

  private func trigger(_ id: UUID, apply: Bool) {
    guard visibleRowIDs.contains(id), let handler = onAction else { return }
    handler(id, apply)
  }

  private static func screen(for caret: NSRect) -> NSScreen? {
    let screens = NSScreen.screens
    guard !screens.isEmpty else { return nil }
    let box = caret.standardized
    guard box.origin.x.isFinite, box.origin.y.isFinite,
      box.size.width.isFinite, box.size.height.isFinite
    else { return nil }
    let center = NSPoint(x: box.midX, y: box.midY)
    if let containing = screens.first(where: { $0.frame.contains(center) }) { return containing }
    if let intersecting = screens.first(where: { $0.frame.intersects(box) }) { return intersecting }
    return screens.min { lhs, rhs in
      distanceSquared(from: center, to: lhs.frame) < distanceSquared(from: center, to: rhs.frame)
    }
  }

  private static func distanceSquared(from point: NSPoint, to rect: NSRect) -> CGFloat {
    let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
    let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
    return dx * dx + dy * dy
  }
}

@MainActor private enum Metrics {
  static let applyTitle = "Apply"
  static let dismissTitle = "Dismiss"

  static let cornerRadius: CGFloat = 14
  static let outerHorizontalPadding: CGFloat = 8
  static let outerVerticalPadding: CGFloat = 6
  static let rowHorizontalPadding: CGFloat = 8
  static let rowHeight: CGFloat = 34
  static let dividerHeight: CGFloat = 1
  static let maxVisibleRows = 4
  static let minWidth: CGFloat = 220
  static let maxWidth: CGFloat = 440
  static let spacing: CGFloat = 6
  static let arrowWidth: CGFloat = 12
  static let minimumGap: CGFloat = 8
  static let controlSize: CGFloat = 24
  static let applyHorizontalPadding: CGFloat = 9
  static let applySpacing: CGFloat = 4
  static let checkmarkWidth: CGFloat = 11
  static let caretGap: CGFloat = 6
  static let screenMargin: CGFloat = 8
  static let labelPadding: CGFloat = 6

  static let typedFont = NSFont.systemFont(ofSize: 13)
  static let replacementFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
  static let controlFont = NSFont.systemFont(ofSize: 12, weight: .medium)
  static let hintFont = NSFont.systemFont(ofSize: 11)

  static var singleRowHeight: CGFloat { rowHeight + outerVerticalPadding * 2 }

  static var applyButtonWidth: CGFloat {
    (checkmarkWidth + applySpacing + textWidth(applyTitle, font: controlFont) + labelPadding
      + applyHorizontalPadding * 2).rounded(.up)
  }

  static func contentHeight(for rowCount: Int) -> CGFloat {
    guard rowCount > 0 else { return 0 }
    return CGFloat(rowCount) * rowHeight + CGFloat(rowCount - 1) * dividerHeight
      + outerVerticalPadding * 2
  }

  static func desiredSize(for rows: [KeyboardChoice], maxAvailableWidth: CGFloat) -> NSSize {
    guard !rows.isEmpty, maxAvailableWidth > 0 else { return .zero }
    let margins = (outerHorizontalPadding + rowHorizontalPadding) * 2
    let controlsWidth = applyButtonWidth + spacing + controlSize
    let baseGaps = spacing * 3 + minimumGap
    let widestRow =
      rows.map { row -> CGFloat in
        let typed = textWidth(row.typed, font: typedFont) + labelPadding
        let replacement = textWidth(row.replacement, font: replacementFont) + labelPadding
        let hint =
          row.shortcutHint.map { textWidth($0, font: hintFont) + labelPadding + spacing } ?? 0
        return margins + typed + arrowWidth + replacement + baseGaps + hint + controlsWidth
      }.max() ?? minWidth
    let upperBound = min(maxWidth, floor(maxAvailableWidth))
    let lowerBound = min(minWidth, upperBound)
    let width = min(max(widestRow.rounded(.up), lowerBound), upperBound)
    return NSSize(width: width, height: contentHeight(for: min(rows.count, maxVisibleRows)))
  }

  static func textWidth(_ text: String, font: NSFont) -> CGFloat {
    NSAttributedString(string: text, attributes: [.font: font]).size().width.rounded(.up) + 1
  }
}

@MainActor private enum Placement {
  struct Result: Equatable {
    let frame: NSRect
    let isScrollable: Bool
  }

  static func place(rows: [KeyboardChoice], caret: NSRect, visibleFrame: NSRect) -> Result? {
    guard !rows.isEmpty else { return nil }
    let box = caret.standardized
    guard box.origin.x.isFinite, box.origin.y.isFinite,
      box.size.width.isFinite, box.size.height.isFinite,
      visibleFrame.origin.x.isFinite, visibleFrame.origin.y.isFinite,
      visibleFrame.width > 0, visibleFrame.height > 0
    else { return nil }

    let inset = visibleFrame.insetBy(dx: Metrics.screenMargin, dy: Metrics.screenMargin)
    let safe = (inset.width > 0 && inset.height > 0) ? inset : visibleFrame
    let desired = Metrics.desiredSize(for: rows, maxAvailableWidth: safe.width)
    let width = desired.width
    let cappedHeight = desired.height
    let fullHeight = Metrics.contentHeight(for: rows.count)

    let spaceAbove = safe.maxY - (box.maxY + Metrics.caretGap)
    let spaceBelow = (box.minY - Metrics.caretGap) - safe.minY

    let height: CGFloat
    let rawY: CGFloat
    if spaceAbove >= cappedHeight {
      height = cappedHeight
      rawY = box.maxY + Metrics.caretGap
    } else if spaceBelow >= cappedHeight {
      height = cappedHeight
      rawY = box.minY - Metrics.caretGap - cappedHeight
    } else if spaceAbove >= Metrics.singleRowHeight, spaceAbove >= spaceBelow {
      height = min(cappedHeight, floor(spaceAbove))
      rawY = box.maxY + Metrics.caretGap
    } else if spaceBelow >= Metrics.singleRowHeight {
      height = min(cappedHeight, floor(spaceBelow))
      rawY = box.minY - Metrics.caretGap - height
    } else {
      height = min(cappedHeight, floor(safe.height))
      rawY =
        spaceAbove >= spaceBelow
        ? box.maxY + Metrics.caretGap : box.minY - Metrics.caretGap - height
    }

    guard width > 0, height > 0 else { return nil }
    let minX = safe.minX.rounded(.up)
    let maxX = max(minX, (safe.maxX - width).rounded(.down))
    let minY = safe.minY.rounded(.up)
    let maxY = max(minY, (safe.maxY - height).rounded(.down))
    let frame = NSRect(
      x: min(max(box.minX.rounded(), minX), maxX),
      y: min(max(rawY.rounded(), minY), maxY),
      width: width,
      height: height)
    return Result(frame: frame, isScrollable: height < fullHeight - 0.5)
  }
}

private enum Palette {
  static let typedText = NSColor(name: nil) { appearance in
    NSColor.labelColor.withAlphaComponent(style(of: appearance).highContrast ? 1 : 0.78)
  }

  static let replacementText = NSColor(name: nil) { appearance in
    switch style(of: appearance) {
    case (true, true): NSColor(srgbRed: 0.66, green: 0.83, blue: 1.0, alpha: 1)
    case (true, false): NSColor(srgbRed: 0.51, green: 0.76, blue: 1.0, alpha: 1)
    case (false, true): NSColor(srgbRed: 0.0, green: 0.27, blue: 0.62, alpha: 1)
    case (false, false): NSColor(srgbRed: 0.024, green: 0.36, blue: 0.75, alpha: 1)
    }
  }

  static let divider = NSColor(name: nil) { appearance in
    NSColor.labelColor.withAlphaComponent(style(of: appearance).dark ? 0.12 : 0.09)
  }

  static let translucentBorder = NSColor(name: nil) { appearance in
    NSColor.white.withAlphaComponent(style(of: appearance).dark ? 0.14 : 0.55)
  }

  static let opaqueBorder = NSColor(name: nil) { appearance in
    NSColor.labelColor.withAlphaComponent(style(of: appearance).highContrast ? 0.6 : 0.18)
  }

  static let dismissText = NSColor(name: nil) { appearance in
    NSColor.labelColor.withAlphaComponent(style(of: appearance).highContrast ? 1 : 0.72)
  }

  static func buttonFill(
    kind: PillButton.Kind, isPressed: Bool, isHovered: Bool, appearance: NSAppearance
  ) -> NSColor {
    let dark = style(of: appearance).dark
    let alpha: CGFloat =
      switch (kind, dark) {
      case (.apply, true): isPressed ? 0.28 : isHovered ? 0.20 : 0.13
      case (.apply, false): isPressed ? 0.18 : isHovered ? 0.125 : 0.075
      case (.dismiss, true): isPressed ? 0.24 : isHovered ? 0.16 : 0.07
      case (.dismiss, false): isPressed ? 0.16 : isHovered ? 0.11 : 0.05
      }
    return NSColor.labelColor.withAlphaComponent(alpha)
  }

  static func style(of appearance: NSAppearance) -> (dark: Bool, highContrast: Bool) {
    let match = appearance.bestMatch(from: [
      .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ])
    return (
      dark: match == .darkAqua || match == .accessibilityHighContrastDarkAqua,
      highContrast: match == .accessibilityHighContrastAqua
        || match == .accessibilityHighContrastDarkAqua
    )
  }
}

@MainActor private final class FloatingPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  init(contentView: NSView) {
    super.init(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: true)
    level = .popUpMenu
    isFloatingPanel = true
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    setAccessibilityIdentifier("keyboard.correction.panel")
    setAccessibilityLabel("Correction suggestions")
    self.contentView = contentView
  }
}

@MainActor private final class SurfaceView: NSView {
  private let visualEffect = NSVisualEffectView()
  private var scrollView: FirstMouseScrollView?
  private var listView: ListView?

  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = Metrics.cornerRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true

    visualEffect.material = .popover
    visualEffect.blendingMode = .behindWindow
    visualEffect.state = .active
    visualEffect.maskImage = Self.roundedMask(radius: Metrics.cornerRadius)
    addSubview(visualEffect)
    applySurfaceAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func layout() {
    super.layout()
    visualEffect.frame = bounds
    if let scrollView {
      scrollView.frame = bounds
      if let listView {
        listView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: listView.frame.height)
      }
    } else if let listView {
      listView.frame = bounds
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applySurfaceAppearance()
  }

  func update(
    rows: [KeyboardChoice], size: NSSize, isScrollable: Bool,
    onAction: @escaping @MainActor (UUID, Bool) -> Void
  ) {
    clear()
    applySurfaceAppearance()

    let listHeight = Metrics.contentHeight(for: rows.count)
    let list = ListView(frame: NSRect(x: 0, y: 0, width: size.width, height: listHeight))
    for row in rows {
      list.addSubview(RowView(choice: row, onAction: onAction))
    }
    listView = list

    if isScrollable {
      let scroll = FirstMouseScrollView(frame: NSRect(origin: .zero, size: size))
      scroll.documentView = list
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
      addSubview(scroll)
      scrollView = scroll
    } else {
      addSubview(list)
    }

    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func clear() {
    if let listView {
      for subview in listView.subviews { subview.removeFromSuperview() }
      listView.removeFromSuperview()
    }
    listView = nil
    scrollView?.documentView = nil
    scrollView?.removeFromSuperview()
    scrollView = nil
  }

  private func applySurfaceAppearance() {
    let opaque =
      NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      || Palette.style(of: effectiveAppearance).highContrast
    visualEffect.isHidden = opaque
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor =
        opaque ? NSColor.windowBackgroundColor.cgColor : NSColor.clear.cgColor
      layer?.borderWidth = opaque ? 1 : 0.75
      layer?.borderColor = (opaque ? Palette.opaqueBorder : Palette.translucentBorder).cgColor
    }
  }

  private static func roundedMask(radius: CGFloat) -> NSImage {
    let side = 2 * radius + 1
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { box in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }
}

@MainActor private final class ListView: NSView {
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func layout() {
    super.layout()
    let rowWidth = max(0, bounds.width - Metrics.outerHorizontalPadding * 2)
    for (index, subview) in subviews.enumerated() {
      let y =
        Metrics.outerVerticalPadding
        + CGFloat(index) * (Metrics.rowHeight + Metrics.dividerHeight)
      subview.frame = NSRect(
        x: Metrics.outerHorizontalPadding, y: y, width: rowWidth, height: Metrics.rowHeight)
    }
    needsDisplay = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    guard subviews.count > 1 else { return }
    let inset = Metrics.outerHorizontalPadding + Metrics.rowHorizontalPadding
    let lineWidth = max(0, bounds.width - inset * 2)
    guard lineWidth > 0 else { return }
    Palette.divider.setFill()
    for index in 1..<subviews.count {
      let y =
        Metrics.outerVerticalPadding + CGFloat(index) * Metrics.rowHeight
        + CGFloat(index - 1) * Metrics.dividerHeight
      NSRect(x: inset, y: y, width: lineWidth, height: Metrics.dividerHeight).fill()
    }
  }
}

@MainActor private final class FirstMouseScrollView: NSScrollView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    drawsBackground = false
    contentView.drawsBackground = false
    borderType = .noBorder
    hasVerticalScroller = true
    hasHorizontalScroller = false
    scrollerStyle = .overlay
    autohidesScrollers = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class RowView: NSView {
  private let typedLabel: NSTextField
  private let arrowView: NSView
  private let replacementLabel: NSTextField
  private let hintLabel: NSTextField?
  private let applyButton: PillButton
  private let dismissButton: PillButton
  private let typedNaturalWidth: CGFloat
  private let replacementNaturalWidth: CGFloat

  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  init(
    choice: KeyboardChoice,
    onAction: @escaping @MainActor (UUID, Bool) -> Void
  ) {
    typedLabel = Self.makeLabel(choice.typed, font: Metrics.typedFont, color: Palette.typedText)
    replacementLabel = Self.makeLabel(
      choice.replacement, font: Metrics.replacementFont, color: Palette.replacementText)
    arrowView = Self.makeSymbolView(
      name: "arrow.right", fallback: "→", font: Metrics.hintFont, tint: .tertiaryLabelColor)
    typedNaturalWidth =
      Metrics.textWidth(choice.typed, font: Metrics.typedFont) + Metrics.labelPadding
    replacementNaturalWidth =
      Metrics.textWidth(choice.replacement, font: Metrics.replacementFont) + Metrics.labelPadding

    if let shortcutHint = choice.shortcutHint {
      let hint = Self.makeLabel(
        shortcutHint, font: Metrics.hintFont, color: .secondaryLabelColor)
      hint.setAccessibilityElement(false)
      hintLabel = hint
    } else {
      hintLabel = nil
    }

    let choiceID = choice.id
    applyButton = PillButton(kind: .apply) { onAction(choiceID, true) }
    applyButton.toolTip = Metrics.applyTitle
    applyButton.setAccessibilityLabel("Apply \(choice.replacement)")
    applyButton.setAccessibilityIdentifier("keyboard.correction.apply")
    applyButton.setAccessibilityHelp(choice.shortcutHint)

    dismissButton = PillButton(kind: .dismiss) { onAction(choiceID, false) }
    dismissButton.toolTip = Metrics.dismissTitle
    dismissButton.setAccessibilityLabel("Dismiss \(choice.typed)")
    dismissButton.setAccessibilityIdentifier("keyboard.correction.dismiss")

    super.init(frame: .zero)
    setAccessibilityIdentifier("keyboard.correction.row")
    for subview in [typedLabel, arrowView, replacementLabel, applyButton, dismissButton] {
      addSubview(subview)
    }
    if let hintLabel { addSubview(hintLabel) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func layout() {
    super.layout()
    let height = bounds.height
    let left = Metrics.rowHorizontalPadding
    var right = bounds.width - Metrics.rowHorizontalPadding

    let dismissX = max(left, right - Metrics.controlSize)
    dismissButton.frame = NSRect(
      x: dismissX, y: ((height - Metrics.controlSize) / 2).rounded(),
      width: Metrics.controlSize, height: Metrics.controlSize)
    right = dismissX - Metrics.spacing

    let applyWidth = Metrics.applyButtonWidth
    let applyX = max(left, right - applyWidth)
    applyButton.frame = NSRect(
      x: applyX, y: ((height - Metrics.controlSize) / 2).rounded(),
      width: applyWidth, height: Metrics.controlSize)
    right = applyX

    if let hintLabel {
      let hintSize = hintLabel.fittingSize
      let hintWidth = ceil(hintSize.width)
      let hintHeight = ceil(hintSize.height)
      let words = typedNaturalWidth + Metrics.arrowWidth + replacementNaturalWidth
      let showHint = right - left >= words + hintWidth + Metrics.spacing * 3 + Metrics.minimumGap
      hintLabel.isHidden = !showHint
      if showHint {
        let hintX = right - Metrics.spacing - hintWidth
        hintLabel.frame = NSRect(
          x: hintX, y: ((height - hintHeight) / 2).rounded(),
          width: hintWidth, height: hintHeight)
        right = hintX
      }
    }

    let wordsBudget = max(
      0, max(left, right - Metrics.minimumGap) - left - Metrics.arrowWidth - Metrics.spacing * 2)
    let typedWidth: CGFloat
    let replacementWidth: CGFloat
    if typedNaturalWidth + replacementNaturalWidth <= wordsBudget {
      typedWidth = typedNaturalWidth
      replacementWidth = replacementNaturalWidth
    } else if replacementNaturalWidth <= wordsBudget * 0.65 {
      replacementWidth = replacementNaturalWidth
      typedWidth = max(0, wordsBudget - replacementWidth)
    } else {
      typedWidth = min(typedNaturalWidth, floor(wordsBudget * 0.35))
      replacementWidth = max(0, wordsBudget - typedWidth)
    }

    let typedHeight = ceil(typedLabel.fittingSize.height)
    typedLabel.frame = NSRect(
      x: left, y: ((height - typedHeight) / 2).rounded(), width: typedWidth, height: typedHeight)

    let arrowX = left + typedWidth + Metrics.spacing
    arrowView.frame = NSRect(
      x: arrowX, y: ((height - 12) / 2).rounded(), width: Metrics.arrowWidth, height: 12)

    let replacementX = arrowX + Metrics.arrowWidth + Metrics.spacing
    let replacementHeight = ceil(replacementLabel.fittingSize.height)
    replacementLabel.frame = NSRect(
      x: replacementX, y: ((height - replacementHeight) / 2).rounded(),
      width: replacementWidth, height: replacementHeight)
  }

  static func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = font
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    field.maximumNumberOfLines = 1
    field.usesSingleLineMode = true
    field.cell?.truncatesLastVisibleLine = true
    return field
  }

  static func makeSymbolView(name: String, fallback: String, font: NSFont, tint: NSColor) -> NSView
  {
    if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
      let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
      let imageView = NSImageView(image: symbol.withSymbolConfiguration(config) ?? symbol)
      imageView.contentTintColor = tint
      imageView.imageScaling = .scaleProportionallyDown
      imageView.setAccessibilityElement(false)
      return imageView
    }
    let label = makeLabel(fallback, font: font, color: tint)
    label.alignment = .center
    label.setAccessibilityElement(false)
    return label
  }
}

@MainActor private final class PillButton: NSView {
  enum Kind { case apply, dismiss }

  private let kind: Kind
  private let onPress: @MainActor () -> Void
  private let iconView: NSView
  private let titleLabel: NSTextField?
  private var trackingArea: NSTrackingArea?
  private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
  private var isPressed = false { didSet { if isPressed != oldValue { needsDisplay = true } } }
  private var isTracking = false

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

  init(kind: Kind, onPress: @escaping @MainActor () -> Void) {
    self.kind = kind
    self.onPress = onPress
    switch kind {
    case .apply:
      iconView = RowView.makeSymbolView(
        name: "checkmark", fallback: "✓", font: Metrics.controlFont, tint: .labelColor)
      let label = RowView.makeLabel(
        Metrics.applyTitle, font: Metrics.controlFont, color: .labelColor)
      label.lineBreakMode = .byClipping
      label.setAccessibilityElement(false)
      titleLabel = label
    case .dismiss:
      iconView = RowView.makeSymbolView(
        name: "xmark", fallback: "×", font: Metrics.controlFont, tint: Palette.dismissText)
      titleLabel = nil
    }
    super.init(frame: .zero)
    addSubview(iconView)
    if let titleLabel { addSubview(titleLabel) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func layout() {
    super.layout()
    switch kind {
    case .apply:
      guard let titleLabel else { return }
      let textSize = titleLabel.fittingSize
      let textWidth = ceil(textSize.width)
      let textHeight = ceil(textSize.height)
      let totalWidth = Metrics.checkmarkWidth + Metrics.applySpacing + textWidth
      let startX = ((bounds.width - totalWidth) / 2).rounded()
      iconView.frame = NSRect(
        x: startX, y: ((bounds.height - 11) / 2).rounded(),
        width: Metrics.checkmarkWidth, height: 11)
      titleLabel.frame = NSRect(
        x: startX + Metrics.checkmarkWidth + Metrics.applySpacing,
        y: ((bounds.height - textHeight) / 2).rounded(),
        width: textWidth, height: textHeight)
    case .dismiss:
      iconView.frame = NSRect(
        x: ((bounds.width - 12) / 2).rounded(), y: ((bounds.height - 12) / 2).rounded(),
        width: 12, height: 12)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let radius = bounds.height / 2
    let capsule = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
    Palette.buttonFill(
      kind: kind, isPressed: isPressed, isHovered: isHovered, appearance: effectiveAppearance
    ).setFill()
    capsule.fill()

    if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      || Palette.style(of: effectiveAppearance).highContrast
    {
      let strokeRect = bounds.insetBy(dx: 0.5, dy: 0.5)
      let border = NSBezierPath(
        roundedRect: strokeRect, xRadius: strokeRect.height / 2, yRadius: strokeRect.height / 2)
      border.lineWidth = 1
      NSColor.labelColor.withAlphaComponent(0.6).setStroke()
      border.stroke()
    }
  }

  override func mouseEntered(with event: NSEvent) { isHovered = true }
  override func mouseExited(with event: NSEvent) { isHovered = false }

  override func mouseDown(with event: NSEvent) {
    guard event.clickCount <= 1 else { return }
    isTracking = true
    isPressed = true
  }

  override func mouseDragged(with event: NSEvent) {
    guard isTracking else { return }
    isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
  }

  override func mouseUp(with event: NSEvent) {
    guard isTracking else { return }
    isTracking = false
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    isPressed = false
    if inside { onPress() }
  }

  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .button }
  override func accessibilityPerformPress() -> Bool {
    onPress()
    return true
  }
}
