import Foundation

/// What to do with an ordinary notification. The iOS side only carries it out.
public struct AlertAction: Equatable, Sendable {
  public var notice: AlertNotice?
  public var destination: AlertDestination?
  /// How long to keep the app awake before telling iOS we are done.
  public var stayAwake: TimeInterval = 0

  public static let ignore = AlertAction()

  public init(notice: AlertNotice? = nil, destination: AlertDestination? = nil, stayAwake: TimeInterval = 0) {
    self.notice = notice
    self.destination = destination
    self.stayAwake = stayAwake
  }
}

/// One of our notifications still in Notification Center.
public struct AlertDelivered {
  public let id: String
  public let userInfo: [AnyHashable: Any]
  public init(id: String, userInfo: [AnyHashable: Any]) {
    self.id = id
    self.userInfo = userInfo
  }
}

public struct AlertSweep: Equatable, Sendable {
  public var notices: [AlertNotice] = []
  public var remove: [String] = []
}

public enum AlertRules {
  /// For Dart, if it is running, to ask the server and clear the session. iOS
  /// allows 30 s in all.
  public static let signOutStayAwake: TimeInterval = 10

  /// It reached the app, in front or in the background.
  public static func arrived(_ userInfo: [AnyHashable: Any], signedInInstance: String?) -> AlertAction {
    guard let notice = current(userInfo, signedInInstance) else { return .ignore }
    return AlertAction(notice: notice, stayAwake: notice.type == .signedOut ? signOutStayAwake : 0)
  }

  /// The user acted on it. Only a plain tap opens a screen.
  public static func acted(
    _ userInfo: [AnyHashable: Any], tapped: Bool, signedInInstance: String?
  ) -> AlertAction {
    guard tapped, let notice = current(userInfo, signedInInstance) else { return .ignore }
    return AlertAction(notice: notice, destination: destination(notice.type))
  }

  public static func destination(_ type: AlertType) -> AlertDestination? {
    switch type {
    case .voicemail: return .voicemail
    case .message: return .messages
    case .signedOut, .config: return nil
    }
  }

  /// The app came to the front. A notification shown while the app was
  /// suspended never reached it, so what is still in Notification Center is
  /// handed over now, oldest first as given, and cleared: the tabs show it.
  public static func appOpened(_ delivered: [AlertDelivered], signedInInstance: String?) -> AlertSweep {
    var sweep = AlertSweep()
    for d in delivered where AlertNotice(userInfo: d.userInfo) != nil {
      sweep.remove.append(d.id)
      if let notice = current(d.userInfo, signedInInstance) { sweep.notices.append(notice) }
    }
    return sweep
  }

  /// After a sign-out no "New voicemail" stays behind. The notice that says the
  /// phone was signed out does: it is the only thing that tells the user.
  public static func removeAfterSignOut(_ delivered: [AlertDelivered]) -> [String] {
    delivered.filter { AlertNotice(userInfo: $0.userInfo)?.type != .signedOut }.map(\.id)
  }

  /// Whether the phone forgets its account at once, with nobody asked. Only for
  /// a `signed_out` that names the device signed in here, as the contract says it
  /// always does. For one that names nobody, or while the account can't be read,
  /// the app asks the server instead. Waiting is safe: the platform sends it only
  /// after this device's registration and VoIP token are gone.
  public static func signsOut(_ notice: AlertNotice, signedInInstance: String?) -> Bool {
    guard notice.type == .signedOut, let gone = notice.deviceId else { return false }
    return gone == signedInInstance.flatMap(Rules.instanceUuid)
  }

  /// Nil for a `signed_out` about an earlier sign-in on this phone. Apple can
  /// hold a push for days, and the token stays the same when somebody signs in
  /// again, so a late one would sign the new account out.
  private static func current(_ userInfo: [AnyHashable: Any], _ signedInInstance: String?) -> AlertNotice? {
    guard let notice = AlertNotice(userInfo: userInfo) else { return nil }
    if notice.type == .signedOut, let gone = notice.deviceId,
      let here = signedInInstance.flatMap(Rules.instanceUuid), gone != here
    {
      return nil
    }
    return notice
  }
}

/// A tap that starts the app can be told twice: to the notification delegate
/// and to the scene. It opens a screen once.
public struct AlertTaps {
  private var last: String?
  public init() {}

  public mutating func isFirst(_ pushId: String) -> Bool {
    defer { last = pushId }
    return pushId != last
  }
}

/// The number on the app's icon: the two tab badges together. The platform
/// sends it while the app is closed; Dart sets it while the app is open.
public enum AlertBadge {
  /// `recents` is new voicemail plus unseen missed calls. Unread messages count
  /// only for a user who has the Messages tab: nobody should see a number they
  /// can't find.
  public static func total(recents: Int, messages: Int, showsMessages: Bool) -> Int {
    max(recents, 0) + (showsMessages ? max(messages, 0) : 0)
  }
}
