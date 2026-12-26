import Foundation

/// The Core's settings for what a held caller hears from this phone.
@MainActor public protocol EngineHoldSettings: AnyObject {
  /// Played to the other end while we hold it. liblinphone fills this in itself,
  /// with a sample track of its own.
  var holdMusicFile: String? { get set }
  /// Sent in place of the microphone.
  var playFile: String? { get set }
}

/// The platform plays the hold music, so this phone sends none. A hold is still
/// a re-INVITE with `a=sendonly` (liblinphone's own, RFC 3264 8.4), which is what
/// tells the platform; with no file there is nothing for the phone to send on it.
public enum EngineHold {
  /// After the Core has started: it puts its sample back whenever it reads its
  /// config. False when a file is still set.
  @MainActor public static func silence(_ core: any EngineHoldSettings) -> Bool {
    core.holdMusicFile = nil
    core.playFile = nil
    return (core.holdMusicFile ?? "").isEmpty && (core.playFile ?? "").isEmpty
  }
}

/// What the app is told when something fails that it was already told had begun.
public enum EngineCommand: String, Sendable { case hold, resume, transfer, merge }

/// One call's hold: what the user wants, and what liblinphone has been asked for
/// and the far end hasn't answered yet. liblinphone takes one change at a time.
/// Asked to resume before a hold is answered it says no, and then does it all the
/// same as soon as it can (MediaSession::resume). So it is only ever asked in a
/// state in which it can say yes at once.
public struct EngineHoldPlan: Equatable, Sendable {
  public enum Next: Equatable, Sendable {
    /// Something is still on its way.
    case wait
    case nothing
    case pause
    case resume
    /// The far end said no to a hold, or to a resume. `stillWanted`: the user
    /// hasn't changed their mind meanwhile.
    case refused(hold: Bool, stillWanted: Bool)
  }

  /// On hold or not, until it is so.
  public private(set) var wanted: Bool?
  private var asked: Bool?

  public init() {}

  public var isIdle: Bool { wanted == nil && asked == nil }

  /// liblinphone has been asked, and the far end hasn't answered.
  public var isAsked: Bool { asked != nil }

  public mutating func want(_ held: Bool) { wanted = held }

  /// liblinphone is about to be asked.
  public mutating func ask(_ held: Bool) { asked = held }

  public mutating func next(in state: LpCallState) -> Next {
    guard let held = Self.isHeld(state) else { return .wait }
    if let asked {
      self.asked = nil
      if asked != held {
        let stillWanted = wanted == asked
        wanted = nil
        return .refused(hold: asked, stillWanted: stillWanted)
      }
    }
    guard let wanted, wanted != held else {
      self.wanted = nil
      return .nothing
    }
    return wanted ? .pause : .resume
  }

  /// Nil while an offer is on its way or being answered.
  private static func isHeld(_ state: LpCallState) -> Bool? {
    switch state {
    case .paused: return true
    case .streamsRunning, .pausedByRemote: return false
    default: return nil
    }
  }

  /// An offer is on its way, or the call has only just been answered: liblinphone
  /// can't hold, transfer or merge this call, or give its sound to another.
  static func isBusy(_ state: LpCallState) -> Bool {
    switch state {
    case .connected, .pausing, .resuming, .updating, .updatedByRemote: return true
    default: return false
    }
  }
}
