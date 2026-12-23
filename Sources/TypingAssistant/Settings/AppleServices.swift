import AppKit
import Observation
@preconcurrency import Translation

#if canImport(FoundationModels)
  import FoundationModels
#endif

/// The two services have separate assets. Neither a successful generation nor a
/// fast translation session proves that the corresponding language pack exists.
@MainActor @Observable final class AppleServices {
  enum Pack: Equatable {
    case checking, ready, missing, unsupported, oldSystem, unknown

    @MainActor var title: String {
      switch self {
      case .checking: Localized("กำลังตรวจ…", "Checking…").s
      case .ready: Localized("พร้อมใช้", "Ready").s
      case .missing: Localized("ขาดชุดภาษา", "Pack missing").s
      case .unsupported: Localized("ไม่รองรับ", "Unsupported").s
      case .oldSystem: Localized("ต้องอัปเดตระบบ", "Update required").s
      case .unknown: Localized("ตรวจไม่สำเร็จ", "Check failed").s
      }
    }
  }

  struct Pair: Equatable {
    var standard: Pack = .checking
    var fast: Pack = .checking
    var available: Bool { standard == .ready || fast == .ready }

    @MainActor var title: String {
      if standard == .ready, fast == .ready {
        return Localized("พร้อมทั้งแบบปกติและแบบเร็ว", "Standard and fast").s
      }
      if fast == .oldSystem || standard == .checking { return standard.title }
      return Localized(
        "ปกติ · \(standard.title)   แบบเร็ว · \(fast.title)",
        "Standard · \(standard.title)   Fast · \(fast.title)"
      ).s
    }
  }

  enum FoundationStatus: Equatable {
    case ready(thai: Bool, english: Bool)
    case oldSystem, ineligible, disabled, preparing, unknown

    var available: Bool {
      if case .ready = self { return true }
      return false
    }

    @MainActor var title: String {
      switch self {
      case .ready: Localized("โมเดลพร้อม", "Model ready").s
      case .oldSystem: Localized("ต้องอัปเดตระบบ", "Update required").s
      case .disabled: Localized("ยังไม่ได้เปิด", "Off").s
      case .ineligible: Localized("Mac ไม่รองรับ", "Ineligible Mac").s
      case .preparing: Localized("ยังไม่พร้อม", "Not ready").s
      case .unknown: Localized("ตรวจไม่สำเร็จ", "Check failed").s
      }
    }

    @MainActor var detail: String {
      switch self {
      case .oldSystem:
        Localized(
          "ต้องใช้ macOS 26 ขึ้นไป และ Mac ที่รองรับ Apple Intelligence",
          "Requires macOS 26 or later and a Mac that supports Apple Intelligence."
        ).s
      case .ineligible:
        Localized(
          "Mac เครื่องนี้ใช้ Apple Intelligence ไม่ได้ เลือกโมเดลเสริมสำหรับเรียบเรียงใหม่ได้",
          "This Mac can’t run Apple Intelligence. Choose an add-on for rewriting."
        ).s
      case .disabled:
        Localized(
          "เปิด Apple Intelligence ในการตั้งค่าระบบ แล้วกลับมาตรวจอีกครั้ง",
          "Turn on Apple Intelligence in System Settings, then check again."
        ).s
      case .preparing:
        Localized(
          "macOS อาจกำลังดาวน์โหลดหรือเตรียมโมเดล รอสักครู่แล้วตรวจอีกครั้ง",
          "macOS may be downloading or preparing the model. Wait a moment and check again."
        ).s
      case .unknown:
        Localized("ตรวจสถานะโมเดลไม่ได้ ลองตรวจอีกครั้ง", "Couldn’t check this model. Try again.").s
      case .ready:
        Localized(
          "ใช้เรียบเรียงใหม่และช่วยแปลในภาษาที่รองรับ macOS จัดการไฟล์โมเดลนี้",
          "Rewrites and helps translate supported languages. macOS manages the model files."
        ).s
      }
    }

