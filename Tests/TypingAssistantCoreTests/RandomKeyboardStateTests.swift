import Foundation
import Testing
import TypingAssistantCore

@testable import TypingAssistant

// Random orders for what Pim keeps about the keyboard itself: the language of each app, the delay
// of Caps Lock, and the moment in which an app gets its keyboard back from a panel.

// MARK: The language of each app

private enum LanguageStep: CustomStringConvertible, Sendable {
  case bring(String)
  case choose(String)
  /// macOS tells Pim about the oldest change.
  case tell
  case pause(Bool)

  var description: String {
    switch self {
    case .bring(let app): "switch to \(app)"
    case .choose(let source): "choose \(source)"
    case .tell: "macOS tells Pim about one change"
    case .pause(let on): on ? "pause Pim" : "resume Pim"
    }
  }
}

private let fixedApp = "test.fixed"
private let rememberingApp = "test.remembers"
private let plainApp = "test.plain"
private let languages = [KeyboardLayout.english.rawValue, KeyboardLayout.thai.rawValue, "test.ime"]

@MainActor private final class LanguageDesk {
  private enum Note: Equatable {
    case front(String)
    case source
  }
  private var notes: [Note] = []
  private var front = plainApp
  private var active = plainApp
  private var source = languages[0]
  private var paused = false
  /// What the user chose in the app that remembers, and what Pim found there first.
  private var usedThere: Set<String> = []
  private var selections = 0
  private lazy var session = AppKeyboardSession(
    paused: { [unowned self] in paused }, frontmost: { [unowned self] in front },
    currentID: { [unowned self] in source },
    select: { [unowned self] in
      selections += 1
      source = $0
      notes.append(.source)
    })

  private func tell() throws {
    guard !notes.isEmpty else { return }
    switch notes.removeFirst() {
    case .source: session.sourceChanged(in: active)
    case .front(let app):
      let before = selections
      let known = Preferences.lastUsedKeyboards()[rememberingApp]
      if known?.isEmpty == true, app == rememberingApp, front == app { usedThere.insert(source) }
      let wasChosen = source
      session.activate(app) {
        active = front
        return active
      }
      if selections > before + 1 || paused && selections > before {
        throw BrokenRule(rule: "L1 Pim chose the language too often", detail: app)
      }
      if app == plainApp, source != wasChosen {
        throw BrokenRule(rule: "L1 Pim changed the language of an app without a rule")
      }
    }
    let known = Preferences.lastUsedKeyboards()[rememberingApp]
    if let known, !known.isEmpty, !usedThere.contains(known) {
      throw BrokenRule(
        rule: "L2 Pim remembers a language that was not used there",
        detail: "\(known), used \(usedThere.sorted())")
    }
  }

  /// Pim takes what it finds in the app in front.
  private func resume() {
    if front == rememberingApp { usedThere.insert(source) }
    session.start(in: active)
  }

  func run(_ steps: [LanguageStep]) throws {
    session.start(in: plainApp)
    for step in steps {
      let saved = Preferences.lastUsedKeyboards()
      switch step {
      case .bring(let app):
        guard app != front else { continue }
        // Back before Pim heard of the last change. It then learns what is on now.
        if app == rememberingApp, active == app, notes.contains(.source) {
          usedThere.insert(source)
        }
        front = app
        notes.append(.front(app))
      case .choose(let next):
        guard next != source else { continue }
        source = next
        if front == rememberingApp { usedThere.insert(next) }
        notes.append(.source)
      case .tell: try tell()
      case .pause(let on):
        guard on != paused else { continue }
        paused = on
        if !on { resume() }
      }
      if paused, Preferences.lastUsedKeyboards() != saved {
        throw BrokenRule(rule: "L3 Pim learned a language while it was paused")
      }
    }
    if paused {
      paused = false
      resume()
    }
    // Later the user comes back to each app and uses one language there.
    while !notes.isEmpty { try tell() }
    for app in [plainApp, rememberingApp, plainApp, fixedApp, plainApp, rememberingApp] {
      let learned = app == rememberingApp ? Preferences.lastUsedKeyboards()[app] : nil
      try visit(app)
      if app == fixedApp, source != KeyboardLayout.thai.rawValue {
        throw BrokenRule(rule: "L1 the app did not get its fixed language", detail: source)
      }
      if app == rememberingApp, let learned, !learned.isEmpty, source != learned {
        throw BrokenRule(rule: "L2 the app did not get its last language", detail: source)
      }
      let own = languages[app == rememberingApp ? 2 : 0]
      source = own
      if app == rememberingApp { usedThere.insert(own) }
      notes.append(.source)
      while !notes.isEmpty { try tell() }
      if source != own { throw BrokenRule(rule: "L1 Pim undid the user's own choice") }
      if app == rememberingApp, Preferences.lastUsedKeyboards()[app] != own {
        throw BrokenRule(rule: "L2 Pim did not learn the language that was used")
      }
    }
  }

