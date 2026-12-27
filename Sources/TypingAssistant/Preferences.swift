import AppKit
import TypingAssistantCore
import os

enum ModelMode: String, CaseIterable {
  case apple, recommended, custom

  @MainActor var title: String {
    switch self {
    case .apple: "Apple"
    case .recommended: Localized("ให้ Pim เลือก", "Let Pim choose").s
    case .custom: Localized("กำหนดเอง", "Custom").s
    }
  }
}

enum ShortcutAction: String, CaseIterable, Sendable {
  case layout, undo, quickActions, rewrite, translation, screenshot, captureText

  /// Floating AI controls stay English-only regardless of App language.
  var floatingTitle: String {
    switch self {
    case .translation: "Translate"
    case .rewrite: "Rewrite"
    case .quickActions: "Quick Actions"
    case .screenshot: "Translate Screenshot"
    case .captureText: "Capture Text to Clipboard"
    case .layout, .undo: ""
    }
  }
  var floatingLoadingTitle: String { self == .translation ? "Translating…" : "Rewriting…" }
  var floatingFailureTitle: String {
    self == .translation ? "Couldn’t translate" : "Couldn’t rewrite"
  }
  @MainActor var shortcutHelp: String {
    let shortcut = Preferences.shortcut(self)
    return shortcut == .unassigned
      ? floatingTitle : "\(floatingTitle) (\(shortcut.label(thai: false)))"
  }

  var isAI: Bool { self == .quickActions || self == .screenshot || aiCommand != nil }
  var isScreenCapture: Bool { self == .screenshot || self == .captureText }

  var aiCommand: Command? {
    switch self {
    case .translation: .translation
    case .rewrite: .rewrite
    case .layout, .undo, .quickActions, .screenshot, .captureText: nil
    }
  }

  @MainActor var title: String {
    switch self {
    case .layout: Localized("แก้ข้อความที่พิมพ์ผิดแป้น", "Fix keyboard layout mistakes").s
    case .undo: Localized("คืนข้อความเดิม", "Undo last change").s
    case .quickActions: Localized("คำสั่งด่วน", "Quick Actions").s
    case .screenshot: Localized("แปลจากหน้าจอ", "Translate Screenshot").s
    case .captureText: Localized("คัดลอกข้อความจากหน้าจอ", "Capture Text to Clipboard").s
    case .translation: Localized("แปลภาษา", "Translate").s
    case .rewrite: Localized("เรียบเรียงใหม่", "Rewrite").s
    }
  }

  @MainActor var detail: String {
    switch self {
    case .layout:
      Localized(
        "แก้ข้อความที่เลือกหรือเพิ่งพิมพ์ผิดแป้น กดซ้ำภายใน 60 วินาทีเพื่อกลับเป็นข้อความเดิม กดอีกครั้งเพื่อแก้ใหม่ ใช้กับคำที่ Pim แก้ให้เองได้ด้วย",
        "Fix text you selected or just typed with the wrong keyboard layout. Press again within 60 seconds to undo or redo, including automatic corrections."
      ).s
    case .undo:
      Localized(
        "คืนข้อความเดิมได้ภายใน 60 วินาที ถ้ายังไม่ได้แก้ข้อความที่ Pim ใส่ให้ หลังพิมพ์ด้วยเสียง ต้องกดก่อนพิมพ์หรือแก้อะไรต่อ",
        "Brings back your text within 60 seconds if you haven’t edited what Pim put in. After dictation, use it before you type or edit anything else."
      ).s
    case .quickActions:
      Localized(
        "แปลหรือเรียบเรียงข้อความที่เลือกใหม่ พิมพ์เอง หรือกด ⌘V เพื่อวางข้อความหรือรูป",
        "Use the selection, type text, or press ⌘V to paste text or an image."
      ).s
    case .screenshot:
      Localized(
        "กดปุ่มลัดแล้วลากครอบพื้นที่บนจอเพื่อแปล ต้องอนุญาตให้ Pim บันทึกหน้าจอ",
        "Press the shortcut, then drag over a screen area to translate it. Requires Screen Recording."
      ).s
    case .captureText:
      Localized(
        "กดปุ่มลัดแล้วลากครอบพื้นที่บนจอเพื่อคัดลอกข้อความ ใช้ได้แม้ปิด AI และต้องอนุญาตให้ Pim บันทึกหน้าจอ",
        "Press the shortcut, then drag over a screen area to copy its text. Works without AI and requires Screen Recording."
      ).s
    case .translation:
      Localized(
        "ลากเลือกข้อความแล้วกดปุ่มลัดเพื่อแปล ถ้าไม่ได้เลือก จะเปิดคำสั่งด่วนให้พิมพ์หรือวาง",
        "Select text, then press the shortcut to translate. With no selection, Quick Actions opens."
      ).s
    case .rewrite:
      Localized(
        "เรียบเรียงข้อความที่เลือกใหม่โดยคงภาษาเดิม ถ้าไม่ได้เลือกข้อความ จะเปิดคำสั่งด่วนให้พิมพ์หรือวาง",
        "Rewrite the selection in the same language. With no selection, Quick Actions opens so you can type or paste."
      ).s
    }
  }

