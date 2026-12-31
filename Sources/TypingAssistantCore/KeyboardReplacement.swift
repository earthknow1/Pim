import AppKit

/// Keyboard output with the same source checks and Undo snapshots as direct AX replacement.
@MainActor public enum KeyboardReplacement {
  /// Holds the replacement event source on the main actor so nested restore closures can reuse it.
  @MainActor private final class KeyboardEvents {
    let source: CGEventSource
    init(source: CGEventSource) { self.source = source }
  }
  nonisolated public static let eventMarker: Int64 = 0x5459_5045
  /// Arrow keys Undo may post to reach the result: each one waits for a readback on the main
  /// actor, so text typed after a Replacement is in reach and a far click is not.
  static let longestCaretWalk = 64

  static func replace(
    _ snapshot: TextSnapshot, with text: String, caret: CaretTarget = .endOfResult,
    field: any TextAccess, evidence: ReplacementEvidence = .init(), forDictation: Bool = false,
    textStart: (any SelectableMarkers)? = nil, markerOnly: Bool = false,
    modifiers: @MainActor () -> CGEventFlags = {
      CGEventSource.flagsState(.combinedSessionState)
    },
    eventSource: @MainActor () -> CGEventSource? = { CGEventSource(stateID: .privateState) },
    checkKeyboard: @MainActor () -> Bool = { true },
    keyboardStays: @MainActor () -> Bool = { true },
    firstSelectionRead: (@MainActor () -> TextContext?)? = nil,
    mayBegin: @MainActor (NSRange) -> Bool = { _ in true }, post: @MainActor (CGEvent) -> Bool
  ) async -> WriteResult {
    let isAnswer =
      !forDictation && caret == .endOfResult && snapshot.layoutWrite == nil
      && !snapshot.bringsBackText
    let text = isAnswer ? withoutLeadingBreak(text) : text
    let accepts =
      forDictation
      ? text.utf16.count <= 32_768 && (!text.isEmpty || snapshot.range.length > 0)
      : Command.acceptsReplacement(text)
    guard accepts, let initialChunks = unicodeChunks(text),
      evidence.confirm(field.matches(snapshot)),
      !Task.isCancelled
    else { return .notStarted }
    let origin = snapshot.context.origin
    let originalSelection = snapshot.context.selection
    let tracker = snapshot.restoreSelection
    // A refused direct write changed nothing.
    tracker?.began = false
    if case .select(let range, _) = tracker?.step, range == snapshot.context.selection {
      // The source check above confirms AX cleanup even if its notification is still queued.
      tracker?.verifiedSource(snapshot.context)
    } else {
      tracker?.step = nil
    }
    let held: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    var modifierDelay = ReadbackDelay()
    var waited = false
    while !modifiers().intersection(held).isEmpty {
      guard !Task.isCancelled, evidence.mayPrepare else { return .notStarted }
      if !waited {
        // A duplicate can appear at the same offsets while the shortcut is held.
        let count = field.characterCount(in: origin)
        guard evidence.measure(count, replacing: snapshot, with: text) != nil
        else { return .sourceChanged }
        waited = true
      }
      if forDictation && !text.isEmpty {
        // The dictation shortcut itself may be a held Option or Control key.
        guard mayBegin(originalSelection), evidence.confirm(field.matches(snapshot)) else {
          return .notStarted
        }
        do { try await Task.sleep(for: .milliseconds(60)) } catch { return .notStarted }
      } else {
        guard ContinuousClock.now < deadline else { return .notStarted }
        do { try await modifierDelay.wait(until: deadline) } catch { return .notStarted }
      }
    }
    // A count timeout suppresses further AX reads, including any attempt to undo a selection.
    guard !Task.isCancelled, evidence.mayPrepare, let source = eventSource() else {
      return .notStarted
    }
    let keyboard = KeyboardEvents(source: source)
    let originalCount = field.characterCount(in: origin)
    guard var length = evidence.measure(originalCount, replacing: snapshot, with: text)
    else { return .sourceChanged }
    var placeholder =
      forDictation
      ? DictationPlaceholder(field: field, source: snapshot, text: text, count: originalCount)
      : nil
    var replacement = TextReplacement(snapshot, with: text)
    var temporary: TemporarySelection?
    func maySelect() -> Bool {
      !Task.isCancelled
        && evidence.permitsPreparation(
          forDictation: forDictation, mayBegin: { mayBegin(originalSelection) })
    }
    func abort() async -> WriteResult {
      if let temporary {
        func mayRestore() -> Bool {
          guard case .missedAXReply = temporary else { return true }
          return keyboardStays() && maySelect() && tracker?.mayRestore != false
            && snapshot.layoutWrite?.canContinue != false
        }
        await temporary.restore(
          original: snapshot, target: replacement.source, length: length, evidence: evidence,
          context: { field.context },
          read: { range, selected in
            field.read(range, in: origin) { current in
              if current == snapshot.context { return false }
              return evidence.confirm(current == selected && mayRestore())
            }
          },
          characterCount: { field.characterCount(in: origin) },
          mayRecover: mayRestore,
          select: { destination, selected in
            var interrupted = false
            let changed: @MainActor (TextContext?) -> Void = { current in
              interrupted = true
              _ = evidence.confirm(current == snapshot.context)
            }
            tracker?.step = .select(destination)
            if field.select(destination, from: selected, maySelect: mayRestore, onMismatch: changed)
            {
              return true
            }
            // An editor without AX selection support can still collapse Shift+Left
            // back to its anchor. Never send another selection or content key here.
            guard !interrupted, case .arrows = temporary, modifiers().intersection(held).isEmpty
            else {
              return false
            }
            tracker?.step = .select(selected.selection.endCaret)
            return key(
              124, source: keyboard.source, field: field, from: selected, recovering: true,
              onMismatch: changed, post: post
            ).sentDown
          })
      }
      return length.refusal
    }
    func alignToLeadingCluster() -> Bool {
      let source = replacement.source
      let window = field.textBeforeInsertionPoint { evidence.confirm($0 == source.context) }
      guard evidence.confirm(snapshot.allowsAlignment(window)) else { return false }
      guard let window else { return evidence.isCurrent }
      guard source.agreesWithInsertionWindow(window.snapshot) else { return false }
      if let prefix = source.leadingClusterPrefix(in: window), !prefix.isEmpty {
        replacement.updateSource(in: source.context, preserving: prefix)
      }
      return true
    }

    // Some editors report an exact AX Selection but skip a leading mark when typing over it.
    if snapshot.startsAtLeadingMark, !alignToLeadingCluster() { return .sourceChanged }
    let target = replacement.source
    // A word with a marker at its start needs no other way to find it, also at zero.
    let markers =
      !markerOnly && target.range.location == 0 && target.range.length > 0 ? textStart : nil
    guard evidence.confirm(field.matches(target)), !Task.isCancelled else { return .notStarted }
    if target.context.selection != target.range {
      guard maySelect(), evidence.mayWrite(ifKeyboardStays: checkKeyboard()) else {
        return .notStarted
      }
      let mayExpand = caret != .endOfResult || originalSelection == target.range.endCaret
      tracker?.step = .select(target.range, mayExpand: mayExpand)
      func ready() -> Bool {
        maySelect() && (!snapshot.isAutoCorrection || mayBegin(originalSelection))
      }
      let accepted: Bool
      if let markers {
        guard originalSelection == target.range.endCaret else { return .refused(.caretElsewhere) }
        // Never fall back to index zero or arrows if the marker setter is missing.
        guard
          WebLine.selectFromTextStart(
            target.range, in: markers,
            isCurrent: {
              ready() && evidence.mayWrite(ifKeyboardStays: checkKeyboard())
                && evidence.confirm(field.context == target.context) && evidence.mayPrepare
            })
        else { return evidence.mayPrepare ? .refused(.lineUnclear) : .notStarted }
        accepted = true
      } else {
        accepted = field.select(
          target.range, from: target.context, maySelect: ready,
          onMismatch: { _ in _ = evidence.confirm(false) })
      }
      if accepted {
        temporary = .pendingAX
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(100))
        var delay = ReadbackDelay()
        var firstRead = true
        while true {
          guard !Task.isCancelled else { return await abort() }
          let observed =
            if firstRead, let firstSelectionRead {
              firstSelectionRead()
            } else {
              field.context
            }
          if observed == nil {
            temporary = .missedAXReply
            evidence.missedSelection = true
            return await abort()
          }
          firstRead = false
          guard evidence.confirm(observed?.origin == origin), let observed else {
            return .notStarted
          }
          if observed != target.context {
            temporary = .ax(observed)
            guard
              observed.selection == target.range || mayExpand,
              let prefix = target.selectionPrefix(
                for: observed.selection,
                read: { range in
                  field.read(range, in: origin) { evidence.confirm($0 == observed) }
                })
            else {
              // A marker can land one letter off. The caret has to go back, or the next letter that
              // is typed replaces the rest of the word.
              guard markerOnly, evidence.mayPrepare,
                NSMaxRange(observed.selection) == NSMaxRange(target.range)
              else { return await abort() }
              tracker?.step = .select(originalSelection)
              _ = field.select(
                originalSelection, from: observed, maySelect: maySelect,
                onMismatch: { _ in _ = evidence.confirm(false) })
              // The page can refuse this too, or say yes and leave the letters selected. Only the
              // caret itself proves that it is back.
              let end = ContinuousClock.now.advanced(by: .milliseconds(100))
              var delay = ReadbackDelay()
              while field.context != target.context {
                guard ContinuousClock.now < end, (try? await delay.wait(until: end)) != nil else {
                  evidence.missedSelection = true
                  break
                }
              }
              return .refused(.lineBelow)
            }
            replacement.updateSource(in: observed, preserving: prefix)
            break
          }
          guard ContinuousClock.now < deadline else {
            if markerOnly || markers != nil {
              let result = await abort()
              if markerOnly { return evidence.mayPrepare ? .refused(.lineBelow) : result }
              return .refused(.lineUnclear)
            }
            // A busy page can still report the old caret while it queues the selection.
            // Put the caret behind that request only for the same untouched layout word.
            guard !snapshot.isAutoCorrection, let layout = snapshot.layoutWrite,
              originalSelection == target.range.endCaret, !evidence.submitted
            else { return await abort() }
            var queued = false
            if layout.canContinue, tracker?.mayRestore != false, maySelect(), let originalCount,
              field.matches(target), field.characterCount(ifMatching: observed) == originalCount,
              evidence.mayWrite(ifKeyboardStays: checkKeyboard())
            {
              tracker?.step = .select(originalSelection)
              queued = field.select(
                originalSelection, from: observed, maySelect: maySelect,
                onMismatch: { current in
                  _ = evidence.confirm(
                    current == TextContext(origin: origin, selection: target.range))
                })
            }
            if !queued { _ = await abort() }
            return evidence.mayPrepare ? .refused(.failed) : .sourceChanged
          }
          do { try await delay.wait(until: deadline) } catch { return await abort() }
        }
      } else if !evidence.mayPrepare || forDictation {
        return .notStarted
      } else if markerOnly {
        // Never fall back to arrows, which cross into the next line at a shared index.
        return .refused(.lineBelow)
      } else if caret != .endOfResult {
        // Undo may have to walk back from a later caret when the field refuses an AX Selection.
        guard
          let moved = await moveCaret(
            to: target, count: originalCount, field: field, source: source,
            tracker: tracker, mayPrepare: maySelect,
            canRecover: { modifiers().intersection(held).isEmpty }, post: post)
        else { return .notStarted }
        replacement.updateSource(in: moved)
        guard evidence.confirm(field.matches(replacement.source)) else { return .notStarted }
      } else {
        guard evidence.confirm(field.context == target.context) else { return .notStarted }
      }
    }
    if replacement.source.context.selection.length == 0 {
      // Shift+Left cannot split a Thai mark from its base. Reinsert the verified prefix unchanged.
      guard alignToLeadingCluster() else { return .sourceChanged }
    }

