import AppKit
import NaturalLanguage
import Observation
import TypingAssistantCore

enum ComparisonMode: String, CaseIterable {
  case off, onDemand, always

  @MainActor var title: String {
    switch self {
    case .off: Localized("ปิด", "Off").s
    case .onDemand: Localized("แสดงเมื่อกดดู", "On demand").s
    case .always: Localized("แสดงเสมอ", "Always").s
    }
  }
}

/// Presentation only. Copy and Replace always use the plain model response.
@MainActor struct ResultComparison {
  /// Only the two views of the same answer share data. Dropping the answer releases both.
  @MainActor @Observable fileprivate final class Cache {
    let plain: NSAttributedString
    var comparison: (content: NSAttributedString, firstChange: NSRange?)?
    init(_ text: String) { plain = ResultComparison.prose(text) }
  }

  private let action: ShortcutAction
  private let original: String?
  private let answer: String
  private let cache: Cache
  private let review: Bool
  let isUnchanged: Bool
  private var expanded: Bool

  var content: NSAttributedString {
    expanded ? cache.comparison?.content ?? cache.plain : cache.plain
  }

  var firstChange: NSRange? {
    expanded ? cache.comparison?.firstChange : nil
  }

  var label: String? {
    guard original != nil, action != .check else { return nil }
    return (expanded ? "Hide " : "Show ") + (action == .translation ? "Original" : "Changes")
  }

  init(
    action: ShortcutAction, original: String?, answer: String, mode: ComparisonMode,
    target: TranslationLanguage? = nil, mistakes: [GrammarCheck.Mistake] = []
  ) {
    self.action = action
    review =
      action == .translation
      && original.map {
        TranslationReview.needsReview(source: $0, answer: answer, target: target)
      } == true
    isUnchanged =
      original == answer && (action == .check || (action == .rewrite && mode != .off))
    self.answer = answer
    if action == .check {
      // The reasons are the point of the command, so there is no view without them.
      self.original = original
      cache = Cache(answer)
      cache.comparison = Self.reasons(for: mistakes, in: original ?? answer, corrected: answer)
      expanded = true
      return
    }
    self.original = (mode == .off && !review) || isUnchanged ? nil : original
    cache = Cache(answer)
    expanded = mode == .always || review
    prepareImmediateContent()
  }

  func toggled() -> Self {
    var next = self
    next.expanded.toggle()
    next.prepareImmediateContent()
    return next
  }

  var preparationID: ObjectIdentifier? {
    expanded && original != nil && cache.comparison == nil ? ObjectIdentifier(cache) : nil
  }

