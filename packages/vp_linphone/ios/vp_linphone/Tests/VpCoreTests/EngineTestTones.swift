import Foundation

@testable import VpCore

/// liblinphone 5.5.49 and its keypad tones, as its source has them. Two clocks
/// matter: the main thread's (`EngineTestClock`) and the audio thread's, which
/// goes on when the main thread is late, and can be late itself.
@MainActor final class EngineTestTones {
  static let tick: TimeInterval = 0.02
  /// What a tone puts on the wire: four packets, and the last one three times
  /// (send_dtmf in msrtp.c, 100 ms in steps of 20).
  static let steps = 5

  private let clock: EngineTestClock
  private var ticksDone = 0
  private let started: Date
  private var stalls: [(from: Date, to: Date)] = []
  private var asked: Character?
  private var left = 0
  private var packets: UInt64 = 1000
  private(set) var dropped = 0
  private var heardSoFar = ""
  /// The audio thread is at work, with the filter's lock: the next `send` waits until
  /// it has sent this much sound that had piled up.
  var pileBeforeSend: UInt64 = 0
  /// The user's Mute: only tones are sent.
  var muted = false

  init(_ clock: EngineTestClock) {
    self.clock = clock
    started = clock.now
  }

  /// The far end's.
  var heard: String {
    run()
    return heardSoFar
  }
  /// The stream's counter.
  var sent: UInt64 {
    run()
    return packets
  }
  /// The stream is replaced by a new one: its counter starts again, and a tone
  /// in the old one is gone.
  func replaceStream() {
    run()
    (packets, asked, left) = (0, nil, 0)
  }

  /// The audio thread does nothing for so long, and then all it has missed.
  func audioIsLate(by seconds: TimeInterval) { stalls.append((clock.now, clock.now.addingTimeInterval(seconds))) }

  /// _sender_process.
  private func run() {
    if let stall = stalls.last, clock.now >= stall.from, clock.now < stall.to { return }
    let due = Int((clock.now.timeIntervalSince(started) + 1e-6) / Self.tick)
    while ticksDone < due {
      ticksDone += 1
      if asked != nil, left == 0 { left = Self.steps }
      guard left > 0, let tone = asked else {
        if !muted { packets += 1 }
        continue
      }
      left -= 1
      packets += left == 0 ? 3 : 1
      if left == 0 {
        heardSoFar.append(tone)
        asked = nil
      }
    }
  }

  /// sender_send_dtmf: refused while one goes out, and nobody is told; one that
  /// hasn't begun is replaced.
  func send(_ tone: Character) {
    run()
    (packets, pileBeforeSend) = (packets + pileBeforeSend, 0)
    if left > 0 || asked != nil { dropped += 1 }
    if left == 0 { asked = tone }
  }

  // MARK: MediaSession::sendDtmfs, which the engine used until 23 December

  private var sequence = ""

  func sendSequence(_ tones: String) throws {
    if !sequence.isEmpty { throw EngineRefused() }  // -2
    sequence = tones
    timer(at: clock.now.addingTimeInterval(0.2))
  }

  /// The timer makes up for lost time (belle_sip_main_loop_iterate).
  private func timer(at due: Date) {
    // The Core looks every 20 ms.
    _ = clock.after(max(0.02, due.timeIntervalSince(clock.now))) { [weak self] in
      guard let self, !self.sequence.isEmpty else { return }
      self.send(self.sequence.removeFirst())
      if !self.sequence.isEmpty { self.timer(at: due.addingTimeInterval(0.2)) }
    }
  }
}