  private func visit(_ app: String) throws {
    if front != app {
      front = app
      notes.append(.front(app))
    }
    while !notes.isEmpty { try tell() }
  }
}

private func languageOrder(_ dice: inout SeededDice) -> [LanguageStep] {
  (0..<dice.number(2...25)).map { _ in
    dice.weighted([
      (30, .bring(dice.one(of: [fixedApp, rememberingApp, plainApp]))),
      (25, .choose(dice.one(of: languages))), (45, .tell), (4, .pause(true)), (6, .pause(false)),
    ])
  }
}

@Test @MainActor func everyAppKeepsItsLanguageInEveryOrder() async {
  let restore = preserveDefaults(["perAppKeyboards", "lastUsedKeyboards"])
  defer { restore() }
  await RandomOrders.check("languages", sequences: 30, make: languageOrder) { steps in
    for key in ["perAppKeyboards", "lastUsedKeyboards"] {
      UserDefaults.standard.removeObject(forKey: key)
    }
    Preferences.setPerAppKeyboard(.thai, for: fixedApp)
    Preferences.useLastKeyboard(for: rememberingApp)
    try LanguageDesk().run(steps)
  }
}

// MARK: The delay of Caps Lock

private enum DelayStep: CustomStringConvertible, Sendable {
  case set(Bool)
  /// macOS forgets the setting while the Mac sleeps.
  case wake
  case answer(works: Bool)

  var description: String {
    switch self {
    case .set(let on): "turn the delay \(on ? "off" : "on")"
    case .wake: "the Mac wakes up"
    case .answer(let works): works ? "macOS takes the change" : "macOS refuses the change"
    }
  }
}

@MainActor private final class DelayDesk {
  private let setting = CapsLockSetting()
  private var system: Bool
  private var waiting: [(value: Bool, reply: CheckedContinuation<Bool, Never>)] = []
  private var wanted: Bool
  private var refusals = 0
  private var reapplying: Task<Void, Never>?

  init() {
    system = setting.enabled
    wanted = setting.enabled
    // The real one also writes one after the other.
    setting.apply = { [unowned self] value in
      await withCheckedContinuation { waiting.append((value, $0)) }
    }
  }

  private func settle() async { for _ in 0..<12 { await Task.yield() } }

  private func answer(works: Bool) async {
    guard !waiting.isEmpty else { return }
    let (value, reply) = waiting.removeFirst()
    // After three refusals in a row Pim may give up until the next time.
    let works = works || refusals == 2
    if works { system = value } else { refusals += 1 }
    reply.resume(returning: works)
    await settle()
  }

  func run(_ steps: [DelayStep]) async throws {
    for step in steps {
      switch step {
      case .set(let on):
        wanted = on
        setting.set(on)
      case .wake:
        refusals = 0
        system = false
        reapplying?.cancel()
        reapplying = Task { [setting] in
          await CapsLockDelay.reapply(
            setting: setting, keyboardPresent: { true }, wait: { _ in await Task.yield() })
        }
      case .answer(let works): await answer(works: works)
      }
      await settle()
    }
    while !waiting.isEmpty { await answer(works: true) }
    await setting.pending?.value
    await reapplying?.value
    let saved = Preferences.capsLockNoDelay(defaults: .standard)
    guard setting.enabled == saved else {
      throw BrokenRule(rule: "L4 the switch and the saved value differ")
    }
    guard setting.enabled == wanted || setting.failed else {
      throw BrokenRule(rule: "L4 the last choice was dropped without a word")
    }
    guard system == setting.enabled else {
      throw BrokenRule(
        rule: "L4 macOS does something else than the switch says",
        detail: "macOS \(system), switch \(setting.enabled)")
    }
  }
}

