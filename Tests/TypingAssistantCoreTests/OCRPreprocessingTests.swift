import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PimVision
import Testing

@testable import TypingAssistant

private let darkBackground = CGColor(red: 28 / 255, green: 28 / 255, blue: 28 / 255, alpha: 1)
private let lightBackground = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

private func makeRaster(
  width: Int = 560, height: Int = 120, background: CGColor,
  draw: (CGContext) -> Void
) throws -> CGImage {
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  context.setFillColor(background)
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  draw(context)
  return try #require(context.makeImage())
}

private func drawText(
  _ string: String, in context: CGContext, at point: CGPoint, color: CGColor
) {
  let font = CTFontCreateWithName("Helvetica" as CFString, 28, nil)
  let attributes: [NSAttributedString.Key: Any] = [
    NSAttributedString.Key(kCTFontAttributeName as String): font,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
  ]
  let line = CTLineCreateWithAttributedString(
    NSAttributedString(string: string, attributes: attributes))
  context.textPosition = point
  CTLineDraw(line, context)
}

private func drawDots(
  in context: CGContext, startX: Int, y: Int, color: CGColor, width: Int = 4, height: Int = 3,
  pitch: Int = 6, count: Int = 8
) {
  context.setFillColor(color)
  for index in 0..<count {
    context.fill(
      CGRect(x: startX + index * pitch, y: y, width: width, height: height))
  }
}

private func drawIdentifier(in context: CGContext, dark: Bool) {
  drawText(
    "webgl2 preview", in: context, at: CGPoint(x: 20, y: 54),
    color: dark ? CGColor(gray: 0.95, alpha: 1) : CGColor(gray: 0.08, alpha: 1))
}

private func pixels(of image: CGImage) throws -> [UInt8] {
  let width = image.width
  let height = image.height
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
  let data = try #require(context.data)
  let pointer = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
  return Array(UnsafeBufferPointer(start: pointer, count: width * height * 4))
}

private func isRedLike(_ r: Int, _ g: Int, _ b: Int) -> Bool {
  let dominant = r - max(g, b)
  return dominant >= 20 && r >= 60 && g >= b - 24 && g <= b + 28
}

private func redPixelCount(_ data: [UInt8]) -> Int {
  var count = 0
  for offset in stride(from: 0, to: data.count, by: 4) {
    if isRedLike(Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2])) {
      count += 1
    }
  }
  return count
}

private func glyphPixelCount(_ data: [UInt8], dark: Bool) -> Int {
  var count = 0
  for offset in stride(from: 0, to: data.count, by: 4) {
    let r = Int(data[offset])
    let g = Int(data[offset + 1])
    let b = Int(data[offset + 2])
    if dark ? (r > 180 && g > 180 && b > 180) : (r < 80 && g < 80 && b < 80) {
      count += 1
    }
  }
  return count
}

@Test(arguments: [false, true])
func ocrPreprocessingRemovesSpellingDotsOnDarkAndLightBackgrounds(dark: Bool) throws {
  let image = try makeRaster(background: dark ? darkBackground : lightBackground) { context in
    drawIdentifier(in: context, dark: dark)
    drawDots(
      in: context, startX: 100, y: 42,
      color: dark
        ? CGColor(red: 205 / 255, green: 118 / 255, blue: 114 / 255, alpha: 1)
        : CGColor(red: 220 / 255, green: 70 / 255, blue: 62 / 255, alpha: 1))
  }
  let before = try pixels(of: image)
  #expect(redPixelCount(before) > 50)
  let result = try OCRPreprocessing.imageForRecognition(image)
  #expect(result !== image)
  let after = try pixels(of: result)
  #expect(after != before)
  #expect(redPixelCount(after) == 0)
  #expect(glyphPixelCount(after, dark: dark) == glyphPixelCount(before, dark: dark))
  #expect(try pixels(of: image) == before)
}

