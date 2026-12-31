import AppKit
import Observation
import SwiftUI
import TypingAssistantCore

@MainActor final class AIFloatingPanel: NSPanel {
  /// AppKit gives the keyboard of a window that goes away to the next one it can find.
  private static var releasesKeyboard = false
  /// VoiceOver moves into a panel that appears and makes it key, which takes the typing away from
  /// the app in front. So a panel refuses until Pim or a click hands the keyboard over, and again
  /// after the keyboard went elsewhere.
  private var mayTakeKeyboard = false
  private var isBeingClicked = false
  override var canBecomeKey: Bool {
    (mayTakeKeyboard || isBeingClicked) && !Self.releasesKeyboard
  }
  /// A draft may take the keyboard back after Spotlight or the emoji picker borrowed it. Otherwise
  /// the next key could reach the app behind it.
  var mayTakeKeyboardBack: () -> Bool = { false }
  override var canBecomeMain: Bool { false }
  var dismiss: () -> Void = {}
  var handleKeyDown: ((NSEvent) -> Bool)?
  var animates = true
  private var animationGeneration = 0
  var headerDragEnded: () -> Void = {}
  var onPlacementChange: () -> Void = {}
  var pendingReading: (id: UUID, position: PanelReadingPosition)?

  func captureReading(id: UUID?, from scroll: NSScrollView?) {
    pendingReading = id.flatMap { id in PanelReadingPosition(scroll).map { (id, $0) } }
  }

  func restoreReading(id: UUID?, from scroll: NSScrollView?, layout: Bool = false) {
    guard let reading = pendingReading, reading.id == id, let scroll, scroll.window === self else {
      return
    }
    if layout { contentView?.layoutSubtreeIfNeeded() }
    reading.position.restore(in: scroll)
    pendingReading = nil
  }

  init() {
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    isFloatingPanel = true
    isMovable = true
    becomesKeyOnlyIfNeeded = true
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    acceptsMouseMovedEvents = true
    isOpaque = false
    // The Window Server draws the shadow outside the hit region, using the alpha
    // outline of the glass and its pointer. No transparent panel padding is needed.
    hasShadow = true
    backgroundColor = .clear
    level = .floating
    animationBehavior = .none
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
  }

  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    onPlacementChange()
  }

  override func orderFrontRegardless() {
    refuseKeyboard()
    super.orderFrontRegardless()
    onPlacementChange()
  }

  /// What the panel shows now has not asked for the keyboard.
  func refuseKeyboard() {
    if !isKeyWindow { mayTakeKeyboard = false }
  }

  override func cancelOperation(_ sender: Any?) { dismiss() }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53,
      event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty
    {
      if !event.isARepeat { cancelOperation(nil) }
    } else {
      super.keyDown(with: event)
    }
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, handleKeyDown?(event) == true { return }
    guard [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) else {
      super.sendEvent(event)
      return
    }
    isBeingClicked = true
    super.sendEvent(event)
    isBeingClicked = false
    // A click on a button leaves the keyboard where it is.
    if isKeyWindow { mayTakeKeyboard = true }
  }

  func present(bubbleFrame target: NSRect, below foreground: NSWindow? = nil) {
    let reduceMotion = !animates || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    animationGeneration += 1
    if !isVisible {
      setFrame(target, display: true, animate: false)
      alphaValue = reduceMotion ? 1 : 0
      if let foreground {
        order(.below, relativeTo: foreground.windowNumber)
      } else {
        orderFrontRegardless()
      }
      invalidateShadow()
      if !reduceMotion {
        let generation = animationGeneration
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.14
          context.timingFunction = CAMediaTimingFunction(name: .easeOut)
          self.animator().alphaValue = 1
        } completionHandler: { [weak self] in
          Task { @MainActor [weak self] in
            if self?.animationGeneration == generation { self?.alphaValue = 1 }
          }
        }
      }
      return
    }
    alphaValue = 1
    if frame.integral != target.integral {
      if reduceMotion {
        setFrame(target, display: true, animate: false)
      } else {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.18
          context.timingFunction = CAMediaTimingFunction(name: .easeOut)
          self.animator().setFrame(target, display: true)
        }
      }
    }
  }

  func hideImmediately() {
    animationGeneration += 1
    orderOut(nil)
    mayTakeKeyboard = false
    alphaValue = 1
  }

  /// A new answer replaces the view that had the keyboard, so its text takes over.
  func focusText(_ scroll: NSScrollView?) {
    guard isKeyWindow, firstResponder === self, let scroll, scroll.window === self else { return }
    makeFirstResponder(scroll.documentView)
  }

  /// AppKit can also pick this panel itself, when another one closes.
  private(set) var wasGivenKeyboard = false

  func takeKeyboard() {
    mayTakeKeyboard = true
    wasGivenKeyboard = true
    makeKeyAndOrderFront(nil)
  }

  override func resignKey() {
    wasGivenKeyboard = false
    super.resignKey()
    // Look again a moment later, in case AppKit hands the keyboard straight back.
    DispatchQueue.main.async { [weak self] in
      guard let self, !isKeyWindow, !mayTakeKeyboardBack() else { return }
      mayTakeKeyboard = false
    }
  }

  /// Give up the keyboard and stay on screen. No other floating panel gets it either.
  func releaseKeyboard() {
    Self.releasesKeyboard = true
    defer { Self.releasesKeyboard = false }
    orderOut(nil)
    orderFrontRegardless()
  }

  func containsBubblePoint(_ point: NSPoint) -> Bool {
    isVisible && frame.contains(point)
  }
}

extension NSApplication {
  /// A floating panel takes the keyboard without bringing Pim forward, but macOS 27 reports the
  /// app as active meanwhile. Only a regular window means the user has left the other app.
  var isActiveInFront: Bool { isActive && !(keyWindow is AIFloatingPanel) }

  /// Call this after a floating panel that had the keyboard went away. AppKit can give the key
  /// window to an idle draft, or keep Pim active, while another app is frontmost.
  func returnKeyboard() {
    if isActive,
      NSWorkspace.shared.frontmostApplication?.processIdentifier
        != ProcessInfo.processInfo.processIdentifier
    {
      deactivate()
    }
  }

  /// The same, unless closing one panel opens the next one in the same step.
  func returnKeyboardUnlessPanelOpens() {
    DispatchQueue.main.async {
      if let panel = NSApp.keyWindow as? AIFloatingPanel {
        guard !panel.wasGivenKeyboard else { return }
        panel.releaseKeyboard()
      } else if NSApp.keyWindow is NSPanel {
        return
      }
      NSApp.returnKeyboard()
    }
  }
}

