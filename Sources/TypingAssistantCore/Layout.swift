import CTypingAssistantRust
import Carbon
import Foundation

/// The raw values are also stored in app rules, whichever equal layout is installed.
public enum KeyboardLayout: String, Sendable {
  case english = "com.apple.keylayout.ABC"
  case thai = "com.apple.keylayout.Thai"

  public var opposite: Self { self == .english ? .thai : .english }

  /// U.S. and Canadian type the same as ABC on every key, ABC – Extended on every key without
  /// Option. No other Apple layout does.
  public init?(sourceID: String) {
    switch sourceID {
    case Self.english.rawValue, "com.apple.keylayout.US", "com.apple.keylayout.Canadian",
      "com.apple.keylayout.USExtended":
      self = .english
    case Self.thai.rawValue: self = .thai
    default: return nil
    }
  }
}

public struct TypingRun {
  public private(set) var text = ""
  public private(set) var layout: KeyboardLayout?

  public init() {}
  public mutating func append(_ input: String, layout: KeyboardLayout) {
    let result = RustText.append(text, currentLayout: self.layout, input: input, layout: layout)
    text = result.text
    self.layout = result.layout
  }
  public mutating func clear() { self = Self() }
}

@MainActor
public enum Keyboard {
  nonisolated package static let pimInputSourceID = "dev.earthknow.inputmethod.PimKeyboard"

  package enum InputMenuStatus: Int32 {
    case enabled = 20
    case disabled
    case unavailable
    case selected

    package static let argument = "--pim-input-menu-status"
  }

  package static func inputMenuStatus() -> InputMenuStatus {
    let filter = [
      kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String
    ]
    let sources = listSources(filter as CFDictionary, false)
    let ids = sources.compactMap(id)
    guard !ids.isEmpty, ids.count == sources.count else { return .unavailable }
    guard let index = ids.firstIndex(of: pimInputSourceID) else { return .disabled }
    return isSelected(sources[index]) ? .selected : .enabled
  }

  private static let enabledSourcesObserver = DistributedNotificationCenter.default().addObserver(
    forName: .init(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
    object: nil, queue: .main
  ) { _ in
    MainActor.assumeIsolated { forgetLayouts() }
  }
  private static var cache = LayoutCache()
  private static var readsShippedLayouts = false

  /// The sources that the person turned on or, with true, every one that macOS ships.
  @TaskLocal static var listSources:
    @MainActor @Sendable (CFDictionary?, Bool) -> [TISInputSource] =
      { TISCreateInputSourceList($0, $1)?.takeRetainedValue() as? [TISInputSource] ?? [] }

  static func forgetLayouts() { cache.reset() }

  /// The layouts that a correction needs and no enabled source types.
  public static var missingLayouts: [KeyboardLayout] {
    let enabled = enabledSources().compactMap(id)
    return [.thai, .english].filter {
      enabledSource(for: $0, enabled: enabled, lastLatin: nil) == nil
    }
  }

  /// The tutorial and Pim Keyboard supply their own input. The event tap may only switch to
  /// layouts the user has enabled in macOS.
  public static func withShippedLayouts<Result>(_ body: () -> Result) -> Result {
    guard !missingLayouts.isEmpty else { return body() }
    let enabled = cache
    forgetLayouts()
    readsShippedLayouts = true
    defer {
      cache = enabled
      readsShippedLayouts = false
    }
    return body()
  }

  package static var pimInputSource: TISInputSource? {
    let filter = [
      kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
      kTISPropertyInputSourceID as String: pimInputSourceID,
    ]
    let sources = listSources(filter as CFDictionary, true)
    return sources.count == 1 ? sources.first : nil
  }

  public static var currentID: String? {
    currentID(reported: TISCopyCurrentKeyboardInputSource()?.takeRetainedValue())
  }

  static func currentID(reported: TISInputSource?) -> String? {
    if let reported, isSelected(reported) { return id(reported) }
    // After registration, a running app can still see the old layout even though
    // macOS has already marked the new input method as selected.
    if let pim = pimInputSource, isSelected(pim) { return pimInputSourceID }
    return reported.flatMap(id)
  }

  private static func isSelected(_ source: TISInputSource) -> Bool {
    guard let flag = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsSelected) else {
      return false
    }
    return Unmanaged<AnyObject>.fromOpaque(flag).takeUnretainedValue() as? Bool == true
  }

  /// Selects this source, or an equal one when the person has removed it since.
  public static func select(_ id: String) -> Bool {
    let sources = enabledSources()
    let target = enabledSource(
      restoring: id, enabled: sources.compactMap(self.id), lastLatin: lastLatinID)
    guard let source = sources.first(where: { self.id($0) == target }) else { return false }
    return TISSelectInputSource(source) == noErr
  }

