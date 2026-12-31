import AppKit
import Observation
import SwiftUI
import TypingAssistantCore

/// The compact chooser keeps the external selection focused. Only an explicit draft needs a
/// key panel. Its editor accepts plain text, and never imports a rich attachment or a URL.
@MainActor private final class DraftTextView: NSTextView {
  var changed: (String) -> Void = { _ in }
  var onPaste: () -> Void = {}

  override func didChangeText() {
    super.didChangeText()
    changed(string)
  }

  override func paste(_ sender: Any?) { onPaste() }
}

private struct DraftEditor: NSViewRepresentable {
  let model: QuickInputModel
  let paste: () -> Void
  let mount: (NSTextView) -> Void

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = DraftTextView.scrollableTextView()
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    if let editor = scroll.documentView as? DraftTextView {
      editor.isRichText = false
      editor.importsGraphics = false
      editor.drawsBackground = false
      editor.font = AIResultWindow.resultFont
      editor.textColor = .labelColor
      editor.isAutomaticQuoteSubstitutionEnabled = false
      editor.isAutomaticDashSubstitutionEnabled = false
      editor.isAutomaticTextReplacementEnabled = false
      editor.isAutomaticTextCompletionEnabled = false
      editor.isAutomaticLinkDetectionEnabled = false
      editor.isAutomaticDataDetectionEnabled = false
      editor.isAutomaticSpellingCorrectionEnabled = false
      editor.isContinuousSpellCheckingEnabled = false
      editor.textContainerInset = NSSize(width: 6, height: 8)
      editor.setAccessibilityLabel("Text to translate or rewrite")
      editor.setAccessibilityIdentifier("ai.quick.input")
      editor.string = model.text
      editor.changed = { [weak model] in model?.edit($0) }
      editor.onPaste = paste
      mount(editor)
    }
    return scroll
  }

  func updateNSView(_ view: NSScrollView, context: Context) {
    guard let editor = view.documentView as? NSTextView, editor.string != model.text else { return }
    editor.string = model.text
    editor.scrollToBeginningOfDocument(nil)
  }
}

@MainActor @Observable private final class QuickAttachment {
  var arrow: AIResultAnchor.Placement?
  var moved = false
  var width: CGFloat = 388
  var heightLimit: CGFloat = .greatestFiniteMagnitude
  var expanded = false

  var shape: PopoverBubbleShape {
    PopoverBubbleShape(arrowEdge: arrow?.arrowEdge, arrowOffset: arrow?.arrowOffset ?? 0)
  }
}

@MainActor private struct QuickActionsView: View {
  let model: QuickInputModel
  let compact: Bool
  let selectionText: String?
  @State private var source: TranslationLanguage?
  @Environment(\.colorSchemeContrast) private var contrast
  private var width: CGFloat { attachment.width }
  let attachment: QuickAttachment
  let edit: () -> Void
  let choose: (ShortcutAction) -> Void
  let paste: () -> Void
  let close: () -> Void
  let copy: () -> Void
  let toggleExpanded: () -> Void
  let mount: (NSTextView) -> Void
  let mountResult: (UUID, NSScrollView) -> Void

  private var title: String {
    if model.phase == .failed { return model.action.floatingFailureTitle }
    if model.phase == .ready || model.phase == .generating { return model.action.floatingTitle }
    if model.needsTranslationTarget && model.options.target == nil {
      return "Choose a target language"
    }
    return "Quick Actions"
  }