@MainActor extension AIFloatingPanel {
  func host<Content: View>(_ root: Content, sizingOptions: NSHostingSizingOptions? = nil) {
    let host = NSHostingView(rootView: root)
    if let sizingOptions { host.sizingOptions = sizingOptions }
    host.wantsLayer = true
    host.layer?.backgroundColor = NSColor.clear.cgColor
    contentView = host
  }

  func observeMenuTracking(
    _ handler: @escaping @MainActor @Sendable (Bool) -> Void
  ) -> NotificationObservers {
    NotificationObservers(
      [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification], in: .default
    ) { [weak self] note in
      let opened = note.name == NSMenu.didBeginTrackingNotification
      MainActor.assumeIsolated {
        guard let self, self.isVisible else { return }
        handler(opened)
      }
    }
  }
}

// MARK: - AI Result Window

@MainActor @Observable final class AIResultViewModel {
  enum Phase {
    case hidden
    case loading
    case failed(String, retry: () -> Void, edit: () -> Void)
    case ready(id: UUID, display: ResultComparison, canReplace: Bool)
  }

  var action: ShortcutAction = .translation
  var phase: Phase = .hidden
  var bubbleSize: NSSize = NSSize(width: 380, height: 118)
  var arrowEdge: PopoverArrowEdge? = nil
  var arrowOffset: CGFloat = 0
  var textHeight: CGFloat = 30
  var isScrollable: Bool = false

  var modelName: String?
  var retry: TranslationRetry?
  var rewrite: (tone: RewriteTone, choose: (RewriteTone) -> Void)?
  var back: (() -> Void)?
  var edit: (() -> Void)?
  var inlineError: String?
  var shortcut: (use: CommandSession.ResultUse, title: String)?
  var expanded = false
  var title: String {
    if case .failed = phase { return action.floatingFailureTitle }
    return action.floatingTitle
  }
  var progress = AIRequestProgress()
  var loadingText: String { progress.caption(for: action) }
}

@MainActor struct SelectableResultTextView: NSViewRepresentable {
  private final class ResultTextView: NSTextView {
    var appliedContent: NSAttributedString?
    var revealOnLayout: NSRange?

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
      guard let spoken = super.accessibilityAttributedString(for: range), let textStorage,
        NSMaxRange(range) <= textStorage.length
      else { return super.accessibilityAttributedString(for: range) }
      return ResultComparison.namingChanges(
        spoken, from: textStorage.attributedSubstring(from: range))
    }

    override func layout() {
      super.layout()
      guard let change = revealOnLayout, !visibleRect.isEmpty else { return }
      revealOnLayout = nil
      let start = NSRange(location: change.location, length: 1)
      layoutManager?.ensureLayout(forCharacterRange: start)
      scrollRangeToVisible(start)
    }
  }

  let content: NSAttributedString
  let isScrollable: Bool
  var tableWidth: CGFloat?
  var firstChange: NSRange?
  var streaming = false
  var glossary: PersonalGlossary?
  let onMount: (NSScrollView) -> Void

  /// Only completed translations can offer this action, including their visible original.
  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var glossary: PersonalGlossary?
    private weak var selection: NSTextView?

    private func selectedEntry(in view: NSTextView) -> GlossaryEntry? {
      guard let glossary, view.isSelectable, view.selectedRanges.count == 1 else { return nil }
      let range = view.selectedRange()
      guard (1...80).contains(range.length), let indices = Range(range, in: view.string)
      else { return nil }
      let entry = GlossaryEntry(String(view.string[indices]))
      return entry.isValid && !glossary.overlaps(entry) ? entry : nil
    }

    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at index: Int) -> NSMenu? {
      guard let entry = selectedEntry(in: view) else { return menu }
      selection = view
      let confirm = NSMenuItem(
        title: "Keep “\(entry.term)”", action: #selector(keepName), keyEquivalent: "")
      confirm.target = self
      confirm.representedObject = entry.term
      let submenu = NSMenu()
      submenu.addItem(confirm)
      let item = NSMenuItem(title: "Add to Personal Glossary", action: nil, keyEquivalent: "")
      item.submenu = submenu
      menu.insertItem(.separator(), at: 0)
      menu.insertItem(item, at: 0)
      return menu
    }

    @objc private func keepName(_ sender: NSMenuItem) {
      guard let view = selection, view.window?.isVisible == true,
        let entry = selectedEntry(in: view), entry.term == sender.representedObject as? String
      else { return }
      glossary?.add(entry)
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = ResultTextView.scrollableTextView()
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    scroll.hasVerticalScroller = isScrollable
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    if let textView = scroll.documentView as? NSTextView {
      context.coordinator.glossary = glossary
      textView.delegate = context.coordinator
      textView.isEditable = false
      textView.isSelectable = !streaming
      textView.isRichText = false
      textView.drawsBackground = false
      textView.textColor = .labelColor
      textView.textContainerInset = .zero
      textView.textContainer?.lineFragmentPadding = 0
      textView.textContainer?.widthTracksTextView = true
      textView.isVerticallyResizable = true
      textView.isHorizontallyResizable = false
      textView.setAccessibilityLabel(streaming ? "Preview in progress" : "Result")
      textView.setAccessibilityIdentifier(streaming ? "ai.preview.text" : "ai.result.text")
    }
    applyText(to: scroll)
    onMount(scroll)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.glossary = glossary
    scroll.hasVerticalScroller = isScrollable
    applyText(to: scroll)
  }

  private func applyText(to scroll: NSScrollView) {
    // TextKit can fix up attributes during layout. Compare the supplied content so a
    // button update cannot schedule another reveal of the same change.
    guard let textView = scroll.documentView as? ResultTextView,
      let storage = textView.textStorage,
      textView.appliedContent?.isEqual(to: content) != true
    else { return }
    textView.appliedContent = NSAttributedString(attributedString: content)
    if let tableWidth {
      scroll.hasHorizontalScroller = true
      textView.minSize.width = tableWidth
      textView.setFrameSize(NSSize(width: tableWidth, height: textView.frame.height))
    } else if scroll.hasHorizontalScroller {
      scroll.hasHorizontalScroller = false
      textView.minSize.width = 0
      textView.setFrameSize(NSSize(width: scroll.contentSize.width, height: textView.frame.height))
    }
    guard streaming, storage.length > 0, content.string.hasPrefix(storage.string) else {
      storage.setAttributedString(content)
      textView.revealOnLayout = firstChange
      if firstChange != nil {
        textView.needsLayout = true
      } else {
        textView.scrollToBeginningOfDocument(nil)
      }
      return
    }
    let clip = scroll.contentView
    let visible = clip.bounds
    let follow = clip.documentRect.maxY - visible.maxY <= scroll.verticalLineScroll
    let tail = NSRange(location: storage.length, length: content.length - storage.length)
    storage.append(content.attributedSubstring(from: tail))
    if let layout = textView.layoutManager, let container = textView.textContainer {
      layout.ensureLayout(for: container)
    }
    if follow {
      textView.scrollToEndOfDocument(nil)
    } else {
      clip.scroll(to: clip.constrainBoundsRect(visible).origin)
    }
    scroll.reflectScrolledClipView(clip)
  }
}

