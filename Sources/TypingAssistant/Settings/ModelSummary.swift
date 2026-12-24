import Foundation

struct ModelSummary {
  struct Line: Equatable {
    let label: String
    let qualifier: String?
    let model: String
    var appleDetails: Bool = false

    init(_ label: String, _ model: String, qualifier: String? = nil, appleDetails: Bool = false) {
      self.label = label
      self.model = model
      self.qualifier = qualifier
      self.appleDetails = appleDetails
    }
  }

  var lines: [Line] = []
  var note: String?
  var pickerLabel: String?
}

extension ModelRoute {
  @MainActor var languageLabel: String {
    switch self {
    case .thaiToEnglish: Localized("ไทย → อังกฤษ", "Thai → English").s
    case .englishToThai: Localized("อังกฤษ → ไทย", "English → Thai").s
    case .otherTranslation: Localized("จากภาษาอื่นที่รองรับ", "Other supported languages").s
    case .rewriteThai: Localized("ภาษาไทย", "Thai").s
    case .rewriteEnglish: Localized("ภาษาอังกฤษ", "English").s
    }
  }
}

extension SettingsModel {
  static let appleTranslation = "Apple Translation"
  static let appleFoundation = "Apple Foundation Models"
  static let notReady = Localized("ยังใช้ไม่ได้", "Unavailable")

  func modelTitle(_ id: String, for route: ModelRoute) -> String {
    if id == LocalModel.appleID {
      return route.action == .rewrite ? Self.appleFoundation : "Apple"
    }
    guard let model = LocalModel.allModels.first(where: { $0.id == id }) else {
      return Self.notReady.s
    }
    guard models.runtimeAvailable, models.state(of: model) == .installed else {
      return Localized("\(model.title) · ยังใช้ไม่ได้", "\(model.title) · Unavailable").s
    }
    return model.title
  }

  func appleChoiceAvailable(for route: ModelRoute) -> Bool {
    if apple.foundation.available { return true }
    if route.action == .rewrite { return false }
    if route == .otherTranslation { return !pairUnavailableOnSystem }
    switch apple.pair(route).standard {
    case .unsupported, .oldSystem, .unknown: return false
    case .checking, .ready, .missing: return true
    }
  }

  private func appleName(for route: ModelRoute) -> String {
    if route.action == .rewrite {
      return apple.foundation.available ? Self.appleFoundation : Self.notReady.s
    }
    let pair = apple.pair(route)
    if route == .otherTranslation {
      return pairUnavailableOnSystem ? Self.notReady.s : "Apple"
    }
    if modelMode != .custom {
      if pair.fast == .ready { return Self.appleTranslation }
      if pair.fast == .checking { return pair.fast.title }
    }
    if apple.foundation.available { return Self.appleFoundation }
    return pair.standard == .ready ? Self.appleTranslation : pair.standard.title
  }

  private var pairUnavailableOnSystem: Bool {
    apple.pair(.thaiToEnglish).standard == .oldSystem && !apple.foundation.available
  }

