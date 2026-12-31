import CoreGraphics
import Foundation

/// Places the persistent Thai spelling panel above the caret and active text so the list grows
/// upward without moving under the user's cursor, while clamping to the usable screen and staying
/// clear of the layout suggestion strip.
public struct SpellingPlacement: Sendable {
  public struct Spot: Equatable, Sendable {
    public let box: CGRect
    public let isAbove: Bool

    public init(box: CGRect, isAbove: Bool) {
      self.box = box
      self.isAbove = isAbove
    }
  }

  public static let screenEdge: CGFloat = 8
  public static let textGap: CGFloat = 8
  public static let boxGap: CGFloat = 12
  public static let avoidanceGap: CGFloat = 8
  public static let minWidth: CGFloat = 160

  public private(set) var spot: Spot?
  private var anchoredScreen: CGRect?
  private var anchoredField: CGRect?

  public init() {}

  public mutating func hide() { self = Self() }

  /// Computes a safe top-left screen rect for the spelling panel, or nil when active text is out
  /// of view or no safe space exists without overlapping guarded text, caret, or `avoiding`.
  @discardableResult public mutating func place(
    _ scene: SuggestionScene, size: CGSize, minHeight: CGFloat, avoiding: CGRect? = nil
  ) -> Spot? {
    guard size.width > 0, size.height > 0, minHeight > 0 else {
      hide()
      return nil
    }
    let inset = scene.screen.insetBy(dx: Self.screenEdge, dy: Self.screenEdge)
    let usableMinX = inset.minX.rounded(.up)
    let usableMaxX = inset.maxX.rounded(.down)
    let usableMinY = inset.minY.rounded(.up)
    let usableMaxY = inset.maxY.rounded(.down)
    guard usableMaxX > usableMinX, usableMaxY > usableMinY else {
      hide()
      return nil
    }
    let usable = CGRect(
      x: usableMinX, y: usableMinY, width: usableMaxX - usableMinX, height: usableMaxY - usableMinY)
    let requiredWidth = min(size.width, Self.minWidth)
    guard usable.width >= requiredWidth, usable.height >= min(size.height, minHeight) else {
      hide()
      return nil
    }
    let width = min(size.width.rounded(.up), usable.width)
    let desiredHeight = min(size.height.rounded(.up), usable.height)
    let requiredHeight = min(desiredHeight, minHeight.rounded(.up))

    guard hasVisibleAnchor(in: scene) else {
      hide()
      return nil
    }
    let guarded = SuggestionPlacement.guarded(scene)
    let anchorRects = guarded.filter { $0.height > 0 }
    guard let firstAnchor = anchorRects.first else {
      hide()
      return nil
    }
    let anchorBounds = anchorRects.dropFirst().reduce(firstAnchor) { $0.union($1) }
    let avoid = avoiding.flatMap { $0.isEmpty ? nil : $0 }

    let isAtTop = !scene.field.isEmpty && anchorBounds.minY - scene.field.minY < 2
    let isAtFoot = !scene.field.isEmpty && scene.field.maxY - anchorBounds.maxY < 2
    let isBoxed = scene.isOneLine || (isAtTop && isAtFoot)
    let gapAbove = (isAtTop || isBoxed) ? Self.boxGap : Self.textGap
    let gapBelow = (isAtFoot || isBoxed) ? Self.boxGap : Self.textGap

    let baseX = chosenX(
      in: scene, anchorBounds: anchorBounds, usable: usable, width: width)

    let above = placeSide(
      isAbove: true, baseX: baseX, width: width, desiredHeight: desiredHeight,
      requiredHeight: requiredHeight, anchorBounds: anchorBounds, gap: gapAbove,
      usable: usable, guarded: guarded, avoiding: avoid)
    let below = placeSide(
      isAbove: false, baseX: baseX, width: width, desiredHeight: desiredHeight,
      requiredHeight: requiredHeight, anchorBounds: anchorBounds, gap: gapBelow,
      usable: usable, guarded: guarded, avoiding: avoid)

    let next: Spot?
    if let previous = spot, !previous.isAbove, let below,
      below.box.minY == previous.box.minY
    {
      // Stay below while typing on the same top-blocked line to avoid jumping across text.
      next = below
    } else {
      next = above ?? below
    }

    guard let next else {
      hide()
      return nil
    }
    spot = next
    anchoredScreen = scene.screen
    anchoredField = scene.field
    return next
  }

  private func hasVisibleAnchor(in scene: SuggestionScene) -> Bool {
    if !scene.active.isEmpty {
      return scene.field.isEmpty
        ? scene.active.contains { SuggestionPlacement.meets($0, scene.screen) }
        : scene.active.contains { $0.intersects(scene.field) }
    }
    guard let caret = scene.caret, caret.height > 0 else { return false }
    let bar = CGRect(
      x: caret.minX, y: caret.minY, width: max(caret.width, 2), height: caret.height)
    return scene.field.isEmpty
      ? SuggestionPlacement.meets(bar, scene.screen)
      : SuggestionPlacement.meets(bar, scene.field)
  }

