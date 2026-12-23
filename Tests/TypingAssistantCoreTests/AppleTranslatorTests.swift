import AppKit
import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test @MainActor func appleTranslationLeavesUndeterminedTextAlone() async {
  let translator = AppleTranslator()
  await #expect(throws: TranslationFailure.self) {
    try await translator.translate("12345 🎉")
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_TRANSLATION_SMOKE"] == "1"))
@MainActor func appleTranslationUsesInstalledLanguagesWithoutActivatingTheApp() async throws {
  _ = NSApplication.shared
  let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
  let translator = AppleTranslator()
  let english = try await translator.translate("ขอบคุณสำหรับความช่วยเหลือ")
  let thai = try await translator.translate("Thank you for your help.")
  #expect(english != "ขอบคุณสำหรับความช่วยเหลือ")
  #expect(thai.unicodeScalars.contains { (0x0E00...0x0E7F).contains($0.value) })
  #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_MULTILINGUAL_APPLE_SMOKE"] == "1"))
@MainActor func appleUsesTheRequestedTargetAndToneOnDevice() async throws {
  _ = NSApplication.shared
  let input = "明日の朝、会議の報告書を送ってください。"
  let pair = try TranslationPair(text: input, target: .english)
  let translated = try await AppleTranslator().translate(input, pair: pair)
  #expect(TranslationRules.sourceLanguage(for: translated) == .english)
  // The Apple option chooses a single viable backend for each request. A Mac
  // can support Japanese → Thai in Translation but not in Foundation Models.
  let service = AIService()
  for target in TranslationLanguage.destinations {
    let response = try await service.response(
      .translation, text: input, options: .init(target: target))
    #expect(TranslationRules.sourceLanguage(for: response.text) == target)
    if !AppleFoundationAI.languages.contains(target) {
      #expect(response.modelName == "Apple Translation")
    }
  }
  if AppleFoundationAI.isAvailable {
    let reply = try await AppleFoundationAI.rewrite(
      "Would you kindly take a moment to send the report today?",
      tone: .concise)
    #expect(TranslationRules.sourceLanguage(for: reply) == .english)
    #expect(reply.localizedCaseInsensitiveContains("report"))
  }
}
