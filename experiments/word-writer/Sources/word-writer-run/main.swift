import AppKit

// Types into TextEdit and lets the writer replace made-up words there. It posts keys to whatever is
// in front, so it runs only on a Mac that nobody works on.
setvbuf(stdout, nil, _IOLBF, 0)
guard Machine.isForTests else {
  print("This program types into the app in front. It runs only on a virtual Mac.")
  print("This one is \(Machine.model).")
  exit(2)
}
let part = CommandLine.arguments.dropFirst().first ?? "look"
if part == "window" { TestWindow.run() }
let report = Report(part)
Machine.stop(after: .seconds(20 * 60), report)
NSApplication.shared.setActivationPolicy(.accessory)
Task { @MainActor in
  switch part {
  case "look": await Look(report).run()
  default: print("Unknown part \(part)")
  }
  report.finish()
  exit(0)
}
NSApplication.shared.run()
