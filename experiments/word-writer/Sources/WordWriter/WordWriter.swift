import Foundation

/// One text field, asked anew each time. Nothing here selects, types or pastes, so the writer has
/// no other way to fall back to.
@MainActor public protocol WordField: AnyObject {
  /// Equal for two objects that stand for the same text.
  var document: AnyHashable { get }
  func keyboard() -> KeyboardAnswer
  /// Keys and clicks that went to the apps until now. Nil when nobody counts them.
  var inputs: InputCount? { get }
  /// Nil without a clear answer.
  func look() -> WordLook?
  /// The one call. It names a place, not a word.
  func replace(_ range: NSRange, with text: String) -> WordReply
}

/// Whether the keys go to exactly this field. Only `yes` allows a write.
public enum KeyboardAnswer: Sendable { case yes, no, noAnswer }

/// Only a key may explain a new letter in the text, so everything else is counted apart.
public struct InputCount: Equatable, Sendable {
  public var keys: Int
  public var others: Int
  public init(keys: Int = 0, others: Int = 0) {
    self.keys = keys
    self.others = others
  }
}

/// The whole text and the Selection, out of one answer of the app, so that they belong together.
public struct WordLook: Sendable {
  public let text: String
  public let selection: NSRange
  /// An input method or a dead key has not finished its letter.
  public let composing: Bool
  public init(text: String, selection: NSRange, composing: Bool = false) {
    self.text = text
    self.selection = selection
    self.composing = composing
  }
}

public enum WordReply: Sendable {
  case yes, no
  /// The call may have run, or may still run later.
  case lost
}

/// Why nothing was changed.
public enum WordRefusal: Error, Equatable, Sendable {
  /// The keys go somewhere else, or macOS does not say where.
  case elsewhere, noAnswer
  /// Nobody counts keys and clicks.
  case uncounted
  case unreadable, changed, selection, composing
  /// The Insertion point has to stand behind the word. In front of it, the next typed letter would
  /// move the word.
  case caretNotBehind
  case notAWord, splitsCharacter, tooLong, expired
  /// Another write has not finished.
  case busy
  /// An earlier write in this document did not arrive as asked.
  case stopped
  /// The app said no, and the old text still stands there.
  case refused
}

/// Why the person has to look at the text.
public enum WordDoubt: Equatable, Sendable {
  /// It is neither the old text nor the wanted one.
  case different
  /// The text is right, but the Insertion point moved although nobody touched anything.
  case caret
  case unreadable
  /// The old text still stands there, and the call can still run.
  case mayStillCome
}

public enum WordOutcome {
  /// Read back and right. `undo` is missing when the person did something meanwhile.
  case done(undo: WordEdit?)
  case unchanged(WordRefusal)
  case unsure(WordDoubt)
}

/// One word and its replacement, frozen together with everything that stood around it.
@MainActor public struct WordEdit {
  /// The longest text for an offer, in UTF-16 units. Every look reads the whole text.
  public static let longestText = 50_000
  /// A look has to allow more: the word may grow, and the person may type meanwhile.
  public static let longestLook = 51_000
  private static let mostGrowth = 900

  public let field: any WordField
  public let word: NSRange
  public let old: String
  public let new: String
  fileprivate let inputs: InputCount
  fileprivate let until: ContinuousClock.Instant?
  private let text: String
  private let caret: Int

  /// An offer. After each further key or click it has to be made anew. It belongs into a pause: a
  /// key that was counted before, but that the app has not handled yet, is not noticed here.
  public init(_ word: NSRange, as new: String, in field: any WordField) throws(WordRefusal) {
    if let refusal = field.keyboard().refusal { throw refusal }
    // Counted before the look, so that a key in between is not mistaken for an old one.
    guard let inputs = field.inputs else { throw .uncounted }
    guard let look = field.look() else { throw .unreadable }
    guard look.text.utf16.count <= Self.longestText,
      new.utf16.count - word.length <= Self.mostGrowth
    else { throw .tooLong }
    try self.init(word, as: new, in: field, seen: look, inputs: inputs, until: nil)
  }

