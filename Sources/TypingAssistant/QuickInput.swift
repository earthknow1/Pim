import AppKit
import ImageIO
import Observation
import PimVision
import TypingAssistantCore
import UniformTypeIdentifiers

enum QuickInput {
  case text(String)
  case image(Data)

  enum Failure: String, Error {
    case unavailable = "Type here or paste text or a single image."
    case changed = "The clipboard changed. Paste again."
    case tooLong = "This text is too long. Try a shorter passage."
    case tooLarge = "This image is too large. Crop it or try a smaller image."
    case noText = "No text found. Try a clearer image."
    case unreadable = "Couldn’t read the image. Try a smaller area or paste the text."
    case busy = "The clipboard is busy. Try again."
    case copyFailed = "Couldn’t copy the text. Try again."
  }

  /// Only called for an explicit Paste. Browser images often also advertise a URL.
  @MainActor static func read(_ board: NSPasteboard) throws -> Self {
    let revision = board.changeCount
    guard let items = board.pasteboardItems, items.count == 1, let item = items.first,
      !NSPasteboard.isConcealed(item.types)
    else { throw Failure.unavailable }
    let value: Self
    if let type = [NSPasteboard.PasteboardType.png, .tiff].first(where: item.types.contains)
      ?? item.types.first(where: { UTType($0.rawValue)?.conforms(to: .image) == true })
    {
      guard let data = item.data(forType: type), !data.isEmpty else { throw Failure.unreadable }
      guard data.count <= 64 * 1024 * 1024 else { throw Failure.tooLarge }
      value = .image(data)
    } else if let string = item.string(forType: .string),
      !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      guard Command.translation.acceptsSourceLength(string) else { throw Failure.tooLong }
      value = .text(string)
    } else {
      throw Failure.unavailable
    }
    guard board.changeCount == revision else { throw Failure.changed }
    return value
  }

  struct Scan: Sendable {
    let image: CGImage
    let text: String
  }

  /// Decode the first image locally and bound the raster before running Vision off the UI thread.
  static func recognize(_ data: Data) async throws -> Scan {
    try Task.checkCancellation()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 4096,
        ] as CFDictionary)
    else { throw Failure.unreadable }
    return try await recognize(image: image, reflow: false)
  }

  static func recognize(image: CGImage) async throws -> Scan {
    try await recognize(image: image, reflow: true)
  }

  typealias Reader = @Sendable (CGImage) async throws -> [(String, CGRect)]

  private static let vision: Reader = { image in
    try await RecognizedLine.readCancellable(image).map { ($0.text, $0.box) }
  }

  static func recognize(
    image: CGImage, reflow: Bool, primary: Reader = vision, recovery: Reader = OCRRecovery.read
  ) async throws -> Scan {
    let text = try await readText(
      image: image, reflow: reflow, primary: primary, recovery: recovery)
    guard Command.translation.acceptsSourceLength(text) else { throw Failure.tooLong }
    return Scan(image: image, text: text)
  }

  static func readText(
    image: CGImage, reflow: Bool, primary: Reader = vision, recovery: Reader = OCRRecovery.read
  ) async throws -> String {
    try Task.checkCancellation()
    let lines: [(String, CGRect)]
    do {
      lines = try await primary(image)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try Task.checkCancellation()
      await CommandTrace.current?.ocrFallback(after: error)
      lines = try await recovery(image)
    }
    try Task.checkCancellation()
    let text = reflow ? screenshotText(lines) : lines.map(\.0).joined(separator: "\n")
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw Failure.noText
    }
    return text
  }

  // Vision returns visual lines in bottom-left coordinates. Keep paragraphs and list
  // starts, but don't ask a translator to interpret a wrapped sentence tail in isolation.
  static func screenshotText(_ lines: [(text: String, box: CGRect)]) -> String {
    guard let first = lines.first else { return "" }
    if let table = ScreenshotTable.text(lines) { return table }
    let width = lines.map { $0.box.width }.max() ?? 0
    var text = first.text
    for (previous, next) in zip(lines, lines.dropFirst()) {
      let height = max(previous.box.height, next.box.height)
      let gap = previous.box.minY - next.box.maxY
      let aligned = abs(previous.box.minX - next.box.minX) < width * 0.05
      if aligned && gap > height * 0.65 {
        text += "\n\n"
      } else if aligned, gap >= -height * 0.4, previous.box.width >= width * 0.8,
        previous.text.count >= 25, let end = previous.text.last,
        end.isASCII && (end.isLetter || end == ","), let start = next.text.first,
        start.isASCII && start.isLetter, !next.text.starts(with: /[A-Za-z][.)]\s/),
        !previous.text.contains("`"), !next.text.contains("`")
      {
        text += " "
      } else {
        text += "\n"
      }
      text += next.text
    }
    return text
  }
}

