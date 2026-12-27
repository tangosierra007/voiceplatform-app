import Foundation

/// Whether a VoIP push is too old to ring for, by a clock that may be wrong.
///
/// The edge holds the INVITE for 8 s, so a push that is a minute old has no call
/// behind it. The rest of that minute allows for the phone's clock. A clock can
/// be wrong by more (it can be set by hand), and then every push looks old. So
/// too old never means ignored: the engine still wakes, a call that is there
/// rings from its INVITE, and that shows how wrong the clock is. From then on
/// pushes are judged by the corrected clock.
///
/// In any doubt a push is not too old: no `sentAt`, one we can't read, or one
/// from the future.
@MainActor public final class PushCallClock {
  public static let tooOld: TimeInterval = 60
  /// A smaller difference than this may be the push's own journey.
  private static let worthLearning: TimeInterval = 30

  /// How far the phone's clock is ahead, as far as we know. Never negative: a
  /// slow clock only makes pushes look newer, and then they ring.
  public private(set) var ahead: TimeInterval
  let now: () -> Date
  /// Seconds that only go forward, whatever is done to the phone's clock, and
  /// that count the time the app is suspended.
  let uptime: () -> TimeInterval
  private let save: (TimeInterval) -> Void

  /// `ahead` is what `save` was last given: the app is often started for one push.
  public init(
    ahead: TimeInterval = 0, now: @escaping () -> Date = { Date() },
    uptime: @escaping () -> TimeInterval = PushCallClock.sinceNow(),
    save: @escaping (TimeInterval) -> Void = { _ in }
  ) {
    self.ahead = ahead
    self.now = now
    self.uptime = uptime
    self.save = save
  }

  public nonisolated static func sinceNow() -> () -> TimeInterval {
    let start = ContinuousClock.now
    return {
      let passed = start.duration(to: .now).components
      return TimeInterval(passed.seconds) + TimeInterval(passed.attoseconds) / 1e18
    }
  }

  /// Seconds since `sentAt` by the phone's own clock; nil when it can't be read.
  func age(sentAt: String?) -> TimeInterval? {
    guard let sentAt else { return nil }
    let format = ISO8601DateFormatter()
    var date = format.date(from: sentAt)
    if date == nil {
      format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      date = format.date(from: sentAt)
    }
    return date.map { now().timeIntervalSince($0) }
  }

  func isTooOld(_ age: TimeInterval?) -> Bool {
    guard let age, age >= 0 else { return false }
    return age - ahead > Self.tooOld
  }

  /// The push of this age had a live call, so it was new.
  func callCame(age: TimeInterval?) {
    guard let age else { return }
    let seen = max(0, age)
    guard abs(seen - ahead) > Self.worthLearning else { return }
    ahead = seen
    save(seen)
  }
}
