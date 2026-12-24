import AppKit

/// Notice size, placement and Liquid Glass pill view, kept free of AppKit windows so tests can
/// check the arithmetic and draw the pill offscreen.
@MainActor enum NoticeGeometry {
  static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
  static let maxWidth: CGFloat = 356
  /// Space around the label; the label's cell adds another 2 pt on each side of the text.
  static let inset = NSSize(width: 12, height: 6)
  static let multiLineCornerRadius: CGFloat = 14

  /// Pill size for `text`: hugs one line, and past `maxWidth` wraps onto as many lines as the
  /// text needs, because a cut-off error message cannot be read anywhere else.
  static func size(for text: String, availableWidth: CGFloat = maxWidth) -> NSSize {
    let width = min(maxWidth, floor(availableWidth))
    let bounds = NSRect(
      x: 0, y: 0, width: max(1, width - inset.width * 2), height: CGFloat.greatestFiniteMagnitude)
    // Measured with the cell that draws the text, whose Thai line breaks differ from
    // `NSString.boundingRect`.
    let fit = label(text).cell?.cellSize(forBounds: bounds) ?? .zero
    return NSSize(
      width: ceil(fit.width) + inset.width * 2, height: ceil(fit.height) + inset.height * 2)
  }

  /// Liquid Glass capsule/pill on macOS 26+, falling back to popover vibrancy on macOS 14–25 and
  /// crisp opaque windowBackground when Reduce Transparency is enabled.
  static func view(for text: String, availableWidth: CGFloat = maxWidth) -> NSView {
    let size = size(for: text, availableWidth: availableWidth)
    let singleLineHeight = ceil(font.ascender - font.descender + font.leading) + inset.height * 2
    let cornerRadius = size.height <= singleLineHeight + 4 ? size.height / 2 : multiLineCornerRadius
    let label = label(text)
    label.frame = NSRect(origin: .zero, size: size).insetBy(dx: inset.width, dy: inset.height)

    if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
      let solid = NSView(frame: NSRect(origin: .zero, size: size))
      solid.wantsLayer = true
      solid.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
      solid.layer?.cornerRadius = cornerRadius
      solid.layer?.masksToBounds = true
      solid.layer?.borderWidth = 1
      let edge =
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? PanelContrast.edge : 0.18
      solid.layer?.borderColor = NSColor.labelColor.withAlphaComponent(edge).cgColor
      solid.addSubview(label)
      return solid
    }

    if #available(macOS 26, *) {
      let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
      glass.style = .clear
      glass.cornerRadius = cornerRadius
      glass.tintColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark ? NSColor(white: 0.12, alpha: 0.68) : NSColor(white: 1.0, alpha: 0.68)
      }
      let container = NSView(frame: NSRect(origin: .zero, size: size))
      container.addSubview(label)
      glass.contentView = container
      return glass
    }

    let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
    background.material = .popover
    background.blendingMode = .behindWindow
    background.state = .active
    background.wantsLayer = true
    background.layer?.cornerRadius = cornerRadius
    background.layer?.masksToBounds = true
    background.addSubview(label)
    return background
  }

  private static func label(_ text: String) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = font
    label.textColor = .labelColor
    return label
  }

  static func layout(for text: String, anchor: AIResultAnchor) -> (view: NSView, frame: NSRect) {
    // Reserve the 10 pt margin on each side used by AIResultAnchor.place.
    let pill = view(for: text, availableWidth: anchor.visible.width - 20)
    return (pill, anchor.place(pill.frame.size, pointsToSelection: false).frame)
  }

  static func layout(
    for text: String, caret: CGRect?, field: CGRect?, mouse: NSPoint,
    screens: [(frame: NSRect, visible: NSRect)]
  ) -> (view: NSView, frame: NSRect) {
    let primaryTop = screens.first?.frame.maxY ?? 0
    let anchor = (caret ?? field).map { NSPoint(x: $0.minX, y: primaryTop - $0.midY) } ?? mouse
    let screen =
      screens.first { $0.frame.contains(anchor) } ?? screens.first { $0.frame.contains(mouse) }
    let safe = screen?.visible.insetBy(dx: 8, dy: 8)
    let pill = view(for: text, availableWidth: safe?.width ?? maxWidth)
    let size = pill.frame.size
    var point = origin(
      caret: caret, field: field, mouse: mouse, primaryTop: primaryTop, size: size,
      visible: screen?.visible)
    if let safe {
      point.x = min(max(point.x, safe.minX), safe.maxX - size.width)
      point.y = min(max(point.y, safe.minY), safe.maxY - size.height)
    }
    return (pill, NSRect(origin: point, size: size))
  }

  /// Bottom-left corner of the Notice in Cocoa coordinates.
  /// `caret` and `field` are AX rectangles (top-left origin on the primary display).
  /// Preference: under the Insertion point, then under the field's left edge, then by the mouse.
  /// An anchor too close to the bottom of `visible` puts the Notice above it instead.
  static func origin(
    caret: CGRect?, field: CGRect?, mouse: NSPoint, primaryTop: CGFloat, size: NSSize,
    visible: NSRect? = nil
  ) -> NSPoint {
    guard let anchor = caret ?? field else {
      return NSPoint(x: mouse.x + 16, y: mouse.y - size.height - 24)
    }
    let below = primaryTop - anchor.maxY - size.height - 6
    if let visible, below < visible.minY + 8 {
      return NSPoint(x: anchor.minX, y: primaryTop - anchor.minY + 6)
    }
    return NSPoint(x: anchor.minX, y: below)
  }
}
