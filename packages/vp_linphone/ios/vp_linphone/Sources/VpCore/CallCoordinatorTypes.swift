import Foundation

// CallKit as CallCoordinator sees it. No CallKit type here, so the coordinator
// runs in tests on Linux; CallKitProvider translates.

public enum CallKitHandle: Equatable, Sendable {
  /// iOS formats it and matches it to the phone's contacts.
  case phone(String)
  /// Words, never a number: "Private", "Incoming call".
  case text(String)

  public var value: String {
    switch self {
    case .phone(let v), .text(let v): return v
    }
  }
}

/// What the system's call screen shows for a call.
public struct CallKitDisplay: Equatable, Sendable {
  public let handle: CallKitHandle
  public let name: String?

  public init(handle: CallKitHandle, name: String?) {
    self.handle = handle
    self.name = name
  }

  /// The push says nothing about the caller (APP5), so nor does this. The words
  /// are the handle, not the name: a CXCallUpdate may not be able to clear a
  /// name again, and many callers have only a number.
  public static let waiting = CallKitDisplay(handle: .text("Incoming call"), name: nil)
  static let privateCaller = CallKitDisplay(handle: .text("Private"), name: "Private")

  /// `isEmergency` keeps an emergency number out of CallKit even as a caller:
  /// iOS would offer to ring it back through us.
  static func of(_ caller: VpCallerDisplay, isEmergency: (String) -> Bool) -> CallKitDisplay {
    let number = caller.number.trimmingCharacters(in: .whitespacesAndNewlines)
    if number.isEmpty || hidden.contains(number.lowercased()) {
      // The line called can be shown; the caller still can't.
      return caller.line == nil ? .privateCaller : CallKitDisplay(handle: .text("Private"), name: caller.name)
    }
    let name = realName(caller.name)
    if isEmergency(number) { return CallKitDisplay(handle: .text(name ?? "Unknown number"), name: name) }
    let dialable = number.unicodeScalars.allSatisfy { "0123456789+*#".unicodeScalars.contains($0) }
    return CallKitDisplay(handle: dialable ? .phone(number) : .text(number), name: name)
  }

  /// The app's own rule (networkName in call_widgets.dart): a name that is
  /// only a number, or only says the number is hidden, is no name.
  private static func realName(_ raw: String?) -> String? {
    guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
      name.contains(where: \.isLetter), !hidden.contains(name.lowercased())
    else { return nil }
    return name
  }

  private static let hidden: Set<String> = [
    "anonymous", "unknown", "unavailable", "private", "withheld", "restricted",
  ]
}

/// Mirrors CXCallEndedReason.
public enum CallKitEndReason: Equatable, Sendable {
  case failed, remoteEnded, unanswered, answeredElsewhere, declinedElsewhere

  /// CallKit has no "ended here" reason; a call ended in our own screen is
  /// just over (remoteEnded), and one declined there was declined, but not in
  /// CallKit (declinedElsewhere).
  static func of(_ reason: VpEndReason, outgoing: Bool) -> CallKitEndReason {
    switch reason {
    case .local, .remote, .busy: return .remoteEnded
    case .declined, .toVoicemail: return outgoing ? .remoteEnded : .declinedElsewhere
    case .noAnswer: return .unanswered
    case .answeredElsewhere: return .answeredElsewhere
    case .networkLost, .failed: return .failed
    }
  }
}

/// Why iOS refused an incoming call: the code of CXErrorCodeIncomingCallError as
/// it came, so that one Apple adds later isn't taken for another.
public struct CallKitRefusal: RawRepresentable, Equatable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }

  /// Also for an error that isn't CallKit's own.
  public static let unknown = CallKitRefusal(rawValue: 0)
  /// The call is on screen already.
  public static let alreadyExists = CallKitRefusal(rawValue: 2)
  /// filteredByDoNotDisturb.
  public static let focus = CallKitRefusal(rawValue: 3)
  /// filteredByBlockList: the user has blocked this caller.
  public static let blocked = CallKitRefusal(rawValue: 4)
}

/// Which UUID a push with nothing new to show is reported under, while a call of
/// ours is in CallKit. The one switch if a real iPhone shows that Apple doesn't
/// count a refused report (tool/ios/push_proof.py).
public enum PushRepeatReport: String, CaseIterable, Sendable {
  /// The call's own. CallKit refuses it with `alreadyExists`, and nothing shows.
  case callsOwn = "own"
  /// A new one, ended at once, while calls only ring. During a call its own:
  /// Apple asks for no report then, and a new one would show over it.
  case freshWhileRinging = "fresh"
  /// A new one, ended at once, always.
  case alwaysFresh = "always-fresh"
}

/// Something the app asks CallKit to do. CallKit then performs it, which comes
/// back through the coordinator's `perform...` methods.
public enum CallKitRequest: Equatable, Sendable {
  case start(UUID, CallKitHandle)
  case answer(UUID)
  case hold(UUID, Bool)
  case mute(UUID, Bool)
  /// Nil: on its own again.
  case group(UUID, with: UUID?)
}

@MainActor public protocol CallKitPresenting: AnyObject {
  /// reportNewIncomingCall. `done` always comes, once: nil when iOS took the
  /// call, or why it didn't.
  func reportIncoming(_ call: UUID, _ display: CallKitDisplay, _ done: @escaping @MainActor (CallKitRefusal?) -> Void)
  func update(_ call: UUID, _ display: CallKitDisplay)
  func reportEnded(_ call: UUID, _ reason: CallKitEndReason)
  func reportOutgoingConnecting(_ call: UUID)
  func reportOutgoingConnected(_ call: UUID)
  /// `done` says whether CallKit accepted the request.
  func request(_ request: CallKitRequest, _ done: @escaping @MainActor (Bool) -> Void)
  /// Ask iOS for time to run while an INVITE is still expected.
  func keepAwake(_ on: Bool)
}

/// The engine's 3-way merge, when it has one. Without it CallKit doesn't offer
/// "merge calls".
@MainActor public protocol VpCallMerging: AnyObject {
  func merge(callIdA: String, callIdB: String) throws
  /// CallKit asked for that merge, and it was refused. Its own screen can't say
  /// why, so the app does.
  func systemMergeRefused(callId: String, _ error: any Error)
}

extension VpCallMerging {
  public func systemMergeRefused(callId: String, _ error: any Error) {}
}

/// What came of a call asked for by the phone's Recents, Siri or a car.
public enum SystemCallOutcome: Equatable, Sendable {
  case placed(callId: String)
  /// Not ours to place: hand this number to the phone's own dialler.
  case useDialler(emergencyNumber: String)
  case notANumber
  case failed(VpEngineError)
}
