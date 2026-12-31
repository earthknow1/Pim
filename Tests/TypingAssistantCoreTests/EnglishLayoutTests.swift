import AppKit
import Carbon
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

private let abc = "com.apple.keylayout.ABC"
private let us = "com.apple.keylayout.US"
private let canadian = "com.apple.keylayout.Canadian"
private let extended = "com.apple.keylayout.USExtended"
private let thai = "com.apple.keylayout.Thai"
private let french = "com.apple.keylayout.French"

@Test func onlyLayoutsThatTypeLikeABCCountAsEnglish() {
  for id in [abc, us, canadian, extended] {
    #expect(KeyboardLayout(sourceID: id) == .english)
  }
  #expect(KeyboardLayout(sourceID: thai) == .thai)
  for name in ["British", "USInternational-PC", "Dvorak", "Thai-PattaChote"] {
    #expect(KeyboardLayout(sourceID: "com.apple.keylayout.\(name)") == nil)
  }
  // Stored app rules keep their names.
  #expect(KeyboardLayout.english.rawValue == abc && KeyboardLayout.thai.rawValue == thai)
}

/// Reads the layouts that macOS ships, so an update that changes one of them fails here.
@Test(arguments: [us, canadian], [UInt32(40), 41, 42]) @MainActor
func equalLayoutsTypeTheSameOnEveryKey(id: String, keyboardType: UInt32) throws {
  let expected = try layoutData(abc)
  let actual = try layoutData(id)
  for key in UInt16(0)...127 {
    // Shift, Caps Lock and Option, in every combination.
    for modifiers in [0, 2, 4, 6, 8, 10, 12, 14] as [UInt32] {
      let typed = try typedText(key, modifiers, actual, keyboardType)
      #expect(try typed == typedText(key, modifiers, expected, keyboardType), "\(key) \(modifiers)")
    }
  }
}

/// ABC – Extended equals ABC only without Option, where many keys wait for the next letter.
@Test(arguments: [UInt32(40), 41, 42]) @MainActor
func abcExtendedDiffersOnlyWithOption(keyboardType: UInt32) throws {
  let expected = try layoutData(abc)
  let actual = try layoutData(extended)
  var different = 0
  for key in UInt16(0)...127 {
    for modifiers in [0, 2, 4, 6] as [UInt32] {
      let typed = try typedText(key, modifiers, actual, keyboardType)
      #expect(try typed == typedText(key, modifiers, expected, keyboardType), "\(key) \(modifiers)")
      #expect(typed.hasSuffix("|0"), "\(key) \(modifiers) must type at once")
      let withOption = modifiers | 8
      if try typedText(key, withOption, actual, keyboardType)
        != typedText(key, withOption, expected, keyboardType)
      {
        different += 1
      }
    }
  }
  #expect(different > 0)
}

@Test @MainActor func onlyAKeyThatWaitsForTheNextLetterIsDead() {
  // ⌥E waits on both. ⌥A types a letter on ABC and waits for the macron on ABC – Extended.
  for (id, key, dead) in [
    (abc, 14, true), (extended, 14, true), (abc, 0, false), (extended, 0, true), (thai, 14, false),
    (abc, 49, false), (extended, 49, false), ("com.example.none", 14, false),
  ] as [(String, UInt16, Bool)] {
    let typed = Keyboard.withOption(keyCode: key, shift: false, in: id)
    #expect(typed?.isDead ?? false == dead, "\(id) \(key)")
  }
}

