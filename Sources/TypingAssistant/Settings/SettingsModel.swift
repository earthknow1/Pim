import AppKit
import Observation
import ServiceManagement
import TypingAssistantCore
import UniformTypeIdentifiers

enum SettingsPane: String, CaseIterable {
  case general, voice, ai, captureText, localModels, shortcuts, permissions, labs

  private var sidebar: (title: Localized, symbol: String) {
    switch self {
    case .general: (S.general, "gearshape")
    case .permissions: (S.permissionsPane, "hand.raised")
    case .voice: (S.voicePane, "mic")
    case .ai: (S.aiPane, "character.bubble")
    case .captureText: (S.captureTextPane, "text.viewfinder")
    case .localModels: (Localized("โมเดลในเครื่อง", "Local Models"), "internaldrive")
    case .shortcuts: (S.shortcuts, "keyboard")
    case .labs: (Localized("ทดลอง", "Labs"), "flask")
    }
  }

  @MainActor var title: String { sidebar.title.s }
  var symbol: String { sidebar.symbol }
  var sidebarID: String { "sidebar.row.\(rawValue)" }

  var searchNames: [String] {
    let aliases: [String] =
      switch self {
      case .general, .captureText, .shortcuts, .labs: []
      case .permissions:
        [
          "สิทธิ์", S.macOSAccessGroup.en, S.macOSAccessGroup.th, S.permissionGroup.en,
          S.permissionGroup.th,
        ]
      case .voice: ["Dictation"]
      case .ai: ["AI และหน้าต่างผล", "AI และผลลัพธ์", "AI & Results"]
      case .localModels: ["Manage Models", "จัดการโมเดล"]
      }
    let name = sidebar.title
    return [name.en, name.th] + aliases
  }
}

struct SettingsItem: Identifiable {
  enum ID: Hashable {
    case caps, auto, spelling, ai, captureText, captureShortcut, shortcuts, apps, selectionButton,
      modelName, resultPosition
    case resultMode(ShortcutAction)
    case comparison(ShortcutAction)
    case noticesMaster
    case notice(ShortcutAction)
    case aiModel(ModelRoute)
    case modelMode, manageModels, appleModelInfo
    case model(String)
    case lomasubModel
    case login, language, permission, screenPermission, usage, exceptions, glossary, tone
    case checkEnglish, countMistakes, mistakes
    case translationTarget
    case voiceEnabled, voiceEngine, voiceModelName, voiceLanguage, voiceMicrophone, voiceAssets
    case voiceShortcuts
    case voicePermission(VoiceAccess)
    case voiceShortcut(VoiceGesture)
    case shortcut(ShortcutAction)
    case tutorial, reset
    case labsPimKeyboard, labsStatus, labsWebEditors, labsCorrections, labsCounts,
      labsFile
  }

  let id: ID
  let title: String
  var subsection: String? = nil
  var detail: String? = nil
  var help: String = ""
  var keywords: [String] = []

  func matches(_ query: String) -> Bool {
    ([title, detail, subsection].compactMap { $0 } + keywords).joined(separator: " ")
      .range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
  }
}

@MainActor @Observable private final class ModelLibraryState {
  var voice = Preferences.voice()
  var failedVoiceRemoval: [ModelFileStamp]?
  var failedRemoval: (model: LocalModel, stamp: ModelFileStamp?)?
}

@MainActor @Observable final class SettingsModel {
  enum AccessStatus {
    case missing, someApps, granted, stopped, paused
  }

  enum ScreenAccess {
    case missing, needsSettings, granted
  }

  var onChange: () -> Void = {}
  var onSelectionButtonChange: () -> Void = {}
  let models: LocalModelStore
  let voiceAssets: VoiceAssets
  private var libraryState = ModelLibraryState()
  var voiceRemovalFailed: Bool {
    guard let stamps = libraryState.failedVoiceRemoval else { return false }
    return voiceAssets.fileStamps == stamps
  }
  private(set) var selectionButton = Preferences.showsSelectionButton()
  private(set) var showsModelName = Preferences.showsModelName()
  private(set) var resultPosition = Preferences.resultPosition()
  private(set) var noticesEnabled = Preferences.noticesEnabled()
  private var aiRevision = 0
  let apple: AppleServices

  func refreshAppleServices() async {
    apple.refreshFoundation()
    await apple.refreshTranslation()
  }

  var removalError: String? {
    guard let failure = libraryState.failedRemoval,
      models.fileStamp(for: failure.model) == failure.stamp
    else { return nil }
    return failure.model.id
  }
  let labs: LabsRecord
  private(set) var keyboardLab: KeyboardLab
  var onModeChange: () -> Void = {}
  var copyCorrection: (String) -> Bool = { _ in false }
  var onEnable: () -> String = { "" }
  @ObservationIgnored var inputStatus: () -> (running: Bool, paused: Bool) = { (true, false) }
  @ObservationIgnored var readAccess: () -> ControlAccess = { ControlAccess.current }
  @ObservationIgnored var requestAccess: () -> Void = { ControlAccess.request() }
  @ObservationIgnored var openSystemSettings: () -> Void = {
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
  }
  @ObservationIgnored var readScreenAccess: () -> Bool = { CGPreflightScreenCaptureAccess() }
  @ObservationIgnored var onScreenshotReady: () -> Void = {}
  @ObservationIgnored var requestScreenAccess: () -> Void = { _ = CGRequestScreenCaptureAccess() }
  @ObservationIgnored var openScreenSettings: () -> Void = {
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
  }
  enum SetupStage {
    /// Opened from Settings, with every permission.
    case all
    /// After the practice of the first run, with what the first correction elsewhere needs.
    case firstRun
    /// The person closed the first run without the permission.
    case declined
  }

  var setup = SetupStage.all
  @ObservationIgnored var readMissingKeyboard: () -> KeyboardLayout? = {
    Keyboard.missingLayouts.first
  }
  /// Named as System Settings lists it. Nil unless the first run has to ask for it.
  private(set) var missingKeyboard: String?
  @ObservationIgnored var openKeyboardSettings: () -> Void = {
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
  }
  @ObservationIgnored var onShowTutorial: () -> Void = {}
  @ObservationIgnored var onShowPermissionSetup: () -> Void = {}
  @ObservationIgnored var onPermissionGuide: (PermissionGuide.Access) -> Void = { _ in }
  var onLanguageChange: () -> Void = {}
  var chooseApp: @MainActor (@escaping (URL) -> Void) -> Void = SettingsModel
    .chooseApplication

  enum Destination: Hashable {
    case root(SettingsPane)
    case languages

    var pane: SettingsPane {
      if case .root(let pane) = self { return pane }
      return .ai
    }

    @MainActor var title: String {
      switch self {
      case .root(let pane): pane.title
      case .languages: Localized("เลือกโมเดลตามภาษา", "Models by Language").s
      }
    }
  }

  private(set) var destination = Destination.root(.general)
  var pane: SettingsPane { destination.pane }
  private var back: [Destination] = []
  private var forward: [Destination] = []
  var canGoBack: Bool { !back.isEmpty }
  var canGoForward: Bool { !forward.isEmpty }
  var query = ""
  var dialog: SettingsDialog?
  private(set) var reveal: SettingsItem.ID?
  private(set) var revealCount = 0

  private(set) var capsSetting = CapsLockSetting()
  var caps: Bool { capsSetting.enabled }
  private(set) var auto = Preferences.mode == "Auto"
  private(set) var exceptions = Preferences.layoutSettings().exceptions.words
  private(set) var ai = Preferences.aiEnabled()
  private(set) var captureText = Preferences.featureEnabled(.captureText)
  private(set) var checksEnglish = Preferences.checksEnglish()
  private(set) var countsMistakes = MistakeCount.isOn()
  var voice: VoicePreferences { libraryState.voice }
  private(set) var showsVoiceModelName = Preferences.showsVoiceModelName()
  var appleDictationUsesDoubleFn = false
  var microphones: [VoiceMicrophone] = []
  @ObservationIgnored var readVoiceAccess: (VoiceAccess) -> VoiceAccess.Status = { $0.status }
  var voiceAccess: [VoiceAccess: VoiceAccess.Status] = [:]

  func editVoice(_ edit: (inout VoicePreferences) -> Void) {
    var updated = Preferences.voice()
    let previous = updated.engine
    edit(&updated)
    // A removal confirmed for Apple Speech did not warn about switching engines.
    if updated.engine == .lomasub && voiceAssets.isRemoving { updated.engine = previous }
    Preferences.setVoice(updated)
    libraryState.voice = updated
    if pane == .voice { refreshVoiceAccess() }
    onChange()
  }

