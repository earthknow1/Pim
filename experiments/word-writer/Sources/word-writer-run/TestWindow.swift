import AppKit

/// A text window of this program, in a process of its own. TextEdit does not tell whether a letter or
/// a write came first. This window keeps a list of all changes, and it changes its text on command.
@MainActor final class TestWindow: NSObject, NSTextViewDelegate {
  private let window: NSWindow
  private var view = NSTextView()
  /// Kept, so that no later one gets the address and with it the name of an earlier one.
  private var views: [NSTextView] = []
  private var changes: [[String: Any]] = []

  override init() {
    window = NSWindow(
      contentRect: NSRect(x: 100, y: 200, width: 700, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    super.init()
    window.title = "Word writer test"
    renew()
  }

  /// A new document for each try. The writer never writes again where something went wrong.
  private func renew() {
    let scroll = NSTextView.scrollableTextView()
    guard let text = scroll.documentView as? NSTextView else { fatalError("no text view") }
    view = text
    views.append(text)
    window.contentView = scroll
    view.isRichText = false
    view.allowsUndo = true
    view.font = .userFixedPitchFont(ofSize: 11)
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.delegate = self
    window.makeFirstResponder(view)
  }

  static func run() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    let bar = NSMenu()
    for menu in [NSMenu(title: "Test"), edit] {
      let item = NSMenuItem()
      item.submenu = menu
      bar.addItem(item)
    }
    app.mainMenu = bar
    let own = TestWindow()
    own.window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    Thread.detachNewThread {
      while let line = readLine() {
        DispatchQueue.main.async { MainActor.assumeIsolated { own.follow(line) } }
      }
      exit(0)
    }
    app.run()
  }

  func textView(
    _ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?
  ) -> Bool {
    changes.append([
      "at": range.location, "length": range.length, "text": text ?? "", "time": Machine.tick,
    ])
    return true
  }

  private func follow(_ line: String) {
    let command = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    let text = command?["text"] as? String ?? ""
    let place = NSRange(
      location: command?["at"] as? Int ?? 0, length: command?["length"] as? Int ?? 0)
    switch command?["do"] as? String {
    case "reset":
      renew()
      view.string = text
      view.setSelectedRange(place)
      view.undoManager?.removeAllActions()
      changes = []
    case "change" where view.shouldChangeText(in: place, replacementString: text):
      view.textStorage?.replaceCharacters(in: place, with: text)
      view.didChangeText()
    default: break
    }
    answer()
  }

  /// Only when the event is over. Otherwise the change and the next write are one step for ⌘Z.
  private func answer() {
    guard view.undoManager?.groupingLevel ?? 0 == 0 else {
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1)) {
        MainActor.assumeIsolated { self.answer() }
      }
      return
    }
    let state: [String: Any] = [
      "text": view.string, "caret": view.selectedRange().location,
      "selected": view.selectedRange().length, "changes": changes,
    ]
    let data = (try? JSONSerialization.data(withJSONObject: state)) ?? Data()
    print(String(decoding: data, as: UTF8.self))
  }
}

/// The other end: starts the window and talks to it.
@MainActor final class OwnWindow {
  private let process = Process()
  private let commands = Pipe()
  private let answers = Pipe()
  private var app = AXUIElementCreateSystemWide()
  private(set) var page: Page?

  /// Nil page when the window does not get the keys.
  func open(_ hands: Hands) async {
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["window"]
    process.standardInput = commands
    process.standardOutput = answers
    guard (try? process.run()) != nil else { return }
    // It answers only when its window is up.
    _ = ask("read")
    let pid = process.processIdentifier
    app = AXUIElementCreateApplication(pid)
    for click in [false, true] {
      if click {
        // An app started from a script does not always come to the front by itself.
        guard let window = Ask.element(app, kAXMainWindowAttribute) ?? Ask.windows(app).first,
          let frame = Ask.frame(window)
        else { return }
        hands.click(CGPoint(x: frame.midX, y: frame.midY))
      }
      let found = await waitUntil(3000) {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && self.look()
      }
      if found { return }
    }
  }

  func close() {
    process.terminate()
    page = nil
  }

  @discardableResult func ask(_ command: String, _ values: [String: Any] = [:]) -> [String: Any] {
    var line = values
    line["do"] = command
    guard var data = try? JSONSerialization.data(withJSONObject: line) else { return [:] }
    data.append(10)
    commands.fileHandleForWriting.write(data)
    var answer = Data()
    while let byte = try? answers.fileHandleForReading.read(upToCount: 1), let first = byte.first,
      first != 10
    { answer.append(first) }
    return (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] ?? [:]
  }

  /// The page that has the keys now.
  private func look() -> Bool {
    guard let text = Ask.element(app, kAXFocusedUIElementAttribute),
      Ask.value(text, kAXRoleAttribute).value as? String == kAXTextAreaRole
    else { return false }
    page = Page(name: "own window", pid: process.processIdentifier, element: text)
    return true
  }

  /// A new document with this text.
  func reset(_ text: String, caret: Int) async -> Page? {
    let old = page?.element
    ask("reset", ["text": text, "at": caret])
    let found = await waitUntil(1000) {
      self.look() && !(old.map { CFEqual($0, self.page?.element) } ?? false)
    }
    return found ? page : nil
  }
}
