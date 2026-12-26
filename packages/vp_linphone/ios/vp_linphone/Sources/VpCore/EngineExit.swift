import Foundation

/// The app is being ended with a call up: the user swiped it away. Android's
/// service keeps such a call; iOS ends the process and the call with it, so the
/// far end is told first.
public enum EngineExit {
  /// iOS gives about 5 seconds for everything the app does at its end, shared
  /// with Flutter and its plugins. A BYE and its answer need one round trip.
  public static let limit: TimeInterval = 2

  /// For the 480 to a ringing call before the engine stops: one round trip. No
  /// longer, as a sign-out waits for it, also with no network.
  public static let refusalLimit: TimeInterval = 0.5

  /// Turns the Core by hand until `isDone` or `limit`: the main thread is ours
  /// until we return, so the Core's own timer can't fire. True when done.
  /// `now` is a clock that nobody can set.
  @MainActor @discardableResult
  public static func drain(
    limit: TimeInterval = limit, now: () -> TimeInterval, isDone: () -> Bool, turn: () -> Void
  ) -> Bool {
    let end = now() + limit
    while !isDone() {
      if now() >= end { return false }
      turn()
    }
    return true
  }
}