  func setVoiceEnabled(_ enabled: Bool) {
    stopRecording()
    if !enabled { voiceAssets.pause() }
    editVoice { $0.enabled = enabled }
    dropUnreachable()
  }

  func isOn(_ feature: OptionalFeature) -> Bool {
    switch feature {
    case .voice: voice.enabled
    case .ai: ai
    case .captureText: captureText
    case .check: ai && checksEnglish
    }
  }

  var usesScreen: Bool { ai || captureText }

  func setShowsVoiceModelName(_ enabled: Bool) {
    UserDefaults.standard.set(enabled, forKey: Preferences.voiceModelNameKey)
    showsVoiceModelName = enabled
  }

  private(set) var tone = Preferences.aiOptions().tone
  private(set) var translationTarget = Preferences.translationTarget()
  private(set) var access: AccessStatus =
    switch ControlAccess.current {
    case .missing: .missing
    case .someApps: .someApps
    case .allApps: .granted
    }
  private(set) var awaitingPermission = false
  /// The permission whose page Pim opened last.
  private(set) var openedPermission: PermissionGuide.Access?
  var trusted: Bool { access != .missing && access != .someApps }
  private(set) var screenAccess: ScreenAccess = .missing
  @ObservationIgnored var readLoginStatus: () -> SMAppService.Status = {
    SMAppService.mainApp.status
  }
  @ObservationIgnored var updateLogin: (Bool) throws -> Void = { enabled in
    if enabled {
      try SMAppService.mainApp.register()
    } else {
      try SMAppService.mainApp.unregister()
    }
  }
  private var loginStatus = SMAppService.mainApp.status
  var login: Bool { loginStatus == .enabled }
  private var loginError = false
  private(set) var language = Preferences.language
  private(set) var keyboards = Preferences.perAppKeyboards()
  private(set) var overrides = Preferences.appOverrides()
  private(set) var modes = Preferences.appModes()
  private var remembers = Set(Preferences.lastUsedKeyboards().keys)
  private var shortcutRevision = 0
  private(set) var recording: SettingsItem.ID?
  private(set) var shortcutError: (id: SettingsItem.ID, message: String)?
  private var monitor: Any?

  init(
    models: LocalModelStore = LocalModelStore(), apple: AppleServices = AppleServices(),
    voiceAssets: VoiceAssets = .shared, labs: LabsRecord = .shared,
    keyboardLab: KeyboardLab = KeyboardLab()
  ) {
    self.labs = labs
    self.keyboardLab = keyboardLab
    self.apple = apple
    self.models = models
    self.voiceAssets = voiceAssets
  }

  func setSelectionButton(_ enabled: Bool) {
    Preferences.setShowsSelectionButton(enabled)
    selectionButton = enabled
    onSelectionButtonChange()
  }

  func setShowsModelName(_ enabled: Bool) {
    UserDefaults.standard.set(enabled, forKey: Preferences.showModelNameKey)
    showsModelName = enabled
  }

  func setResultPosition(_ position: AIResultPosition) {
    Preferences.setResultPosition(position)
    resultPosition = position
  }

  func resultMode(for action: ShortcutAction) -> AIResultMode {
    _ = aiRevision
    return Preferences.resultMode(action)
  }

  func setResultMode(_ mode: AIResultMode, for action: ShortcutAction) {
    Preferences.setResultMode(mode, for: action)
    aiRevision += 1
  }

  func comparison(for action: ShortcutAction) -> ComparisonMode {
    _ = aiRevision
    return Preferences.comparison(action)
  }

  func setComparison(_ mode: ComparisonMode, for action: ShortcutAction) {
    Preferences.setComparison(mode, for: action)
    aiRevision += 1
  }

  func setNoticesEnabled(_ enabled: Bool) {
    Preferences.setNoticesEnabled(enabled)
    noticesEnabled = enabled
    aiRevision += 1
  }

  func showsNotice(for action: ShortcutAction) -> Bool {
    _ = aiRevision
    return Preferences.showsCommandNotice(action)
  }

  func setShowsNotice(_ enabled: Bool, for action: ShortcutAction) {
    Preferences.setShowsNotice(enabled, for: action)
    aiRevision += 1
  }

  var modelMode: ModelMode {
    _ = aiRevision
    return Preferences.modelMode()
  }

  func setModelMode(_ mode: ModelMode) {
    models.setMode(mode)
    aiRevision += 1
    dropUnreachable()
    onChange()
  }

  func modelID(for route: ModelRoute) -> String {
    _ = aiRevision
    return models.selectedID(for: route)
  }

  func taskModel(_ task: ModelTask) -> String {
    _ = aiRevision
    return Preferences.taskModel(task)
  }

  func followsTask(_ route: ModelRoute) -> Bool {
    _ = aiRevision
    return Preferences.followsTask(route)
  }

  var hasOverrides: Bool {
    ModelTask.allCases.flatMap(\.routes).contains { !followsTask($0) }
  }

  func accepts(_ id: String, for route: ModelRoute) -> Bool {
    id == LocalModel.appleID
      || LocalModel.allModels.contains {
        $0.id == id && $0.supports(route: route) && models.state(of: $0) == .installed
          && models.runtimeAvailable && !models.isRemoving(id)
      }
  }

  func setTaskModel(_ id: String, for task: ModelTask) {
    guard modelMode == .custom, accepts(id, for: task.primary) else { return }
    Preferences.setTaskModel(id, for: task)
    modelChoiceChanged()
  }

  func setModelID(_ id: String?, for route: ModelRoute) {
    guard modelMode == .custom else { return }
    if let id {
      guard accepts(id, for: route) else { return }
    } else if !canInheritModel(for: route) {
      return
    }
    Preferences.setOverride(id, for: route)
    modelChoiceChanged()
  }

  func canInheritModel(for route: ModelRoute) -> Bool {
    guard let task = route.task else { return false }
    return !models.isRemoving(taskModel(task))
  }

  var canResetOverrides: Bool {
    ModelTask.allCases.flatMap(\.routes).allSatisfy { followsTask($0) || canInheritModel(for: $0) }
  }

  func resetOverrides() {
    guard modelMode == .custom, canResetOverrides else { return }
    for task in ModelTask.allCases {
      for route in task.routes { Preferences.setOverride(nil, for: route) }
    }
    Preferences.setModelID(LocalModel.appleID, for: .otherTranslation)
    modelChoiceChanged()
  }

  private func modelChoiceChanged() {
    models.releaseUnusedSessions()
    aiRevision += 1
    onChange()
  }

  func refreshModelLibrary() async {
    if ai { models.refreshInventory() }
    if voice.enabled { voiceAssets.refresh() }
    if ai { await refreshAppleServices() }
  }

  func removeVoiceAssets() async {
    libraryState.failedVoiceRemoval = nil
    do {
      try await voiceAssets.remove()
      if Preferences.voice().engine == .lomasub { editVoice { $0.engine = .apple } }
    } catch {
      libraryState.failedVoiceRemoval = voiceAssets.fileStamps
    }
  }

  func remove(_ model: LocalModel) async {
    libraryState.failedRemoval = nil
    let stamp = models.fileStamp(for: model)
    guard (try? await models.remove(model)) == true else {
      libraryState.failedRemoval = (model, stamp)
      return
    }
    Preferences.clearModelID(model.id)
    aiRevision += 1
    onChange()
  }

  func select(_ next: SettingsPane) { navigate(to: .root(next)) }

  var panes: [SettingsPane] { SettingsPane.allCases.filter { canReach(.root($0)) } }

  private func canReach(_ destination: Destination) -> Bool {
    switch destination {
    case .languages: ai && modelMode == .custom
    case .root(.localModels): ai || voice.enabled
    case .root: true
    }
  }

  private func dropUnreachable() {
    guard !([destination] + back + forward).allSatisfy(canReach) else { return }
    if !canReach(destination) { restore(destination == .languages ? .ai : .general) }
    func coalesced(_ stack: [Destination]) -> [Destination] {
      var result: [Destination] = []
      for item in stack where canReach(item) && result.last != item { result.append(item) }
      if result.last == destination { result.removeLast() }
      return result
    }
    back = coalesced(back)
    forward = coalesced(forward)
  }

