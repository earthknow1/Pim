import Foundation

/// What the text has to be after a person's steps, worked out without the writer.
struct Draft: Equatable {
  private(set) var text: String
  private(set) var caret: Int

  init(_ text: String, caret: Int) {
    self.text = text
    self.caret = caret
  }

  private mutating func put(_ new: String, over range: NSRange) {
    text = (text as NSString).replacingCharacters(in: range, with: new)
    caret = range.location + new.utf16.count
  }

  /// Only steps whose result is certain. The steps of the accidents are read from the app instead.
  mutating func take(_ step: Step) {
    switch step {
    case .letter(let letter):
      put(String(Character(letter)), over: NSRange(location: caret, length: 0))
    case .enter: put("\n", over: NSRange(location: caret, length: 0))
    case .backspace:
      let last = (text as NSString).substring(with: NSRange(location: caret - 1, length: 1))
      precondition(last.unicodeScalars.first?.properties.generalCategory != .nonspacingMark)
      put("", over: NSRange(location: caret - 1, length: 1))
    case .click(_, let line):
      let lines = text.components(separatedBy: "\n")
      caret = lines[...line].joined(separator: "\n").utf16.count
    case .deleteWord, .deleteLine, .undo: preconditionFailure("read these from the app")
    }
  }

  /// The word at its place exchanged, the caret kept among its letters.
  func with(_ new: String, at place: NSRange) -> Draft {
    Draft(
      (text as NSString).replacingCharacters(in: place, with: new),
      caret: caret + new.utf16.count - place.length)
  }
}

/// A document with a sentence in it. The keys type the sentence, the rest was there before.
struct Setting {
  let sample: Sample
  let above: String
  /// In the same line behind the caret.
  let rest: String
  let below: String
  let name: String

  init(_ sample: Sample, _ number: Int) {
    self.sample = sample
    let first = "first line ok\n"
    let last = "\nthird line ok"
    switch number % 4 {
    case 0: (above, rest, below, name) = ("", "", "\nsecond line ok" + last, "first paragraph")
    case 1: (above, rest, below, name) = (first, "", last, "middle paragraph")
    case 2: (above, rest, below, name) = (first + "second line ok\n", "", "", "last paragraph")
    default: (above, rest, below, name) = (first, " and more", last, "caret in the middle")
    }
  }

  var empty: Draft { Draft(above + rest + below, caret: above.utf16.count) }
  var before: Draft {
    Draft(above + sample.typed + rest + below, caret: (above + sample.typed).utf16.count)
  }
  var place: NSRange {
    NSRange(location: above.utf16.count + sample.place.location, length: sample.place.length)
  }
  var wanted: Draft { before.with(sample.right, at: place) }
}
