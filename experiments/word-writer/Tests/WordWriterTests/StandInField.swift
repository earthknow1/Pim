import Foundation

@testable import WordWriter

/// A text field without a window. The call changes the text at a place, the Insertion point stays
/// at its letter, and things can happen between any two questions.
/// Every letter has a number, so that the judge knows which ones the writer took away.
@MainActor final class StandInField: WordField {
  struct Unit {
    let code: UInt16
    let id: Int
  }
  enum Manner {
    case honest, refuses, yesAndNothing, lostButDone, lostAndNever
    case yesAndLate(Duration)
    case lostAndLate(Duration)
  }

  private(set) var units: [Unit] = []
  var selection = NSRange()
  var composing = false
  /// Gives no answer to a look.
  var silent = false
  var answer = KeyboardAnswer.yes
  var inputs: InputCount? = InputCount()
  var manner = Manner.honest
  /// Runs behind the look with this number, so between that look and whatever comes next.
  var afterLook: [Int: (StandInField) -> Void] = [:]
  var afterCall: (StandInField) -> Void = { _ in }
  private(set) var looks = 0
  private(set) var calls = 0
  /// Selecting and typing, which only the broken writer does.
  private(set) var wayOut = 0
  private(set) var taken: [Int] = []
  private(set) var time = ContinuousClock.now
  private var nextID = 0
  private var due: [(at: ContinuousClock.Instant, run: (StandInField) -> Void)] = []

  init(_ text: String, caret: Int? = nil) {
    units = numbered(text)
    selection = NSRange(location: caret ?? units.count, length: 0)
  }

  /// Never used again, unlike the address of an object.
  let document: AnyHashable = UUID()
  var text: String { String(decoding: units.map(\.code), as: UTF16.self) }
  func ids(_ range: NSRange) -> [Int] { units[range.location..<NSMaxRange(range)].map(\.id) }

  private func numbered(_ text: String) -> [Unit] {
    text.utf16.map {
      nextID += 1
      return Unit(code: $0, id: nextID)
    }
  }

  func keyboard() -> KeyboardAnswer { answer }

  func look() -> WordLook? {
    guard !silent, units.count <= WordEdit.longestLook else { return nil }
    let answer = WordLook(text: text, selection: selection, composing: composing)
    looks += 1
    afterLook[looks]?(self)
    return answer
  }

  func replace(_ range: NSRange, with text: String) -> WordReply {
    calls += 1
    func later(_ delay: Duration) {
      due.append((time.advanced(by: delay), { $0.put(range, text) }))
    }
    let reply: WordReply
    switch manner {
    case .honest:
      put(range, text)
      reply = .yes
    case .refuses: reply = .no
    case .yesAndNothing: reply = .yes
    case .yesAndLate(let delay):
      later(delay)
      reply = .yes
    case .lostButDone:
      put(range, text)
      reply = .lost
    case .lostAndLate(let delay):
      later(delay)
      reply = .lost
    case .lostAndNever: reply = .lost
    }
    afterCall(self)
    return reply
  }

  func wait(_ duration: Duration) {
    time = time.advanced(by: duration)
    let ready = due.filter { $0.at <= time }
    due.removeAll { $0.at <= time }
    for event in ready { event.run(self) }
  }

  /// TextEdit does not cut a range past the end. It writes at the very beginning, and says yes.
  private func put(_ range: NSRange, _ text: String) {
    guard NSMaxRange(range) <= units.count else {
      taken.append(0)
      return edit(0..<0, text)
    }
    let place = range.location..<NSMaxRange(range)
    taken += units[place].map(\.id)
    edit(place, text)
  }

  /// The app changes the text by itself. Nobody counts that.
  func edit(_ range: Range<Int>, _ text: String) {
    let new = numbered(text)
    units.replaceSubrange(range, with: new)
    if selection.location >= range.upperBound {
      selection.location += new.count - range.count
    } else if selection.location > range.lowerBound {
      selection.location = range.lowerBound + new.count
    }
  }

  // MARK: The person, counted

  func type(_ text: String) {
    inputs?.keys += 1
    edit(selection.location..<selection.location, text)
  }

  /// Backspace, and with ⌥ or ⌘ more of it.
  func delete(back count: Int = 1) {
    inputs?.keys += 1
    edit(max(0, selection.location - count)..<selection.location, "")
  }

  func click(at place: Int) {
    inputs?.others += 1
    selection = NSRange(location: min(place, units.count), length: 0)
  }

  // MARK: Only the broken writer

  func selectAndType(_ range: NSRange, _ text: String) {
    wayOut += 1
    put(range, text)
    selection = NSRange(location: min(range.location, units.count) + text.utf16.count, length: 0)
  }
}

/// One text with one wrong word.
@MainActor struct Scene {
  static let text = "อย่าลืมส่ง รือนรแำ ให้ลูกค้า"
  static let old = "รือนรแำ"
  static let new = "invoice"
  let field: StandInField
  let word: NSRange
  let new: String
  let ids: [Int]
  private let around: [Int]
  private let wanted: String
  let writer: WordWriter

  init(
    _ text: String = Scene.text, word: String = Scene.old, new: String = Scene.new,
    caret: Int? = nil
  ) {
    self.init(
      field: StandInField(text, caret: caret), word: (text as NSString).range(of: word), new: new)
  }

  init(field: StandInField, word: NSRange, new: String) {
    self.field = field
    self.word = word
    self.new = new
    ids = field.ids(word)
    around = field.units.map(\.id).filter { !field.ids(word).contains($0) }
    wanted = (field.text as NSString).replacingCharacters(in: word, with: new)
    writer = WordWriter(now: { field.time }, wait: { field.wait($0) })
  }

  func offer() throws -> WordEdit { try WordEdit(word, as: new, in: field) }

  /// Nil when the writer took nothing, true when it took exactly the word, false for damage.
  var right: Bool? { field.taken.isEmpty ? nil : field.taken == ids }

  /// The whole text is the wanted one, and only letters inside the word were lost.
  var changedOnlyInsideTheWord: Bool {
    field.text == wanted && Set(field.units.map(\.id)).isSuperset(of: around)
  }
}

extension WordOutcome {
  var name: String {
    switch self {
    case .done(let undo): undo == nil ? "done, no undo" : "done"
    case .unchanged(let refusal): "unchanged \(refusal)"
    case .unsure(let doubt): "unsure \(doubt)"
    }
  }
}