  func navigate(to next: Destination) {
    guard destination != next, canReach(next) else { return }
    back.append(destination)
    forward.removeAll()
    display(next)
  }

  func restore(_ next: SettingsPane) {
    if canReach(.root(next)) { display(.root(next)) }
  }

  private func display(_ next: Destination) {
    stopRecording()
    clearReveal()
    if !query.isEmpty && !matchingPanes.contains(next.pane) { query = "" }
    destination = next
  }

  func restoreNavigation(from previous: SettingsModel) {
    capsSetting = previous.capsSetting
    keyboardLab = previous.keyboardLab
    // An in-flight removal can finish after the language change rebuilds this window.
    libraryState = previous.libraryState
    back = previous.back
    forward = previous.forward
    display(previous.destination)
  }

  func goBack() {
    guard let next = back.popLast() else { return }
    forward.append(destination)
    display(next)
  }

  func goForward() {
    guard let next = forward.popLast() else { return }
    back.append(destination)
    display(next)
  }

  private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var matchingPanes: [SettingsPane] {
    let term = searchTerm
    guard !term.isEmpty else { return panes }
    return panes.filter { pane in
      pane.searchNames.contains { $0.localizedCaseInsensitiveContains(term) }
        || groups(for: pane, forSearch: true).contains { group in
          group.title.localizedCaseInsensitiveContains(term)
            || group.items.contains { $0.matches(term) }
        }
    }
  }

  func submitSearch() {
    let term = searchTerm
    guard !term.isEmpty else { return }
    let matches = matchingPanes
    let namedPane = matches.first { pane in
      pane.searchNames.contains { $0.localizedCaseInsensitiveCompare(term) == .orderedSame }
    }
    let exactTitle: (SettingsItem) -> Bool = {
      $0.title.localizedCaseInsensitiveCompare(term) == .orderedSame
    }
    let preferred =
      namedPane
      ?? matches.first { candidate in
        groups(for: candidate, forSearch: true).contains { $0.items.contains(where: exactTitle) }
      }
    guard let first = preferred ?? matches.first else { return }
    if pane != first { select(first) }
    let matchingGroups = groups(for: first, forSearch: true)
    let items = matchingGroups.flatMap(\.items)
    // A search for a model name should reveal the download, not its recommendation.
    let download = items.first {
      if case .model = $0.id { return $0.matches(term) }
      return false
    }
    let exact = items.first(where: exactTitle)
    let match = items.first { $0.matches(term) }
    let group = matchingGroups.first { $0.title.localizedCaseInsensitiveContains(term) }
    let target = (exact ?? download ?? match ?? group?.items.first)?.id
    if target == nil { select(first) }
    revealRow(target)
  }

  func revealRow(_ id: SettingsItem.ID?) {
    var target = id
    switch id {
    case .model, .appleModelInfo, .lomasubModel:
      select(.localModels)
    case .aiModel:
      if canReach(.languages) {
        navigate(to: .languages)
      } else {
        select(.ai)
        target = .modelMode
      }
    case .permission, .screenPermission, .voicePermission:
      select(.permissions)
    default:
      if pane == .ai { select(.ai) }
    }
    reveal = target
    revealCount += 1
  }

  func clearReveal() { reveal = nil }

  func refreshAssistance() {
    exceptions = Preferences.layoutSettings().exceptions.words
    tone = Preferences.aiOptions().tone
    translationTarget = Preferences.translationTarget()
    capsSetting.enabled = Preferences.capsLockNoDelay
    auto = Preferences.mode == "Auto"
    ai = Preferences.aiEnabled()
    captureText = Preferences.featureEnabled(.captureText)
    checksEnglish = Preferences.checksEnglish()
    countsMistakes = MistakeCount.isOn()
    libraryState.voice = Preferences.voice()
    showsVoiceModelName = Preferences.showsVoiceModelName()
    selectionButton = Preferences.showsSelectionButton()
    showsModelName = Preferences.showsModelName()
    resultPosition = Preferences.resultPosition()
    noticesEnabled = Preferences.noticesEnabled()
    aiRevision += 1
    shortcutRevision += 1
    dropUnreachable()
  }

  func refreshSystem() {
    readAppSettings()
    recheck()
    refreshLogin()
    keyboardLab.refresh()
  }

  func setCaps(_ enabled: Bool) {
    capsSetting.set(enabled)
    onChange()
  }

  enum TypingMode: CaseIterable, Hashable {
    case auto, suggest, off

    var label: Localized {
      switch self {
      case .auto: Localized("แก้อัตโนมัติ", "Auto")
      case .suggest: Localized("แนะนำ", "Suggest")
      case .off: Localized("ปิด", "Off")
      }
    }

    @MainActor var title: String { label.s }
  }

  var typingMode: TypingMode {
    auto ? .auto : labs.isOn ? .suggest : .off
  }

  func setTypingMode(_ mode: TypingMode) {
    let wantsAuto = mode == .auto
    let wantsSuggest = mode == .suggest
    guard auto != wantsAuto || labs.isOn != wantsSuggest else { return }
    auto = wantsAuto
    Preferences.setAutoMode(wantsAuto)
    labs.setOn(wantsSuggest)
    onModeChange()
  }

  func toggleTypingMode(_ choice: TypingMode) {
    setTypingMode(typingMode == choice ? .off : choice)
  }

  var spellingLanguages: Set<SpellingLanguage> { labs.spellingLanguages }

  func isSpellingEnabled(_ language: SpellingLanguage) -> Bool {
    spellingLanguages.contains(language)
  }

  func setSpelling(_ language: SpellingLanguage, enabled: Bool) {
    guard isSpellingEnabled(language) != enabled else { return }
    labs.setSpelling(language, enabled: enabled)
    onModeChange()
  }

  var spellingSummary: String {
    let count = spellingLanguages.count
    let total = SpellingLanguage.allCases.count
    return Localized("เปิด \(count) จาก \(total)", "\(count) of \(total) on").s
  }

  private var spellingDetail: String {
    switch (isSpellingEnabled(.thai), isSpellingEnabled(.english)) {
    case (false, false): S.spellingDetail.s
    case (true, false):
      Localized(
        "กำลังตรวจภาษาไทยขณะพิมพ์ คลิกเพื่อแก้ทีละคำ",
        "Checking Thai as you type. Click to fix one word at a time."
      ).s
    case (false, true):
      Localized(
        "กำลังตรวจภาษาอังกฤษขณะพิมพ์ คลิกเพื่อแก้ทีละคำ",
        "Checking English as you type. Click to fix one word at a time."
      ).s
    case (true, true):
      Localized(
        "กำลังตรวจภาษาไทยและภาษาอังกฤษขณะพิมพ์ คลิกเพื่อแก้ทีละคำ",
        "Checking Thai and English as you type. Click to fix one word at a time."
      ).s
    }
  }

  func newException(_ value: String) -> String? {
    let word = LayoutExceptions.normalized(value)
    guard !word.isEmpty, !word.contains(where: \.isWhitespace), !exceptions.contains(word)
    else { return nil }
    return word
  }

  func addException(_ value: String) {
    guard let word = newException(value) else { return }
    exceptions.insert(word)
    saveExceptions()
  }

  func removeException(_ word: String) {
    exceptions.remove(word)
    saveExceptions()
  }

  private func saveExceptions() {
    Preferences.setExceptionWords(exceptions)
    onChange()
  }

  func setAI(_ enabled: Bool) {
    stopRecording()
    Preferences.setAIEnabled(enabled)
    ai = enabled
    if enabled { recheckScreenAccess() } else { models.cancelAll() }
    dropUnreachable()
    onChange()
  }

  func setCaptureText(_ enabled: Bool) {
    stopRecording()
    Preferences.setCaptureTextEnabled(enabled)
    captureText = enabled
    if enabled { recheckScreenAccess() }
    onChange()
  }

  func setChecksEnglish(_ enabled: Bool) {
    stopRecording()
    Preferences.setChecksEnglish(enabled)
    checksEnglish = enabled
    onChange()
  }

  func setCountsMistakes(_ enabled: Bool) {
    stopRecording()
    MistakeCount.setOn(enabled)
    countsMistakes = enabled
    onChange()
  }

  func setTone(_ tone: RewriteTone) {
    UserDefaults.standard.set(tone.rawValue, forKey: "rewriteTone")
    self.tone = tone
  }

  func setTranslationTarget(_ target: TranslationLanguage?) {
    Preferences.setTranslationTarget(target)
    translationTarget = Preferences.translationTarget()
  }

