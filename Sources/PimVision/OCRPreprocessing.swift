import CoreGraphics
import Foundation

private typealias Pixel = SIMD4<UInt8>

extension Pixel {
  fileprivate var redExcess: Int { Int(x) - Int(Swift.max(y, z)) }
  fileprivate var isSpellingRed: Bool {
    w == 255 && redExcess >= 35 && abs(Int(y) - Int(z)) <= 30
  }

  fileprivate func matchesInk(_ ink: Pixel, over background: Pixel) -> Bool {
    guard redExcess > 3, w == 255, abs(Int(y) - Int(z)) <= 32 else { return false }
    let base = Int(background.y)
    let expected = base + (Int(ink.y) - base) * redExcess / ink.redExcess
    return abs(Int(y) - expected) <= 14
  }
}

package enum OCRPreprocessing {
  package static func imageForRecognition(_ image: CGImage) throws -> CGImage {
    try Task.checkCancellation()
    guard image.colorSpace?.model != .monochrome else { return image }
    let width = image.width
    let height = image.height
    let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let data = context.data
    else { return image }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let pixels = data.bindMemory(to: Pixel.self, capacity: width * height)
    let raster = Raster(pixels: pixels, width: width, height: height)
    return try raster.removeUnderlines() ? context.makeImage() ?? image : image
  }

  private struct Raster {
    private static let maximumMarkerRows = 10
    let pixels: UnsafeMutablePointer<Pixel>
    let width: Int
    let height: Int

    subscript(x: Int, y: Int) -> Pixel { pixels[y * width + x] }

    func removeUnderlines() throws -> Bool {
      var changed = false
      var processedRuns: [(rows: ClosedRange<Int>, columns: Range<Int>)] = []
      for y in 0..<height {
        try Task.checkCancellation()
        processedRuns.removeAll { $0.rows.upperBound < y - Self.maximumMarkerRows }
        forEachDottedRun(in: y) { columns, pitch in
          guard let rows = markerRows(at: y, columns: columns, pitch: pitch),
            !processedRuns.contains(where: {
              $0.rows.overlaps(rows) && $0.columns.overlaps(columns)
            }),
            let (background, ink) = underlineColors(rows: rows, columns: columns, pitch: pitch)
          else { return }
          processedRuns.append((rows, columns))
          for row in (rows.lowerBound - 1)...(rows.upperBound + 1) {
            for x in max(0, columns.lowerBound - 1)..<min(width, columns.upperBound + 1)
            where self[x, row].matchesInk(ink, over: background) {
              pixels[row * width + x] = background
              changed = true
            }
          }
        }
      }
      return changed
    }

    func forEachDottedRun(in y: Int, visit: (Range<Int>, Int) -> Void) {
      var first = 0
      var previous = 0..<0
      var count = 0
      var pitch = 0
      func finish() {
        if count >= 4, previous.upperBound - first >= 12 {
          visit(first..<previous.upperBound, pitch)
        }
      }
      var x = 0
      while x < width {
        guard self[x, y].isSpellingRed else {
          x += 1
          continue
        }
        let start = x
        repeat { x += 1 } while x < width && self[x, y].isSpellingRed
        let step = start - previous.lowerBound
        let size = x - start
        if count > 0, (3...14).contains(step), size <= 10,
          start - previous.upperBound <= max(4, size), count == 1 || abs(step - pitch) <= 2
        {
          count += 1
          pitch = step
        } else {
          finish()
          first = start
          count = size <= 10 ? 1 : 0
        }
        previous = start..<x
      }
      finish()
    }

    func markerRows(at row: Int, columns: Range<Int>, pitch: Int) -> ClosedRange<Int>? {
      func marked(_ y: Int) -> Bool {
        var count = 0
        for x in columns where self[x, y].isSpellingRed {
          count += 1
          if count >= columns.count / 5 { return true }
        }
        return false
      }
      let limit = min(Self.maximumMarkerRows, pitch)
      var top = row
      var bottom = row
      while top > 0 && row - top < limit && marked(top - 1) { top -= 1 }
      while bottom + 1 < height && bottom - row < limit && marked(bottom + 1) { bottom += 1 }
      guard bottom - top + 1 < pitch, bottom - top < limit, top > 0, bottom + 1 < height else {
        return nil
      }
      return top...bottom
    }

    func underlineColors(rows: ClosedRange<Int>, columns: Range<Int>, pitch: Int)
      -> (background: Pixel, ink: Pixel)?
    {
      let below = rows.upperBound + 1
      let top = rows.lowerBound
      let samples = columns.map { self[$0, below] }.sorted { $0.y < $1.y }
      let background = samples[samples.count / 2]
      guard background.w == 255 && !background.isSpellingRed else { return nil }
      func nearBackground(_ pixel: Pixel) -> Bool {
        abs(Int(pixel.y) - Int(background.y)) < 28
          && abs(Int(pixel.x) - Int(background.x)) < 28
      }
      var plain = 0
      var strokes = 0
      var lighterStrokes = 0
      var darkerStrokes = 0
      var backgroundDots: [Pixel] = []
      let above = max(0, top - 2 * pitch)..<top
      var inkByRow = [Int](repeating: 0, count: above.count)
      for x in columns {
        let sample = self[x, below]
        if nearBackground(sample) {
          plain += 1
          if nearBackground(self[x, top - 1]) {
            for y in rows where self[x, y].isSpellingRed {
              backgroundDots.append(self[x, y])
            }
          }
        }
        var hasStroke = false
        for y in above {
          let pixel = self[x, y]
          if y < top - 1 && pixel.isSpellingRed { return nil }
          if abs(Int(pixel.y) - Int(background.y)) > 65 && abs(pixel.redExcess) <= 16 {
            hasStroke = true
            inkByRow[y - above.lowerBound] += 1
            if pixel.y > background.y {
              lighterStrokes += 1
            } else {
              darkerStrokes += 1
            }
          }
        }
        if hasStroke { strokes += 1 }
      }
      guard !backgroundDots.isEmpty, plain * 4 >= columns.count * 3,
        strokes * 8 >= columns.count,
        inkByRow.contains(where: { $0 > 0 && $0 < columns.count })
      else { return nil }

      // Glyph blending moves green toward the foreground, so the opposite extreme is the dot over bare background.
      let foregroundIsLighter = lighterStrokes >= darkerStrokes
      var ink = backgroundDots[0]
      for sample in backgroundDots.dropFirst() {
        let lhs = (Int(sample.y) - Int(background.y)) * ink.redExcess
        let rhs = (Int(ink.y) - Int(background.y)) * sample.redExcess
        let moreExtreme = foregroundIsLighter ? lhs < rhs : lhs > rhs
        if moreExtreme || (lhs == rhs && sample.redExcess > ink.redExcess) {
          ink = sample
        }
      }
      return (background, ink)
    }
  }
}
