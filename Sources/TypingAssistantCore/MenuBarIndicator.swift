/// Only probe the focused field while assistance is available.
public enum MenuBarIndicator: Equatable, Sendable {
  case editable, noField, unsupported, secure
  case paused, disabledInApp, needsAccessibility, stopped

  public static func inactive(
    trusted: Bool, running: Bool, paused: Bool, enabled: Bool
  ) -> Self? {
    if !trusted { return .needsAccessibility }
    if paused { return .paused }
    if !running { return .stopped }
    return enabled ? nil : .disabledInApp
  }

  public init(field: FieldSupport) {
    switch field {
    case .editable: self = .editable
    case .none: self = .noField
    case .unsupported: self = .unsupported
    case .secure: self = .secure
    }
  }

  public var winks: Bool {
    switch self {
    case .editable, .noField, .unsupported, .secure: true
    case .paused, .disabledInApp, .needsAccessibility, .stopped: false
    }
  }
}
