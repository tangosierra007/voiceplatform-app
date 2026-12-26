import Foundation

/// A VoIP push, as the contract's PushMessage: `type`, `pushId` and `sentAt`,
/// nothing personal (APP5). Only a call and its cancelling may come on the VoIP
/// channel; anything else still has to be reported to CallKit, so it parses to
/// `notACall` rather than to nothing.
public enum PushCallPayload: Equatable, Sendable {
  /// `pushId` is nil when the payload has none: it still rings, it just can't
  /// be recognised as a repeat.
  case incomingCall(pushId: String?, sentAt: String?)
  /// The caller hung up. It carries the `pushId` of the call's own push; without
  /// one it says nothing, and is `notACall`.
  case callCancelled(pushId: String)
  case notACall

  /// The INVITE's header with the `pushId` of the push that was sent for it. The
  /// platform sets it only for the device it woke. No header means nobody said,
  /// not that there was no push: the edge doesn't wait long for the id. Then
  /// INVITEs and pushes are matched by their order.
  public static let inviteHeader = "X-VP-Push-Id"

  /// `payload` is PushKit's `dictionaryPayload`; our keys sit beside `aps`.
  public static func parse(_ payload: [AnyHashable: Any]) -> PushCallPayload {
    let pushId = text(payload["pushId"])
    switch payload["type"] as? String {
    case "incoming_call": return .incomingCall(pushId: pushId, sentAt: text(payload["sentAt"]))
    case "call_cancelled": return pushId.map { .callCancelled(pushId: $0) } ?? .notACall
    default: return .notACall
    }
  }

  static func text(_ value: Any?) -> String? {
    guard let s = (value as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
    return s
  }
}
