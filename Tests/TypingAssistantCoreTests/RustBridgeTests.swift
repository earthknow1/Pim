import Carbon
import Foundation
import Testing

@testable import TypingAssistantCore

@Test func rustTypingRunPreservesSwiftValueSemantics() {
  var original = TypingRun()
  original.append("l;ylfu", layout: .english)
  var copy = original
  copy.append(" hello", layout: .english)
  #expect(original.text == "l;ylfu")
  #expect(copy.text == "hello")
  copy.clear()
  #expect(original.layout == .english)
  #expect(copy.text.isEmpty)
  #expect(copy.layout == nil)
}

@Test(arguments: ["\u{200B}", "\u{FFFC}", "\u{202E}", "\u{FEFF}", "\u{0085}", "\u{2028}"])
func rustTypingRunUsesTheHostUnicodeControlClassification(control: String) {
  var run = TypingRun()
  run.append("l;ylfu", layout: .english)
  run.append(control, layout: .english)
  #expect(run.text.isEmpty)
  #expect(run.layout == nil)
  run.append("hello", layout: .english)
  #expect(run.text == "hello")
}

@Test @MainActor func rustBridgeCarriesUtf8ByLengthAndReturnsUtf16Ranges() {
  let text = "🙂 l;ylfu\u{0000} 12 09:30"
  #expect(
    Keyboard.convert(text, from: .english, preservingSelectionLiterals: true)
      == "🙂 สวัสดี\u{0000} 12 09:30")
  #expect(
    InsertionPointText.range(before: "👩🏽‍💻 l;ylfu ", truncated: false)
      == NSRange(location: 8, length: 7))
}

@Test @MainActor func rustMappingCacheRefreshesBothLayoutsAndKeyboardType() throws {
  let abc = try installedLayout("ABC")
  let thai = try installedLayout("Thai")
  var installed: [KeyboardLayout: Keyboard.InstalledLayout] = [.english: abc, .thai: thai]
  var cache = Keyboard.LayoutCache()
  var loads = 0

  func convert(_ text: String, keyboardType: UInt32 = 40) -> String? {
    cache.mapping(from: .english, keyboardType: keyboardType) {
      loads += 1
      return installed
    }.flatMap {
      RustText.convert(text, mapping: $0, preservingLiterals: false)
    }
  }

  #expect(convert("e") == "ำ")
  installed[.english] = try installedLayout("Dvorak")
  #expect(convert("e") == "ำ")
  cache.reset()
  #expect(convert("e") == "ก")

  installed[.thai] = try installedLayout("Thai-PattaChote")
  cache.reset()
  #expect(convert("e") == "ง")

  installed = [.english: abc]
  cache.reset()
  #expect(convert("'") == nil)
  installed[.thai] = thai
  let previousLoads = loads
  #expect(convert("'") == "ง")
  #expect(loads == previousLoads + 1)
  #expect(convert("'", keyboardType: 42) == "฿")
}

@Test(arguments: [("0t", "จะ"), ("~", "๙"), ("`", "ฐ"), ("_-", "-ข")])
@MainActor func japaneseKeyboardKeepsTheKeyTypedWithoutShift(
  typed: String, expected: String
) throws {
  let installed: [KeyboardLayout: Keyboard.InstalledLayout] = [
    .english: try installedLayout("ABC"), .thai: try installedLayout("Thai"),
  ]
  // On JIS, ABC types `0` with and without Shift, and key 50 does not exist.
  for (text, layout, result) in [
    (typed, KeyboardLayout.english, expected), (expected, .thai, typed),
  ] {
    var cache = Keyboard.LayoutCache()
    let mapping = try #require(cache.mapping(from: layout, keyboardType: 42) { installed })
    #expect(RustText.convert(text, mapping: mapping, preservingLiterals: false) == result)
  }
}

@Test @MainActor func liveCarbonThaiMapMatchesKedmaneeDashAndUnderscoreKeys() {
  #expect(Keyboard.convert("`3-", from: .english) == "-_ข")
  #expect(Keyboard.convert("-_ข", from: .thai) == "`3-")
}

@Test @MainActor func coldLayoutCacheRetriesWhenTheFirstListingMissesTheTarget() throws {
  let abc = try installedLayout("ABC")
  let thai = try installedLayout("Thai")
  var cache = Keyboard.LayoutCache()
  var loads = 0
  let mapping = cache.mapping(from: .english, keyboardType: 40) {
    loads += 1
    return loads == 1 ? [.english: abc] : [.english: abc, .thai: thai]
  }
  let converted = mapping.flatMap { RustText.convert("e", mapping: $0, preservingLiterals: false) }
  #expect(loads == 2)
  #expect(converted == "ำ")
}

private func installedLayout(_ name: String) throws -> Keyboard.InstalledLayout {
  let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(name)"] as CFDictionary
  let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
  let source = try #require(sources?.first)
  let pointer = try #require(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData))
  return (source, Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue())
}

@Test func rustTypingRunKeepsOneTrailingNBSPAndClearsOnTheNextSpace() {
  var run = TypingRun()
  run.append("l;ylfu\u{00A0}", layout: .english)
  #expect(run.text == "l;ylfu\u{00A0}")
  run.append(" ", layout: .english)
  #expect(run.text.isEmpty)
  #expect(run.layout == nil)
}

@Test @MainActor func rustBridgeReportsUnanimousSourceLayoutForMixedRepair() {
  let source = "hello\t l;ylfu\u{00A0}me 8iy[\u{FFFC}]' ครับ\u{200B}\u{FEFF}"
  let repaired = LayoutDetection.repairMixedSelection(source)
  #expect(repaired?.text == "hello\t สวัสดี\u{00A0}ทำ ครับ\u{FFFC}]' ครับ\u{200B}\u{FEFF}")
  #expect(repaired?.sourceLayout == .english)
  #expect(LayoutDetection.repairMixedSelection("helloครับ") == nil)
  #expect(LayoutDetection.repairMixedSelection("สวัสดี hello") == nil)
}
