/// Where iOS has the app: `UIApplication.State`, which VpCore can't name.
public enum AppPlace: CaseIterable, Sendable { case active, inactive, background }

public enum AppFront {
  /// What Dart's refresh of the session waits for (`inBackground`). Only an active
  /// app counts as being in front: iOS can also have one inactive that it runs for a
  /// moment in the background, and suspend it before the answer comes. That spends
  /// the refresh token, and the platform signs the phone out for it.
  ///
  /// An app in front is inactive as it opens, and under Face ID, Control Centre or
  /// Apple's call screen. The refresh waits there too, until it is active again.
  ///
  /// Not for the engine's connection or the proximity sensor (`EngineLink.inFront`):
  /// those go by the background alone.
  public static func isAway(_ place: AppPlace) -> Bool { place != .active }
}
