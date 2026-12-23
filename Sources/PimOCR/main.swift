import Foundation
import ImageIO
import PimVision

// One request, no screen access. A fresh process avoids reusing a failed Vision runtime.
alarm(180)
do {
  var data = Data()
  while let part = try FileHandle.standardInput.read(upToCount: 65536), !part.isEmpty {
    data.append(part)
    guard data.count <= 128 * 1024 * 1024 else { exit(2) }
  }
  guard let source = CGImageSourceCreateWithData(data as CFData, nil),
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
    let width = properties[kCGImagePropertyPixelWidth] as? Int,
    let height = properties[kCGImagePropertyPixelHeight] as? Int,
    (1...4096).contains(width), (1...4096).contains(height),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
  else { exit(2) }
  let lines = try RecognizedLine.read(image)
  try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(lines))
} catch {
  exit(1)
}