/// The two panels show the same read-only preview. Only the ready state offers actions.
@MainActor struct StreamingResultView: View {
  let progress: AIRequestProgress
  let action: ShortcutAction
  let textHeight: CGFloat
  let onMount: (NSScrollView) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      SelectableResultTextView(
        content: ResultComparison.prose(progress.preview), isScrollable: true,
        streaming: true, onMount: onMount
      )
      .id(progress.id)
      .frame(height: textHeight)
      HStack(spacing: 12) {
        Text(progress.caption(for: action))
          .font(.system(size: 12)).monospacedDigit().foregroundStyle(.primary.opacity(0.88))
          .fixedSize()
          .accessibilityIdentifier("ai.preview.progress")
        ProgressView(value: Double(progress.percent ?? 0), total: 100)
          .progressViewStyle(.linear).controlSize(.small)
          .id(progress.percent)
          .accessibilityHidden(true)
      }.frame(height: 22)
    }
  }
}

@MainActor private struct PanelDragArea: NSViewRepresentable {
  final class Handle: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
      window?.performDrag(with: event)
      (window as? AIFloatingPanel)?.headerDragEnded()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  }

  func makeNSView(context: Context) -> Handle {
    let handle = Handle()
    handle.setAccessibilityIdentifier("ai.header.drag")
    handle.setAccessibilityElement(false)
    return handle
  }
  func updateNSView(_ view: Handle, context: Context) {}
}

@MainActor private struct PanelIconButton: View {
  let systemName: String
  let label: String
  let help: String
  let identifier: String
  let action: () -> Void
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.primary.opacity(0.84))
        .frame(width: 24, height: 24)
        .background(.primary.opacity(0.07), in: Circle())
        .overlay {
          if contrast == .increased { Circle().strokeBorder(.primary.opacity(PanelContrast.edge)) }
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel(label)
    .accessibilityIdentifier(identifier)
  }
}

@MainActor struct PanelSizeButton: View {
  let expanded: Bool
  let identifier: String
  let action: () -> Void

  var body: some View {
    PanelIconButton(
      systemName: expanded
        ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
      label: expanded ? "Collapse" : "Expand", help: expanded ? "Collapse" : "Expand",
      identifier: identifier + ".expand", action: action)
  }
}

/// The title gets all remaining space, so the drag handle cannot steal a click
/// from Close, Paste or Copy Text when the available controls change.
@MainActor struct FloatingPanelHeader<Controls: View>: View {
  @AppStorage(Preferences.showModelNameKey) private var showsModelName = true
  let title: String
  let modelName: String?
  let identifier: String
  let close: () -> Void
  @ViewBuilder let controls: () -> Controls

  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 8) {
        Text(title)
          .font(.system(size: 14, weight: .semibold))
          .fixedSize()
        if showsModelName, let modelName {
          Text(modelName)
            .font(.system(size: 12))
            .foregroundStyle(.primary.opacity(0.84))
            .lineLimit(1)
            .help(modelName)
            .accessibilityIdentifier(identifier + ".modelName")
        }
        Spacer(minLength: 0)
      }
      .frame(height: 24)
      .overlay { PanelDragArea().padding(.vertical, -7) }
      controls()
      PanelIconButton(
        systemName: "xmark", label: "Close", help: "Close (Esc)",
        identifier: identifier + ".close", action: close)
    }
    .frame(height: 24)
    .padding(.horizontal, 16)
    .padding(.top, 10)
    .padding(.bottom, 7)
  }
}

/// Why a command failed and the two ways forward, in either AI panel.
struct AIFailureView: View {
  private static let font = NSFont.systemFont(ofSize: 13)
  private static let spacing: CGFloat = 12
  private static let buttonHeight: CGFloat = 32
  let message: String
  let identifier: String
  let retry: () -> Void
  let edit: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Self.spacing) {
      Label(message, systemImage: "exclamationmark.circle")
        .font(Font(Self.font))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier(identifier + ".error")
      HStack(spacing: 8) {
        Button("Try Again", action: retry).accessibilityIdentifier(identifier + ".retry")
        Button("Edit Input", action: edit).accessibilityIdentifier(identifier + ".edit")
      }
      .buttonStyle(WritingToolsActionButtonStyle())
      .frame(height: Self.buttonHeight)
    }
  }

  /// The result window sizes its own frame, so it needs the height before SwiftUI lays this out.
  static func height(for message: String, width: CGFloat) -> CGFloat {
    let icon: CGFloat = 26
    let text = NSAttributedString(string: message, attributes: [.font: font])
    let label = AIResultWindow.measureTextHeight(text, width: width - icon, maxHeight: 200).height
    return label + spacing + buttonHeight
  }
}

struct AnswerAction: Identifiable {
  let id: String
  let title: String
  /// The global shortcut that does the same thing right now.
  var shortcut: String?
  let perform: () -> Void
}

/// A finished answer looks and works the same in both AI panels. Each panel measures its own
/// text area and says what its destination allows.
struct AIAnswerView: View {
  /// Header, padding around the text, and footer. Both panels size themselves around these.
  /// The footer includes its divider and padding.
  static let headerHeight: CGFloat = 41.5
  static let textInset: CGFloat = 12
  private static let footerHeight: CGFloat = 52.5
  private static let errorHeight: CGFloat = 36

  static func chrome(error: String?) -> CGFloat {
    headerHeight + textInset * 2 + footerHeight + (error == nil ? 0 : errorHeight)
  }

  let id: UUID
  let display: ResultComparison
  let content: NSAttributedString
  let textHeight: CGFloat
  let isScrollable: Bool
  var tableWidth: CGFloat?
  let translated: Bool
  let error: String?
  let identifier: String
  let actions: [AnswerAction]
  let compare: () -> Void
  let compared: () -> Void
  let mount: (NSScrollView) -> Void