  var body: some View {
    let shape = attachment.shape
    VStack(alignment: .leading, spacing: 0) {
      FloatingPanelHeader(
        title: title, modelName: model.answer?.modelName, identifier: "ai.quick", close: close
      ) {
        AnswerHeaderControls(
          identifier: "ai.quick",
          back: model.canGoBackToTranslation ? { model.backToTranslation() } : nil,
          rewrite: model.canRewriteTranslation
            ? (model.translationTone, { model.rewriteTranslation(tone: $0) }) : nil,
          retry: model.phase == .ready ? model.retry : nil)
        if model.phase == .editing && model.image != nil {
          Button("Copy Text", action: copy)
            .controlSize(.small)
            .disabled(!model.canRun)
            .accessibilityIdentifier("ai.quick.copyText")
        }
        if model.phase == .editing {
          Button("Paste", action: paste)
            .controlSize(.small).help("Paste text or an image (⌘V)")
            .accessibilityIdentifier("ai.quick.paste")
        }
        if !compact {
          PanelSizeButton(
            expanded: attachment.expanded, identifier: "ai.quick", action: toggleExpanded)
        }
      }
      if model.phase == .editing {
        editor.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 13)
      } else {
        PanelDivider()
        result
      }
    }
    .frame(width: width, alignment: .topLeading)
    .padding(shape.contentInsets)
    .fixedSize(horizontal: false, vertical: true)
    .liquidGlassSurface(in: shape)
  }

  @ViewBuilder private var result: some View {
    switch model.phase {
    case .editing: EmptyView()
    case .generating where !model.progress.preview.isEmpty:
      let progress = model.progress
      let preferred: CGFloat =
        attachment.expanded ? 360 : (progress.sourceLength < 240 ? 112 : 220)
      let chrome = AIAnswerView.headerHeight + AIAnswerView.textInset * 2 + 32
      StreamingResultView(
        progress: progress, action: model.action,
        textHeight: max(22, min(preferred, attachment.heightLimit - chrome)),
        onMount: { mountResult(progress.id, $0) }
      )
      .padding(.horizontal, 16).padding(.vertical, AIAnswerView.textInset)
    case .reading, .generating:
      ResultProgressView(
        caption: model.phase == .reading
          ? model.readingCaption : model.progress.caption(for: model.action)
      )
      .padding(.horizontal, 16).padding(.vertical, 14)
    case .failed:
      AIFailureView(
        message: model.error ?? "", identifier: "ai.quick",
        retry: { choose(model.action) }, edit: edit
      )
      .padding(.horizontal, 16).padding(.vertical, 12)
    case .ready:
      if let display = model.display {
        let id = model.progress.id
        let table =
          model.isScreenshot && model.action == .translation
          ? ScreenshotTable.presentation(display.content) : nil
        let content = table?.content ?? display.content
        let horizontalBar: CGFloat = (table?.width ?? 0) > width - 32 ? 12 : 0
        let maxBody = max(
          22, attachment.heightLimit - AIAnswerView.chrome(error: model.error) - horizontalBar)
        let size = AIResultWindow.measureTextHeight(
          content, width: max(width - 32, table?.width ?? 0), maxHeight: maxBody)
        AIAnswerView(
          id: id, display: display, content: content, textHeight: size.height + horizontalBar,
          isScrollable: size.scrollable, tableWidth: table?.width,
          translated: model.action == .translation, error: model.error, identifier: "ai.quick",
          actions: [
            AnswerAction(id: "copy", title: "Copy", perform: copy),
            AnswerAction(id: "edit", title: "Edit Input", perform: edit),
          ],
          compare: model.toggleComparison, compared: model.changed,
          mount: { mountResult(id, $0) })
      }
    }
  }

  private var editor: some View {
    VStack(alignment: .leading, spacing: 10) {
      if compact {
        editorBody
      } else {
        let available = max(48, attachment.heightLimit - editorChromeHeight)
        ScrollView {
          editorBody
        }
        .scrollDisabled(available >= editorBodyHeight)
        .frame(height: min(editorBodyHeight, available))
      }
      if let error = model.error { errorLabel(error) }
    }
  }

  private var editorGrowth: CGFloat { attachment.expanded ? 160 : 0 }
  private var editorBodyHeight: CGFloat { (model.image == nil ? 238 : 342) + editorGrowth }
  private var editorChromeHeight: CGFloat { model.error == nil ? 60 : 102 }

  private var editorBody: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !compact {
        if let image = model.image {
          Image(image, scale: 1, label: Text("Source image"))
            .resizable().scaledToFit().frame(maxWidth: .infinity).frame(height: 94)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        ZStack(alignment: .topLeading) {
          DraftEditor(model: model, paste: paste, mount: mount)
          if model.text.isEmpty {
            Text("Enter text or paste an image")
              .font(.system(size: 14)).foregroundStyle(.primary.opacity(0.84))
              .padding(.leading, 12).padding(.top, 8)
              .allowsHitTesting(false).accessibilityHidden(true)
          }
        }
        .frame(height: 108 + editorGrowth)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.15))
            .allowsHitTesting(false))
      }
      HStack(spacing: 8) {
        tile(.rewrite)
        tile(.translation)
        if model.choices.contains(.check) { tile(.check) }
      }
      .frame(height: 58)
      HStack(spacing: 12) {
        HStack(spacing: 5) {
          Text("Tone").frame(width: 32, alignment: .trailing)
          Picker(
            "Rewrite tone",
            selection: Binding(
              get: { model.options.tone },
              set: {
                model.options.tone = $0
                model.action = model.options.rewriteAfterTranslation ? .translation : .rewrite
              })
          ) {
            ForEach(RewriteTone.allCases, id: \.self) { Text($0.title(thai: false)).tag($0) }
          }
          .labelsHidden()
          .quickPicker()
          .accessibilityIdentifier("ai.quick.tone")
        }.frame(maxWidth: .infinity)
        HStack(spacing: 5) {
          Text("To").frame(width: 32, alignment: .trailing)
          TranslationTargetPicker(
            title: "Translate to",
            thai: false, source: source,
            preferredTarget: model.needsTranslationTarget ? nil : model.options.preferredTarget,
            target: Binding(
              get: { model.options.target },
              set: {
                model.options.target = $0
                model.action = .translation
              })
          )
          .quickPicker()
          .accessibilityIdentifier("ai.quick.target")
        }.frame(maxWidth: .infinity)
      }
      .font(.callout).controlSize(.small).frame(height: 24)
      .task(id: selectionText ?? model.text) {
        if !compact { try? await Task.sleep(for: .milliseconds(180)) }
        guard !Task.isCancelled else { return }
        let text = selectionText ?? model.text
        let language = await Task.detached(priority: .userInitiated) {
          TranslationRules.sourceLanguage(for: text)
        }.value
        if !Task.isCancelled { source = language }
      }
      Toggle(
        "Rewrite after translating",
        isOn: Binding(
          get: { model.options.rewriteAfterTranslation },
          set: {
            model.options.rewriteAfterTranslation = $0
            model.action = .translation
          })
      )
      .toggleStyle(.checkbox).controlSize(.small).frame(height: 18)
      .help("Translate, then rewrite in the selected tone. Review before replacing.")
      .accessibilityIdentifier("ai.quick.rewriteAfterTranslation")
    }
  }

  private func errorLabel(_ error: String) -> some View {
    Label(error, systemImage: "exclamationmark.circle")
      .font(.system(size: 12)).foregroundStyle(.primary)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("ai.quick.error")
  }

  private func tile(_ action: ShortcutAction) -> some View {
    let selected = model.action == action
    let enabled =
      (compact || model.canRun)
      && !(action == .translation && model.needsTranslationTarget && model.options.target == nil)
    return Button {
      choose(action)
    } label: {
      HStack(spacing: 6) {
        Text(
          action == .translation && model.options.rewriteAfterTranslation
            ? "Translate + Rewrite" : action.floatingTitle
        )
        .font(.system(size: 13, weight: .medium))
        if selected && enabled {
          Image(systemName: "return").font(.system(size: 11)).accessibilityHidden(true)
        }
      }
    }
    .buttonStyle(WritingToolsTileButtonStyle())
    .overlay {
      if selected && enabled {
        RoundedRectangle(cornerRadius: 12).strokeBorder(
          Color.accentColor.opacity(contrast == .increased ? 1 : 0.7), lineWidth: 1.5
        )
        .allowsHitTesting(false)
      }
    }
    .disabled(!enabled)
    .opacity(enabled ? 1 : 0.65)
    .help(action.shortcutHelp)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("ai.quick.\(action.rawValue)")
  }
}

