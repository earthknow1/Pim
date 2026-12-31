import AppKit
import ApplicationServices
import Carbon
import OSLog
import TypingAssistantCore
import notify

@MainActor struct InputRecovery {
  enum Trigger { case request, poll }
  private var wasTrusted = false
  /// Polls in a row that found no working listener although Pim should hear the keys.
  private var missedPolls = 0

  /// `AXIsProcessTrusted` can stay true after a revoke, so a new grant may not look like a change.
  mutating func retryOnNextPoll() { wasTrusted = false }

  mutating func enable(
    _ input: InputMonitor, on trigger: Trigger, access: @autoclosure () -> ControlAccess,
    running: @autoclosure () -> Bool, bundle: @autoclosure () -> String?, start: () -> Bool,
    stop: () -> Void
  ) -> String? {
    if trigger == .poll {
      let previous = wasTrusted
      let access = access()
      wasTrusted = access == .allApps
      let runs = running()
      if !wasTrusted, runs {
        stop()
        return S.accessProblem(access)
      }
      // Time without permission or on pause must not use up the one new start.
      let expected = previous && wasTrusted && !input.paused
      missedPolls = runs || !expected ? 0 : missedPolls + 1
      // macOS can end a listener without telling Pim, but one that was only slow comes back by
      // itself. Try only once, so that a start that does not help is not repeated every second.
      let ended = missedPolls == 2
      guard wasTrusted, !input.paused, !runs, !previous || ended else { return nil }
    } else {
      missedPolls = 0
    }

    let bundle = bundle()
    input.activateApp(enabled: Preferences.assistantEnabled(in: bundle), bundle: bundle)
    let before = access()
    wasTrusted = before == .allApps
    guard wasTrusted else { return S.accessProblem(before) }
    guard running() || start() else {
      let after = access()
      wasTrusted = after == .allApps
      return wasTrusted ? S.stopped.s : S.accessProblem(after)
    }
    if trigger == .request && input.paused { input.paused = false }
    return S.ready.s
  }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let models = LocalModelStore()
  private lazy var ai = AIService(
    localModels: models, automaticTranslation: { Preferences.modelMode() != .custom },
    selectedModel: { [models] in models.selectedID(for: $0) })
  private let resultWindow = AIResultWindow()
  private let selectionButton: SelectionButton
  private let ocrPreparation = OCRPreparation()
  private let captureText: CaptureText
  private let messages: MessageLog
  private let spokenResult: SpokenResult
  private let sounds: DictationSounds
  private let screenshot: ScreenshotCapture
  private lazy var quickActions: QuickActionsWindow = {
    let model = QuickInputModel(
      models: models, diagnose: { $0.record() },
      count: { action, status in
        UsageCount.record(
          action: action, method: .clipboardFree, bundle: Preferences.ownBundle, status: status)
      }
    ) { [commands] command, text, options in
      await commands.generateAI(command, source: text, settings: Settings(ai: options))
    }
    let window = QuickActionsWindow(model: model)
    window.copyResult = Self.copyResult
    window.clipboardBusy = { [weak self] in self?.compatibility.clipboardCaptureInFlight ?? true }
    window.onModeChange = { [weak self] mode in
      self?.input.quickMode = mode
      self?.refreshCommandRouting()
    }
    window.onChoice = { [weak self] action, selection, anchor, options in
      guard let self, !input.suspended, Preferences.aiEnabled(), ownAppIsFrontmost == false else {
        return
      }
      session.handle(
        action, settings: Settings(ai: options), anchor: anchor, invocation: .choice(selection))
    }
    window.onMenuKeyboardChange = { [weak self] in self?.panelKeyboardChanged($0) }
    window.whenKeyboardReturns = { [weak self] in self?.keyboardReturn.start(for: $0, then: $1) }
    window.onAnnounce = { [weak self] in self?.messages.say($0, interrupts: $1) }
    return window
  }()
  private lazy var keyboardReturn: KeyboardReturn = {
    let keyboardReturn = KeyboardReturn()
    keyboardReturn.isBack = { [weak self] choice in
      guard let self, ownAppIsFrontmost == false else { return false }
      return FocusedElement.withInputBudget {
        // Looking for the selection forgets the field of an app that reports no focus yet.
        field.focusedFieldSupport != .none && session.showsSource(of: choice)
      }
    }
    keyboardReturn.onFinish = { [weak self] in self?.session.panelReturnedKeyboard() }
    keyboardReturn.onHoldingChange = { [weak self] in self?.refreshCommandRouting() }
    return keyboardReturn
  }()
  private var selectionRefresh: Task<Void, Never>?