  var body: some View {
    if let error {
      Label(error, systemImage: "exclamationmark.circle")
        .font(.system(size: 12))
        .frame(height: Self.errorHeight, alignment: .leading)
        .padding(.horizontal, 16)
        .accessibilityIdentifier(identifier + ".error")
    }
    SelectableResultTextView(
      content: content, isScrollable: isScrollable, tableWidth: tableWidth,
      firstChange: display.firstChange, glossary: translated ? .shared : nil, onMount: mount
    )
    .id(id)
    .task(id: display.preparationID) {
      if await display.prepareChanges() { compared() }
    }
    .frame(height: textHeight)
    .padding(.horizontal, 16)
    .padding(.vertical, Self.textInset)

    PanelDivider()

    // A long custom shortcut gives way before it can push the comparison out of the panel.
    ViewThatFits(in: .horizontal) {
      footer(showsShortcuts: true)
      footer(showsShortcuts: false)
    }
    .frame(height: Self.footerHeight - 22.5)
    .padding(.horizontal, 14)
    .padding(.top, 10)
    .padding(.bottom, 12)
  }

  private func footer(showsShortcuts: Bool) -> some View {
    HStack(spacing: 8) {
      ForEach(actions) { action in
        Button(action: action.perform) {
          HStack(spacing: 6) {
            Text(action.title)
            if showsShortcuts, let shortcut = action.shortcut {
              Text(shortcut).fontWeight(.regular).foregroundStyle(.primary.opacity(0.74))
            }
          }
          .fixedSize()
        }
        .help(action.shortcut.map { "\(action.title) (\($0))" } ?? action.title)
        .accessibilityLabel(action.title)
        .accessibilityIdentifier(identifier + "." + action.id)
      }
      Spacer(minLength: 0)
      ResultComparisonControl(display: display, identifier: identifier, toggle: compare)
        .fixedSize()
    }
    .buttonStyle(WritingToolsActionButtonStyle())
  }
}

struct PanelDivider: View {
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    Rectangle()
      .fill(Color.primary.opacity(contrast == .increased ? PanelContrast.edge : 0.10))
      .frame(height: 0.5)
      .padding(.horizontal, 14)
  }
}

/// Back returns to the translation. Everything that starts another answer sits behind one menu.
struct AnswerHeaderControls: View {
  let identifier: String
  let back: (() -> Void)?
  let rewrite: (tone: RewriteTone, choose: (RewriteTone) -> Void)?
  let retry: TranslationRetry?
  var edit: (() -> Void)?

  var body: some View {
    if let back {
      Button("Back", systemImage: "chevron.left", action: back)
        .fixedSize().accessibilityIdentifier(identifier + ".back")
    }
    if rewrite != nil || retry != nil || edit != nil {
      ResultMoreMenu(identifier: identifier, rewrite: rewrite, retry: retry, edit: edit)
        .frame(width: 24, height: 24)
    }
  }
}

private struct ResultComparisonControl: View {
  let display: ResultComparison
  let identifier: String
  let toggle: () -> Void

  var body: some View {
    if display.isUnchanged {
      Text("No changes")
        .font(.callout).foregroundStyle(.primary.opacity(0.84))
        .accessibilityIdentifier(identifier + ".unchanged")
    } else if let label = display.label {
      if display.preparationID != nil {
        ProgressView().controlSize(.small).accessibilityLabel("Comparing changes")
      }
      Button(label, action: toggle)
        .accessibilityIdentifier(identifier + ".compare")
    }
  }
}

private final class ResultMenuItem: NSMenuItem {
  private var performAction: () -> Void = {}

  convenience init(_ title: String, perform: @escaping () -> Void) {
    self.init(title: title, action: #selector(invoke), keyEquivalent: "")
    performAction = perform
    target = self
  }

  @objc private func invoke() { performAction() }
}

private struct ResultMoreMenu: NSViewRepresentable {
  let identifier: String
  let rewrite: (tone: RewriteTone, choose: (RewriteTone) -> Void)?
  let retry: TranslationRetry?
  let edit: (() -> Void)?

  func makeNSView(context: Context) -> NSPopUpButton {
    let button = NSPopUpButton(frame: .zero, pullsDown: true)
    button.isBordered = false
    (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
    button.imagePosition = .imageOnly
    button.toolTip = "More"
    button.setAccessibilityLabel("More")
    button.setAccessibilityIdentifier(identifier + ".more")
    return button
  }

  func updateNSView(_ button: NSPopUpButton, context: Context) {
    let menu = NSMenu()
    let icon = NSMenuItem()
    icon.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "More")
    menu.addItem(icon)
    if let rewrite {
      menu.addItem(ResultMenuItem("Rewrite") { rewrite.choose(rewrite.tone) })
      let tones = NSMenu()
      for tone in RewriteTone.allCases {
        let item = ResultMenuItem(tone.title(thai: false)) { rewrite.choose(tone) }
        item.state = tone == rewrite.tone ? .on : .off
        tones.addItem(item)
      }
      menu.addItem(withTitle: "Tone", action: nil, keyEquivalent: "").submenu = tones
    }
    if let retry {
      let choices = NSMenu()
      for choice in retry.choices {
        choices.addItem(ResultMenuItem(choice.title) { retry.retry(with: choice) })
      }
      menu.addItem(withTitle: "Translate Again", action: nil, keyEquivalent: "").submenu = choices
    }
    if let edit {
      if rewrite != nil || retry != nil { menu.addItem(.separator()) }
      menu.addItem(ResultMenuItem("Edit Input", perform: edit))
    }
    button.menu = menu
  }
}

@MainActor private struct AIResultPopoverView: View {
  let model: AIResultViewModel
  let onCopy: () -> Void
  let onReplace: (UUID) -> Void
  let onCompare: () -> Void
  let onCompared: (UUID) -> Void
  let onToggleExpand: () -> Void
  let onClose: () -> Void
  let onMountText: (UUID, NSScrollView) -> Void

  private var shape: PopoverBubbleShape {
    PopoverBubbleShape(arrowEdge: model.arrowEdge, arrowOffset: model.arrowOffset)
  }

  private func shortcut(for use: CommandSession.ResultUse) -> String? {
    model.shortcut.flatMap { $0.use == use ? $0.title : nil }
  }

