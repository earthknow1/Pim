import Foundation

/// Every try as one line of JSON, so that somebody else can count again, and a table of answers.
final class Report: @unchecked Sendable {
  private let part: String
  private let lock = NSLock()
  private var rows: [String] = []
  private var finished = false
  /// False after any answer that is not the wanted one. A finished job is not a passed one.
  private(set) var isGood = true

  init(_ part: String) { self.part = part }

  func attempt(_ kind: String, _ values: [String: Any]) {
    var line = values
    line["kind"] = kind
    let data = try? JSONSerialization.data(
      withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes])
    print("TRY \(data.map { String(decoding: $0, as: UTF8.self) } ?? "\(line)")")
  }

  func row(_ question: String, _ answer: String, _ numbers: String, good: Bool = true) {
    let row = "| \(question) | \(answer) | \(numbers.replacingOccurrences(of: "\n", with: "⏎")) |"
    print("ROW \(row)")
    lock.withLock {
      rows.append(row)
      isGood = isGood && good
    }
  }

  func finish() {
    let table: String? = lock.withLock {
      guard !finished else { return nil }
      finished = true
      return (["## \(part)", "", "| Question | Answer | Numbers |", "|---|---|---|"] + rows)
        .joined(separator: "\n") + "\n"
    }
    guard let table, let path = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"],
      let file = FileHandle(forWritingAtPath: path)
    else { return }
    file.seekToEndOfFile()
    file.write(Data(table.utf8))
  }
}

func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }

/// Median, 95 and 99 of 100, and the largest.
func spread(_ values: [Double]) -> String {
  guard !values.isEmpty else { return "none measured" }
  let sorted = values.sorted()
  func at(_ share: Double) -> Double {
    rounded(sorted[min(sorted.count - 1, Int((Double(sorted.count) * share).rounded(.up)) - 1)])
  }
  return "median \(at(0.5)), p95 \(at(0.95)), p99 \(at(0.99)), max \(at(1)) ms of \(sorted.count)"
}
