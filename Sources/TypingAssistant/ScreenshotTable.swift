import AppKit

/// Vision can read an entire column before moving to the next one. Use the boxes
/// only while the crop is in memory. Tabs carry cell boundaries into Edit Input.
enum ScreenshotTable {
  typealias Line = (text: String, box: CGRect)

  private static let rightToLeft = try? NSRegularExpression(
    pattern: #"[\p{bc=R}\p{bc=AL}\p{bc=RLE}\p{bc=RLO}\p{bc=RLI}]"#)

  static func text(_ lines: [Line]) -> String? {
    guard lines.count >= 4,
      lines.allSatisfy({
        !$0.box.isEmpty && !$0.text.isEmpty
          && !$0.text.contains(where: { $0.isNewline || $0 == "\t" })
      })
    else { return nil }
    let ordered = lines.sorted { $0.box.midY > $1.box.midY }
    let rows = bands(ordered)
    guard let first = rows.first, rows.count >= 2 else { return nil }

    // Reuse the patterns across cells. Only rectangular grids need prices and units.
    let value = /[+-]?\d+(?:[.,:]\d+)*%?/
    lazy var price = /[+-]?\p{Sc}[ \xA0\u{202F}\u{2009}]?\d\S*/
    lazy var amount =
      #/
      [+-]?\d+(?:[.,:]\d+)*
      (?:[\x20\xA0\u{202F}\u{2009}]?\p{Sc}|\x20?(?:[A-Z]{2,3}|[a-z]{2,3}|\p{Thai}{1,8}))
      /#
    func isValue(_ line: Line) -> Bool {
      line.text.wholeMatch(of: value) != nil
    }
    func isQuantity(_ line: Line) -> Bool {
      line.text.wholeMatch(of: price) != nil || line.text.wholeMatch(of: amount) != nil
    }

    // Plain rectangular grids must agree on the columns in every row. Avoid
    // interleaving two unrelated columns of wrapped article text.
    if first.count >= 2,
      rows.allSatisfy({ row in
        row.count == first.count
          && zip(first, row).allSatisfy { anchor, cell in
            let tolerance = max(anchor.box.width, cell.box.width) * 0.3
            return cell.text.count <= 48
              && min(
                abs(anchor.box.minX - cell.box.minX), abs(anchor.box.midX - cell.box.midX),
                abs(anchor.box.maxX - cell.box.maxX)) < tolerance
          }
      }),
      lines.contains(where: { isValue($0) || isQuantity($0) })
        || (rows.count >= 3 && lines.allSatisfy({ $0.text.count <= 24 }))
    {
      return render(rows.map { $0.map(\.text) })
    }

    // Multi-line headers and row labels need the repeated numeric bands as anchors.
    // Require at least two rows of the same width. Ambiguous layouts keep the normal OCR order.
    let values = bands(ordered.filter(isValue))
    guard let width = values.map(\.count).max(), width >= 2 else {
      return wrappedHeader(ordered)
    }
    let data = values.filter { $0.count == width }
    guard data.count >= 2 else { return wrappedHeader(ordered) }
    guard data.count * (width + 1) <= lines.count else { return nil }
    let centers = data[0].map { $0.box.midX }
    let spacing = zip(centers, centers.dropFirst()).map { $1 - $0 }.min()!
    guard spacing > 0,
      data.allSatisfy({ row in
        zip(centers, row).allSatisfy { abs($0 - $1.box.midX) < spacing * 0.25 }
      })
    else { return nil }
    let heights = data.map { $0[0].box.midY }
    let top = heights[0] + (heights[0] - heights[1]) * 0.6
    let left = centers[0] - spacing * 0.5
    var grid = Array(repeating: Array(repeating: "", count: width + 1), count: data.count + 1)
    // Preserve the previous OCR order for mixed directions or an unavailable direction check.
    let fragments: [Line]
    if let rightToLeft,
      !ordered.contains(where: {
        rightToLeft.firstMatch(
          in: $0.text, range: NSRange(location: 0, length: $0.text.utf16.count)) != nil
      })
    {
      fragments = Array(rows.joined())
    } else {
      fragments = ordered
    }
    for line in fragments {
      let row = line.box.midY > top ? 0 : nearest(heights, line.box.midY) + 1
      let col = line.box.midX < left ? 0 : nearest(centers, line.box.midX) + 1
      if row > 0 && col > 0 {
        guard grid[row][col].isEmpty, line.box == data[row - 1][col - 1].box else { return nil }
      }
      if !grid[row][col].isEmpty { grid[row][col] += " " }
      grid[row][col] += line.text
    }
    if grid[0].allSatisfy(\.isEmpty) { grid.removeFirst() }
    guard grid.allSatisfy({ !$0.contains("") }) else { return nil }
    return render(grid)
  }

  // A crop can end above the first score. Join vertically stacked versions only
  // when several short headings share distinct, non-overlapping column centers.
  private static func wrappedHeader(_ lines: [Line]) -> String? {
    let currency = /\p{Sc}/
    guard lines.count <= 64, lines.allSatisfy({ $0.text.count <= 24 }),
      !lines.contains(where: { $0.text.contains(currency) })
    else { return nil }
    var columns = [[Line]]()
    for line in lines.sorted(by: { $0.box.midX < $1.box.midX }) {
      if let anchor = columns.last?.first,
        line.box.midX - anchor.box.midX < min(anchor.box.width, line.box.width) * 0.25
      {
        columns[columns.count - 1].append(line)
      } else {
        columns.append([line])
      }
    }
    guard columns.count >= 3, columns.allSatisfy({ $0.count <= 4 }),
      columns.count(where: { $0.count >= 2 && $0.contains { $0.text.contains(where: \.isNumber) } })
        >= 2,
      zip(columns, columns.dropFirst()).allSatisfy({ left, right in
        left.map(\.box.maxX).max()! < right.map(\.box.minX).min()!
      })
    else { return nil }
    // Two full rows under a shorter one are a table with an empty corner, not a header.
    let rows = bands(lines)
    guard rows[0].count == columns.count || rows.count(where: { $0.count == columns.count }) < 2
    else { return nil }
    return render([
      columns.map { column in
        column.sorted { $0.box.midY > $1.box.midY }.map(\.text).joined(separator: " ")
      }
    ])
  }

  private static func bands(_ ordered: [Line]) -> [[Line]] {
    var bands = [[Line]]()
    for line in ordered {
      if let first = bands.last?.first,
        abs(first.box.midY - line.box.midY) < min(first.box.height, line.box.height) * 0.6
      {
        bands[bands.count - 1].append(line)
      } else {
        bands.append([line])
      }
    }
    return bands.map { $0.sorted { $0.box.minX < $1.box.minX } }
  }

  private static func nearest(_ positions: [CGFloat], _ point: CGFloat) -> Int {
    positions.indices.min { abs(positions[$0] - point) < abs(positions[$1] - point) }!
  }

  private static func render(_ rows: [[String]]) -> String {
    rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
  }

  /// Use the same stops for the original and translation without padding the copied text.
  @MainActor static func presentation(_ body: NSAttributedString)
    -> (content: NSAttributedString, width: CGFloat)?
  {
    guard body.string.contains("\t") else { return nil }
    let rows = body.string.split(separator: "\n").filter { $0.contains("\t") }
    guard let first = rows.first else { return nil }
    let count = first.count(where: { $0 == "\t" }) + 1
    var widths = Array(repeating: CGFloat.zero, count: count)
    for row in rows {
      let cells = row.split(separator: "\t", omittingEmptySubsequences: false)
      guard cells.count == count else { return nil }
      for (index, cell) in cells.enumerated() {
        let size = (String(cell) as NSString).size(withAttributes: [
          .font: AIResultWindow.resultFont
        ])
        widths[index] = max(widths[index], ceil(size.width))
      }
    }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = AIResultWindow.resultLineSpacing
    var offset: CGFloat = 0
    paragraph.tabStops = widths.dropLast().map { width in
      offset += width + 20
      return NSTextTab(textAlignment: .left, location: offset)
    }
    let content = NSMutableAttributedString(attributedString: body)
    content.addAttribute(
      .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: body.length))
    return (content, offset + widths[count - 1] + 4)
  }
}
