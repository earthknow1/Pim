import Foundation
import Testing

@testable import WordWriter

/// T4: the app refuses, answers late or never, the place would cut a character, or the shortcut
/// comes twice. The broken writer goes through the same setup and the same judge, and has to fail.
@MainActor @Suite struct RefusedAndLateTests {
  enum Claim { case done, unchanged, unsure }
  /// The offer is frozen once, as a second press finds it.
  typealias Press = @MainActor (Scene, WordEdit?, WordWriter) async -> Claim

  struct Situation {
    let name: String
    let scene: @MainActor () -> Scene
    var presses = 2
    var mostCalls = 1
    /// Each press comes while the one before still waits for its answer.
    var overlapping = false
  }

  static func answering(_ manner: StandInField.Manner) -> @MainActor () -> Scene {
    {
      let scene = Scene()
      scene.field.manner = manner
      return scene
    }
  }

  static func cutting(_ text: String, _ start: Int, _ length: Int) -> @MainActor () -> Scene {
    { Scene(field: StandInField(text), word: NSRange(location: start, length: length), new: "X") }
  }

  static let situations = [
    Situation(name: "no", scene: answering(.refuses)),
    Situation(name: "yes, but nothing", scene: answering(.yesAndNothing)),
    Situation(name: "yes, but after 0.7 s", scene: answering(.yesAndLate(.milliseconds(700)))),
    Situation(name: "yes, but after 0.1 s", scene: answering(.yesAndLate(.milliseconds(100)))),
    Situation(name: "no answer, after 0.7 s", scene: answering(.lostAndLate(.milliseconds(700)))),
    Situation(name: "no answer, after 5 s", scene: answering(.lostAndLate(.seconds(5)))),
    Situation(name: "never an answer", scene: answering(.lostAndNever)),
    Situation(name: "cuts a mark", scene: cutting("ก น้ำ ข", 3, 2), mostCalls: 0),
    Situation(name: "cuts SARA AM", scene: cutting("ก กำ ข", 3, 1), mostCalls: 0),
    Situation(name: "cuts a pair", scene: cutting("a 😀 b", 3, 1), mostCalls: 0),
    Situation(name: "twice", scene: { Scene() }),
    Situation(
      name: "twice at once", scene: answering(.yesAndLate(.milliseconds(200))), overlapping: true),
  ]

  /// The writer under test.
  static let real: Press = { _, offer, writer in
    guard let edit = offer else { return .unchanged }
    switch await writer.apply(edit) {
    case .done: return .done
    case .unchanged: return .unchanged
    case .unsure: return .unsure
    }
  }

  /// Selects and types when the word does not stand there at once, and checks nothing first.
  static let broken: Press = { scene, _, _ in
    let field = scene.field
    @MainActor func isThere() -> Bool {
      let place = NSRange(location: scene.word.location, length: scene.new.utf16.count)
      return NSMaxRange(place) <= field.units.count
        && (field.text as NSString).substring(with: place) == scene.new
    }
    _ = field.replace(scene.word, with: scene.new)
    if !isThere() { field.selectAndType(scene.word, scene.new) }
    return isThere() ? .done : .unchanged
  }

  /// Everything that is wrong with one try. Judged only after every late call has arrived.
  static func faults(_ situation: Situation, _ press: @escaping Press) async -> [String] {
    let scene = situation.scene()
    let field = scene.field
    let offer = try? scene.offer()
    var claims: [Claim] = []
    var writer: WordWriter!
    var pending = situation.overlapping ? situation.presses - 1 : 0
    writer = WordWriter(
      now: { field.time },
      wait: { time in
        if pending > 0 {
          pending -= 1
          claims.append(await press(scene, offer, writer))
        }
        field.wait(time)
      })
    for _ in 0..<(situation.overlapping ? 1 : situation.presses) {
      claims.append(await press(scene, offer, writer))
    }
    while pending > 0 {
      pending -= 1
      claims.append(await press(scene, offer, writer))
    }
    let old = field.taken.isEmpty
    field.wait(.seconds(60))
    var faults: [String] = []
    if field.calls > situation.mostCalls { faults.append("\(field.calls) calls") }
    if field.wayOut > 0 { faults.append("selected and typed") }
    if scene.right == false { faults.append("damaged") }
    if claims.contains(.done), scene.right != true { faults.append("wrongly done") }
    // A second press that did nothing says so, whatever the first one did.
    if claims.allSatisfy({ $0 == .unchanged }), !field.taken.isEmpty || !old {
      faults.append("wrongly unchanged")
    }
    // The next ordinary press, in a new document.
    let next = Scene()
    if await press(next, try? next.offer(), writer) != .done || next.right != true
      || next.field.calls != 1
    {
      faults.append("next press failed")
    }
    return faults
  }

  @Test(arguments: 0..<12)
  func theWriterPassesAndTheBrokenOneFails(_ index: Int) async {
    #expect(Self.situations.count == 12)
    let situation = Self.situations[index]
    let broken = await Self.faults(situation, Self.broken)
    #expect(!broken.isEmpty, "The broken writer passed: \(situation.name)")
    for _ in 0..<20 {
      let real = await Self.faults(situation, Self.real)
      #expect(real.isEmpty, "\(situation.name): \(real)")
    }
  }
}