  func summary(for task: ModelTask) -> ModelSummary {
    let first = task.primary
    let second = task.secondary
    let isTranslation = task == .translation
    let languages =
      isTranslation
      ? Localized("ไทย ↔ อังกฤษ", "Thai ↔ English").s
      : Localized("ภาษาไทยและอังกฤษ", "Thai and English").s
    let anyLength = Localized("ทุกความยาว", "Any length").s
    var result = ModelSummary()
    func name(_ route: ModelRoute) -> String {
      let id = modelID(for: route)
      return id == LocalModel.appleID ? appleName(for: route) : modelTitle(id, for: route)
    }
    let usesApple = task.routes.filter { modelID(for: $0) == LocalModel.appleID }
    if modelMode == .custom {
      let split =
        task.routes.contains { !followsTask($0) }
        || (isTranslation && usesApple.count == 2 && name(first) != name(second))
      result.pickerLabel = split ? Localized("โมเดลหลัก", "Main model").s : languages
      if split {
        result.lines = task.routes.map { .init($0.languageLabel, name($0)) }
      }
    } else if usesApple.isEmpty {
      if isTranslation {
        let fast = task.routes.filter { apple.pair($0).fast == .ready }
        if apple.pair(first).fast == .checking {
          result.lines = [
            .init(
              Localized("คำและวลีสั้น ๆ", "Words and short phrases").s,
              AppleServices.Pack.checking.title, qualifier: languages),
            .init(Localized("ข้อความยาว", "Longer text").s, name(first), qualifier: languages),
          ]
        } else if let route = fast.first {
          let pair = fast.count == 2 ? languages : route.languageLabel
          result.lines = [
            .init(
              Localized("คำและวลีสั้น ๆ", "Words and short phrases").s, Self.appleTranslation,
              qualifier: pair),
            .init(Localized("ข้อความยาว", "Longer text").s, name(first), qualifier: pair),
          ]
          if fast.count == 1 {
            let other = route == first ? second : first
            result.lines.append(.init(anyLength, name(other), qualifier: other.languageLabel))
          }
          result.note =
            Localized(
              "ถ้า Apple แปลแบบเร็วไม่ได้ คำและวลีสั้น ๆ จะใช้ ChindaMT 4B แทน",
              "If fast translation fails, ChindaMT 4B handles short text too."
            ).s
        } else {
          result.lines = [.init(anyLength, name(first), qualifier: languages)]
          result.note =
            Localized(
              "การแปลแบบเร็วของ Apple ยังไม่พร้อม คำและวลีสั้น ๆ จึงใช้ ChindaMT 4B ด้วย",
              "Fast Apple translation is unavailable, so ChindaMT 4B handles short phrases too."
            ).s
        }
      } else {
        result.lines = [.init(languages, name(first), qualifier: anyLength)]
      }
    } else if name(first) == name(second) {
      result.lines = [.init(languages, name(first))]
    } else {
      result.lines = task.routes.map { .init($0.languageLabel, name($0)) }
    }
    if isTranslation {
      let other = name(.otherTranslation)
      result.lines.append(
        .init(ModelRoute.otherTranslation.languageLabel, other, appleDetails: other == "Apple"))
      if !usesApple.isEmpty {
        let standard = usesApple.map { apple.pair($0).standard }
        if pairUnavailableOnSystem {
          result.note =
            Localized(
              "Mac เครื่องนี้ยังใช้บริการแปลของ Apple ไม่ได้ ดูทางเลือกในหน้าโมเดลในเครื่อง",
              "Apple translation is unavailable on this Mac. See Local Models for alternatives."
            ).s
        } else if standard.contains(.missing) || standard.contains(.unsupported) {
          result.note =
            standard.contains(.missing)
            ? Localized(
              "ยังขาดชุดภาษาของ Apple Translation ดาวน์โหลดได้ในหน้าโมเดลในเครื่อง",
              "Apple Translation needs language packs. Download them in Local Models."
            ).s
            : Localized(
              "Apple Translation ไม่รองรับบางคู่ภาษา ดูทางเลือกในหน้าโมเดลในเครื่อง",
              "Apple Translation doesn’t support every pair. See Local Models for alternatives."
            ).s
        } else if modelMode == .custom {
          result.note =
            apple.foundation.available
            ? Localized(
              "ใช้ Apple Foundation Models ก่อน แล้วจึงลอง Apple Translation",
              "Pim tries Apple Foundation Models first, then Apple Translation if needed."
            ).s
            : Localized(
              "ใช้ Apple Translation ตามชุดภาษาที่พร้อม",
              "Pim uses Apple Translation with available packs."
            ).s
        } else if apple.foundation.available && !standard.contains(.checking) {
          result.note =
            usesApple.contains { apple.pair($0).fast == .ready }
            ? Localized(
              "ถ้าแปลแบบเร็วไม่ได้ จะลองใช้ Apple Foundation Models",
              "If fast translation fails, Pim tries Apple Foundation Models."
            ).s
            : Localized(
              "ถ้าแปลไม่ได้ จะลองใช้ Apple Translation",
              "If translation fails, Pim tries Apple Translation."
            ).s
        }
      }
    } else if !usesApple.isEmpty {
      result.note = apple.foundation.rewriteNote(
        thai: usesApple.contains(.rewriteThai), english: usesApple.contains(.rewriteEnglish))
    }
    return result
  }
}
