import CoreGraphics
import CoreText
import Foundation
import PimVision

@MainActor final class OCRPreparation {
  private var read: (@Sendable (CGImage) async throws -> Void)?

  init(
    read: @escaping @Sendable (CGImage) async throws -> Void = {
      _ = try await RecognizedLine.readCancellable($0)
    }
  ) {
    self.read = read
  }

  @discardableResult func start() -> Task<Void, Never>? {
    guard let read else { return nil }
    self.read = nil
    return Task.detached(priority: .utility) {
      guard let image = Self.sample() else { return }
      try? await read(image)
    }
  }

  private nonisolated static func sample() -> CGImage? {
    let width = 540
    let height = 168
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(gray: 0, alpha: 1)
    let font = CTFontCreateWithName("Helvetica" as CFString, 32, nil)
    // Arabic triggers a Vision compilation job that English alone misses on macOS 27.
    let lines = ["Please send the report tomorrow.", "สวัสดีครับ ยินดีต้อนรับ", "مرحبًا بالعالم"]
    for (index, line) in lines.enumerated() {
      context.textPosition = CGPoint(x: 16, y: height - 42 - index * 52)
      let text = NSAttributedString(
        string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
      CTLineDraw(CTLineCreateWithAttributedString(text), context)
    }
    return context.makeImage()
  }
}
