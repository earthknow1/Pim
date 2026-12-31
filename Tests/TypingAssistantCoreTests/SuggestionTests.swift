import CoreGraphics
import Foundation
import Testing

@testable import TypingAssistantCore

/// One letter for each unit: e and t for the layout that typed it, ? for text that nobody typed.
private func question(_ text: String, _ marks: String, caret: Int? = nil) -> LayoutQuestion {
  LayoutQuestion(
    text: text,
    layouts: marks.map { $0 == "e" ? .english : $0 == "t" ? .thai : nil }, activeLayout: .english,
    caret: caret ?? text.utf16.count, mode: .suggest)
}

private func correction(
  _ location: Int, _ length: Int, _ replacement: String, from typedIn: KeyboardLayout = .english,
  sentence: Int = 0
) -> LayoutCorrection {
  LayoutCorrection(
    range: NSRange(location: location, length: length), replacement: replacement, typedIn: typedIn,
    confidence: 1, isCertain: true, reason: "test",
    sentence: NSRange(location: sentence, length: location + length - sentence))
}

private func answer(_ corrections: LayoutCorrection...) -> LayoutAnswer {
  LayoutAnswer(
    corrections: corrections, nextLayout: nil, sentence: NSRange(location: 0, length: 0),
    activeSentence: nil)
}

@Test func suggestionSaysTheSentenceWithTheNewWord() throws {
  let asked = question("  to l;ylfu", "eeeeeeeeeee")
  let one = try #require(Suggestion(asked, answer(correction(5, 6, "สวัสดี")), except: []))
  #expect(one.word == .init(typed: "l;ylfu", replacement: "สวัสดี"))
  #expect(one.sentence == 2 && one.range == NSRange(location: 5, length: 6))
  let new = Suggestion.Piece("สวัสดี", isNew: true)
  #expect(one.forms == [[.init("to "), new], [new]])
  // Answered, so nothing is left to say.
  #expect(Suggestion(asked, answer(correction(5, 6, "สวัสดี")), except: [one.word]) == nil)
}

@Test func suggestionTakesTheNearestWordAndNeverShowsAWrongSentence() throws {
  let asked = question("gik l;ylfu", "eeeeeeeeee")
  let both = answer(correction(0, 3, "เรา"), correction(4, 6, "สวัสดี"))
  let last = try #require(Suggestion(asked, both, except: []))
  #expect(last.word.typed == "l;ylfu")
  #expect(
    last.forms.first == [
      .init("เรา", isNew: true), .init(" "), .init("สวัสดี", isNew: true),
    ])
  // The next one after an answer. The word before it was wrong as well, or it was not.
  let first = try #require(Suggestion(asked, both, except: [last.word]))
  #expect(first.word.typed == "gik" && first.forms == [[.init("เรา", isNew: true)]])
  // A sentence of its own may be shown.
  let apart = answer(correction(0, 3, "เรา"), correction(4, 6, "สวัสดี", sentence: 4))
  #expect(Suggestion(asked, apart, except: [])?.sentence == 4)
}

@Test func suggestionSpeaksOnlyAboutKeysThatPimSaw() {
  let word = answer(correction(3, 6, "สวัสดี"))
  #expect(Suggestion(question("ab l;ylfu", "eeeeeeeee"), word, except: []) != nil)
  #expect(Suggestion(question("ab l;ylfu", "???eeeeee"), word, except: []) != nil)
  // Pasted, or typed before Pim looked at the field, all of it or one letter.
  #expect(Suggestion(question("ab l;ylfu", "?????????"), word, except: []) == nil)
  #expect(Suggestion(question("ab l;ylfu", "????eeeee"), word, except: []) == nil)
  // The word began before Pim saw keys, so this is half of it.
  let half = answer(correction(1, 5, "วัสดี"))
  #expect(Suggestion(question("l;ylfu", "?eeeee"), half, except: []) == nil)
  // Thai has no spaces, so a word can begin right behind Thai text that was there before.
  let behind = answer(correction(3, 6, "สวัสดี"))
  #expect(Suggestion(question("กินl;ylfu", "???eeeeee"), behind, except: []) != nil)
  let thai = answer(correction(3, 5, "hello", from: .thai))
  #expect(Suggestion(question("กิน้ำสสน", "???ttttt"), thai, except: []) == nil)
  // Behind the caret, and an answer that does not fit the question.
  #expect(Suggestion(question("ab l;ylfu", "eeeeeeeee", caret: 5), word, except: []) == nil)
  #expect(Suggestion(question("ab l;", "eeeee"), word, except: []) == nil)
}

/// A made-up field: letters of one width, rows of one height.
private struct Page {
  var row: CGFloat = 20
  let letters = 40
  let letter: CGFloat = 8
  var origin = CGPoint(x: 105, y: 105)
  var field = CGRect(x: 100, y: 100, width: 330, height: 400)
  var window = CGRect(x: 100, y: 70, width: 330, height: 430)
  let screen = CGRect(x: 0, y: 25, width: 1280, height: 775)