  func setLanguage(_ value: AppLanguage) {
    Preferences.setLanguage(value)
    language = value
    onChange()
    onLanguageChange()
  }

  func refreshLogin() {
    let status = readLoginStatus()
    if status != loginStatus { loginError = false }
    loginStatus = status
  }

  private var loginDetail: String? {
    if loginStatus == .requiresApproval { return S.loginApproval.s }
    return loginError ? S.loginFailed.s : nil
  }

  func setLogin(_ enabled: Bool) {
    let updated = (try? updateLogin(enabled)) != nil
    refreshLogin()
    loginError = !updated || login != enabled
  }

  func recheck() {
    // The status poll must never restart the input monitor or resume a paused session.
    let status = inputStatus()
    let next: AccessStatus =
      switch readAccess() {
      case .missing: .missing
      case .someApps: .someApps
      case .allApps: status.paused ? .paused : status.running ? .granted : .stopped
      }
    if access != next { access = next }
    if trusted && awaitingPermission { awaitingPermission = false }
    if pane == .permissions { refreshVoiceAccess() }
    if usesScreen { recheckScreenAccess() }
    let layout = setup == .all ? nil : readMissingKeyboard()
    let keyboard = layout.map { Keyboard.shippedName(of: $0) ?? ($0 == .thai ? "Thai" : "ABC") }
    if missingKeyboard != keyboard { missingKeyboard = keyboard }
  }

  func recheckScreenAccess() {
    if readScreenAccess() {
      if screenAccess != .granted { screenAccess = .granted }
      if usesScreen { onScreenshotReady() }
    } else if screenAccess == .granted
      || screenAccess == .missing && Preferences.requestedScreenAccess
    {
      // macOS won't prompt again for a revoked or previously denied permission.
      screenAccess = .needsSettings
    }
  }

  private func askForScreenAccess() {
    screenAccess = .needsSettings
    Preferences.requestedScreenAccess = true
    requestScreenAccess()
    recheckScreenAccess()
  }

  enum CaptureAccess { case granted, prompted, guided }

  /// macOS answers only the first request with its own prompt. After that, a capture without
  /// access opens the permission guide so the command still leads somewhere.
  func requestCaptureAccess() -> CaptureAccess {
    recheckScreenAccess()
    if screenAccess == .needsSettings {
      onShowPermissionSetup()
      return .guided
    }
    if screenAccess == .missing { askForScreenAccess() }
    return screenAccess == .granted ? .granted : .prompted
  }

  func openScreenPermission() {
    if screenAccess == .missing {
      recheckScreenAccess()
      if screenAccess == .granted { return }
    }
    openedPermission = .screen
    if screenAccess == .missing { askForScreenAccess() } else { openScreenSettings() }
    if screenAccess != .granted { onPermissionGuide(.screen) }
  }

  func revealPermissionIfNeeded() {
    guard pane == .general || pane == .permissions,
      !trusted || access == .stopped
    else { return }
    query = ""
    revealRow(.permission)
  }

  func recoverInput(ifStill expected: AccessStatus) {
    recheck()
    guard access == expected, expected == .paused || expected == .stopped else { return }
    _ = onEnable()
    recheck()
  }

  func openPermission() {
    let access = readAccess()
    awaitingPermission = access != .allApps
    openedPermission = .accessibility
    // From macOS 27.3 this shows no question. It lists Pim under Recently Requested.
    if S.accessMoved, access == .missing { requestAccess() }
    openSystemSettings()
    if awaitingPermission { onPermissionGuide(.accessibility) }
  }

  func addApplication(at url: URL) {
    guard let bundle = Bundle(url: url)?.bundleIdentifier, bundle != Preferences.ownBundle else {
      return
    }
    guard !configuredApps.contains(bundle) else { return }
    setAssistant(true, for: bundle)
  }

  func addApp() {
    chooseApp(addApplication(at:))
  }

  private static func chooseApplication(completion: @escaping (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowedContentTypes = [.application]
    panel.begin { response in
      if response == .OK, let url = panel.url { completion(url) }
    }
  }

  var configuredApps: [String] {
    Set(keyboards.keys).union(overrides.keys).union(modes.keys).union(remembers).sorted()
  }

  func keyboard(for bundle: String) -> AppKeyboard {
    if remembers.contains(bundle) { return .lastUsed }
    switch keyboards[bundle] {
    case .english: return .english
    case .thai: return .thai
    case nil: return .inherited
    }
  }

  func setKeyboard(_ value: AppKeyboard, for bundle: String) {
    if overrides[bundle] == nil { Preferences.setAssistantEnabled(true, for: bundle) }
    switch value {
    case .lastUsed: Preferences.useLastKeyboard(for: bundle)
    case .english: Preferences.setPerAppKeyboard(.english, for: bundle)
    case .thai: Preferences.setPerAppKeyboard(.thai, for: bundle)
    case .inherited: Preferences.setPerAppKeyboard(nil, for: bundle)
    }
    readAppSettings()
    onChange()
  }

  func setMode(_ mode: AppMode, for bundle: String) {
    Preferences.setAppMode(mode, for: bundle)
    readAppSettings()
    onModeChange()
    onChange()
  }

  func appAIRule(for bundle: String) -> AppAIRule {
    _ = aiRevision
    return Preferences.appAI(in: bundle)
  }

  func setAppAIRule(_ rule: AppAIRule, for bundle: String) {
    if overrides[bundle] == nil { Preferences.setAssistantEnabled(true, for: bundle) }
    Preferences.setAppAI(rule, for: bundle)
    aiRevision += 1
    readAppSettings()
    onChange()
  }

  func setAssistant(_ enabled: Bool?, for bundle: String) {
    Preferences.setAssistantEnabled(enabled, for: bundle)
    aiRevision += 1
    readAppSettings()
    onChange()
  }

  private func readAppSettings() {
    keyboards = Preferences.perAppKeyboards()
    overrides = Preferences.appOverrides()
    modes = Preferences.appModes()
    remembers = Set(Preferences.lastUsedKeyboards().keys)
  }

  func enabled(_ action: ShortcutAction) -> Bool { action.feature.map(isOn) ?? true }

  func shortcutTitle(_ action: ShortcutAction) -> String {
    if .shortcut(action) == recording {
      return shortcutError == nil ? S.recording.s : S.shortcutRejected.s
    }
    _ = shortcutRevision
    return Preferences.shortcutIsOff(action) ? S.shortcutOff.s : Preferences.shortcut(action).title
  }

  func record(_ target: SettingsItem.ID) {
    if case .shortcut(let action) = target, !enabled(action) { return }
    stopRecording()
    recording = target
    let capsLocked = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
    Preferences.recording = true
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) {
      [weak self] event in
      let consumed = MainActor.assumeIsolated {
        guard let self else { return false }
        if event.type == .keyDown && event.isARepeat { return true }
        if event.keyCode == 53 {
          self.stopRecording()
          return true
        }
        if event.type == .flagsChanged && event.keyCode != 57 { return false }
        if event.keyCode == 57 { CapsLockDelay.restoreLock(capsLocked) }
        let shortcut = Shortcut(key: Int64(event.keyCode), flags: event.cgEvent?.flags ?? [])
        self.assign(shortcut, to: target)
        return true
      }
      return consumed ? nil : event
    }
  }

  func assign(_ key: Shortcut, to target: SettingsItem.ID) {
    let saved: Bool
    switch target {
    case .shortcut(let action):
      saved = Preferences.save(key, for: action)
    case .voiceShortcut(let gesture):
      saved = Preferences.saveVoiceShortcut(key, for: gesture)
    default: return
    }
    if saved {
      stopRecording()
      refreshAssistance()
      onChange()
      return
    }
    let message: String
    if let owner = owner(of: key, besides: target) {
      message = (owner.isOn ? S.shortcutTaken : S.shortcutKept)(owner.title)
    } else if key.modifiers == 0 {
      message =
        Localized(
          "กด Control, Option, Shift หรือ Command ร่วมด้วยอย่างน้อยหนึ่งปุ่ม",
          "Include Control, Option, Shift, or Command."
        ).s
    } else {
      message = S.shortcutRejectedHelp.s
    }
    shortcutError = (target, message)
  }