  var defaultShortcut: Shortcut {
    switch self {
    case .layout: Shortcut(key: 51, flags: .maskShift)
    case .undo: .controlOptionCommand(22)
    case .screenshot: .controlOptionCommand(23)
    case .captureText: .controlOptionCommand(26)
    case .translation: .controlOptionCommand(28)
    case .rewrite: .controlOptionCommand(25)
    case .quickActions: .controlOptionCommand(29)
    }
  }
}

struct Shortcut: Codable, Equatable, Sendable {
  static let unassigned = Shortcut(key: -1, flags: [])
  fileprivate static func controlOptionCommand(_ key: Int64) -> Shortcut {
    Shortcut(key: key, flags: [.maskControl, .maskAlternate, .maskCommand])
  }

  let key: Int64
  let modifiers: UInt64
  static let modifierMask: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]

  init(key: Int64, flags: CGEventFlags) {
    self.key = key
    modifiers = flags.intersection(Self.modifierMask).rawValue
  }

  @MainActor var title: String { label(thai: Preferences.resolvedLanguage == .thai) }

  func label(thai: Bool) -> String {
    if self == .unassigned { return "—" }
    let flags = CGEventFlags(rawValue: modifiers)
    let prefix = [
      (CGEventFlags.maskControl, "⌃"), (.maskAlternate, "⌥"),
      (.maskShift, "⇧"), (.maskCommand, "⌘"),
    ]
    .filter { flags.contains($0.0) }.map(\.1).joined()
    return prefix + (keyName ?? (thai ? "ปุ่ม \(key)" : "Key \(key)"))
  }

  var keyName: String? {
    let names: [Int64: String] = [
      0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
      11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3",
      21: "4",
      22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O",
      32: "U",
      33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
      42: "\\",
      43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "␣", 50: "`", 51: "⌫",
      53: "⎋", 57: "⇪", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
    return names[key]
  }
}

enum ModelTask: String, CaseIterable {
  case translation, rewrite

  var primary: ModelRoute { self == .translation ? .thaiToEnglish : .rewriteThai }
  var secondary: ModelRoute { self == .translation ? .englishToThai : .rewriteEnglish }
  var key: String { "aiModel.task.\(rawValue)" }
  var routes: [ModelRoute] { [primary, secondary] }
}

/// The suffix is the source language of the selection, independent of the UI and keyboard.
enum ModelRoute: String, CaseIterable, Sendable {
  case thaiToEnglish = "translation.th"
  case englishToThai = "translation.en"
  case otherTranslation = "translation.other"
  case rewriteThai = "rewrite.th"
  case rewriteEnglish = "rewrite.en"

  var action: ShortcutAction {
    switch self {
    case .thaiToEnglish, .englishToThai, .otherTranslation: .translation
    case .rewriteThai, .rewriteEnglish: .rewrite
    }
  }

  var task: ModelTask? {
    switch self {
    case .thaiToEnglish, .englishToThai: .translation
    case .rewriteThai, .rewriteEnglish: .rewrite
    case .otherTranslation: nil
    }
  }

  @MainActor var title: String {
    switch self {
    case .thaiToEnglish: Localized("แปลไทย → อังกฤษ", "Translate Thai → English").s
    case .englishToThai: Localized("แปลอังกฤษ → ไทย", "Translate English → Thai").s
    case .otherTranslation: Localized("แปลคู่ภาษาอื่น", "Other language pairs").s
    case .rewriteThai: Localized("เรียบเรียงใหม่ (ไทย)", "Rewrite Thai").s
    case .rewriteEnglish: Localized("เรียบเรียงใหม่ (อังกฤษ)", "Rewrite English").s
    }
  }
}

enum AIResultMode: String, CaseIterable {
  case replaceWhenPossible, suggestFirst

  @MainActor var title: String {
    switch self {
    case .replaceWhenPossible: Localized("แทนที่เมื่อทำได้", "Replace when possible").s
    case .suggestFirst: Localized("ดูผลก่อนแทนที่", "Preview first").s
    }
  }
}

