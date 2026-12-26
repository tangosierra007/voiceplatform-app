import Flutter
import UIKit
import vp_linphone

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// A push can start the app on a locked phone with no scene, so no Flutter
  /// engine and no plugin registration. CallKit and PushKit must be ready before
  /// this returns: iOS counts a push that finds neither against us. Ordinary
  /// notifications too, or the tap that started the app is lost, but only after
  /// `super`: Flutter takes a hook that is already there to mean its plugins
  /// have had this event.
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    VpLinphonePlugin.startAtLaunch()
    let ok = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    VpLinphonePlugin.startAlerts()
    return ok
  }

  /// The engine exists only once a scene connects, so this is for channels alone.
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let messenger = engineBridge.applicationRegistrar.messenger()
    // First: the way to the phone's dialler for 000 must not wait for anything (APP6).
    PhoneChannel.register(with: messenger)
    DeviceKeysApiSetup.setUp(binaryMessenger: messenger, api: DeviceKeyStore())
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }

  /// Portrait on a phone; every way up at 600 points and wider, as the layout
  /// switches there (APP_DESIGN_SCOPE, Orientation). That is a folding iPhone
  /// when open. On an iPad the app has a phone-sized screen, so portrait (IOS-27).
  override func application(
    _ application: UIApplication,
    supportedInterfaceOrientationsFor window: UIWindow?
  ) -> UIInterfaceOrientationMask {
    let size = (window?.screen ?? UIScreen.main).bounds.size
    return min(size.width, size.height) >= 600 ? .all : .portrait
  }
}
