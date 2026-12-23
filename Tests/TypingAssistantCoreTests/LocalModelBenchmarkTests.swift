import AppKit
import Foundation
import Testing
import Translation
import TypingAssistantCore

@testable import TypingAssistant

/// Opt in only. The file contains the fixed synthetic corpus, never a user selection.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_BENCHMARK_MODELS"] != nil))
@MainActor func benchmarkLocalModels() async throws {
  let env = ProcessInfo.processInfo.environment
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let directory = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_DIRECTORY"]))
  let helper = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_HELPER"]))
  let folder = root.appendingPathComponent("docs/evals/local-models-2026-12")
  func table(_ file: String, columns: Int) throws -> [[String]] {
    let data = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
    let rows = data.split(separator: "\n").dropFirst().map {
      $0.split(separator: "\t").map(String.init)
    }
    let valid = !rows.isEmpty && rows.allSatisfy { $0.count == columns }
    try #require(valid)
    return rows
  }
  let corpus = env["TA_BENCHMARK_CORPUS"] ?? "cases"
  let counts = ["cases": 48, "holdout": 24, "check": 20]
  let count = try #require(counts[corpus])
  let cases = try table(corpus + ".tsv", columns: 3)
  try #require(cases.count == count)
  let output = try #require(env["TA_BENCHMARK_OUTPUT"])
  try #require(!FileManager.default.fileExists(atPath: output))
  try #require(FileManager.default.createFile(atPath: output, contents: nil))
  let file = try FileHandle(forWritingTo: URL(fileURLWithPath: output))
  defer { try? file.close() }
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  let store = LocalModelStore(directory: directory, helperURL: helper)
  defer { store.cancelAll() }
  _ = NSApplication.shared

  struct Sample: Encodable {
    let id, model, backend: String
    let ms: Int
    let output, failure: String?
  }

  let requested = try #require(env["TA_BENCHMARK_MODELS"])
    .split(separator: ",")
    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    .filter { !$0.isEmpty }
  let names = requested.isEmpty ? [LocalModel.chinda4.id] : requested
  for name in names {
    let apple = name == "apple" || name == "apple-translation"
    let local: LocalModel?
    if apple {
      local = nil
      guard #available(macOS 15, *) else { throw TranslationFailure.unsupported }
      for language in [TranslationRules.Language.thai, .english] {
        let status = await LanguageAvailability().status(
          from: Locale.Language(identifier: language.identifier),
          to: Locale.Language(identifier: language.opposite.identifier))
        try #require(status == .installed)
      }
      if name == "apple" { try #require(AppleFoundationAI.isAvailable) }
    } else {
      let id = name == "recommended" ? LocalModel.chinda4.id : name
      let candidate = try #require(LocalModel.allModels.first { $0.id == id })
      _ = try await store.verifiedURL(for: candidate)
      local = candidate
    }
    for row in cases {
      let id = row[0]
      let text = row[1]
      let command: Command = id.hasPrefix("rw-") ? .rewrite : .translation
      if name == "apple-translation" && command == .rewrite { continue }
      if local == .gemmaANE && command == .translation { continue }
      let language = try #require(TranslationRules.sourceLanguage(for: text))
      let source = id.split(separator: "-")[command == .rewrite ? 1 : 0]
      try #require(language.identifier == source)
      var backend = name == "apple" ? AppleFoundationAI.modelDisplayName : name
      var service = AIService()
      if let local {
        service.localModels = store
        service.selectedModel = { _ in local.id }
        backend = local.id
      }
      service.fallbackTranslate = { input, pair in
        backend = "apple-translation"
        return try await AppleTranslator().translate(input, pair: pair)
      }
      var result: String?
      var failure: String?
      let start = DispatchTime.now().uptimeNanoseconds
      do {
        if name == "apple-translation" {
          result = try await AppleTranslator().translate(text)
        } else {
          result = try await service.process(command, text: text)
        }
      } catch {
        failure = String(describing: error)
      }
      let ms = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
      let sample = Sample(
        id: id, model: name, backend: backend, ms: ms, output: result, failure: failure)
      try file.write(contentsOf: encoder.encode(sample) + Data([10]))
    }
  }
}
