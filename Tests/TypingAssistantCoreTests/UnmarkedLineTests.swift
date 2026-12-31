import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor @Suite(.serialized) struct UnmarkedLineTests {
  private func web(
    _ text: String, writable: Bool = true, before: String = "", after: String = ""
  ) async throws -> PretendDesk {
    let desk = PretendDesk()
    desk.handlesLinks = true
    desk.record.setWebEditors(true)
    desk.field.edit {
      $0.isWeb = true
      $0.missingBounds = true
      $0.canReplace = writable
      $0.text = before + after
      $0.caret = before.utf16.count
    }
    await desk.turnOn()
    desk.type(text)
    guard await desk.wait({ desk.display.word == "สวัสดี" }) else {
      desk.clear()
      throw MissingLine()
    }
    return desk
  }
  private struct MissingLine: Error {}

  // Compare a real ordinary command against Right on the same synthetic draft.
  @Test(arguments: [
    "l;ylfu", "prefix l;ylfu", "l;ylfu l;ylfu", "l;ylfu keep l;ylfu",
    "l;ylfu ", "prefix l;ylfu ", "l;ylfu keep", "l;ylfu ok",
    String(repeating: "l;ylfu ", count: 10) + "l;ylfu",
  ])
  func labelPredictsTheOrdinaryCommand(_ text: String) async throws {
    let desk = try await web(text)
    defer { desk.clear() }
    let content = try #require(desk.display.content)
    #expect(desk.display.marks.isEmpty && content.note.isEmpty)
    #expect(desk.monitor.editTicket.withLock { $0 == nil })
    #expect(desk.labs.session?.handle(.layout) == false)
    let h = SessionHarness(text)
    defer { h.close() }
    await h.perform(.layout)
    desk.display.onPress(0)
    try #require(await desk.wait { !desk.record.recent.isEmpty })
    let clicked = desk.field.state.withLock { $0.text }
    let same = h.text.utf16.elementsEqual(clicked.utf16)
    let matchingCases = ["l;ylfu", "prefix l;ylfu", "l;ylfu l;ylfu", "l;ylfu ", "prefix l;ylfu "]
    #expect(same == matchingCases.contains(text), "ordinary \(h.text), Right \(clicked)")
    #expect(content.buttons == [same ? "⇧⌫" : "✓"], "ordinary \(h.text), Right \(clicked)")
    #expect(desk.field.state.withLock { $0.writes.count } == 1)
    if text.utf16.count > 50 {
      #expect(!same && content.pieces.filter(\.isNew).count < 11)
    }
    if text.hasSuffix("keep") || text.hasSuffix("ok") {
      #expect(!same && desk.layout == .english)
    }
  }

  @Test(arguments: [true, false]) func theHintNeverClaimsTheKey(writable: Bool) async throws {
    let desk = try await web("l;ylfu", writable: writable)
    defer { desk.clear() }
    #expect(desk.display.content?.buttons == (writable ? ["⇧⌫"] : []))
    var actions: [ShortcutAction] = []
    desk.monitor.onAction = { actions.append($0) }
    desk.press(51, .maskShift)
    await drainInputQueue()
    #expect(actions == [.layout] && desk.field.state.withLock { $0.writes.isEmpty })
  }

  @Test func aLetterClearsTheHintBeforeTheNextAnswer() async throws {
    let desk = try await web("l;ylfu")
    defer { desk.clear() }
    #expect(desk.display.content?.buttons == ["⇧⌫"])
    desk.type(" keep")
    await drainInputQueue()
    #expect(desk.display.content?.buttons != ["⇧⌫"])
    await desk.settle()
    #expect(desk.display.content?.buttons != ["⇧⌫"])
    #expect(desk.monitor.editTicket.withLock { $0 == nil })
  }

  @Test func rightSwitchesAndTheNextPhysicalKeyUsesThai() async throws {
    let desk = try await web("l;ylfu ")
    defer { desk.clear() }
    desk.display.onPress(0)
    try #require(await desk.wait { desk.monitor.editTicket.withLock { $0?.undo == true } })
    #expect(desk.layout == .thai)
    desk.press(2)
    desk.field.type(testKeyTable.unit(2, layout: desk.layout))
    #expect(desk.field.state.withLock { $0.text == "สวัสดี ก" && $0.caret == 8 })
  }

  @Test func aManualSwitchWithdrawsTheHintAndTheOldClick() async throws {
    let desk = try await web("l;ylfu")
    defer { desk.clear() }
    #expect(desk.display.content?.buttons == ["⇧⌫"])
    desk.type("", .thai)
    #expect(desk.display.content?.buttons != ["⇧⌫"])
    desk.display.onPress(0)
    await desk.settle()
    #expect(desk.field.state.withLock { $0.writes.isEmpty } && desk.layout == .thai)
  }

  @Test(arguments: [true, false]) func anotherLineLeavesTheCommandUnadvertised(
    earlier: Bool
  ) async throws {
    let desk = try await web("l;ylfu", before: earlier ? "first\n" : "", after: earlier ? "" : "\n")
    defer { desk.clear() }
    #expect(desk.display.content?.buttons == ["✓"])
    #expect(desk.labs.session?.handle(.layout) == false)
  }
}