    let write = replacement.source
    let writeText = replacement.writeText
    guard let chunks = writeText == text ? initialChunks : unicodeChunks(writeText) else {
      return await abort()
    }
    var selection = write.context.selection
    guard selection == write.range || selection == write.range.endCaret else { return .notStarted }
    // A refusal may have invalidated the Auto window before the first Shift+Left.
    if selection != write.range, snapshot.isAutoCorrection {
      guard evidence.mayPrepare, mayBegin(originalSelection),
        evidence.confirm(field.context == write.context)
      else { return .notStarted }
    }
    // Editors can navigate CRLF and combining marks differently from Swift Character.
    // Even a refused key-up can leave the accepted key-down in flight.
    while selection != write.range {
      if temporary == nil, !evidence.mayWrite(ifKeyboardStays: checkKeyboard()) {
        return .notStarted
      }
      let before = TextContext(origin: origin, selection: selection)
      tracker?.step = .extend(from: selection, to: write.range)
      let step = key(
        123, flags: .maskShift, source: source, field: field, from: before,
        maySubmit: { evidence.mayPrepare }, post: post)
      guard evidence.confirm(step != .interrupted) else { return .notStarted }
      guard step.sentDown else { return await abort() }
      guard
        let after = await TemporarySelection.observe(
          from: before, until: .now.advanced(by: .milliseconds(500)), context: { field.context })
      else { return .sourceChanged }
      guard after != before else { return await abort() }
      guard after.selection.location < selection.location,
        NSMaxRange(after.selection) == NSMaxRange(write.range)
      else { return .sourceChanged }
      if after.selection.location < write.range.location {
        // A mark at the start of a word takes the line break or space in front of it along.
        let extra = NSRange(
          location: after.selection.location,
          length: write.range.location - after.selection.location)
        let text = field.read(extra, in: origin) { evidence.confirm($0 == after) }
        if let text, text.allSatisfy(\.isWhitespace) {
          temporary = .arrows(after)
          _ = await abort()
        }
        return .sourceChanged
      }
      selection = after.selection
      temporary = .arrows(after)
      guard step == .posted, !Task.isCancelled else { return await abort() }
    }
    let selected = TextContext(origin: origin, selection: write.range)
    guard evidence.confirmSelection(field.context, expecting: selected) else {
      return .notStarted
    }
    guard await field.keepsLine(selected) else {
      _ = await abort()
      return .refused(.lineBelow)
    }
    if let markers, !WebLine.startsInText(write.range, in: markers) {
      _ = await abort()
      return .refused(.lineUnclear)
    }
    // startsInText just proved both endpoints belong to one text run. Other temporary
    // selections still need the picture check, including a word selected by markers.
    if markers == nil, temporary != nil, let textStart, WebLine.startsWithoutText(in: textStart) {
      _ = await abort()
      return .refused(.lineUnclear)
    }
    // Voice can revoke a revision during the source checks. A tracked command must first
    // prove that the temporary selection, including any expanded cluster, is still its own.
    let allowed = !Task.isCancelled && (tracker != nil || mayBegin(selected.selection))
    guard length.stillMatches(field.characterCount(in: origin)), allowed
    else { return await abort() }
    let sourceText = field.read(write.range, in: origin) { evidence.confirm($0 == selected) }
    guard let sourceText else { return await abort() }
    guard
      evidence.confirm(matchesSourceText(sourceText, expected: write.text)),
      evidence.confirmSelection(field.context, expecting: selected)
    else { return .notStarted }
    tracker?.verifiedSource(selected)
    guard !Task.isCancelled, tracker == nil || (evidence.mayPrepare && mayBegin(selected.selection))
    else { return await abort() }