  var body: some View {
    let currentShape = shape
    VStack(alignment: .leading, spacing: 0) {
      FloatingPanelHeader(
        title: model.title, modelName: model.modelName,
        identifier: "ai.result", close: onClose
      ) {
        AnswerHeaderControls(
          identifier: "ai.result", back: model.back, rewrite: model.rewrite, retry: model.retry,
          edit: model.edit)
        PanelSizeButton(
          expanded: model.expanded, identifier: "ai.result", action: onToggleExpand)
      }
      PanelDivider()

      switch model.phase {
      case .hidden:
        EmptyView()
      case .loading where !model.progress.preview.isEmpty:
        StreamingResultView(
          progress: model.progress, action: model.action, textHeight: model.textHeight,
          onMount: { onMountText(model.progress.id, $0) }
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
      case .loading:
        ResultProgressView(caption: model.loadingText)
          .padding(.horizontal, 16)
          .padding(.vertical, 14)
      case .failed(let reason, let retry, let edit):
        AIFailureView(message: reason, identifier: "ai.result", retry: retry, edit: edit)
          .padding(.horizontal, 16)
          .padding(.vertical, 12)
      case .ready(let id, let display, let canReplace):
        AIAnswerView(
          id: id, display: display, content: display.content, textHeight: model.textHeight,
          isScrollable: model.isScrollable, translated: model.action == .translation,
          error: model.inlineError, identifier: "ai.result",
          actions: (canReplace
            ? [
              AnswerAction(
                id: "replace", title: "Replace", shortcut: shortcut(for: .replace),
                perform: { onReplace(id) })
            ] : [])
            + [
              AnswerAction(
                id: "copy", title: "Copy", shortcut: shortcut(for: .copy), perform: onCopy)
            ],
          compare: onCompare, compared: { onCompared(id) }, mount: { onMountText(id, $0) })
      }
    }
    .padding(currentShape.contentInsets)
    .frame(width: model.bubbleSize.width, height: model.bubbleSize.height, alignment: .topLeading)
    .liquidGlassSurface(in: currentShape)
  }
}

@MainActor final class AIResultWindow: NSObject, NSWindowDelegate {
  static let resultFont = NSFont.systemFont(ofSize: 14)
  static let resultLineSpacing: CGFloat = 4
  private static let headerHeight = AIAnswerView.headerHeight
  private static let loadingBodyHeight: CGFloat = 48
  private static let standardWidth: CGFloat = 380
  private static let expandedWidth: CGFloat = 620
  private static let standardMaxTextHeight: CGFloat = 280
  private static let expandedMaxTextHeight: CGFloat = 520

  private let panel: AIFloatingPanel
  private let viewModel = AIResultViewModel()
  private var placementAnchor: AIResultAnchor?
  private var userPositioned = false
  private var displayedResultID: UUID?
  private var lastAnswerID: UUID?
  private var loadingScrollID = UUID()
  private var commandStartedWithProgress = false
  private weak var scrollView: NSScrollView?
  private var mountedTextID: UUID?
  private var enteredTextID: UUID?
  private var translationReview:
    (id: UUID, display: ResultComparison, reading: PanelReadingPosition?)?
  var onScrollTargetChange: ((frame: NSRect, id: UUID)?) -> Void = { _ in }
  var onCopy: () -> Void = {}
  var onReplace: (UUID) -> Void = { _ in }
  var onDismiss: () -> Void = {}
  var onEscape: (() -> Void)?
  var onMenuTracking: (Bool) -> Void = { _ in }
  private var menuTracking: NotificationObservers?
  var onRewrite: (UUID, RewriteTone) -> Void = { _, _ in }
  var onBackToTranslation: () -> Void = {}
  /// A new answer, or a new problem with the one that is shown.
  var onAnswer: (CommandSession.AIResult) -> Void = { _ in }
  var onKeyboardChange: (Bool) -> Void = { _ in }
  /// Runs the work once the other app reports its selection again.
  var whenKeyboardReturns: (_ work: @escaping () -> Void) -> Void = { $0() }
  var onEditInput: (UUID) -> Void = { _ in }
  /// Nil when the shortcut is off or Pim would not receive it.
  var shortcutTitle: (ShortcutAction) -> String? = { _ in nil }

  init(panel: AIFloatingPanel = AIFloatingPanel()) {
    self.panel = panel
    super.init()
    panel.delegate = self
    panel.headerDragEnded = { [weak self] in self?.reflowAfterMove() }
    panel.dismiss = { [weak self] in
      guard let self else { return }
      (onEscape ?? onDismiss)()
    }
    menuTracking = panel.observeMenuTracking { [weak self] in self?.onMenuTracking($0) }
    panel.setAccessibilityIdentifier("ai.result.window")
    panel.setAccessibilityRole(.window)
    let root = AIResultPopoverView(
      model: viewModel,
      onCopy: { [weak self] in self?.onCopy() },
      onReplace: { [weak self] answer in
        guard self?.displayedResultID == answer else { return }
        self?.afterReturningKeyboard { [weak self] in
          // Back can show another answer meanwhile.
          if self?.displayedResultID == answer { self?.onReplace(answer) }
        }
      },
      onCompare: { [weak self] in self?.updateComparison() },
      onCompared: { [weak self] id in self?.updateComparison(completed: id) },
      onToggleExpand: { [weak self] in self?.toggleExpanded() },
      onClose: { [weak self] in self?.onDismiss() },
      onMountText: { [weak self] id, scroll in
        self?.mountedTextID = id
        self?.scrollView = scroll
        DispatchQueue.main.async { [weak self, weak scroll] in self?.panel.focusText(scroll) }
        if self?.translationReview?.id == id {
          DispatchQueue.main.async { [weak self] in self?.restoreTranslationReading() }
        }
        if self?.panel.pendingReading?.id == id {
          DispatchQueue.main.async { [weak self] in self?.restoreExpandedReadingPosition() }
        }
      })
    panel.host(root, sizingOptions: [])
  }

  func contains(_ point: NSPoint) -> Bool { panel.containsBubblePoint(point) }

  func scroll(_ event: CGEvent, id: UUID) {
    guard panel.isVisible, viewModel.isScrollable, displayedResultID == id, mountedTextID == id,
      let scroll = scrollView
    else { return }
    let clip = scroll.contentView
    let points: CGFloat
    if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 {
      points = CGFloat(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
    } else {
      let lines = CGFloat(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
      let lineHeight = scroll.verticalLineScroll > 0 ? scroll.verticalLineScroll : 16
      points = lines * lineHeight
    }
    let dy = (clip.isFlipped ? -1 : 1) * points
    guard dy.isFinite, dy != 0 else { return }
    // A tapped wheel event has no AppKit window and may have begun elsewhere. Move the
    // real clip view instead of asking AppKit to resume tracking a gesture it never saw.
    let next = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: dy)).origin
    clip.scroll(to: next)
    scroll.reflectScrolledClipView(clip)
  }

