import AppKit
import SwiftUI

enum PopoverArrowEdge: Equatable, Sendable {
  case leading, trailing, top, bottom
}

/// Unified continuous rounded-rectangle silhouette with an optional curved pointer notch.
struct PopoverBubbleShape: InsettableShape {
  var cornerRadius: CGFloat = 20
  var arrowEdge: PopoverArrowEdge? = nil
  var arrowOffset: CGFloat = 0
  var arrowWidth: CGFloat = 20
  var arrowHeight: CGFloat = 9
  var insetAmount: CGFloat = 0

  func inset(by amount: CGFloat) -> Self {
    var copy = self
    copy.insetAmount += amount
    return copy
  }

  var contentInsets: EdgeInsets {
    switch arrowEdge {
    case .leading: EdgeInsets(top: 0, leading: arrowHeight, bottom: 0, trailing: 0)
    case .trailing: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: arrowHeight)
    case .top: EdgeInsets(top: arrowHeight, leading: 0, bottom: 0, trailing: 0)
    case .bottom: EdgeInsets(top: 0, leading: 0, bottom: arrowHeight, trailing: 0)
    case nil: EdgeInsets()
    }
  }

  func path(in bounds: CGRect) -> Path {
    let rect = bounds.insetBy(dx: insetAmount, dy: insetAmount)
    guard rect.width > 4, rect.height > 4 else { return Path() }
    let r0 = max(0, cornerRadius - insetAmount)
    guard let edge = arrowEdge, arrowHeight > 0 else {
      return RoundedRectangle(cornerRadius: r0, style: .continuous).path(in: rect)
    }

    let ah = min(arrowHeight, min(rect.width, rect.height) * 0.25)
    let body = CGRect(
      x: rect.minX + (edge == .leading ? ah : 0),
      y: rect.minY + (edge == .top ? ah : 0),
      width: rect.width - (edge == .leading || edge == .trailing ? ah : 0),
      height: rect.height - (edge == .top || edge == .bottom ? ah : 0))
    let r = min(r0, min(body.width, body.height) / 2)
    let edgeLength = edge == .top || edge == .bottom ? body.width : body.height
    let hw = min(arrowWidth / 2, max(4, edgeLength / 2 - r))

    // Each pointer is the same curve walking clockwise along its edge. `tangent` runs
    // clockwise and `inward` points from the tip into the body.
    let x = min(max(rect.minX + arrowOffset, body.minX + r + hw), body.maxX - r - hw)
    let y = min(max(rect.minY + arrowOffset, body.minY + r + hw), body.maxY - r - hw)
    let (center, tip, tangent): (CGPoint, CGPoint, CGPoint) =
      switch edge {
      case .top: (.init(x: x, y: body.minY), .init(x: x, y: rect.minY), .init(x: 1, y: 0))
      case .trailing: (.init(x: body.maxX, y: y), .init(x: rect.maxX, y: y), .init(x: 0, y: 1))
      case .bottom: (.init(x: x, y: body.maxY), .init(x: x, y: rect.maxY), .init(x: -1, y: 0))
      case .leading: (.init(x: body.minX, y: y), .init(x: rect.minX, y: y), .init(x: 0, y: -1))
      }
    let inward = CGPoint(x: -tangent.y, y: tangent.x)
    func arrowPoint(_ origin: CGPoint, _ along: CGFloat, _ normal: CGFloat) -> CGPoint {
      CGPoint(
        x: origin.x + tangent.x * along + inward.x * normal,
        y: origin.y + tangent.y * along + inward.y * normal)
    }
    func addPointer(to path: inout Path) {
      path.addLine(to: arrowPoint(center, -hw, 0))
      path.addCurve(
        to: arrowPoint(tip, -1.5, 0.9), control1: arrowPoint(center, -hw * 0.42, 0),
        control2: arrowPoint(tip, -hw * 0.34, 1.0))
      path.addQuadCurve(to: arrowPoint(tip, 1.5, 0.9), control: arrowPoint(tip, 0, -0.3))
      path.addCurve(
        to: arrowPoint(center, hw, 0), control1: arrowPoint(tip, hw * 0.34, 1.0),
        control2: arrowPoint(center, hw * 0.42, 0))
    }

    var path = Path()

    // Start after top-left corner and walk clockwise.
    path.move(to: CGPoint(x: body.minX + r, y: body.minY))
    func side(_ side: PopoverArrowEdge, to end: CGPoint, corner: CGPoint, angle: Double) {
      if edge == side { addPointer(to: &path) }
      path.addLine(to: end)
      path.addArc(
        center: corner, radius: r, startAngle: .degrees(angle - 90),
        endAngle: .degrees(angle), clockwise: false)
    }
    let left = body.minX + r
    let right = body.maxX - r
    let top = body.minY + r
    let bottom = body.maxY - r
    side(.top, to: .init(x: right, y: body.minY), corner: .init(x: right, y: top), angle: 0)
    side(
      .trailing, to: .init(x: body.maxX, y: bottom), corner: .init(x: right, y: bottom), angle: 90)
    side(.bottom, to: .init(x: left, y: body.maxY), corner: .init(x: left, y: bottom), angle: 180)
    side(.leading, to: .init(x: body.minX, y: top), corner: .init(x: left, y: top), angle: 270)
    path.closeSubpath()
    return path
  }
}

