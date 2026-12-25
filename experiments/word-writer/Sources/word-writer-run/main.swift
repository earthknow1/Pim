import AppKit

// Types into TextEdit and lets the writer replace made-up words there. It posts keys to whatever is
// in front, so it runs only on a Mac that nobody works on.
setvbuf(stdout, nil, _IOLBF, 0)
// The own window can end first.
signal(SIGPIPE, SIG_IGN)
guard Machine.isForTests else {
  print("This program types into the app in front. It runs only on a virtual Mac.")
  print("This one is \(Machine.model).")
  exit(2)
}
let part = CommandLine.arguments.dropFirst().first ?? "look"
if part == "window" { TestWindow.run() }
let report = Report(part)
let minutes = ["look": 20, "rehearsal": 30][part] ?? 52
Machine.stop(after: .seconds(minutes * 60), report)
NSApplication.shared.setActivationPolicy(.accessory)
// macOS lets the timers of a program without a window come late. Then keys would miss their moment.
let activity = ProcessInfo.processInfo.beginActivity(
  options: [.userInitiated, .latencyCritical], reason: "Keys at exact times")
Task { @MainActor in
  switch part {
  case "look": await Look(report).run()
  case "rehearsal", "ordinary", "others":
    let trials = Trials(report)
    await trials.run(part, share: Int(CommandLine.arguments.dropFirst(2).first ?? "1") ?? 1)
    if trials.stopped {
      report.finish()
      exit(3)
    }
  default: print("Unknown part \(part)")
  }
  report.finish()
  exit(0)
}
NSApplication.shared.run()
