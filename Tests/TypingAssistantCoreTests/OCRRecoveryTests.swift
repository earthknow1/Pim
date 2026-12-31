import AppKit
import CoreText
import PimVision
import Testing
import Vision
import os

@testable import TypingAssistant

private func blankRaster() throws -> CGImage {
  let context = try #require(
    CGContext(
      data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  return try #require(context.makeImage())
}

@Test @MainActor func ocrPreparationRequiresAFeatureThatReadsTheScreenAndCurrentAccess() {
  let restore = preserveDefaults(featureKeys)
  defer { restore() }
  Preferences.setAIEnabled(false)
  Preferences.setCaptureTextEnabled(false)
  let settings = SettingsModel()
  var granted = true
  var ready = 0
  settings.readScreenAccess = { granted }
  settings.requestScreenAccess = { Issue.record("Preparation must never prompt") }
  settings.onScreenshotReady = { ready += 1 }

  settings.recheckScreenAccess()
  #expect(ready == 0)
  granted = false
  settings.setAI(true)
  #expect(ready == 0)
  settings.recheckScreenAccess()
  granted = true
  settings.recheckScreenAccess()
  #expect(ready == 1)
  settings.setAI(false)
  settings.setAI(true)
  #expect(ready == 2)

  settings.setAI(false)
  settings.recheckScreenAccess()
  #expect(ready == 2)
  settings.setCaptureText(true)
  #expect(ready == 3)
  settings.setCaptureText(false)
  settings.recheckScreenAccess()
  #expect(ready == 3)
}

@Test @MainActor func ocrPreparationRunsOnceOffMainEvenAfterFailure() async throws {
  let attempts = OSAllocatedUnfairLock(initialState: 0)
  let preparation = OCRPreparation { _ in
    #expect(pthread_main_np() == 0)
    attempts.withLock { $0 += 1 }
    throw QuickInput.Failure.unreadable
  }
  let work = try #require(preparation.start())
  #expect(preparation.start() == nil)
  await work.value
  #expect(preparation.start() == nil)
  #expect(attempts.withLock { $0 } == 1)
}

@Test @MainActor func pendingOCRPreparationDoesNotBlockScreenshot() async throws {
  let image = try blankRaster()
  let reader = SlowReader(cgImage: image)
  let preparation = OCRPreparation { _ in
    _ = try await RecognizedLine.readCancellable(using: reader, request: SlowRequest())
  }
  let work = try #require(preparation.start())
  defer { work.cancel() }
  try await waitForQuickInput { reader.started.withLock { $0 } }
  let scan = try await QuickInput.recognize(
    image: image, reflow: true, primary: { _ in [("My screenshot", .zero)] })
  #expect(scan.text == "My screenshot")
  #expect(!reader.stopped.withLock { $0 })
  work.cancel()
  await work.value
  #expect(reader.stopped.withLock { $0 })
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_QUICK_OCR"] == "1"))
@MainActor func ocrPreparationExercisesMultipleScriptsInVision() async throws {
  let text = OSAllocatedUnfairLock<String?>(initialState: nil)
  let preparation = OCRPreparation { image in
    let lines = try await RecognizedLine.readCancellable(using: .init(cgImage: image))
    text.withLock { $0 = lines.map(\.text).joined() }
  }
  let work = try #require(preparation.start())
  await work.value
  let recognized = try #require(text.withLock { $0 })
  #expect(recognized.contains("report"))
  #expect(recognized.contains("สวัสดี"))
  #expect(recognized.contains("العالم"))
}

// Hold perform open until the task actually invokes Vision's cancellation API.
private final class SlowRequest: VNRecognizeTextRequest, @unchecked Sendable {
  let cancelled = DispatchSemaphore(value: 0)

  override func cancel() {
    super.cancel()
    cancelled.signal()
  }
}

private final class SlowReader: VNImageRequestHandler, @unchecked Sendable {
  let started = OSAllocatedUnfairLock(initialState: false)
  let stopped = OSAllocatedUnfairLock(initialState: false)

  override func perform(_ requests: [VNRequest]) throws {
    let request = try #require(requests.first as? SlowRequest)
    started.withLock { $0 = true }
    try #require(request.cancelled.wait(timeout: .now() + 10) == .success)
    stopped.withLock { $0 = true }
    throw NSError(domain: VNErrorDomain, code: VNErrorCode.requestCancelled.rawValue)
  }
}

@Test @MainActor func cancellingSlowOCRStopsVisionAndAllowsTheNextScreenshot() async throws {
  let first = try blankRaster()
  let next = try blankRaster()
  let reader = SlowReader(cgImage: first)
  var events: [DiagnosticEvent] = []
  var submitted: [String] = []
  let model = QuickInputModel(
    scanScreenshot: { image in
      guard image === first else { return .init(image: image, text: "Next draft") }
      return try await QuickInput.recognize(
        image: image, reflow: true,
        primary: { _ in
          _ = try await RecognizedLine.readCancellable(using: reader, request: SlowRequest())
          return [("Old draft", .zero)]
        },
        recovery: { _ in
          Issue.record("Cancelled OCR must not start the helper")
          return []
        })
    },
    diagnose: { events.append($0) },
    generate: { _, source, _ in
      submitted.append(source)
      return .success(("คำตอบใหม่", nil))
    })
  defer { model.reset() }
  model.translateScreenshot(first)
  #expect(!model.readingCaption.contains("Esc"))
  try await waitForQuickInput(timeout: .seconds(5)) {
    reader.started.withLock { $0 } && model.readingCaption.contains("Esc")
  }
  #expect(model.phase == .reading && events.isEmpty)
  model.reset()
  model.translateScreenshot(next)
  #expect(!model.readingCaption.contains("Esc"))
  try await waitForQuickInput { reader.stopped.withLock { $0 } && model.phase == .ready }
  #expect(submitted == ["Next draft"] && model.image === next && model.error == nil)
  try #require(events.count == 3)
  #expect(events.map(\.stage) == [.ocr, .ocr, .result])
  #expect(events.map(\.status) == ["cancelled", "recognized", "resultReady"])
  #expect(events[0].traceID != events[1].traceID && events[1].traceID == events[2].traceID)
  #expect(events[0].ocrFallback == nil && events[0].error == nil)
}

@Test(arguments: [false, true])
func ocrBackendFailureRetriesTheSameRasterOnceAndKeepsLayout(reflow: Bool) async throws {
  let image = try blankRaster()
  let scan = try await QuickInput.recognize(
    image: image, reflow: reflow,
    primary: { _ in throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1) },
    recovery: { original in
      #expect(original === image)
      return [
        ("The new preview can display all", CGRect(x: 0, y: 20, width: 60, height: 18)),
        ("available items.", CGRect(x: 0, y: 0, width: 18, height: 18)),
      ]
    })
  let gap = reflow ? " " : "\n"
  #expect(scan.text == "The new preview can display all" + gap + "available items.")
  #expect(scan.image === image)
}

@Test func ocrDoesNotRetryEmptyResultsOrCancellation() async throws {
  let image = try blankRaster()
  for cancel in [false, true] {
    do {
      _ = try await QuickInput.recognize(
        image: image, reflow: true,
        primary: { _ in
          if cancel { throw CancellationError() }
          return []
        },
        recovery: { _ in
          Issue.record("Neither an empty crop nor cancellation is a backend failure")
          return []
        })
      Issue.record("Expected OCR to stop")
    } catch {
      if cancel {
        #expect(error is CancellationError)
      } else {
        #expect(error as? QuickInput.Failure == .noText)
      }
    }
  }
}

@Test func ocrPropagatesFailureOfTheOnlyRecoveryAttempt() async throws {
  let image = try blankRaster()
  await #expect(throws: QuickInput.Failure.unreadable) {
    try await QuickInput.recognize(
      image: image, reflow: true,
      primary: { _ in throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1) },
      recovery: { _ in throw QuickInput.Failure.unreadable })
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_OCR_HELPER"] != nil))
@MainActor func ocrRecoveryRunsTheRealWorkerAfterPrimaryFailure() async throws {
  let helper = URL(
    fileURLWithPath: try #require(ProcessInfo.processInfo.environment["TA_OCR_HELPER"]))
  let context = try #require(
    CGContext(
      data: nil, width: 840, height: 110, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  context.setFillColor(CGColor(gray: 1, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 840, height: 110))
  let sample = "Please confirm the report by Friday."
  let line = CTLineCreateWithAttributedString(
    NSAttributedString(string: sample, attributes: [.font: NSFont.systemFont(ofSize: 36)]))
  context.textPosition = CGPoint(x: 38, y: 41)
  CTLineDraw(line, context)
  let raster = try #require(context.makeImage())
  let trace = CommandTrace(.screenshot, stage: .ocr, origin: .screenshot)
  let result = try await CommandTrace.$current.withValue(trace) {
    try await QuickInput.recognize(
      image: raster, reflow: true,
      primary: { _ in throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1) },
      recovery: { try await OCRRecovery.read($0, helper: helper) })
  }
  #expect(result.text == sample)
  #expect(trace.event.ocrFallback?.category == .textRecognition)
}

@Test func ocrBackendFailureOnCancelledTaskDoesNotLaunchRecovery() async throws {
  let raster = try blankRaster()
  let worker = Task {
    try await QuickInput.recognize(
      image: raster, reflow: true,
      primary: { _ in
        withUnsafeCurrentTask { $0?.cancel() }
        throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
      },
      recovery: { _ in
        Issue.record("Recovery ran after cancellation")
        return []
      })
  }
  await #expect(throws: CancellationError.self) { try await worker.value }
}
