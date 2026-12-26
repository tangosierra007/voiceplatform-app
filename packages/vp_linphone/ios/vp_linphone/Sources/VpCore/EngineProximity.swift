import Foundation

/// When the phone watches its proximity sensor, which turns the screen off at
/// the ear, so a cheek can't press Hang up or Mute.
public enum EngineProximity {
  /// - Not while a call only rings here: Answer is on the screen.
  /// - Not for a call held here: its user is looking at the phone.
  /// - The far end's hold counts as up: people listen to it at the ear.
  /// - `inFront` is "not in the background". An app that is only inactive (a
  ///   banner, Control Centre) keeps the sensor, so the screen doesn't flash.
  public static func isWanted(calls: [VpCallState], route: VpAudioRoute, inFront: Bool) -> Bool {
    inFront && route == .earpiece && calls.contains(where: atTheEar.contains)
  }

  private static let atTheEar: Set<VpCallState> = [.dialling, .ringing, .connected, .heldByRemote]
}