    let layout = snapshot.layoutWrite
    var expected = selected
    var expectedCount = originalCount
    if temporary == nil, !evidence.mayWrite(ifKeyboardStays: checkKeyboard()) {
      return .notStarted
    }
    func maySubmit() -> Bool {
      if evidence.submitted {
        if let expectedCount, field.characterCount(ifMatching: expected) != expectedCount {
          return false
        }
      } else if !length.stillMatches(field.characterCount(ifMatching: expected))
        || !evidence.mayPrepare
      {
        return false
      }
      guard layout?.canContinue != false else { return false }
      return !forDictation || mayBegin(expected.selection)
    }
    if writeText.isEmpty {
      guard forDictation, write.range.length > 0 else { return await abort() }
      switch key(51, source: source, field: field, from: selected, maySubmit: maySubmit, post: post)
      {
      case .interrupted: return .notStarted
      case .refused: return await abort()
      case .downOnly: return .unverified
      case .posted: break
      }
    }
    var offset = write.range.location
    var finalCount = length.expected
    for chunk in chunks {
      // A previous chunk's readback may have yielded to a focus or caret change.
      guard !Task.isCancelled,
        !evidence.submitted
          || ((!forDictation || mayBegin(expected.selection)) && field.context == expected)
      else { return evidence.submitted ? .unverified : await abort() }
      // The page can move the caret to the next line at the same index.
      if evidence.submitted, await !field.keepsLine(expected) { return .unverified }
      let range = NSRange(location: offset, length: chunk.utf16.count)
      tracker?.step = .write(range)
      let step = key(
        0, text: chunk, source: source, field: field, from: expected,
        onMismatch: { _ = evidence.confirmSelection($0, expecting: expected) },
        maySubmit: maySubmit,
        onDown: { layout?.submit(range, replacing: expected.selection) }, post: post)
      // A dispatch interruption on key-up cannot undo the accepted down.
      if step == .downOnly { return .unverified }
      guard evidence.confirm(step != .interrupted) else {
        return evidence.submitted ? .unverified : .notStarted
      }
      guard step == .posted else { return evidence.submitted ? .unverified : await abort() }
      evidence.submitted = true
      let remaining = NSMaxRange(replacement.resultRange) - NSMaxRange(range)
      guard
        let verified = await field.verifiedReplacement(
          origin: origin, range: range, text: chunk, caret: .endOfResult,
          expectedCharacterCount: finalCount.map { $0 - remaining }, source: snapshot,
          placeholder: placeholder)
      else { return .unverified }
      if markerOnly, await !field.keepsLine(verified.snapshot.context) { return .unverified }
      placeholder = nil
      expectedCount = verified.count
      finalCount = verified.count.map { $0 + remaining }
      expected = verified.snapshot.context
      offset = NSMaxRange(range)
    }
    // Undo verifies the text and restores its requested best-effort Selection where the field allows.
    return WriteResult(
      readback: await field.verifiedReplacement(
        origin: origin, range: replacement.resultRange, text: text,
        caret: caret, expectedCharacterCount: finalCount, source: snapshot,
        placeholder: placeholder)?.snapshot
    )
  }

  /// The line break in front of a selection has no grapheme to travel behind. Typed first, it
  /// costs a web page the start of the answer, and in a chat box it can send the message.
  static func withoutLeadingBreak(_ text: String) -> String {
    guard text.first?.isNewline == true else { return text }
    let answer = text.drop { $0.isNewline || $0 == "\t" }
    return answer.isEmpty ? text : String(answer)
  }

  // Unicode payloads keep whole grapheme clusters and never send a virtual Return or Tab.
  // Chrome and WebKit take a payload that starts with a line break as Return and drop the rest
  // of it, so a separator travels behind the grapheme before it.
  static func unicodeChunks(_ text: String) -> [String]? {
    var chunks: [String] = []
    var chunk = ""
    var index = text.startIndex
    func isSeparator(_ character: Character) -> Bool { character.isNewline || character == "\t" }
    while index < text.endIndex {
      let start = index
      let character = text[index]
      text.formIndex(after: &index)
      if isSeparator(character) {
        while index < text.endIndex && isSeparator(text[index]) {
          text.formIndex(after: &index)
        }
        let separators = text[start..<index]
        if !chunk.isEmpty, chunk.utf16.count + separators.utf16.count <= 16 {
          chunk += separators
        } else if let last = chunk.last, !isSeparator(last),
          String(last).utf16.count + separators.utf16.count <= 16,
          chunk.count == 1 || !chunk.dropLast().allSatisfy(isSeparator)
        {
          if chunk.count > 1 { chunks.append(String(chunk.dropLast())) }
          chunk = String(last) + separators
        } else if start == text.startIndex, index < text.endIndex,
          separators.utf16.count + String(text[index]).utf16.count <= 16
        {
          chunk = String(separators) + String(text[index])
          text.formIndex(after: &index)
        } else {
          return nil
        }
        continue
      }
      let unit = String(character)
      guard unit.utf16.count <= 16 else { return nil }
      if chunk.utf16.count + unit.utf16.count > 16 {
        chunks.append(chunk)
        chunk = ""
      }
      chunk += unit
    }
    if !chunk.isEmpty { chunks.append(chunk) }
    return chunks
  }

  /// Asks the field first, then walks with the arrow keys, reading the Insertion point after every
  /// key. A step that does not move as expected, or moves past the target, stops before typing.
  private static func moveCaret(
    to snapshot: TextSnapshot, count: Int?, field: any TextAccess, source: CGEventSource,
    tracker: RestoreSelection?, mayPrepare: @MainActor () -> Bool,
    canRecover: @MainActor () -> Bool, post: @MainActor (CGEvent) -> Bool
  ) async -> TextContext? {
    let initial = snapshot.context
    let target = NSMaxRange(snapshot.range)
    let wanted = NSRange(location: target, length: 0)
    guard field.context == initial, mayPrepare() else { return nil }
    if initial.selection == wanted { return initial }
    var current = initial
    var visited: [TextContext] = []
    var interrupted = false

    func stillOwnsCaret() -> Bool {
      field.context == current && count == field.characterCount(in: initial.origin)
        && field.read(snapshot.range, in: initial.origin, checking: { $0 == current }).map {
          matchesSourceText($0, expected: snapshot.text)
        } == true && field.context == current
    }
    func restore() async -> TextContext? {
      guard current != initial, stillOwnsCaret() else { return nil }
      let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
      tracker?.step = .select(initial.selection)
      if field.select(initial.selection, from: current, onMismatch: { _ in interrupted = true }) {
        _ = await TemporarySelection.observe(
          from: current, until: deadline, context: { field.context })
        return nil
      }
      guard !interrupted else { return nil }
      // Undo only observed steps. A different stop, focus or edit ends recovery.
      for previous in visited.reversed() {
        guard previous.selection.length == 0, ContinuousClock.now < deadline,
          stillOwnsCaret(), canRecover()
        else { break }
        let left = previous.selection.location < current.selection.location
        tracker?.step = .select(previous.selection)
        let step = key(
          left ? 123 : 124, source: source, field: field, from: current, recovering: true,
          post: post)
        guard step.sentDown,
          await TemporarySelection.observe(
            from: current, until: deadline, context: { field.context })
            == previous, step == .posted
        else { break }
        current = previous
      }
      return nil
    }
    tracker?.step = .select(wanted)
    if field.select(
      wanted, from: initial, maySelect: mayPrepare, onMismatch: { _ in interrupted = true })
    {
      guard
        let after = await TemporarySelection.observe(
          from: initial, until: .now.advanced(by: .milliseconds(500)), context: { field.context }),
        after.selection == wanted
      else { return nil }
      current = after
      if !mayPrepare() { return await restore() }
      return after
    }
    guard !interrupted, abs(initial.selection.location - target) <= longestCaretWalk else {
      return nil
    }
    while current.selection != wanted {
      let selection = current.selection
      let left = selection.length > 0 || selection.location > target
      tracker?.step = .walk(from: selection, to: target)
      let step = key(
        left ? 123 : 124, source: source, field: field, from: current, maySubmit: mayPrepare,
        post: post)
      if step == .interrupted { return nil }
      guard step.sentDown else { return await restore() }
      guard
        let after = await TemporarySelection.observe(
          from: current, until: .now.advanced(by: .milliseconds(500)), context: { field.context })
      else { return nil }
      if after == current { return await restore() }
      guard after.selection.length == 0 else { return nil }
      let location = after.selection.location
      if selection.length > 0 {
        guard location == selection.location else { return nil }
      } else {
        guard
          left
            ? (target..<selection.location).contains(location)
            : (selection.location + 1...target).contains(location)
        else { return nil }
      }
      visited.append(current)
      current = after
      guard step == .posted, mayPrepare() else { return await restore() }
    }
    return current
  }

  private enum KeyPost {
    case interrupted, refused, downOnly, posted
    var sentDown: Bool { self == .downOnly || self == .posted }
  }

  private static func key(
    _ code: CGKeyCode, flags: CGEventFlags = [], text: String? = nil, source: CGEventSource,
    field: any TextAccess, from expected: TextContext, recovering: Bool = false,
    onMismatch: @MainActor (TextContext?) -> Void = { _ in },
    maySubmit: @MainActor () -> Bool = { true }, onDown: @MainActor () -> Void = {},
    post: @MainActor (CGEvent) -> Bool
  ) -> KeyPost {
    guard let down = makeEvent(code, keyDown: true, source: source, flags: flags, text: text),
      let up = makeEvent(code, keyDown: false, source: source, flags: flags, text: text)
    else { return .refused }
    // Once another context is observed, do not reclaim the selection on a later read.
    guard field.matchesContext(expected, onMismatch: onMismatch) else { return .interrupted }
    guard recovering || (maySubmit() && !Task.isCancelled), post(down) else { return .refused }
    onDown()
    return post(up) ? .posted : .downOnly
  }

  /// The first text and the ⇧← that selects its source need the keyboard of the app. A key-up, a
  /// plain arrow and the rest of a text only finish what has begun, so nothing stops them here.
  static func mayPost(
    _ event: CGEvent, evidence: ReplacementEvidence, keyboardStays: @autoclosure () -> Bool
  ) -> Bool {
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    let isPlainArrow = (code == 123 || code == 124) && !event.flags.contains(.maskShift)
    guard event.type == .keyDown, !isPlainArrow, !evidence.submitted else { return true }
    return evidence.mayWrite(ifKeyboardStays: keyboardStays())
  }

  package static func makeEvent(
    _ code: CGKeyCode, keyDown: Bool, source: CGEventSource, flags: CGEventFlags = [],
    text: String? = nil
  ) -> CGEvent? {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: keyDown)
    else { return nil }
    event.flags = flags
    event.setIntegerValueField(.eventSourceUserData, value: eventMarker)
    if let text {
      let units = Array(text.utf16)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    }
    return event
  }
}
