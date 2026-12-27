import Foundation

/// How a route is taken, and in what order.
///
/// The sound unit runs on through a move (msiounit.mm only calls the session),
/// but each change to the session stops the sound for about a quarter of a
/// second on an iPhone. So a move asks for as few as it can.
public enum EngineAudioMoves {
  public enum Step: Equatable, Sendable {
    case speakerOn, speakerOff
    /// Tells liblinphone its device. It then sets the session from it itself: the
    /// speaker override, unless the sound is there already, or the preferred
    /// microphone, always.
    case engine
    /// The microphone for the route, unless it is the preferred one already.
    case input
  }

  /// `from` is where the sound is now. Without the session (`active` false) only
  /// liblinphone hears of it.
  ///
  /// Between the phone's own speaker and earpiece the session goes first. With
  /// liblinphone first, going to the earpiece sets a microphone while the sound
  /// is still on the speaker. liblinphone may take that for the system moving to
  /// the speaker, and follow it back (onAudioRouteChange in msiounit.mm).
  ///
  /// To a headset or a car liblinphone goes first: with the override off first,
  /// the sound would stop at the earpiece on its way.
  public static func steps(from: VpAudioRoute, to: VpAudioRoute, active: Bool) -> [Step] {
    guard active else { return [.engine] }
    if to == .speaker { return [.speakerOn, .engine] }
    let builtIn: [VpAudioRoute] = [.earpiece, .speaker]
    if builtIn.contains(from) && to == .earpiece { return [.speakerOff, .engine, .input] }
    return [.engine, .speakerOff, .input]
  }
}

/// The words for the call log. Kinds of port only: a port's own name can be a
/// person's ("Mia's AirPods").
public enum EngineAudioWords {
  /// `AVAudioSession.RouteChangeReason`, by its number.
  public static func routeChange(_ reason: UInt?) -> String {
    switch reason {
    case 1: return "new device"
    case 2: return "device gone"
    case 3: return "category"
    case 4: return "override"
    case 6: return "wake"
    case 7: return "no suitable route"
    case 8: return "configuration"
    default: return "unknown"
    }
  }

  /// `AVAudioSession.InterruptionType` and `.InterruptionReason`, by number.
  public static func interruption(type: UInt?, reason: UInt?) -> String {
    guard type == 1 else { return type == 0 ? "ended" : "unknown" }
    switch reason {
    case 0: return "began, another app or call"
    case 1: return "began, app was suspended"
    case 2: return "began, built-in microphone muted"
    case 4: return "began, route disconnected"
    default: return "began"
    }
  }

  public static func ports(_ ports: [VpAudioPort]) -> String {
    ports.isEmpty ? "none" : ports.map { "\($0)" }.joined(separator: "+")
  }

  /// Later than this, a change is not the last move's.
  public static func sinceMove(_ seconds: TimeInterval?) -> String {
    guard let seconds, seconds < 5 else { return "" }
    return ", \(milliseconds(seconds)) ms after the move"
  }

  public static func milliseconds(_ seconds: TimeInterval) -> Int { Int((max(0, seconds) * 1000).rounded()) }
}
