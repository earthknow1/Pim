import AppKit

@MainActor final class CaptureText {
  enum Status: Equatable {
    case reading, copied, noText, readFailed, permissionDenied, busy, changed, copyFailed

    var kind: NoticeKind { self == .copied ? .done : .problem }
  }

  private let board: NSPasteboard
  private let publish: @MainActor (NSPasteboard, NSPasteboardItem) -> Bool
  private let recognize: @Sendable (CGImage) async throws -> String
  private var pending: (trace: CommandTrace, task: Task<Void, Never>)?
  private var dismissal: Task<Void, Never>?
  var canCopy: () -> Bool = { false }
  var allowsCommit: (UUID) -> Bool = { _ in true }
  var clipboardBusy: () -> Bool = { false }
  var onChange: () -> Void = {}
  private(set) var status: Status? {
    didSet { if status != oldValue { onChange() } }
  }

  init(
    pasteboard: NSPasteboard = .general,
    recognize: @escaping @Sendable (CGImage) async throws -> String = {
      try await QuickInput.readText(image: $0, reflow: false)
    },
    publish: @escaping @MainActor (NSPasteboard, NSPasteboardItem) -> Bool = CaptureText.publish
  ) {
    board = pasteboard
    self.publish = publish
    self.recognize = recognize
  }

  var revision: Int { board.changeCount }
  var isReading: Bool { pending != nil }
  var activeID: UUID? { pending?.trace.event.traceID }

  func cancel() {
    pending?.task.cancel()
    pending?.trace.end(.cancelled)
    pending = nil
    dismissal?.cancel()
    dismissal = nil
    status = nil
  }

  func show(_ feedback: Status) {
    dismissal?.cancel()
    status = feedback
    dismissal = Task { [weak self] in
      try? await Task.sleep(for: feedback.kind.readingTime(feedback.title))
      guard !Task.isCancelled else { return }
      self?.status = nil
    }
  }

  func read(_ image: CGImage, since revision: Int, trace: CommandTrace) {
    cancel()
    let ocr = trace.next(.ocr)
    let task = Task { [weak self, recognize] in
      do {
        try Task.checkCancellation()
        let text = try await CommandTrace.$current.withValue(ocr) { try await recognize(image) }
        guard let self, !Task.isCancelled else { return }
        ocr.end(.recognized)
        copy(text, since: revision, trace: ocr.next(.copyText))
      } catch {
        guard let self, !Task.isCancelled else { return }
        pending = nil
        if error is CancellationError {
          ocr.end(.cancelled)
          status = nil
          return
        }
        let failure = error as? QuickInput.Failure ?? .unreadable
        ocr.end(.init(failure), error: error)
        show(failure == .noText ? .noText : .readFailed)
      }
    }
    pending = (ocr, task)
    status = .reading
  }

  private func copy(_ text: String, since revision: Int, trace: CommandTrace) {
    let allowed = canCopy()
    pending = nil
    guard allowed else {
      trace.end(.blocked)
      status = nil
      return
    }
    guard !clipboardBusy() else {
      trace.end(.busy)
      show(.busy)
      return
    }
    let item = NSPasteboardItem()
    guard item.setString(text, forType: .string) else {
      trace.end(.copyFailed)
      show(.copyFailed)
      return
    }
    guard board.changeCount == revision else {
      trace.end(.changed)
      show(.changed)
      return
    }
    guard let id = trace.event.traceID, allowsCommit(id), !Task.isCancelled else {
      trace.end(.cancelled)
      status = nil
      return
    }
    let copied = publish(board, item)
    trace.end(copied ? .copied : .copyFailed)
    show(copied ? .copied : .copyFailed)
  }

  private static func publish(_ board: NSPasteboard, _ item: NSPasteboardItem) -> Bool {
    let claimed = board.prepareForNewContents(with: .currentHostOnly)
    guard board.changeCount == claimed else { return false }
    if board.writeObjects([item]) { return true }
    guard board.changeCount == claimed, let data = item.data(forType: .string) else { return false }
    return board.setData(data, forType: .string)
  }
}