struct AppAIRule: Equatable {
  var tone: RewriteTone?
  var rewrite: AIResultMode?
}

enum AIResultPosition: String, CaseIterable {
  case selection, topCenter, mouse

  @MainActor var title: String {
    switch self {
    case .selection: Localized("ใกล้ข้อความที่เลือก", "Near the selection").s
    case .topCenter: Localized("กึ่งกลางด้านบนของจอ", "Top center").s
    case .mouse: Localized("ใกล้ตำแหน่งเมาส์", "Near the pointer").s
    }
  }
}

/// Stored raw values are part of the UsageCount key format.
enum ReplacementMethod: String {
  case standard, clipboardFree, keyboard
}

enum AppMode: String, CaseIterable {
  case inherited = "Default"
  case manual = "Manual"
  case auto = "Auto"

  @MainActor var title: String { self == .inherited ? S.keyboardDefault.s : rawValue }
}

enum AppKeyboard: CaseIterable {
  case inherited, english, thai, lastUsed

  @MainActor var title: String {
    switch self {
    case .inherited: S.keyboardDefault.s
    case .english: Keyboard.name(of: .english) ?? "ABC"
    case .thai: "Thai"
    case .lastUsed: Localized("ที่ใช้ล่าสุด", "Last used").s
    }
  }
}

@MainActor enum Preferences {
  private nonisolated static let recordingLock = OSAllocatedUnfairLock(initialState: false)
  nonisolated static var isRecording: Bool { recordingLock.withLock { $0 } }

  static var recording: Bool {
    get { isRecording }
    set { recordingLock.withLock { $0 = newValue } }
  }

  private static func savedShortcut(_ action: ShortcutAction, defaults: UserDefaults) -> Shortcut? {
    guard let data = defaults.data(forKey: "shortcut.\(action.rawValue)") else { return nil }
    return try? JSONDecoder().decode(Shortcut.self, from: data)
  }

  private static let shortcutMigration = "migratedNumberRowShortcuts"

  static func migrateDefaults(
    defaults: UserDefaults = .standard,
    diagnosticsDirectory: URL = URL.libraryDirectory.appending(path: "Logs/Pim")
  ) {
    // Both 0.12 and 0.13 wrote the shortcut marker. Check it before creating it on first launch.
    if defaults.object(forKey: "modelMode") == nil {
      var mode = modelMode(defaults: defaults)
      if mode == .apple, defaults.object(forKey: "automaticModels") == nil,
        defaults.bool(forKey: shortcutMigration),
        lastBuildUsedImplicitAuto(in: diagnosticsDirectory)
      {
        mode = .recommended
      }
      defaults.set(mode.rawValue, forKey: "modelMode")
    }
    migrateShortcutDefaults(defaults: defaults)
  }

  /// These versions stored no last-run version in preferences. Read only the newest event's
  /// version once. Missing or ambiguous evidence keeps the current Apple default.
  private static func lastBuildUsedImplicitAuto(in directory: URL) -> Bool {
    struct Build: Decodable { let version: String }
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
      let name = names.filter({
        $0.wholeMatch(of: /events-[0-9]{4}-[0-9]{2}-[0-9]{2}\.jsonl/) != nil
      }).max()
    else { return false }
    let fd = open(directory.appendingPathComponent(name).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return false }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
      info.st_size > 0, info.st_size <= 1_048_576,
      (try? file.seek(toOffset: UInt64(max(0, info.st_size - 4096)))) != nil,
      let tail = try? file.read(upToCount: 4096), tail.last == 10,
      let line = tail.split(separator: 10).last,
      let build = try? JSONDecoder().decode(Build.self, from: line)
    else { return false }
    return build.version.wholeMatch(of: /0\.(10|11|12)\.[0-9]+/) != nil
  }

  static func migrateShortcutDefaults(defaults: UserDefaults = .standard) {
    guard !defaults.bool(forKey: shortcutMigration) else { return }
    // A user can record a default explicitly. Only release exact 0.9 bindings, once.
    let previous: [ShortcutAction: Int64] = [
      .screenshot: 22, .quickActions: 26, .rewrite: 28, .translation: 25, .undo: 29,
    ]
    for (action, key) in previous
    where savedShortcut(action, defaults: defaults) == .controlOptionCommand(key) {
      defaults.removeObject(forKey: "shortcut.\(action.rawValue)")
    }
    defaults.set(true, forKey: shortcutMigration)
  }

