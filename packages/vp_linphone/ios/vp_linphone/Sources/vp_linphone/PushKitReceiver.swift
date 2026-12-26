import Foundation
import PushKit
import UIKit
import VpCore

/// PKPushRegistry for the VoIP channel: the token, and each push handed to the
/// coordinator, which reports it to CallKit before `completion` runs.
///
/// iOS 26.4 adds a delegate method that says whether a push must be reported.
/// It is left out on purpose: without it iOS calls this one, and every push is
/// reported whatever iOS would have let us off.
@MainActor final class PushKitReceiver: NSObject, PKPushRegistryDelegate {
  private let coordinator: CallCoordinator
  private let token: PushCallToken
  private var observer: NSObjectProtocol?
  /// On the main queue, so a push reaches CallKit before the callback returns.
  /// It, its delegate and its push type stay for the life of the app, signed out
  /// too: every push must find somebody who reports it (IOS-8, IOS-23).
  private let registry = PKPushRegistry(queue: .main)
  private lazy var registration = PushCallRegistration(
    registry: self, token: token, log: { LinphoneEngine.shared.log($0) })
  /// The app's one receiver, held by `VpCallSystem`; nil before the launch.
  private(set) static weak var shared: PushKitReceiver?

  init(coordinator: CallCoordinator, token: PushCallToken) {
    self.coordinator = coordinator
    self.token = token
    super.init()
    Self.shared = self
    // The delegate first: setting the types registers, and may deliver.
    registry.delegate = self
    registration.launched(signedIn: LinphoneEngine.shared.hasStoredAccount)
    observer = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.registration.opened() }
    }
  }

  func signedIn() { registration.signedIn() }
  func signedOut() { registration.signedOut() }
  func tokenAsked() { registration.tokenAsked() }
  func supportNote() -> String? { registration.supportNote() }

  nonisolated func pushRegistry(
    _ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType
  ) {
    guard type == .voIP else { return }
    MainActor.assumeIsolated {
      registration.received(pushCredentials.token)
      #if DEBUG
      PushProof.shared?.token(pushCredentials.token)
      #endif
    }
  }

  nonisolated func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    guard type == .voIP else { return }
    MainActor.assumeIsolated { registration.invalidated() }
  }

  /// No check on `type`: only VoIP is registered for, and a push that is let
  /// through unreported is the one mistake this must never make.
  nonisolated func pushRegistry(
    _ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType,
    completion: @escaping () -> Void
  ) {
    MainActor.assumeIsolated {
      #if DEBUG
      if PushProof.shared?.push(payload.dictionaryPayload, to: coordinator, done: completion) == true { return }
      #endif
      coordinator.pushArrived(.parse(payload.dictionaryPayload), done: completion)
    }
  }
}

extension PushKitReceiver: PushCallRegistering {
  func registerForCalls() {
    registry.desiredPushTypes = [.voIP]
    // PushKit may have it already; otherwise `didUpdate` brings it.
    guard let known = registry.pushToken(for: .voIP) else { return }
    registration.alreadyHad(known)
    #if DEBUG
    PushProof.shared?.token(known)
    #endif
  }
}