extension View {
  @ViewBuilder fileprivate func quickPicker() -> some View {
    if #available(macOS 26, *) {
      buttonSizing(.flexible).frame(maxWidth: 112)
    } else {
      frame(maxWidth: 112, alignment: .trailing)
    }
  }
}

@MainActor final class QuickActionsWindow: NSObject, NSWindowDelegate {
  let panel: AIFloatingPanel
  private static let standardWidth: CGFloat = 388
  private static let standardHeight: CGFloat = 338
  private static let expandedWidth: CGFloat = 620
  private weak var resultScroll: NSScrollView?
  private var mountedResultID: UUID?
  private var translationReading: (id: UUID, position: PanelReadingPosition)?
  private let model: QuickInputModel
  private var anchor: AIResultAnchor?
  private let attachment = QuickAttachment()
  private enum FocusRequest { case editInput, failedPaste }
  private var savedSelection: NSRange?
  private var focusRequest: FocusRequest?
  private var editingLayout: (hasImage: Bool, error: String?)?
  private var wasWorking = false
  private var resizeQueued = false
  private var selection: CommandSession.QuickSelection?
  private var menuTracking: NotificationObservers?
  // A visible panel need not own the keyboard. A native picker temporarily owns it.
  private var picking = false
  private var keyboardMode: InputMonitor.QuickMode? {
    didSet { if !picking { onModeChange(keyboardMode) } }
  }
  private weak var editor: NSTextView?
  private let pasteboard: () -> NSPasteboard
  var onModeChange: (InputMonitor.QuickMode?) -> Void = { _ in }
  var onChoice: (ShortcutAction, CommandSession.QuickSelection, AIResultAnchor, AIOptions) -> Void =
    {
      _, _, _, _ in
    }
  var copyResult: @MainActor (String) -> Bool = { _ in false }
  var clipboardBusy: () -> Bool = { false }
  /// Whether the chooser over a selection of the other app has the keyboard.
  var onMenuKeyboardChange: (Bool) -> Void = { _ in }
  /// Runs the work once the other app reports the selection again.
  var whenKeyboardReturns: (CommandSession.QuickSelection, @escaping () -> Void) -> Void = {
    $1()
  }
  var onAnnounce: (_ text: String, _ interrupts: Bool) -> Void = { _, _ in }
  private var announced: String?
  /// The user moved the keyboard into the chooser. Until then the other app keeps it.
  private var menuHasKeyboard = false
  /// What `onMenuKeyboardChange` said last. Paste turns the chooser into a draft in between.
  private var reportedMenuKeyboard = false