  func windowWillMove(_ notification: Notification) {
    userPositioned = true
    viewModel.arrowEdge = nil
  }

  func windowDidMove(_ notification: Notification) { updateScrollTarget() }
  func windowDidResize(_ notification: Notification) { updateScrollTarget() }

  var hasKeyboard: Bool { panel.isVisible && panel.isKeyWindow }

  func windowDidBecomeKey(_ notification: Notification) { onKeyboardChange(true) }
  func windowDidResignKey(_ notification: Notification) { onKeyboardChange(false) }

  /// The answer never takes the keyboard by itself. This is the way in without a mouse.
  func takeKeyboard() {
    switch viewModel.phase {
    case .ready, .failed: break
    // Pim still has to confirm the selection in the other app when the answer arrives.
    case .hidden, .loading: return
    }
    guard panel.isVisible else { return }
    panel.takeKeyboard()
    // Start in the text of a new answer. SwiftUI would start at the first button.
    guard enteredTextID != mountedTextID, let text = scrollView?.documentView, text.window === panel
    else { return }
    enteredTextID = mountedTextID
    panel.makeFirstResponder(text)
  }

  /// Replace and Try Again need the selection in the other app, and it needs the keyboard first.
  func afterReturningKeyboard(_ work: @escaping () -> Void) {
    guard hasKeyboard else { return work() }
    panel.releaseKeyboard()
    NSApp.returnKeyboardUnlessPanelOpens()
    whenKeyboardReturns(work)
  }

  private func reflowAfterMove() {
    render(
      action: viewModel.action, anchor: placementAnchor, modelName: viewModel.modelName,
      phase: viewModel.phase, keepPosition: true)
  }

  private func toggleExpanded() {
    panel.captureReading(id: mountedTextID, from: scrollView)
    viewModel.expanded.toggle()
    render(
      action: viewModel.action, anchor: placementAnchor, modelName: viewModel.modelName,
      phase: viewModel.phase, keepPosition: userPositioned && panel.isVisible)
    panel.contentView?.layoutSubtreeIfNeeded()
    restoreExpandedReadingPosition()
  }

  private func restoreExpandedReadingPosition() {
    panel.restoreReading(id: mountedTextID, from: scrollView)
  }

  private weak var quickActions: QuickActionsWindow?

  private var activeQuickPanel: NSWindow? {
    guard let quickActions, quickActions.ownsKeyboard else { return nil }
    return quickActions.panel
  }

  func connect(to input: InputMonitor, quickActions: QuickActionsWindow) {
    self.quickActions = quickActions
    let quick = quickActions.panel
    let refresh: () -> Void = { [weak self] in self?.updateScrollTarget() }
    panel.onPlacementChange = refresh
    quick.onPlacementChange = refresh
    onScrollTargetChange = { [weak panel, weak quick, weak input] target in
      let top = NSScreen.screens.first?.frame.maxY ?? 0
      func quartz(_ frame: NSRect) -> CGRect {
        CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
      }
      var targets = InputMonitor.ScrollTargets()
      targets.result = target.map { .init(id: $0.id, bounds: quartz($0.frame)) }
      if let quick, quick.isVisible {
        targets.quickBounds = quartz(quick.frame)
        if let panel, let target, quick.frame.intersects(target.frame) {
          // Non-activating panels can change order independently of keyboard focus.
          let first = NSWindow.windowNumbers(options: [])?.first {
            $0.intValue == quick.windowNumber || $0.intValue == panel.windowNumber
          }
          targets.quickInFront = first?.intValue == quick.windowNumber
        }
      }
      input?.scrollTargets = targets
    }
    input.onResultScroll = { [weak self] event, id in self?.scroll(event, id: id) }
    updateScrollTarget()
  }

  private func updateScrollTarget() {
    guard panel.isVisible else {
      onScrollTargetChange(nil)
      return
    }
    // Even loading and short results cover the app beneath them. The panel consumes
    // wheel input there without moving any content.
    onScrollTargetChange((panel.frame, displayedResultID ?? loadingScrollID))
  }

  func hide() {
    onMenuTracking(false)
    if hasKeyboard { NSApp.returnKeyboardUnlessPanelOpens() }
    panel.hideImmediately()
    clearAnswerControls()
    viewModel.progress.discard()
    onScrollTargetChange(nil)
    displayedResultID = nil
    lastAnswerID = nil
    panel.pendingReading = nil
    commandStartedWithProgress = false
    translationReview = nil
    loadingScrollID = UUID()
    placementAnchor = nil
    userPositioned = false
    viewModel.expanded = false
    viewModel.phase = .hidden
  }

  func show(_ result: CommandSession.AIResult, retry: TranslationRetry? = nil) {
    let startsNewCommand =
      !panel.isVisible
      || (result.id != lastAnswerID && !commandStartedWithProgress
        && translationReview?.id != result.id)
    if startsNewCommand { viewModel.expanded = false }
    commandStartedWithProgress = false
    panel.pendingReading = nil
    let errorChanged = viewModel.inlineError != result.inlineError
    if result.id != lastAnswerID || (errorChanged && result.inlineError != nil) {
      raiseForSelection()
      onAnswer(result)
    }
    if !result.rewriteOfTranslation, translationReview?.id != result.id {
      translationReview = nil
    }
    lastAnswerID = result.id
    viewModel.shortcut = result.repeatUses.flatMap { use in
      shortcutTitle(result.command).map { (use, $0) }
    }
    viewModel.inlineError = result.inlineError
    viewModel.retry = retry
    viewModel.rewrite =
      result.action == .translation && result.translationTarget != nil
      ? (result.options.tone, { [weak self] in self?.onRewrite(result.id, $0) }) : nil
    viewModel.back =
      result.rewriteOfTranslation ? { [weak self] in self?.onBackToTranslation() } : nil
    viewModel.edit =
      result.original == nil ? nil : { [weak self] in self?.onEditInput(result.id) }
    viewModel.progress.discard()
    if !errorChanged, displayedResultID == result.id, panel.isVisible,
      case .ready(let id, let display, _) = viewModel.phase
    {
      viewModel.phase = .ready(id: id, display: display, canReplace: result.canReplace)
      return
    }
    let display =
      (translationReview?.id == result.id ? translationReview?.display : nil)
      ?? ResultComparison(
        action: result.action, original: result.original, answer: result.text,
        mode: Preferences.comparison(result.action), target: result.translationTarget,
        mistakes: result.mistakes)
    render(
      action: result.action, anchor: result.anchor, modelName: result.modelName,
      phase: .ready(id: result.id, display: display, canReplace: result.canReplace),
      keepPosition: userPositioned && panel.isVisible)
  }

