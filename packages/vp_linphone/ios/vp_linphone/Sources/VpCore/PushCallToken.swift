import Foundation

/// Where the VoIP token goes: the plugin forwards it to Dart for the SIP
/// contact's pn-prid and `PUT /devices/me/push-token`. Never log it.
@MainActor public protocol PushCallTokenReceiving: AnyObject {
  /// Lower-case hex; nil when iOS withdrew the token.
  func voipTokenChanged(_ token: String?)
}

/// The PushKit token for calls. The ordinary APNs token, for voicemail and the
/// rest, is not this one and doesn't come through here.
@MainActor public final class PushCallToken {
  /// The token now, for a Dart side that attaches after it arrived.
  public private(set) var current: String?

  /// Told of every change after it attaches; read `current` first.
  public weak var receiver: PushCallTokenReceiving?

  public init() {}

  public func update(_ token: Data) {
    set(token.isEmpty ? nil : Self.hex(token))
  }

  public func invalidate() { set(nil) }

  /// iOS hands the same token over at every launch: only a change is told.
  private func set(_ token: String?) {
    guard token != current else { return }
    current = token
    receiver?.voipTokenChanged(token)
  }

  static func hex(_ data: Data) -> String {
    let digits = Array("0123456789abcdef")
    var out = ""
    for byte in data {
      out.append(digits[Int(byte >> 4)])
      out.append(digits[Int(byte & 0x0f)])
    }
    return out
  }
}