  var isVisible: Bool { panel.isVisible }
  var isMenu: Bool { isVisible && selection != nil }
  var ownsKeyboard: Bool { isVisible && (keyboardMode != nil || picking) }
  private var hasContent: Bool {
    isVisible && !isMenu && (model.phase != .editing || !model.text.isEmpty || model.image != nil)
  }
  /// Work that another command must not replace.
  var hasDraft: Bool { hasContent && model.isUserInput }
  private var isSetAside = false
  func contains(_ point: NSPoint) -> Bool { panel.containsBubblePoint(point) }

  init(
    model: QuickInputModel, panel: AIFloatingPanel = AIFloatingPanel(),
    pasteboard: @escaping () -> NSPasteboard = { .general }
  ) {
    self.model = model
    self.panel = panel
    self.pasteboard = pasteboard
    super.init()
    panel.delegate = self
    panel.headerDragEnded = { [weak self] in self?.resize() }
    panel.mayTakeKeyboardBack = { [weak self] in self?.isMenu == false }
    panel.title = "Quick Actions"
    panel.setAccessibilityRole(.window)
    panel.setAccessibilityIdentifier("ai.quick.window")
    panel.dismiss = { [weak self] in self?.dismissOnEscape() }
    panel.handleKeyDown = { [weak self] event in self?.handleEditorKey(event) ?? false }
    model.changed = { [weak self] in self?.scheduleResize() }
    menuTracking = panel.observeMenuTracking { [weak self] opened in
      guard let self else { return }
      self.picking = opened
      self.onModeChange(opened ? .picking : self.keyboardMode)
    }
  }

