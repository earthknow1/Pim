import CoreGraphics
import Foundation

/// One word that was typed in the wrong layout, and what the line beside the sentence says about it.
/// Positions count UTF-16 units of the text that the engine was asked about.
public struct Suggestion: Equatable, Sendable {
  public struct Piece: Equatable, Sendable {
    public let text: String
    /// Not what stands in the field, but what would.
    public let isNew: Bool

    public init(_ text: String, isNew: Bool = false) {
      self.text = text
      self.isNew = isNew
    }
  }

  /// A word that got its answer. Its place moves while somebody types, so it does not count.
  public struct Word: Hashable, Sendable {
    public let typed: String
    public let replacement: String

    public init(typed: String, replacement: String) {
      self.typed = typed
      self.replacement = replacement
    }
  }

  public let word: Word
  public let range: NSRange
  /// Where the sentence of the word begins, behind its spaces.
  public let sentence: Int
  /// What the line can say, the best first. Shorter ones follow for a narrow window.
  public let forms: [[Piece]]

  /// The nearest wrong word before the caret that has no answer yet, nil when there is none.
  public init?(_ question: LayoutQuestion, _ answer: LayoutAnswer, except answered: Set<Word>) {
    let text = question.text as NSString
    let layouts = question.layouts ?? []
    func word(_ correction: LayoutCorrection) -> Word {
      Word(
        typed: text.substring(with: correction.range), replacement: correction.replacement)
    }
    let end = min(text.length, layouts.count)
    let corrections = answer.corrections.filter {
      $0.range.location >= 0 && $0.range.length > 0 && NSMaxRange($0.range) <= end
        && !answered.contains(word($0))
    }
    let caret = question.caret ?? text.length
    let nearest = corrections.last {
      NSMaxRange($0.range) <= caret && Self.isTyped($0, text, layouts)
    }
    guard let nearest else { return nil }
    self.word = word(nearest)
    range = nearest.range
    var start = min(nearest.sentence.location, nearest.range.location)
    let spaces = CharacterSet.whitespacesAndNewlines
    while start < range.location,
      let scalar = Unicode.Scalar(text.character(at: start)), spaces.contains(scalar)
    { start += 1 }
    sentence = start
    var pieces: [Piece] = []
    var position = start
    for item in corrections
    where item.range.location >= position
      && NSMaxRange(item.range) <= NSMaxRange(nearest.range) && Self.isTyped(item, text, layouts)
    {
      if item.range.location > position {
        let gap = NSRange(location: position, length: item.range.location - position)
        pieces.append(Piece(text.substring(with: gap)))
      }
      pieces.append(Piece(item.replacement, isNew: true))
      position = NSMaxRange(item.range)
    }
    let last = [Piece(nearest.replacement, isNew: true)]
    forms = pieces.count > 1 ? [pieces, last] : [last]
  }

  /// Pim speaks only about letters whose keys it has seen. When the letter before them may belong
  /// to the same word, the word began unseen, and half of it is no suggestion.
  static func isTyped(
    _ correction: LayoutCorrection, _ text: NSString, _ layouts: [KeyboardLayout?]
  ) -> Bool {
    let range = correction.range
    guard layouts[range.location..<NSMaxRange(range)].allSatisfy({ $0 != nil })
    else { return false }
    guard range.location > 0, layouts[range.location - 1] == nil else { return true }
    let before = text.character(at: range.location - 1)
    return switch correction.typedIn {
    case .english: !(0x21...0x7E).contains(before)
    case .thai: !(0x0E01...0x0E5B).contains(before)
    }
  }
}

/// Everything measured in one reading of the field. The origin is at the top left of the first
/// screen, as Accessibility gives it, and there is one rectangle for each visible row.
public struct SuggestionScene: Equatable, Sendable {
  /// The sentence up to the caret.
  public var active: [CGRect] = []
  /// Text on the row above the sentence, and on the rows below the caret.
  public var before: [CGRect] = []
  public var after: [CGRect] = []
  /// The row of the caret, and the first one of the field's text.
  public var last: CGRect?
  public var first: CGRect?
  public var caret: CGRect?
  /// The left edge of the text.
  public var column: CGFloat = 0
  public var field = CGRect.zero
  public var window = CGRect.zero
  /// Without the menu bar and the Dock.
  public var screen = CGRect.zero
  /// More text of the paragraph stands behind the caret.
  public var isMiddle = false
  public var isOneLine = false

