import AppKit
import ApplicationServices
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@MainActor private final class HiddenField {
  enum Host { case chrome, electron, codex, native, nativeAcceptingManual }
  let pid: pid_t = 999_744
  var front: pid_t = 999_744
  let host: Host
  let field = AXUIElementCreateApplication(999_744)
  var now = ContinuousClock.now
  var attributes: [String] = []
  var waits = 0
  var visible = false
  var duringWait: () -> Void = {}

  init(_ host: Host) { self.host = host }

  func request(_ previous: AXError? = nil) -> AXError {
    FocusedElement.requestAccessibility(
      bundleID: {
        switch self.host {
        case .chrome: "com.google.Chrome"
        case .codex: "com.openai.codex"
        default: "test.editor"
        }
      }, hasChromiumFramework: { self.host == .electron }, retrying: previous,
      set: { name in
        self.attributes.append(name)
        if name == "AXManualAccessibility" {
          return self.host == .electron || self.host == .nativeAcceptingManual
            ? .success : .attributeUnsupported
        }
        return self.host == .codex ? .notImplemented : .success
      })
  }

  func backgroundRead() {
    _ = FocusedElement.of(pid: pid, readFocus: { nil }, enable: { self.request() })
  }

  func look(layout: Bool = true) async -> AXUIElement? {
    let retry: (@MainActor (AXError) -> AXError)?
    if layout { retry = { self.request($0) } } else { retry = nil }
    return await FocusedElement.ofAsync(
      pid: pid, readFocus: { self.visible ? self.field : nil }, enable: { self.request() },
      at: now, retry: retry,
      wait: {
        self.waits += 1
        self.duringWait()
      })
  }

  func prepare(_ h: SessionHarness) {
    backgroundRead()
    now = .now + .seconds(4)
    h.field.exposesContext = false
    h.allowsClipboardFallback = true
    h.inspectLayout = { [unowned h] in h.field.context }
    h.prepareTarget = { [unowned h, self] in h.field.exposesContext = await look() != nil }
    h.session.typed(h.text, layout: .english, mode: "Manual")
  }

  func press(_ h: SessionHarness) -> Task<Void, Never> {
    h.session.frontmostPID = { self.front }
    return h.session.handle(.layout, settings: .init())
  }
}

