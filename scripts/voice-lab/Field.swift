import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.finishLaunching()
let window = NSWindow(
  contentRect: NSRect(x: 0, y: 0, width: 600, height: 200), styleMask: [.titled],
  backing: .buffered, defer: false)
window.title = "Pim Voice Lab · ช่องทดสอบชั่วคราว"
window.sharingType = .none
let draft = NSTextView(frame: window.contentView!.bounds)
draft.isAutomaticSpellingCorrectionEnabled = false
draft.isContinuousSpellCheckingEnabled = false
draft.isAutomaticTextReplacementEnabled = false
draft.isAutomaticQuoteSubstitutionEnabled = false
draft.isAutomaticDashSubstitutionEnabled = false
draft.isRichText = false
window.contentView!.addSubview(draft)
window.center()
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(draft)
app.activate()
let timeout = CommandLine.arguments.dropFirst().first.flatMap(TimeInterval.init) ?? 95
Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { _ in exit(0) }
app.run()