  private func raiseForSelection() {
    if panel.isVisible, activeQuickPanel == nil { panel.orderFrontRegardless() }
  }

  func showFailure(
    _ reason: String, action: ShortcutAction, anchor: AIResultAnchor?,
    retry: @escaping () -> Void, edit: @escaping () -> Void
  ) {
    if !commandStartedWithProgress { viewModel.expanded = false }
    commandStartedWithProgress = false
    panel.pendingReading = nil
    raiseForSelection()
    translationReview = nil
    viewModel.progress.discard()
    clearAnswerControls()
    render(
      action: action, anchor: anchor, modelName: nil,
      phase: .failed(
        reason, retry: { [weak self] in self?.afterReturningKeyboard(retry) }, edit: edit),
      keepPosition: userPositioned)
  }

  func showProgress(
    _ action: ShortcutAction, anchor: AIResultAnchor?,
    progress: AIRequestProgress = AIRequestProgress()
  ) {
    viewModel.expanded = false
    commandStartedWithProgress = true
    panel.pendingReading = nil
    if action == .rewrite, viewModel.action == .translation,
      case .ready(let id, let display, _) = viewModel.phase
    {
      let reading = mountedTextID == id ? PanelReadingPosition(scrollView) : nil
      translationReview = (id, display, reading)
    } else {
      translationReview = nil
    }
    raiseForSelection()
    clearAnswerControls()
    viewModel.progress.discard()
    viewModel.progress = progress
    progress.onFirstPassage = { [weak self, weak progress] in
      guard let self, viewModel.progress === progress, panel.isVisible,
        case .loading = viewModel.phase
      else { return }
      render(
        action: action, anchor: placementAnchor, modelName: nil, phase: .loading,
        keepPosition: userPositioned)
    }
    render(
      action: action, anchor: anchor, modelName: nil, phase: .loading, keepPosition: userPositioned)
  }

  private func clearAnswerControls() {
    viewModel.retry = nil
    viewModel.rewrite = nil
    viewModel.back = nil
    viewModel.edit = nil
    viewModel.inlineError = nil
  }

  private func restoreTranslationReading() {
    guard let review = translationReview, displayedResultID == review.id,
      mountedTextID == review.id, let scrollView, scrollView.window === panel
    else { return }
    panel.contentView?.layoutSubtreeIfNeeded()
    review.reading?.restore(in: scrollView)
    translationReview = nil
  }

  private func updateComparison(completed: UUID? = nil) {
    guard case .ready(let id, let display, let canReplace) = viewModel.phase,
      completed == nil || completed == id
    else { return }
    let shown = completed == nil ? display.toggled() : display
    render(
      action: viewModel.action, anchor: placementAnchor, modelName: viewModel.modelName,
      phase: .ready(id: id, display: shown, canReplace: canReplace),
      keepPosition: userPositioned)
  }

  private func render(
    action: ShortcutAction, anchor capturedAnchor: AIResultAnchor?, modelName: String?,
    phase: AIResultViewModel.Phase, keepPosition: Bool
  ) {
    guard
      let anchor = capturedAnchor
        ?? AIResultAnchor.capture(position: .mouse, mouse: NSEvent.mouseLocation, selection: nil)
    else { return }

    placementAnchor = anchor
    userPositioned = keepPosition
    let visible = keepPosition ? panel.screen?.visibleFrame ?? anchor.visible : anchor.visible
    let width = min(
      viewModel.expanded ? Self.expandedWidth : Self.standardWidth, visible.width - 24)
    let chrome = readyChrome
    let maxScrollHeight: CGFloat
    if viewModel.expanded {
      maxScrollHeight = max(22, min(Self.expandedMaxTextHeight, visible.height - 20 - chrome))
    } else {
      let maxHeight = min(118 + visible.height * 0.50, visible.height - 20)
      maxScrollHeight = max(22, min(Self.standardMaxTextHeight, maxHeight - chrome))
    }
    let reservedSize = NSSize(width: width, height: chrome + maxScrollHeight)

    let cardHeight: CGFloat
    if case .ready(let id, let display, _) = phase {
      displayedResultID = id
      cardHeight =
        chrome
        + Self.measureTextHeight(
          display.content, width: width - 32, maxHeight: maxScrollHeight
        ).height
    } else if !viewModel.progress.preview.isEmpty {
      displayedResultID = viewModel.progress.id
      cardHeight =
        Self.headerHeight + 56
        + (viewModel.progress.sourceLength < 240 ? min(112, maxScrollHeight) : maxScrollHeight)
    } else {
      displayedResultID = nil
      if case .failed(let reason, _, _) = phase {
        cardHeight =
          Self.headerHeight + 24 + AIFailureView.height(for: reason, width: width - 32)
      } else {
        cardHeight = Self.headerHeight + Self.loadingBodyHeight
      }
    }

    let proposed = NSSize(width: width, height: cardHeight)
    let placement = (keepPosition ? anchor.moved(to: panel.frame, visible: visible) : anchor)
      .place(proposed, reservingSize: reservedSize)

    updateTextLayout(placement.frame.size, phase: phase, edge: placement.arrowEdge)
    viewModel.action = action
    viewModel.modelName = modelName
    viewModel.arrowEdge = placement.arrowEdge
    viewModel.arrowOffset = placement.arrowOffset
    viewModel.bubbleSize = placement.frame.size
    viewModel.phase = phase

    panel.title = viewModel.title
    panel.present(bubbleFrame: placement.frame, below: activeQuickPanel)
    restoreTranslationReading()
    updateScrollTarget()
  }

  private var readyChrome: CGFloat { AIAnswerView.chrome(error: viewModel.inlineError) }

  private func updateTextLayout(
    _ size: NSSize, phase: AIResultViewModel.Phase, edge: PopoverArrowEdge?
  ) {
    let width = size.width - 32 - (edge == .leading || edge == .trailing ? 9 : 0)
    let height = size.height - (edge == .top || edge == .bottom ? 9 : 0)
    if case .ready(_, let display, _) = phase {
      let limit = max(22, height - readyChrome)
      let measured = Self.measureTextHeight(display.content, width: width, maxHeight: limit)
      viewModel.textHeight = measured.height
      viewModel.isScrollable = measured.scrollable
    } else if !viewModel.progress.preview.isEmpty {
      viewModel.textHeight = max(22, height - Self.headerHeight - 56)
      viewModel.isScrollable = true
    } else {
      viewModel.textHeight = 30
      viewModel.isScrollable = false
    }
  }