  @discardableResult func show(
    preferred: ShortcutAction, selection: CommandSession.QuickSelection?, anchor: AIResultAnchor?,
    bundle: String? = nil
  ) -> Bool {
    if hasContent, selection == nil {
      if model.phase == .editing && preferred != .quickActions { model.action = preferred }
      focusDraft()
      return true
    }
    // A late language chooser must not replace an empty draft that the user went back into.
    guard !hasDraft, selection == nil || !panel.isKeyWindow else { return false }
    guard
      let anchor = anchor
        ?? AIResultAnchor.capture(
          position: .mouse, mouse: NSEvent.mouseLocation, selection: nil)
    else { return false }
    model.reset(preferred: preferred, bundle: bundle)
    translationReading = nil
    mountedResultID = nil
    model.needsTranslationTarget = preferred == .translation && selection != nil
    self.anchor = anchor
    attachment.moved = false
    savedSelection = nil
    focusRequest = nil
    self.selection = selection
    mount()
    return true
  }

  func translateScreenshot(_ image: CGImage, anchor: AIResultAnchor, bundle: String? = nil) {
    guard !hasDraft else {
      CommandTrace.current?.next(.ocr).end(.draftOpen)
      return
    }
    hide()
    self.anchor = anchor
    model.translateScreenshot(image, bundle: bundle)
    mount()
  }

  func openInput(
    _ text: String, for action: ShortcutAction, options: AIOptions, anchor: AIResultAnchor?,
    bundle: String?, runImmediately: Bool = false
  ) {
    guard !hasDraft else { return }
    hide()
    show(preferred: action, selection: nil, anchor: anchor, bundle: bundle)
    guard self.anchor != nil else { return }
    model.edit(text, byUser: !runImmediately)
    model.options = options
    if runImmediately { model.run(action) }
  }

  /// Clear the screen without losing the draft or answer, for a capture that can still be
  /// cancelled or an app where the assistant is off.
  func setAside(stoppingWork: Bool = false) {
    guard !isSetAside else { return }
    guard isVisible, !isMenu else {
      hide()
      return
    }
    if stoppingWork {
      model.beginPaste()
      guard hasContent else { return hide() }
    }
    isSetAside = true
    // A hidden panel is not told that its menu closed.
    picking = false
    keyboardMode = nil
    panel.hideImmediately()
  }

  func bringBack() {
    guard isSetAside else { return }
    isSetAside = false
    resize()
  }

  private func mount() {
    guard let anchor else { return }
    let compact = selection != nil
    // The chooser can replace an empty draft that is still on screen.
    if compact { panel.refuseKeyboard() }
    attachment.expanded = false
    panel.pendingReading = nil
    let width = min(Self.standardWidth, anchor.visible.width - 32)
    attachment.width = width
    attachment.heightLimit = min(Self.standardHeight, anchor.visible.height - 20)
    attachment.arrow = compact ? anchor.place(NSSize(width: width, height: 180)) : nil
    let view = QuickActionsView(
      model: model, compact: compact, selectionText: selection?.text,
      attachment: attachment, edit: { [weak self] in self?.editInput() },
      choose: { [weak self] in self?.choose($0) }, paste: { [weak self] in self?.paste() },
      close: { [weak self] in self?.hide() }, copy: { [weak self] in self?.copy() },
      toggleExpanded: { [weak self] in self?.toggleExpanded() },
      mount: { [weak self] in self?.editor = $0 },
      mountResult: { [weak self] id, scroll in
        guard let self else { return }
        self.resultScroll = scroll
        self.mountedResultID = id
        DispatchQueue.main.async { [weak self, weak scroll] in self?.panel.focusText(scroll) }
        if self.translationReading?.id == id { self.scheduleResize() }
        if self.panel.pendingReading?.id == id {
          DispatchQueue.main.async { [weak self] in self?.restoreExpandedReadingPosition() }
        }
      })
    panel.host(view, sizingOptions: [.intrinsicContentSize])
    resize()
    if compact {
      keyboardMode = .menu
      announceChooser()
    } else {
      focusDraft()
      // A screenshot is being read before its panel is up.
      announceState()
    }
  }

