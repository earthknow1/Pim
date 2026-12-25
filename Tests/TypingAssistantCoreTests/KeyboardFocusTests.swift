import ApplicationServices
import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

/// Answers as macOS gives them, without asking any real app.
@MainActor private struct Answers {
  static let editor: pid_t = 811_100
  static let panel: pid_t = 811_101
  static let field = AXUIElementCreateApplication(811_110)
  static let panelField = AXUIElementCreateApplication(811_111)

  var ownPanel = false
  var app: pid_t? = panel
  var element: AXUIElement? = panelField
  var frontElement: AXUIElement? = field
  var bundles = [
    editor: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
    panel: URL(fileURLWithPath: "/System/Library/CoreServices/Spotlight.app"),
  ]

  var isElsewhere: Bool {
    KeyboardFocus.isElsewhere(
      front: Self.editor,
      asking: .init(
        ownPanelHasKeyboard: { ownPanel }, focusedApp: { app }, bundle: { bundles[$0] },
        focusedElement: { element }, frontElement: { _ in frontElement }))
  }
}

/// Measured on macOS 26.6.2: TextEdit stays frontmost while both answers name Spotlight.
@Test @MainActor func aPanelOfAnotherAppHasTheKeyboard() {
  #expect(Answers().isElsewhere)
  // A launcher built on Electron answers without a field until something asks for its tree.
  #expect(Answers(element: nil).isElsewhere)
  #expect(Answers(frontElement: nil).isElsewhere)
}

@Test @MainActor func aHealthyFieldKeepsTheFrontApp() {
  #expect(!Answers(app: Answers.editor).isElsewhere)
  // No answer, an error or a timeout proves nothing.
  #expect(!Answers(app: nil).isElsewhere)
  // The same field, whichever process publishes it.
  #expect(!Answers(element: Answers.field).isElsewhere)
  #expect(!Answers(app: ProcessInfo.processInfo.processIdentifier).isElsewhere)
}

@Test(arguments: [
  "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc",
  "/System/Library/Frameworks/AppKit.framework/XPCServices/openAndSavePanelService.xpc",
  "/System/Applications/TextEdit.app/Contents/Frameworks/TextEdit Helper (Renderer).app",
])
@MainActor func aHelperProcessBelongsToTheFrontApp(path: String) {
  var answers = Answers()
  answers.bundles[Answers.panel] = URL(fileURLWithPath: path)
  #expect(!answers.isElsewhere)
  answers.bundles[Answers.panel] = nil
  #expect(!answers.isElsewhere)
}

@Test @MainActor func anAppWithASimilarPathIsNotAHelper() {
  var answers = Answers()
  answers.bundles[Answers.panel] = URL(fileURLWithPath: "/System/Applications/TextEdit.app2")
  #expect(answers.isElsewhere)
}

@Test @MainActor func nothingIsAskedWhilePimsOwnPanelHasTheKeyboard() {
  var asked = 0
  let elsewhere = KeyboardFocus.isElsewhere(
    front: Answers.editor,
    asking: .init(
      ownPanelHasKeyboard: { true },
      focusedApp: {
        asked += 1
        return Answers.panel
      }))
  #expect(!elsewhere && asked == 0)
}

@Test @MainActor func aHealthyFieldCostsOneQuestion() {
  var others = 0
  let elsewhere = KeyboardFocus.isElsewhere(
    front: Answers.editor,
    asking: .init(
      ownPanelHasKeyboard: { false }, focusedApp: { Answers.editor },
      bundle: { _ in
        others += 1
        return nil
      },
      focusedElement: {
        others += 1
        return nil
      },
      frontElement: { _ in
        others += 1
        return nil
      }))
  #expect(!elsewhere && others == 0)
}