/// A pasted draft has no text origin. Only the explicit Copy action can export its answer.
@MainActor @Observable final class QuickInputModel {
  typealias Generate =
    @MainActor (Command, String, AIOptions) async -> Result<
      CommandController.AIResponse, CommandStatus
    >
  enum Phase { case editing, reading, generating, ready, failed }

  private(set) var phase = Phase.editing
  private var slowRead = false
  var readingCaption: String {
    slowRead ? "Still reading text… Press Esc to cancel" : "Reading text from image…"
  }
  private(set) var progress = AIRequestProgress()
  private(set) var text = ""
  /// Only text or an image the user typed, pasted or chose to edit needs protection.
  /// A screen area or a selection can be read again.
  private(set) var isUserInput = false
  /// False while the draft is exactly one paste, which the next paste may replace.
  private(set) var hasTypedText = false
  private(set) var image: CGImage?
  private(set) var isScreenshot = false
  private(set) var answer: CommandController.AIResponse?
  private(set) var display: ResultComparison?
  private(set) var retry: TranslationRetry?
  private(set) var translationTone = RewriteTone.standard
  private var translationBeforeRewrite:
    (
      answer: CommandController.AIResponse, progress: AIRequestProgress, retry: TranslationRetry?,
      display: ResultComparison?
    )?
  var suspendedTranslationID: UUID? { translationBeforeRewrite?.progress.id }
  var canGoBackToTranslation: Bool { phase == .ready && translationBeforeRewrite != nil }
  var canRewriteTranslation: Bool {
    phase == .ready && action == .translation && progress.translationTarget != nil && answer != nil
  }
  private(set) var error: String?
  var action = ShortcutAction.translation
  var options = Preferences.aiOptions()
  var needsTranslationTarget = false
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored var changed: () -> Void = {}
  let diagnostics: QuickInputDiagnostics
  private let scan: @Sendable (Data) async throws -> QuickInput.Scan
  private let scanScreenshot: @Sendable (CGImage) async throws -> QuickInput.Scan
  private let generate: Generate
  private let models: LocalModelStore?
  private let count: (ShortcutAction, CommandStatus) -> Void
  private var sourceBundle: String?

  init(
    models: LocalModelStore? = nil,
    scan: @escaping @Sendable (Data) async throws -> QuickInput.Scan = QuickInput.recognize,
    scanScreenshot: @escaping @Sendable (CGImage) async throws -> QuickInput.Scan = QuickInput
      .recognize(image:),
    diagnose: @escaping CommandTrace.Recorder = { _ in },
    count: @escaping (ShortcutAction, CommandStatus) -> Void = { _, _ in },
    generate: @escaping Generate
  ) {
    diagnostics = QuickInputDiagnostics(record: diagnose)
    self.models = models
    self.count = count
    self.scan = scan
    self.scanScreenshot = scanScreenshot
    self.generate = generate
  }

  /// The tiles in the order of the screen.
  var choices: [ShortcutAction] {
    [.rewrite, .translation] + (Preferences.commandEnabled(.check) ? [.check] : [])
  }

  /// The arrow keys stop at both ends.
  func moveChoice(forward: Bool) {
    dropDisabledChoice()
    let place = choices.firstIndex(of: action) ?? 0
    action = choices[min(max(place + (forward ? 1 : -1), 0), choices.count - 1)]
  }

  /// Settings can take a command away from a draft that waits for it. An answer stays to be read.
  func dropDisabledChoice() {
    guard !choices.contains(action), phase != .ready else { return }
    if phase == .generating { cancelPendingWork() }
    if phase != .reading { phase = .editing }
    error = nil
    action = .translation
    changed()
  }

