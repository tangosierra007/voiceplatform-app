import Flutter
import UIKit
import UserNotifications
import VpCore

/// Ordinary notifications: voicemail, message, signed_out and config. What each
/// one means is in VpCore (`AlertRules`); this carries it out.
///
/// It takes Flutter's application delegate hooks, added at launch and not at
/// plugin registration: iOS can start the app in the background for a
/// notification, perhaps with no scene, so no Flutter engine and no plugin. Nothing
/// is swizzled, and there is no Firebase here to do it for us.
@MainActor public final class AlertNotifications: NSObject, FlutterApplicationLifeCycleDelegate {
  /// Kept for good: Flutter and iOS both hold their delegates weakly.
  public static let shared = AlertNotifications()

  /// The token, for Dart. Set `token.receiver` and read `token.current`.
  public let token = AlertTokenKeeper(environment: AlertNotifications.environment)

  private weak var receiver: AlertReceiving?
  private var taps = AlertTaps()
  private var started = false
  private var center: UNUserNotificationCenter { .current() }

  /// Offered since this sign-in (`AlertPermission.step`).
  private static let offeredKey = "vp_linphone.alerts_offered"

  /// Call it in `application(_:didFinishLaunchingWithOptions:)`, on every
  /// launch, after `super` and before returning. Before returning, or iOS may
  /// drop the tap that started the app. After `super`, because Flutter takes a
  /// hook that is already there as a sign that its plugins have had this event.
  /// Asks the user nothing.
  public func start(receiver: AlertReceiving) {
    self.receiver = receiver
    if started { return }
    started = true
    let app = UIApplication.shared
    (app.delegate as? FlutterAppLifeCycleProvider)?.add(self)
    // Flutter's app delegate passes these on to the hooks, this object included.
    center.delegate = app.delegate as? UNUserNotificationCenterDelegate
    NotificationCenter.default.addObserver(
      self, selector: #selector(appOpened), name: UIApplication.didBecomeActiveNotification, object: nil)
    // Needs no permission. Apple asks for it at every launch.
    app.registerForRemoteNotifications()
  }

  /// The scene's `connectionOptions.notificationResponse`, when a tap started
  /// the app. Safe if the delegate was told as well.
  public func opened(_ response: UNNotificationResponse) {
    let action = AlertRules.acted(
      response.notification.request.content.userInfo,
      tapped: response.actionIdentifier == UNNotificationDefaultActionIdentifier,
      signedInInstance: receiver?.signedInInstance)
    guard let notice = action.notice, taps.isFirst(notice.pushId) else { return }
    carryOut(action)
  }

  /// Any sign-out: no count on the icon and no old notices.
  public func signedOut() {
    UserDefaults.standard.removeObject(forKey: Self.offeredKey)
    center.setBadgeCount(0)
    Task { center.removeDeliveredNotifications(withIdentifiers: AlertRules.removeAfterSignOut(await delivered())) }
  }

  /// The tab badges, each time one changes while the app runs.
  public func setBadge(recents: Int, messages: Int, showsMessages: Bool) {
    center.setBadgeCount(AlertBadge.total(recents: recents, messages: messages, showsMessages: showsMessages))
  }

  // MARK: Permission

  public func status() async -> AlertPermissionStatus {
    switch await center.notificationSettings().authorizationStatus {
    case .notDetermined: return .notAsked
    case .denied: return .refused
    default: return .allowed
    }
  }

  /// What Dart should show now. `explain` counts as shown once returned.
  public func step(at moment: AlertPermission.Moment, callUp: Bool) async -> AlertPermission.Step {
    let offered = UserDefaults.standard.bool(forKey: Self.offeredKey)
    let step = AlertPermission.step(at: moment, status: await status(), offered: offered, callUp: callUp)
    if step == .explain { UserDefaults.standard.set(true, forKey: Self.offeredKey) }
    return step
  }

  /// iOS's own prompt. True when allowed.
  public func ask() async -> Bool {
    (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
  }

  public func openSettings() {
    guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
    UIApplication.shared.open(url)
  }

  // MARK: The app delegate's hooks

  nonisolated public func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    MainActor.assumeIsolated { token.registered(deviceToken) }
  }

  // No didFailToRegister: `appOpened` asks again while there is no token.

  /// A background notification, or one that came with the app in front. Always
  /// taken, ours or not: if nobody answers iOS ends the app.
  nonisolated public func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) -> Bool {
    MainActor.assumeIsolated {
      let action = AlertRules.arrived(userInfo, signedInInstance: receiver?.signedInInstance)
      carryOut(action)
      let result: UIBackgroundFetchResult = action.notice == nil ? .noData : .newData
      if action.stayAwake == 0 { return completionHandler(result) }
      DispatchQueue.main.asyncAfter(deadline: .now() + action.stayAwake) { completionHandler(result) }
    }
    return true
  }

  /// With the app in front the tab badges say it: no banner, no sound.
  nonisolated public func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    onMain {
      self.carryOut(
        AlertRules.arrived(
          notification.request.content.userInfo, signedInInstance: self.receiver?.signedInInstance))
      completionHandler([])
    }
  }

  nonisolated public func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    onMain {
      self.opened(response)
      completionHandler()
    }
  }

  // MARK: Inside

  @objc private func appOpened() {
    if token.shouldAskAgain { UIApplication.shared.registerForRemoteNotifications() }
    Task {
      let sweep = AlertRules.appOpened(await delivered(), signedInInstance: receiver?.signedInInstance)
      center.removeDeliveredNotifications(withIdentifiers: sweep.remove)
      sweep.notices.forEach { receiver?.alertArrived($0) }
    }
  }

  private func carryOut(_ action: AlertAction) {
    if let notice = action.notice { receiver?.alertArrived(notice) }
    if let destination = action.destination { receiver?.alertOpened(destination) }
  }

  private func delivered() async -> [AlertDelivered] {
    await center.deliveredNotifications().sorted { $0.date < $1.date }.map {
      AlertDelivered(id: $0.request.identifier, userInfo: $0.request.content.userInfo)
    }
  }

  /// Apple doesn't say which thread the notification centre calls on.
  nonisolated private func onMain(_ work: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(work)
    } else {
      DispatchQueue.main.async { MainActor.assumeIsolated(work) }
    }
  }

  /// Both tokens' environment: it belongs to the build.
  static let environment: AlertEnvironment? = {
    #if targetEnvironment(simulator)
      let simulator = true
    #else
      let simulator = false
    #endif
    let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
    // A profile that is there and can't be read is unknown, not production.
    return .detect(profile: profile.map { (try? Data(contentsOf: $0)) ?? Data() }, simulator: simulator)
  }()
}