@Test(arguments: [
  "plain", "solidRed", "redEllipsis", "redFourDots", "redText", "blueDots", "standaloneRedDots",
])
func ocrPreprocessingPreservesNormalTextAndUnrelatedMarkings(marking: String) throws {
  let image = try makeRaster(background: darkBackground) { context in
    switch marking {
    case "plain":
      drawIdentifier(in: context, dark: true)
    case "solidRed":
      drawIdentifier(in: context, dark: true)
      context.setFillColor(red: 1, green: 60 / 255, blue: 50 / 255, alpha: 1)
      context.fill(CGRect(x: 100, y: 42, width: 110, height: 3))
    case "redEllipsis":
      drawIdentifier(in: context, dark: true)
      drawText(
        "...", in: context, at: CGPoint(x: 120, y: 54),
        color: CGColor(red: 1, green: 60 / 255, blue: 50 / 255, alpha: 1))
    case "redFourDots":
      drawIdentifier(in: context, dark: true)
      drawText(
        "....", in: context, at: CGPoint(x: 120, y: 54),
        color: CGColor(red: 1, green: 60 / 255, blue: 50 / 255, alpha: 1))
    case "redText":
      drawText(
        "ERROR minimum", in: context, at: CGPoint(x: 20, y: 54),
        color: CGColor(red: 240 / 255, green: 70 / 255, blue: 60 / 255, alpha: 1))
    case "standaloneRedDots":
      drawDots(
        in: context, startX: 70, y: 42, color: CGColor(red: 0.83, green: 0.45, blue: 0.45, alpha: 1)
      )
    case "blueDots":
      drawIdentifier(in: context, dark: true)
      drawDots(
        in: context, startX: 100, y: 42,
        color: CGColor(red: 60 / 255, green: 110 / 255, blue: 240 / 255, alpha: 1))
    default:
      Issue.record("Unknown marking \(marking)")
    }
  }
  let before = try pixels(of: image)
  let result = try OCRPreprocessing.imageForRecognition(image)
  #expect(result === image)
  #expect(try pixels(of: result) == before)
}

@Test(arguments: ["orange", "purple", "textured"])
func ocrPreprocessingPreservesOtherColorsAndComplexBackgrounds(kind: String) throws {
  let image = try makeRaster(background: darkBackground) { context in
    if kind == "textured" {
      context.setFillColor(red: 0.55, green: 0.23, blue: 0.17, alpha: 1)
      for y in stride(from: 0, to: 120, by: 6) {
        for x in stride(from: 0, to: 560, by: 6) where (x / 6 + y / 6) % 2 == 0 {
          context.fill(CGRect(x: x, y: y, width: 6, height: 6))
        }
      }
    }
    drawIdentifier(in: context, dark: true)
    switch kind {
    case "orange":
      drawDots(
        in: context, startX: 100, y: 42,
        color: CGColor(red: 1, green: 149 / 255, blue: 0, alpha: 1))
    case "purple":
      drawDots(
        in: context, startX: 100, y: 42,
        color: CGColor(red: 180 / 255, green: 60 / 255, blue: 200 / 255, alpha: 1))
    case "textured":
      drawDots(
        in: context, startX: 100, y: 42,
        color: CGColor(red: 1, green: 60 / 255, blue: 50 / 255, alpha: 1))
    default:
      Issue.record("Unknown kind \(kind)")
    }
  }
  let before = try pixels(of: image)
  let result = try OCRPreprocessing.imageForRecognition(image)
  #expect(result === image)
  #expect(try pixels(of: result) == before)
}

@Test(arguments: [
  (2, 2, 4), (3, 3, 4), (4, 3, 6), (5, 5, 8), (6, 6, 10), (8, 8, 14),
])
func ocrPreprocessingHandlesCommonDotScales(width: Int, height: Int, pitch: Int) throws {
  let image = try makeRaster(background: darkBackground) { context in
    drawText(
      "cache42 preview", in: context, at: CGPoint(x: 40, y: 45 + height), color: lightBackground)
    drawDots(
      in: context, startX: 100, y: 42,
      color: CGColor(red: 205 / 255, green: 118 / 255, blue: 114 / 255, alpha: 1),
      width: width, height: height, pitch: pitch)
  }
  let before = try pixels(of: image)
  #expect(redPixelCount(before) > 30)
  let result = try OCRPreprocessing.imageForRecognition(image)
  #expect(result !== image)
  #expect(redPixelCount(try pixels(of: result)) == 0)
}

