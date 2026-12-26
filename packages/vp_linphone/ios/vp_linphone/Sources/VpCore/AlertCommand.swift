import Foundation

/// What Dart asks on the `voiceplatform/push` channel about ordinary
/// notifications (NOTIFICATIONS.md, section 8).
public enum AlertCommand: Equatable, Sendable {
  case token
  case step(AlertPermission.Moment, callUp: Bool)
  case status
  case ask
  case openSettings
  case badge(recents: Int, messages: Int, showsMessages: Bool)
  /// How many lines the user has. Nothing to do with notifications: it is told
  /// here because CallKit's screen for a pushed call needs it (IOS-29).
  case userLines(Int)
  /// A line from Dart for the call log. Here for the same reason: one channel.
  case logLine(String, signingIn: Bool)

  /// The longest line Dart may add to the call log.
  public static let longestLogLine = 400

  public struct BadArguments: Error, Equatable {}

  /// Nil for a method that isn't one of these. Wrong arguments throw: a guess
  /// could show iOS's prompt, which it shows only once.
  public static func parse(_ method: String, _ arguments: Any?) throws -> AlertCommand? {
    let map = arguments as? [String: Any] ?? [:]
    switch method {
    case "alertToken": return .token
    case "alertStatus": return .status
    case "askAlerts": return .ask
    case "openAlertSettings": return .openSettings
    case "alertStep":
      guard let moment = (map["moment"] as? String).flatMap(AlertPermission.Moment.init(rawValue:)),
        let callUp = map["callUp"] as? Bool
      else { throw BadArguments() }
      return .step(moment, callUp: callUp)
    case "setBadge":
      guard let recents = map["recents"] as? Int, let messages = map["messages"] as? Int,
        let shows = map["showsMessages"] as? Bool
      else { throw BadArguments() }
      return .badge(recents: recents, messages: messages, showsMessages: shows)
    case "userLines":
      guard let count = map["count"] as? Int, count >= 0 else { throw BadArguments() }
      return .userLines(count)
    case "logLine":
      // One line: a second one would look like the engine's own.
      guard let line = map["line"] as? String, !line.isEmpty, line.utf8.count <= longestLogLine,
        line.rangeOfCharacter(from: .newlines) == nil, let signingIn = map["signingIn"] as? Bool
      else { throw BadArguments() }
      return .logLine(line, signingIn: signingIn)
    default: return nil
    }
  }
}

/// The screen a tapped notice asks for, until Dart has it: Flutter may still be
/// starting. In memory only, as a tap is about now.
@MainActor public final class AlertOpening {
  public private(set) var wanted: AlertDestination?

  public init() {}

  public func keep(_ destination: AlertDestination) { wanted = destination }

  /// Dart has it: forget it, unless another tap has come since.
  public func delivered(_ destination: AlertDestination) {
    if wanted == destination { wanted = nil }
  }

  public func take() -> AlertDestination? {
    defer { wanted = nil }
    return wanted
  }

  /// Sign-out.
  public func clear() { wanted = nil }
}