@Test(arguments: [abc, extended]) @MainActor
func aWordWithAnAccentIsNotFollowedUntilTheNextWord(id: String) async throws {
  let monitor = InputMonitor(
    secureInputEnabled: { false }, isOwnAppFrontmost: { false }, voiceShortcuts: { nil },
    keyboardID: { id })
  var typed: [String] = []
  monitor.onTyping = { text, _, _ in typed.append(text) }
  monitor.onInvalidate = { typed.append("|") }
  func press(_ keys: [(CGKeyCode, CGEventFlags)]) async throws -> String {
    typed = []
    for (key, flags) in keys {
      let event = try #require(
        CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
      event.flags = flags
      #expect(monitor.handle(.keyDown, event) != nil)
      await drainInputQueue()
      await drainInputQueue()
    }
    return typed.joined()
  }
  // r ⌥E e s u m, Space, w m p: the field holds "résum wmp".
  let word: [(CGKeyCode, CGEventFlags)] = [
    (15, []), (14, .maskAlternate), (14, []), (1, []), (32, []), (46, []),
  ]
  let next: [(CGKeyCode, CGEventFlags)] = [(13, []), (46, []), (35, [])]
  #expect(try await press(word + [(49, [])] + next) == "r||||| wmp")
  // The accent alone, typed with Space, is still a part of the word.
  #expect(
    try await press([(14, .maskAlternate), (49, []), (13, []), (49, [])] + next) == "||| wmp")
  // A click or an arrow leaves the word.
  #expect(try await press([(14, .maskAlternate), (14, []), (123, [])] + next) == "|||wmp")
  // ⌥S types ß at once, which belongs to a word like straße.
  #expect(try await press([(1, .maskAlternate), (14, []), (49, [])] + next) == "|| wmp")
  // ⌥8 types its character at once, so the next word is followed as before.
  #expect(try await press([(28, .maskAlternate)] + next) == "|wmp")
}

@Test(arguments: [abc, extended], ["café", "résume", "naïve", "Hawaiʻi", "5 µm", "πr"]) @MainActor
func aWordWithAnAccentIsNeverConverted(id: String, word: String) async {
  let (field, commands) = commandFixture("ok \(word)")
  field.keyboardID = id
  #expect(await commands.perform(.layout, settings: .init()) == .nothingToConvert)
  #expect(field.view.string == "ok \(word)")
}

@Test @MainActor func aSelectionKeepsItsWordsWithAnAccent() throws {
  func converted(_ text: String) -> String? {
    LayoutDetection.manualConversion(
      text, activeKeyboardID: abc, preservingLiterals: true, isSelection: true)?.text
  }
  #expect(converted("wmp résumé  wmp\ncafé") == "ไทย résumé  ไทย\ncafé")
  // Signs that stay in every Selection stay here, too.
  #expect(converted("- wmp café") == "- ไทย café")
  // These words become ones that start with a mark, which joins the space before it.
  #expect(converted("wmp hello café") == "ไทย ้ำสสน café")
  #expect(converted("wmp be café") == "ไทย ิำ café")
  for text in ["résumé", "- café", "café & résumé", "5 µm"] {
    #expect(converted(text) == nil, "\(text)")
  }
}

@Test(arguments: ["\u{212B}ngstrom", "\u{2126}mega"]) @MainActor
func angstromAndOhmSignsProtectTheWholeWord(word: String) throws {
  let converted = try #require(
    LayoutDetection.manualConversion(
      "wmp \(word)", activeKeyboardID: abc, preservingLiterals: true, isSelection: true))
  #expect(converted.text.utf8.elementsEqual("ไทย \(word)".utf8))
  #expect(LayoutDetection.conversionSpan(before: word, truncated: false) == nil)
}

@Test @MainActor func kAndTheKelvinSignStillAllowConversionAtTheCaret() {
  #expect(LayoutDetection.conversionSpan(before: "Kelvin", truncated: false)?.range.location == 0)
  #expect(
    LayoutDetection.conversionSpan(before: "\u{212A}elvin", truncated: false)?.range.location == 1)
}

@Test @MainActor func autoAndManualWorkOnABCExtended() async throws {
  let (field, commands) = commandFixture("")
  field.keyboardID = extended
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  _ = try #require(commands.detect(.auto))
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "ไทย " && field.keyboardID == thai)
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp " && field.keyboardID == extended)
}