  fileprivate init(
    _ word: NSRange, as new: String, in field: any WordField, seen look: WordLook,
    inputs: InputCount, until: ContinuousClock.Instant?
  ) throws(WordRefusal) {
    let text = look.text as NSString
    guard !look.composing else { throw .composing }
    guard look.selection.length == 0 else { throw .selection }
    guard word.location >= 0, word.length > 0, word.length <= text.length,
      word.location <= text.length - word.length, look.selection.location <= text.length
    else { throw .changed }
    let old = text.substring(with: word)
    guard !new.isEmpty, !matchesUnits(old, new),
      (old + new).rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil
    else { throw .notAWord }
    guard look.selection.location > NSMaxRange(word) else { throw .caretNotBehind }
    let result = text.replacingCharacters(in: word, with: new)
    guard Self.isWhole(word, in: look.text),
      Self.isWhole(NSRange(location: word.location, length: new.utf16.count), in: result)
    else { throw .splitsCharacter }
    self.field = field
    self.word = word
    self.old = old
    self.new = new
    self.inputs = inputs
    self.until = until
    self.text = look.text
    caret = look.selection.location
  }

  /// Both ends between whole characters, by the stricter rule: Foundation cuts `กำ` in two, Swift
  /// does not. A word can begin with a mark, such as `ืนะ` for "not" on the wrong layout, but only
  /// where no letter stands in front that the mark belongs to.
  private static func isWhole(_ range: NSRange, in text: String) -> Bool {
    let start = String.Index(utf16Offset: range.location, in: text)
    let end = String.Index(utf16Offset: NSMaxRange(range), in: text)
    guard String.Index(start, within: text.unicodeScalars) != nil,
      String.Index(end, within: text) != nil
    else { return false }
    let space = CharacterSet.whitespacesAndNewlines
    guard let before = text[..<start].unicodeScalars.last, !space.contains(before) else {
      return true
    }
    guard String.Index(start, within: text) != nil, let first = text[start...].unicodeScalars.first
    else { return false }
    return ![.nonspacingMark, .spacingMark, .enclosingMark].contains(
      first.properties.generalCategory)
  }

  /// Nil when everything is as it was frozen.
  fileprivate func refusal(_ look: WordLook) -> WordRefusal? {
    if look.composing { return .composing }
    if look.selection.length > 0 { return .selection }
    guard look.selection.location == caret, matchesUnits(look.text, text) else { return .changed }
    return nil
  }

  /// Where the Insertion point belongs if `look` shows the frozen text with `word` in its place.
  /// Letters typed or deleted at the Insertion point are the person's own, but never more of them
  /// than keys were pressed. Any other difference, anywhere, is none of theirs.
  fileprivate func caret(ifReading word: String, in look: WordLook, keys: Int) -> Int? {
    let was = Array(text.utf16)
    let now = Array(look.text.utf16)
    let front = was[..<self.word.location] + Array(word.utf16)
    let head = front + was[NSMaxRange(self.word)..<caret]
    let tail = was[caret...]
    let end = now.count - tail.count
    guard end >= front.count, now[end...].elementsEqual(tail) else { return nil }
    let kept = min(end, head.count)
    guard now[..<kept].elementsEqual(head[..<kept]) else { return nil }
    guard end != head.count else { return end }
    let own = String(decoding: now[kept..<end] + head[kept...], as: UTF16.self)
    guard own.unicodeScalars.count <= keys, look.selection == NSRange(location: end, length: 0)
    else { return nil }
    return end
  }
}

extension KeyboardAnswer {
  fileprivate var refusal: WordRefusal? {
    switch self {
    case .yes: nil
    case .no: .elsewhere
    case .noAnswer: .noAnswer
    }
  }
}

