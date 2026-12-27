import Foundation

/// Finds lost audio in a call from liblinphone's packet counts, for the call
/// log. The engine asks every 50 ms, so a time is good to about that.
///
/// It sees what leaves and reaches the phone. liblinphone doesn't say when the
/// first sound is played: its own "AudioUnit ... discontinuity" warnings are the
/// nearest thing, and are in the same log.
public struct EngineAudioWatch {
  /// Less than this can be the network, or a late timer.
  public static let shortest: TimeInterval = 0.1
  /// Lines for each call, so a bad network doesn't fill the log.
  public static let maxGaps = 20
  /// dBm0. Below it there is only noise.
  public static let sound = -60.0
  /// Opus, G.722 and G.711 as this app and the platform send them.
  private static let packet: TimeInterval = 0.02

  private struct Side {
    let name: String
    let first: String
    var count: UInt64 = 0
    var changed: TimeInterval?

    /// The audio missing since the count last moved. Packets that came together
    /// after a late timer are not lost.
    mutating func missing(_ now: TimeInterval, _ new: UInt64) -> TimeInterval {
      guard new != count else { return 0 }
      defer {
        count = new
        changed = now
      }
      guard let changed, new > count else { return 0 }
      return now - changed - Double(new - count) * EngineAudioWatch.packet
    }
  }

  private var call: String?
  private var started: TimeInterval = 0
  private var heard = false
  private var gaps = 0
  private var sides: [Side] = []

  public init() {}

  /// `call`: the one with its stream running, nil when there is none (no call,
  /// or it is on hold). Returns lines for the log.
  public mutating func tick(
    now: TimeInterval, call: String?, sent: UInt64 = 0, received: UInt64 = 0, playLevel: Double = -.infinity
  ) -> [String] {
    guard let call else {
      self.call = nil
      return []
    }
    var lines: [String] = []
    if call != self.call {
      self.call = call
      started = now
      heard = false
      gaps = 0
      // After a hold the counts go on from where they were.
      sides = [
        Side(name: "to the network", first: "sent", count: sent),
        Side(name: "from the network", first: "received", count: received),
      ]
      lines.append("audio stream running")
    }
    let after = "\(EngineAudioWords.milliseconds(now - started)) ms after the stream"
    for (i, new) in [sent, received].enumerated() {
      let isFirst = sides[i].changed == nil && new != sides[i].count
      let missing = sides[i].missing(now, new)
      if isFirst { lines.append("first audio packet \(sides[i].first), \(after)") }
      guard missing >= Self.shortest, gaps < Self.maxGaps else { continue }
      gaps += 1
      lines.append("audio gap \(sides[i].name), about \(EngineAudioWords.milliseconds(missing)) ms")
      if gaps == Self.maxGaps { lines.append("no more audio gaps are logged for this call") }
    }
    if !heard, playLevel > Self.sound {
      heard = true
      lines.append("first sound in the received audio, \(after)")
    }
    return lines
  }
}
