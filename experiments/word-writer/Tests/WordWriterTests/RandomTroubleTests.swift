import Foundation
import Testing

@testable import WordWriter

/// Many texts and moments at once, with fixed seeds. It shows how the logic behaves, not how often
/// anything happens in an app.
@MainActor @Suite struct RandomTroubleTests {
  private struct Numbers: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  private enum Trouble {
    /// The person deletes, which can take the word away.
    case deletion
    /// A letter inside the word becomes another one.
    case insideTheWord
    case other
  }

  private static func event(_ numbers: inout Numbers, word: NSRange)
    -> (kind: Trouble, run: (StandInField) -> Void)
  {
    let place = Double.random(in: 0..<1, using: &numbers)
    let added = ["x", "ก", " ", Scene.old, Scene.text, "\n"].randomElement(using: &numbers)!
    switch Int.random(in: 0..<11, using: &numbers) {
    case 0, 1: return (.other, { $0.type("ด") })
    case 2: return (.deletion, { $0.delete() })
    case 3: return (.deletion, { $0.delete(back: Int(place * 24)) })
    case 4, 5: return (.other, { $0.edit(0..<0, added) })
    case 6:
      return (
        .other,
        {
          let at = Int(place * Double($0.units.count))
          $0.edit(at..<at, added)
        }
      )
    case 7:
      return (
        .other,
        {
          let at = Int(place * Double($0.units.count))
          $0.edit(at..<min(at + 1, $0.units.count), "")
        }
      )
    case 8:
      let at = word.location + Int(place * Double(word.length))
      return (.insideTheWord, { if at < $0.units.count { $0.edit(at..<at + 1, "z") } })
    default: return (.other, { $0.click(at: Int(place * Double($0.units.count))) })
    }
  }

  private static let scenes: [@MainActor () -> Scene] = [
    { Scene() },
    { Scene("ก wmp ค่ะ", word: "wmp", new: "ไทย") },
    { Scene("ไทย wmp ไทย ", word: "wmp", new: "ไทย") },
    { Scene("my adress ok", word: "adress", new: "address") },
    { Scene("a 😀 wmp กำ\nbetween\nend", word: "wmp", new: "ไทย", caret: 11) },
  ]

  /// Damage is told, except in the two cases that nobody can see in the text: a letter inside the
  /// word changed, or the word was deleted near the end of the text, each after the last check.
  @Test func randomTroubleIsNotHidden() async throws {
    var counts: [String: Int] = [:]
    var hidden = 0
    var byPlaceOnly = 0
    for seed in UInt64(0)..<20_000 {
      var numbers = Numbers(state: seed)
      let manners: [StandInField.Manner] = [
        .honest, .honest, .honest, .honest, .refuses, .yesAndNothing, .lostButDone, .lostAndNever,
        .yesAndLate(.milliseconds(Int.random(in: 1...1000, using: &numbers))),
        .lostAndLate(.milliseconds(Int.random(in: 1...4000, using: &numbers))),
      ]
      let index = Int(seed) % Self.scenes.count
      let scene = Self.scenes[index]()
      let field = scene.field
      let edit = try scene.offer()
      field.manner = manners.randomElement(using: &numbers)!
      let between = Self.event(&numbers, word: scene.word)
      var kinds: [Trouble] = []
      if Bool.random(using: &numbers) {
        kinds.append(between.kind)
        // One time in three the key comes after the count was compared.
        let late = Int.random(in: 0..<3, using: &numbers) == 0
        field.afterLook[2] = {
          let before = $0.inputs
          between.run($0)
          if late { $0.inputs = before }
        }
      }
      if Int.random(in: 0..<4, using: &numbers) == 0 {
        let event = Self.event(&numbers, word: scene.word)
        kinds.append(event.kind)
        field.afterCall = event.run
      }
      if Int.random(in: 0..<8, using: &numbers) == 0 {
        Self.event(&numbers, word: scene.word).run(field)
      }
      let outcome = await scene.writer.apply(edit)
      let atOnce = field.taken.isEmpty
      field.wait(.seconds(60))
      #expect(field.calls <= 1 && field.wayOut == 0)
      switch outcome {
      case .done(let undo):
        counts["done", default: 0] += 1
        if scene.right != true {
          hidden += 1
          // Two changes by the app can add up to another word in the same place.
          #expect(
            kinds.contains { $0 != .other } || scene.changedOnlyInsideTheWord,
            "seed \(seed): said done, text \(field.text)")
        } else if let undo, field.inputs == InputCount() {
          let back = (field.text as NSString).replacingCharacters(
            in: NSRange(location: scene.word.location, length: scene.new.utf16.count),
            with: edit.old)
          if case .done = await scene.writer.apply(undo) {
            #expect(field.text == back, "seed \(seed)")
          }
        }
      case .unchanged:
        counts["unchanged", default: 0] += 1
        #expect(scene.right == nil && atOnce, "seed \(seed): said unchanged, text \(field.text)")
      case .unsure:
        counts[scene.right == true ? "false alarm" : "told", default: 0] += 1
      }

      let careless = Self.scenes[index]()
      between.run(careless.field)
      if careless.field.units.count >= NSMaxRange(careless.word) {
        _ = careless.field.replace(careless.word, with: careless.new)
        if careless.right == false { byPlaceOnly += 1 }
      }
    }
    print(
      "20,000 tries: \(counts.sorted { $0.key < $1.key }), hidden damage \(hidden),",
      "hidden when only the same place is read again \(byPlaceOnly)")
    #expect(counts["done", default: 0] > 5_000 && counts["told", default: 0] > 1_000)
    #expect(byPlaceOnly > 1_000 && hidden * 10 < byPlaceOnly)
  }
}