/// Wraps AppKit `NSVisualEffectView` for SwiftUI surfaces and pre-macOS 26 fallbacks.
struct VisualEffectBackground: NSViewRepresentable {
  var material: NSVisualEffectView.Material
  var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
  var state: NSVisualEffectView.State = .active

  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = material
    view.blendingMode = blendingMode
    view.state = state
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {
    view.material = material
    view.blendingMode = blendingMode
    view.state = state
  }
}

/// Increase Contrast asks for edges that stand out by at least 3 to 1, on light and dark panels.
enum PanelContrast {
  static let edge = 0.6
}

private struct LiquidGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
  let shape: S
  let interactive: Bool
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    if reduceTransparency || contrast == .increased {
      content
        .background {
          shape
            .fill(Color(nsColor: .windowBackgroundColor))
            .overlay {
              shape.strokeBorder(
                Color.primary.opacity(
                  contrast == .increased
                    ? PanelContrast.edge : colorScheme == .dark ? 0.22 : 0.16),
                lineWidth: 1)
            }
        }
    } else if #available(macOS 26, *) {
      // Reading and editing need the regular material's diffusion over a text-heavy
      // document. Only the small, icon-only selection badge uses clear glass.
      let tint: Color = colorScheme == .dark ? Color(white: 0.12) : .white
      let glass: Glass =
        interactive
        ? .clear.tint(tint.opacity(0.68)).interactive()
        : .regular.tint(tint.opacity(0.45))
      // Exclude the glass material’s rectangular backing from the native shadow mask.
      content.glassEffect(glass, in: shape).clipShape(shape)
    } else {
      content
        .background {
          VisualEffectBackground(material: .popover, blendingMode: .behindWindow, state: .active)
            .clipShape(shape)
            .overlay {
              shape.strokeBorder(
                Color.white.opacity(colorScheme == .dark ? 0.14 : 0.55), lineWidth: 0.75)
            }
        }
    }
  }
}

extension View {
  func liquidGlassSurface<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
    modifier(LiquidGlassSurfaceModifier(shape: shape, interactive: interactive))
  }
}

private struct WritingToolsButtonSurface: ViewModifier {
  enum Kind { case tile, action }

  let kind: Kind
  let isPressed: Bool
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovering = false

  private var level: (dark: Double, light: Double) {
    switch kind {
    case .tile:
      if isPressed { return (0.24, 0.16) }
      return hovering ? (0.17, 0.11) : (0.10, 0.06)
    case .action:
      if isPressed { return (0.28, 0.18) }
      return hovering ? (0.20, 0.125) : (0.13, 0.075)
    }
  }

  func body(content: Content) -> some View {
    let radius: CGFloat = kind == .tile ? 12 : 8.5
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let opacity = colorScheme == .dark ? level.dark : level.light
    return
      content
      .background(shape.fill(Color.primary.opacity(opacity)))
      .overlay {
        if contrast == .increased {
          shape.strokeBorder(Color.primary.opacity(PanelContrast.edge)).allowsHitTesting(false)
        }
      }
      .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1)
      .contentShape(shape)
      .onHover { hovering = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isPressed)
  }
}

/// Hero tile style matching Apple Writing Tools' side-by-side command buttons.
struct WritingToolsTileButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(maxWidth: .infinity, minHeight: 58)
      .modifier(WritingToolsButtonSurface(kind: .tile, isPressed: configuration.isPressed))
  }
}

/// Soft translucent pill style matching Apple Writing Tools' Replace and Copy buttons.
struct WritingToolsActionButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(.primary)
      .padding(.horizontal, 14)
      .padding(.vertical, 6)
      .modifier(WritingToolsButtonSurface(kind: .action, isPressed: configuration.isPressed))
  }
}

struct ResultProgressView: View {
  let caption: String

  var body: some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small).accessibilityHidden(true)
      Text(caption)
        .font(.callout)
        .accessibilityIdentifier("ai.result.processing")
    }
  }
}
