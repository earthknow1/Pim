import Carbon
import Foundation

// Look at or change the Pim Keyboard input source with the public Text Input Sources API.
// Each command does only what its name says, and only `select` and `restore` switch keyboards.
let usage = """
  usage: swift scripts/keyboard-source.swift <command>
    status                   show the current keyboard and the state of Pim Keyboard
    register                 tell macOS about the installed Pim Keyboard
    enable                   add Pim Keyboard to the input menu
    select                   switch to Pim Keyboard, which must be enabled
    restore <inputSourceID>  switch back to another enabled keyboard
    disable                  remove Pim Keyboard from the input menu
  """
let pimID = "dev.earthknow.inputmethod.PimKeyboard"
let app = FileManager.default.homeDirectoryForCurrentUser
  .appendingPathComponent("Library/Input Methods/Pim Keyboard.app", isDirectory: true)

func fail(_ message: String, code: Int32 = 1) -> Never {
  fputs("error: \(message)\n", stderr)
  exit(code)
}

func property<Value>(_ source: TISInputSource, _ key: CFString) -> Value? {
  guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
  return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? Value
}

func isTrue(_ source: TISInputSource, _ key: CFString) -> Bool { property(source, key) ?? false }

func currentID() -> String {
  let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
  return property(source, kTISPropertyInputSourceID) ?? "unknown"
}

/// The installed keyboard with this ID, whether or not it is enabled.
func keyboard(_ id: String) -> TISInputSource? {
  let filter =
    [
      kTISPropertyInputSourceID as String: id,
      kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
    ] as CFDictionary
  let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
  if list.count > 1 { fail("macOS lists \(list.count) keyboards with the ID \(id)") }
  return list.first
}

func isEnabled(_ id: String) -> Bool {
  keyboard(id).map { isTrue($0, kTISPropertyInputSourceIsEnabled) } ?? false
}

func registeredPim() -> TISInputSource {
  guard let source = keyboard(pimID) else {
    fail("Pim Keyboard is not registered; run sh scripts/install-keyboard.sh, then register")
  }
  return source
}

/// TIS can report success before, or without, the change taking effect.
func confirm(_ status: OSStatus, _ failure: String, _ isDone: () -> Bool) {
  guard status == noErr else { fail("\(failure) (OSStatus \(status))") }
  for _ in 0..<60 {
    if isDone() { return }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    usleep(50_000)
  }
  fail("\(failure): macOS accepted the request, but the state did not change")
}

func select(_ source: TISInputSource, id: String) {
  confirm(TISSelectInputSource(source), "could not select \(id)") { currentID() == id }
}

func printStatus() {
  let source = keyboard(pimID)
  print("current: \(currentID())")
  print("installed: \(FileManager.default.fileExists(atPath: app.path))")
  print("registered: \(source != nil)")
  print("enabled: \(source.map { isTrue($0, kTISPropertyInputSourceIsEnabled) } ?? false)")
  print("selected: \(source.map { isTrue($0, kTISPropertyInputSourceIsSelected) } ?? false)")
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch (arguments.first, arguments.count) {
case ("status", 1):
  break
case ("register", 1):
  let values = try? app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
  guard values?.isDirectory == true, values?.isSymbolicLink != true,
    Bundle(url: app)?.bundleIdentifier == pimID
  else { fail("no Pim Keyboard at \(app.path); run sh scripts/install-keyboard.sh") }
  confirm(TISRegisterInputSource(app as CFURL), "could not register \(app.path)") {
    keyboard(pimID) != nil
  }
case ("enable", 1):
  let source = registeredPim()
  if !isEnabled(pimID) {
    confirm(
      TISEnableInputSource(source),
      "could not enable Pim Keyboard; add it in System Settings > Keyboard > Input Sources"
    ) { isEnabled(pimID) }
  }
case ("select", 1):
  let source = registeredPim()
  guard isEnabled(pimID) else { fail("Pim Keyboard is not enabled; run enable first") }
  let previous = currentID()
  if previous != pimID {
    print("To switch back: swift scripts/keyboard-source.swift restore \(previous)")
    select(source, id: pimID)
  }
case ("restore", 2):
  let id = arguments[1]
  guard id != pimID else { fail("restore needs the ID of another keyboard; use select for Pim") }
  guard let source = keyboard(id), isTrue(source, kTISPropertyInputSourceIsEnabled),
    isTrue(source, kTISPropertyInputSourceIsSelectCapable)
  else { fail("\(id) is not an enabled keyboard that can be selected") }
  select(source, id: id)
case ("disable", 1):
  guard currentID() != pimID else {
    fail("Pim Keyboard is in use; run restore <inputSourceID> first")
  }
  if let source = keyboard(pimID), isTrue(source, kTISPropertyInputSourceIsEnabled) {
    confirm(TISDisableInputSource(source), "could not disable Pim Keyboard") { !isEnabled(pimID) }
  }
default:
  fail(usage, code: 2)
}
printStatus()