  func scene(before: Int, count: Int, after: Int) -> SuggestionScene {
    func box(_ line: Int, _ count: Int) -> CGRect {
      CGRect(
        x: origin.x, y: origin.y + CGFloat(line) * row, width: CGFloat(count) * letter, height: row)
    }
    let rows = max(1, (count + letters - 1) / letters)
    var scene = SuggestionScene()
    scene.active = (0..<rows).map {
      box(before + $0, $0 == rows - 1 ? count - (rows - 1) * letters : letters)
    }
    scene.before = before > 0 ? [box(before - 1, letters)] : []
    scene.after = (0..<after).map { box(before + rows + $0, letters) }
    scene.last = scene.active.last
    scene.first = box(0, 1)
    scene.column = origin.x
    let end = scene.active[rows - 1]
    scene.caret = CGRect(x: end.maxX, y: end.minY, width: 1, height: row)
    (scene.field, scene.window, scene.screen) = (field, window, screen)
    return scene
  }
}

/// Types letter by letter while the positions come `late` letters behind.
private func moments(
  _ page: Page, before: Int, after: Int, width: CGFloat, late: Int, isWarned: Bool = true
) -> (shown: Int, covered: Int, outside: Int) {
  var placement = SuggestionPlacement()
  var (shown, covered, outside) = (0, 0, 0)
  for count in 20...400 {
    let truth = page.scene(before: before, count: count, after: after)
    guard let last = truth.last, last.maxY <= page.field.maxY else { break }
    let rests = count == 20 || count % 37 == 0
    let known =
      rests ? truth : page.scene(before: before, count: max(20, count - late), after: after)
    guard
      let spot = placement.place(
        known, width: width, more: rests ? 0 : late, isResting: rests || !isWarned)
    else { continue }
    shown += 1
    if SuggestionPlacement.guarded(truth).contains(where: {
      SuggestionPlacement.meets($0, spot.box)
    }) {
      covered += 1
    }
    if !page.screen.contains(spot.box) { outside += 1 }
  }
  return (shown, covered, outside)
}

@Test func suggestionLineNeverCoversTheSentence() {
  var shown = 0
  for row in [14, 18, 22, 28] as [CGFloat] {
    for (before, after) in [(0, 0), (0, 2), (1, 0), (1, 2), (3, 0), (3, 2)] {
      for (late, isLow) in [(1, false), (2, false), (5, false), (1, true), (2, true), (5, true)] {
        for width in [90, 200, 320] as [CGFloat] {
          var page = Page(row: row)
          if isLow {
            page.window.origin.y = 370
            page.field.origin.y = 400
            page.origin.y = 405
          }
          let run = moments(page, before: before, after: after, width: width, late: late)
          shown += run.shown
          #expect(
            run.covered == 0 && run.outside == 0,
            "\(run) \(row) \(before) \(after) \(late) \(width) \(isLow)")
        }
      }
    }
  }
  #expect(shown > 50_000, "\(shown)")
  var topEdge = Page()
  topEdge.window.origin.y = 25
  topEdge.field.origin.y = 25
  topEdge.origin.y = 30
  #expect(moments(topEdge, before: 0, after: 0, width: 200, late: 2, isWarned: true).covered == 0)
  #expect(moments(topEdge, before: 0, after: 0, width: 200, late: 2, isWarned: false).covered > 0)
}

@Test func suggestionLinePrefersAboveAndFallsBackBelowWhenBlocked() throws {
  let page = Page()
  var placement = SuggestionPlacement()
  let oneLine = page.scene(before: 0, count: 20, after: 0)
  placement.place(oneLine, width: 200, isResting: true)
  let first = try #require(placement.spot)
  #expect(first.isAbove && first.box.maxY <= oneLine.active[0].minY)

  for count in [50, 95] {
    let grown = page.scene(before: 0, count: count, after: 0)
    #expect(placement.place(grown, width: 200, isResting: true) == first)
  }

  var topEdge = Page()
  topEdge.window.origin.y = 25
  topEdge.field.origin.y = 25
  topEdge.origin.y = 30
  var fallback = SuggestionPlacement()
  let blocked = topEdge.scene(before: 0, count: 20, after: 0)
  fallback.place(blocked, width: 200, isResting: true)
  let below = try #require(fallback.spot)
  #expect(!below.isAbove && below.box.minY >= blocked.active[0].maxY)
  #expect(blocked.screen.contains(below.box))
}

