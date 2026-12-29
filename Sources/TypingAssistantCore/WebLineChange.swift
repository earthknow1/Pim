import ApplicationServices
import Foundation

@MainActor protocol SelectableMarkers: TextMarkers {
  func select(from start: Marker, to end: Marker) -> Bool
}

@MainActor extension AXUIElement: SelectableMarkers {
  func select(from start: AXTextMarker, to end: AXTextMarker) -> Bool {
    guard let range = range(from: start, to: end) else { return false }
    return setAttribute("AXSelectedTextMarkerRange", to: range) == .success
  }
}

/// The end of a middle line in a web field of Chromium, where an index reaches the next paragraph.
///
/// The markers of the caret or the selection still know their own paragraph. Pim selects the text by
/// those and types over it. A probe did so in Chrome 159 and kept the lines apart in 22 of 24 tries,
/// the other two began with a wrong start. This code has not met a browser.
@MainActor extension WebLine {
  /// A change that stays in one paragraph.
  struct Change<Marker> {
    /// The text to replace.
    let range: NSRange
    /// The start of the paragraph where the change starts with it, because that index can also be
    /// the end of the paragraph above. Nil elsewhere.
    let start: Marker?
    let end: Marker
    /// What was selected before the write.
    let selection: NSRange
    let selected: (start: Marker, end: Marker)
    /// For a single word, set both endpoints by marker before sending any keys.
    var wordStart: Marker?
  }

  /// Only one layout word or its inverse, in one run, ending at a shared index.
  /// Walk by grapheme, measure by UTF-16 and never select into the next paragraph by index.
  static func wordChange<Field: TextMarkers>(
    _ snapshot: TextSnapshot, with text: String, instead writer: Writer, in field: Field,
    canSelectMarkers: @autoclosure () -> Bool
  ) -> Change<Field.Marker>? {
    let deadline = ContinuousClock.now.advanced(by: timeLimit)
    let selection = snapshot.context.selection
    let length = snapshot.range.length
    guard writer == .refused(.lineBelow), !snapshot.isAutoCorrection,
      snapshot.layoutWrite != nil || snapshot.bringsBackText,
      selection.length == 0, (1...16).contains(length), length == snapshot.text.utf16.count,
      (1...16).contains(text.utf16.count), !snapshot.text.contains(where: \.isWhitespace),
      !text.contains(where: \.isWhitespace), !snapshot.startsAtLeadingMark,
      text.unicodeScalars.first?.properties.generalCategory != .nonspacingMark,
      canSelectMarkers(),
      var change = change(
        to: snapshot.range, with: text, replacing: snapshot.text,
        selection: selection, instead: writer, in: field),
      let run = field.element(at: change.end), field.isTextRun(run),
      let next = field.marker(after: change.end), field.length(from: change.end, to: next) == 0
    else { return nil }
    var start = change.end
    for _ in 0..<length {
      guard ContinuousClock.now < deadline, let prior = field.marker(before: start),
        field.element(at: prior) == run, let size = field.length(from: prior, to: change.end),
        size <= length, ContinuousClock.now < deadline
      else { return nil }
      if size == length {
        change.wordStart = prior
        return change
      }
      start = prior
    }
    return nil
  }

  /// Nil where `writer` is enough, where the field is too slow, and unless the field names one
  /// paragraph for both ends of the change.
  static func change<Field: TextMarkers>(
    to target: NSRange, with text: String, replacing source: String, selection: NSRange,
    instead writer: Writer, in field: Field
  ) -> Change<Field.Marker>? {
    guard writer != .any, writer != .keysInText, writer != .refused(.noFieldAnswer),
      writer != .refused(.objectInTheWay)
    else { return nil }
    let caret = NSMaxRange(selection)
    let isSelected = target == selection && target.length > 0
    guard NSMaxRange(target) == caret, isSelected || selection.length == 0,
      // Undo types the source, so both have to be plain text of one line.
      !text.contains(where: isSpecial), !source.contains(where: isSpecial),
      let selected = field.selectedMarkers,
      let ownStart = field.previousParagraphStart(before: selected.end),
      let sinceStart = field.length(from: ownStart, to: selected.end), sinceStart > 0,
      let isNextLine = startsParagraph(selected.end, in: field)
    else { return nil }
    var end = selected.end
    if isNextLine {
      // A triple click ends at the start of the next paragraph, one step behind its own.
      guard isSelected, let before = field.marker(before: end),
        field.length(from: before, to: end) == 0, startsParagraph(before, in: field) == false,
        field.length(from: ownStart, to: before) == sinceStart
      else { return nil }
      end = before
    }
    // The paragraph of a field in a line of text can start in front of the field.
    let position = max(0, caret - sinceStart)
    guard target.location >= position else { return nil }
    let startsLine = target.location == position && sinceStart <= caret
    // The writer takes the letter before a leading mark along, here from another paragraph.
    guard
      !startsLine || position == 0
        || source.unicodeScalars.first?.properties.generalCategory != .nonspacingMark
    else { return nil }
    return Change(
      range: target, start: startsLine ? ownStart : nil, end: end, selection: selection,
      selected: selected)
  }

  /// A break or a tab can act as its key, and an image shows as one character that is no text.
  private static func isSpecial(_ character: Character) -> Bool {
    character.isNewline || character == "\t" || character == "\u{FFFC}"
  }

  /// Whether the selection or the caret is in its own paragraph. A field that does not answer
  /// counts as a no.
  private static func isKept<Field: TextMarkers>(
    _ selection: NSRange, of change: Change<Field.Marker>, in field: Field
  ) -> Bool {
    guard let now = field.selectedMarkers, startsParagraph(now.end, in: field) == false
    else { return false }
    if change.wordStart != nil, selection.length > 0 {
      guard selection == change.range, let run = field.element(at: change.end),
        field.isTextRun(run), field.element(at: now.start) == run,
        field.element(at: now.end) == run,
        field.length(from: now.start, to: now.end) == selection.length,
        field.length(from: now.end, to: change.end) == 0
      else { return false }
    }
    return selection != change.range || change.start == nil
      || startsParagraph(now.start, in: field) == true
  }

  /// Brings both ends of the selection back into the paragraph of the change, and says whether the
  /// field shows them there. A caret is only checked.
  static func keep<Field: SelectableMarkers>(
    _ selection: NSRange, of change: Change<Field.Marker>, in field: Field,
    isCurrent: () -> Bool
  ) async -> Bool {
    if isKept(selection, of: change, in: field) { return isCurrent() }
    guard change.wordStart == nil, selection == change.range, selection.length > 0, isCurrent(),
      let start = change.start ?? field.selectedMarkers?.start,
      field.select(from: start, to: change.end)
    else { return false }
    // The setter returns before the page has moved its selection.
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(100))
    var delay = ReadbackDelay()
    while !isKept(selection, of: change, in: field) {
      guard ContinuousClock.now < deadline else { return false }
      do { try await delay.wait(until: deadline) } catch { return false }
    }
    return isCurrent()
  }
}