  /// The source to switch to for a layout: the enabled one that the person used last.
  public static func sourceID(for layout: KeyboardLayout) -> String {
    enabledSource(
      for: layout, enabled: enabledSources().compactMap(id), lastLatin: lastLatinID)
      ?? layout.rawValue
  }

  /// The name that System Settings shows for that source.
  public static func name(of layout: KeyboardLayout) -> String? {
    let target = sourceID(for: layout)
    return enabledSources().first { id($0) == target }
      .flatMap { string($0, kTISPropertyLocalizedName) }
  }

  /// The name that System Settings lists for a layout that is not turned on.
  public static func shippedName(of layout: KeyboardLayout) -> String? {
    listSources([kTISPropertyInputSourceID as String: layout.rawValue] as CFDictionary, true)
      .first.flatMap { string($0, kTISPropertyLocalizedName) }
  }

  static func enabledSource(
    for layout: KeyboardLayout, enabled: [String], lastLatin: String?
  ) -> String? {
    let equal = enabled.filter { KeyboardLayout(sourceID: $0) == layout }
    return equal.first { $0 == lastLatin } ?? equal.first
  }

  static func enabledSource(
    restoring id: String, enabled: [String], lastLatin: String?
  ) -> String? {
    if enabled.contains(id) { return id }
    return KeyboardLayout(sourceID: id).flatMap {
      enabledSource(for: $0, enabled: enabled, lastLatin: lastLatin)
    }
  }

  /// macOS remembers the Latin layout used last, also from before Pim started.
  private static var lastLatinID: String? {
    TISCopyCurrentASCIICapableKeyboardLayoutInputSource().map { $0.takeRetainedValue() }
      .flatMap(id)
  }

  private static func enabledSources() -> [TISInputSource] { listSources(nil, false) }

  public static func convert(
    _ text: String, from layout: KeyboardLayout, preservingSelectionLiterals: Bool = false
  ) -> String? {
    guard let mapping = rustMapping(from: layout) else { return nil }
    return RustText.convert(
      text, mapping: mapping, preservingLiterals: preservingSelectionLiterals)
  }

  typealias InstalledLayout = CFData

  @MainActor struct LayoutCache {
    private var keyboardType: UInt32?
    private var installed: [KeyboardLayout: InstalledLayout] = [:]
    private var mappings: [KeyboardLayout: [TAKeyMapping]] = [:]

    mutating func reset() { self = Self() }

    mutating func layouts(
      for keyboardType: UInt32, requiring required: [KeyboardLayout] = [],
      load: () -> [KeyboardLayout: InstalledLayout]
    ) -> [KeyboardLayout: InstalledLayout] {
      if self.keyboardType != keyboardType {
        self = Self(keyboardType: keyboardType, installed: load())
      }
      if required.contains(where: { installed[$0] == nil }) {
        self = Self(keyboardType: keyboardType, installed: load())
      }
      return installed
    }

    mutating func mapping(
      from layout: KeyboardLayout, keyboardType: UInt32,
      load: () -> [KeyboardLayout: InstalledLayout]
    ) -> [TAKeyMapping]? {
      let installed = layouts(for: keyboardType, requiring: [layout, layout.opposite], load: load)
      guard let source = installed[layout], let target = installed[layout.opposite]
      else { return nil }
      if let cached = mappings[layout] { return cached }
      let entries = Keyboard.makeMapping(from: source, to: target, keyboardType: keyboardType)
      mappings[layout] = entries
      return entries
    }
  }

