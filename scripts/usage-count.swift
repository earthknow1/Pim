// Prints or resets the Usage count of Pim. Counts are whole numbers per command,
// write method, app and result; they hold no text.
//
//   swift scripts/usage-count.swift          print the table
//   swift scripts/usage-count.swift --reset  clear the counts and the start date only
import Foundation

let domain = "dev.earthknow.TypingAssistant"
guard let defaults = UserDefaults(suiteName: domain) else {
  FileHandle.standardError.write(Data("Cannot open \(domain)\n".utf8))
  exit(1)
}
if CommandLine.arguments.dropFirst().first == "--reset" {
  defaults.removeObject(forKey: "usageCounts")
  defaults.removeObject(forKey: "usageCountsSince")
  print("Usage count cleared. Other preferences are untouched.")
  exit(0)
}
let counts = defaults.dictionary(forKey: "usageCounts") ?? [:]
print("Usage count since \(defaults.string(forKey: "usageCountsSince") ?? "never")")
struct Row {
  let cells: [String]
  let count: Int
}
var rows: [Row] = []
for (key, value) in counts {
  let parts = key.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
  guard parts.count == 4, let count = value as? Int, count > 0 else { continue }
  rows.append(Row(cells: parts + [String(count)], count: count))
}
guard !rows.isEmpty else {
  print("No commands counted yet.")
  exit(0)
}
rows.sort { $0.cells.joined(separator: "|") < $1.cells.joined(separator: "|") }
let header = ["command", "method", "app", "result", "count"]
var widths = header.map(\.count)
for row in rows {
  for (column, cell) in row.cells.enumerated() { widths[column] = max(widths[column], cell.count) }
}
for cells in [header] + rows.map(\.cells) {
  var line = ""
  for (column, cell) in cells.enumerated() {
    line += cell.padding(toLength: widths[column] + 2, withPad: " ", startingAt: 0)
  }
  print(line)
}
// Cap each total independently so a saturated invocation count cannot hide failures.
func addCount(_ count: Int, to total: inout Int) {
  let (sum, overflow) = total.addingReportingOverflow(count)
  total = overflow ? Int.max : sum
}
var invoked = 0
var applied = 0
var cancelled = 0
var failed = 0
for row in rows where row.cells[0] == "createPrompt" {
  addCount(row.count, to: &invoked)
  switch row.cells[3] {
  case "replaced": addCount(row.count, to: &applied)
  case "cancelled": addCount(row.count, to: &cancelled)
  default: addCount(row.count, to: &failed)
  }
}
print(
  "\nCreate Prompt: \(invoked) invoked, \(applied) applied, \(cancelled) cancelled, \(failed) failed"
)