  public init() {}
}

/// Keeps the line beside the sentence and never on it. Ported from the prototype of December 2026,
/// where it was measured on a Mac. Each number below comes from there.
public struct SuggestionPlacement: Sendable {
  public struct Spot: Equatable, Sendable {
    public let box: CGRect
    let isAbove: Bool
    /// Glass over and under the row of words. More of it where nobody knows what stands behind.
    public let pad: CGFloat
  }

  /// From the end of the glass to the first letter.
  public static let inset: CGFloat = 13
  /// The row of words. The glass is as high as this and twice the pad.
  public static let row: CGFloat = 22
  /// A whole sentence longer than this is harder to read than the new word alone.
  public static let longest: CGFloat = 440
  static let edge: CGFloat = 8
  private static let gap: CGFloat = 4
  private static let near: CGFloat = 2
  private static let boxGap: CGFloat = 12
  private static let reach: CGFloat = 1.5
  private static let thin: CGFloat = 2
  private static let blank: CGFloat = 12

  public private(set) var spot: Spot?
  private var hasMoved = false
  /// The row whose end is so near that the next one counts as written.
  private var heldRow: CGFloat?
  private var strips: [CGRect] = []
  private var down: CGFloat = 0
  private var up: CGFloat = 0
  private var nextRow: CGFloat = 0

  public init() {}

  public mutating func hide() { self = Self() }
  /// The line says something new, so it may move once more.
  public mutating func refresh() { hasMoved = false }

  /// Room for the line, from the first letter of the sentence to the edge of the window.
  public static func room(in scene: SuggestionScene) -> CGFloat {
    min(scene.window.maxX, scene.screen.maxX - 4) - (scene.active.first?.minX ?? 0) + inset - edge
  }

  /// Nil when the sentence is not on view or has no safe place on screen. `more` are letters typed
  /// since the scene was read.
  ///
  /// Prefers above the sentence so typing downward keeps the line steady. When above is blocked,
  /// falls back below and moves down with the text once before trying above again.
  @discardableResult public mutating func place(
    _ scene: SuggestionScene, width: CGFloat, more: Int = 0, isResting: Bool
  ) -> Spot? {
    guard scene.active.contains(where: { $0.intersects(scene.field) }) else {
      hide()
      return nil
    }
    lookAhead(scene, more: more, isResting: isResting)
    let allowed = sides(scene, width).filter { isFree($0.box, in: scene) }
    let same = spot.flatMap { old in allowed.first { $0.isAbove == old.isAbove } }
    let moves = same.map { !$0.isAbove && $0.box.minY != spot?.box.minY } ?? false
    let next: Spot?
    if let same, !(moves && hasMoved) {
      next = same
    } else {
      next = allowed.first { $0 != same } ?? same ?? home(scene, width)
    }
    guard let next else {
      hide()
      return nil
    }
    if moves { hasMoved = true }
    if spot == nil {
      spot = next
      lookAhead(scene, more: more, isResting: isResting)
    }
    spot = next
    return next
  }

  /// The app opens a new row some milliseconds before anybody can read where it is, so a row that
  /// the next letters may open counts as written already.
  private mutating func lookAhead(_ scene: SuggestionScene, more: Int, isResting: Bool) {
    (strips, down, up) = ([], 0, 0)
    guard spot != nil, !scene.isOneLine, let caret = scene.caret, let last = scene.last,
      let first = scene.first
    else {
      heldRow = nil
      return
    }
    let height = caret.height
    let end = scene.field.maxX - (scene.column - scene.field.minX)
    let letters = 0.75 * CGFloat(max(more, 0))
    let row = last.minY.rounded()
    if !isResting, scene.isMiddle || caret.maxX + (Self.reach + letters) * height > end {
      heldRow = row
    }
    guard heldRow == row else {
      heldRow = nil
      return
    }
    let foot = scene.field.maxY - last.maxY
    let isFull = first.minY - scene.field.minY < 2 && foot < 2
    // At the foot of a full field the text goes up instead of down, and so does a composer at the
    // foot of its window.
    let isLow = scene.window.maxY - scene.field.maxY < 3 * height
    let goesUp = isFull || foot < 1.5 * height
    let goesDown = isFull ? !isLow : foot >= 0.75 * height
    func strip(at y: CGFloat) -> CGRect {
      CGRect(x: scene.column, y: y, width: end - scene.column, height: height)
    }
    nextRow = last.maxY
    if goesDown {
      down = height
      strips.append(strip(at: last.maxY))
    }
    if goesUp {
      up = height
      if let top = scene.active.first { strips.append(strip(at: top.minY - height)) }
    }
  }

