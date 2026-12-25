import AppKit
import ApplicationServices

@testable import TypingAssistantCore

/// What the rule of Pim answers here, with every question that it asks the browser. Only for the
/// record: the judge never reads it.
@MainActor enum Rule {
  static func field(forDictation: Bool, everyLine: Bool) -> AccessibilityText {
    AccessibilityText(forDictation: forDictation, fixesEveryWebLine: everyLine)
  }

  static func ask(about act: String, pid: pid_t) async -> Any {
    guard ["fix", "undo", "rewrite", "dictate"].contains(act) else { return NSNull() }
    let field = AccessibilityText()
    await field.warmFocusAsync()
    guard let context = field.context, let element = FocusedElement.of(pid: pid)
    else { return "no field" }
    let caret = NSMaxRange(context.selection)
    let range =
      context.selection.length > 0 || act == "dictate"
      ? context.selection : NSRange(location: max(0, caret - 6), length: min(6, caret))
    let text = field.read(range, in: context.origin, checking: { _ in true }) ?? ""
    let snapshot = TextSnapshot(context: context, range: range, text: text)
    let result = act == "dictate" ? "" : "word"
    let started = ContinuousClock.now
    let answer = field.writer(for: snapshot, with: result, in: element)
    let took = started.duration(to: .now)
    let asked = Asked(element)
    let again = WebLine.writer(
      for: range, with: result, replacing: text, selection: context.selection,
      count: field.characterCount(in: context.origin), in: asked, within: .seconds(5))
    return [
      "answer": "\(answer)", "again": "\(again)",
      "ms": Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15,
      "asked": asked.count, "questions": asked.log, "markers": asked.markerNames,
      "elements": asked.elementNames, "same": asked.equalElements(),
    ] as [String: Any]
  }
}

/// Passes each question on to the browser and writes it down with its answer.
@MainActor private final class Asked: TextMarkers {
  typealias Marker = AXTextMarker
  typealias Element = AXUIElement

  private let field: AXUIElement
  private(set) var log: [String] = []
  private(set) var count = 0
  private var markers: [AXTextMarker] = []
  private var elements: [AXUIElement] = []

  init(_ field: AXUIElement) { self.field = field }

  private func name(_ marker: AXTextMarker?) -> String {
    guard let marker else { return "nil" }
    if let known = markers.firstIndex(where: { CFEqual($0, marker) }) { return "m\(known)" }
    markers.append(marker)
    return "m\(markers.count - 1)"
  }

  private func name(_ element: AXUIElement?) -> String {
    guard let element else { return "nil" }
    if element == field { return "field" }
    if let known = elements.firstIndex(of: element) { return "e\(known)" }
    elements.append(element)
    return "e\(elements.count - 1)"
  }

  private func note<Answer>(_ question: String, _ answer: Answer?, _ text: (Answer) -> String)
    -> Answer?
  {
    count += 1
    // A long note asks hundreds of them.
    if log.count < 80 { log.append("\(question) = \(answer.map(text) ?? "nil")") }
    return answer
  }

  /// How many characters of the field are in front of each marker, and what it is set in.
  var markerNames: [String] {
    let start = field.bounds(of: field)?.start
    return markers.prefix(40).map { marker in
      let offset = start.flatMap { field.length(from: $0, to: marker) }
      return "\(offset.map(String.init) ?? "?") in \(name(field.element(at: marker)))"
    }
  }

  var elementNames: [String] {
    elements.prefix(40).map { element in
      let role = element.attribute(kAXRoleAttribute).value as? String ?? "?"
      return "\(role) in \(name(field.parent(of: element)))"
    }
  }

  /// Whether two answers about one place are the same element, and the way up ends at the field.
  func equalElements() -> [String: Any] {
    guard let caret = field.selectedMarkers?.end, let first = field.element(at: caret),
      let second = field.element(at: caret)
    else { return ["answer": false] }
    var (element, steps) = (first, 0)
    while element != field, steps < 64, let parent = field.parent(of: element) {
      (element, steps) = (parent, steps + 1)
    }
    return [
      "answer": true, "equal": first == second, "reachesField": element == field, "up": steps,
    ]
  }

  var selectedMarkers: (start: AXTextMarker, end: AXTextMarker)? {
    note("selected", field.selectedMarkers) { "\(name($0.start)) to \(name($0.end))" }
  }
  var hasElements: Bool? { note("hasElements", field.hasElements) { "\($0)" } }
  func paragraphStart(at marker: AXTextMarker) -> AXTextMarker? {
    note("paragraphStart(\(name(marker)))", field.paragraphStart(at: marker), name)
  }
  func previousParagraphStart(before marker: AXTextMarker) -> AXTextMarker? {
    note(
      "previousParagraphStart(\(name(marker)))", field.previousParagraphStart(before: marker), name)
  }
  func marker(before marker: AXTextMarker) -> AXTextMarker? {
    note("before(\(name(marker)))", field.marker(before: marker), name)
  }
  func marker(after marker: AXTextMarker) -> AXTextMarker? {
    note("after(\(name(marker)))", field.marker(after: marker), name)
  }
  func length(from start: AXTextMarker, to end: AXTextMarker) -> Int? {
    note("length(\(name(start)), \(name(end)))", field.length(from: start, to: end)) { "\($0)" }
  }
  var ownElement: AXUIElement { field }
  func element(at marker: AXTextMarker) -> AXUIElement? {
    note("element(\(name(marker)))", field.element(at: marker), name)
  }
  func parent(of element: AXUIElement) -> AXUIElement? {
    note("parent(\(name(element)))", field.parent(of: element), name)
  }
  func children(of element: AXUIElement) -> (count: Int, last: AXUIElement?)? {
    note("children(\(name(element)))", field.children(of: element)) {
      "\($0.count), last \(name($0.last))"
    }
  }
  func bounds(of element: AXUIElement) -> (start: AXTextMarker, end: AXTextMarker)? {
    note("bounds(\(name(element)))", field.bounds(of: element)) {
      "\(name($0.start)) to \(name($0.end))"
    }
  }
  func isListMark(_ element: AXUIElement) -> Bool? {
    note("isListMark(\(name(element)))", field.isListMark(element)) { "\($0)" }
  }
}