  private func prepareImmediateContent() {
    guard expanded, let original, cache.comparison == nil else { return }
    if action == .rewrite {
      // Keep short edits instantaneous. The active view owns longer jobs and cancels
      // them on close, a second toggle, or a change of answer.
      guard original.utf16.count + answer.utf16.count <= 768 else { return }
      cache.comparison = Self.highlight(RewriteChanges.compare(original, answer))
    } else {
      let heading: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
        .foregroundColor: NSColor.labelColor,
      ]
      let body = NSMutableAttributedString()
      if review {
        body.append(
          NSAttributedString(
            string: "Compare with the original. An instruction or condition may have changed.\n\n",
            attributes: [
              .font: NSFont.systemFont(ofSize: 13, weight: .medium),
              .foregroundColor: NSColor.labelColor,
            ]))
      }
      // Pair only matching paragraph breaks. Different structures stay in two complete blocks.
      func paragraphs(_ text: String) -> [String] {
        text.split(separator: /\R\R/, omittingEmptySubsequences: false).map(String.init)
      }
      let sources = paragraphs(original)
      let translations = paragraphs(answer)
      let aligned =
        sources.count == translations.count
        && !sources.contains("") && !translations.contains("")
      let pairs = aligned ? Array(zip(sources, translations)) : [(original, answer)]
      for (index, pair) in pairs.enumerated() {
        if index > 0 { body.append(Self.prose("\n\n")) }
        body.append(NSAttributedString(string: "Original\n", attributes: heading))
        body.append(Self.prose(pair.0 + "\n\n"))
        body.append(NSAttributedString(string: "Translation\n", attributes: heading))
        body.append(Self.prose(pair.1))
      }
      Self.spaceLines(body)
      cache.comparison = (body, nil)
    }
  }

  func prepareChanges() async -> Bool {
    guard preparationID != nil, let original, !Task.isCancelled else { return false }
    let worker = Task.detached(priority: .userInitiated) { [answer] in
      RewriteChanges.compare(original, answer)
    }
    let changes = await withTaskCancellationHandler {
      await worker.value
    } onCancel: {
      worker.cancel()
    }
    guard !Task.isCancelled, cache.comparison == nil else { return false }
    cache.comparison = Self.highlight(changes)
    return true
  }

  /// The text with its marks, then each change with its reason. The card is English, the reasons
  /// follow the App language.
  private static func reasons(
    for mistakes: [GrammarCheck.Mistake], in source: String, corrected: String
  ) -> (NSAttributedString, NSRange?) {
    guard source != corrected else {
      return (prose("No mistakes found. Pim can miss some.\n\n" + corrected), nil)
    }
    let (text, first) = highlight(RewriteChanges.compare(source, corrected))
    let body = NSMutableAttributedString(attributedString: text)
    for mistake in mistakes {
      let change =
        mistake.wrong.isEmpty
        ? "+ " + mistake.right
        : mistake.right.isEmpty ? "− " + mistake.wrong : "\(mistake.wrong) → \(mistake.right)"
      let title = prose("\n\n" + change)
      title.addAttribute(
        .font, value: NSFont.systemFont(ofSize: 14, weight: .semibold),
        range: NSRange(location: 0, length: title.length))
      body.append(title)
      guard let kind = mistake.kind else { continue }
      let why = mistake.rule.map { ": " + $0.reason.s } ?? ""
      let reason = prose("\n" + kind.title.s + why)
      reason.addAttributes(
        [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor],
        range: NSRange(location: 0, length: reason.length))
      body.append(reason)
    }
    return (body, first)
  }

  private static func highlight(_ changes: RewriteChanges) -> (NSAttributedString, NSRange?) {
    let body = prose(changes.text)
    body.beginEditing()
    for edit in changes.edits {
      let color: NSColor = edit.removed ? .systemRed : .systemGreen
      body.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.16), range: edit.range)
      body.addAttribute(
        edit.removed ? .strikethroughStyle : .underlineStyle,
        value: NSUnderlineStyle.single.rawValue, range: edit.range)
    }
    body.endEditing()
    return (body, changes.edits.first?.range)
  }

  /// VoiceOver reads a struck-through word like any other word, so each mark also gets a name.
  static func namingChanges(_ spoken: NSAttributedString, from display: NSAttributedString)
    -> NSAttributedString
  {
    guard spoken.length == display.length else { return spoken }
    let named = NSMutableAttributedString(attributedString: spoken)
    let all = NSRange(location: 0, length: display.length)
    for (mark, name) in [
      (NSAttributedString.Key.strikethroughStyle, "Removed"), (.underlineStyle, "Added"),
    ] {
      display.enumerateAttribute(mark, in: all) { value, range, _ in
        guard value != nil else { return }
        named.addAttribute(
          .accessibilityAnnotationTextAttribute,
          value: [[NSAccessibility.AnnotationAttributeKey.label: name]], range: range)
      }
    }
    return named
  }

  private static func spaceLines(_ body: NSMutableAttributedString) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = AIResultWindow.resultLineSpacing
    body.addAttribute(
      .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: body.length))
  }

  static func prose(_ text: String) -> NSMutableAttributedString {
    let body = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: AIResultWindow.resultFont, .foregroundColor: NSColor.labelColor,
      ])
    spaceLines(body)
    return body
  }
}

/// Pure text and UTF-16 ranges can be prepared away from AppKit and the main actor.
private struct RewriteChanges: Sendable {
  var text = ""
  var edits: [(range: NSRange, removed: Bool)] = []
  private var length = 0

  private mutating func append(_ part: String) {
    text.append(part)
    length += part.utf16.count
  }

  private mutating func mark(_ part: String, removed: Bool) {
    edits.append((NSRange(location: length, length: part.utf16.count), removed))
    append(part)
  }