@Test(arguments: [100, 116])
func ocrPreprocessingKeepsGlyphStrokeBlendedWithSpellingDots(strokeX: Int) throws {
  let image = try makeRaster(background: darkBackground) { context in
    drawText("xyz", in: context, at: CGPoint(x: 108, y: 51), color: lightBackground)
    context.setFillColor(gray: 0.95, alpha: 1)
    context.fill(CGRect(x: strokeX, y: 30, width: 6, height: 30))
    for index in 0..<8 {
      context.setFillColor(red: 220 / 255, green: 60 / 255, blue: 50 / 255, alpha: 0.6)
      context.fill(CGRect(x: 100 + index * 8, y: 37, width: 5, height: 4))
    }
  }
  let before = try pixels(of: image)
  let brightBefore = stride(from: 0, to: before.count, by: 4).filter { offset in
    let r = Int(before[offset])
    let g = Int(before[offset + 1])
    let b = Int(before[offset + 2])
    return r + g + b > 350
  }.count
  let result = try OCRPreprocessing.imageForRecognition(image)
  #expect(result !== image)
  let after = try pixels(of: result)
  let brightAfter = stride(from: 0, to: after.count, by: 4).filter { offset in
    let r = Int(after[offset])
    let g = Int(after[offset + 1])
    let b = Int(after[offset + 2])
    return r + g + b > 350
  }.count
  #expect(brightAfter == brightBefore)
  #expect(redPixelCount(after) < redPixelCount(before))
}

