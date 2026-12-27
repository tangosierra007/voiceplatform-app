import Flutter
import UIKit
import vp_linphone

/// Opening links, so that tests never open a real one.
@MainActor protocol LinkOpening: AnyObject {
  func canOpen(_ url: URL) -> Bool
  func open(_ url: URL, completion: @escaping (Bool) -> Void)
}

@MainActor private final class SystemLinks: LinkOpening {
  func canOpen(_ url: URL) -> Bool { UIApplication.shared.canOpenURL(url) }
  func open(_ url: URL, completion: @escaping (Bool) -> Void) {
    // A closure of its own: UIKit wants one marked @Sendable, and Flutter's
    // answer isn't. This one stays on the main actor, so it may hold it.
    UIApplication.shared.open(url, options: [:]) { completion($0) }
  }
}

/// The phone's own dialler and web links, for `IosPhoneLauncher` in
/// lib/platform/phone.dart.
///
/// This is the emergency path (APP6): it asks for no permission, waits for
/// nothing, and works before sign-in. iOS shows its own Call confirmation. The
/// number is never logged.
@MainActor final class PhoneChannel {
  static let name = "voiceplatform/phone"

  private let links: LinkOpening
  /// Told of each number just before its dialler link opens. It returns at once.
  private let willDial: @MainActor (String) -> Void
  private let fromTestFlight: Bool

  init(links: LinkOpening, fromTestFlight: Bool, willDial: @escaping @MainActor (String) -> Void) {
    self.links = links
    self.fromTestFlight = fromTestFlight
    self.willDial = willDial
  }

  static func register(with messenger: FlutterBinaryMessenger) {
    let phone = PhoneChannel(
      links: SystemLinks(),
      fromTestFlight: isFromTestFlight(
        receipt: Bundle.main.appStoreReceiptURL,
        profile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")),
      willDial: { VpLinphonePlugin.willOpenDialler(for: $0) })
    FlutterMethodChannel(name: name, binaryMessenger: messenger)
      .setMethodCallHandler { call, result in phone.handle(call, result: result) }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any]
    switch call.method {
    case "canDial":
      // Only asks whether there is a dialler; nothing opens.
      result(URL(string: "tel:000").map { links.canOpen($0) } ?? false)
    case "openDialler":
      let number = arguments?["number"] as? String
      // No call of ours may go out while the user is on this one.
      if let number { willDial(number) }
      open(Self.dialLink(number), result)
    case "openUrl":
      open(Self.webLink(arguments?["url"] as? String), result)
    case "openTestFlight":
      open(fromTestFlight ? URL(string: "itms-beta://") : nil, result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func open(_ url: URL?, _ result: @escaping FlutterResult) {
    guard let url else { return result(false) }
    links.open(url) { result($0) }
  }

  /// Digits, with a leading + at most; anything else is refused, so no service
  /// code can be slipped into the dialler.
  static func dialLink(_ number: String?) -> URL? {
    guard let number, number.range(of: "^\\+?[0-9]+$", options: .regularExpression) != nil else { return nil }
    return URL(string: "tel:\(number)")
  }

  /// IOS-65. Only the names are looked at, so nothing is asked of Apple and no
  /// sign-in can appear. A TestFlight build's receipt is a sandbox one, and so
  /// is a build's from Xcode, but that one still has its provisioning profile.
  static func isFromTestFlight(receipt: URL?, profile: URL?) -> Bool {
    receipt?.lastPathComponent == "sandboxReceipt" && profile == nil
  }

  static func webLink(_ text: String?) -> URL? {
    guard let text, let url = URL(string: text), url.scheme?.lowercased() == "https" else { return nil }
    return url
  }
}
