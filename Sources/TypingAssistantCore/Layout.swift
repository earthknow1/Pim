import CTypingAssistantRust
import Carbon
import Foundation

public enum KeyboardLayout: String, Sendable {
  case english = "com.apple.keylayout.ABC"
  case thai = "com.apple.keylayout.Thai"

  public var opposite: Self { self == .english ? .thai : .english }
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
  private static let enabledSourcesObserver = DistributedNotificationCenter.default().addObserver(
    forName: .init(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
    object: nil, queue: .main
  ) { _ in
    MainActor.assumeIsolated { cache.reset() }
  }
  private static var cache = LayoutCache()

  public static var currentID: String? {
    guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
    return id(current)
  }

  public static func select(_ id: String) -> Bool {
    if let source = source(for: id), TISSelectInputSource(source) == noErr { return true }
    cache.reset()
    guard let source = source(for: id) else { return false }
    return TISSelectInputSource(source) == noErr
  }

  private static func source(for id: String) -> TISInputSource? {
    if let layout = KeyboardLayout(rawValue: id) {
      return cache.layouts(for: UInt32(LMGetKbdType()), load: loadLayouts)[layout]?.source
    }
    // Per-app keyboard preferences may restore a source outside the two conversion layouts.
    return (TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource])?
      .first { self.id($0) == id }
  }

  public static func convert(
    _ text: String, from layout: KeyboardLayout, preservingSelectionLiterals: Bool = false
  ) -> String? {
    guard let mapping = rustMapping(from: layout) else { return nil }
    return RustText.convert(
      text, mapping: mapping, preservingLiterals: preservingSelectionLiterals)
  }

  typealias InstalledLayout = (source: TISInputSource, data: CFData)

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
      guard let source = installed[layout]?.data, let target = installed[layout.opposite]?.data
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
    let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource]
    var installed: [KeyboardLayout: InstalledLayout] = [:]
    for source in sources ?? [] {
      guard let layout = id(source).flatMap(KeyboardLayout.init(rawValue:)),
        let data = layoutData(source)
      else { continue }
      installed[layout] = (source, data)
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
    guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
      return nil
    }
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
  }

  /// Translates a physical keycode and shift/caps modifiers with the given installed layout,
  /// avoiding stale Unicode strings carried on `CGEvent` right after an input source switch.
  public static func character(
    keyCode: UInt16, shift: Bool, capsLock: Bool = false, in layout: KeyboardLayout
  ) -> String? {
    let keyboardType = UInt32(LMGetKbdType())
    let layouts = cache.layouts(for: keyboardType, requiring: [layout], load: loadLayouts)
    guard let data = layouts[layout]?.data else { return nil }
    return character(
      keyCode, shift: shift, capsLock: capsLock, data: data, keyboardType: keyboardType)
  }

  private static func character(
    _ key: UInt16, shift: Bool, capsLock: Bool = false, data: CFData, keyboardType: UInt32
  ) -> String? {
    let layout = UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(
      to: UCKeyboardLayout.self)
    var deadKey: UInt32 = 0
    var length = 0
    var output = [UniChar](repeating: 0, count: 8)
    let modifiers: UInt32 =
      (shift ? UInt32(shiftKey >> 8) : 0) | (capsLock ? UInt32(alphaLock >> 8) : 0)
    let status = UCKeyTranslate(
      layout, key, UInt16(kUCKeyActionDown), modifiers,
      keyboardType, OptionBits(kUCKeyTranslateNoDeadKeysMask),
      &deadKey, output.count, &length, &output
    )
    guard status == noErr else { return nil }
    return String(utf16CodeUnits: output, count: length)
  }
}
