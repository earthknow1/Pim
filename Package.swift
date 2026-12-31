// swift-tools-version: 6.0
import PackageDescription

let rustLibraryDirectory = Context.packageDirectory + "/.build/rust/lib"

let package = Package(
  name: "TypingAssistant",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "TypingAssistant", targets: ["TypingAssistant"]),
    .executable(name: "PimKeyboard", targets: ["PimKeyboard"]),
    .executable(name: "PimOCR", targets: ["PimOCR"]),
  ],
  targets: [
    .target(
      name: "CTypingAssistantRust", publicHeadersPath: "include",
      cSettings: [.unsafeFlags(["-I", rustLibraryDirectory])]),
    .target(
      name: "TypingAssistantCore", dependencies: ["CTypingAssistantRust"],
      resources: [
        .copy("Resources/layout-english.lm"), .copy("Resources/layout-thai.lm"),
        .copy("Resources/en_words.txt"), .copy("Resources/RightType-LICENSE.txt"),
        .copy("Resources/DATA-NOTICE.md"),
        .copy("Resources/Langslip"), .copy("Resources/LayoutEngine"),
        .copy("Resources/thai-spelling.tsv"), .copy("Resources/english-spelling.tsv"),
      ],
      linkerSettings: [
        .unsafeFlags(["-L", rustLibraryDirectory]),
        .linkedLibrary("typing_assistant_core"),
      ]),
    .target(name: "PimVision"),
    .executableTarget(name: "PimOCR", dependencies: ["PimVision"]),
    .target(name: "PimInputKit", publicHeadersPath: "include"),
    .executableTarget(name: "PimKeyboard", dependencies: ["TypingAssistantCore", "PimInputKit"]),
    .executableTarget(name: "TypingAssistant", dependencies: ["TypingAssistantCore", "PimVision"]),
    .testTarget(
      name: "TypingAssistantCoreTests",
      dependencies: ["TypingAssistantCore", "TypingAssistant", "PimKeyboard"],
      resources: [
        .copy("Fixtures/layout-detection.tsv"), .copy("Fixtures/layout-engine.tsv"),
      ]),
  ]
)

// A warning that nobody reads is no check, so GitHub Actions, which sets CI, refuses it.
// Elsewhere it stays a warning: a newer Xcode must not keep anyone from building Pim.
if Context.environment["CI"] != nil {
  for target in package.targets {
    target.swiftSettings = [
      .unsafeFlags(["-warnings-as-errors", "-Wwarning", "DeprecatedDeclaration"])
    ]
  }
}