  /// What the line must never cover.
  static func guarded(_ scene: SuggestionScene) -> [CGRect] {
    guard let caret = scene.caret else { return scene.active }
    let bar = CGRect(
      x: caret.minX, y: caret.minY, width: max(caret.width, 2), height: caret.height)
    return scene.active + [bar]
  }

  static func meets(_ one: CGRect, _ other: CGRect) -> Bool {
    one.minX < other.maxX && other.minX < one.maxX && one.minY < other.maxY
      && other.minY < one.maxY
  }

  private func isFree(_ box: CGRect, in scene: SuggestionScene) -> Bool {
    guard box.width > 0, box.height > 0,
      box.minX >= scene.screen.minX, box.maxX <= scene.screen.maxX,
      box.minY >= scene.screen.minY, box.maxY <= scene.screen.maxY - Self.edge
    else { return false }
    return !(Self.guarded(scene) + strips).contains { Self.meets($0, box) }
  }

  private func sides(_ scene: SuggestionScene, _ width: CGFloat) -> [Spot] {
    guard let first = scene.active.first, let last = scene.active.last else { return [] }
    let isAtFoot = scene.field.maxY - last.maxY < 2
    let isAtTop = first.minY - scene.field.minY < 2
    let isBoxed = isAtFoot && isAtTop || scene.isOneLine
    let isKnown =
      isBoxed || scene.before.contains { $0.minY < first.minY && $0.maxY > first.minY - 2 }
    func pad(_ isKnown: Bool) -> CGFloat {
      isKnown
        ? Self.thin : max(Self.thin, ((first.height + Self.blank - Self.row) / 2).rounded())
    }
    let (padBelow, padAbove) = (pad(isBoxed), pad(isKnown))
    let heightBelow = Self.row + 2 * padBelow
    let heightAbove = Self.row + 2 * padAbove
    var y = last.maxY + (isAtFoot || isBoxed ? Self.boxGap : Self.gap)
    if !strips.isEmpty, nextRow < y { y += down }
    // In TextEdit the zero-length caret can be a row higher than the first glyph.
    let topEdge = min(first.minY, scene.caret?.minY ?? first.minY)
    let top = topEdge - (isAtTop || isBoxed ? Self.boxGap : Self.near) - heightAbove - up
    let right = min(scene.window.maxX, scene.screen.maxX - 4)
    let column = scene.active.map(\.minX).min() ?? first.minX
    let x =
      [first.minX, column].first { $0 - Self.inset + width <= right }
      ?? right - width + Self.inset
    let left = max(scene.screen.minX + 4, x - Self.inset).rounded()
    let below = Spot(
      box: CGRect(x: left, y: y.rounded(.up), width: width, height: heightBelow),
      isAbove: false, pad: padBelow)
    let above = Spot(
      box: CGRect(x: left, y: top.rounded(.down), width: width, height: heightAbove),
      isAbove: true, pad: padAbove)
    return [above, below]
  }

  /// No room beside the sentence: under the window, or in its title bar if free and on screen.
  private func home(_ scene: SuggestionScene, _ width: CGFloat) -> Spot? {
    let size = CGSize(width: width, height: Self.row + 2 * Self.thin)
    let under = CGRect(
      origin: CGPoint(
        x: min(max(scene.screen.minX, scene.window.minX), scene.screen.maxX - width),
        y: scene.window.maxY + Self.edge),
      size: size)
    let bar = CGRect(
      origin: CGPoint(
        x: min(max(scene.screen.minX, scene.window.maxX - width - 3), scene.screen.maxX - width),
        y: scene.window.minY + 3),
      size: size)
    return [under, bar]
      .first { isFree($0, in: scene) }
      .map { Spot(box: $0, isAbove: false, pad: Self.thin) }
  }
}
