import Foundation
import Intents
import VpCore

/// What the app does with a call the phone asked for and that we didn't place.
@MainActor protocol CallIntentsReceiving: AnyObject {
  /// An emergency number: hand it to the phone's own dialler (APP6).
  func openPhoneDialler(emergencyNumber: String)
  /// Not placed: `error` is nil when it wasn't a phone number.
  func systemCallFailed(_ error: VpEngineError?)
}

/// Calls that start outside the app, on iOS's own screens. Apple sends an app
/// with CallKit an NSUserActivity for these, a call button on a contact's card
/// among them, with no Siri set-up of ours (IOS-22). The scene delegate's hook
/// passes it to `handle`.
@MainActor final class CallIntents {
  private let coordinator: CallCoordinator
  /// The last outcome nobody was there to hear: the app was started for the
  /// call and Flutter isn't up yet.
  private var untold: SystemCallOutcome?
  private var newest = 0

  weak var receiver: CallIntentsReceiving? {
    didSet {
      guard receiver != nil, let outcome = untold else { return }
      untold = nil
      tell(outcome)
    }
  }

  init(coordinator: CallCoordinator) {
    self.coordinator = coordinator
  }

  /// False when the activity isn't a call, so the caller can try others.
  func handle(_ activity: NSUserActivity) -> Bool {
    guard let intent = activity.interaction?.intent as? any StartsCall else { return false }
    newest += 1
    let mine = newest
    coordinator.startFromSystem(Self.number(in: intent.contacts)) { [weak self] outcome in
      // A call the user has replaced with another ends as a failure. No words for
      // that one: they could cover the emergency number that replaced it.
      if let self, mine == self.newest { self.tell(outcome) }
    }
    return true
  }

  /// Drops one still waiting for the engine, and says nothing about it.
  func cancelWaiting() {
    newest += 1
    coordinator.cancelWaitingCall()
  }

  /// One person with a phone number; not an email address, not a group.
  static func number(in contacts: [INPerson]?) -> String? {
    guard let contacts, contacts.count == 1, let handle = contacts[0].personHandle, handle.type != .emailAddress
    else { return nil }
    return handle.value
  }

  private func tell(_ outcome: SystemCallOutcome) {
    if case .placed = outcome { return }
    guard let receiver else {
      untold = outcome
      return
    }
    switch outcome {
    case .placed: break
    case .useDialler(let number): receiver.openPhoneDialler(emergencyNumber: number)
    case .notANumber: receiver.systemCallFailed(nil)
    case .failed(let error): receiver.systemCallFailed(error)
    }
  }
}

/// Both of Apple's intents for a call. The audio one has been deprecated since
/// iOS 13 and still comes from some system screens (iOS 17,
/// https://developer.apple.com/forums/thread/777724).
private protocol StartsCall {
  var contacts: [INPerson]? { get }
}

extension INStartCallIntent: StartsCall {}

@available(iOS, deprecated: 13.0)
extension INStartAudioCallIntent: StartsCall {}
