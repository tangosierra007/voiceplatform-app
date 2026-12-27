import Foundation

/// The keypad tones of one call (RFC 4733), one after the other.
///
/// liblinphone 5.5.49 loses tones, and says nothing:
/// - `sendDtmfs` refuses a key pressed within 200 ms of the last one
///   (MediaSession::sendDtmfs).
/// - Its timer makes up for lost time (belle_sip_main_loop_iterate). After a late
///   main thread the next tone comes while one is still going out, and is thrown
///   away (sender_send_dtmf in msrtp.c). After a late audio thread it replaces one
///   that hasn't begun.
/// - A re-INVITE from the far end cancels what is left (MediaSessionPrivate::
///   setState).
///
/// So it gets one tone at a time, and the next only when the audio thread has sent
/// the last one, by the stream's own packet counter. A counter that stands still
/// holds up the rest for `longest` only.
@MainActor final class EngineTones {
  enum Line {
    /// The sound runs.
    case open
    /// Just answered, or an offer is on its way: in a moment.
    case notYet
    /// On hold, being transferred, or over.
    case closed
  }

  /// A tone is 100 ms. Never sooner, whatever the counter says.
  static let shortest: TimeInterval = 0.16
  /// The silence that tells two equal keys apart. It also covers a packet of sound
  /// that went out just before the tone and was counted for it.
  static let gap: TimeInterval = 0.06
  static let look: TimeInterval = 0.04
  /// The sound isn't running, or its thread is stuck. The next key may replace this
  /// one then, but the user isn't left with a keypad that does nothing.
  static let longest: TimeInterval = 2
  /// Four packets, and the last one three times (send_dtmf in msrtp.c). Nothing
  /// else is sent meanwhile.
  static let packets: UInt64 = 7

  private let scheduler: any VpScheduling
  private let line: () -> Line
  private let send: (Character) throws -> Void
  private let sent: () -> UInt64?
  private let out: (Int) -> Void
  private let unconfirmed: () -> Void
  private let dropped: (Int) -> Void
  private var waiting: [Character] = []
  private var confirmed = 0
  private var cancel: (() -> Void)?

  /// `sent`: the RTP packets this call's stream has sent. `out`: how many tones went
  /// out, once there are no more. `unconfirmed`: a tone that may not have gone out.
  /// `dropped`: how many never will. None says which, as they can be a PIN.
  init(
    scheduler: any VpScheduling, line: @escaping () -> Line, send: @escaping (Character) throws -> Void,
    sent: @escaping () -> UInt64?, out: @escaping (Int) -> Void, unconfirmed: @escaping () -> Void,
    dropped: @escaping (Int) -> Void
  ) {
    self.scheduler = scheduler
    self.line = line
    self.send = send
    self.sent = sent
    self.out = out
    self.unconfirmed = unconfirmed
    self.dropped = dropped
  }

  func add(_ digits: String) {
    waiting += digits
    if cancel == nil { after(0) { $0.next() } }
  }

  /// The call is over.
  func stop() {
    cancel?()
    cancel = nil
    report()
    if !waiting.isEmpty { dropped(waiting.count) }
    waiting = []
  }

  private func report() {
    if confirmed > 0 { out(confirmed) }
    confirmed = 0
  }

  private func after(_ seconds: TimeInterval, _ step: @escaping @MainActor (EngineTones) -> Void) {
    cancel = scheduler.after(seconds) { [weak self] in
      guard let self else { return }
      self.cancel = nil
      step(self)
    }
  }

  private func next() {
    if waiting.isEmpty { return report() }
    switch line() {
    case .closed: stop()
    case .notYet: after(Self.look) { $0.next() }
    case .open:
      do { try send(waiting[0]) } catch { return stop() }
      // Only now: a late audio thread first sends the sound that had piled up, with
      // its lock held, and `send` waits for that. Seven of those are no tone.
      let before = sent()
      waiting.removeFirst()
      after(Self.shortest) { $0.finish(since: before, waited: Self.shortest) }
    }
  }

  /// `waited` counts only what this has waited for: a late main thread uses up none.
  private func finish(since before: UInt64?, waited: TimeInterval) {
    let passed = passed(since: before)
    if let passed, passed < Self.packets, waited < Self.longest {
      return after(Self.look) { $0.finish(since: before, waited: waited + Self.look) }
    }
    if let passed, passed >= Self.packets { confirmed += 1 } else { unconfirmed() }
    after(Self.gap) { $0.next() }
  }

  /// Nil when it can't be known. A counter that went back is a new stream's: the tone
  /// went with the old one.
  private func passed(since before: UInt64?) -> UInt64? {
    guard line() != .closed, let before, let now = sent(), now >= before else { return nil }
    return now - before
  }
}
