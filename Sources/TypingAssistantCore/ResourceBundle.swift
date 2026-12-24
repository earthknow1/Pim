import Foundation

private final class CoreCode {}

extension LayoutDetection {
  /// SwiftPM's generated accessor can compile the build folder's path into the app, so look
  /// beside the code instead: in the app, the build folder or next to the test bundle.
  nonisolated static let resourceBundle: Bundle = {
    let code = Bundle(for: CoreCode.self)
    let folders = [
      Bundle.main.resourceURL, code.resourceURL, code.bundleURL.deletingLastPathComponent(),
    ]
    for case let folder? in folders {
      let url = folder.appendingPathComponent("TypingAssistant_TypingAssistantCore.bundle")
      if let bundle = Bundle(url: url) { return bundle }
    }
    fatalError("TypingAssistant_TypingAssistantCore.bundle is missing")
  }()
}
