import AppKit
import InputMethodKit
import TypingAssistantCore

@main
struct PimKeyboard {
  @MainActor static func main() {
    if CommandLine.arguments.dropFirst() == [Keyboard.InputMenuStatus.argument] {
      exit(Keyboard.inputMenuStatus().rawValue)
    }
    let app = NSApplication.shared
    let bundle = Bundle.main
    guard let identifier = bundle.bundleIdentifier,
      bundle.object(forInfoDictionaryKey: "InputMethodServerControllerClass") as? String
        == NSStringFromClass(PimInputController.self),
      let connection = bundle.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
      let server = IMKServer(name: connection, bundleIdentifier: identifier)
    else { exit(EXIT_FAILURE) }
    withExtendedLifetime(server) { app.run() }
  }
}
