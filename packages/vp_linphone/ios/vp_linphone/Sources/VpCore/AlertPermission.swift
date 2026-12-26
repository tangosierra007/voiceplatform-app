import Foundation

public enum AlertPermissionStatus: String, Sendable {
  case notAsked
  case refused
  case allowed
}

/// When the app offers notifications, and what Me shows. Calls ring without
/// this permission, so it is never asked at sign-in, where the microphone is.
public enum AlertPermission {
  public enum Moment: String, Sendable {
    /// The Recents or the Messages tab, whose badges the notifications match.
    case recents, messages
    /// "Turn on" in our own sheet, or on Me's row.
    case turnOn
  }

  public enum Step: String, Sendable {
    case nothing
    /// Our own short sheet: "Turn on" or "Not now".
    case explain
    /// iOS's prompt. It shows once ever, so only after a clear yes to ours.
    case systemPrompt
    /// After a refusal only Settings can turn them on.
    case openSettings
  }

  public enum MeRow: String, Sendable {
    case hidden, turnOn, openSettings
  }

  /// `offered`: the sheet has been shown since this sign-in. Once is enough,
  /// Me keeps the row.
  public static func step(
    at moment: Moment, status: AlertPermissionStatus, offered: Bool, callUp: Bool
  ) -> Step {
    switch (moment, status) {
    case (_, .allowed): return .nothing
    case (.turnOn, .notAsked): return .systemPrompt
    case (.turnOn, .refused): return .openSettings
    case (_, .refused): return .nothing
    case (_, .notAsked): return offered || callUp ? .nothing : .explain
    }
  }

  public static func meRow(_ status: AlertPermissionStatus) -> MeRow {
    switch status {
    case .allowed: return .hidden
    case .notAsked: return .turnOn
    case .refused: return .openSettings
    }
  }
}