  private static func words(_ text: String) -> [String] {
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = text
    // NLTokenizer can return adjacent English and Thai words as one token.
    let scriptRuns = /\p{Thai}+|\P{Thai}+/
    var parts: [String] = []
    var start = text.startIndex
    tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
      if start < range.lowerBound { parts.append(String(text[start..<range.lowerBound])) }
      for part in text[range].matches(of: scriptRuns) {
        parts.append(String(part.output))
      }
      start = range.upperBound
      return !Task.isCancelled
    }
    if start < text.endIndex { parts.append(String(text[start...])) }
    return parts
  }

  static func compare(_ source: String, _ answer: String) -> Self {
    var body = Self()
    if source == answer {
      body.append(answer)
      return body
    }
    // Exclude unchanged edges before imposing a size limit. A long document
    // often has just one short edit. Keep token boundaries for Thai and emoji.
    func compare(_ old: ArraySlice<String>, _ new: ArraySlice<String>) {
      guard !Task.isCancelled else { return }
      let common = zip(old, new).prefix(while: ==).count
      if common > 0 { body.append(new.prefix(common).joined()) }
      let left = old.dropFirst(common)
      let right = new.dropFirst(common)
      let trailing = zip(left.reversed(), right.reversed()).prefix(while: ==).count
      let before = left.dropLast(trailing)
      let after = right.dropLast(trailing)
      defer {
        if trailing > 0 { body.append(right.suffix(trailing).joined()) }
      }
      if before.isEmpty || after.isEmpty {
        if !before.isEmpty { body.mark(before.joined(), removed: true) }
        if !after.isEmpty { body.mark(after.joined(), removed: false) }
        return
      }
      // Avoid quadratic work on a full rewrite. Align the split on a shared
      // phrase where possible so distant edits keep their unchanged middle.
      if before.count + after.count > 2048 {
        let split = before.startIndex + before.count / 2
        let phrase = before[split...].prefix(8)
        // Repeated text needs the occurrence nearest the corresponding position.
        // Using the first match can show an entire repeated section twice.
        let middle = after.startIndex + after.count / 2
        let pivot =
          after.indices.lazy.filter { after[$0...].starts(with: phrase) }
          .min { abs($0 - middle) < abs($1 - middle) } ?? middle
        if before.count > 1 && after.count > 1 {
          compare(before[..<split], after[..<pivot])
          compare(before[split...], after[pivot...])
        } else {
          body.mark(before.joined(), removed: true)
          body.append(" ")
          body.mark(after.joined(), removed: false)
        }
        return
      }
      appendDifference(Array(before), Array(after), to: &body)
    }
    compare(words(source)[...], words(answer)[...])
    return body
  }

  private static func appendDifference(
    _ before: [String], _ after: [String], to body: inout Self
  ) {
    var deletions = IndexSet()
    var additions = IndexSet()
    func recordChanges<Token: Equatable>(_ old: [Token], _ new: [Token]) {
      for change in new.difference(from: old) {
        switch change {
        case .remove(let offset, _, _): deletions.insert(offset)
        case .insert(let offset, _, _): additions.insert(offset)
        }
      }
    }

    // For a few scattered replacements the direct diff costs less than hashing every token.
    let directLimit = 8
    var mismatches = abs(before.count - after.count)
    for i in 0..<min(before.count, after.count) {
      if mismatches > directLimit { break }
      if before[i] != after[i] { mismatches += 1 }
    }
    if mismatches <= directLimit {
      recordChanges(before, after)
    } else {
      // Intern equal strings together so the quadratic diff only compares integers.
      var ids: [String: Int] = [:]
      func id(_ token: String) -> Int {
        if let existing = ids[token] { return existing }
        let next = ids.count
        ids[token] = next
        return next
      }
      let oldIDs = before.map(id)
      let oldIDCount = ids.count
      let newIDs = after.map(id)
      if newIDs.contains(where: { $0 < oldIDCount }) {
        recordChanges(oldIDs, newIDs)
      } else {
        deletions = IndexSet(integersIn: before.indices)
        additions = IndexSet(integersIn: after.indices)
      }
    }
    var i = 0
    var j = 0
    while i < before.count || j < after.count {
      let oldStart = i
      let newStart = j
      while deletions.contains(i) { i += 1 }
      while additions.contains(j) { j += 1 }
      if i > oldStart { body.mark(before[oldStart..<i].joined(), removed: true) }
      if i > oldStart && j > newStart { body.append(" ") }
      if j > newStart { body.mark(after[newStart..<j].joined(), removed: false) }
      guard j < after.count else { break }
      body.append(after[j])
      i += 1
      j += 1
    }
  }
}
