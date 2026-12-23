import Foundation

func makeTemporaryDirectory() throws -> URL {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  return root
}