@Test func suggestionLineClearsTheCaretReportedOneRowAboveTheText() throws {
  // TextEdit reports this zero-length range for the caret after the first six letters.
  var scene = SuggestionScene()
  scene.screen = CGRect(x: 0, y: 33, width: 1512, height: 949)
  scene.window = CGRect(x: 428, y: 526, width: 656, height: 422)
  scene.field = CGRect(x: 428, y: 558, width: 656, height: 384)
  scene.active = [CGRect(x: 438, y: 558, width: 40, height: 13)]
  scene.caret = CGRect(x: 478, y: 545, width: 0, height: 13)
  var placement = SuggestionPlacement()
  let position = placement.place(scene, width: 202, isResting: true)
  let spot = try #require(position)
  #expect(spot.isAbove && spot.box.maxY <= 545)
  #expect(scene.screen.contains(spot.box))
}

@Test func suggestionLineGoesWhenTheSentenceIsNotOnView() {
  var placement = SuggestionPlacement()
  var scene = Page().scene(before: 0, count: 20, after: 0)
  #expect(placement.place(scene, width: 200, isResting: true) != nil)
  scene.active = scene.active.map { $0.offsetBy(dx: 0, dy: -500) }
  #expect(placement.place(scene, width: 200, isResting: true) == nil && placement.spot == nil)
  #expect(placement.place(SuggestionScene(), width: 200, isResting: true) == nil)
}

@Test func fullHeightEditorNeverOverlapsAndHidesWhenNoSafePlaceExists() throws {
  func fullHeightScene(height: CGFloat, rowHeight: CGFloat, lines: Int) -> SuggestionScene {
    var scene = SuggestionScene()
    scene.screen = CGRect(x: 0, y: 25, width: 720, height: height - 25)
    scene.window = scene.screen
    scene.field = scene.window
    scene.active = (0..<lines).map {
      CGRect(x: 8, y: 25 + rowHeight * CGFloat($0), width: 684, height: rowHeight)
    }
    scene.first = scene.active.first
    scene.last = scene.active.last
    scene.column = 8
    scene.caret = CGRect(
      x: 692, y: 25 + rowHeight * CGFloat(lines - 1), width: 2, height: rowHeight)
    return scene
  }

  for (height, rowHeight, lines) in [(800, 32, 24), (600, 24, 23)] as [(CGFloat, CGFloat, Int)] {
    var placement = SuggestionPlacement()
    let crowded = fullHeightScene(height: height, rowHeight: rowHeight, lines: lines)
    #expect(placement.place(crowded, width: 240, isResting: true) == nil)
    #expect(placement.spot == nil)

    // With fewer lines in the same editor, normal placement works and fits on screen.
    let roomy = fullHeightScene(height: height, rowHeight: rowHeight, lines: 8)
    let placed = placement.place(roomy, width: 240, isResting: true)
    let spot = try #require(placed)
    #expect(roomy.screen.contains(spot.box))
    #expect(
      !SuggestionPlacement.guarded(roomy).contains { SuggestionPlacement.meets($0, spot.box) })

    // Growing back to full height clears the previous spot instead of overlapping line 0.
    #expect(placement.place(crowded, width: 240, isResting: true) == nil)
    #expect(placement.spot == nil)
  }

  // A window with a real title bar still allows title-bar fallback when free and on screen.
  var titled = fullHeightScene(height: 800, rowHeight: 32, lines: 23)
  titled.field = CGRect(x: 0, y: 55, width: 720, height: 745)
  titled.active = (0..<23).map {
    CGRect(x: 8, y: 60 + 32 * CGFloat($0), width: 684, height: 32)
  }
  titled.first = titled.active.first
  titled.last = titled.active.last
  titled.caret = CGRect(x: 692, y: 60 + 32 * 22, width: 2, height: 32)
  var titledPlacement = SuggestionPlacement()
  let titledPlaced = titledPlacement.place(titled, width: 240, isResting: true)
  let titledSpot = try #require(titledPlaced)
  #expect(titled.screen.contains(titledSpot.box))
  #expect(
    !SuggestionPlacement.guarded(titled).contains {
      SuggestionPlacement.meets($0, titledSpot.box)
    })

  // Fallback must stay inside usable screen horizontally and return nil when wider than screen.
  var narrow = titled
  narrow.screen = CGRect(x: 0, y: 25, width: 200, height: 775)
  narrow.window = CGRect(x: 0, y: 25, width: 200, height: 775)
  narrow.field = CGRect(x: 0, y: 55, width: 200, height: 745)
  var narrowPlacement = SuggestionPlacement()
  #expect(narrowPlacement.place(narrow, width: 240, isResting: true) == nil)

  // Title bar above the usable screen (under menu bar) is rejected.
  var clippedTop = titled
  clippedTop.window = CGRect(x: 0, y: 0, width: 720, height: 800)
  var clippedPlacement = SuggestionPlacement()
  #expect(clippedPlacement.place(clippedTop, width: 240, isResting: true) == nil)
}