  var canRun: Bool {
    phase != .reading && phase != .generating
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && Command.translation.acceptsSourceLength(text)
  }

  func reset(preferred: ShortcutAction = .translation, bundle: String? = nil) {
    cancelPendingWork(reset: true)
    retry = nil
    translationBeforeRewrite = nil
    phase = .editing
    text = ""
    isUserInput = false
    image = nil
    isScreenshot = false
    clearAnswer()
    error = nil
    action = preferred.aiCommand == nil ? .translation : preferred
    sourceBundle = bundle
    options = Preferences.aiOptions(in: sourceBundle)
    needsTranslationTarget = false
  }

  private func clearAnswer() {
    answer = nil
    display = nil
  }

  private func cancelPendingWork(reset: Bool = false) {
    task?.cancel()
    diagnostics.cancel(reset: reset)
    progress.discard()
    task = nil
  }

  func beginPaste() {
    guard phase == .reading || phase == .generating, !cancelTranslationRewrite() else { return }
    cancelPendingWork()
    phase = .editing
  }

  func edit(_ value: String, byUser: Bool = true) {
    isUserInput = byUser
    hasTypedText = byUser
    if !choices.contains(action) { action = .translation }
    cancelPendingWork()
    retry = nil
    translationBeforeRewrite = nil
    options.translationModelID = nil
    text = value
    phase = .editing
    clearAnswer()
    error =
      Command.translation.acceptsSourceLength(value) ? nil : QuickInput.Failure.tooLong.rawValue
    changed()
  }

  func report(_ failure: QuickInput.Failure) {
    error = failure.rawValue
    changed()
  }

  func toggleComparison() {
    display = display?.toggled()
    changed()
  }

  func paste(_ input: QuickInput) {
    switch input {
    case .text(let string):
      replaceDraft(string, image: nil)
      diagnostics.paste()
    case .image(let data):
      readImage(translate: false) { [scan] in try await scan(data) }
    }
  }

  private func replaceDraft(_ value: String, image: CGImage?, screenshot: Bool = false) {
    needsTranslationTarget = false
    if !text.isEmpty || self.image != nil { options = Preferences.aiOptions(in: sourceBundle) }
    self.image = image
    isScreenshot = screenshot
    edit(value, byUser: !screenshot)
    hasTypedText = false
  }

  func translateScreenshot(_ image: CGImage, bundle: String? = nil) {
    reset(bundle: bundle)
    readImage(translate: true) { [scanScreenshot] in try await scanScreenshot(image) }
  }

  private func readImage(
    translate: Bool, recognize: @escaping @Sendable () async throws -> QuickInput.Scan
  ) {
    task?.cancel()
    diagnostics.cancel()
    isUserInput = !translate
    translationBeforeRewrite = nil
    let trace = diagnostics.readImage(screenshot: translate)
    error = nil
    clearAnswer()
    slowRead = false
    phase = .reading
    changed()
    task = Task { [weak self] in
      async let _ = self?.showSlowReadHint()
      do {
        try Task.checkCancellation()
        let result = try await CommandTrace.$current.withValue(trace) { try await recognize() }
        guard let self, !Task.isCancelled else { return }
        diagnostics.didReadImage()
        task = nil
        replaceDraft(result.text, image: result.image, screenshot: translate)
        if translate { run(.translation) }
      } catch {
        guard let self, !Task.isCancelled else { return }
        diagnostics.didReadImage(error: error)
        task = nil
        phase = .editing
        report(error as? QuickInput.Failure ?? .unreadable)
      }
    }
  }

  private func showSlowReadHint() async throws {
    try await Task.sleep(for: .seconds(2))
    try Task.checkCancellation()
    if phase == .reading { slowRead = true }
  }

  func rewriteTranslation(tone: RewriteTone) {
    guard canRewriteTranslation, let answer, let language = progress.translationTarget else {
      return
    }
    let translation = TranslationRewrite(text: answer.text, language: language)
    translationBeforeRewrite = (answer, progress, retry, display)
    start(.rewrite, request: translation.options(tone: tone), rewriting: translation)
  }

