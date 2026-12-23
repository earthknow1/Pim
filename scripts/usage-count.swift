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
let counts = defaults.dictionary(forKey: "usageCounts") as? [String: Int] ?? [:]
print("Usage count since \(defaults.string(forKey: "usageCountsSince") ?? "never")")
guard !counts.isEmpty else {
  print("No commands counted yet.")
  exit(0)
}
struct Row {
  let cells: [String]
  let count: Int
}
var rows: [Row] = []
for (key, value) in counts {
  let parts = key.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
  if parts.count == 4 { rows.append(Row(cells: parts + [String(value)], count: value)) }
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
// Create Prompt: every finished run is an invocation; Apply replaced text, Cancel closed the
// preview, anything else failed.
var invoked = 0
var applied = 0
var cancelled = 0
for row in rows where row.cells[0] == "createPrompt" {
  invoked += row.count
  if row.cells[3] == "replaced" { applied += row.count }
  if row.cells[3] == "cancelled" { cancelled += row.count }
}
let failed = invoked - applied - cancelled
print(
  "\nCreate Prompt: \(invoked) invoked, \(applied) applied, \(cancelled) cancelled, \(failed) failed"
)