  private func owner(
    of key: Shortcut, besides target: SettingsItem.ID
  ) -> (title: String, isOn: Bool)? {
    if let action = ShortcutAction.allCases.first(where: {
      .shortcut($0) != target && Preferences.shortcut($0) == key
    }) {
      return (shortcut(action).title, enabled(action))
    }
    return voiceShortcutItems.first { item in
      guard item.id != target, case .voiceShortcut(let gesture) = item.id else { return false }
      // Hold and double-tap may share a key. Only the other gestures can be in the way.
      if case .voiceShortcut = target, gesture == .hold { return false }
      return voice.shortcuts[gesture] == key
    }.map { ($0.title, voice.enabled) }
  }

  func stopRecording() {
    shortcutError = nil
    guard recording != nil else { return }
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    recording = nil
    Preferences.recording = false
  }

  func resetShortcuts() {
    for action in ShortcutAction.allCases {
      UserDefaults.standard.removeObject(forKey: "shortcut.\(action.rawValue)")
    }
    stopRecording()
    var reset = Preferences.voice()
    reset.shortcuts = VoiceShortcuts()
    Preferences.setVoice(reset)
    refreshAssistance()
    onChange()
  }

  private var typingModeDetail: String {
    _ = shortcutRevision
    let shortcut = Preferences.shortcut(.layout)
    switch typingMode {
    case .auto:
      return Localized(
        "แก้คำผิดแป้นและสลับภาษาให้ระหว่างพิมพ์",
        "Correct layout mistakes and switch keyboards as you type."
      ).s
    case .suggest:
      guard shortcut != .unassigned else {
        return Localized(
          "คลิกปุ่มท้ายคำแนะนำเพื่อใช้คำนั้น", "Click the button beside a suggestion to accept it."
        ).s
      }
      return Localized(
        "กด %@ เพื่อแก้ทุกคำที่ขีดเส้นใต้ หรือคลิกปุ่มท้ายคำแนะนำเพื่อใช้คำที่แสดง",
        "Press %@ to fix all underlined words or click the button beside a suggestion to accept it."
      )(shortcut.title)
    case .off:
      guard shortcut != .unassigned else {
        return Localized(
          "ตั้งปุ่มแก้ภาษาในหน้าปุ่มลัดเพื่อแก้คำเอง",
          "Assign a key in Shortcuts to fix layout mistakes manually."
        ).s
      }
      return Localized("กด %@ เมื่อต้องการแก้คำผิดแป้น", "Press %@ to fix a layout mistake.")(
        shortcut.title)
    }
  }

  typealias Group = (title: String, items: [SettingsItem])