private func delayOrder(_ dice: inout SeededDice) -> [DelayStep] {
  (0..<dice.number(1...12)).map { _ in
    dice.weighted([
      (35, .set(dice.chance(50))), (15, .wake), (30, .answer(works: true)),
      (20, .answer(works: false)),
    ])
  }
}

@Test @MainActor func theCapsLockDelayEndsAsItWasSetLast() async {
  let restore = preserveDefaults(["capsNoDelay"])
  defer { restore() }
  await RandomOrders.check("Caps Lock delay", sequences: 20, make: delayOrder) { steps in
    UserDefaults.standard.removeObject(forKey: "capsNoDelay")
    try await DelayDesk().run(steps)
  }
}

// MARK: Giving the keyboard back

private enum ReturnStep: CustomStringConvertible, Sendable {
  case start(work: Bool)
  case drop, stop
  case answers(Bool)
  case closesPanel(Bool)
  case wait(Int)

  var description: String {
    switch self {
    case .start(let work): work ? "a command waits for the app" : "the panel gives the keyboard up"
    case .drop: "Escape or a click"
    case .stop: "the panel has the keyboard again"
    case .answers(let on): on ? "the app answers" : "the app does not answer"
    case .closesPanel(let on): on ? "the panel will close" : "the panel will stay"
    case .wait(let time): "\(time) ms later"
    }
  }
}

@MainActor private final class ReturnDesk {
  private let keyboard = KeyboardReturn()
  private var answers = false
  private var closesPanel = false
  private var started = 0
  /// The command that may still run.
  private var valid: Int?
  private var ran: [Int] = []
  private var reported = false
  private var broken: BrokenRule?

  init() {
    keyboard.isBack = { [unowned self] _ in answers }
    keyboard.onFinish = { [unowned self] in
      guard closesPanel else { return }
      valid = nil
      keyboard.dropWork()
    }
    keyboard.onHoldingChange = { [unowned self] in reported = keyboard.isHoldingWork }
  }

  private func perform(_ step: ReturnStep) async {
    switch step {
    case .start(let work):
      started += 1
      valid = work ? started : nil
      guard work else { return keyboard.start() }
      keyboard.start(then: { [unowned self, number = started] in
        if valid != number {
          broken = BrokenRule(
            rule: ran.contains(number)
              ? "R1 a command ran twice" : "R2 a command ran after it was dropped")
        }
        valid = nil
        ran.append(number)
      })
    case .drop:
      valid = nil
      keyboard.dropWork()
    case .stop:
      valid = nil
      keyboard.stop()
    case .answers(let on): answers = on
    case .closesPanel(let on): closesPanel = on
    case .wait(let time): try? await Task.sleep(for: .milliseconds(time))
    }
  }

  private func check() throws {
    if let broken { throw broken }
    guard reported == keyboard.isHoldingWork else {
      throw BrokenRule(rule: "R4 nobody was told about the command that waits")
    }
    guard keyboard.isHoldingWork == (valid != nil) else {
      throw BrokenRule(rule: "R3 the command that waits got lost", detail: "ran \(ran)")
    }
  }

  func run(_ steps: [ReturnStep]) async throws {
    for step in steps {
      await perform(step)
      try check()
    }
    // The app may never answer. The command runs all the same.
    let limit = ContinuousClock.now.advanced(by: .seconds(5))
    while valid != nil, ContinuousClock.now < limit {
      try? await Task.sleep(for: .milliseconds(20))
    }
    try check()
    if valid != nil { throw BrokenRule(rule: "R3 a command still waits after five seconds") }
  }
}

private func returnOrder(_ dice: inout SeededDice) -> [ReturnStep] {
  (0..<dice.number(1...8)).map { _ in
    dice.weighted([
      (35, .start(work: dice.chance(75))), (12, .drop), (8, .stop), (20, .answers(dice.chance(60))),
      (8, .closesPanel(dice.chance(50))), (30, .wait(dice.one(of: [5, 25, 35, 70]))),
    ])
  }
}

@Test @MainActor func aWaitingCommandRunsOnceOrNotAtAll() async {
  await RandomOrders.check("keyboard return", sequences: 20, together: 200, make: returnOrder) {
    try await ReturnDesk().run($0)
  }
}
