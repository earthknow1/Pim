import Foundation
import TypingAssistantCore

extension AIService {
  /// A combined action has one destination and one publishable result. Intermediate text
  /// never reaches a preview or the selection, including on cancellation or validation failure.
  func perform(_ command: Command, text: String, options: AIOptions) async throws
    -> CommandController.AIResponse
  {
    let trace = CommandTrace.current
    do {
      let result = try await generate(command, text: text, options: options)
      // CommandController still has to accept the final replacement before delivery.
      trace?.event.stage = .validation
      return result
    } catch {
      // Keep the provider code before CommandController maps unknown errors to .failed.
      if case TranslationFailure.invalidResult = error {
        trace?.event.stage = .validation
      } else if !(error is CommandStatus || error is TranslationFailure
        || error is CancellationError)
      {
        trace?.event.error = .init(error)
      }
      throw error
    }
  }

  private func generate(_ command: Command, text: String, options: AIOptions) async throws
    -> CommandController.AIResponse
  {
    guard command == .translation, options.rewriteAfterTranslation else {
      return try await response(
        command, text: text, options: options, rewriteLanguage: options.rewriteLanguage)
    }
    let trace = CommandTrace.current
    trace?.event.stage = .language
    let pair = try TranslationPair(
      text: text, target: options.target, preferredTarget: options.preferredTarget)
    AIRequestProgress.current?.translationTarget = pair.target
    return try await AIRequestProgress.$current.withValue(nil) {
      let translation = try await response(
        .translation, text: text, options: options, translationPair: pair)
      try Task.checkCancellation()
      guard Command.rewrite.acceptsSourceLength(translation.text) else {
        throw CommandStatus.modelInputTooLong
      }
      // The second response resolves a separate model, but the command's language pair
      // is still the original translation direction.
      defer {
        trace?.event.source = pair.source?.identifier
        trace?.event.target = pair.target.identifier
      }
      let rewrite = try await response(
        .rewrite, text: translation.text, options: AIOptions(tone: options.tone),
        rewriteLanguage: pair.target)
      try Task.checkCancellation()
      trace?.event.stage = .validation
      try TranslationRewrite(text: translation.text, language: pair.target).validate(rewrite.text)
      let keptNames =
        try text == translation.text && TranslationRules.sameWording(text, rewrite.text)
        && PersonalGlossary.keepsAllProse(in: text)
      if !keptNames {
        try TranslationRules.validateTranslation(
          source: text, output: rewrite.text, expected: pair.target)
      }
      let names = [translation.modelName, rewrite.modelName].compactMap { $0 }
      let name = names.first == names.last ? names.first : names.joined(separator: " → ")
      return (rewrite.text, name)
    }
  }
}

/// The only input to a follow-up is the verified answer and its resolved destination.
struct TranslationRewrite {
  let text: String
  let language: TranslationLanguage

  func options(tone: RewriteTone) -> AIOptions {
    var options = AIOptions(tone: tone)
    options.rewriteLanguage = language
    return options
  }

  @MainActor func validate(_ answer: String) throws {
    try TranslationRules.validateRewrite(source: text, output: answer, expected: language)
    try PersonalGlossary.validateRewrite(source: text, output: answer)
    guard !TranslationReview.losesRewriteCue(source: text, answer: answer, language: language)
    else { throw CommandStatus.translationMismatch }
  }

  @MainActor func run(
    tone: RewriteTone,
    generate: (Command, String, AIOptions) async -> Result<
      CommandController.AIResponse, CommandStatus
    >
  ) async -> Result<CommandController.AIResponse, CommandStatus> {
    guard Command.rewrite.acceptsSourceLength(text) else { return .failure(.modelInputTooLong) }
    guard !Task.isCancelled else { return .failure(.cancelled) }
    let trace = CommandTrace.current
    trace?.event.source = language.identifier
    trace?.event.target = language.identifier
    // A rewrite has no partial answer. The old translation remains available on cancellation.
    let response = await AIRequestProgress.$current.withValue(nil) {
      await generate(.rewrite, text, options(tone: tone))
    }
    trace?.event.source = language.identifier
    trace?.event.target = language.identifier
    guard !Task.isCancelled else { return .failure(.cancelled) }
    if case .success(let answer) = response {
      trace?.event.stage = .validation
      do { try validate(answer.text) } catch { return .failure(.translationMismatch) }
    }
    return response
  }

  static let failureMessage =
    "Couldn’t verify the rewrite. Try another tone or use the translation."
}

