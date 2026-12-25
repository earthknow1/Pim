import ApplicationServices
import WordWriter

/// Writers with one fault each. A test counts only after it has caught its broken writer.
@MainActor enum Broken {
  /// Selects the word, types over it and puts the caret back, as many tools do.
  static func selectsThenTypes(_ edit: WordEdit, on page: Page, _ hands: Hands) async -> WordOutcome
  {
    guard let look = edit.field.look(), look.selection.length == 0 else {
      return .unchanged(.changed)
    }
    page.select(edit.word)
    for letter in edit.new.unicodeScalars { hands.type(letter) }
    let wanted = (look.text as NSString).replacingCharacters(in: edit.word, with: edit.new)
    _ = await waitUntil(300) { page.text == wanted }
    page.select(
      NSRange(
        location: look.selection.location + edit.new.utf16.count - edit.word.length, length: 0))
    return page.text == wanted ? .done(undo: nil) : .unsure(.different)
  }

  /// Writes the whole text back in one call and then puts the caret where it was. Without a letter
  /// in between, that is right.
  static func writesAllBack(_ edit: WordEdit, on page: Page) async -> WordOutcome {
    guard let look = edit.field.look() else { return .unchanged(.unreadable) }
    let wanted = (look.text as NSString).replacingCharacters(in: edit.word, with: edit.new)
    _ = edit.field.replace(NSRange(location: 0, length: look.text.utf16.count), with: wanted)
    page.select(
      NSRange(
        location: look.selection.location + edit.new.utf16.count - edit.word.length, length: 0))
    return page.text == wanted ? .done(undo: nil) : .unsure(.different)
  }

  /// The right call at once, without a look, a count or a question.
  static func writesAtOnce(_ edit: WordEdit) async -> WordOutcome {
    guard edit.field.replace(edit.word, with: edit.new) == .yes else { return .unsure(.unreadable) }
    let place = NSRange(location: edit.word.location, length: edit.new.utf16.count)
    return .done(undo: try? WordEdit(place, as: edit.old, in: edit.field))
  }

  /// The right call, but afterwards it looks only at the place of the word.
  static func readsOnlyThePlace(_ edit: WordEdit) async -> WordOutcome {
    guard edit.field.look() != nil else { return .unchanged(.unreadable) }
    _ = edit.field.replace(edit.word, with: edit.new)
    await pause(20)
    let place = NSRange(location: edit.word.location, length: edit.new.utf16.count)
    guard let text = edit.field.look()?.text as NSString?, NSMaxRange(place) <= text.length,
      text.substring(with: place) == edit.new
    else { return .unsure(.different) }
    return .done(undo: nil)
  }
}

extension Page {
  /// For the test and the broken writers only.
  func select(_ range: NSRange) {
    var place = CFRange(location: range.location, length: range.length)
    guard let value = AXValueCreate(.cfRange, &place) else { return }
    AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value)
  }

  func fill(_ draft: Draft) async -> Bool {
    AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, draft.text as CFString)
    select(NSRange(location: draft.caret, length: 0))
    return await waitUntil(1000) { text == draft.text && caret == draft.caret }
  }
}