@Test @MainActor func autoAndManualWorkOnAUSLayout() async throws {
  let (field, commands) = commandFixture("")
  field.keyboardID = us
  commands.typed("wmp ", layout: .english)
  field.insert("wmp ")
  _ = try #require(commands.detect(.auto))
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "ไทย " && field.keyboardID == thai)
  // Undo goes back to the layout that was on, not to ABC.
  #expect(await commands.undo() == .undone)
  #expect(field.view.string == "wmp " && field.keyboardID == us)
}

@Test(arguments: [abc, us, canadian, extended]) @MainActor
func symbolsBeforeTheCaretFollowTheEnglishLayoutThatIsOn(id: String) async {
  // Nothing in the text itself says which layout typed it.
  let (field, commands) = commandFixture("/-")
  field.keyboardID = id
  #expect(await commands.perform(.layout, settings: .init()) == .replaced)
  #expect(field.view.string == "ฝข")
}

@Test @MainActor func switchingChoosesTheEnabledLayoutUsedLast() {
  func english(_ enabled: [String], last: String?) -> String? {
    Keyboard.enabledSource(for: .english, enabled: enabled, lastLatin: last)
  }
  #expect(english([us, thai], last: us) == us)
  #expect(english([abc, us, thai], last: us) == us)
  #expect(english([us, abc, thai], last: abc) == abc)
  // The last one was removed, or was a layout that Pim cannot use.
  #expect(english([abc, thai], last: us) == abc)
  #expect(english([us, thai, french], last: french) == us)
  #expect(english([us, thai], last: nil) == us)
  #expect(english([abc, extended, thai], last: extended) == extended)
  #expect(english([thai, french], last: french) == nil)
  #expect(Keyboard.enabledSource(for: .thai, enabled: [us, thai], lastLatin: us) == thai)
}

@Test @MainActor func aRememberedLayoutIsRestoredExactlyOrByAnEqualOne() {
  func restored(_ id: String, _ enabled: [String], last: String? = nil) -> String? {
    Keyboard.enabledSource(restoring: id, enabled: enabled, lastLatin: last)
  }
  #expect(restored(abc, [abc, us, thai], last: us) == abc)
  #expect(restored(us, [abc, us, thai], last: abc) == us)
  #expect(restored(us, [abc, thai]) == abc)
  #expect(restored(abc, [canadian, us, thai], last: us) == us)
  #expect(restored("com.example.ime", ["com.example.ime", thai]) == "com.example.ime")
  #expect(restored("com.example.ime", [abc, thai]) == nil)
  #expect(restored(thai, [abc, us]) == nil)
}

