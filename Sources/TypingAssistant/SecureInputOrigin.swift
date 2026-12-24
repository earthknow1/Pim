import AppKit
import Carbon
import IOKit
import TypingAssistantCore

/// Says since which app Secure Input has been on, for the text at the padlock.
/// macOS does not tell who turned it on. The I/O Registry has the app that was in front at that
/// moment, and a menu bar app or a helper can turn it on from behind. Locking the screen writes the
/// entry again, with the login window. Apple does not document it and calls it a best effort, so any
/// doubt gives no name.
@MainActor enum SecureInputOrigin {
  struct App {
    var name: String?
    var url: URL?
  }

  static func appName(
    enabled: () -> Bool = { IsSecureEventInputEnabled() },
    origin: @MainActor () -> App? = { registeredApp() },
    front: @MainActor () -> App? = { NSWorkspace.shared.frontmostApplication.map(App.init) },
    inPasswordField: @MainActor () -> Bool = { frontFieldMayBePassword() }
  ) -> String? {
    guard enabled(), let origin = origin(), let url = origin.url?.standardizedFileURL,
      let front = front(), url != front.url?.standardizedFileURL,
      // The login window and the password dialogs of macOS mean nothing to a person here.
      !url.path.contains("/System/Library/"),
      let name = origin.name, !name.isEmpty, !inPasswordField()
    else { return nil }
    return name
  }

  private static func registeredApp() -> App? {
    let root = IORegistryGetRootEntry(kIOMainPortDefault)
    defer { IOObjectRelease(root) }
    let sessions = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, nil, 0)
    return processID(in: sessions?.takeRetainedValue(), user: getuid())
      .flatMap(NSRunningApplication.init(processIdentifier:)).map(App.init)
  }

  /// `CGSessionCopyCurrentDictionary` has the same key, but there it follows the app in front.
  static func processID(in sessions: Any?, user: uid_t) -> pid_t? {
    (sessions as? [[String: Any]])?.first { $0[kCGSessionUserIDKey] as? uid_t == user }?[
      "kCGSSessionSecureInputPID"] as? pid_t
  }

  /// With a password field in front the padlock is normal, whatever was on before.
  private static func frontFieldMayBePassword() -> Bool {
    NSWorkspace.shared.frontmostApplication.map {
      FocusedElement.mayBeInPasswordField(pid: $0.processIdentifier)
    } ?? true
  }
}

extension SecureInputOrigin.App {
  init(_ app: NSRunningApplication) { self.init(name: app.localizedName, url: app.bundleURL) }
}
