import Foundation

/// Apple's two push services. Each refuses the other's tokens.
public enum AlertEnvironment: String, Sendable {
  case sandbox
  case production

  /// Which one this build's tokens belong to: the `aps-environment` it was
  /// signed with. A debug or release setting doesn't say: a release build run
  /// from Xcode still gets sandbox tokens.
  ///
  /// iOS has no public call that reads it, but the app's own provisioning
  /// profile (`embedded.mobileprovision`, a signed blob with a plist inside)
  /// carries it. Apple takes that file out of TestFlight and App Store builds,
  /// which are always production. A simulator build has none either, and always
  /// gets sandbox tokens.
  ///
  /// Nil when there is a profile and it can't be read: the platform then tries
  /// both and keeps the one that works.
  public static func detect(profile: Data?, simulator: Bool) -> AlertEnvironment? {
    if simulator { return .sandbox }
    guard let profile else { return .production }
    guard let open = profile.range(of: Data("<?xml".utf8)),
      let close = profile.range(of: Data("</plist>".utf8), in: open.lowerBound..<profile.endIndex),
      let plist = try? PropertyListSerialization.propertyList(
        from: Data(profile[open.lowerBound..<close.upperBound]), format: nil) as? [String: Any],
      let entitlements = plist["Entitlements"] as? [String: Any]
    else { return nil }
    switch entitlements["aps-environment"] as? String {
    case "development": return .sandbox
    case "production": return .production
    default: return nil
    }
  }
}

/// The ordinary APNs token, for everything but calls. An iPhone has two: calls
/// have PushKit's own (`voip`). Printing one never shows the token.
public struct AlertToken: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
  /// Lower-case hex.
  public let token: String
  public let environment: AlertEnvironment?

  public init(token: String, environment: AlertEnvironment?) {
    self.token = token
    self.environment = environment
  }

  public static let kind = "alert"
  public static let provider = "apns"

  /// For the plugin's channel: the VoIP token's map with `kind` added.
  public var channelMap: [String: String] {
    var map = ["token": token, "kind": Self.kind]
    map["environment"] = environment?.rawValue
    return map
  }

  public var description: String { "AlertToken(\(environment?.rawValue ?? "unknown environment"))" }
  public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Where the token goes: the plugin forwards it to Dart, which sends it to
/// `PUT /devices/me/push-token`. It never goes into the SIP contact.
@MainActor public protocol AlertTokenReceiving: AnyObject {
  func alertTokenChanged(_ token: AlertToken)
}

/// Holds the token in memory only. Apple says not to store it: a restored phone
/// or a new system gets another, and iOS hands over the right one at each launch.
@MainActor public final class AlertTokenKeeper {
  /// For a Dart side that attaches after it arrived.
  public private(set) var current: AlertToken?
  /// Told of each change after it attaches; read `current` first.
  public weak var receiver: AlertTokenReceiving?

  private let environment: AlertEnvironment?

  public init(environment: AlertEnvironment?) { self.environment = environment }

  /// Any length: Apple says not to count on one.
  public func registered(_ token: Data) {
    guard !token.isEmpty else { return }
    let new = AlertToken(token: token.map { String(format: "%02x", $0) }.joined(), environment: environment)
    guard new != current else { return }
    current = new
    receiver?.alertTokenChanged(new)
  }

  /// Ask iOS again when the app comes to the front with no token: the attempt
  /// at launch failed, usually for want of a network.
  public var shouldAskAgain: Bool { current == nil }
}