/// Changes the input sources of the login session, so it only runs on an isolated Mac.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PIM_ISOLATED_MAC"] == "1"))
@MainActor func liveSwitchingReturnsToTheInstalledLayoutUsedLast() async throws {
  let before = enabledIDs()
  defer {
    for id in [abc, thai] { try? enable(id) }
    _ = Keyboard.select(abc)
    for id in [us, french] where !before.contains(id) { try? disable(id) }
  }
  func use(_ ids: String...) async throws {
    for id in ids {
      #expect(TISSelectInputSource(try source(id)) == noErr)
      try await Task.sleep(for: .milliseconds(400))
    }
  }
  func switchToEnglish() async throws -> String? {
    #expect(Keyboard.select(Keyboard.sourceID(for: .english)))
    try await Task.sleep(for: .milliseconds(400))
    return Keyboard.currentID
  }
  for id in [abc, us, thai] { try enable(id) }

  try await use(us, thai)
  #expect(try await switchToEnglish() == us)
  try await use(abc, thai)
  #expect(try await switchToEnglish() == abc)
  #expect(Keyboard.select(us) && Keyboard.currentID == us)

  // Removed while Pim runs, also when an app rule or Undo still remembers it.
  try await use(us, thai)
  try disable(us)
  try await Task.sleep(for: .milliseconds(400))
  #expect(try await switchToEnglish() == abc)
  try await use(thai)
  #expect(Keyboard.select(us) && Keyboard.currentID == abc)
  #expect(!enabledIDs().contains(us))

  // Only U.S. and Thai, as on a Mac that came with U.S.
  try enable(us)
  try await use(us)
  try disable(abc)
  try await Task.sleep(for: .milliseconds(400))
  #expect(Keyboard.convert("l;ylfu", from: .english) == "สวัสดี")
  #expect(AppKeyboard.english.title == Keyboard.name(of: .english))
  let suite = TestSettings.suite("TypingAssistantTests")
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  Preferences.setPerAppKeyboard(.english, for: "test.app", defaults: defaults)
  #expect(
    Preferences.keyboardIDOnActivation(
      of: "test.app", frontmost: "test.app", current: thai, paused: false, defaults: defaults)
      == us)
  let monitor = InputMonitor(secureInputEnabled: { false }, isOwnAppFrontmost: { false })
  var typed: [(String, KeyboardLayout)] = []
  monitor.onTyping = { text, layout, _ in typed.append((text, layout)) }
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 37, keyDown: true))
  #expect(monitor.handle(.keyDown, key) != nil)
  try await Task.sleep(for: .milliseconds(50))
  #expect(typed.first?.0 == "l" && typed.first?.1 == .english)
  try await use(thai)
  #expect(try await switchToEnglish() == us)
  #expect(!enabledIDs().contains(abc))

  // French was used last. The equal layout that is enabled still wins over it.
  try enable(french)
  try await use(french, thai)
  #expect(try await switchToEnglish() == us)
}

private func sources(installed: Bool) -> [TISInputSource] {
  TISCreateInputSourceList(nil, installed)?.takeRetainedValue() as? [TISInputSource] ?? []
}
private func identifier(_ source: TISInputSource) -> String? {
  TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map {
    Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String
  }
}
private func source(_ id: String) throws -> TISInputSource {
  try #require(sources(installed: true).first { identifier($0) == id })
}
private func enabledIDs() -> [String] { sources(installed: false).compactMap(identifier) }
private func enable(_ id: String) throws { #expect(TISEnableInputSource(try source(id)) == noErr) }
private func disable(_ id: String) throws {
  #expect(TISDisableInputSource(try source(id)) == noErr)
}

private func layoutData(_ id: String) throws -> CFData {
  let pointer = try #require(
    TISGetInputSourceProperty(try source(id), kTISPropertyUnicodeKeyLayoutData))
  return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
}

private func typedText(
  _ key: UInt16, _ modifiers: UInt32, _ data: CFData, _ keyboardType: UInt32
) throws -> String {
  let layout = UnsafeRawPointer(CFDataGetBytePtr(data)!).assumingMemoryBound(
    to: UCKeyboardLayout.self)
  var dead: UInt32 = 0
  var length = 0
  var output = [UniChar](repeating: 0, count: 8)
  let status = UCKeyTranslate(
    layout, key, UInt16(kUCKeyActionDown), modifiers, keyboardType, 0, &dead, output.count,
    &length, &output)
  #expect(status == noErr)
  return String(utf16CodeUnits: output, count: length) + "|\(dead)"
}

@Test(arguments: ["\u{200B}", "\u{FEFF}", "\u{85}", "\u{2028}", "\u{2029}"]) @MainActor
func aHardBoundarySeparatesAccentedWordsFromCorrections(separator: String) {
  for id in [abc, us, extended] {
    let converted = LayoutDetection.manualConversion(
      "é\(separator)wmp\(separator)café", activeKeyboardID: id, preservingLiterals: false,
      isSelection: true)
    #expect(converted?.text == "é\(separator)ไทย\(separator)café")
  }
}