/// Exact UTF-16, unlike the canonical equality of String.
private func matchesUnits(_ first: String, _ second: String) -> Bool {
  first.utf16.elementsEqual(second.utf16)
}

/// Replaces one word, or does nothing. Undo is the same path with the edit that `done` returns.
///
/// It cannot rule out one thing. Between the last look and the call the text can still move, and
/// the call names only a place. That is looked for afterwards and told as `unsure`. Nothing is ever
/// written a second time to repair it.
@MainActor public final class WordWriter {
  /// Documents in which a write did not arrive as asked. A late call can still run there, so this
  /// holds for every writer of the app.
  private static var stopped: Set<AnyHashable> = []
  private static var busy: Set<AnyHashable> = []
  private let now: () -> ContinuousClock.Instant
  private let wait: (Duration) async -> Void

  public init(
    now: @escaping () -> ContinuousClock.Instant = { .now },
    // A cancelled command still has to learn what its write did.
    wait: @escaping (Duration) async -> Void = { time in
      await Task { try? await Task.sleep(for: time) }.value
    }
  ) {
    self.now = now
    self.wait = wait
  }

  /// `edit` is written exactly as it was frozen, or not at all.
  public func apply(_ edit: WordEdit) async -> WordOutcome {
    let field = edit.field
    let document = field.document
    guard !Self.stopped.contains(document) else { return .unchanged(.stopped) }
    guard Self.busy.insert(document).inserted else { return .unchanged(.busy) }
    defer { Self.busy.remove(document) }
    if let until = edit.until, now() >= until { return .unchanged(.expired) }
    if let refusal = field.keyboard().refusal { return .unchanged(refusal) }
    guard let look = field.look() else { return .unchanged(.unreadable) }
    if let refusal = edit.refusal(look) { return .unchanged(refusal) }
    // Last of all, without asking the app: a key or click since the offer can be on its way to it.
    guard let inputs = field.inputs else { return .unchanged(.uncounted) }
    guard inputs == edit.inputs else { return .unchanged(.changed) }
    let reply = field.replace(edit.word, with: edit.new)
    let outcome = await readBack(edit, after: reply)
    if case .done = outcome { return outcome }
    Self.stopped.insert(document)
    return outcome
  }

  private func readBack(_ edit: WordEdit, after reply: WordReply) async -> WordOutcome {
    let field = edit.field
    let deadline = now().advanced(by: reply == .lost ? .seconds(3) : .milliseconds(500))
    var pause = Duration.milliseconds(3)
    while true {
      // Counted before the look. A key in between is explained by the next round.
      let inputs = field.inputs
      let keys = inputs.map { $0.keys - edit.inputs.keys } ?? 0
      let look = field.look()
      var doubt = WordDoubt.unreadable
      if let look, let caret = edit.caret(ifReading: edit.new, in: look, keys: keys) {
        guard inputs == edit.inputs else {
          // The person may have written this word, and the call without an answer can still run.
          return reply == .lost ? .unsure(.mayStillCome) : .done(undo: nil)
        }
        if look.selection == NSRange(location: caret, length: 0) {
          return .done(undo: undo(edit, seen: look))
        }
        doubt = .caret
      } else if let look {
        let untouched = edit.caret(ifReading: edit.old, in: look, keys: keys) != nil
        if untouched, reply == .no { return .unchanged(.refused) }
        doubt = untouched ? .mayStillCome : .different
      }
      if now() >= deadline { return .unsure(doubt) }
      await wait(pause)
      pause = min(pause * 2, .milliseconds(50))
    }
  }

  /// Only for this very text and Insertion point, before any further key or click.
  private func undo(_ edit: WordEdit, seen look: WordLook) -> WordEdit? {
    let place = NSRange(location: edit.word.location, length: edit.new.utf16.count)
    return try? WordEdit(
      place, as: edit.old, in: edit.field, seen: look, inputs: edit.inputs,
      until: now().advanced(by: .seconds(60)))
  }
}