  static func shortcut(
    _ action: ShortcutAction, defaults: UserDefaults = .standard
  ) -> Shortcut {
    if let custom = savedShortcut(action, defaults: defaults) { return custom }
    if ShortcutAction.allCases.contains(where: {
      savedShortcut($0, defaults: defaults) == action.defaultShortcut
    }) || voice(defaults: defaults).shortcuts.contains(action.defaultShortcut) {
      return .unassigned
    }
    return action.defaultShortcut
  }

  /// Off is stored like any other choice, so a relaunch or a new default never turns it back on.
  static func save(
    _ shortcut: Shortcut, for action: ShortcutAction, defaults: UserDefaults = .standard
  ) -> Bool {
    if shortcut != .unassigned {
      guard shortcut.modifiers != 0, !voice(defaults: defaults).shortcuts.contains(shortcut),
        !ShortcutAction.allCases.contains(where: {
          $0 != action && self.shortcut($0, defaults: defaults) == shortcut
        })
      else { return false }
    }
    defaults.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut.\(action.rawValue)")
    return true
  }

  /// Without a stored choice, a missing shortcut only means that its default is taken.
  static func shortcutIsOff(_ action: ShortcutAction, defaults: UserDefaults = .standard) -> Bool {
    savedShortcut(action, defaults: defaults) == .unassigned
  }

  /// macOS never reports whether it has already asked, only whether access is granted.
  static var requestedScreenAccess: Bool {
    get { UserDefaults.standard.bool(forKey: "requestedScreenAccess") }
    set { UserDefaults.standard.set(newValue, forKey: "requestedScreenAccess") }
  }

  static func modelMode(defaults: UserDefaults = .standard) -> ModelMode {
    if let value = defaults.string(forKey: "modelMode"), let mode = ModelMode(rawValue: value) {
      return mode
    }
    if let automatic = defaults.object(forKey: "automaticModels") as? Bool {
      return automatic ? .recommended : .custom
    }
    return ModelRoute.allCases.contains { savedModelID($0, defaults: defaults) != nil }
      ? .custom : .apple
  }

  static func savedModelID(_ route: ModelRoute, defaults: UserDefaults) -> String? {
    // Inherit the previous per-command choice until this language has its own value.
    defaults.string(forKey: "aiModel.\(route.rawValue)")
      ?? route.task.flatMap { defaults.string(forKey: $0.key) }
      ?? defaults.string(forKey: "aiModel.\(route.action.rawValue)")
  }

  static func modelID(_ route: ModelRoute, defaults: UserDefaults = .standard) -> String {
    supportedModelID(savedModelID(route, defaults: defaults), for: route)
  }

  private static func supportedModelID(_ id: String?, for route: ModelRoute) -> String {
    guard let id,
      LocalModel.allModels.contains(where: { $0.id == id && $0.supports(route: route) })
    else { return LocalModel.appleID }
    return id
  }

  static func setModelID(
    _ id: String, for route: ModelRoute, defaults: UserDefaults = .standard
  ) {
    defaults.set(id, forKey: "aiModel.\(route.rawValue)")
  }

  // Group matching legacy choices only when the user edits Custom. An explicit
  // language choice remains pinned even if a later task choice happens to match it.
  static func taskModel(_ task: ModelTask, defaults: UserDefaults = .standard) -> String {
    if let saved = defaults.string(forKey: task.key) {
      return supportedModelID(saved, for: task.primary)
    }
    return modelID(task.primary, defaults: defaults)
  }

  static func followsTask(_ route: ModelRoute, defaults: UserDefaults = .standard) -> Bool {
    guard let task = route.task else { return false }
    if defaults.string(forKey: task.key) == nil {
      return modelID(route, defaults: defaults) == modelID(task.primary, defaults: defaults)
    }
    return defaults.string(forKey: "aiModel.\(route.rawValue)") == nil
  }

  static func setTaskModel(
    _ id: String, for task: ModelTask, defaults: UserDefaults = .standard
  ) {
    if defaults.string(forKey: task.key) == nil {
      let previous = taskModel(task, defaults: defaults)
      for route in task.routes {
        let current = modelID(route, defaults: defaults)
        if current == previous {
          defaults.removeObject(forKey: "aiModel.\(route.rawValue)")
        } else {
          setModelID(current, for: route, defaults: defaults)
        }
      }
    }
    defaults.set(id, forKey: task.key)
  }

  static func setOverride(
    _ id: String?, for route: ModelRoute, defaults: UserDefaults = .standard
  ) {
    if let task = route.task {
      setTaskModel(taskModel(task, defaults: defaults), for: task, defaults: defaults)
    }
    defaults.set(id, forKey: "aiModel.\(route.rawValue)")
  }