    @MainActor func rewriteNote(thai: Bool, english: Bool) -> String? {
      switch self {
      case .ready(let th, let en):
        switch (thai && !th, english && !en) {
        case (true, true):
          return Localized(
            "Apple ยังไม่ระบุว่ารองรับภาษาไทยและอังกฤษ",
            "Apple lists neither Thai nor English as supported."
          ).s
        case (true, false):
          return Localized("Apple ยังไม่ระบุว่ารองรับภาษาไทย", "Apple doesn’t list Thai as supported.").s
        case (false, true):
          return Localized(
            "Apple ยังไม่ระบุว่ารองรับภาษาอังกฤษ", "Apple doesn’t list English as supported."
          ).s
        default: return nil
        }
      case .oldSystem, .ineligible:
        return Localized(
          "Mac เครื่องนี้ยังใช้ Apple เรียบเรียงใหม่ไม่ได้ ดูทางเลือกในหน้าโมเดลในเครื่อง",
          "Apple rewriting isn’t available on this Mac. See Local Models for alternatives."
        ).s
      default: return detail
      }
    }
  }

  struct Request: Equatable {
    let route: ModelRoute
    let fast: Bool
    var from: TranslationLanguage { route == .thaiToEnglish ? .thai : .english }
    var to: TranslationLanguage { route == .thaiToEnglish ? .english : .thai }
  }

  @ObservationIgnored var inspectPack: @MainActor (Request) async -> Pack = { request in
    guard #available(macOS 15, *) else { return .oldSystem }
    let availability: LanguageAvailability
    if request.fast {
      #if compiler(>=6.3)
        guard #available(macOS 26.4, *) else { return .oldSystem }
        availability = LanguageAvailability(preferredStrategy: .lowLatency)
      #else
        return .oldSystem
      #endif
    } else {
      availability = LanguageAvailability()
    }
    switch await availability.status(
      from: Locale.Language(identifier: request.from.identifier),
      to: Locale.Language(identifier: request.to.identifier))
    {
    case .installed: return .ready
    case .supported: return .missing
    case .unsupported: return .unsupported
    @unknown default: return .unknown
    }
  }

  @ObservationIgnored var preparePack: @MainActor (Request) async throws -> Void = { request in
    guard #available(macOS 15, *) else { return }
    try await AppleTranslator.prepare(from: request.from, to: request.to, fast: request.fast)
  }

  @ObservationIgnored var inspectFoundation: @MainActor () -> FoundationStatus = {
    #if canImport(FoundationModels)
      if #available(macOS 26, *) {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
          return .ready(
            thai: model.supportsLocale(Locale(identifier: "th")),
            english: model.supportsLocale(Locale(identifier: "en")))
        case .unavailable(let reason):
          switch reason {
          case .deviceNotEligible: return .ineligible
          case .appleIntelligenceNotEnabled: return .disabled
          case .modelNotReady: return .preparing
          @unknown default: return .unknown
          }
        @unknown default: return .unknown
        }
      }
    #endif
    return .oldSystem
  }

  private(set) var foundation: FoundationStatus = .unknown
  private var pairs: [ModelRoute: Pair] = [:]
  private(set) var preparing: Request?
  private(set) var preparationFailed = false
  private(set) var checking = false
  @ObservationIgnored private var revision = 0

  func pair(_ route: ModelRoute) -> Pair { pairs[route] ?? Pair() }

  func refreshFoundation() { foundation = inspectFoundation() }

  func refreshTranslation() async {
    revision += 1
    let check = revision
    checking = true
    defer { if check == revision { checking = false } }
    var result: [ModelRoute: Pair] = [:]
    for route in ModelTask.translation.routes {
      let standard = await inspectPack(Request(route: route, fast: false))
      let fast = await inspectPack(Request(route: route, fast: true))
      guard !Task.isCancelled, check == revision else { return }
      result[route] = Pair(standard: standard, fast: fast)
    }
    pairs = result
    if missing == nil { preparationFailed = false }
  }

  var missing: Request? {
    for fast in [false, true] {
      for route in ModelTask.translation.routes {
        let status = pair(route)
        if (fast ? status.fast : status.standard) == .missing {
          return Request(route: route, fast: fast)
        }
      }
    }
    return nil
  }

  func prepare(_ request: Request) async {
    guard preparing == nil, request == missing, !Task.isCancelled else { return }
    preparing = request
    preparationFailed = false
    defer { preparing = nil }
    do { try await preparePack(request) } catch is CancellationError {} catch {
      preparationFailed = !Task.isCancelled
    }
    if !Task.isCancelled { await refreshTranslation() }
  }
}
