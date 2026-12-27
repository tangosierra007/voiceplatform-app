import Foundation

/// PushKit's own registration, as `PushCallRegistration` sees it.
@MainActor public protocol PushCallRegistering: AnyObject {
  /// Asks iOS for VoIP pushes. Nothing here ever stops asking.
  func registerForCalls()
}

/// Asks for VoIP pushes at every launch, signed in or not, and never stops
/// (IOS-23). A phone that is signed out may show a call for a moment if the
/// platform doesn't know yet. That is better than a signed-in phone that never
/// rings, or a push that finds nobody to report it.
///
/// PushKit has no word for "it failed", so while there is no token it is asked
/// again at each chance.
@MainActor public final class PushCallRegistration {
  /// Signed in this long with no token is worth telling support.
  public static let tokenDue: TimeInterval = 180

  private let registry: any PushCallRegistering
  private let token: PushCallToken
  private let log: (String) -> Void
  private let clock: () -> Date

  /// Somebody is signed in, and there has been no token since then.
  private var missingSince: Date?
  private var isSignedIn = false
  /// iOS took this one back: PushKit may still have it cached.
  private var withdrawn: Data?
  private var latest: Data?

  public init(
    registry: any PushCallRegistering, token: PushCallToken, clock: @escaping () -> Date = { Date() },
    log: @escaping (String) -> Void = { _ in }
  ) {
    self.registry = registry
    self.token = token
    self.clock = clock
    self.log = log
  }

  /// Every launch. `signedIn` is true when the keychain can't be read yet.
  public func launched(signedIn: Bool) {
    registry.registerForCalls()
    if signedIn { nowSignedIn() }
  }

  /// The app registers its account: somebody is signed in.
  public func signedIn() {
    nowSignedIn()
    askAgain("registering")
  }

  /// The app wants the token, to sign in with.
  public func tokenAsked() { askAgain("the app asked for it") }

  /// The app came to the front.
  public func opened() { askAgain("the app opened") }

  /// The token stays: it is the phone's, and the next sign-in needs it at once.
  public func signedOut() {
    isSignedIn = false
    missingSince = nil
  }

  /// From PushKit's callback.
  public func received(_ data: Data) {
    guard !data.isEmpty else { return }
    if token.current == nil { log("VoIP token received") }
    withdrawn = nil
    latest = data
    missingSince = nil
    token.update(data)
  }

  /// What PushKit had already when it was asked.
  public func alreadyHad(_ data: Data) {
    if data != withdrawn { received(data) }
  }

  /// Apple: "No action is necessary on your part to reregister". The next
  /// chance asks all the same.
  public func invalidated() {
    log("VoIP token withdrawn by iOS")
    withdrawn = latest ?? withdrawn
    latest = nil
    token.invalidate()
    if isSignedIn { nowSignedIn() }
  }

  /// A line for the log the user sends to support, or nil when all is well.
  public func supportNote() -> String? {
    guard let missingSince else { return nil }
    let seconds = clock().timeIntervalSince(missingSince)
    guard seconds >= Self.tokenDue else { return nil }
    return "[vp_linphone: signed in with no VoIP token for \(Int(seconds / 60)) min. "
      + "Calls ring only while the app is open]"
  }

  private func nowSignedIn() {
    isSignedIn = true
    if token.current == nil, missingSince == nil { missingSince = clock() }
  }

  private func askAgain(_ why: String) {
    guard token.current == nil else { return }
    log("no VoIP token yet, asking PushKit again: \(why)")
    registry.registerForCalls()
  }
}
