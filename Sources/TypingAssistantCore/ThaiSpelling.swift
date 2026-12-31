import Foundation

enum ThaiSpelling {
  private struct Rule {
    let typed: String
    let replacement: String
    let units: [UInt16]
  }

  private static let rules: [UInt16: [Rule]] = {
    let bytes = LayoutDetection.resource("thai-spelling", extension: "tsv")
    guard let data = String(data: bytes, encoding: .utf8) else { return [:] }
    var index: [UInt16: [Rule]] = [:]
    for line in data.split(whereSeparator: \.isNewline) {
      let pair = line.split(separator: "\t")
      guard pair.count == 2, let first = pair[0].utf16.first else { continue }
      let rule = Rule(
        typed: String(pair[0]), replacement: String(pair[1]), units: Array(pair[0].utf16))
      index[first, default: []].append(rule)
    }
    return index.mapValues { $0.sorted { $0.units.count > $1.units.count } }
  }()

  static func mayMatch(_ units: ArraySlice<UInt16>, eligible: IndexSet) -> Bool {
    !eligible.isEmpty
      && units.indices.contains { eligible.contains($0) && rules[units[$0]] != nil }
  }

  static func matches(
    in text: SpellingText, eligible: IndexSet, exceptions: LayoutExceptions
  ) -> [SpellingMatch] {
    let (units, caret, edges) = (text.units, text.caret, text.edges)
    let allowed = eligible.subtracting(text.protected)
    var offset = text.start
    var result: [SpellingMatch] = []
    while offset < caret {
      guard edges.contains(offset), allowed.contains(offset),
        let rule = rules[units[offset]]?.first(where: { rule in
          let end = offset + rule.units.count
          return end <= caret && edges.contains(end)
            && units[offset..<end].elementsEqual(rule.units)
            && allowed.contains(integersIn: offset..<end)
        })
      else {
        offset += 1
        continue
      }
      let range = NSRange(location: offset, length: rule.units.count)
      if !exceptions.words.contains(rule.typed) {
        result.append(
          SpellingMatch(
            language: .thai, range: range, typed: rule.typed, replacement: rule.replacement))
      }
      offset = NSMaxRange(range)
    }
    return result
  }
}
