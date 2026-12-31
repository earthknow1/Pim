import Foundation
import LightweightCodeRequirements
import Security
import Testing

@testable import TypingAssistant

/// A copy of the built OCR helper with an ad hoc signature.
private func signedCopy(identifier: String, runtime: Bool) throws -> URL {
  var products = Bundle.module.bundleURL
  while !FileManager.default.isExecutableFile(atPath: products.appending(path: "PimOCR").path) {
    try #require(products.path != "/", "PimOCR is built with the tests")
    products.deleteLastPathComponent()
  }
  let copy = FileManager.default.temporaryDirectory.appending(path: "PimOCR-\(UUID())")
  try FileManager.default.copyItem(at: products.appending(path: "PimOCR"), to: copy)
  let sign = Process()
  sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
  sign.arguments =
    ["--force", "--sign", "-", "--identifier", identifier]
    + (runtime ? ["--options", "runtime"] : []) + [copy.path]
  sign.standardError = FileHandle.nullDevice
  try sign.run()
  sign.waitUntilExit()
  try #require(sign.terminationStatus == 0)
  return copy
}

private let signatures = [
  (BundledHelper.ocr.identifier, true, true), (BundledHelper.ocr.identifier, false, false),
  (BundledHelper.lomasub.identifier, true, false), ("com.example.other", true, false),
]

/// Macs with System Integrity Protection off, such as hosted runners, ignore launch requirements.
private let launchRequirementsApply: Bool = {
  var value: Int32 = 0
  var size = MemoryLayout<Int32>.size
  return sysctlbyname("security.mac.amfi.launch_constraints_enforced", &value, &size, nil, 0) == 0
    && value == 1
}()

@Test(.enabled(if: launchRequirementsApply), arguments: signatures)
func helperStartsOnlyWithPimsSignature(identifier: String, runtime: Bool, starts: Bool) throws {
  guard #available(macOS 14.4, *) else { return }
  let copy = try signedCopy(identifier: identifier, runtime: runtime)
  defer { try? FileManager.default.removeItem(at: copy) }
  let process = Process()
  process.executableURL = copy
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  process.launchRequirement = try BundledHelper.ocr.requirement(team: nil)
  try process.run()
  process.waitUntilExit()
  // The kernel kills a refused program before its first instruction.
  #expect((process.terminationReason == .exit) == starts)
}

/// An ad hoc signature belongs to no team, whatever it is called.
@Test(.enabled(if: launchRequirementsApply)) func helperWithoutPimsTeamDoesNotStart() throws {
  guard #available(macOS 14.4, *) else { return }
  let copy = try signedCopy(identifier: BundledHelper.ocr.identifier, runtime: true)
  defer { try? FileManager.default.removeItem(at: copy) }
  let process = Process()
  process.executableURL = copy
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  process.launchRequirement = try BundledHelper.ocr.requirement(team: "ABCDE12345")
  try process.run()
  process.waitUntilExit()
  #expect(process.terminationReason == .uncaughtSignal)
}

/// The other tests hand over a team. The app itself must always use its own.
@Test func theAppChecksEveryHelperForItsOwnTeam() throws {
  let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
  let files = try #require(
    FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
  var starts = 0
  for case let file as URL in files where file.pathExtension == "swift" {
    let text = try String(contentsOf: file, encoding: .utf8)
    if file.lastPathComponent == "BundledHelper.swift" {
      #expect(text.contains("func run(_ process: Process, team: String? = Self.team) throws {"))
      #expect(text.contains("process.launchRequirement = try requirement(team: team)"))
      #expect(text.contains("try check(url, team: team)"))
      #expect(text.contains("if let team { TeamIdentifier(team) }"))
    } else {
      starts += text.matches(of: /BundledHelper\.\w+\.run\(\w+\)/).count
      #expect(text.firstMatch(of: /BundledHelper\.\w+\.run\([^)]*team:/) == nil, "\(file.path)")
    }
  }
  #expect(starts == 4)
}

@Test(arguments: signatures)
func helperFileIsCheckedWhereTheKernelCannot(identifier: String, runtime: Bool, starts: Bool) throws
{
  let copy = try signedCopy(identifier: identifier, runtime: runtime)
  defer { try? FileManager.default.removeItem(at: copy) }
  if starts {
    try BundledHelper.ocr.check(copy, team: nil)
    #expect(throws: BundledHelper.Mismatch.self) {
      try BundledHelper.ocr.check(copy, team: "ABCDE12345")
    }
  } else {
    #expect(throws: BundledHelper.Mismatch.self) {
      try BundledHelper.ocr.check(copy, team: nil)
    }
  }
}

@Test(arguments: BundledHelper.allCases)
func onlyBundledHelpersOfASignedAppAreChecked(helper: BundledHelper) throws {
  guard #available(macOS 14.4, *) else { return }
  // The test process has no helpers of its own, so none of these starts.
  let bundled = Process()
  bundled.executableURL = helper.url
  #expect(throws: (any Error).self) { try helper.run(bundled, team: "ABCDE12345") }
  #expect(bundled.launchRequirement != nil)

  let unsigned = Process()
  unsigned.executableURL = helper.url
  #expect(throws: (any Error).self) { try helper.run(unsigned, team: nil) }
  #expect(unsigned.launchRequirement == nil)

  let other = Process()
  other.executableURL = URL(fileURLWithPath: "/usr/bin/true")
  try helper.run(other, team: "ABCDE12345")
  other.waitUntilExit()
  #expect(other.launchRequirement == nil && other.terminationStatus == 0)
}

@Test func teamMatchesTheSignatureOfThisProcess() throws {
  var code: SecCode?
  var file: SecStaticCode?
  var information: CFDictionary?
  try #require(SecCodeCopySelf([], &code) == errSecSuccess)
  try #require(SecCodeCopyStaticCode(try #require(code), [], &file) == errSecSuccess)
  let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
  try #require(
    SecCodeCopySigningInformation(try #require(file), flags, &information) == errSecSuccess)
  let signed = (information as? [CFString: Any])?[kSecCodeInfoTeamIdentifier] as? String
  #expect(BundledHelper.team == signed)
}

/// A different name in the scripts would make every signed build refuse its own helper.
@Test(arguments: BundledHelper.allCases)
func buildScriptsSignHelpersWithTheExpectedIdentifier(helper: BundledHelper) throws {
  let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "scripts")
  let files = helper == .keyboard ? ["assemble-keyboard.sh"] : ["build-app.sh", "build-voice.sh"]
  let commands = try files.map {
    try String(contentsOf: scripts.appending(path: $0), encoding: .utf8)
      .replacingOccurrences(of: "\\\n", with: " ").split(separator: "\n")
  }.joined()
  let signing = commands.filter {
    let target = helper == .keyboard ? "\"$app_dir\"" : "/Helpers/\(helper.rawValue)\""
    return $0.hasPrefix("codesign --force ") && $0.hasSuffix(target)
  }
  #expect(signing.count == 1)
  #expect(
    signing.allSatisfy {
      $0.contains(" --identifier \(helper.identifier) ") && $0.contains(" --options runtime ")
    })
}
