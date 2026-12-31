import AppKit
import Testing

@testable import PimKeyboard

@MainActor @Test(arguments: [287, 320, 440])
func keyboardRowAcceptsBothActionsAtTheirVisiblePositions(width: Int) throws {
  let choice = KeyboardChoice(id: UUID(), typed: "พรุ้งนี้", replacement: "พรุ่งนี้", shortcutHint: "⌃⌥K")
  var actions: [Bool] = []
  let row = RowView(choice: choice) { id, apply in
    #expect(id == choice.id)
    actions.append(apply)
  }
  let parent = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 50))
  row.frame = NSRect(x: 8, y: 6, width: width - 16, height: 34)
  parent.addSubview(row)
  parent.layoutSubtreeIfNeeded()
  for action in ["apply", "dismiss"] {
    let target = try #require(
      row.subviews.first { $0.accessibilityIdentifier() == "keyboard.correction.\(action)" })
    if action == "apply" { #expect(target.accessibilityHelp() == "⌃⌥K") }
    let center = NSPoint(x: target.frame.midX, y: target.frame.midY)
    let hit = try #require(parent.hitTest(row.convert(center, to: parent)))
    #expect(hit === target)
    #expect(hit.acceptsFirstMouse(for: nil))
    #expect(hit.accessibilityPerformPress())
  }
  #expect(actions == [true, false])
}
