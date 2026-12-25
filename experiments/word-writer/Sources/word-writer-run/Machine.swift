import Foundation

enum Machine {
  static var model: String { text("hw.model") }

  /// GitHub's Macs are virtual ones. A real Mac belongs to somebody.
  static var isForTests: Bool { model.hasPrefix("VirtualMac") }

  private static func text(_ name: String) -> String {
    var size = 0
    sysctlbyname(name, nil, &size, nil, 0)
    var bytes = [UInt8](repeating: 0, count: size)
    sysctlbyname(name, &bytes, &size, nil, 0)
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
  }

  /// Ends the program although the main thread hangs. What was measured until then is printed.
  static func stop(after limit: DispatchTimeInterval, _ report: Report) {
    DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
      print("The time is up.")
      report.finish()
      exit(1)
    }
  }

  /// Milliseconds since the Mac started.
  static var tick: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
}

func pause(_ milliseconds: Double) async {
  try? await Task.sleep(for: .microseconds(Int(milliseconds * 1000)))
}

/// Asks again until the answer is yes.
@MainActor func waitUntil(_ milliseconds: Double, _ isTrue: () -> Bool) async -> Bool {
  let end = Machine.tick + milliseconds
  while !isTrue() {
    if Machine.tick > end { return false }
    await pause(5)
  }
  return true
}