  @discardableResult func cancelTranslationRewrite() -> Bool {
    guard phase == .generating, translationBeforeRewrite != nil else { return false }
    task?.cancel()
    task = nil
    diagnostics.cancel()
    restoreTranslation()
    return true
  }

  func backToTranslation() {
    if canGoBackToTranslation { restoreTranslation() }
  }

  private func restoreTranslation(error: String? = nil) {
    guard let translation = translationBeforeRewrite else { return }
    translationBeforeRewrite = nil
    action = .translation
    progress = translation.progress
    retry = translation.retry
    answer = translation.answer
    display = translation.display
    phase = .ready
    self.error = error
    diagnostics.backToTranslation()
    changed()
  }

  func run(_ choice: ShortcutAction) {
    guard canRun, choices.contains(choice) else { return }
    start(choice, request: options)
  }

  private func start(
    _ choice: ShortcutAction, request: AIOptions, rewriting translation: TranslationRewrite? = nil
  ) {
    guard let command = choice.aiCommand else { return }
    var request = request
    if translation == nil {
      request.isScreenshot = isScreenshot && command == .translation
      if command == .translation { translationTone = request.tone }
      translationBeforeRewrite = nil
    }
    let trace = diagnostics.generate(choice, followingTranslation: translation != nil)
    retry = nil
    progress = AIRequestProgress()
    if translation == nil {
      options = Preferences.aiOptions(in: sourceBundle)
      progress.onFirstPassage = { [weak self] in self?.changed() }
    }
    action = choice
    phase = .generating
    error = nil
    clearAnswer()
    changed()
    task = Task { [weak self, generate, text, progress] in
      guard translation != nil || !Task.isCancelled else { return }
      let result = await CommandTrace.$current.withValue(trace) {
        if let translation {
          return await translation.run(tone: request.tone, generate: generate)
        }
        return await AIRequestProgress.$current.withValue(progress) {
          await generate(command, text, request)
        }
      }
      let mistakes = progress.takeMistakes()
      guard let self, !Task.isCancelled else { return }
      task = nil
      if translation == nil { progress.discard() }
      switch result {
      case .success(let response):
        diagnostics.didGenerate(.resultReady)
        count(choice, .resultReady)
        if command == .translation, progress.translationTarget == nil {
          progress.translationTarget =
            request.target
            ?? (try? TranslationPair(
              text: text, preferredTarget: request.preferredTarget))?.target
        }
        answer = response
        display = ResultComparison(
          action: action, original: translation?.text ?? text,
          answer: response.text, mode: Preferences.comparison(action),
          target: progress.translationTarget, mistakes: mistakes)
        if command == .translation {
          retry = TranslationRetry(models: models, source: text, options: request) {
            [weak self, weak progress] next in
            guard let self, self.progress === progress, phase == .ready else { return }
            options = next
            run(.translation)
          }
        }
        phase = .ready
      case .failure(let status):
        diagnostics.didGenerate(status)
        if status != .cancelled { count(choice, status) }
        if translation != nil {
          restoreTranslation(error: status == .cancelled ? nil : TranslationRewrite.failureMessage)
          return
        }
        // A retry must use the same tone and destination, not a different saved default.
        options = request
        phase = .failed
        error = status.panelMessage(for: choice, fromImage: image != nil)
      }
      changed()
    }
  }
}

extension NSPasteboard {
  // The names come from nspasteboard.org, with the older ones that it lists.
  private static let concealedMarks: Set<String> = [
    "org.nspasteboard.ConcealedType", "com.agilebits.onepassword",
  ]
  private static let transientMarks: Set<String> = [
    "org.nspasteboard.TransientType", "de.petermaurer.TransientPasteboardType",
    "com.typeit4me.clipping", "Pasteboard generator type",
  ]

  /// A password manager marked this as secret.
  static func isConcealed(_ types: [PasteboardType]) -> Bool {
    types.contains { concealedMarks.contains($0.rawValue) }
  }

  /// Secret, or put there by a tool that takes it away again within seconds. Putting that back
  /// later would keep what was meant to disappear.
  static func isProtected(_ types: [PasteboardType]) -> Bool {
    isConcealed(types) || types.contains { transientMarks.contains($0.rawValue) }
  }
}