  private func announceChooser() {
    onAnnounce(
      Announcement.chooser(
        model.action, needsTarget: model.needsTranslationTarget && model.options.target == nil),
      false)
  }

  /// Say each new state once. The panel redraws more often than it changes.
  private func announceState() {
    guard isVisible else { return }
    let id = model.progress.id
    let state: (key: String, text: String, interrupts: Bool)? =
      switch model.phase {
      case .editing: model.error.map { ("error \($0)", $0, true) }
      case .reading: ("reading", Announcement.reading, false)
      case .generating: ("progress \(id)", Announcement.progress(model.action), false)
      case .failed: ("failed \(id) \(model.error ?? "")", model.error ?? "", true)
      case .ready:
        if let error = model.error {
          ("error \(id) \(error)", error, true)
        } else {
          (
            "answer \(id)",
            Announcement.answer(
              model.answer?.text ?? "", for: model.action,
              entry: panel.isKeyWindow
                ? nil : .quickActions(Preferences.shortcut(.quickActions))), false
          )
        }
      }
    guard state?.key != announced else { return }
    announced = state?.key
    if let state { onAnnounce(state.text, state.interrupts) }
  }

  /// Tone, target language and Rewrite after translating have no key of their own.
  private func enterMenu() {
    guard isMenu else { return }
    menuHasKeyboard = true
    panel.takeKeyboard()
    keyboardMode = .editor
  }

  private func focusDraft() {
    // Becoming key can synchronously deliver a queued Paste and release the editor for arrows.
    if model.phase == .editing, let editor { panel.makeFirstResponder(editor) }
    panel.takeKeyboard()
    panel.focusText(resultScroll)
    keyboardMode = .editor
  }

  private func scheduleResize() {
    announceState()
    if let id = model.suspendedTranslationID, id == mountedResultID, translationReading == nil,
      let position = PanelReadingPosition(resultScroll)
    {
      translationReading = (id, position)
    } else if model.suspendedTranslationID == nil,
      !model.canRewriteTranslation || model.progress.id != translationReading?.id
    {
      translationReading = nil
    }
    if focusRequest == .failedPaste, model.phase == .editing, model.error == nil {
      focusRequest = nil
    }
    // The editor scrolls internally and is always the same height while typing.
    if model.phase == .editing, let editingLayout, focusRequest == nil,
      editingLayout.hasImage == (model.image != nil), editingLayout.error == model.error
    {
      return
    }
    guard !resizeQueued else { return }
    resizeQueued = true
    DispatchQueue.main.async { [weak self] in
      self?.resizeQueued = false
      self?.resize()
    }
  }

  private var currentAnchor: AIResultAnchor? {
    guard let anchor else { return nil }
    return attachment.moved
      ? anchor.moved(to: panel.frame, visible: panel.screen?.visibleFrame) : anchor
  }

  func windowDidMove(_ notification: Notification) { panel.onPlacementChange() }
  func windowDidResize(_ notification: Notification) { panel.onPlacementChange() }

  func windowWillMove(_ notification: Notification) {
    attachment.moved = true
    attachment.arrow = nil
  }

  private func toggleExpanded() {
    guard selection == nil else { return }
    panel.captureReading(id: mountedResultID, from: resultScroll)
    attachment.expanded.toggle()
    resize()
  }

  private func restoreExpandedReadingPosition() {
    panel.restoreReading(
      id: mountedResultID, from: resultScroll, layout: true)
  }

