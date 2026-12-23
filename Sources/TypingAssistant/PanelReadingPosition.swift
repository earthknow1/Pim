import AppKit

/// Preserve the visible text when a result is rebuilt in a new view, where a pixel offset alone can jump paragraphs.
@MainActor struct PanelReadingPosition {
  private weak var scroll: NSScrollView?
  private let character: Int
  private let offset: CGFloat
  private let horizontal: CGFloat

  init?(_ scroll: NSScrollView?) {
    guard let scroll, let view = scroll.documentView as? NSTextView,
      let manager = view.layoutManager, let container = view.textContainer,
      !view.string.isEmpty
    else { return nil }
    let origin = scroll.contentView.bounds.origin
    let inset = view.textContainerOrigin
    let point = NSPoint(x: 0, y: max(0, origin.y - inset.y))
    let glyph = manager.glyphIndex(for: point, in: container)
    guard glyph < manager.numberOfGlyphs else { return nil }
    let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    self.scroll = scroll
    character = manager.characterIndexForGlyph(at: glyph)
    offset = origin.y - rect.minY - inset.y
    horizontal = origin.x
  }

  func restore(in destination: NSScrollView? = nil) {
    guard let scroll = destination ?? scroll, let view = scroll.documentView as? NSTextView,
      view.window != nil,
      let manager = view.layoutManager,
      character < view.string.utf16.count
    else { return }
    manager.ensureLayout(forCharacterRange: NSRange(location: character, length: 1))
    let glyph = manager.glyphIndexForCharacter(at: character)
    guard glyph < manager.numberOfGlyphs else { return }
    let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    let clip = scroll.contentView
    let next = NSPoint(x: horizontal, y: rect.minY + view.textContainerOrigin.y + offset)
    clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: next, size: clip.bounds.size)).origin)
    scroll.reflectScrolledClipView(clip)
  }
}