  static func clearModelID(_ id: String, defaults: UserDefaults = .standard) {
    for task in ModelTask.allCases where defaults.string(forKey: task.key) == id {
      defaults.set(LocalModel.appleID, forKey: task.key)
    }
    // A removed explicit choice must not resurrect a different legacy model.
    for route in ModelRoute.allCases where modelID(route, defaults: defaults) == id {
      setModelID(LocalModel.appleID, for: route, defaults: defaults)
    }
    for action in [ShortcutAction.translation, .rewrite] {
      let key = "aiModel.\(action.rawValue)"
      if defaults.string(forKey: key) == id { defaults.removeObject(forKey: key) }
    }
  }

  static func resultMode(
    _ action: ShortcutAction, in bundle: String? = nil, defaults: UserDefaults = .standard
  )
    -> AIResultMode
  {
    // Ignore legacy global and per-app Translate rules on every launch.
    guard action == .rewrite else { return .suggestFirst }
    return appAI(in: bundle, defaults: defaults).rewrite
      ?? defaults.string(forKey: "resultMode.rewrite").flatMap(AIResultMode.init)
      ?? .suggestFirst
  }

  static func setResultMode(
    _ mode: AIResultMode, for action: ShortcutAction, defaults: UserDefaults = .standard
  ) {
    guard action == .rewrite else { return }
    defaults.set(mode.rawValue, forKey: "resultMode.rewrite")
  }

  static func comparison(_ action: ShortcutAction, defaults: UserDefaults = .standard)
    -> ComparisonMode
  {
    defaults.string(forKey: "comparison.\(action.rawValue)").flatMap(ComparisonMode.init)
      ?? .onDemand
  }

  static func setComparison(
    _ mode: ComparisonMode, for action: ShortcutAction, defaults: UserDefaults = .standard
  ) {
    defaults.set(mode.rawValue, forKey: "comparison.\(action.rawValue)")
  }

  static let showModelNameKey = "showAIResultModelName"