  func groups(for pane: SettingsPane, forSearch: Bool = false) -> [Group] {
    switch pane {
    case .general:
      let essentials: [SettingsItem] = [
        .init(
          id: .auto, title: Localized("เมื่อพิมพ์ผิดแป้น", "Wrong keyboard layout").s,
          detail: typingModeDetail,
          help: S.autoFixDetail.s,
          keywords: TypingMode.allCases.flatMap { [$0.label.th, $0.label.en] } + [
            "Manual", "Labs",
            "Auto-correct", S.autoFix.en, S.autoFix.th, "แก้คำที่พิมพ์ผิดแป้นอัตโนมัติ",
          ]),
        .init(
          id: .spelling, title: S.spelling.s, detail: spellingDetail,
          keywords: [
            S.spelling.th, S.spelling.en, "ตรวจคำสะกดไทย", "Check Thai spelling",
            "ตรวจคำสะกดอังกฤษ", "Check English spelling", "Thai spelling", "English spelling",
            "spelling", "spell check", "spellcheck", "typo", "Suggest", "สะกดผิด", "พิมพ์ตก",
            "คำผิด", "แนะนำ",
          ] + SpellingLanguage.allCases.flatMap { [$0.label.th, $0.label.en] }),
        .init(
          id: .shortcuts, title: S.shortcuts.s, keywords: [S.openShortcuts.s]),
        .init(
          id: .tutorial, title: Tutorial.windowTitle.s,
          detail: Localized(
            "ฝึกแก้ผิดแป้น แปล และพิมพ์ด้วยเสียงในหน้าต่างของ Pim",
            "Practice fixing layout, translating and dictating in Pim’s own window."
          ).s,
          keywords: [
            Tutorial.windowTitle.en, Tutorial.windowTitle.th, "first run", "practice", "help",
            "เริ่มต้นใช้งาน", "ลองใช้",
          ]),
        .init(
          id: .caps, title: S.capsLock.s,
          detail: (capsSetting.failed ? S.capsLockFailed : S.capsLockSummary).s,
          help: S.capsLockDetail.s,
          keywords: ["Caps Lock"]),
      ]
      let apps = configuredApps
      let manage = SettingsItem(
        id: .apps, title: S.perAppKeyboardGroup.s,
        detail: apps.isEmpty
          ? S.perAppKeyboardEmpty.s
          : Localized(
            "ตั้งค่าไว้ \(apps.count) แอป",
            "\(apps.count) \(apps.count == 1 ? "app" : "apps") configured"
          ).s,
        help: S.perAppKeyboardDetail.s,
        keywords: [
          S.perAppAssistant.s, S.perAppKeyboardAdd.s, S.perAppKeyboardRow.s,
          "ผู้ช่วย", "Assistant", "assistance",
          "terminal", "keyboard", "input source", "mode", "Last Used", "ABC", "U.S.",
          "Thai", AppKeyboard.lastUsed.title,
        ] + apps + apps.map(Self.displayName))
      let system: [SettingsItem] = [
        .init(
          id: .usage, title: S.statistics.s,
          keywords: [
            S.statistics.en, S.statistics.th, "usage", "statistics", "reset", "export",
            "diagnostics", "log", "ส่งออก", "วินิจฉัย", "บันทึก", "privacy", "ความเป็นส่วนตัว",
          ]),
        .init(
          id: .login, title: S.loginItem.s,
          detail: loginDetail, help: S.loginItemDetail.s),
        .init(
          id: .language, title: S.languageGroup.s, detail: S.languageDetail.s,
          keywords: AppLanguage.allCases.flatMap { [$0.label.th, $0.label.en] }
            + [S.languageGroup.th, S.languageGroup.en]),
        .init(
          id: .noticesMaster,
          title: Localized("แสดงข้อความสถานะ", "Show status messages").s,
          subsection: S.statusMessages.s,
          detail: Localized(
            "ใช้กับทุกคำสั่ง ปิดแล้วจะยังเห็นผลลัพธ์และข้อความแจ้งข้อผิดพลาด",
            "Applies to every command. When this is off, Pim still shows results and errors."
          ).s,
          keywords: ["Show status notices", "pill", "HUD", "แสดงการแจ้งเตือนสถานะ"]),
        noticeItem(.layout), noticeItem(.undo),
      ]
      return [
        (S.essentialsGroup.s, essentials),
        (
          Localized("กฎการพิมพ์", "Typing rules").s,
          [
            .init(
              id: .exceptions, title: S.exceptions.s,
              keywords: [S.exceptions.th, S.exceptions.en, "Auto", "Smart Fix", "df", "CLI"]),
            manage,
          ]
        ),
        (S.systemGroup.s, system),
      ]

    case .permissions:
      var access: [SettingsItem] = [
        .init(
          id: .permission, title: S.permissionGroup.s,
          detail: S.permissionDetail.s,
          keywords: [
            S.permissionGroup.en, S.permissionGroup.th, S.openPermission.s,
            S.recheckPermission.s, "Accessibility access", "การช่วยการเข้าถึง",
            "สิทธิ์ Accessibility", "Permissions",
          ]
        )
      ]
      if usesScreen {
        access.append(
          .init(
            id: .screenPermission, title: S.screenPermission.s,
            detail: screenPermissionDetail,
            keywords: [
              S.screenPermission.en, S.screenPermission.th, "Screen & System Audio Recording",
              "Screen Capture", "จับภาพหน้าจอ",
            ]))
      }
      if voice.enabled { access += voicePermissions.map { $0.item } }
      return [(S.macOSAccessGroup.s, access)]

    case .voice: return voiceGroups(forSearch: forSearch)
    case .labs: return labsGroups
    case .captureText:
      let action = ShortcutAction.captureText
      var items = [
        SettingsItem(
          id: .captureText, title: S.captureTextEnabled.s, detail: S.captureTextPurpose.s,
          keywords: [
            S.captureTextEnabled.th, S.captureTextEnabled.en, action.title, action.floatingTitle,
            "OCR", "Screenshot", "คลิปบอร์ด", "จับภาพหน้าจอ",
          ])
      ]
      if captureText {
        items.append(
          .init(
            id: .captureShortcut, title: S.shortcuts.s,
            detail: forSearch ? nil : shortcutTitle(action)))
      }
      return [(S.captureTextPane.s, items)]
    case .ai:
      let master = SettingsItem(
        id: .ai, title: S.aiEnabled.s, detail: ai ? nil : S.aiPurpose.s,
        help: S.aiEnabledSummary.s + " " + S.aiEnabledDetail.s,
        keywords: [
          "AI Mode", "Apple Intelligence", "Translation", "Rewrite", S.aiEnabled.th,
          S.aiEnabled.en,
        ])
      guard ai else { return [(S.aiPane.s, [master])] }
      let floating: [SettingsItem] = [
        .init(
          id: .selectionButton,
          title: Localized(
            "แสดงปุ่ม Pim เมื่อลากเลือกข้อความ",
            "Show the Pim button when you drag to select"
          ).s,
          help: Localized(
            "กดปุ่ม Pim เพื่อแปลหรือเรียบเรียงใหม่",
            "Click the Pim button to translate or rewrite."
          ).s,
          keywords: [
            "floating button", "Writing Tools", "ปุ่มลอย", "Show floating selection button",
            "แสดงปุ่มลอยข้างข้อความที่เลือก",
          ]),
        .init(
          id: .resultPosition,
          title: Localized("ตำแหน่งหน้าต่างผลลัพธ์", "Result window position").s,
          help: Localized(
            "ผลลัพธ์จะเปิดบนจอที่สั่งงาน",
            "Results open on the display where you started."
          ).s,
          keywords: ["position", "anchor", "display", "ตำแหน่ง"]),
      ]
      let translationAndRewrite: [SettingsItem] = [
        .init(
          id: .translationTarget,
          title: Localized("แปลภาษาอื่นเป็น", "Translate other languages to").s,
          subsection: Localized("การแปล", "Translation").s,
          detail: Localized(
            "ภาษาไทยกับอังกฤษจะแปลสลับกันอัตโนมัติ",
            "Thai and English translate to each other automatically."
          ).s,
          keywords: ["Language", "Translate to", "แปลเป็นภาษา", "แปลภาษาอื่นเป็น", "ปลายทาง", "target"]),
        .init(
          id: .glossary,
          title: GlossarySheet.title.s,
          keywords: ["glossary", "dictionary", "ศัพท์", "คำเฉพาะ"]),
        .init(
          id: .comparison(.translation),
          title: Localized("แสดงต้นฉบับคู่กับคำแปล", "Show original text").s,
          detail: Localized(
            "ต้นฉบับอยู่เหนือคำแปลในหน้าต่างเดียวกัน",
            "The original appears above the translation."
          ).s,
          keywords: ["Show original in Translate", "ต้นฉบับในหน้าต่างแปล", "compare", "เปรียบเทียบ"]),
        .init(
          id: .tone,
          title: Localized("สำนวนที่ใช้เรียบเรียงใหม่", "Rewrite tone").s,
          subsection: Localized("การเรียบเรียงใหม่", "Rewrite").s,
          help: Localized(
            "เปลี่ยนสำนวนเฉพาะครั้งได้จากเมนู … ในหน้าต่างคำแปล",
            "Use the … menu on a translation to change the tone once."
          ).s,
          keywords: ["Tone", "สำนวนการเรียบเรียงใหม่"]
            + RewriteTone.allCases.flatMap {
              [$0.title(thai: false), $0.title(thai: true)]
            }),
        .init(
          id: .resultMode(.rewrite),
          title: Localized("หลังเรียบเรียงใหม่", "After rewriting").s,
          detail: Localized(
            "ถ้าเห็นลิงก์หรืออีเมลในข้อความ Pim จะให้ดูผลก่อนเสมอ ถ้าแทนที่ไม่ได้ ยังคัดลอกผลได้",
            "If the text shows a link or an email address, Pim always lets you see the result first. If it can’t replace the text, you can still copy the result."
          ).s,
          keywords: [
            "Rewrite result behavior", "วิธีใช้ผล Rewrite", "Replace", "Suggest", "Preview", "link",
            "ลิงก์",
          ]),
        .init(
          id: .comparison(.rewrite),
          title: Localized("แสดงส่วนที่แก้ไข", "Show changes").s,
          detail: Localized(
            "ขีดฆ่าคำที่ลบ ขีดเส้นใต้คำที่เพิ่ม คัดลอกเฉพาะฉบับแก้ไข",
            "Deletions are crossed out and additions underlined. Copy uses the final text."
          ).s,
          keywords: [
            "Show changes in Rewrite", "ส่วนที่แก้ในหน้าต่างเรียบเรียงใหม่", "compare", "เปรียบเทียบ",
          ]),
      ]
      var modelItems: [SettingsItem] = [
        .init(
          id: .modelMode, title: Localized("เลือกโมเดล", "Model selection").s,
          keywords: [
            "automatic", "อัตโนมัติ", "โหมดโมเดล", "On-device models", "โมเดลบนเครื่อง",
            "Default (Apple)", "ค่าเริ่มต้น (Apple)", "Recommended", "แนะนำ",
          ]
            + ModelMode.allCases.map(\.title)),
        master,
        .init(
          id: .manageModels, title: SettingsPane.localModels.title,
          keywords: [
            "storage", "พื้นที่", "manage", "จัดการ", "Apple services", "downloads", "ดาวน์โหลด",
          ]),
        .init(
          id: .modelName,
          title: Localized("แสดงชื่อโมเดลในผลลัพธ์", "Show model name in results").s,
          help: Localized(
            "ชื่อโมเดลจะอยู่ข้างคำว่า Translate หรือ Rewrite",
            "The model name appears next to Translate or Rewrite."
          ).s,
          keywords: ["model name", "ชื่อโมเดล", "แสดงชื่อโมเดลในหน้าต่างผล"]),
      ]
      if forSearch {
        modelItems += ModelTask.allCases.flatMap(\.routes).map { route in
          SettingsItem(
            id: .aiModel(route), title: route.title,
            keywords: [
              route.action.floatingTitle, route.rawValue, "เลือกแยกตามภาษา", "Choose by language",
            ])
        }
      }
      let check = SettingsItem(
        id: .checkEnglish,
        title: Localized(
          "ตรวจภาษาอังกฤษพร้อมเหตุผล (ทดลอง)", "Check English with reasons (experimental)"
        ).s,
        subsection: Localized("การตรวจภาษา", "Check").s,
        detail: Localized(
          "ใช้โมเดลของ Apple บน Mac เครื่องนี้ อาจมองไม่เห็นบางจุดที่ผิด ตั้งปุ่มลัดได้ในหน้าปุ่มลัด",
          "Uses Apple’s model on this Mac and can miss mistakes. Set a shortcut under Shortcuts."
        ).s,
        keywords: ["Check", "Grammar", "ไวยากรณ์", "แกรมมาร์", "เหตุผล", "Proofread"])
      var checkOptions = [check]
      if isOn(.check) {
        checkOptions.append(
          .init(
            id: .countMistakes,
            title: Localized("นับเรื่องที่ผิดบ่อย", "Count repeated mistakes").s,
            detail: Localized(
              "นับเฉพาะจุดที่คุณกด Replace ในหน้าต่าง Check เก็บแค่ชนิด จำนวน และวันที่เริ่มนับบน Mac เครื่องนี้ ไม่เก็บข้อความ",
              "Counts only what you replaced from a Check result. Keeps the kind, the number and the first day on this Mac, never the text."
            ).s,
            keywords: ["mistakes", "count", "grammar", "นับ", "ผิดบ่อย"]))
      }
      if (MistakeCount.isOn() && isOn(.check)) || MistakeCount.summary().canReset {
        checkOptions.append(
          .init(
            id: .mistakes,
            title: Localized("เรื่องที่ผิดบ่อย", "Repeated mistakes").s,
            keywords: ["mistakes", "mistake", "history", "เรื่องที่ผิดบ่อย", "ดูเรื่องที่ผิดบ่อย"]))
      }
      return [
        (modelItems[0].title, modelItems),
        (Localized("ปุ่ม Pim และผลลัพธ์", "Pim button & results").s, floating),
        (
          Localized("ตัวเลือกข้อความ", "Text options").s,
          translationAndRewrite + checkOptions
        ),
        (
          S.statusMessages.s,
          [ShortcutAction.translation, .rewrite, .check].filter(enabled).map(noticeItem)
        ),
      ]

    case .localModels:
      return [
        (
          Localized("บริการของ Apple", "Apple services").s,
          [
            SettingsItem(
              id: .appleModelInfo, title: Localized("บริการของ Apple", "Apple services").s,
              detail: voice.enabled ? appleSpeechDescription : nil,
              keywords: (ai
                ? ["Apple Translation", "Apple Intelligence", "AFM", "Foundation Models", "ชุดภาษา"]
                : []) + (voice.enabled ? ["Apple Speech", "ถอดเสียงของ Apple"] : []))
          ]
        ),
        (
          Localized("โมเดลเสริม", "Add-on models").s,
          addOns(forSearch: forSearch)
        ),
      ]

    case .shortcuts:
      let reset = SettingsItem(
        id: .reset, title: S.shortcutDefaults.s,
        detail: S.resetShortcutsDetail.s, keywords: [S.resetShortcuts.s])
      let screenCapture = [
        ShortcutAction.screenshot, .captureText, .translation, .rewrite, .check, .quickActions,
      ].filter(enabled).map(shortcut)
      let groups: [Group] = [
        (S.voicePane.s, voice.enabled ? voiceShortcutItems : []),
        (S.layoutGroup.s, [shortcut(.layout), shortcut(.undo)]),
        ((ai ? S.aiShortcutsGroup : S.captureTextPane).s, screenCapture),
        (Localized("คืนค่าเริ่มต้น", "Restore defaults").s, [reset]),
      ]
      return groups.filter { !$0.items.isEmpty }
    }
  }

