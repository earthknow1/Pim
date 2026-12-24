import AppKit
import ApplicationServices
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

private let bank = SecureInputOrigin.App(
  name: "Bank", url: URL(fileURLWithPath: "/Applications/Bank.app"))
private let chat = SecureInputOrigin.App(
  name: "Chat", url: URL(fileURLWithPath: "/Applications/Chat.app"))

@Test @MainActor func thePadlockNamesTheAppSinceWhichTheKeyboardIsBlocked() {
  typealias App = SecureInputOrigin.App
  func name(_ origin: App?, front: App? = chat, inPasswordField: Bool = false) -> String? {
    SecureInputOrigin.appName(
      enabled: { true }, origin: { origin }, front: { front },
      inPasswordField: { inPasswordField })
  }
  #expect(name(bank) == "Bank")
  // It began in the app in front, or the app in front has a password field.
  #expect(name(bank, front: bank) == nil)
  #expect(name(bank, inPasswordField: true) == nil)
  // Nobody to name, or no way to tell whether it is the app in front.
  #expect(name(nil) == nil)
  #expect(name(bank, front: nil) == nil)
  #expect(name(App(name: "tool", url: nil)) == nil)
  #expect(name(App(name: "", url: bank.url)) == nil)
  for path in [
    "/System/Library/CoreServices/loginwindow.app",
    "/System/Library/Frameworks/Security.framework/Versions/A/MachServices/SecurityAgent.bundle",
    "/System/Volumes/Preboot/Cryptexes/OS/System/Library/CoreServices/Dialog.app",
  ] {
    #expect(name(App(name: "Dialog", url: URL(fileURLWithPath: path))) == nil, "\(path)")
  }
}

@Test @MainActor func onlyTheOwnLoginSessionIsRead() {
  // The registry gives NSNumber.
  func session(_ user: Int, _ pid: Int?) -> [String: Any] {
    var session: [String: Any] = ["kCGSSessionUserIDKey": user as NSNumber]
    session["kCGSSessionSecureInputPID"] = pid.map { $0 as NSNumber }
    return session
  }
  let both = [session(502, 77), session(501, 88)]
  #expect(SecureInputOrigin.processID(in: both, user: 501) == 88)
  #expect(SecureInputOrigin.processID(in: both, user: 502) == 77)
  #expect(SecureInputOrigin.processID(in: [session(502, 77), session(501, nil)], user: 501) == nil)
  let nobody: [String: Any] = ["kCGSSessionSecureInputPID": 88 as NSNumber]
  for other: Any? in [nil, "text", nobody, [nobody]] {
    #expect(SecureInputOrigin.processID(in: other, user: 501) == nil)
  }
}

@Test @MainActor func withoutAClearAnswerAPasswordFieldMayHaveTheFocus() {
  let field = AXUIElementCreateSystemWide()
  func password(
    _ focus: AXError = .success, _ status: AXError = .success, _ subrole: String? = nil,
    bundle: String? = "test.app"
  ) -> Bool {
    FocusedElement.mayBePassword(
      bundle: bundle, focus: { (focus, focus == .success ? field : nil) },
      subrole: { _ in (status, subrole.map { $0 as CFString }) })
  }
  #expect(password(.success, .success, kAXSecureTextFieldSubrole))
  #expect(!password(.success, .success, kAXSearchFieldSubrole))
  for absent in [AXError.noValue, .attributeUnsupported] {
    #expect(!password(absent) && !password(.success, absent))
  }
  for refused in [AXError.cannotComplete, .apiDisabled, .invalidUIElement, .failure] {
    #expect(password(refused) && password(.success, refused))
  }
  // A terminal asks for passwords and keeps Secure Input on without a password field.
  #expect(password(.success, .noValue, bundle: "com.apple.Terminal"))
  #expect(password(.success, .noValue, bundle: "com.googlecode.iterm2"))
  for bundle in ["net.kovidgoyal.kitty", "org.alacritty", "dev.warp.Warp-Stable"] {
    #expect(password(.success, .noValue, bundle: bundle))
  }
}

@Test @MainActor func nothingIsAskedWhileTheKeyboardIsFree() {
  var asked = 0
  func ask<T>(_ answer: T) -> T {
    asked += 1
    return answer
  }
  let name = SecureInputOrigin.appName(
    enabled: { false }, origin: { ask(bank) }, front: { ask(chat) },
    inPasswordField: { ask(false) })
  #expect(name == nil && asked == 0)
  for icon in [
    MenuBarIcon.field(.editable), .field(.noField), .field(.paused), .captureText(.reading),
  ] {
    #expect(icon.naming { ask("Bank") } == icon)
  }
  #expect(asked == 0)
}

@Test(arguments: [AppLanguage.thai, .english]) @MainActor
func thePadlockTextNamesTheApp(language: AppLanguage) throws {
  let restore = preserveDefaults(["appLanguage"])
  defer { restore() }
  Preferences.setLanguage(language)
  let secure = MenuBarIcon.field(.secure)
  #expect(secure.naming { nil } == secure)
  let named = secure.naming { "Bank" }
  #expect(named != secure && named != secure.naming { "Chat" })
  #expect(named.tooltip.contains("Bank") && named.tooltip.contains("Secure Input"))
  #expect(!secure.tooltip.contains("Bank"))
  // The same padlock: only the words change.
  for dark in [false, true] {
    #expect(
      named.image(dark: dark).tiffRepresentation == secure.image(dark: dark).tiffRepresentation)
  }
  #expect(MenuBarIcon.duringCooldown(previous: named, secureInput: true) == secure)
  #expect(MenuBarIcon.duringCooldown(previous: named, secureInput: false) == .field(.noField))
}