  static func showsModelName(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: showModelNameKey) as? Bool ?? true
  }

  static func resultPosition(defaults: UserDefaults = .standard) -> AIResultPosition {
    defaults.string(forKey: "aiResultPosition").flatMap(AIResultPosition.init) ?? .selection
  }

  static func setResultPosition(_ position: AIResultPosition, defaults: UserDefaults = .standard) {
    defaults.set(position.rawValue, forKey: "aiResultPosition")
  }

  static func noticesEnabled(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: "noticesEnabled") as? Bool ?? true
  }

  static func setNoticesEnabled(_ visible: Bool, defaults: UserDefaults = .standard) {
    defaults.set(visible, forKey: "noticesEnabled")
  }

  static func showsCommandNotice(_ action: ShortcutAction, defaults: UserDefaults = .standard)
    -> Bool
  {
    defaults.object(forKey: "notice.\(action.rawValue)") as? Bool ?? true
  }

  static func showsNotice(_ action: ShortcutAction, defaults: UserDefaults = .standard) -> Bool {
    noticesEnabled(defaults: defaults) && showsCommandNotice(action, defaults: defaults)
  }

  static func setShowsNotice(
    _ visible: Bool, for action: ShortcutAction, defaults: UserDefaults = .standard
  ) {
    defaults.set(visible, forKey: "notice.\(action.rawValue)")
  }

  static func showsSelectionButton(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: "showsSelectionButton") as? Bool ?? true
  }

  static func setShowsSelectionButton(_ visible: Bool, defaults: UserDefaults = .standard) {
    defaults.set(visible, forKey: "showsSelectionButton")
  }

  static var capsLockNoDelay: Bool { capsLockNoDelay(defaults: .standard) }
  static func capsLockNoDelay(defaults: UserDefaults) -> Bool {
    defaults.object(forKey: "capsNoDelay") as? Bool ?? true
  }
  static func setCapsLockNoDelay(_ enabled: Bool, defaults: UserDefaults = .standard) {
    defaults.set(enabled, forKey: "capsNoDelay")
  }

  /// Off, and not in Settings, until `WebLineChange.swift` has passed in Chrome, Obsidian and an
  /// Electron app on an isolated Mac. Read once, when the app starts. For such a run:
  /// `defaults write <bundle identifier> fixesEveryWebLine -bool YES`
  static func fixesEveryWebLine(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: "fixesEveryWebLine")
  }

  nonisolated static func writesDiagnosticLog(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: "diagnosticLog") as? Bool ?? true
  }
  nonisolated static func setWritesDiagnosticLog(
    _ enabled: Bool, defaults: UserDefaults = .standard
  ) {
    defaults.set(enabled, forKey: "diagnosticLog")
  }

  /// The correction engine stays manual for suggestions. A legacy mode alone never opts in.
  static var mode: String { mode(defaults: .standard) }
  static func mode(defaults: UserDefaults) -> String {
    defaults.string(forKey: "layoutMode") == "Auto" ? "Auto" : "Manual"
  }
  static func selectMode(_ value: String, defaults: UserDefaults = .standard) {
    guard value == "Manual" || value == "Auto" else { return }
    defaults.set(value, forKey: "layoutMode")
  }
  static func setAutoMode(_ enabled: Bool, defaults: UserDefaults = .standard) {
    selectMode(enabled ? "Auto" : "Manual", defaults: defaults)
  }
  static var ownBundle: String { "dev.earthknow.TypingAssistant" }

  static func layoutSettings(defaults: UserDefaults = .standard) -> Settings {
    let record = defaults.dictionary(forKey: "layoutExceptions")
    var words = LayoutExceptions.standard
    if let changes = record as? [String: [String]] {
      words.subtract(changes["removed"] ?? [])
      words.formUnion(changes["added"] ?? [])
    } else if let added = record?["added"] as? [String] {
      let normalized = added.map(LayoutExceptions.normalized)
      if normalized.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }) {
        words.formUnion(normalized)
      }
    }
    return Settings(
      smartFix: defaults.bool(forKey: "smartFix"),
      exceptions: LayoutExceptions(words: words))
  }

  static func setExceptionWords(_ words: Set<String>, defaults: UserDefaults = .standard) {
    let standard = LayoutExceptions.standard
    guard words != standard else {
      defaults.removeObject(forKey: "layoutExceptions")
      return
    }
    defaults.set(
      [
        "added": words.subtracting(standard).sorted(),
        "removed": standard.subtracting(words).sorted(),
      ], forKey: "layoutExceptions")
  }

  /// Read old locale identifiers without overwriting a stored preference on startup.
  static func translationTarget(defaults: UserDefaults = .standard) -> TranslationLanguage {
    guard let code = defaults.string(forKey: "translationTarget") else { return .thai }
    let language = TranslationLanguage(identifier: code)
    return TranslationLanguage.destinations.contains(language) ? language : .thai
  }

  static func setTranslationTarget(
    _ target: TranslationLanguage?, defaults: UserDefaults = .standard
  ) {
    if let target, !TranslationLanguage.destinations.contains(target) { return }
    defaults.set(target?.identifier, forKey: "translationTarget")
  }

  static func appAI(in bundle: String?, defaults: UserDefaults = .standard) -> AppAIRule {
    guard let bundle, let rule = defaults.dictionary(forKey: "appAI")?[bundle] as? [String: String]
    else { return AppAIRule() }
    return AppAIRule(
      tone: rule["tone"].flatMap(RewriteTone.init),
      rewrite: rule["rewrite"].flatMap(AIResultMode.init))
  }

  static func setAppAI(_ rule: AppAIRule, for bundle: String, defaults: UserDefaults = .standard) {
    guard bundle != ownBundle else { return }
    var all = defaults.dictionary(forKey: "appAI") ?? [:]
    let values = [
      "tone": rule.tone?.rawValue,
      "rewrite": rule.rewrite?.rawValue,
    ].compactMapValues { $0 }
    all[bundle] = values.isEmpty ? nil : values
    if all.isEmpty {
      defaults.removeObject(forKey: "appAI")
    } else {
      defaults.set(all, forKey: "appAI")
    }
  }

  static func aiOptions(in bundle: String? = nil, defaults: UserDefaults = .standard) -> AIOptions {
    AIOptions(
      tone: appAI(in: bundle, defaults: defaults).tone
        ?? defaults.string(forKey: "rewriteTone").flatMap(RewriteTone.init) ?? .standard,
      preferredTarget: translationTarget(defaults: defaults))
  }

  static func appModes(defaults: UserDefaults = .standard) -> [String: AppMode] {
    (defaults.dictionary(forKey: "appModes") as? [String: String] ?? [:])
      .compactMapValues(AppMode.init(rawValue:))
  }

  static func allowsSuggestions(in bundle: String, defaults: UserDefaults = .standard) -> Bool {
    assistantEnabled(in: bundle, defaults: defaults)
      && (appModes(defaults: defaults)[bundle] ?? .inherited) == .inherited
  }

  static func mode(in bundle: String?, defaults: UserDefaults = .standard) -> String {
    guard let bundle, let rule = appModes(defaults: defaults)[bundle], rule != .inherited else {
      return mode(defaults: defaults)
    }
    return rule.rawValue
  }

  static func setAppMode(_ mode: AppMode, for bundle: String, defaults: UserDefaults = .standard) {
    guard bundle != ownBundle else { return }
    setAppStringRule(
      mode == .inherited ? nil : mode.rawValue, for: bundle, in: "appModes", defaults: defaults)
  }

  private static func setAppStringRule(
    _ value: String?, for bundle: String, in key: String, defaults: UserDefaults
  ) {
    var stored = defaults.dictionary(forKey: key) ?? [:]
    if value == nil {
      guard let target = stored[bundle] else { return }
      if target is String {
        stored.removeValue(forKey: bundle)
        defaults.set(stored, forKey: key)
        return
      }
    }
    var rules = stored as? [String: String] ?? [:]
    rules[bundle] = value
    defaults.set(rules, forKey: key)
  }

  // Per-app keyboard language: selected once when the app comes to the front. Prevention for
  // apps whose text cannot be fixed afterwards, such as terminals. Keyed by bundle identifier.
  static func perAppKeyboards(defaults: UserDefaults = .standard) -> [String: KeyboardLayout] {
    (defaults.dictionary(forKey: "perAppKeyboards") as? [String: String] ?? [:])
      .compactMapValues(KeyboardLayout.init(rawValue:))
  }
  static func setPerAppKeyboard(
    _ layout: KeyboardLayout?, for bundle: String, defaults: UserDefaults = .standard
  ) {
    guard layout == nil || bundle != ownBundle else { return }
    var remembered = defaults.dictionary(forKey: "lastUsedKeyboards") ?? [:]
    if remembered[bundle] is String {
      remembered.removeValue(forKey: bundle)
      defaults.set(remembered, forKey: "lastUsedKeyboards")
    }
    setAppStringRule(layout?.rawValue, for: bundle, in: "perAppKeyboards", defaults: defaults)
  }

  // A present, empty value opts an app in before its first activation.
  static func lastUsedKeyboards(defaults: UserDefaults = .standard) -> [String: String] {
    defaults.dictionary(forKey: "lastUsedKeyboards") as? [String: String] ?? [:]
  }

  static func useLastKeyboard(for bundle: String, defaults: UserDefaults = .standard) {
    guard bundle != ownBundle, lastUsedKeyboards(defaults: defaults)[bundle] == nil else { return }
    setPerAppKeyboard(nil, for: bundle, defaults: defaults)
    var remembered = lastUsedKeyboards(defaults: defaults)
    remembered[bundle] = ""
    defaults.set(remembered, forKey: "lastUsedKeyboards")
  }

  static func rememberKeyboard(
    _ id: String?, for bundle: String?, paused: Bool, defaults: UserDefaults = .standard
  ) {
    guard !paused, let bundle, bundle != ownBundle, let id, !id.isEmpty else { return }
    var remembered = lastUsedKeyboards(defaults: defaults)
    guard let old = remembered[bundle], old != id else { return }
    remembered[bundle] = id
    defaults.set(remembered, forKey: "lastUsedKeyboards")
  }

  static func keyboardIDOnActivation(
    of bundle: String, frontmost: String?, current: String?, paused: Bool,
    defaults: UserDefaults = .standard
  ) -> String? {
    guard !paused, bundle == frontmost, bundle != ownBundle else { return nil }
    if let last = lastUsedKeyboards(defaults: defaults)[bundle] {
      if !last.isEmpty { return last }
      rememberKeyboard(current, for: bundle, paused: paused, defaults: defaults)
      return nil
    }
    return keyboardOnActivation(
      of: bundle, table: perAppKeyboards(defaults: defaults), paused: paused
    ).map(Keyboard.sourceID(for:))
  }

  // Explicit On keeps a row visible even when its keyboard is set to Default.
  static func appOverrides(defaults: UserDefaults = .standard) -> [String: Bool] {
    guard let overrides = defaults.dictionary(forKey: "appOverrides") else { return [:] }
    return overrides as? [String: Bool] ?? overrides.compactMapValues { $0 as? Bool }
  }

  static func assistantEnabled(in bundle: String?, defaults: UserDefaults = .standard) -> Bool {
    guard let bundle else { return true }
    return appOverrides(defaults: defaults)[bundle] ?? true
  }

  static func setAssistantEnabled(
    _ value: Bool?, for bundle: String, defaults: UserDefaults = .standard
  ) {
    guard bundle != ownBundle else { return }
    var overrides = defaults.dictionary(forKey: "appOverrides") ?? [:]
    overrides[bundle] = value
    defaults.set(overrides, forKey: "appOverrides")
    if value == nil {
      setPerAppKeyboard(nil, for: bundle, defaults: defaults)
      setAppMode(.inherited, for: bundle, defaults: defaults)
      setAppAI(AppAIRule(), for: bundle, defaults: defaults)
    }
  }

  static func keyboardOnActivation(
    of bundle: String?, table: [String: KeyboardLayout], paused: Bool
  ) -> KeyboardLayout? {
    guard !paused, let bundle, bundle != ownBundle else { return nil }
    return table[bundle]
  }

  static var language: AppLanguage { language(defaults: .standard) }
  static func language(defaults: UserDefaults) -> AppLanguage {
    defaults.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .system
  }
  static func setLanguage(_ value: AppLanguage, defaults: UserDefaults = .standard) {
    defaults.set(value.rawValue, forKey: "appLanguage")
  }
  /// Thai or English only; "system" follows the first preferred macOS language.
  static var resolvedLanguage: AppLanguage {
    resolvedLanguage(defaults: .standard, system: Locale.preferredLanguages)
  }
  static func resolvedLanguage(defaults: UserDefaults, system: [String]) -> AppLanguage {
    switch language(defaults: defaults) {
    case .thai: .thai
    case .english: .english
    case .system: system.first?.lowercased().hasPrefix("th") == true ? .thai : .english
    }
  }

  static func commandEnabled(_ action: ShortcutAction, defaults: UserDefaults = .standard) -> Bool {
    !action.isAI || aiEnabled(defaults: defaults)
  }

  static func aiEnabled(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: "aiEnabled") as? Bool ?? true
  }
  static func setAIEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
    defaults.set(enabled, forKey: "aiEnabled")
  }
}

