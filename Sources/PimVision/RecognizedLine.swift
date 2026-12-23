import CoreGraphics
import Foundation
import Vision

/// The app and its isolated retry must produce identical Vision observations.
package struct RecognizedLine: Codable, Sendable {
  package let text: String
  package let box: CGRect

  package static func read(_ image: CGImage) throws -> [Self] {
    let prepared = try OCRPreprocessing.imageForRecognition(image)
    let request = VNRecognizeTextRequest()
    configure(request)
    return try read(using: VNImageRequestHandler(cgImage: prepared), request: request)
  }

  package static func readCancellable(_ image: CGImage) async throws -> [Self] {
    let prepared = try OCRPreprocessing.imageForRecognition(image)
    return try await readCancellable(using: VNImageRequestHandler(cgImage: prepared))
  }

  /// The app cancels individual requests. The isolated helper is cancelled as a process.
  package static func readCancellable(
    using handler: VNImageRequestHandler, request: VNRecognizeTextRequest = .init()
  ) async throws -> [Self] {
    configure(request)
    // Vision permits cancellation during perform. Keep all other request access on this task.
    nonisolated(unsafe) let cancel = request.cancel
    return try await withTaskCancellationHandler {
      try read(using: handler, request: request)
    } onCancel: {
      cancel()
    }
  }

  private static func configure(_ request: VNRecognizeTextRequest) {
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    request.usesLanguageCorrection = true
  }

  private static func read(
    using handler: VNImageRequestHandler, request: VNRecognizeTextRequest
  ) throws -> [Self] {
    try Task.checkCancellation()
    try handler.perform([request])
    try Task.checkCancellation()
    return (request.results ?? []).compactMap { observation in
      observation.topCandidates(1).first.map {
        Self(text: $0.string, box: observation.boundingBox)
      }
    }
  }
}
