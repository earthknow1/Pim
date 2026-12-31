import Foundation

/// The primary key's source when nothing is selected: text read from the field at press time.
public enum InsertionPointText {
  public static let readLimit = 512

  /// Unchanged prefix needed when keyboard selection would split a composed character.
  public static func leadingClusterPrefix(in text: String, at offset: Int, truncated: Bool)
    -> String
  {
    let contents = text as NSString
    guard offset > 0, offset < contents.length else { return "" }
    let cluster = contents.rangeOfComposedCharacterSequence(at: offset)
    guard cluster.location < offset, !(truncated && cluster.location == 0) else { return "" }
    return contents.substring(
      with: NSRange(location: cluster.location, length: offset - cluster.location))
  }

  /// The UTF-16 range inside `text` that Layout conversion replaces, ending at the Insertion point.
  /// `text` ends at the Insertion point and starts at the line start or the read limit.
  /// Pass `truncated` when `text` starts at the read limit rather than a line start.
  public static func range(before text: String, truncated: Bool) -> NSRange? {
    RustText.insertionRange(text, truncated: truncated)
  }

  /// A letter that Option types, such as é, ß or µ, or an accent of its own. A word with one was
  /// typed as it is meant, because the keys that Pim converts do not have it.
  package static func isOptionLetter(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x300...0x36F, 0x1E00...0x1EFF: true
    case 0xAA...0x3FF: scalar.properties.isAlphabetic
    case 0x2126, 0x212B: true  // Canonical equivalents of Ω and Å.
    default: false
    }
  }

  static func followsOptionLetter(_ offset: Int, in text: String) -> Bool {
    (text as NSString).substring(to: offset).unicodeScalars.last.map(isOptionLetter) ?? false
  }

  /// Trims a raw read that ends at the Insertion point to the line start or `limit` units.
  /// `truncated` means the window starts at the limit rather than at a line start or field start.
  /// `boundary` is the line break already read immediately before the window, when present.
  public static func window(_ text: String, caret: Int, limit: Int = readLimit)
    -> (text: String, truncated: Bool, boundary: String?)
  {
    if let newline = text.rangeOfCharacter(from: .newlines, options: .backwards) {
      return (String(text[newline.upperBound...]), false, String(text[newline]))
    }
    if text.utf16.count > limit {
      var units = text.utf16.suffix(limit)
      if let first = units.first, UTF16.isTrailSurrogate(first) { units = units.dropFirst() }
      return (String(decoding: units, as: UTF16.self), true, nil)
    }
    return (text, caret - text.utf16.count > 0, nil)
  }

  static func endsWithTypingRun(_ text: String, run: String) -> Bool {
    let start = text.utf16.count - run.utf16.count
    guard start >= 0, !run.isEmpty else { return false }
    return matchesReplacementText((text as NSString).substring(from: start), expected: run)
  }

  /// Thai and Latin letters decide the direction; digits and ASCII punctuation follow the letters.
  static func script(of scalar: Unicode.Scalar) -> KeyboardLayout? {
    if (0x0E00...0x0E7F).contains(scalar.value) { return .thai }
    if (65...90).contains(scalar.value) || (97...122).contains(scalar.value) { return .english }
    return nil
  }

  /// Whether a sentence goes on in Thai behind an English word, by the text in front of it.
  /// Thai letters that read as English were typed on the wrong keyboard and count against it.
  @MainActor fileprivate static func goesOnInThai(after text: String) -> Bool {
    func letters(_ text: some StringProtocol) -> Int {
      text.unicodeScalars.count { script(of: $0) == .thai && $0.properties.isAlphabetic }
    }
    return text.split(whereSeparator: \.isWhitespace).reduce(0) { sum, word in
      let thai = letters(word)
      guard thai > 0 else { return sum }
      let slip = LayoutDetection.detect(before: word + " ", mode: .suggest)
      return sum + thai - (slip?.layout == .thai ? 2 * letters(slip?.source ?? "") : 0)
    } > 0
  }

  public static func readWindow(
    available: Int, limit: Int = readLimit, read: (Int) -> String?
  ) -> (text: String, truncated: Bool, boundary: String?)? {
    if available == 0 { return ("", false, nil) }
    // One extra unit shows whether the window starts right after a line break.
    let shorter = min(limit, available - 1)
    let suffixes = [128, 64, 32, 16].filter { $0 < shorter }
    // A longer suffix may span an inline object or start inside a surrogate pair.
    let shortSuffixes = stride(from: min(16, available) - 1, through: 1, by: -1)
    let lengths = [min(limit + 1, available), shorter] + suffixes + Array(shortSuffixes)
    for length in lengths where length > 0 {
      if let text = read(length) { return window(text, caret: available, limit: limit) }
    }
    return nil
  }

  static func snapshot(context: TextContext, paragraphStart: Int?, read: (NSRange) -> String?)
    -> (snapshot: TextSnapshot, truncated: Bool, boundary: TextSnapshot?)?
  {
    let caret = context.selection.location
    let start = paragraphStart ?? 0
    guard (0...caret).contains(start) else { return nil }
    let window = readWindow(available: caret - start) { length in
      read(NSRange(location: caret - length, length: length))
    }
    guard let window else { return nil }
    let length = window.text.utf16.count
    let range = NSRange(location: caret - length, length: length)
    let boundary = window.boundary.map { text in
      let length = text.utf16.count
      return TextSnapshot(
        context: context, range: NSRange(location: range.location - length, length: length),
        text: text)
    }
    var snapshot = TextSnapshot(context: context, range: range, text: window.text)
    snapshot.nativeParagraphStart = paragraphStart
    return (snapshot, window.truncated, boundary)
  }
}

extension TextAccess {
  /// Reads up to the limit in UTF-16 units before a collapsed Insertion point, cut at the line start.
  public func textBeforeInsertionPoint() -> (
    snapshot: TextSnapshot, truncated: Bool, boundary: TextSnapshot?
  )? {
    textBeforeInsertionPoint(checking: { _ in true })
  }

  public func textBeforeInsertionPoint(checking: (TextContext?) -> Bool)
    -> (snapshot: TextSnapshot, truncated: Bool, boundary: TextSnapshot?)?
  {
    let current = context
    guard checking(current), let context = current, context.selection.length == 0 else {
      return nil
    }
    return InsertionPointText.snapshot(
      context: context, paragraphStart: paragraphStart(in: context.origin),
      read: { read($0, in: context.origin, checking: checking) })
  }
}

extension KeyboardLayout {
  /// The keyboard to go on with behind text that was typed on this one and is fixed now, nil to stay.
  /// Every way to fix asks here, because the rule was once put right for one way at a time.
  /// `before` is the text in front of the fix. Nil: it cannot be known, as with a Selection.
  @MainActor public func afterFix(behind before: String?) -> Self? {
    self == .thai && before.map(InsertionPointText.goesOnInThai) == true ? nil : opposite
  }
}
