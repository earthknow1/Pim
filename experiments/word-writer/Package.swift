// swift-tools-version: 6.0
import PackageDescription

// An experiment beside Pim. The app does not use any of it.
let package = Package(
  name: "WordWriterExperiment",
  platforms: [.macOS(.v14)],
  targets: [
    .target(name: "WordWriter"),
    .executableTarget(name: "word-writer-run", dependencies: ["WordWriter"]),
    .testTarget(name: "WordWriterTests", dependencies: ["WordWriter"]),
  ])
