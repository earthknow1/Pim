/// Only probe the focused field while assistance is available.
public enum MenuBarIndicator: Equatable, Sendable {
  case editable, nothingBefore, unconfirmed, noField, unsupported, secure
  case paused, disabledInApp, needsAccessibility, someAppsOnly, stopped

  public static func inactive(
    access: ControlAccess, running: Bool, paused: Bool, enabled: Bool
  ) -> Self? {
    if access == .missing { return .needsAccessibility }
    if access == .someApps { return .someAppsOnly }
    if paused { return .paused }
    if !running { return .stopped }
    return enabled ? nil : .disabledInApp
  }

  public init(field: FieldSupport) {
    switch field {
    case .editable: self = .editable
    case .nothingBefore: self = .nothingBefore
    case .unconfirmed: self = .unconfirmed
    case .none: self = .noField
    case .unsupported: self = .unsupported
    case .secure: self = .secure
    }
  }

  public var winks: Bool {
    switch self {
    case .editable, .nothingBefore, .unconfirmed, .noField, .unsupported, .secure: true
    case .paused, .disabledInApp, .needsAccessibility, .someAppsOnly, .stopped: false
    }
  }
}
