import Foundation

/// What `EngineEarlyClose` needs from the engine.
@MainActor public protocol EngineEarlyCloseHost: AnyObject {
  /// CallKit has given us the session and not taken it back.
  var isAudioActive: Bool { get }
  /// Something else has the sound: an alarm, or a mobile call that comes in.
  var isAudioInterrupted: Bool { get }
  var hasLiveCall: Bool { get }
  func tellLiblinphone(audioActive: Bool)
  /// Of the call you should be hearing: nil when there is none, or it's on hold,
  /// or an offer is on its way.
  var packetsSent: (call: String, count: UInt64)? { get }
  func log(_ message: String, level: String)
}

/// A faster first sound for a call answered with "Hold & Accept" (IOS-70).
///
/// iOS closes the held call's audio session a moment after the answer and opens it
/// again for the new call. liblinphone would start its sound unit in the old one,
/// and then have to make and start it a second time. Told early that the session is
/// closed, it makes the unit and doesn't start it (check_audio_unit_is_up in
/// msiounit.mm) until iOS opens the session.
///
/// So liblinphone hears something that isn't so yet. It then ignores iOS's own word
/// that the session has closed, and doesn't mark the unit as one to replace, as it
/// otherwise would (au_audio_session_activated). A quick change is measured, and
/// that unit works. Everything else goes back to the old way:
/// - iOS doesn't close the session: liblinphone hears that it's open, and starts.
/// - iOS opens it late (a mobile call, a call that has ended meanwhile): the unit is
///   replaced, without waiting to see whether it works.
/// - No packets go out: the unit is replaced. liblinphone's own check for a silent
///   unit takes 3 to 6 seconds.
@MainActor public final class EngineEarlyClose {
  /// iOS took 35 to 90 ms, counted from the early word.
  public static let closeWait: TimeInterval = 0.3
  /// From the early word until iOS opens the session: normally under 0.3 s.
  public static let quickly: TimeInterval = 1
  /// The first packet went out 0.16 to 0.28 s after iOS opened the session.
  public static let soundWait: TimeInterval = 0.6
  /// Fewer can be there without any sound unit: 50 go out in a second of sound.
  static let enough: UInt64 = 3
  /// Apple doesn't promise to say when an interruption is over.
  static let interruptionWait: TimeInterval = 10

  private weak var host: (any EngineEarlyCloseHost)?
  private let scheduler: any VpScheduling
  private let clock: () -> Date
  /// Said, and iOS hasn't done it yet.
  private var isEarly = false
  /// The unit is from before iOS closed the session, and hasn't been heard since.
  private var isUnproven = false
  private var saidAt = Date.distantPast
  private var cancel: (() -> Void)?

  public init(
    host: any EngineEarlyCloseHost, scheduler: any VpScheduling, clock: @escaping () -> Date = { Date() }
  ) {
    self.host = host
    self.scheduler = scheduler
    self.clock = clock
  }

  /// Just before liblinphone answers.
  public func say() {
    guard let host, host.isAudioActive, !isEarly else { return }
    (isEarly, isUnproven, saidAt) = (true, true, clock())
    host.log("early close: liblinphone hears that the audio session is closed", level: "ENGINE")
    host.tellLiblinphone(audioActive: false)
    // Posted first, so the time doesn't run while the main thread still answers.
    wait(0) { $0.wait(Self.closeWait) { $0.takeBack(waited: 0) } }
  }

  /// iOS has closed the session, and liblinphone has heard.
  public func closed() {
    stopWaiting()
    // It thought the session was open, so it replaces the unit by itself.
    if !isEarly { isUnproven = false }
    isEarly = false
  }

  /// iOS has opened it, and liblinphone has heard.
  public func opened() {
    stopWaiting()
    isEarly = false
    guard isUnproven else { return }
    let took = clock().timeIntervalSince(saidAt)
    if (0..<Self.quickly).contains(took) { return checkSound() }
    replaceUnit("early close: iOS opened the audio session late, the sound unit is made again", level: "ENGINE")
  }

  /// The last call has ended, and the sound unit went with it. What was said early
  /// is still taken back, for a call that comes while iOS keeps the session.
  public func callsEnded() { isUnproven = false }

  /// The Core is gone, and its sound unit with it.
  public func forget() {
    stopWaiting()
    (isEarly, isUnproven) = (false, false)
  }

  private func takeBack(waited: TimeInterval) {
    guard isEarly, let host, host.isAudioActive else { return }
    // A unit can't start now, and liblinphone wouldn't try again.
    if host.isAudioInterrupted, waited < Self.interruptionWait {
      return wait(Self.closeWait) { $0.takeBack(waited: waited + Self.closeWait) }
    }
    isEarly = false
    host.log("early close: iOS didn't close the audio session, liblinphone hears that it's open", level: "ERROR")
    host.tellLiblinphone(audioActive: true)
    checkSound()
  }

  private func checkSound() { look(since: host?.packetsSent) }

  /// Until sound has gone out, on whichever call has it: one put on hold or
  /// offered a change in this moment is looked at again. Ends with the session or
  /// the last call.
  private func look(since before: (call: String, count: UInt64)?) {
    wait(Self.soundWait) { me in
      guard let host = me.host, host.isAudioActive, host.hasLiveCall else { return }
      guard let now = host.packetsSent, !host.isAudioInterrupted else { return me.look(since: host.packetsSent) }
      // Another call or a new stream: its packets may be from before.
      guard let before, before.call == now.call, before.count <= now.count else { return me.look(since: now) }
      if now.count - before.count < Self.enough {
        return me.replaceUnit(
          "early close: no sound has gone out since the audio session opened, the sound unit is made again", level: "ERROR")
      }
      me.isUnproven = false
    }
  }

  /// Told "open" a second time, liblinphone makes a new unit and starts it.
  private func replaceUnit(_ why: String, level: String) {
    isUnproven = false
    host?.log(why, level: level)
    host?.tellLiblinphone(audioActive: true)
  }

  private func wait(_ seconds: TimeInterval, _ then: @escaping @MainActor (EngineEarlyClose) -> Void) {
    stopWaiting()
    cancel = scheduler.after(seconds) { [weak self] in
      self?.cancel = nil
      if let self { then(self) }
    }
  }

  private func stopWaiting() {
    cancel?()
    cancel = nil
  }
}
