import AppKit
import Testing
import TypingAssistantCore

@testable import TypingAssistant

/// Opt in only with the generated, public fixtures. Both providers receive the
/// same Vision transcript. No screen, pasteboard or user document is read.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_LONG_SCREENSHOTS"] != nil))
@MainActor func benchmarkLongScreenshots() async throws {
  let environment = ProcessInfo.processInfo.environment
  let fixtures = URL(fileURLWithPath: try #require(environment["TA_LONG_SCREENSHOTS"]))
  let models = LocalModelStore(
    directory: URL(fileURLWithPath: try #require(environment["TA_LOCAL_MODEL_DIRECTORY"])),
    helperURL: URL(fileURLWithPath: try #require(environment["TA_LOCAL_MODEL_HELPER"])))
  defer { models.cancelAll() }
  try #require(models.runtimeAvailable && models.state(of: .chinda4) == .installed)
  let ocr = models.helperURL.deletingLastPathComponent().appendingPathComponent("PimOCR")
  let suite = TestSettings.suite("benchmark")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  models.setMode(.recommended, defaults: defaults)
  _ = NSApplication.shared
  var transcripts: [(String, String)] = []
  for name in ["article", "technical", "thai"] {
    let file = fixtures.appendingPathComponent(name + ".png")
    let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
    let image = try #require(bitmap.cgImage)
    let started = ContinuousClock.now
    let scan = try await QuickInput.recognize(
      image: image, reflow: true, recovery: { try await OCRRecovery.read($0, helper: ocr) })
    print("OCR", name, started.duration(to: .now), scan.text.utf16.count)
    print(scan.text)
    transcripts.append((name, scan.text))
  }
  var options = AIOptions()
  options.isScreenshot = true
  for local in [true, false] {
    if !local { models.chinda4.releaseWhenIdle() }
    let service = AIService(
      localModels: models, automaticTranslation: { true },
      selectedModel: {
        local ? models.selectedID(for: $0, defaults: defaults) : LocalModel.appleID
      },
      fmAvailable: { false }, fallbackTranslate: { _, _ in throw TranslationFailure.unsupported })
    for round in 1...3 {
      for (name, text) in transcripts {
        var events = [DiagnosticEvent]()
        let trace = CommandTrace(.translation, stage: .generation, origin: .screenshot) {
          events.append($0)
        }
        let progress = AIRequestProgress()
        do {
          let response = try await CommandTrace.$current.withValue(trace) {
            try await AIRequestProgress.$current.withValue(progress) {
              try await service.perform(.translation, text: text, options: options)
            }
          }
          trace.finish(.resultReady)
          let expected = local ? LocalModel.chinda4.id : AppleTranslator.fastModel
          #expect(trace.event.model == expected && events.first?.stage == .preview)
          let review = TranslationReview.needsReview(source: text, answer: response.text)
          print(
            "RESULT", name, round, expected, events.first?.milliseconds ?? -1,
            trace.event.milliseconds ?? -1, "review", review)
          if round == 1 { print(response.text) }
          let markers = { (value: String) in
            value.split(separator: "\n").compactMap { line in
              line.first.map { ">›•*-".contains($0) } == true ? String(line.prefix(2)) : nil
            }
          }
          #expect(markers(text) == markers(response.text))
          if name == "technical" {
            for literal in ["6.3", "384", "webgl2", "PO-742", "16:30", "https://example.org/guide"]
            {
              #expect(response.text.contains(literal))
            }
          }
        } catch {
          print("FAILURE", name, round, trace.event.model ?? "unknown", error)
          Issue.record("No verified answer for \(name), round \(round)")
        }
        fflush(stdout)
      }
    }
  }
}