  var screenPermissionDetail: String {
    (!captureText
      ? S.screenPermissionTranslate : ai ? S.screenPermissionDetail : S.screenPermissionCopy).s
  }

  static func displayName(_ bundle: String) -> String {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
      return bundle
    }
    let name = FileManager.default.displayName(atPath: url.path)
    return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
  }

  func addOns(forSearch: Bool = false) -> [SettingsItem] {
    (ai ? modelOptions(forSearch: forSearch) : []) + (voice.enabled ? [lomasubItem] : [])
  }

  var installedModels: [LocalModel] {
    LocalModel.allModels.filter { models.hasStoredEntry($0) }
  }

  func libraryModel(_ id: String) -> LocalModel? {
    LocalModel.allModels.first { $0.id == id }
  }

  func selectedForWork(_ model: LocalModel) -> Bool {
    ModelRoute.allCases.contains { modelID(for: $0) == model.id }
  }

  var appleSpeechDescription: String {
    Localized(
      "ถอดเสียงบนเครื่องในภาษาที่รองรับ macOS จัดการไฟล์และอาจเตรียมภาษาเมื่อเริ่มใช้",
      "On-device dictation in supported languages. macOS manages the assets and may prepare a language on first use."
    ).s
  }

  var lomasubItem: SettingsItem {
    let assets = voiceAssets
    let size = ByteCountFormatter.string(fromByteCount: assets.requiredBytes, countStyle: .file)
    let onDisk = ByteCountFormatter.string(fromByteCount: assets.installedBytes, countStyle: .file)
    let detail = Localized("ถอดเสียงภาษาไทย · \(size)", "Thai dictation · \(size)").s
    let selection = voice.engine == .lomasub ? Localized("เลือกไว้ใช้งาน", "Selected").s : nil
    let partial =
      (assets.hasStoredFiles || assets.partialBytes > 0)
        && ![.ready, .downloading].contains(assets.status)
      ? Localized("มีไฟล์บางส่วนขนาด \(onDisk)", "\(onDisk) of assets on disk").s : nil
    let error =
      voiceRemovalFailed
      ? Localized(
        "ย้ายไฟล์ไม่ได้ เพราะไฟล์กำลังใช้งานอยู่หรือไม่สมบูรณ์ ถ้ากำลังพิมพ์ด้วยเสียง ให้หยุดแล้วลองอีกครั้ง",
        "Couldn’t move the files because they are in use or damaged. If you are dictating, stop and try again."
      ).s : nil
    return .init(
      id: .lomasubModel, title: VoiceEngine.lomasub.title,
      detail: [detail, assets.status.detail, selection, partial, error].compactMap { $0 }
        .joined(separator: " · "), keywords: ["MLX", "Thai dictation"])
  }

  var storage: String {
    var bytes = voice.enabled ? voiceAssets.installedBytes : 0
    if ai {
      bytes = LocalModel.allModels.reduce(bytes + models.retainedStageBytes) {
        $0 + models.installedBytes($1) + models.partialBytes($1)
      }
    }
    let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    let pending = ai ? installedModels.filter { models.pendingCleanup($0) } : []
    if !pending.isEmpty {
      let amount = ByteCountFormatter.string(
        fromByteCount: pending.reduce(0) { $0 + models.installedBytes($1) }, countStyle: .file)
      return Localized(
        "ใช้พื้นที่ \(size) มี \(amount) รอตรวจและย้ายไปถังขยะเมื่อปิดการตั้งค่า",
        "Using \(size). \(amount) is pending verification and cleanup when Settings closes."
      ).s
    }
    return Localized("ใช้พื้นที่ \(size)", "Using \(size)").s
  }

  func modelLibraryStatus(_ entry: LocalModel) -> String? {
    if models.isBusy(entry) && models.installedURL(for: entry) != nil {
      return Localized("กำลังใช้งานหรือตรวจสอบ", "In use or verifying").s
    }
    let partial = models.partialBytes(entry)
    var unfinished: String?
    if partial > 0 && !models.isBusy(entry) {
      let part = ByteCountFormatter.string(fromByteCount: partial, countStyle: .file)
      let size = ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file)
      unfinished =
        Localized(
          "ดาวน์โหลดแล้ว \(part) จาก \(size) ถ้าต่อไม่ได้อาจเริ่มใหม่ทั้งไฟล์ รุ่นที่เลิกใช้แล้วอาจถูกลบ",
          "\(part) of \(size) downloaded. Pim may start over if it cannot resume. Obsolete downloads may be removed."
        ).s
    }
    if models.hasStoredEntry(entry)
      && (models.state(of: entry) == .failed || models.state(of: entry) == .spaceNeeded
        || models.installedBytes(entry) != entry.bytes)
    {
      let size = ByteCountFormatter.string(
        fromByteCount: models.installedBytes(entry), countStyle: .file)
      let unverified = Localized(
        "ไฟล์ไม่ครบหรือยังไม่ผ่านการตรวจสอบ · \(size)",
        "Incomplete or unverified · \(size)"
      ).s
      return [unverified, unfinished].compactMap { $0 }.joined(separator: " · ")
    }
    if let unfinished { return unfinished }
    if models.pendingCleanup(entry) {
      return Localized(
        "รอตรวจและย้ายไปถังขยะเมื่อปิดการตั้งค่า",
        "Pending verification and cleanup when Settings closes"
      ).s
    }
    if selectedForWork(entry) {
      return Localized("เลือกไว้ใช้งาน", "Selected").s
    }
    if models.isSavedForCustom(entry.id) {
      return Localized("บันทึกไว้สำหรับโหมดกำหนดเอง", "Saved for Custom").s
    }
    return models.state(of: entry) == .installed
      ? Localized("ติดตั้งแล้ว", "Installed").s : nil
  }

  func modelOptions(forSearch: Bool = false) -> [SettingsItem] {
    (LocalModel.catalog + LocalModel.packs).map { entry in
      let size = ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file)
      let usage: String
      if entry.profile == .chinda4 {
        usage =
          Localized(
            "แปลไทย ↔ อังกฤษ และเรียบเรียงใหม่ได้ทั้งสองภาษา โมเดลโดย iApp แปลงเป็น GGUF โดย mradermacher",
            "Thai and English translation and rewriting. Model by iApp, converted to GGUF by mradermacher."
          ).s
      } else {
        usage = Localized("เรียบเรียงใหม่เท่านั้น", "Rewrite only").s
      }
      var keywords =
        entry.isPack
        ? ["ANE", "Neural Engine", "Core ML", entry.id, "นำเข้า", "import"]
        : ["GGUF", entry.license, entry.id, "download", "ดาวน์โหลด"]
      if forSearch, let status = modelLibraryStatus(entry) { keywords.append(status) }
      return SettingsItem(
        id: .model(entry.id), title: entry.title, detail: "\(size) · \(usage)", keywords: keywords)
    }
  }

  /// Each switch sits with its own command. The one that governs them all is in General.
  private func noticeItem(_ action: ShortcutAction) -> SettingsItem {
    let elsewhere = action.isAI && !noticesEnabled
    return SettingsItem(
      id: .notice(action), title: action.title,
      detail: elsewhere
        ? Localized(
          "เปิด “แสดงข้อความสถานะ” ในหน้าทั่วไปก่อน",
          "Turn on Show status messages in General first."
        ).s : nil,
      keywords: ["notice", action.rawValue])
  }

  private func shortcut(_ action: ShortcutAction) -> SettingsItem {
    let detail =
      switch action {
      case .layout:
        Localized(
          "กดซ้ำภายใน 60 วินาทีก่อนพิมพ์ต่อหรือย้ายเคอร์เซอร์เพื่อย้อนหรือทำซ้ำ",
          "Press again within 60 seconds to undo or redo, before typing or moving the cursor."
        ).s
      case .undo:
        Localized(
          "คืนข้อความภายใน 60 วินาที ก่อนแก้ข้อความนั้น",
          "Undo within 60 seconds, before editing the replacement."
        ).s
      case .screenshot:
        Localized(
          "ลากเลือกพื้นที่ที่จะแปล ต้องเปิดสิทธิ์บันทึกหน้าจอ",
          "Drag to select an area. Requires Screen Recording."
        ).s
      case .captureText:
        Localized(
          "ลากครอบข้อความบนจอเพื่อคัดลอก ต้องเปิดสิทธิ์บันทึกหน้าจอ",
          "Drag over text on the screen to copy it. Requires Screen Recording."
        ).s
      case .translation:
        Localized("ถ้าไม่ได้เลือกข้อความ จะเปิดคำสั่งด่วน", "Opens Quick Actions if nothing is selected.").s
      case .rewrite:
        Localized("เรียบเรียงข้อความในภาษาเดิม", "Keep the original language.").s
      case .check:
        Localized("หาจุดที่ผิดในข้อความภาษาอังกฤษที่เลือก", "Finds mistakes in selected English text.").s
      case .quickActions: action.detail
      }
    let title =
      action == .translation
      ? Localized("แปลข้อความที่เลือก", "Translate Selection").s : action.title
    var keywords = [shortcutTitle(action), action.floatingTitle]
    if action == .translation { keywords.append("Drag to Translate") }
    return .init(
      id: .shortcut(action), title: title, detail: detail, help: action.detail, keywords: keywords)
  }
}

