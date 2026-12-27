import Foundation

/// The far end of a call as liblinphone's conference compares it.
public struct EngineMergeParty: Equatable, Sendable {
  /// The remote address: From of a call in, To of a call out.
  public var user: String?
  public var host: String?
  public var port: Int
  public var displayName: String?
  /// `user@host:port` of the far end's Contact; nil when it isn't known.
  public var contact: String?

  public init(user: String?, host: String?, port: Int = 0, displayName: String? = nil, contact: String? = nil) {
    self.user = user
    self.host = host
    self.port = port
    self.displayName = displayName
    self.contact = contact
  }

  /// Conference::isAnonymousParticipant, word for word: a display name counts too.
  var isHidden: Bool {
    displayName?.contains("Anonymous") == true || user?.contains("anonymous") == true
      || host?.contains("anonymous") == true
  }

  fileprivate func hasAddress(of other: EngineMergeParty) -> Bool {
    (user ?? "").lowercased() == (other.user ?? "").lowercased()
      && (host ?? "").lowercased() == (other.host ?? "").lowercased() && port == other.port
  }

  /// Not known counts as the same: a merge too few, never a call lost.
  fileprivate func hasContact(of other: EngineMergeParty) -> Bool {
    guard let contact, let theirs = other.contact else { return true }
    return contact.lowercased() == theirs.lowercased()
  }
}

/// Which calls liblinphone 5.5.49 can mix without ending one of them. The same as
/// MergeRule.kt.
///
/// Its conference takes a call with the address and the Contact of one that is in
/// it already for the same phone calling again, and ends the first
/// (ServerConference::addParticipant). While the platform gives every call to this
/// phone the same Contact, two callers from one main number are enough. For a
/// hidden caller it compares the Contact alone (Conference::findParticipantDevice),
/// so that one would end any other call.
///
/// With a Contact of its own, the second call is one more device of the same
/// participant, and both stay.
public enum EngineMergeRule {
  /// The message of the `invalid_state` error, and the reason sent with a failed
  /// merge. The app puts them in words.
  public static let sameNumber = "merge_same_number"
  public static let hiddenNumber = "merge_hidden_number"

  /// Why `new` can't join `members`; nil when it can.
  public static func refusal(of new: EngineMergeParty, joining members: [EngineMergeParty]) -> String? {
    guard members.contains(where: { (new.isHidden || $0.hasAddress(of: new)) && $0.hasContact(of: new) }) else {
      return nil
    }
    return new.isHidden ? hiddenNumber : sameNumber
  }

  /// For a new conference: whether `b` has to go in before `a`. Only the call that
  /// is added is asked whether it is hidden, so a hidden one goes in first.
  public static func isReversed(_ a: EngineMergeParty, _ b: EngineMergeParty) -> Bool { b.isHidden && !a.isHidden }

  /// The rule's own refusal in `error`; nil for any other.
  public static func reason(_ error: any Error) -> String? {
    guard case .invalidState(let why)? = error as? VpEngineError, [sameNumber, hiddenNumber].contains(why) else {
      return nil
    }
    return why
  }
}