  private static func loadLayouts() -> [KeyboardLayout: InstalledLayout] {
    _ = enabledSourcesObserver
    let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout] as CFDictionary
    var installed: [KeyboardLayout: InstalledLayout] = [:]
    for source in listSources(filter, readsShippedLayouts) {
      guard let layout = id(source).flatMap(KeyboardLayout.init(sourceID:)),
        let data = layoutData(source)
      else { continue }
      installed[layout] = data
    }
    return installed
  }

  private static func layoutData(_ source: TISInputSource) -> CFData? {
    guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
      return nil
    }
    return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
  }

  /// Carbon supplies the actual installed layouts; Rust owns all text conversion.
  static func rustMapping(from layout: KeyboardLayout) -> [TAKeyMapping]? {
    cache.mapping(from: layout, keyboardType: UInt32(LMGetKbdType()), load: loadLayouts)
  }

  private static func makeMapping(from source: CFData, to target: CFData, keyboardType: UInt32)
    -> [TAKeyMapping]
  {
    var mapping: [Unicode.Scalar: String] = [" ": " "]
    // JIS keyboards have ¥ and _ keys and no key 50, whose entries would hide real keys.
    let isJIS = KBGetLayoutType(Int16(truncatingIfNeeded: keyboardType)) == UInt32(kKeyboardJIS)
    let keys = Array(UInt16(0)...UInt16(49)) + (isJIS ? [93, 94] : [50])
    for shift in [false, true] {
      for key in keys {
        guard let before = character(key, shift: shift, data: source, keyboardType: keyboardType),
          before.unicodeScalars.count == 1,
          let scalar = before.unicodeScalars.first,
          !CharacterSet.controlCharacters.contains(scalar),
          let after = character(key, shift: shift, data: target, keyboardType: keyboardType),
          !after.isEmpty,
          !after.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { continue }
        // ABC types `0` with and without Shift on JIS. The key without Shift comes first.
        if mapping[scalar] == nil { mapping[scalar] = after }
      }
    }
    return mapping.compactMap { scalar, text in
      let scalars = text.unicodeScalars.map(\.value)
      guard scalars.count <= 8 else { return nil }
      var entry = TAKeyMapping()
      entry.source = scalar.value
      entry.length = UInt32(scalars.count)
      withUnsafeMutableBytes(of: &entry.target) { bytes in
        let output = bytes.bindMemory(to: UInt32.self)
        for (index, value) in scalars.enumerated() { output[index] = value }
      }
      return entry
    }
  }

  private static func id(_ source: TISInputSource) -> String? {
    string(source, kTISPropertyInputSourceID)
  }

  private static func string(_ source: TISInputSource, _ property: CFString) -> String? {
    guard let pointer = TISGetInputSourceProperty(source, property) else { return nil }
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
  }

  /// Translates a physical keycode and shift/caps modifiers with the given installed layout,
  /// avoiding stale Unicode strings carried on `CGEvent` right after an input source switch.
  public static func character(
    keyCode: UInt16, shift: Bool, capsLock: Bool = false, in layout: KeyboardLayout
  ) -> String? {
    let keyboardType = UInt32(LMGetKbdType())
    let layouts = cache.layouts(for: keyboardType, requiring: [layout], load: loadLayouts)
    guard let data = layouts[layout] else { return nil }
    return character(
      keyCode, shift: shift, capsLock: capsLock, data: data, keyboardType: keyboardType)
  }

  /// What this key types with Option on an English source. A dead key types nothing and waits for
  /// the next letter, as ⌥E does before é. The sources that count as one layout differ here, so
  /// it asks the one that is on.
  public static func withOption(
    keyCode: UInt16, shift: Bool, capsLock: Bool = false, in sourceID: String
  ) -> (text: String, isDead: Bool)? {
    guard KeyboardLayout(sourceID: sourceID) == .english else { return nil }
    let filter = [kTISPropertyInputSourceID as String: sourceID] as CFDictionary
    // The source that is on is enabled. Only a remembered one needs the slower full list.
    for all in [false, true] {
      let sources = TISCreateInputSourceList(filter, all)?.takeRetainedValue() as? [TISInputSource]
      guard let data = sources?.first.flatMap(layoutData) else { continue }
      let modifiers = Self.modifiers(shift: shift, capsLock: capsLock) | UInt32(optionKey >> 8)
      return translate(
        keyCode, modifiers: modifiers, options: 0, data: data, keyboardType: UInt32(LMGetKbdType())
      ).map { ($0.text, $0.deadKey != 0) }
    }
    return nil
  }

  private static func character(
    _ key: UInt16, shift: Bool, capsLock: Bool = false, data: CFData, keyboardType: UInt32
  ) -> String? {
    translate(
      key, modifiers: modifiers(shift: shift, capsLock: capsLock),
      options: OptionBits(kUCKeyTranslateNoDeadKeysMask), data: data, keyboardType: keyboardType
    )?.text
  }

  private static func modifiers(shift: Bool, capsLock: Bool) -> UInt32 {
    (shift ? UInt32(shiftKey >> 8) : 0) | (capsLock ? UInt32(alphaLock >> 8) : 0)
  }

  private static func translate(
    _ key: UInt16, modifiers: UInt32, options: OptionBits, data: CFData, keyboardType: UInt32
  ) -> (text: String, deadKey: UInt32)? {
    let layout = UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(
      to: UCKeyboardLayout.self)
    var deadKey: UInt32 = 0
    var length = 0
    var output = [UniChar](repeating: 0, count: 8)
    let status = UCKeyTranslate(
      layout, key, UInt16(kUCKeyActionDown), modifiers,
      keyboardType, options,
      &deadKey, output.count, &length, &output
    )
    guard status == noErr else { return nil }
    return (String(utf16CodeUnits: output, count: length), deadKey)
  }
}
