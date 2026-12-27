import Flutter
import UIKit
import vp_linphone

/// The bench app: only for the call tests, never shipped.
@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Flutter's plugins, once a scene is up. For the native tests.
  private(set) var plugins: FlutterPluginRegistry?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    #if DEBUG && targetEnvironment(simulator)
    // First: the plugin starts the real CallKit only when nothing is in its place.
    EngineAccess.useSimulatedCallKit()
    #endif
    VpLinphonePlugin.startAtLaunch()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    #if DEBUG
    EngineAccess.register(with: engineBridge.applicationRegistrar.messenger())
    #endif
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    plugins = engineBridge.pluginRegistry
  }
}
