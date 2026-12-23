#!/bin/sh
set -eu
# Changes keyboard and display settings in the current login session.
: "${PIM_ISOLATED_MAC:?Only run on an isolated test Mac}"
[ "$PIM_ISOLATED_MAC" = 1 ] || exit 1
swift -e 'import AppKit
import Carbon
let display = CGMainDisplayID()
let modes = CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? []
if let mode = modes.filter({ $0.width >= 1280 && $0.height >= 1024 }).min(by: {
  $0.width * $0.height < $1.width * $1.height
}) {
  // Keep the fixture after this Swift process exits, for the runner login session.
  var configuration: CGDisplayConfigRef?
  precondition(CGBeginDisplayConfiguration(&configuration) == .success)
  precondition(CGConfigureDisplayWithDisplayMode(configuration, display, mode, nil) == .success)
  precondition(CGCompleteDisplayConfiguration(configuration, .forSession) == .success)
  print("Display mode: \(mode.width)x\(mode.height)")
}
print("Available display modes: \(modes.map { "\($0.width)x\($0.height)" })")
for source in TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource] {
  guard let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { continue }
  let id = Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
  if id == "com.apple.keylayout.ABC" || id == "com.apple.keylayout.Thai" { TISEnableInputSource(source) }
  if id == "com.apple.keylayout.ABC" { precondition(TISSelectInputSource(source) == noErr) }
}'
swift -e 'import AppKit
let frames = NSScreen.screens.map { $0.visibleFrame }
fputs("Test display: \(frames)\n", stderr)
guard let frame = frames.first else { exit(1) }
if frame.height < 900 {
  guard ProcessInfo.processInfo.environment["PIM_TEST_SMALL_DISPLAY"] == "1" else { exit(1) }
  fputs("Small display run. Verify large-window layout separately in CI.\n", stderr)
}'
