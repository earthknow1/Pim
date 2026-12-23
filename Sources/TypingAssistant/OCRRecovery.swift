import Foundation
import ImageIO
import PimVision
import UniformTypeIdentifiers

/// Vision can keep failing to create a recognition operation for the lifetime of
/// the app. Send the already bounded raster to a fresh process, never a screen ID.
enum OCRRecovery {
  static func read(_ image: CGImage) async throws -> [(String, CGRect)] {
    let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PimOCR")
    return try await read(image, helper: helper)
  }

  static func read(_ image: CGImage, helper: URL) async throws -> [(String, CGRect)] {
    try Task.checkCancellation()
    guard image.width <= 4096, image.height <= 4096 else { throw QuickInput.Failure.tooLarge }
    let png = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        png, UTType.png.identifier as CFString, 1, nil)
    else { throw QuickInput.Failure.unreadable }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw QuickInput.Failure.unreadable }
    try Task.checkCancellation()

    let job = Process()
    let input = Pipe()
    let output = Pipe()
    job.executableURL = helper
    job.standardInput = input
    job.standardOutput = output
    job.standardError = FileHandle.nullDevice
    let writer = input.fileHandleForWriting
    let reader = output.fileHandleForReading
    defer {
      try? writer.close()
      try? reader.close()
    }
    guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
      throw QuickInput.Failure.unreadable
    }

    // Register cancellation only after launch, so it also covers cancellation during launch.
    try job.run()
    let data = png as Data
    return try await withTaskCancellationHandler {
      defer {
        try? writer.close()
        job.waitUntilExit()
      }
      try writer.write(contentsOf: data)
      try writer.close()
      let bytes = try reader.readToEnd() ?? Data()
      job.waitUntilExit()
      try Task.checkCancellation()
      guard job.terminationStatus == 0 else {
        await MainActor.run { CommandTrace.current?.event.helperExitCode = job.terminationStatus }
        throw QuickInput.Failure.unreadable
      }
      return try JSONDecoder().decode([RecognizedLine].self, from: bytes).map { ($0.text, $0.box) }
    } onCancel: {
      // The parent ignores SIGTERM. A blocked model load cannot observe EOF.
      if job.isRunning { kill(job.processIdentifier, SIGKILL) }
    }
  }
}
