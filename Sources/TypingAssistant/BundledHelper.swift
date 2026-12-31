import Foundation
import LightweightCodeRequirements
import Security
import TypingAssistantCore

/// The programs Pim ships in its own bundle. They receive text, images and speech, so each must
/// carry Pim's signature before it starts.
enum BundledHelper: String, CaseIterable {
  case ocr = "PimOCR"
  case localModel = "TypingAssistantModel"
  case lomasub = "PimLomasub"
  case keyboard = "Pim Keyboard.app/Contents/MacOS/PimKeyboard"

  struct Mismatch: Error {}

  var url: URL { Bundle.main.bundleURL.appending(path: "Contents/Helpers/\(rawValue)") }

  /// The app, keyboard and voice packaging scripts sign with these.
  var identifier: String {
    switch self {
    case .ocr: "dev.earthknow.TypingAssistant.OCR"
    case .localModel: "dev.earthknow.TypingAssistant.LocalModel"
    case .lomasub: "dev.earthknow.TypingAssistant.Lomasub"
    case .keyboard: Keyboard.pimInputSourceID
    }
  }

  // A process that registered an input method can retain a stale TIS enabled list.
  // Run the signed copy in Pim's bundle without starting its input server.
  static func keyboardStatus() async -> Keyboard.InputMenuStatus {
    guard team != nil else { return .unavailable }
    let process = Process()
    process.executableURL = keyboard.url
    process.arguments = [Keyboard.InputMenuStatus.argument]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try keyboard.run(process)
      for _ in 0..<80 where process.isRunning {
        try await Task.sleep(for: .milliseconds(25))
      }
    } catch {
      if process.isRunning { process.terminate() }
      return .unavailable
    }
    if process.isRunning {
      process.terminate()
      return .unavailable
    }
    guard process.terminationReason == .exit else { return .unavailable }
    return Keyboard.InputMenuStatus(rawValue: process.terminationStatus) ?? .unavailable
  }

  /// Tests pass their own executables, which are not Pim's to vouch for.
  func run(_ process: Process, team: String? = Self.team) throws {
    if process.executableURL?.path == url.path, let team {
      if #available(macOS 14.4, *) {
        process.launchRequirement = try requirement(team: team)
      } else {
        try check(url, team: team)
      }
    }
    try process.run()
  }

  /// The kernel applies this to the file it starts.
  @available(macOS 14.4, *)
  func requirement(team: String?) throws -> LaunchCodeRequirement {
    try .allOf {
      SigningIdentifier(identifier)
      ProcessCodeSigningFlags.isSuperset(of: [.isHardenedRuntimeEnforced])
      if let team { TeamIdentifier(team) }
    }
  }

  /// macOS before 14.4 has no launch requirement, so Pim reads the signature itself.
  func check(_ file: URL, team: String?) throws {
    try Self.check(file, identifier: identifier, team: team)
  }

  static func check(_ file: URL, identifier: String, team: String?) throws {
    var code: SecStaticCode?
    var requirement: SecRequirement?
    var information: CFDictionary?
    var text = "identifier \"\(identifier)\""
    if let team {
      text += " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
    guard SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess, let code,
      SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
      SecStaticCodeCheckValidity(code, .noNetworkAccess, requirement)
        == errSecSuccess,
      SecCodeCopySigningInformation(code, [], &information) == errSecSuccess,
      let flags = (information as? [CFString: Any])?[kSecCodeInfoFlags] as? UInt32,
      SecCodeSignatureFlags(rawValue: flags).contains(.runtime)
    else { throw Mismatch() }
  }

  /// The team in the signature of the running process. The kernel keeps it, so a moved or updated
  /// app on disk cannot change it. A build without a team has nothing to compare and is not checked.
  static let team: String? = {
    typealias Query = @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer, Int) -> Int32
    guard let handle = dlopen(nil, RTLD_LAZY), let symbol = dlsym(handle, "csops") else {
      return nil
    }
    let teamIdentifier: UInt32 = 14  // CS_OPS_TEAMID: an 8-byte header, then a C string.
    var bytes = [UInt8](repeating: 0, count: 256)
    guard unsafeBitCast(symbol, to: Query.self)(getpid(), teamIdentifier, &bytes, bytes.count) == 0
    else { return nil }
    let team = String(decoding: bytes.dropFirst(8).prefix { $0 != 0 }, as: UTF8.self)
    return team.isEmpty ? nil : team
  }()
}