  private func resize() {
    guard !isSetAside, let anchor = currentAnchor, let host = panel.contentView else { return }
    editingLayout = model.phase == .editing ? (model.image != nil, model.error) : nil
    let working = model.phase == .reading || model.phase == .generating
    if working, !wasWorking {
      attachment.expanded = false
      panel.pendingReading = nil
    }
    wasWorking = working
    if selection == nil {
      let expanded = attachment.expanded
      attachment.width = min(
        expanded ? Self.expandedWidth : Self.standardWidth, anchor.visible.width - 32)
      let limit: CGFloat =
        expanded
        ? (model.phase == .editing ? 640 : 520)
        : (model.phase == .editing ? 460 : Self.standardHeight)
      attachment.heightLimit = min(limit, anchor.visible.height - 20)
    }
    host.layoutSubtreeIfNeeded()
    let body = host.fittingSize
    let frame =
      attachment.arrow?.frame
      ?? anchor.place(
        body, pointsToSelection: false,
        reservingSize: NSSize(width: body.width, height: attachment.expanded ? 640 : 400)
      ).frame
    panel.present(bubbleFrame: frame)
    if let reading = translationReading, model.canRewriteTranslation,
      model.progress.id == reading.id, mountedResultID == reading.id,
      let resultScroll, resultScroll.window === panel
    {
      reading.position.restore(in: resultScroll)
      translationReading = nil
    }
    restoreExpandedReadingPosition()
    if focusRequest != nil, model.phase == .editing, let editor, editor.window === panel,
      panel.makeFirstResponder(editor)
    {
      focusRequest = nil
      if let savedSelection, NSMaxRange(savedSelection) <= editor.string.utf16.count {
        editor.setSelectedRange(savedSelection)
        editor.scrollRangeToVisible(savedSelection)
      }
    }
  }

  private func editInput() {
    guard model.phase == .ready || model.phase == .failed else { return }
    focusDraft()
    focusRequest = .editInput
    model.edit(model.text)
  }

  @discardableResult func dismissOnEscape(selectionActive: Bool = false) -> Bool {
    guard isVisible, !selectionActive || keyboardMode != nil else { return false }
    if !model.cancelTranslationRewrite() { hide() }
    return true
  }

  func hide() {
    guard anchor != nil else { return }
    anchor = nil
    isSetAside = false
    attachment.arrow = nil
    attachment.moved = false
    attachment.expanded = false
    savedSelection = nil
    translationReading = nil
    panel.pendingReading = nil
    mountedResultID = nil
    focusRequest = nil
    editingLayout = nil
    wasWorking = false
    announced = nil
    if menuHasKeyboard, panel.isKeyWindow { NSApp.returnKeyboardUnlessPanelOpens() }
    reportMenuKeyboard(false)
    menuHasKeyboard = false
    selection = nil
    model.reset()
    panel.hideImmediately()
    panel.contentView = nil
    editor = nil
    picking = false
    keyboardMode = nil
  }

  func releaseMenuKeys() {
    if keyboardMode == .menu { keyboardMode = nil }
  }

  func targetChanged() {
    // Activating an app resets the event tap's key routing, even if the panel kept focus.
    guard isVisible else { return }
    keyboardMode = panel.isKeyWindow && (!isMenu || menuHasKeyboard) ? .editor : nil
  }

  func dropDisabledChoice() {
    if isVisible { model.dropDisabledChoice() }
  }

  /// A new listener has lost the panel's keys. A chooser without them must not stay open, because
  /// its Return would replace the selected text in the app behind it.
  func listenerRestarted() {
    targetChanged()
    if isMenu && keyboardMode == nil { hide() }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    if isVisible && (!isMenu || menuHasKeyboard) { keyboardMode = .editor }
    if isMenu && menuHasKeyboard { reportMenuKeyboard(true) }
  }

  func windowDidResignKey(_ notification: Notification) {
    reportMenuKeyboard(false)
    if keyboardMode == .editor { keyboardMode = nil }
  }

  private func reportMenuKeyboard(_ inside: Bool) {
    guard inside != reportedMenuKeyboard else { return }
    reportedMenuKeyboard = inside
    onMenuKeyboardChange(inside)
  }

