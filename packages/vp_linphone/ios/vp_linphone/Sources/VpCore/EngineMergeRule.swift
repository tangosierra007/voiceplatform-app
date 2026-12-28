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

  /// Not known counts as the same: a merge too few, never a call lost. So does one
  /// with a "%", as liblinphone reads %41 and A alike there (uri_strcmp).
  fileprivate func hasContact(of other: EngineMergeParty) -> Bool {
    guard let contact, let theirs = other.contact else { return true }
    return contact.lowercased() == theirs.lowercased() || contact.contains("%") || theirs.contains("%")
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

  /// A call on the engine as a merge sees it. `id` is the engine's own.
  public struct Leg: Sendable {
    public var id: String
    public var party: EngineMergeParty
    public var inConference: Bool
    public var ended: Bool

    public init(id: String, party: EngineMergeParty, inConference: Bool = false, ended: Bool = false) {
      self.id = id
      self.party = party
      self.inConference = inConference
      self.ended = ended
    }
  }

  public struct Plan: Equatable, Sendable {
    /// The second of the two calls goes in before the first.
    public var reversed: Bool
    /// Nil when the merge may go ahead.
    public var refusal: String?
    /// For the call log: which call is added to which, and yes or no for each
    /// comparison. Never a number, a name, an address or a Contact. A Contact that
    /// isn't known, or has a "%", counts as the same.
    public var log: String
  }

  /// What a merge of `a` and `b` does, with `all` the calls there are, those two
  /// included.
  public static func plan(_ a: Leg, _ b: Leg, all: [Leg]) -> Plan {
    let joining = a.inConference || b.inConference
    // A call that is in the conference already goes first, and the other joins it.
    let reversed = joining ? b.inConference : isReversed(a.party, b.party)
    let (first, new) = reversed ? (b, a) : (a, b)
    if new.inConference { return Plan(reversed: reversed, refusal: nil, log: "both are in it already") }
    let members = joining ? all.filter { $0.inConference && !$0.ended } : [first]
    let compared = members.map {
      "to \(named($0)): same address \(yesNo($0.party.hasAddress(of: new.party))), "
        + "same Contact \(yesNo($0.party.hasContact(of: new.party)))"
    }
    return Plan(
      reversed: reversed, refusal: refusal(of: new.party, joining: members.map(\.party)),
      log: "adding \(named(new)) \(compared.joined(separator: "; "))")
  }

  private static func named(_ leg: Leg) -> String { "\(leg.id) (hidden \(yesNo(leg.party.isHidden)))" }

  private static func yesNo(_ value: Bool) -> String { value ? "yes" : "no" }

  /// The rule's own refusal in `error`; nil for any other.
  public static func reason(_ error: any Error) -> String? {
    guard case .invalidState(let why)? = error as? VpEngineError, [sameNumber, hiddenNumber].contains(why) else {
      return nil
    }
    return why
  }
}
