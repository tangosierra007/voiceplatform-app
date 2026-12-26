import Foundation

/// The contract's PushMessage types that come as ordinary notifications.
/// Calls come through PushKit and are never one of these (IOS-8).
public enum AlertType: String, Sendable, CaseIterable {
  case voicemail
  case message
  case signedOut = "signed_out"
  case config
}

/// One ordinary notification: what to fetch, never what it is about (APP5).
public struct AlertNotice: Equatable, Sendable {
  public let type: AlertType
  public let pushId: String
  public let sentAt: String?
  /// `signed_out` only: the device that was signed out, as a bare lower-case
  /// UUID. Nil from a platform that doesn't send it.
  public let deviceId: String?

  public init(type: AlertType, pushId: String, sentAt: String? = nil, deviceId: String? = nil) {
    self.type = type
    self.pushId = pushId
    self.sentAt = sentAt
    self.deviceId = deviceId
  }

  /// `userInfo`: our keys sit beside `aps`. Nil when it isn't one of ours, a
  /// type this version doesn't know included.
  public init?(userInfo: [AnyHashable: Any]) {
    guard let type = Self.text(userInfo["type"]).flatMap(AlertType.init(rawValue:)),
      let id = Self.text(userInfo["pushId"])
    else { return nil }
    self.init(
      type: type, pushId: id, sentAt: Self.text(userInfo["sentAt"]),
      deviceId: type == .signedOut ? Self.text(userInfo["deviceId"])?.lowercased() : nil)
  }

  private static func text(_ value: Any?) -> String? {
    guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
    return s
  }
}

/// Where a tapped notification leads. `signed_out` has none: the app finds out
/// from the server and shows AppSignedOut by itself.
public enum AlertDestination: String, Equatable, Sendable {
  case voicemail
  case messages
}

/// Who gets the notices: the plugin, which forwards them to the engine and Dart.
@MainActor public protocol AlertReceiving: AnyObject {
  /// The signed-in account's instance (`urn:uuid:<device id>`). Nil when there
  /// is none, or it can't be read yet.
  var signedInInstance: String? { get }

  /// Fetch again; for `signed_out`, stop the engine and forget the account
  /// first. The same `pushId` can come more than once: drop the repeats.
  func alertArrived(_ notice: AlertNotice)

  /// The user tapped one. Always after its `alertArrived`, once per notice.
  func alertOpened(_ destination: AlertDestination)
}
