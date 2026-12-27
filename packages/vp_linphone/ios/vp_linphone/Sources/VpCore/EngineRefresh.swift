import Foundation

/// The background task and the engine, as `EngineRefresh` sees them.
@MainActor public protocol EngineRefreshHost: AnyObject {
  /// Somebody is signed in, or may be (the keychain can't be read yet).
  var hasStoredAccount: Bool { get }
  /// Asks iOS for a background task; replaces the one asked for before.
  func askForRefresh(notBefore: Date)
  func forgetRefresh()
  /// Registers and closes the connection again. `done` comes once.
  func renewRegistration(_ done: @escaping (Bool) -> Void)
}

/// Renews the registration while the app is closed, so the edge keeps the push
/// contact. liblinphone can't: its timer stops when iOS suspends the app.
///
/// iOS decides whether and when the task runs. It promises only that it won't
/// run before the time asked for. So this asks early and often: at half the
/// expiry, and at least once a day. A contact of 30 days gets about 29 chances,
/// one of 7 days six. An expiry of minutes or hours can't be kept alive this
/// way, whatever is asked for.
@MainActor public final class EngineRefresh {
  /// Also in Info.plist, under BGTaskSchedulerPermittedIdentifiers.
  public nonisolated static let identifier = "au.com.voiceplatform.app.renew-registration"
  public static let longestGap: TimeInterval = 86_400
  /// After a renewal that failed, or with none in this run of the app.
  public static let retryAfter: TimeInterval = 900

  private weak var host: (any EngineRefreshHost)?
  private let clock: () -> Date
  private var due: Date?

  public init(host: any EngineRefreshHost, clock: @escaping () -> Date = { Date() }) {
    self.host = host
    self.clock = clock
  }

  /// How long after a registration to ask for the next one.
  public static func gap(expires: Int) -> TimeInterval {
    min(TimeInterval(max(expires, 0)) / 2, longestGap)
  }

  /// The edge has the contact for `expires` seconds from now.
  public func registered(expires: Int, inFront: Bool) {
    registered(renewIn: Self.gap(expires: expires), inFront: inFront)
  }

  /// For a contact that may have no push (`EnginePushContact.renewIn`).
  public func registered(renewIn seconds: TimeInterval, inFront: Bool) {
    due = clock().addingTimeInterval(seconds)
    // In front, going to the background asks.
    if !inFront { ask() }
  }

  public func enteredBackground() { ask() }

  public func signedOut() {
    due = nil
    host?.forgetRefresh()
  }

  /// iOS runs the task. `done` is for its setTaskCompleted.
  public func run(_ done: @escaping (Bool) -> Void) {
    guard let host, host.hasStoredAccount else { return done(true) }
    // First: iOS may end the app before this is over. A renewal that works
    // replaces it (`registered`).
    due = nil
    ask()
    host.renewRegistration(done)
  }

  private func ask() {
    guard let host, host.hasStoredAccount else { return }
    let now = clock()
    host.askForRefresh(notBefore: max(now, due ?? now.addingTimeInterval(Self.retryAfter)))
  }
}
