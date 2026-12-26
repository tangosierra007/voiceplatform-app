import Flutter
import UIKit
import UserNotifications
import vp_linphone

class SceneDelegate: FlutterSceneDelegate {
  private let cover = AppCover()

  /// A tapped notification that started the app comes here. The notification
  /// delegate may be told of the same tap: the second report is ignored.
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    if let response = connectionOptions.notificationResponse {
      AlertNotifications.shared.opened(response)
    }
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    super.sceneDidEnterBackground(scene)
    cover.show(over: (scene as? UIWindowScene)?.windows ?? [])
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    cover.hideSoon()
  }
}

/// Hides the app's calls and messages in the app switcher. iOS takes its
/// picture just after `sceneDidEnterBackground` returns, and Flutter has
/// stopped drawing by then, so the app's own lock screen can't be in it.
///
/// It comes off when the scene is active, and only then. Flutter draws nothing
/// between the background and that moment, so what it hides meanwhile is an old
/// picture, never a live call. Every way back ends there: the icon, a tapped
/// notice, the app button on the system's call screen. A cancelled app switch
/// never reaches the background, and a scene that connects after a push has no
/// cover.
@MainActor final class AppCover {
  /// Flutter's first new frame: a call screen, or the unlock screen.
  static let settle: TimeInterval = 0.2

  private var views: [UIView] = []
  private var hiding: DispatchWorkItem?

  func show(over windows: [UIWindow]) {
    hiding?.cancel()
    hiding = nil
    removeAll()
    views = windows.map { window in
      let view = Self.view(window.bounds)
      window.addSubview(view)
      return view
    }
  }

  func hideSoon() {
    if views.isEmpty || hiding != nil { return }
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        self?.hiding = nil
        self?.removeAll()
      }
    }
    hiding = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle, execute: work)
  }

  private func removeAll() {
    views.forEach { $0.removeFromSuperview() }
    views = []
  }

  /// The launch screen's colour and our mark, so people know the app by it.
  private static func view(_ frame: CGRect) -> UIView {
    let view = UIView(frame: frame)
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    // Never see-through, even if the colour were missing.
    view.backgroundColor = UIColor(named: "LaunchCanvas") ?? .systemBackground
    let mark = UIImageView(image: UIImage(named: "CallKitIcon"))
    mark.tintColor = UIColor(red: 0xEA / 255, green: 0x75 / 255, blue: 0, alpha: 1)
    mark.center = CGPoint(x: frame.midX, y: frame.midY)
    mark.autoresizingMask = [
      .flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin,
    ]
    view.addSubview(mark)
    return view
  }
}
