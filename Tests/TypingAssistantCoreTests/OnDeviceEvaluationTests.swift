import AppKit
import Foundation
import Testing
import TypingAssistantCore

@testable import TypingAssistant

/// Opt-in fixture for public or synthetic text. Never reads a selection, pasteboard or app log.
/// Reference answers and ratings are deliberately absent from the inference input.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_ANE_INPUT"] != nil))
@MainActor func evaluateOnDeviceText() async throws {
  struct Input: Decodable {
    let id, action, source: String
    var target: String?
    var tone: String?
    var rewriteAfterTranslation: Bool?
  }
  struct Sample: Encodable {
    let id, action: String
    let detected, target, model: String?
    let ms: Int
    let firstPreviewMS: Int?
    let output, failure: String?
    let protected: Bool?
    let progress: Int?
  }
  let env = ProcessInfo.processInfo.environment
  let input = URL(fileURLWithPath: try #require(env["TA_ANE_INPUT"]))
  let output = URL(fileURLWithPath: try #require(env["TA_ANE_OUTPUT"]))
  let helper = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_HELPER"]))
  let root = URL(fileURLWithPath: try #require(env["TA_LOCAL_MODEL_DIRECTORY"]))
  let store = LocalModelStore(directory: root, helperURL: helper)
  let suite = TestSettings.suite("app.evaluation")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer {
    store.cancelAll()
    defaults.removePersistentDomain(forName: suite)
  }
  let mode = try #require(ModelMode(rawValue: env["TA_EVALUATE_MODE"] ?? "custom"))
  let models: [LocalModel]
  switch mode {
  case .apple: models = []
  case .recommended:
    models = store.state(of: .chinda4) == .installed ? [.chinda4] : []
  case .custom:
    let packs = LocalModel.packs.filter { store.state(of: $0) == .installed }
    let translator = store.state(of: .chinda4) == .installed ? LocalModel.chinda4 : nil
    models = packs + (translator.map { [$0] } ?? [])
    try #require(!models.isEmpty)
    for route in ModelRoute.allCases {
      let id: String
      if route.action == .rewrite, packs.contains(.gemmaANE) {
        id = LocalModel.gemmaANE.id
      } else if route.action == .translation, route != .otherTranslation, let translator {
        id = translator.id
      } else {
        id = LocalModel.appleID
      }
      Preferences.setModelID(id, for: route, defaults: defaults)
    }
  }
  store.setMode(mode, defaults: defaults)
  try #require(models.isEmpty || store.runtimeAvailable)
  for model in models {
    _ = try await store.verifiedURL(for: model)
  }
  let rows = try String(contentsOf: input, encoding: .utf8).split(separator: "\n").map {
    try JSONDecoder().decode(Input.self, from: Data($0.utf8))
  }
  try #require(!rows.isEmpty && Set(rows.map(\.id)).count == rows.count)
  try Data().write(to: output, options: .withoutOverwriting)
  let writer = try FileHandle(forWritingTo: output)
  defer { try? writer.close() }
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  _ = NSApplication.shared
  let service = AIService(
    localModels: store, automaticTranslation: { mode != .custom },
    selectedModel: { store.selectedID(for: $0, defaults: defaults) },
    fallbackTranslate: { _, _ in throw TranslationFailure.unsupported })
  let field = TestField("unchanged")
  let commands = CommandController(
    field: field,
    generateResponse: { command, text, settings in
      try await service.perform(command, text: text, options: settings.ai)
    })
  for row in rows {
    let command = try #require(Command(rawValue: row.action))
    try #require(command == .translation || command == .rewrite)
    let tone = try #require(RewriteTone(rawValue: row.tone ?? "default"))
    var options = AIOptions(tone: tone, target: row.target.map(TranslationLanguage.init))
    options.rewriteAfterTranslation = row.rewriteAfterTranslation ?? false
    let trace = CommandTrace()
    let progress = AIRequestProgress()
    let start = DispatchTime.now().uptimeNanoseconds
    var firstPreviewMS: Int?
    progress.onFirstPassage = {
      firstPreviewMS = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }
    let result = await AIRequestProgress.$current.withValue(progress) {
      await CommandTrace.$current.withValue(trace) {
        await commands.generateAI(command, source: row.source, settings: Settings(ai: options))
      }
    }
    let ms = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    let answer: String?
    let failure: String?
    switch result {
    case .success(let response):
      answer = response.text
      failure = nil
    case .failure(let error):
      answer = nil
      failure = error.rawValue
    }
    let sample = Sample(
      id: row.id, action: row.action, detected: trace.event.source, target: trace.event.target,
      model: trace.event.model, ms: ms, firstPreviewMS: firstPreviewMS, output: answer,
      failure: failure,
      protected: answer.map {
        TranslationRules.protectedFragments(in: row.source)
          == TranslationRules.protectedFragments(in: $0)
      }, progress: progress.percent)
    try writer.write(contentsOf: encoder.encode(sample) + Data([10]))
  }
  #expect(!field.replacementStarted && field.view.string == "unchanged")
}
