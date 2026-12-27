import Foundation
import UIKit
import VpCore

/// Calls the phone asked for (`CallIntents`) that we don't place.
@MainActor final class SystemCallReceiver: CallIntentsReceiving {
  static let shared = SystemCallReceiver()

  /// Waiting for the app to come to the front: iOS opens and shows nothing
  /// before that.
  private var waiting: (work: () -> Void, since: Date)?
  private var observer: NSObjectProtocol?

  /// An emergency number (APP6): the phone's own dialler gets it, with no other
  /// check and no permission. iOS shows its own Call confirmation. This is the
  /// only `tel:` link the plugin opens, and `EngineDialler` makes one for an
  /// emergency number and nothing else. An iPad says what the app's own sheet
  /// says there (IOS-10).
  func openPhoneDialler(emergencyNumber: String) {
    VpLinphonePlugin.willOpenDialler(for: emergencyNumber)
    switch EngineDialler.handoff(for: emergencyNumber, isPad: Self.isPad) {
    case nil: return
    case .open(let link): inFront { [weak self] in self?.open(link) }
    case .explain(let words): inFront { [weak self] in self?.say(words) }
    }
  }

  private static var isPad: Bool {
    var system = utsname()
    uname(&system)
    let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    return EngineDialler.isPad(
      model: UIDevice.current.model, machine: machine, onMac: ProcessInfo.processInfo.isiOSAppOnMac)
  }

  /// Signed out, the sign-in screen is what the user sees, and it says enough.
  func systemCallFailed(_ error: VpEngineError?) {
    let engine = LinphoneEngine.shared
    engine.log("call from the phone not placed: \(error?.code ?? "not a number")")
    guard engine.hasStoredAccount else { return }
    let (title, text) = EngineSystemCallFailure.words(error)
    inFront { [weak self] in self?.say(title, text) }
  }

  private func inFront(_ work: @escaping () -> Void) {
    if UIApplication.shared.applicationState == .active { return work() }
    waiting = (work, Date())
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.cameToFront() }
    }
  }

  private func cameToFront() {
    guard let (work, since) = waiting else { return }
    waiting = nil
    if EngineDialler.isStillWanted(since: since, now: Date()) { work() }
  }

  private func open(_ link: URL) {
    LinphoneEngine.shared.log("emergency number from the phone: handed to its dialler")
    UIApplication.shared.open(link)
  }

  /// iOS's own alert, not one of the app's sheets: it needs no Flutter.
  private func say(_ title: String, _ text: String? = nil) {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    var top = scene?.keyWindow?.rootViewController
    while let next = top?.presentedViewController { top = next }
    guard let top else { return LinphoneEngine.shared.log("no window to say it in") }
    let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "OK", style: .default))
    top.present(alert, animated: true)
  }
}