  private func chosenX(
    in scene: SuggestionScene, anchorBounds: CGRect, usable: CGRect, width: CGFloat
  ) -> CGFloat {
    func clamp(_ raw: CGFloat) -> CGFloat {
      min(max(raw.rounded(), usable.minX), usable.maxX - width)
    }
    let sentenceX =
      scene.active.first?.minX ?? (scene.column > 0 ? scene.column : anchorBounds.minX)
    let caretX = scene.caret?.minX ?? scene.active.last?.maxX ?? anchorBounds.maxX
    let preferred =
      caretX >= sentenceX && caretX <= sentenceX + width
      ? clamp(sentenceX)
      : clamp(caretX - width * 0.5)

    guard let previous = spot, anchoredScreen == scene.screen else { return preferred }
    if let oldField = anchoredField, !oldField.isEmpty, !scene.field.isEmpty,
      abs(oldField.minX - scene.field.minX) > 40
    {
      return preferred
    }
    let retained = clamp(previous.box.minX)
    let horizontalSpan = scene.field.isEmpty ? anchorBounds : anchorBounds.union(scene.field)
    let inReach =
      retained + width >= horizontalSpan.minX - 24 && retained <= horizontalSpan.maxX + 24
    return inReach ? retained : preferred
  }

  private func placeSide(
    isAbove: Bool, baseX: CGFloat, width: CGFloat, desiredHeight: CGFloat,
    requiredHeight: CGFloat, anchorBounds: CGRect, gap: CGFloat, usable: CGRect,
    guarded: [CGRect], avoiding: CGRect?
  ) -> Spot? {
    func valid(_ box: CGRect) -> Spot? {
      guard isFree(box, usable: usable, guarded: guarded, avoiding: avoiding) else { return nil }
      return Spot(box: box, isAbove: isAbove)
    }

    func directBox(at x: CGFloat, bottomLimit: CGFloat, topLimit: CGFloat) -> CGRect? {
      let available = bottomLimit - topLimit
      guard available >= requiredHeight else { return nil }
      let height = min(desiredHeight, available).rounded(.down)
      let y = isAbove ? bottomLimit - height : topLimit
      return CGRect(x: x, y: y, width: width, height: height)
    }

    let sideBottom = isAbove ? (anchorBounds.minY - gap).rounded(.down) : usable.maxY.rounded(.down)
    let sideTop = isAbove ? usable.minY.rounded(.up) : (anchorBounds.maxY + gap).rounded(.up)

    if let box = directBox(at: baseX, bottomLimit: sideBottom, topLimit: sideTop),
      let spot = valid(box)
    {
      return spot
    }

    guard let avoiding else { return nil }

    if isAbove {
      let stackedBottom = min(sideBottom, (avoiding.minY - Self.avoidanceGap).rounded(.down))
      if let box = directBox(at: baseX, bottomLimit: stackedBottom, topLimit: sideTop),
        let spot = valid(box)
      {
        return spot
      }
      let betweenTop = max(sideTop, (avoiding.maxY + Self.avoidanceGap).rounded(.up))
      if let box = directBox(at: baseX, bottomLimit: sideBottom, topLimit: betweenTop),
        let spot = valid(box)
      {
        return spot
      }
    } else {
      let stackedTop = max(sideTop, (avoiding.maxY + Self.avoidanceGap).rounded(.up))
      if let box = directBox(at: baseX, bottomLimit: sideBottom, topLimit: stackedTop),
        let spot = valid(box)
      {
        return spot
      }
      let betweenBottom = min(sideBottom, (avoiding.minY - Self.avoidanceGap).rounded(.down))
      if let box = directBox(at: baseX, bottomLimit: betweenBottom, topLimit: sideTop),
        let spot = valid(box)
      {
        return spot
      }
    }

    let rightX = (avoiding.maxX + Self.avoidanceGap).rounded(.up)
    let leftX = (avoiding.minX - Self.avoidanceGap - width).rounded(.down)
    let candidates =
      abs(rightX - baseX) <= abs(leftX - baseX) ? [rightX, leftX] : [leftX, rightX]
    for x in candidates {
      guard x >= usable.minX, x + width <= usable.maxX else { continue }
      if let box = directBox(at: x, bottomLimit: sideBottom, topLimit: sideTop),
        let spot = valid(box)
      {
        return spot
      }
    }

    return nil
  }

  private func isFree(
    _ box: CGRect, usable: CGRect, guarded: [CGRect], avoiding: CGRect?
  ) -> Bool {
    guard box.width > 0, box.height > 0,
      box.minX >= usable.minX, box.maxX <= usable.maxX,
      box.minY >= usable.minY, box.maxY <= usable.maxY
    else { return false }
    if guarded.contains(where: { SuggestionPlacement.meets($0, box) }) { return false }
    if let avoiding, SuggestionPlacement.meets(avoiding, box) { return false }
    return true
  }
}