/// Shortens the delay for the whole Mac and puts back what was there before. That value is stored
/// before the change, so the next start still knows it when Pim could not quit properly.
struct CapsLockOverride: Sendable {
  /// Holds the value from before while the Mac has the value of Pim, and is empty otherwise.
  static let key = "capsLockBeforePim"
  /// macOS uses its own delay. `hidutil` cannot take the property away again.
  static let none = -1
  static let quick = 0

  /// Nil when nobody has set the property since the Mac started.
  var read: @Sendable () -> Int?
  var write: @Sendable (Int) -> Bool
  /// A restart of the Mac removes every override, so a stored value from before it says nothing.
  var macSession = Self.bootSession

  private static let bootSession: String = {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0 else { return "" }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return "" }
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
  }()

  private func before(_ defaults: UserDefaults) -> Int? {
    let stored = defaults.dictionary(forKey: Self.key)
    return stored?["session"] as? String == macSession ? stored?["value"] as? Int : nil
  }

  private func store(_ value: Int?, _ defaults: UserDefaults) {
    let stored = value.map { ["value": $0, "session": macSession] as [String: Any] }
    defaults.set(stored ?? [:], forKey: Self.key)
  }

  func start(enabled: Bool, ranBefore: Bool, defaults: UserDefaults = .standard) {
    let current = read()
    if before(defaults) != nil, let current, current != Self.quick {
      // The person chose something else after a crash. Pim changed nothing that remains.
      store(nil, defaults)
    } else if enabled, ranBefore, current == Self.quick, defaults.object(forKey: Self.key) == nil {
      // Up to 0.29 Pim left its value behind without a note, unless its switch was off.
      store(Self.none, defaults)
    }
  }

  /// Also runs after waking up and when a keyboard connects, because both can lose the value.
  func apply(_ enabled: Bool, defaults: UserDefaults = .standard) -> Bool {
    guard enabled else { return giveBack(defaults: defaults) }
    let current = read()
    if before(defaults) != nil {
      // Another number means that the person changed it while Pim was running.
      return current == nil || current == Self.quick ? write(Self.quick) : true
    }
    store(current ?? Self.none, defaults)
    if write(Self.quick) { return true }
    store(nil, defaults)
    return false
  }

  func giveBack(defaults: UserDefaults = .standard) -> Bool {
    guard let before = before(defaults) else { return true }
    let current = read()
    // Nil means that the value got lost, for example with a keyboard that was connected again.
    if current == nil || current == Self.quick, current != before, !write(before) { return false }
    store(nil, defaults)
    return true
  }
}