  static func measureTextHeight(_ text: NSAttributedString, width: CGFloat, maxHeight: CGFloat) -> (
    height: CGFloat, scrollable: Bool
  ) {
    let storage = NSTextStorage(attributedString: text)
    // Stop once a few lines overflow. Laying out every paragraph here would block
    // the first frame of a long answer.
    let container = NSTextContainer(
      containerSize: NSSize(width: max(1, width), height: maxHeight + 64))
    container.lineFragmentPadding = 0
    let manager = NSLayoutManager()
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    manager.ensureLayout(for: container)
    let needed = ceil(manager.usedRect(for: container).height) + 2
    let clamped = min(max(22, needed), maxHeight)
    return (clamped, needed > maxHeight)
  }
}

// MARK: - Floating Selection Button & Command Popover

@MainActor private struct SelectionBadgeView: View {
  let onPress: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovering = false

  var body: some View {
    Button(action: onPress) {
      Image(nsImage: MenuBarIcon.selectionMark)
        .renderingMode(.template)
        .foregroundStyle(scheme == .dark ? SettingsStyle.blush : SettingsStyle.cherry)
        .scaleEffect(hovering && !reduceMotion ? 1.06 : 1)
        .frame(width: SelectionButton.buttonSize, height: SelectionButton.buttonSize)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .liquidGlassSurface(in: Circle(), interactive: true)
    .overlay {
      Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 0.75).allowsHitTesting(false)
    }
    .onHover { hovering = $0 }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
    .help("Translate or rewrite with Pim")
    .accessibilityLabel("Translate or rewrite with Pim")
    .accessibilityIdentifier("ai.selection.button")
  }
}

@MainActor @Observable final class CommandPopoverModel {
  var offersCheck = false
  var bubbleSize: NSSize = NSSize(width: 236, height: 84)
  var arrowEdge: PopoverArrowEdge? = nil
  var arrowOffset: CGFloat = 0
}

@MainActor private struct CommandPopoverView: View {
  let model: CommandPopoverModel
  let onCommand: (ShortcutAction) -> Void

  private var shape: PopoverBubbleShape {
    PopoverBubbleShape(arrowEdge: model.arrowEdge, arrowOffset: model.arrowOffset)
  }

  var body: some View {
    let currentShape = shape
    HStack(spacing: 8) {
      commandTile(.rewrite, symbol: "square.and.pencil")
      commandTile(.translation, symbol: "translate")
      if model.offersCheck { commandTile(.check, symbol: "text.badge.checkmark") }
    }
    .padding(10)
    .padding(currentShape.contentInsets)
    .frame(width: model.bubbleSize.width, height: model.bubbleSize.height)
    .liquidGlassSurface(in: currentShape)
  }

  private func commandTile(_ action: ShortcutAction, symbol: String) -> some View {
    Button {
      onCommand(action)
    } label: {
      VStack(spacing: 5) {
        Image(systemName: symbol)
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(.primary)
        Text(action.floatingTitle)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(.primary)
      }
    }
    .buttonStyle(WritingToolsTileButtonStyle())
    .help(action.shortcutHelp)
    .accessibilityLabel(action.floatingTitle)
    .accessibilityIdentifier("ai.commands.\(action.rawValue)")
  }
}

@MainActor final class SelectionButton: NSObject {
  static let buttonSize: CGFloat = 26
  private static let popoverBodySize = NSSize(width: 236, height: 80)

  private let buttonPanel = AIFloatingPanel()
  private let menuPanel = AIFloatingPanel()
  private let popoverModel = CommandPopoverModel()
  private var source:
    (
      anchor: AIResultAnchor, selection: AccessibilityText.DragSelection?, isCurrent: () -> Bool
    )?
  var onCommand: (ShortcutAction, AIResultAnchor, CommandSession.Invocation) -> Void = { _, _, _ in
  }
  var onMenuVisibilityChange: () -> Void = {}
  var isMenuVisible: Bool { menuPanel.isVisible }

  override init() {
    super.init()
    menuPanel.dismiss = { [weak self] in self?.hideMenu() }
    buttonPanel.setAccessibilityIdentifier("ai.selection.window")
    menuPanel.setAccessibilityIdentifier("ai.commands.window")

    buttonPanel.host(SelectionBadgeView { [weak self] in self?.toggleMenu() })
    menuPanel.host(
      CommandPopoverView(model: popoverModel) { [weak self] action in
        self?.commandPressed(action)
      })
  }

  func show(
    _ anchor: AIResultAnchor, selection: AccessibilityText.DragSelection? = nil,
    isCurrent: @escaping () -> Bool = { true }
  ) {
    hideMenu()
    source = (anchor, selection, selection?.trackingValueChanges(isCurrent) ?? isCurrent)
    let size = NSSize(width: Self.buttonSize, height: Self.buttonSize)
    buttonPanel.present(bubbleFrame: anchor.place(size, pointsToSelection: false).frame)
  }

  func contains(_ point: NSPoint) -> Bool {
    buttonPanel.containsBubblePoint(point) || menuPanel.containsBubblePoint(point)
  }

  func hideMenu() {
    guard isMenuVisible else { return }
    menuPanel.hideImmediately()
    onMenuVisibilityChange()
  }

  func hide() {
    hideMenu()
    buttonPanel.hideImmediately()
    source = nil
  }

  private func toggleMenu() {
    if isMenuVisible {
      hideMenu()
      return
    }
    guard let anchor = currentSource()?.anchor else { return }
    let badge = AIResultAnchor(
      position: .selection, mouse: anchor.mouse, selection: buttonPanel.frame,
      visible: anchor.visible)
    popoverModel.offersCheck = Preferences.commandEnabled(.check)
    var body = Self.popoverBodySize
    if popoverModel.offersCheck { body.width += 112 }
    let placement = badge.place(body)
    popoverModel.arrowEdge = placement.arrowEdge
    popoverModel.arrowOffset = placement.arrowOffset
    popoverModel.bubbleSize = placement.frame.size
    menuPanel.present(bubbleFrame: placement.frame)
    onMenuVisibilityChange()
  }

  private func currentSource() -> (
    anchor: AIResultAnchor, selection: AccessibilityText.DragSelection?, isCurrent: () -> Bool
  )? {
    guard let source, source.isCurrent() else {
      hide()
      return nil
    }
    return source
  }

  private func commandPressed(_ action: ShortcutAction) {
    guard isMenuVisible, let source = currentSource() else { return }
    hideMenu()
    onCommand(
      action, source.anchor, .floating(original: source.selection, isCurrent: source.isCurrent))
  }
}