extension SpellingLanguage {
  var label: Localized {
    switch self {
    case .thai: S.languageThai
    case .english: S.languageEnglish
    }
  }

  @MainActor var title: String { label.s }
}

extension SettingsItem.ID {
  var rowID: String { row.id }
  var systemSymbol: String? { row.symbol }

  private var row: (id: String, symbol: String?) {
    switch self {
    case .caps: ("row.caps", "capslock")
    case .auto: ("row.auto", "text.cursor")
    case .tutorial: ("row.tutorial", "play.circle")
    case .spelling: ("row.spelling", "text.badge.checkmark")
    case .ai: ("row.ai", "character.bubble")
    case .captureText: ("row.captureText.enabled", "text.viewfinder")
    case .captureShortcut: ("row.captureText.shortcut", "keyboard")
    case .selectionButton: ("row.selectionButton", nil)
    case .modelName: ("row.modelName", "macwindow")
    case .resultPosition: ("row.resultPosition", "macwindow")
    case .resultMode(let action): ("row.resultMode.\(action.rawValue)", "macwindow")
    case .comparison(let action): ("row.comparison.\(action.rawValue)", "text.magnifyingglass")
    case .tone: ("row.tone", "text.quote")
    case .checkEnglish: ("row.checkEnglish", "text.badge.checkmark")
    case .countMistakes: ("row.countMistakes", "number")
    case .mistakes: ("row.mistakes", "list.number")
    case .translationTarget: ("row.translationTarget", "globe")
    case .glossary: ("row.glossary", "character.book.closed")
    case .noticesMaster: ("row.notice.enabled", "bell.badge")
    case .notice(let action): ("row.notice.\(action.rawValue)", action.settingsSymbol)
    case .aiModel(let route): ("row.aiModel.\(route.rawValue)", route.action.settingsSymbol)
    case .modelMode: ("row.modelMode", "cpu")
    case .manageModels: ("row.manageModels", "internaldrive")
    case .appleModelInfo: ("row.appleModelInfo", "apple.intelligence")
    case .model(let id): ("row.model.\(id)", "cpu")
    case .shortcuts: ("row.shortcuts", "keyboard")
    case .apps: ("row.apps", "macwindow")
    case .usage: ("row.usage", "chart.bar")
    case .exceptions: ("row.exceptions", "text.book.closed")
    case .login: ("row.login", "power")
    case .language: ("row.language", "globe")
    case .permission: ("row.permission", "accessibility")
    case .screenPermission: ("row.screenPermission", "display")
    case .voicePermission(.microphone): ("row.permission.microphone", "mic")
    case .voicePermission(.speech): ("row.permission.speech", "waveform")
    case .shortcut(let action): ("row.\(action.rawValue)", action.settingsSymbol)
    case .voiceEnabled: ("row.voice.enabled", "waveform")
    case .voiceEngine: ("row.voice.engine", "cpu")
    case .voiceModelName: ("row.voice.modelName", "text.bubble")
    case .voiceLanguage: ("row.voice.language", "globe")
    case .voiceMicrophone: ("row.voice.microphone", "mic")
    case .voiceAssets: ("row.voice.assets", "internaldrive")
    case .lomasubModel: ("row.models.lomasub", "internaldrive")
    case .voiceShortcuts: ("row.voice.shortcuts", "keyboard")
    case .voiceShortcut(.hold): ("row.voice.hold", "keyboard")
    case .voiceShortcut(.twice): ("row.voice.twice", "mic")
    case .voiceShortcut(.single): ("row.voice.single", "waveform")
    case .reset: ("row.reset", "arrow.counterclockwise")
    case .labsPimKeyboard: ("row.labs.pimKeyboard", "keyboard")
    case .labsStatus: ("row.labs.status", "dot.radiowaves.left.and.right")
    case .labsWebEditors: ("row.labs.webEditors", "globe")
    case .labsCorrections: ("row.labs.corrections", "clock.arrow.circlepath")
    case .labsCounts: ("row.labs.counts", "chart.bar")
    case .labsFile: ("row.labs.file", "doc.text")
    }
  }
}

extension ShortcutAction {
  fileprivate var settingsSymbol: String {
    switch self {
    case .quickActions: "bolt"
    case .screenshot: "viewfinder"
    case .captureText: "text.viewfinder"
    case .layout: "keyboard"
    case .undo: "arrow.uturn.backward"
    case .translation: "character.bubble"
    case .rewrite: "pencil"
    case .check: "text.badge.checkmark"
    }
  }
}

/// The switch in Settings. Files from before stay until the person decides about them.
@MainActor @Observable final class DiagnosticLogSetting {
  private(set) var enabled: Bool
  private var offeredFolder: ModelFileStamp.DirectoryID?
  var offersRemoval: Bool { offeredFolder != nil }
  private(set) var failed = false
  @ObservationIgnored private let log: DiagnosticLog
  @ObservationIgnored private let defaults: UserDefaults

  init(log: DiagnosticLog = .shared, defaults: UserDefaults = .standard) {
    self.log = log
    self.defaults = defaults
    enabled = Preferences.writesDiagnosticLog(defaults: defaults)
  }

  /// Stop taking events immediately. Show Off only after the last write has returned.
  func set(_ value: Bool) async {
    offeredFolder = nil
    failed = false
    Preferences.setWritesDiagnosticLog(value, defaults: defaults)
    if value {
      enabled = true
      return
    }
    log.invalidatePendingEvents()
    await log.settle()
    do {
      let folder = try await log.removalFolder()
      guard !Preferences.writesDiagnosticLog(defaults: defaults) else { return }
      offeredFolder = folder
    } catch {
      guard !Preferences.writesDiagnosticLog(defaults: defaults) else { return }
      failed = true
    }
    enabled = false
  }

  func keepFiles() {
    offeredFolder = nil
    failed = false
  }

  func removeFiles() async {
    do {
      guard let offeredFolder else { return }
      try await log.removeAll(in: offeredFolder)
      failed = false
      self.offeredFolder = nil
    } catch {
      failed = true
    }
  }
}