  private let field = AccessibilityText(fixesEveryWebLine: Preferences.fixesEveryWebLine())
  private let input: InputMonitor
  private lazy var labs: LabsSuggestions = {
    var parts = SuggestionSession.Parts()
    parts.commands = commands
    parts.beginAcceptance = { [weak self] in
      CommandTrace.line(app: self?.input.activeBundle) { $0.record() }
    }
    parts.uncertain = { [weak self] in
      self?.messages.post(
        Localized(
          "ตรวจผลการแก้ไม่ได้ โปรดตรวจข้อความก่อนพิมพ์ต่อ",
          "Pim couldn’t verify the edit. Check the text before continuing."
        ).s, .problem)
    }
    return LabsSuggestions(input: input, parts: parts)
  }()
  private var voiceStatus: VoiceStatus? { didSet { contextCheck.update() } }
  private lazy var voicePanel = VoiceStatusPanel()
  /// Not `field`: a command that looks at another field would end the Undo of a dictation.
  private let voiceField = AccessibilityText(
    forDictation: true, fixesEveryWebLine: Preferences.fixesEveryWebLine())
  private lazy var voiceUnderline = VoiceUnderline()
  private lazy var voice = VoiceController(
    field: voiceField, speech: VoiceSpeechSession(),
    latestEdit: { [weak self] in self?.input.voiceEditTime },
    mayWrite: { [weak self] in
      guard let self else { return false }
      return input.voiceIsActive && canDictate
    },
    record: { $0.record() },
    statusChanged: { [weak self] status in
      guard let self else { return }
      voiceStatus = status
      if status == nil {
        input.resetVoice()
        voiceUnderline.update(nil)
      }
      refreshIndicator()
      voicePanel.update(
        status, sourceWindow: FocusedElement.withInputBudget { field.focusedWindowFrame })
    },
    failure: { [weak self] error in self?.session.showNotice(error.message.s) }, sounds: sounds)
  private lazy var compatibility = CompatibilityController(
    environment: .init(hasPendingKeyOrClick: { [weak input] in
      input?.hasPendingKeyOrClick == true
    }))
  private lazy var commands = CommandController(
    field: field,
    generateResponse: { [ai] command, selection, settings in
      try await ai.perform(command, text: selection, options: settings.ai)
    })
  private(set) lazy var settingsWindow = SettingsWindow(models: models)
  private lazy var tutorial = Tutorial(ai: ai)
  private var item: NSStatusItem!
  private let stateItem = NSMenuItem()
  private let messageItem = NSMenuItem()
  private lazy var pauseItem = menuItem(#selector(togglePause))
  private lazy var floatingButtonItem = menuItem(#selector(toggleSelectionButton))
  private lazy var suggestItem = menuItem(#selector(toggleSuggest))
  private lazy var autoFixItem = menuItem(#selector(toggleAutoFix))
  private lazy var tutorialItem = menuItem(#selector(showTutorial))
  private lazy var settingsItem = menuItem(#selector(showSettings), key: ",")
  private lazy var quickItem = menuItem(#selector(openQuickActions))
  private let commandSeparator = NSMenuItem.separator()
  private lazy var captureItem = menuItem(#selector(startCaptureText))
  private lazy var translateItem = menuItem(#selector(translateScreenshot))
  private lazy var appItem = menuItem(#selector(toggleAppAssistant))
  private var menuTarget: NSRunningApplication?
  private lazy var quitItem = menuItem(#selector(quit), key: "q")
  private var indicatorState: MenuBarIcon?
  private var darkMenuBar = false
  private var menuBarShapes = false
  private var timers: [Timer] = []
  private lazy var contextCheck: RepeatingCheck = RepeatingCheck(
    every: 0.15,
    while: { [weak self] in
      guard let self else { return false }
      return voiceStatus != nil || session.mayNeedContextValidation
    }, check: { [weak self] in self?.validateContext() })
  private var workspaceObservers: NotificationObservers?
  private var keyboardObserver: NotificationObservers?
  private lazy var appKeyboard = AppKeyboardSession(
    paused: { [input] in !input.isRunning || input.paused })
  private var notice: NSPanel? {
    willSet { dismissNoticePanel(notice, animated: newValue == nil) }
  }
  private lazy var session = CommandSession(
    commands: commands, compatibility: compatibility,
    retype: RetypeController(
      enabled: { [weak input] in input?.suspended == false },
      hasPendingInput: { [weak input] in input?.hasPendingInput == true }),
    prepareTarget: { [field] in await field.warmFocusAsync() },
    prepareLayout: { [field] in await field.warmFocusAsync(forLayout: true) },
    clearWarmedFocus: { [field] in field.clearWarmedFocus() },
    target: { [weak self] in self?.commandTarget($0) },
    canRewriteTranslation: { [weak input] in input?.allowsCommand(.rewrite) == true },
    resultMode: { [weak input] in Preferences.resultMode($0, in: input?.activeBundle) },
    showsNotice: { Preferences.showsNotice($0) },
    copyResult: AppDelegate.copyResult,
    emit: { [weak self] in self?.present($0) },
    onActiveWorkChange: { [weak self] in
      self?.input.hasActiveSessionWork = $0
      self?.contextCheck.update()
      self?.refreshCommandRouting()
    },
    diagnose: { $0.record() },
    count: { action, target, status in
      UsageCount.record(action: action, target: target, status: status)
    },
    countMistakes: { MistakeCount.add($0) },
    takeBackMistakes: { MistakeCount.takeBack($0) },
    pasted: { [field] in field.noteUnconfirmedWrite(in: $0) })
  private lazy var resultRecovery = AIResultRecovery(
    quickActions: quickActions, session: session, models: models,
    canUseAI: { [weak self] in
      guard let self else { return false }
      return !input.suspended && Preferences.aiEnabled()
    })

  private var terminationSource: DispatchSourceSignal?
  private let lifecycle = Logger(subsystem: "dev.earthknow.TypingAssistant", category: "lifecycle")

  init(
    input: InputMonitor = InputMonitor(), selectionButton: SelectionButton = SelectionButton(),
    captureText: CaptureText = CaptureText(), messages: MessageLog = MessageLog(),
    spokenResult: SpokenResult = SpokenResult(), sounds: DictationSounds = DictationSounds(),
    screenshot: ScreenshotCapture = ScreenshotCapture()
  ) {
    self.messages = messages
    self.spokenResult = spokenResult
    self.sounds = sounds
    self.input = input
    self.selectionButton = selectionButton
    self.captureText = captureText
    self.screenshot = screenshot
    super.init()
    connectScreenshot()
    spokenResult.maySpeak = { [weak self] in
      guard let self else { return false }
      return input.canInterruptSpeech && voiceStatus == nil
    }
    captureText.canCopy = { [weak self] in self?.canCaptureScreenshot(.captureText) == true }
    captureText.allowsCommit = { [weak input] in input?.allowsScreenCopy($0) == true }
    captureText.clipboardBusy = { [weak self] in
      self?.compatibility.clipboardCaptureInFlight ?? true
    }
    captureText.onChange = { [weak self] in
      guard let self else { return }
      if let status = self.captureText.status, status != .reading {
        // The outcome is only drawn beside the P.
        messages.keep(status.help, status.kind)
        sayWithoutWindow(Announcement.spoken(status.help), interrupts: status.kind == .problem)
      }
      refreshIndicator()
      updateEscapeCapture()
    }
    selectionButton.onMenuVisibilityChange = { [weak self] in self?.updateEscapeCapture() }
  }

  private func connectScreenshot() {
    input.onDismissAI = { [weak self] in
      guard let self else { return }
      spokenResult.stop()
      if screenshot.isActive || captureText.isReading {
        cancelScreenCapture()
        return
      }
      keyboardReturn.dropWork()
      if quickActions.dismissOnEscape(selectionActive: session.canDismissAI) { return }
      if session.cancelTranslationRewrite() { return }
      session.dismissAIResult()
      selectionButton.hideMenu()
      refreshCommandRouting()
    }
    input.onCaptureWindow = { [weak self] in
      self?.spokenResult.stop()
      self?.screenshot.captureFrontWindow()
    }
    screenshot.onAwaitingRegion = { [weak self] waits in
      guard let self else { return }
      input.awaitsRegion = waits
      if waits {
        // A menu command that VoiceOver or Voice Control presses sends no key, and the suggestion
        // line must not end up in the picture.
        input.note(.interruption)
        updateEscapeCapture()
        sayWithoutWindow(Announcement.capture(copying: screenshot.destination.copiesText))
      } else {
        // The keys it names belong to the app again.
        spokenResult.stop()
      }
    }
    screenshot.onNoWindow = { [weak self] in self?.sayWithoutWindow($0) }
    screenshot.frontWindow = { [field] ignored in
      let front = FocusedElement.withInputBudget {
        field.focusedWindow.map { ($0, field.hasKeyboard($0.element, of: $0.pid)) }
      }
      guard let (window, hasKeyboard) = front else { return nil }
      return FrontWindow(
        window, hasKeyboard: hasKeyboard, in: await FrontWindow.list(), ignoring: ignored)
    }
    screenshot.isPanning = { [weak input] in input?.panningScreenText == true }
    screenshot.onSelectingText = { [weak input] in input?.selectingScreenText = $0 }
    screenshot.canCapture = { [weak self] in
      guard let self else { return false }
      return canCaptureScreenshot(screenshot.destination.action)
    }
    screenshot.onAbandon = { [weak self] in
      guard let self, !screenshot.destination.copiesText else { return }
      models.cancelPreload()
      quickActions.bringBack()
    }
    screenshot.onEnd = { [weak self] in self?.refreshCommandRouting() }
    screenshot.onImage = { [weak self] image, anchor in
      guard let self else { return }
      quickActions.translateScreenshot(image, anchor: anchor, bundle: input.activeBundle)
    }
    screenshot.onTextImage = { [weak self] image, revision, trace in
      self?.captureText.read(image, since: revision, trace: trace)
    }
    screenshot.onError = { [weak self] windowChanged in
      guard let self else { return }
      if screenshot.destination.copiesText {
        captureText.show(windowChanged ? .windowChanged : .readFailed)
        return
      }
      session.showNotice(
        windowChanged
          ? S.windowChanged.s
          : Localized(
            "จับภาพไม่ได้ ตรวจสิทธิ์บันทึกหน้าจอของ Pim แล้วลองอีกครั้ง",
            "Couldn’t capture the area. Check Pim’s Screen Recording permission and try again."
          ).s)
    }
  }

  private static func copyResult(_ text: String) -> Bool {
    let board = NSPasteboard.general
    _ = board.prepareHostOnlyCopy()
    return board.setString(text, forType: .string)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    AXUIElementSetMessagingTimeout(
      AXUIElementCreateSystemWide(), FocusedElement.messagingTimeout)
    signal(SIGTERM, SIG_IGN)
    let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    termination.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    termination.resume()
    terminationSource = termination

    removeUnusedDownloads()
    CapsLockDelay.startObserving(setting: settingsWindow.model.capsSetting)
    // The permission window marks the first launch later on.
    CapsLockDelay.start(
      enabled: Preferences.capsLockNoDelay, ranBefore: !PermissionSetup.firstLaunch())

    installMainMenu()
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.menu = makeStatusMenu()
    // Wait for the user to finish changing model assignments before reclaiming storage.
    settingsWindow.onClose = { [weak self] in self?.removeUnusedDownloads() }

    input.voiceFieldContains = { [weak self] point in
      FocusedElement.withInputBudget { self?.voiceField.focusedFieldFrame?.contains(point) == true }
    }
    input.onVoice = { [weak self] action in
      guard let self else { return }
      if action.startsSession {
        spokenResult.stop()
        guard canDictate, session.prepareForVoice() else {
          input.resetVoice()
          return
        }
        dismissSelectionButton()
      }
      voice.handle(action, preferences: Preferences.voice())
      if action == .edit { voiceUnderline.update(nil) }
      if action.startsSession && !voice.isActive && voice.startFailure == nil {
        session.showNotice(
          Localized(
            "วางเคอร์เซอร์ในช่องที่แก้ไขได้โดยไม่เลือกข้อความ",
            "Place the cursor in an editable field without selecting text."
          ).s)
      }
    }
    input.onBusyNotice = { [weak self] in self?.session.setBusyNotice($0) }
    input.onActionAtPoint = { [weak self] action, point, captureID in
      self?.spokenResult.stop()
      self?.runCommand(
        action, mouse: Self.appKitPoint(point), invocation: .shortcut, captureID: captureID)
      if action.isAI || action.isScreenCapture { self?.refreshCommandRouting() }
    }
    input.onQuickKey = { [weak self] key in
      guard let self, quickActions.isVisible, !input.suspended else { return }
      quickActions.handle(key)
    }
    input.onSelectionDragEnded = { [weak self] drag in
      self?.queueSelectionButton(after: drag)
    }
    input.onScrollAfterDrag = { [weak self] in self?.dismissSelectionButton() }
    resultWindow.onCopy = { [weak self] in self?.session.copyAIResult() }
    resultWindow.onReplace = { [weak self] id in
      _ = self?.session.scheduleAIReplacement(for: id)
    }
    resultWindow.onDismiss = { [weak self] in self?.session.dismissAIResult() }
    resultWindow.onEscape = { [weak self] in
      guard let self, !session.cancelTranslationRewrite() else { return }
      session.dismissAIResult()
    }
    resultWindow.onRewrite = { [weak self] id, tone in
      Task { [weak self] in await self?.session.rewriteTranslation(tone: tone, id: id) }
    }
    resultWindow.onBackToTranslation = { [weak self] in self?.session.backToTranslation() }
    resultWindow.shortcutTitle = { [weak input] action in
      let shortcut = Preferences.shortcut(action)
      guard input?.allowsCommand(action) == true, shortcut != .unassigned else { return nil }
      return shortcut.label(thai: false)
    }
    resultWindow.onAnswer = { [weak self] in self?.announce($0) }
    resultWindow.onKeyboardChange = { [weak self] hasKeyboard in
      guard let self else { return }
      input.resultHasKeyboard = hasKeyboard
      panelKeyboardChanged(hasKeyboard)
    }
    resultWindow.whenKeyboardReturns = { [weak self] in self?.keyboardReturn.start(then: $0) }
    input.onEnterResult = { [weak self] in self?.resultWindow.takeKeyboard() }
    resultRecovery.install(on: resultWindow)
    resultWindow.onMenuTracking = { [weak input] in input?.resultMenuTracking = $0 }
    resultWindow.connect(to: input, quickActions: quickActions)
    selectionButton.onCommand = { [weak self] action, selection, invocation in
      guard let self, canShowSelectionButton else { return }
      runCommand(
        action, mouse: NSEvent.mouseLocation, selection: selection.selection, invocation: invocation
      )
    }
    input.trackPendingInput(for: commands)
    input.isWriting = { [weak self] in self?.session.isWriting == true }
    input.onAccessLost = { [weak self] in self?.checkAccess(knownLost: true) }
    // macOS posts this after a privacy permission of any app changed. It is not documented, so
    // the one-second poll still checks too.
    var token: Int32 = 0
    notify_register_dispatch("com.apple.tcc.access.changed", &token, .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkAccess() }
      // The window server can learn about the change a little later.
      for delay in [0.5, 2, 5] {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.checkAccess() }
      }
    }
    input.onTyping = { [weak self] text, layout, mode in
      self?.spokenResult.inputArrived()
      self?.keyboardReturn.dropWork()
      guard let self, !input.suspended, ownAppIsFrontmost == false else { return }
      guard input.quickMode != .editor else { return voice.invalidateUndo() }
      quickActions.releaseMenuKeys()
      Signposts.measure("typing-path") {
        MovedOn.typed(
          text, layout: layout, mode: mode, line: labs.session, voice: voice.session,
          session: session)
        dismissSelectionButton()
      }
    }
    input.onInvalidate = { [weak self] in
      Signposts.measure("tap-context-changed") {
        guard let self else { return }
        self.spokenResult.inputArrived()
        // A click or key in the other app can select another text for the command that waits.
        self.keyboardReturn.dropWork()
        MovedOn.elsewhere(voice: self.voice.session, session: self.session)
        let mouse = NSEvent.mouseLocation
        if self.quickActions.isMenu && !self.quickActions.contains(mouse) {
          self.quickActions.releaseMenuKeys()
        }
        if !self.selectionButton.contains(mouse) {
          self.dismissSelectionButton()
        }
      }
    }
    input.onPimKeyboardChange = { [weak self] in self?.session.contextChanged() }

    // Some apps report a focus change while focus stays; the Text origin check decides about Undo.
    field.onFocusChange = { [weak self] in
      // Moving the keyboard into a panel of Pim and back is not a move in the other app.
      guard self?.session.sourceIsAway != true, self?.keyboardReturn.expectsFocusEvents != true
      else { return }
      FocusedElement.withInputBudget {
        self?.session.focusChanged()
        // Focus may settle after mouse-up; hide an old badge without cancelling a fresh drag.
        self?.selectionButton.hide()
        self?.quickActions.releaseMenuKeys()
      }
    }
    field.onTextChange = { [weak self] in
      FocusedElement.withInputBudget { self?.session.textDidChange() }
    }
    field.onValueChange = { [weak self] in
      FocusedElement.withInputBudget { self?.session.textDidChange(valueChanged: true) }
      self?.dismissSelectionButton()
      self?.quickActions.releaseMenuKeys()
    }

    keyboardObserver = NotificationObservers(
      [Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)],
      in: DistributedNotificationCenter.default()
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.appKeyboard.sourceChanged(in: self.input.activeBundle)
        self.input.keyboardChanged()
      }
    }
    workspaceObservers = NotificationObservers(
      [
        NSWorkspace.didActivateApplicationNotification,
        NSWorkspace.didTerminateApplicationNotification,
        NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
      ], in: NSWorkspace.shared.notificationCenter
    ) { [weak self] note in
      let name = note.name
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated {
        if name == NSWorkspace.didActivateApplicationNotification {
          guard let self else { return }
          self.appKeyboard.activate(app?.bundleIdentifier) {
            self.refreshTarget()
            return self.input.activeBundle
          }
        } else if name == NSWorkspace.willSleepNotification
          || name == NSWorkspace.sessionDidResignActiveNotification
        {
          self?.voice.interrupt()
          self?.cancelScreenCapture()
        } else if let app {
          FocusedElement.clearCache(for: app.processIdentifier)
        }
      }
    }
    Task { await DiagnosticLog.shared.maintain() }
    timers = [
      Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
        Task { await DiagnosticLog.shared.maintain() }
      },
      Timer.scheduledTimer(
        timeInterval: 1, target: self, selector: #selector(pollIndicator(_:)), userInfo: nil,
        repeats: true),
    ]
    enable()
    labs.update()
    let requestedSettings = CommandLine.arguments.contains("--settings")
    switch PermissionSetup.launch(
      model: settingsWindow.model, requestedSettings: requestedSettings)
    {
    case .firstRun:
      tutorial.show(firstRun: true) { [weak self] in
        self?.settingsWindow.permissionSetup.show(firstRun: true)
      }
    case .settings:
      showSettings()
    case .background:
      if settingsWindow.model.usesScreen { settingsWindow.model.recheckScreenAccess() }
    }
  }

  private func removeUnusedDownloads() {
    guard Preferences.aiEnabled() else { return }
    Task { [models] in await models.removeUnusedDownloads() }
  }

  private func validateContext() {
    if voiceStatus != nil {
      if canDictate {
        FocusedElement.withInputBudget { voice.validateContext() }
        let word = FocusedElement.withIndicatorBudget {
          voice.preview.flatMap(voiceField.dictationWordBounds)
        }
        voiceUnderline.update(word)
      } else {
        voice.interrupt()
      }
    }
    guard session.needsContextValidation else { return }
    Signposts.measure("context-validation") {
      FocusedElement.withInputBudget {
        // A panel of another app hides the field for now. What Pim remembers of it can wait.
        if !KeyboardFocus.isElsewhere { session.validateContext() }
      }
    }
  }

  // AX focus notifications only exist for fields already probed, so poll capability lightly.
  @objc private func pollIndicator(_ timer: Timer) {
    enable(on: .poll)
    settingsWindow.pollPermissions()
    refreshIndicator()
  }

  private func installMainMenu() {
    let main = NSMenu()
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: S.quit.s, action: #selector(quit), keyEquivalent: "q").target = self
    main.addItem(withTitle: "Pim", action: nil, keyEquivalent: "").submenu = appMenu
    let edit = NSMenu(title: Localized("แก้ไข", "Edit").s)
    for (title, action, key) in [
      (Localized("เลิกทำ", "Undo").s, "undo:", "z"),
      (Localized("ตัด", "Cut").s, "cut:", "x"),
      (Localized("คัดลอก", "Copy").s, "copy:", "c"),
      (Localized("วาง", "Paste").s, "paste:", "v"),
      (Localized("เลือกทั้งหมด", "Select All").s, "selectAll:", "a"),
    ] { edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key) }
    main.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
    NSApp.mainMenu = main
  }

  private func menuItem(_ action: Selector, key: String = "") -> NSMenuItem {
    let entry = NSMenuItem(title: "", action: action, keyEquivalent: key)
    entry.target = self
    return entry
  }

  func makeStatusMenu() -> NSMenu {
    let menu = NSMenu()
    menu.delegate = self
    menu.items = [
      stateItem, messageItem, .separator(), quickItem, captureItem, translateItem, commandSeparator,
      autoFixItem, suggestItem, floatingButtonItem,
      .separator(),
      appItem, pauseItem, .separator(), tutorialItem, settingsItem, quitItem,
    ]
    menu.autoenablesItems = false
    relabelMenu()
    wireSettingsWindow()
    return menu
  }

  private func wireSettingsWindow() {
    settingsWindow.model.copyCorrection = Self.copyResult
    settingsWindow.model.onScreenshotReady = { [ocrPreparation] in ocrPreparation.start() }
    settingsWindow.model.onSelectionButtonChange = { [weak self] in
      self?.refreshSelectionButtonMenu()
      self?.dismissSelectionButton()
    }
    settingsWindow.model.onChange = { [weak self] in
      self?.refreshTarget()
    }
    settingsWindow.model.onShowTutorial = { [weak self] in self?.showTutorial() }
    settingsWindow.model.onModeChange = { [weak self] in self?.modeChanged() }
    settingsWindow.model.onEnable = { [weak self] in self?.enable() ?? "" }
    settingsWindow.model.inputStatus = { [weak self] in
      (running: self?.input.isRunning ?? false, paused: self?.input.paused ?? false)
    }
    settingsWindow.model.onLanguageChange = { [weak self] in
      guard let self else { return }
      let old = settingsWindow
      let onClose = old.onClose
      old.onClose = nil
      old.window.close()
      old.window.setFrameAutosaveName("")
      settingsWindow = SettingsWindow(models: models)
      settingsWindow.onClose = onClose
      settingsWindow.window.setFrame(old.window.frame, display: false)
      settingsWindow.restoreNavigation(from: old)
      wireSettingsWindow()
      installMainMenu()
      relabelMenu()
      settingsWindow.show()
    }
  }

  func refreshTarget(bundle: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier) {
    let enabled = Preferences.assistantEnabled(in: bundle)
    indicatorState = nil
    spokenResult.stop()
    input.activateApp(enabled: enabled, bundle: bundle)
    keyboardReturn.dropWork()
    voice.interrupt()
    cancelScreenCapture()
    if !Preferences.aiEnabled() {
      quickActions.hide()
    } else if !enabled {
      quickActions.setAside(stoppingWork: true)
    } else {
      quickActions.bringBack()
      quickActions.targetChanged()
      quickActions.dropDisabledChoice()
    }
    refreshModeMenu()
    session.invalidate(preservingAIResult: enabled && Preferences.aiEnabled())
    dismissSelectionButton()
    refreshSelectionButtonMenu()
  }

  private func relabelMenu() {
    if settingsWindow.window.isVisible { settingsWindow.model.recheck() }
    updateMenu(for: NSWorkspace.shared.frontmostApplication)
    refreshModeMenu()
    floatingButtonItem.title =
      Localized(
        "แสดงปุ่ม Pim เมื่อลากเลือกข้อความ",
        "Show the Pim button when you drag to select"
      ).s
    refreshSelectionButtonMenu()
    tutorialItem.title = Tutorial.menuTitle.s
    settingsItem.title = S.settingsMenu.s
    quitItem.title = S.quit.s
    indicatorState = nil
    refreshIndicator()
  }

  /// The icon has to be small. The menu says the same thing in words, for the app in front.
  private func refreshStateItems() {
    stateItem.attributedTitle = Self.menuText(currentIndicator().tooltip)
    let latest = messages.latest
    messageItem.isHidden = latest == nil
    guard let latest else { return }
    messageItem.attributedTitle = Self.menuText(
      latest.text,
      heading: Localized("ข้อความล่าสุด", "Latest message").s + " · "
        + latest.time.formatted(date: .omitted, time: .shortened))
  }

  /// A menu item keeps one line unless its title has breaks, and Thai has no spaces to break at.
  static func menuText(_ text: String, heading: String = "") -> NSAttributedString {
    let title = NSMutableAttributedString(
      string: heading,
      attributes: [
        .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
        .foregroundColor: NSColor.secondaryLabelColor,
      ])
    let body = NSAttributedString(
      string: text,
      attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor])
    let setter = CTTypesetterCreateWithAttributedString(body)
    var start = 0
    while start < body.length {
      let count = max(1, CTTypesetterSuggestLineBreak(setter, start, 320))
      if title.length > 0 { title.append(NSAttributedString(string: "\n")) }
      title.append(body.attributedSubstring(from: NSRange(location: start, length: count)))
      start += count
    }
    return title
  }

  func menuWillOpen(_ menu: NSMenu) {
    refreshStateItems()
    updateMenu(for: NSWorkspace.shared.frontmostApplication)
    refreshModeMenu()
    refreshSelectionButtonMenu()
  }

  private var inactiveState: MenuBarIndicator? {
    MenuBarIndicator.inactive(
      access: ControlAccess.current, running: input.isRunning, paused: input.paused,
      enabled: !input.suspended)
  }

  private func updateMenu(for app: NSRunningApplication?) {
    menuTarget = app
    let inactive = inactiveState
    pauseItem.title =
      switch inactive {
      case .needsAccessibility, .someAppsOnly: S.openPermissionMenu.s
      case .stopped: S.retry.s
      case .paused: S.resume.s
      default: S.pause.s
      }
    let bundle = app?.bundleIdentifier
    appItem.isHidden = bundle == nil || bundle == Preferences.ownBundle
    let enabled = Preferences.assistantEnabled(in: bundle)
    appItem.title = (enabled ? S.disableIn : S.enableIn)(app?.localizedName ?? bundle ?? "")
    let available = inactive == nil && enabled && !appItem.isHidden && !IsSecureEventInputEnabled()
    for (entry, action) in [
      (quickItem, ShortcutAction.quickActions), (captureItem, .captureText),
      (translateItem, .screenshot),
    ] {
      entry.isHidden = !Preferences.commandEnabled(action)
      entry.isEnabled = available && !entry.isHidden
      Self.configureCommandItem(entry, action: action, shortcut: Preferences.shortcut(action))
    }
    commandSeparator.isHidden = quickItem.isHidden && captureItem.isHidden
  }

  static func configureCommandItem(
    _ item: NSMenuItem, action: ShortcutAction, shortcut: Shortcut
  ) {
    item.title = action.title + "…"
    item.keyEquivalent = ""
    item.keyEquivalentModifierMask = []
    guard shortcut != .unassigned else { return }
    guard let key = shortcut.keyName, key.count == 1, key.first?.isASCII == true else {
      item.title += "  " + shortcut.title
      return
    }
    item.keyEquivalent = key.lowercased()
    item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: UInt(shortcut.modifiers))
  }

  private func refreshSelectionButtonMenu() {
    floatingButtonItem.state = Preferences.showsSelectionButton() ? .on : .off
    floatingButtonItem.isHidden = !Preferences.aiEnabled()
  }

  @objc private func toggleAppAssistant() {
    guard let app = menuTarget, app == NSWorkspace.shared.frontmostApplication,
      let bundle = app.bundleIdentifier, bundle != Preferences.ownBundle
    else { return }
    settingsWindow.model.setAssistant(!Preferences.assistantEnabled(in: bundle), for: bundle)
  }

  @objc private func openQuickActions() { runFromMenu(.quickActions) }
  @objc private func startCaptureText() { runFromMenu(.captureText) }
  @objc private func translateScreenshot() { runFromMenu(.screenshot) }

  private func runFromMenu(_ action: ShortcutAction) {
    // Let menu tracking end before sampling the original app's selection.
    DispatchQueue.main.async { [weak self, app = menuTarget] in
      guard let self, let app, app == NSWorkspace.shared.frontmostApplication,
        let bundle = app.bundleIdentifier, bundle == input.activeBundle,
        ownAppIsFrontmost == false, inactiveState == nil, Preferences.commandEnabled(action),
        Preferences.assistantEnabled(in: bundle), !IsSecureEventInputEnabled()
      else { return }
      if action == .quickActions && !quickActions.isVisible { input.quickMode = .opening }
      runCommand(action, mouse: NSEvent.mouseLocation)
      refreshCommandRouting()
    }
  }

  @objc private func toggleSelectionButton() {
    settingsWindow.model.setSelectionButton(!Preferences.showsSelectionButton())
  }

  private static func appKitPoint(_ global: CGPoint) -> NSPoint {
    NSPoint(x: global.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - global.y)
  }

  private func canCaptureScreenshot(_ action: ShortcutAction) -> Bool {
    guard input.isRunning, !input.suspended, ownAppIsFrontmost == false,
      ControlAccess.isFull, Preferences.commandEnabled(action),
      let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
      bundle == input.activeBundle, Preferences.assistantEnabled(in: bundle),
      !IsSecureEventInputEnabled()
    else { return false }
    return FocusedElement.withInputBudget { field.focusedFieldSupport != .secure }
  }

  private var canDictate: Bool {
    input.isRunning && !input.suspended && ownAppIsFrontmost == false
      && !IsSecureEventInputEnabled() && ControlAccess.isFull
      && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == input.activeBundle
  }

  private func cancelScreenCapture() {
    screenshot.cancel()
    captureText.cancel()
  }

  private func startScreenshot(_ action: ShortcutAction, captureID: UUID?) {
    let trace = CommandTrace(action, origin: .screenshot, app: input.activeBundle) { event in
      event.record()
      UsageCount.recordScreenOutcome(event)
    }
    if let captureID { trace.event.traceID = captureID }
    guard canCaptureScreenshot(action) else {
      trace.end(.blocked)
      return
    }
    let copying = action == .captureText
    guard copying || !quickActions.hasDraft else {
      trace.end(.draftOpen)
      session.showNotice(
        Localized(
          "คำสั่งด่วน (Quick Actions) ยังมีข้อความที่พิมพ์ค้างอยู่ คัดลอกข้อความนั้นถ้าอยากเก็บ แล้วปิดหน้าต่างก่อนแปลจากหน้าจอ",
          "Quick Actions still holds your unfinished text. Copy it if you need it, then close Quick Actions and try again."
        ).s)
      return
    }
    trace.event.stage = .permission
    let access = settingsWindow.model.requestCaptureAccess()
    guard access == .granted else {
      trace.end(.permissionDenied)
      // The guide explains the permission itself. Only macOS's own prompt needs a reminder.
      guard access == .prompted else { return }
      if copying {
        captureText.show(.permissionDenied)
      } else {
        session.showNotice(
          Localized(
            "อนุญาตให้ Pim บันทึกหน้าจอในการตั้งค่าระบบ แล้วกดปุ่มลัดอีกครั้ง",
            "Allow Screen Recording for Pim in System Settings, then use the shortcut again."
          ).s)
      }
      return
    }
    guard canCaptureScreenshot(action) else {
      trace.end(.blocked)
      return
    }
    guard session.prepareScreenshot() else {
      trace.end(.busy)
      if copying { captureText.show(.busy) }
      return
    }
    trace.end(.permissionGranted)
    dismissSelectionButton()
    if copying {
      quickActions.releaseMenuKeys()
      screenshot.start(
        trace: trace.next(.region), destination: .clipboard(revision: captureText.revision))
    } else {
      quickActions.setAside()
      screenshot.start(trace: trace.next(.region))
      if screenshot.isActive {
        models.prepareScreenshot(trace: trace)
      } else {
        quickActions.bringBack()
      }
    }
    refreshCommandRouting()
  }

  private func runCommand(
    _ action: ShortcutAction, mouse: NSPoint, selection: NSRect? = nil,
    invocation: CommandSession.Invocation = .command, captureID: UUID? = nil
  ) {
    guard input.allowsCommand(action) else {
      CommandTrace(
        action, origin: action.isScreenCapture ? .screenshot : nil, app: input.activeBundle,
        record: { $0.record() }
      ).end(.blocked)
      return
    }
    captureText.cancel()
    if screenshot.isActive {
      let toggleOff = screenshot.isSelecting && action == screenshot.destination.action
      screenshot.cancel()
      if toggleOff { return }
    }
    if action.isScreenCapture {
      startScreenshot(action, captureID: captureID)
      return
    }
    if action.isAI && quickActions.shortcut(action) { return }
    if resultWindow.hasKeyboard || keyboardReturn.isHoldingWork {
      let run = session.onlyForSource { [weak self] in
        guard let self else { return }
        runCommand(action, mouse: mouse, selection: selection, invocation: invocation)
        refreshCommandRouting()
      }
      if resultWindow.hasKeyboard {
        resultWindow.afterReturningKeyboard(run)
      } else {
        keyboardReturn.start(then: run)
      }
      return
    }
    guard ownAppIsFrontmost == false else {
      CommandTrace(action, app: input.activeBundle, record: { $0.record() }).end(.blocked)
      return
    }
    if !action.isAI {
      quickActions.releaseMenuKeys()
      CorrectionRoute.send(
        action, bundle: input.activeBundle, line: labs.session, voice: voice.session,
        session: session)
      return
    }
    let position = Preferences.resultPosition()
    let axSelection =
      selection.map {
        CGRect(
          x: $0.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - $0.maxY,
          width: $0.width, height: $0.height)
      }
      ?? Signposts.measure("ai-selection-anchor") {
        position == .mouse ? nil : FocusedElement.withInputBudget { field.aiSelection().bounds }
      }
    var anchor = AIResultAnchor.capture(position: position, mouse: mouse, selection: axSelection)
    if position != .mouse, anchor?.selection == nil {
      let sourceWindow = Signposts.measure("ai-window-anchor") {
        FocusedElement.withInputBudget { field.focusedWindowFrame }
      }
      anchor = AIResultAnchor.capture(
        position: position, mouse: mouse, selection: nil, sourceWindow: sourceWindow)
    }
    dismissSelectionButton()
    session.handle(
      action, settings: Settings(ai: Preferences.aiOptions(in: input.activeBundle)),
      anchor: anchor, invocation: invocation)
    refreshCommandRouting()
  }

  private func refreshCommandRouting() {
    // A command that waits for the keyboard still owns the keys pressed after its shortcut.
    if input.quickMode == .opening && !session.openingQuickActions && !keyboardReturn.isHoldingWork
    {
      input.quickMode = nil
    }
    updateEscapeCapture()
  }

  private func updateEscapeCapture() {
    input.trackScreenCapture(
      screenshot.activeID ?? captureText.activeID, copiesText: screenshot.destination.copiesText)
    input.dismissesAIOnEscape =
      session.canDismissAI || keyboardReturn.isHoldingWork || quickActions.isVisible
      || screenshot.isActive
      || captureText.isReading || selectionButton.isMenuVisible
  }

  private var selectionButtonEnabled: Bool {
    input.isRunning && !input.suspended && ownAppIsFrontmost == false
      && Preferences.aiEnabled() && Preferences.showsSelectionButton()
  }

  private var canShowSelectionButton: Bool {
    selectionButtonEnabled && !session.canDismissAI
      && !quickActions.isVisible && !screenshot.isActive && !captureText.isReading
  }

  private func dismissSelectionButton() {
    selectionRefresh?.cancel()
    selectionRefresh = nil
    selectionButton.hide()
  }

  private func queueSelectionButton(after drag: InputMonitor.SelectionDrag) {
    let start = Self.appKitPoint(drag.start)
    let end = Self.appKitPoint(drag.end)
    guard canShowSelectionButton,
      let sourcePID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
      !selectionButton.contains(start), !selectionButton.contains(end),
      !resultWindow.contains(start), !resultWindow.contains(end)
    else { return }
    dismissSelectionButton()
    selectionRefresh = Task { @MainActor [weak self] in
      // The AX range can lag behind mouse-up; retry only while this drag is still current.
      for delay in [70, 75, 110] {
        try? await Task.sleep(for: .milliseconds(delay))
        guard let self, !Task.isCancelled, canShowSelectionButton,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == sourcePID
        else { return }
        let selection = Signposts.measure("ai-button-selection") {
          FocusedElement.withInputBudget {
            field.aiSelection(dragEndpoints: (drag.start, drag.end))
          }
        }
        guard selection.hasSelection, let original = selection.dragSelection,
          AIResultAnchor.selectionMatchesDrag(
            bounds: selection.bounds, container: selection.containerBounds,
            from: drag.start, to: drag.end),
          let anchor = AIResultAnchor.capture(
            position: .mouse, mouse: end, selection: selection.bounds)
        else { continue }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == sourcePID else {
          return
        }
        selectionButton.show(anchor, selection: original) { [weak self] in
          guard let self, selectionButtonEnabled,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == sourcePID
          else { return false }
          return FocusedElement.withInputBudget { field.aiSelection().dragSelection == original }
        }
        return
      }
    }
  }

  private func refreshModeMenu() {
    let bundle = menuTarget?.bundleIdentifier
    let override = bundle.flatMap { Preferences.appModes()[$0] }
    autoFixItem.title =
      override == nil
      ? SettingsModel.TypingMode.auto.title
      : Localized("แก้ผิดแป้นอัตโนมัติในแอปนี้", "Auto-fix wrong keyboard layout in this app").s
    suggestItem.title = SettingsModel.TypingMode.suggest.title
    suggestItem.isHidden = override != nil
    suggestItem.state = settingsWindow.model.typingMode == .suggest ? .on : .off
    autoFixItem.state = Preferences.mode(in: bundle) == "Auto" ? .on : .off
    autoFixItem.isEnabled = bundle == input.activeBundle && Preferences.assistantEnabled(in: bundle)
    suggestItem.isEnabled = autoFixItem.isEnabled
  }

  @objc private func toggleSuggest() {
    guard menuTarget == NSWorkspace.shared.frontmostApplication,
      menuTarget?.bundleIdentifier == input.activeBundle,
      Preferences.assistantEnabled(in: input.activeBundle),
      input.activeBundle.flatMap({ Preferences.appModes()[$0] }) == nil
    else { return }
    settingsWindow.model.toggleTypingMode(.suggest)
  }

  @objc private func toggleAutoFix() {
    guard menuTarget == NSWorkspace.shared.frontmostApplication,
      menuTarget?.bundleIdentifier == input.activeBundle
    else { return }
    if let bundle = input.activeBundle, let mode = Preferences.appModes()[bundle] {
      Preferences.setAppMode(mode == .auto ? .manual : .auto, for: bundle)
      settingsWindow.model.refreshSystem()
    } else {
      settingsWindow.model.toggleTypingMode(.auto)
      return
    }
    settingsWindow.refreshAssistance()
    modeChanged()
  }

  private func modeChanged() {
    labs.update()
    session.contextChanged()
    relabelMenu()
    input.refreshState()
  }

  /// Keep the icon and accessibility help in sync without probing inactive fields.
  private func refreshIndicator() {
    guard let button = item?.button else { return }
    let state = currentIndicator()
    let dark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let shapes = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
    guard state != indicatorState || dark != darkMenuBar || shapes != menuBarShapes else { return }
    darkMenuBar = dark
    menuBarShapes = shapes
    indicatorState = state
    state.apply(to: button, dark: dark)
  }

  private func currentIndicator() -> MenuBarIcon {
    probedIndicator().naming { SecureInputOrigin.appName() }
  }

  private func probedIndicator() -> MenuBarIcon {
    if let voiceStatus { return .voice(voiceStatus) }
    if let inactiveState { return .field(inactiveState) }
    if let status = captureText.status { return .captureText(status) }
    if ownAppIsFrontmost == true { return .field(.noField) }
    if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
      FocusedElement.isIndicatorCoolingDown(pid: pid)
    {
      return .duringCooldown(
        previous: indicatorState, secureInput: IsSecureEventInputEnabled())
    }
    return Signposts.measure("indicator-probe") {
      FocusedElement.withIndicatorBudget {
        .field(MenuBarIndicator(field: field.focusedFieldSupport))
      }
    }
  }

  var ownAppIsFrontmost: Bool? {
    let active = NSApp.isActiveInFront
    let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
    return active == (frontmostPID == ProcessInfo.processInfo.processIdentifier) ? active : nil
  }

  private var recovery = InputRecovery()

  @discardableResult private func enable(on trigger: InputRecovery.Trigger = .request) -> String {
    guard
      let status = recovery.enable(
        input, on: trigger, access: ControlAccess.current, running: input.isRunning,
        bundle: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, start: input.start,
        stop: stopInput)
    else { return "" }
    appKeyboard.start(in: input.activeBundle)
    quickActions.listenerRestarted()
    relabelMenu()
    logLifecycle()
    return status
  }

  private func checkAccess(knownLost: Bool = false) {
    recovery.retryOnNextPoll()
    guard knownLost || (input.isRunning && !InputMonitor.mayRunActiveTap()) else { return }
    stopInput()
    relabelMenu()
    logLifecycle()
  }

  /// Without the permission, a running event tap holds up every key and click on the Mac.
  private func stopInput() {
    input.stop()
    // A chooser that stays open without the listener would pass its Return to the app.
    quickActions.listenerRestarted()
    cancelScreenCapture()
  }

  private func logLifecycle() {
    let info = Bundle.main.infoDictionary ?? [:]
    let pid = ProcessInfo.processInfo.processIdentifier
    let build = info["CFBundleVersion"] as? String ?? "-"
    let commit = info["TACommitHash"] as? String ?? "-"
    let trusted = ControlAccess.isFull
    let eventTap = input.isRunning
    DiagnosticEvent(stage: .lifecycle, accessibility: trusted, eventTap: eventTap).record()
    lifecycle.notice(
      "lifecycle pid=\(pid, privacy: .public) build=\(build, privacy: .public) commit=\(commit, privacy: .public) accessibilityTrusted=\(trusted, privacy: .public) eventTap=\(eventTap, privacy: .public)"
    )
  }

  struct CommandPlan: Equatable {
    var method: ReplacementMethod
    var blocked: CommandStatus?
  }

  static func commandPlan(
    facts: AccessibilityText.FieldFacts?,
    sourceReadable: () -> Bool
  ) -> CommandPlan {
    guard let facts else { return CommandPlan(method: .clipboardFree) }
    guard facts.exposesInsertionPoint else {
      return CommandPlan(method: .clipboardFree, blocked: .noInsertionPoint)
    }
    guard sourceReadable() else {
      return CommandPlan(method: .clipboardFree, blocked: .unavailable)
    }
    return CommandPlan(method: facts.writable ? .clipboardFree : .keyboard)
  }

  /// Re-read native focus after async Electron warmup. Selection Clipboard Fallback may run unless
  /// Secure Event Input or a password field is active. For AI something must look selected as well.
  private func commandTarget(_ request: CommandSession.TargetRequest) -> CommandSession.Target? {
    let action = request.action
    let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    guard !input.suspended, Preferences.assistantEnabled(in: bundle), ownAppIsFrontmost == false
    else { return nil }
    // Quick Actions can open without a source.
    if action != .quickActions, KeyboardFocus.isElsewhere {
      return CommandSession.Target(
        method: .clipboardFree, blocked: .keyboardElsewhere, bundle: bundle)
    }
    let inspection = Signposts.measure("command-preflight") {
      field.inspectForCommand(
        selectionOnly: action?.isAI == true, captureContext: action == .layout)
    }
    if inspection.secure {
      return CommandSession.Target(
        method: .clipboardFree, blocked: .unavailable, bundle: bundle, retype: false,
        allowsClipboardFallback: false)
    }
    if action?.isAI == true {
      let selection = Signposts.measure("ai-command-selection") {
        field.aiSelection(includeText: true, matching: request.drag)
      }
      // AX selection identity and an editable destination are required before AI may write.
      let method: ReplacementMethod =
        inspection.facts?.writable == true ? .clipboardFree : .keyboard
      field.commandUsesKeyboardEvents = method == .keyboard
      return CommandSession.Target(
        method: method, blocked: nil, bundle: bundle,
        allowsClipboardFallback: selection.hasSelection || input.mayHaveSelectedText,
        hasSelection: selection.hasSelection, selectionIsTooLong: selection.isTooLong,
        readableSelection: selection.text,
        selectionOrigin: selection.origin, canReplaceAI: selection.destination ?? { false },
        sourceSelection: selection.dragSelection)
    }
    let plan = Self.commandPlan(
      facts: inspection.facts, sourceReadable: { inspection.sourceReadable })
    field.commandUsesKeyboardEvents = plan.method == .keyboard
    let retype =
      action == .layout && plan.blocked == .noInsertionPoint
      && inspection.facts?.allowsRetype == true
    return CommandSession.Target(
      method: plan.method, blocked: plan.blocked, bundle: bundle, retype: retype,
      allowsClipboardFallback: true, layoutContext: inspection.facts?.context)
  }

  private var indicatorRefreshQueued = false

  func present(_ effect: CommandSession.Effect) {
    switch effect {
    case .showNotice(let text, let kind, let anchor):
      spokenResult.stop()
      messages.post(text, kind)
      showNotice(text, anchor: anchor)
    case .announce(let text): sayWithoutWindow(text)
    case .hideNotice: notice = nil
    case .showQuickActions(let action, let selection, let anchor, let onPresented):
      dismissSelectionButton()
      let shown = quickActions.show(
        preferred: action, selection: selection, anchor: anchor, bundle: input.activeBundle)
      if shown {
        onPresented?()
      } else if action == .translation, selection != nil {
        session.showNotice(S.undeterminedLanguage.s, anchor: anchor)
      }
    case .showAIProgress(let action, let anchor, let progress):
      messages.clear()
      messages.say(Announcement.progress(action))
      dismissSelectionButton()
      resultWindow.showProgress(action, anchor: anchor, progress: progress)
      refreshCommandRouting()
    case .showAIFailure(let failure):
      messages.post(failure.status.message, .problem)
      dismissSelectionButton()
      resultRecovery.show(failure, in: resultWindow)
      refreshCommandRouting()
    case .showAIResult(let result):
      dismissSelectionButton()
      resultWindow.show(result, retry: resultRecovery.translationRetry(for: result))
      refreshCommandRouting()
    case .hideAIResult:
      keyboardReturn.dropWork()
      resultWindow.hide()
      refreshCommandRouting()
    case .refreshIndicator: refreshIndicator()
    case .refreshIndicatorSoon:
      guard !indicatorRefreshQueued else { return }
      indicatorRefreshQueued = true
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
        self?.indicatorRefreshQueued = false
        self?.refreshIndicator()
      }
    }
  }

  /// VoiceOver reads a notice or panel by itself. Without one, or over the overlay of a screen
  /// capture, it drops what Pim announces.
  private func sayWithoutWindow(_ text: String, interrupts: Bool = false) {
    if !spokenResult.say(text) { messages.say(text, interrupts: interrupts) }
  }

  private func announce(_ result: CommandSession.AIResult) {
    if let error = result.inlineError {
      messages.say(error, interrupts: true)
      return
    }
    messages.say(
      Announcement.answer(
        result.text, for: result.action, use: result.repeatUses,
        shortcut: input.allowsCommand(result.command)
          ? Preferences.shortcut(result.command) : .unassigned,
        entry: resultWindow.hasKeyboard ? nil : .result))
  }

  private func panelKeyboardChanged(_ hasKeyboard: Bool) {
    if hasKeyboard {
      keyboardReturn.stop()
      session.panelTookKeyboard()
    } else {
      keyboardReturn.start()
    }
  }

  private func noticeLayout(_ text: String, anchor: AIResultAnchor?) -> (
    view: NSView, frame: NSRect
  ) {
    if let anchor { return NoticeGeometry.layout(for: text, anchor: anchor) }
    let caret = field.insertionPointBounds
    let frame = caret == nil ? field.focusedFieldFrame : nil
    return NoticeGeometry.layout(
      for: text, caret: caret, field: frame, mouse: NSEvent.mouseLocation,
      screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
  }

  private func dismissNoticePanel(_ old: NSPanel?, animated: Bool) {
    guard let old else { return }
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if !animated || reduceMotion || !old.isVisible {
      old.orderOut(nil)
      return
    }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.16
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      old.animator().alphaValue = 0
    } completionHandler: {
      Task { @MainActor in old.orderOut(nil) }
    }
  }

  private func showNotice(_ text: String, anchor: AIResultAnchor? = nil) {
    let layout = noticeLayout(text, anchor: anchor)
    let panel = NSPanel(
      contentRect: layout.frame,
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isFloatingPanel = true
    panel.ignoresMouseEvents = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.hasShadow = true
    panel.backgroundColor = .clear
    panel.contentView = layout.view
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    panel.alphaValue = reduceMotion ? 1 : 0
    panel.orderFrontRegardless()
    notice = panel
    if !reduceMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.14
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().alphaValue = 1
      }
    }
  }

  @objc private func togglePause() {
    voice.interrupt()
    guard ControlAccess.isFull else {
      settingsWindow.model.openPermission()
      return
    }
    if input.isRunning && !input.paused {
      cancelScreenCapture()
      input.paused = true
      quickActions.hide()
      session.invalidate(preservingAIResult: true)
      dismissSelectionButton()
      relabelMenu()
    } else {
      enable()
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    // Opening Pim again must not end a first run that another window covers.
    if tutorial.bringBackFirstRun() { return true }
    if settingsWindow.model.setup != .all, settingsWindow.permissionSetup.bringBack() {
      return true
    }
    showSettings()
    return true
  }

  @objc private func showTutorial() {
    voice.interrupt()
    quickActions.releaseMenuKeys()
    session.invalidate(preservingAIResult: true)
    dismissSelectionButton()
    settingsWindow.permissionSetup.window?.close()
    tutorial.show()
  }

  @objc private func showSettings() {
    voice.interrupt()
    quickActions.releaseMenuKeys()
    session.invalidate(preservingAIResult: true)
    dismissSelectionButton()
    settingsWindow.permissionSetup.window?.close()
    if tutorial.dismiss() { PermissionSetup.finishFirstRun() }
    settingsWindow.show()
    // Refresh the diagnostic snapshot for --verify without restarting the input monitor.
    logLifecycle()
  }
  @objc private func quit() { NSApp.terminate(nil) }

  func applicationWillTerminate(_ notification: Notification) {
    voice.interrupt()
    labs.stop()
    cancelScreenCapture()
    quickActions.hide()
    tutorial.dismiss()
    models.cancelAll()
    selectionRefresh?.cancel()
    CapsLockDelay.stopObserving()
    input.stop()
    CapsLockDelay.giveBackBeforeQuitting()
    session.invalidate()
    contextCheck.stop()
    for timer in timers { timer.invalidate() }
    workspaceObservers = nil
    keyboardObserver = nil
  }
}

/// Delivers notifications on the main queue and unregisters them when the owner releases it.
final class NotificationObservers {
  private let center: NotificationCenter
  private let tokens: [NSObjectProtocol]

  init(
    _ names: [Notification.Name], in center: NotificationCenter,
    receive: @escaping @Sendable (Notification) -> Void
  ) {
    self.center = center
    tokens = names.map { name in
      center.addObserver(forName: name, object: nil, queue: .main, using: receive)
    }
  }

  deinit { for token in tokens { center.removeObserver(token) } }
}