@Suite(.serialized) @MainActor struct FocusRecoveryTests {
  @Test(arguments: [HiddenField.Host.chrome, .electron, .codex])
  fileprivate func thePressThatGetsTheFieldCorrectsOnce(_ host: HiddenField.Host) async {
    let app = HiddenField(host)
    let h = SessionHarness("wmp")
    defer {
      h.close()
      FocusedElement.clearCache(for: app.pid)
    }
    app.prepare(h)
    let attribute = host == .electron ? "AXManualAccessibility" : "AXEnhancedUserInterface"
    app.duringWait = { [unowned app] in
      app.visible = app.attributes.filter { $0 == attribute }.count == 2
    }
    await app.press(h).value
    #expect(
      app.attributes
        == (host == .electron
          ? [attribute, attribute]
          : [
            "AXManualAccessibility", attribute, attribute,
          ]))
    #expect(app.waits == 1)
    #expect(h.text == "ไทย" && h.keyboard == KeyboardLayout.thai.rawValue)
    #expect(h.counted == ["layout clipboardFree replaced"])
    #expect(h.clipboard.copies == 0 && h.commands.hasUndo)
    await h.perform(.undo)
    #expect(h.text == "wmp" && h.keyboard == KeyboardLayout.english.rawValue)
  }

  @Test func onlyLayoutPreparationCanRequestRecovery() async {
    let h = SessionHarness("wmp")
    defer { h.close() }
    var ordinary = 0
    var repairs = 0
    let session = CommandSession(
      commands: h.commands, compatibility: h.clipboard.controller(),
      prepareTarget: { ordinary += 1 }, prepareLayout: { repairs += 1 },
      target: { _ in nil }, resultMode: { _ in .replaceWhenPossible }, emit: { _ in })
    for action: ShortcutAction? in [nil, .translation, .undo] {
      await session.handle(action, settings: .init()).value
    }
    #expect(repairs == 0 && ordinary == 3)
    await session.handle(.layout, settings: .init()).value
    #expect(repairs == 1 && ordinary == 3)
  }

  @Test func anEarlyElectronPressStillSeesTheFirstRequestFinish() async {
    let app = HiddenField(.electron)
    defer { FocusedElement.clearCache(for: app.pid) }
    app.backgroundRead()
    app.now += .seconds(1)
    app.duringWait = { [unowned app] in app.visible = true }
    #expect(await app.look() == app.field)
    #expect(app.attributes == ["AXManualAccessibility"] && app.waits == 1)
  }

  @Test func anEmptyPageIsAskedOnlyOnSpacedLayoutPresses() async {
    let app = HiddenField(.chrome)
    defer { FocusedElement.clearCache(for: app.pid) }
    #expect(await app.look() == nil)
    app.now += .milliseconds(2999)
    #expect(await app.look() == nil)
    app.now += .milliseconds(1)
    app.backgroundRead()
    #expect(await app.look(layout: false) == nil)
    #expect(app.attributes.count == 2 && app.waits == 0)
    #expect(await app.look() == nil)
    #expect(app.attributes.count == 3 && app.waits == 10)
    app.now += .milliseconds(2999)
    #expect(await app.look() == nil)
    #expect(app.attributes.count == 3 && app.waits == 10)
    app.now += .milliseconds(1)
    #expect(await app.look() == nil)
    #expect(app.attributes.count == 4 && app.waits == 20)
    app.now += .seconds(60)
    app.visible = true
    #expect(await app.look() == app.field)
    #expect(app.attributes.count == 4)
  }

  @Test func aLateFieldNeedsAnotherPress() async {
    let app = HiddenField(.chrome)
    let h = SessionHarness("wmp")
    defer {
      h.close()
      FocusedElement.clearCache(for: app.pid)
    }
    app.prepare(h)
    await app.press(h).value
    #expect(app.waits == 10 && app.attributes.count == 3)
    #expect(h.counted == ["layout clipboardFree unavailable"])
    app.visible = true
    #expect(h.text == "wmp" && !h.commands.hasUndo && h.clipboard.copies == 0)
    await app.press(h).value
    #expect(app.attributes.count == 3)
    #expect(h.text == "ไทย" && h.keyboard == KeyboardLayout.thai.rawValue)
    #expect(h.commands.hasUndo)
  }

  @Test func anEmptyNativeAppGetsNoSecondRequest() async {
    for host in [HiddenField.Host.native, .nativeAcceptingManual] {
      let app = HiddenField(host)
      defer { FocusedElement.clearCache(for: app.pid) }
      app.backgroundRead()
      for _ in 0..<4 {
        app.now += .seconds(60)
        #expect(await app.look() == nil)
      }
      #expect(app.attributes == ["AXManualAccessibility"])
      #expect(app.waits == 0)
    }
  }

  @Test func aSecondPressDuringTheWaitDoesNotRestartTheRequest() async {
    let app = HiddenField(.chrome)
    let h = SessionHarness("wmp")
    defer {
      h.close()
      FocusedElement.clearCache(for: app.pid)
    }
    app.prepare(h)
    var queued: Task<Void, Never>?
    app.duringWait = { [unowned app, unowned h] in
      if queued == nil { queued = app.press(h) }
    }
    await app.press(h).value
    await queued?.value
    #expect(app.attributes.count == 3 && app.waits == 10)
    #expect(h.counted == Array(repeating: "layout clipboardFree unavailable", count: 2))
    #expect(h.text == "wmp" && h.keyboard == KeyboardLayout.english.rawValue)
    #expect(h.clipboard.copies == 0 && !h.commands.hasUndo)
  }

  @Test(arguments: ["typing", "pending", "app", "value"])
  func aChangeDuringRecoveryLeavesTheNewTextAlone(_ change: String) async {
    let app = HiddenField(.electron)
    let h = SessionHarness("wmp")
    defer {
      h.close()
      FocusedElement.clearCache(for: app.pid)
    }
    app.prepare(h)
    app.duringWait = { [unowned app, unowned h] in
      app.visible = true
      if change == "typing" {
        h.type("a", mode: "Manual")
      } else if change == "pending" {
        h.field.insert("a")
        h.commands.pendingTypingUnits = { 1 }
      } else {
        h.text = "l;ylfu"
        h.range = NSRange(location: 6, length: 0)
        if change == "app" {
          app.front += 1
          h.field.origin = UUID()
        } else {
          h.session.textDidChange(valueChanged: true)
        }
      }
    }
    await app.press(h).value
    #expect(app.waits == 1 && app.attributes.count == 2)
    #expect(h.text == (change == "typing" || change == "pending" ? "wmpa" : "l;ylfu"))
    #expect(h.keyboard == KeyboardLayout.english.rawValue && !h.field.replacementStarted)
    #expect(h.clipboard.copies == 0 && !h.commands.hasUndo)
    if change == "app" { #expect(h.notice == S.windowChanged.s) }
  }

  @Test(arguments: [true, false])
  func aVisiblePasswordOrProtectedTerminalWordStaysBlocked(password: Bool) async {
    let app = HiddenField(password ? .chrome : .native)
    let h = SessionHarness(password ? "wmp" : "สวัสดี")
    defer {
      h.close()
      FocusedElement.clearCache(for: app.pid)
    }
    app.prepare(h)
    let initial = app.attributes
    app.visible = true
    if password {
      h.blocked = .unavailable
      h.allowsClipboardFallback = false
      h.field.protected = true
    } else {
      h.useWritableTerminal()
      h.field.keyboardID = KeyboardLayout.thai.rawValue
    }
    let keyboard = h.keyboard
    await app.press(h).value
    #expect(app.attributes == initial && app.waits == 0)
    #expect(h.notice == (password ? CommandStatus.unavailable : .terminalMarks).message)
    #expect(h.text == (password ? "wmp" : "สวัสดี"))
    #expect(h.keyboard == keyboard && !h.field.replacementStarted)
    #expect(h.clipboard.copies == 0 && !h.commands.hasUndo)
  }
}