/// Conservative review hints only. A missing cue never changes the model's text.
enum TranslationReview {
  static func needsReview(
    source: String, answer: String, target: TranslationLanguage? = nil
  ) -> Bool {
    // A Thai name in an English instruction does not change its direction.
    let destination = target ?? (try? TranslationPair(text: source))?.target
    let thaiSource = destination == .english
    let sourceCues = cueCounter(thai: thaiSource)
    let answerCues = cueCounter(thai: !thaiSource)
    return losesCue(
      source: TranslationRules.translationProse(in: source),
      answer: TranslationRules.translationProse(in: answer)
    ) {
      sourceCues($0).losesCues(in: answerCues($1), compareVerification: thaiSource)
    }
  }

  static func losesRewriteCue(source: String, answer: String, language: TranslationLanguage) -> Bool
  {
    let cues = cueCounter(thai: language == .thai)
    return losesCue(source: source, answer: answer) {
      cues($0).losesCues(in: cues($1))
    }
  }

  private static func losesCue(
    source: String, answer: String, compare: (String, String) -> Bool
  ) -> Bool {
    // A cue in a later bullet must not hide a dropped condition in an earlier one.
    if source.contains(where: \.isNewline) {
      let inputs = source.split(whereSeparator: \.isNewline)
      let outputs = answer.split(whereSeparator: \.isNewline)
      if inputs.count == outputs.count,
        zip(inputs, outputs).contains(where: { compare(String($0), String($1)) })
      {
        return true
      }
    }
    return compare(source, answer)
  }

  private struct Cues {
    let negations: Int
    let waits: Int
    let verification: Bool
    let conditions: Int

    func losesCues(in output: Cues, compareVerification: Bool = true) -> Bool {
      negations > output.negations || waits > output.waits || conditions > output.conditions
        || (compareVerification && verification && !output.verification)
    }
  }

  /// Both words in this order inside one stretch. A regex retries every repeat of the first word.
  private static func contains(
    _ first: String, before last: String, in text: String, breakingAt isBreak: (Character) -> Bool
  ) -> Bool {
    text.split(whereSeparator: isBreak).contains { stretch in
      guard let start = stretch.firstRange(of: first) else { return false }
      return stretch[start.upperBound...].firstRange(of: last) != nil
    }
  }

  // Reuse one set of regexes per language across the lines and the whole text of this review.
  private static func cueCounter(thai: Bool) -> (String) -> Cues {
    if thai {
      let negations = /ไม่|อย่า(?!ง)|ห้าม|งดส่ง/
      let waits =
        /(?:กรุณา|โปรด|ต้อง|ให้|ขอให้|ช่วย|^|[\s\p{P}])รอ(?:ให้|การ|ผม|ฉัน|เรา|คุณ|ทาง|ลูกค้า|ผล|ยืนยัน)/
      let conditions = /หาก|ถ้า|เว้นแต่|ก็ต่อเมื่อ/
      return { text in
        Cues(
          negations: text.matches(of: negations).count,
          waits: text.matches(of: waits).count,
          verification: contains("จนกว่า", before: "ตรวจ", in: text, breakingAt: \.isNewline)
            || contains("ตรวจ", before: "เสร็จ", in: text) { $0.isNewline || ".!?".contains($0) },
          conditions: text.matches(of: conditions).count)
      }
    }
    let negations = /\b(?:no|not|never|cannot|without|avoid|unable|prohibited)\b|n['’]t\b/
    let waits = /\b(?:wait|await|hold off|hold on)\b/
    let verification = /\b(?:check|review|verif|inspect|proofread)\w*\b/
    let conditions = /\b(?:if|unless|provided that|only when)\b/
    return { text in
      let english = text.lowercased()
      return Cues(
        negations: english.matches(of: negations).count,
        waits: english.matches(of: waits).count,
        verification: english.contains(verification),
        conditions: english.matches(of: conditions).count)
    }
  }
}

@MainActor struct TranslationRetry {
  struct Choice: Identifiable {
    let id: String
    let title: String
  }
  let choices: [Choice]
  let select: (AIOptions) -> Void
  let options: AIOptions

  init?(
    models: LocalModelStore?, source: String, options: AIOptions,
    select: @escaping (AIOptions) -> Void
  ) {
    guard let models, models.runtimeAvailable,
      let pair = try? TranslationPair(
        text: source, target: options.target, preferredTarget: options.preferredTarget)
    else { return nil }
    let available = models.choices(for: pair.route).filter {
      $0.translationLanguages.contains(pair.target)
        && (pair.source.map($0.translationLanguages.contains) ?? true)
    }
    guard !available.isEmpty else { return nil }
    choices =
      [Choice(id: LocalModel.appleID, title: "Apple on-device")]
      + available.map { Choice(id: $0.id, title: $0.title) }
    self.options = options
    self.select = select
  }

  func retry(with choice: Choice) {
    var request = options
    request.translationModelID = choice.id
    select(request)
  }
}