@Test func cancellableRecognitionRejectsCancelledTaskBeforeVision() async throws {
  let image = try makeRaster(background: darkBackground) { context in
    drawIdentifier(in: context, dark: true)
  }
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await RecognizedLine.readCancellable(image)
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test(arguments: [true, false]) func ocrPreprocessingPreservesRedPunctuationBelowAHorizontalRule(
  withStems: Bool
) throws {
  let image = try makeRaster(background: lightBackground) { context in
    context.setFillColor(gray: 0.1, alpha: 1)
    context.fill(CGRect(x: 80, y: 55, width: 76, height: 2))
    let ink = CGColor(red: 0.88, green: 0.25, blue: 0.2, alpha: 1)
    drawDots(in: context, startX: 100, y: 42, color: ink, width: 3, pitch: 7, count: 5)
    if withStems {
      drawDots(in: context, startX: 100, y: 47, color: ink, width: 3, height: 7, pitch: 7, count: 5)
    }
  }
  let result = try OCRPreprocessing.imageForRecognition(image)
  #expect(try pixels(of: image) == pixels(of: result))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_QUICK_OCR"] == "1"))
func visionReadsSpellingMarkedIdentifiersWithoutChangingThePreview() async throws {
  let names = ["webgl2", "cache42", "vulkan12"]
  let font = CTFontCreateWithName("Menlo" as CFString, 30, nil)
  for dark in [false, true] {
    let image = try makeRaster(
      width: 720, height: 185, background: dark ? darkBackground : lightBackground
    ) { context in
      for (index, name) in names.enumerated() {
        let attributes: [NSAttributedString.Key: Any] = [
          NSAttributedString.Key(kCTFontAttributeName as String): font,
          NSAttributedString.Key(kCTForegroundColorAttributeName as String):
            dark ? lightBackground : darkBackground,
        ]
        let line = CTLineCreateWithAttributedString(
          NSAttributedString(string: "Check \(name) in the preview.", attributes: attributes))
        let baseline = CGFloat(140 - index * 52)
        context.textPosition = CGPoint(x: 20, y: baseline)
        CTLineDraw(line, context)
        let start = 20 + CTLineGetOffsetForStringIndex(line, 6, nil)
        let end = 20 + CTLineGetOffsetForStringIndex(line, 6 + name.utf16.count, nil)
        context.setFillColor(red: 0.86, green: 0.32, blue: 0.3, alpha: 1)
        for x in stride(from: start, to: end - 2, by: 6) {
          context.fillEllipse(in: CGRect(x: x, y: baseline - 4.5, width: 4.5, height: 4.5))
        }
      }
    }
    let scan = try await QuickInput.recognize(image: image)
    #expect(scan.image === image)
    for name in names { #expect(scan.text.contains(name)) }
    if let path = ProcessInfo.processInfo.environment["TA_OCR_HELPER"] {
      let retry = try await OCRRecovery.read(image, helper: URL(fileURLWithPath: path))
      for name in names { #expect(retry.contains { $0.0.contains(name) }) }
    }
  }
}

@Test func ocrPreprocessingKeepsDescendersOnTintedBackgrounds() throws {
  let background = CGColor(red: 13 / 255, green: 17 / 255, blue: 23 / 255, alpha: 1)
  let image = try makeRaster(width: 100, height: 60, background: background) { context in
    let font = CTFontCreateWithName("Menlo-Bold" as CFString, 20, nil)
    let letters = Array("pp1".utf16)
    var glyphs = [CGGlyph](repeating: 0, count: letters.count)
    CTFontGetGlyphsForCharacters(font, letters, &glyphs, letters.count)
    let positions = [CGPoint(x: 8, y: 22), CGPoint(x: 20, y: 22), CGPoint(x: 32, y: 22)]
    context.setFillColor(red: 242 / 255, green: 242 / 255, blue: 242 / 255, alpha: 1)
    CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, context)
    context.setFillColor(red: 219 / 255, green: 82 / 255, blue: 77 / 255, alpha: 0.6)
    for i in 0..<9 {
      context.fillEllipse(in: CGRect(x: 10 + 4 * i, y: 20, width: 2, height: 2))
    }
  }
  let before = try pixels(of: image)
  let after = try pixels(of: OCRPreprocessing.imageForRecognition(image))
  var crossings = 0
  for offset in stride(from: 0, to: before.count, by: 4) {
    let green = Int(before[offset + 1])
    guard green > 120, isRedLike(Int(before[offset]), green, Int(before[offset + 2])) else {
      continue
    }
    crossings += 1
    #expect(after[offset + 1] == before[offset + 1])
  }
  #expect(crossings > 0)
  #expect(redPixelCount(after) < redPixelCount(before))
}

private func makeCurvedDescenderFixture(word: String, dotY: CGFloat, marked: Bool) throws
  -> CGImage
{
  let width = 100
  let height = 60
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  context.setFillColor(red: 13 / 255, green: 17 / 255, blue: 23 / 255, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  let font = CTFontCreateWithName("Menlo-Bold" as CFString, 20, nil)
  let letters = Array(word.utf16)
  var glyphs = [CGGlyph](repeating: 0, count: letters.count)
  try #require(CTFontGetGlyphsForCharacters(font, letters, &glyphs, letters.count))
  let positions = letters.indices.map { CGPoint(x: 8 + 12 * CGFloat($0), y: 22) }
  context.setFillColor(red: 242 / 255, green: 242 / 255, blue: 242 / 255, alpha: 1)
  CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, context)
  if marked {
    context.setFillColor(red: 219 / 255, green: 82 / 255, blue: 77 / 255, alpha: 0.6)
    for index in 0..<(letters.count * 3) {
      context.fillEllipse(in: CGRect(x: 10 + 4 * CGFloat(index), y: dotY, width: 2, height: 2))
    }
  }
  return try #require(context.makeImage())
}

@Test(arguments: ["jpg", "jpeg", "png", "pgp"])
func ocrPreprocessingPreservesCurvedDescendersAtShiftedSpellingDots(word: String) throws {
  for dotY in [20, 19, 18, 17] {
    let reference = try pixels(
      of: try makeCurvedDescenderFixture(word: word, dotY: CGFloat(dotY), marked: false))
    let image = try makeCurvedDescenderFixture(word: word, dotY: CGFloat(dotY), marked: true)
    let before = try pixels(of: image)
    let result = try OCRPreprocessing.imageForRecognition(image)
    let after = try pixels(of: result)
    var crossings = 0
    var bareDotOffsets: [Int] = []
    for offset in stride(from: 0, to: before.count, by: 4) {
      let referenceRed = reference[offset]
      let referenceGreen = reference[offset + 1]
      let referenceBlue = reference[offset + 2]
      let marked =
        before[offset] != referenceRed || before[offset + 1] != referenceGreen
        || before[offset + 2] != referenceBlue
      guard marked else { continue }
      if referenceGreen > 120 {
        crossings += 1
        #expect(after[offset] == before[offset])
        #expect(after[offset + 1] == before[offset + 1])
        #expect(after[offset + 2] == before[offset + 2])
      } else if referenceRed == 13 && referenceGreen == 17 && referenceBlue == 23 {
        bareDotOffsets.append(offset)
      }
    }
    #expect(crossings > 0)
    #expect(!bareDotOffsets.isEmpty)
    if dotY <= 18 {
      #expect(result !== image)
      #expect(redPixelCount(after) < redPixelCount(before))
    }
    if result !== image {
      for offset in bareDotOffsets {
        #expect(after[offset] == reference[offset])
        #expect(after[offset + 1] == reference[offset + 1])
        #expect(after[offset + 2] == reference[offset + 2])
      }
    }
  }
}

private let curvedDescenderFixtureBase64 = """
  iVBORw0KGgoAAAANSUhEUgAAAGQAAAA8CAIAAAAfXYiZAAADSUlEQVR4nO3X+0tTYRgHcP8BiwpKLc3SWmY5MVmotFLUN
  LTMWykS9oN00TJGCRFEZXlLIbuYpqmJzXlLq18ys2Uhptu60Oymi0Cn6BTUv6Ann/FymDi2PPHael6+P5w9PufM98PZe97j5LxiDcXG
  OHH/D/6hEBZhERb3EBZhERb3EBZhERb3EBZhERb3EBZhERb3EBZhERb3EBZhERb3EBZhERb3WMM6kZldUFgMORCfnHE8q6m59aW6u/RW
  mSxIznr2H0zCnmMnT6WmpdfVK7tfv6muqRP2QDy9fQqKSjpfdEEu5+ZFx8ThWRcv5XInEAdLq9XNzo2REeOsYBiNxtDwKOy5V1WNRZPJ
  JOwZHx+XbJVij8TX/5NeL/zr1NQUO+ZOIDLW/NHVpbbAmj+uXM3HnvKKqoV6HBNL2dCYkJz6fXCQVfwDgyyw2tqfnFHkzMzMsFOgwWXd
  RnbTwS0JP9XrJTccGQvm7+bhBZVsxTk2yYSkFAusTVv8oPL+w0dmBx93Bu9mDcCEVxaicycQGUune4cVeWgkm2TWaYUQ68vXb9jT3NqGF
  VjL4WP43hh2ZyUdTsOeeqXKYbE6nndixVcayCZ5Nue8EKuvX4M9jU0tQqywiH3slLiEQ9gDj0uHxRodHV220gUqKWnpbJJHjmbYgrVrT
  wQ75Vp+Efbo9QMOiwUjPvH3CtWgamKVyOhYW7A8Nkimp6exMjRkgB+ycOFzTKzJyUnhXml4eGS1m6ctWBB4LM4uPLgTiI9lMfIKzD8o
  W7Bgk2Ew/PhfsJ51dA4MfMZj2EbcLitfvsoVe0pv3sE6vAlhpabWvHi3P37KLgWbeDirp6e3923f3fJK9atu7IGNPncCkbEqKu87z+2
  YIqJiXd297P0OWLbgfZC9Le6QhcATA6+s0eq4E/wVrD9OsDwMrwMLPLtDcVRV13InEA1rTPVwTKVErCypNNPP/G5s1zFg4XUQiB1PTJg
  uyOWsf+nHGla/RosTgzfhxWD5bA/oLy4crq9jWD8f1LQ8aguQhQj7l36sYXlJtsGDDLJ2vffivwm2tbB4wTuAu+dm7tMWH4tCWIRFWEst
  hEVYhMU9hEVYhMU9hEVYhMU9hEVYhMU9hGVHfgGKEyzxuYZaDgAAAABJRU5ErkJggg==
  """

@Test(.enabled(if: ProcessInfo.processInfo.environment["TA_QUICK_OCR"] == "1"))
func visionReadsShiftedSpellingDotsOverCurvedDescenders() async throws {
  let data = try #require(
    Data(base64Encoded: curvedDescenderFixtureBase64, options: .ignoreUnknownCharacters))
  let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  let scan = try await QuickInput.recognize(image: image)
  #expect(scan.image === image)
  #expect(scan.text.contains("png"))
  if let path = ProcessInfo.processInfo.environment["TA_OCR_HELPER"] {
    let retry = try await OCRRecovery.read(image, helper: URL(fileURLWithPath: path))
    #expect(retry.contains { $0.0.contains("png") })
  }
}