  func handle(_ key: InputMonitor.QuickKey) {
    guard isVisible else { return }
    switch key {
    case .paste: paste()
    case .enter: enterMenu()
    case .left, .right:
      guard model.phase == .editing else { return }
      model.moveChoice(forward: key == .right)
      onAnnounce(model.action.title, false)
    case .confirm:
      if model.phase == .editing || model.phase == .failed { choose(model.action) }
    }
  }

  @discardableResult func shortcut(_ action: ShortcutAction) -> Bool {
    guard isVisible, action == .quickActions || keyboardMode != nil else { return false }
    if action == .quickActions {
      if isMenu {
        panel.orderFrontRegardless()
        if !panel.isKeyWindow {
          keyboardMode = .menu
          announceChooser()
        }
      } else {
        focusDraft()
      }
    } else if isMenu || model.canRun {
      choose(action)
    } else if model.phase == .editing {
      model.action = action
    }
    return true
  }

  private func choose(_ action: ShortcutAction) {
    guard let anchor = currentAnchor else { return }
    if action == .translation && model.needsTranslationTarget && model.options.target == nil {
      // The To menu is the only way on, and nobody can reach it while the other app has the keys.
      enterMenu()
      return
    }
    if let selection {
      let options = model.options
      let hadKeyboard = menuHasKeyboard && panel.isKeyWindow
      hide()
      let run = { [onChoice] in onChoice(action, selection, anchor, options) }
      if hadKeyboard { whenKeyboardReturns(selection, run) } else { run() }
    } else {
      if model.phase == .editing { savedSelection = editor?.selectedRange() }
      model.run(action)
    }
  }

  private func paste() {
    if selection != nil {
      selection = nil
      model.needsTranslationTarget = false
      mount()
    }
    if model.phase == .generating && model.suspendedTranslationID == nil {
      focusRequest = .failedPaste
    }
    // The first paste gives focus back to the commands, so a second one finds the editor inactive.
    let insertsIntoDraft =
      editor === panel.firstResponder
      || (model.phase == .editing && model.hasTypedText && editor?.string == model.text)
    model.beginPaste()
    do {
      guard !clipboardBusy() else { throw QuickInput.Failure.busy }
      let input = try QuickInput.read(pasteboard())
      if case .text(let value) = input, let editor, insertsIntoDraft,
        !editor.string.isEmpty, editor.selectedRange().length < editor.string.utf16.count
      {
        editor.insertText(value, replacementRange: editor.selectedRange())
        model.diagnostics.paste()
      } else {
        if case .image = input, let editor, editor === panel.firstResponder {
          savedSelection = editor.selectedRange()
          focusRequest = .failedPaste
        }
        model.paste(input)
      }
      panel.makeFirstResponder(nil)
    } catch {
      let failure = error as? QuickInput.Failure ?? .unavailable
      model.diagnostics.paste(failure)
      model.report(failure)
    }
  }

  private func handleEditorKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
    if flags == .command && event.keyCode == 9 {
      if !event.isARepeat { paste() }
      return true
    }
    guard flags.isEmpty, editor?.hasMarkedText() != true else { return false }
    switch event.keyCode {
    case 53: dismissOnEscape()
    case 36, 76:
      if !event.isARepeat && (model.phase == .editing || model.phase == .failed) {
        choose(model.action)
      }
    case 123, 124:
      guard model.phase == .editing, panel.firstResponder !== editor else { return false }
      handle(event.keyCode == 123 ? .left : .right)
    default: return false
    }
    return true
  }

  private func copy() {
    let text: String
    if model.phase == .editing && model.image != nil && model.canRun {
      text = model.text
    } else if let answer = model.answer {
      text = answer.text
    } else {
      return
    }
    let trace = model.diagnostics.beginCopy(textOnly: model.phase == .editing)
    guard !clipboardBusy() else {
      trace?.end(.busy)
      model.report(.busy)
      return
    }
    if copyResult(text) {
      trace?.end(.copied)
      hide()
    } else {
      trace?.end(.copyFailed)
      model.report(.copyFailed)
    }
  }
}
