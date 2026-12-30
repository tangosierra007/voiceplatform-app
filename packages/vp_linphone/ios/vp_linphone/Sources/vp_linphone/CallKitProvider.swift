import AVFoundation
import CallKit
import UIKit
import VpCore

/// CXProvider and CXCallController behind `CallKitPresenting`. Every decision is
/// in CallCoordinator; this only translates. iOS wants one CXProvider per app,
/// so there is one of these, made by `VpCallSystem`.
@MainActor final class CallKitProvider: NSObject, CallKitPresenting {
  /// Weak: the coordinator holds this as its `CallKitPresenting`.
  weak var coordinator: CallCoordinator?

  private let provider: CXProvider
  private let controller = CXCallController(queue: .main)
  private var awake = UIBackgroundTaskIdentifier.invalid

  override init() {
    let configuration = CXProviderConfiguration()
    configuration.supportsVideo = false
    configuration.supportedHandleTypes = [.phoneNumber, .generic]
    configuration.maximumCallGroups = CallCoordinator.maximumCalls
    configuration.maximumCallsPerCallGroup = CallCoordinator.maximumCalls
    configuration.includesCallsInRecents = CallCoordinator.includesCallsInRecents
    // White on clear, from the app's asset catalogue; iOS shows its own without it.
    configuration.iconTemplateImageData = UIImage(named: "CallKitIcon")?.pngData()
    provider = CXProvider(configuration: configuration)
    super.init()
    provider.setDelegate(self, queue: .main)
  }

  // ---- CallKitPresenting

  func reportIncoming(_ call: UUID, _ display: CallKitDisplay, _ done: @escaping @MainActor (CallKitRefusal?) -> Void) {
    provider.reportNewIncomingCall(with: call, update: callUpdate(display)) { error in
      let refusal = error.map(Self.refusal)
      onMain { done(refusal) }
    }
  }

  /// CXErrorCodeIncomingCallError's own number.
  private nonisolated static func refusal(_ error: Error) -> CallKitRefusal {
    let error = error as NSError
    return error.domain == CXErrorDomainIncomingCall ? CallKitRefusal(rawValue: error.code) : .unknown
  }

  func update(_ call: UUID, _ display: CallKitDisplay) {
    provider.reportCall(with: call, updated: callUpdate(display))
  }

  func reportEnded(_ call: UUID, _ reason: CallKitEndReason) {
    let ended: CXCallEndedReason
    switch reason {
    case .failed: ended = .failed
    case .remoteEnded: ended = .remoteEnded
    case .unanswered: ended = .unanswered
    case .answeredElsewhere: ended = .answeredElsewhere
    case .declinedElsewhere: ended = .declinedElsewhere
    }
    provider.reportCall(with: call, endedAt: nil, reason: ended)
  }

  func reportOutgoingConnecting(_ call: UUID) {
    provider.reportOutgoingCall(with: call, startedConnectingAt: nil)
  }

  func reportOutgoingConnected(_ call: UUID) {
    provider.reportOutgoingCall(with: call, connectedAt: nil)
  }

  func request(_ request: CallKitRequest, _ done: @escaping @MainActor (Bool) -> Void) {
    let action: CXAction
    switch request {
    case .start(let call, let handle): action = CXStartCallAction(call: call, handle: cxHandle(handle))
    case .answer(let call): action = CXAnswerCallAction(call: call)
    case .hold(let call, let held): action = CXSetHeldCallAction(call: call, onHold: held)
    case .mute(let call, let muted): action = CXSetMutedCallAction(call: call, muted: muted)
    case .group(let call, let other): action = CXSetGroupCallAction(call: call, callUUIDToGroupWith: other)
    }
    let kind = "\(type(of: action))"
    controller.request(CXTransaction(action: action)) { error in
      let code = (error as NSError?)?.code
      onMain {
        if let code { LinphoneEngine.shared.log("CallKit refused a \(kind): \(code)") }
        done(code == nil)
      }
    }
  }

  func keepAwake(_ on: Bool) {
    if awake != .invalid {
      UIApplication.shared.endBackgroundTask(awake)
      awake = .invalid
    }
    guard on else { return }
    awake = UIApplication.shared.beginBackgroundTask(withName: "vp_linphone.push") { [weak self] in
      self?.keepAwake(false)
    }
  }

  private func callUpdate(_ display: CallKitDisplay) -> CXCallUpdate {
    let update = CXCallUpdate()
    update.remoteHandle = cxHandle(display.handle)
    update.localizedCallerName = display.name
    update.hasVideo = false
    update.supportsHolding = true
    update.supportsDTMF = true
    update.supportsGrouping = coordinator?.canMerge ?? false
    update.supportsUngrouping = false
    return update
  }

  private func cxHandle(_ handle: CallKitHandle) -> CXHandle {
    switch handle {
    case .phone(let number): return CXHandle(type: .phoneNumber, value: number)
    case .text(let words): return CXHandle(type: .generic, value: words)
    }
  }
}

/// CallKit calls these on the main queue (`setDelegate(_:queue:)` above).
extension CallKitProvider: CXProviderDelegate {
  nonisolated func providerDidReset(_ provider: CXProvider) {
    MainActor.assumeIsolated { coordinator?.providerReset() }
  }

  nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    perform(action) { $0.performStart(action.callUUID, action.handle.value, $1) }
  }

  nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    perform(action) { $0.performAnswer(action.callUUID, $1) }
  }

  nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    perform(action) { $0.performEnd(action.callUUID, $1) }
  }

  nonisolated func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
    perform(action) { $0.performHold(action.callUUID, action.isOnHold, $1) }
  }

  nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    perform(action) { $0.performMute(action.callUUID, action.isMuted, $1) }
  }

  nonisolated func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
    perform(action) { $0.performDtmf(action.callUUID, action.digits, $1) }
  }

  nonisolated func provider(_ provider: CXProvider, perform action: CXSetGroupCallAction) {
    perform(action) { $0.performGroup(action.callUUID, with: action.callUUIDToGroupWith, $1) }
  }

  /// Only an answer is ever kept waiting (for its INVITE); the rest are
  /// completed before they return. A timed-out action must not be completed.
  nonisolated func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
    guard let answer = action as? CXAnswerCallAction else { return }
    MainActor.assumeIsolated { coordinator?.answerTimedOut(answer.callUUID) }
  }

  nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    MainActor.assumeIsolated { coordinator?.audioActivated() }
  }

  nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    MainActor.assumeIsolated { coordinator?.audioDeactivated() }
  }

  private nonisolated func perform(
    _ action: CXAction, _ work: @MainActor (CallCoordinator, @escaping (Bool) -> Void) -> Void
  ) {
    MainActor.assumeIsolated {
      guard let coordinator else {
        LinphoneEngine.shared.log("an action of iOS's came with no call rules to take it")
        return action.fail()
      }
      work(coordinator) { ok in
        if ok { action.fulfill() } else { action.fail() }
      }
    }
  }
}

/// CallKit's completion blocks: on the delegate queue, which is main, but its
/// documentation leaves room for a queue of its own.
private func onMain(_ work: @escaping @MainActor () -> Void) {
  if Thread.isMainThread {
    MainActor.assumeIsolated { work() }
  } else {
    DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
  }
}

@MainActor private final class MainQueueScheduler: VpScheduling {
  func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
    let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    return { item.cancel() }
  }
}

/// CallKit, PushKit and Siri calls, put together once per app.
///
/// `start` must run natively inside `application(_:didFinishLaunchingWithOptions:)`,
/// before it returns, on every launch. When a push starts the app on a locked
/// phone there may be no scene and no Flutter engine yet, and a push that finds
/// no PKPushRegistry is one iOS counts against us.
@MainActor final class VpCallSystem {
  static let shared = VpCallSystem()

  let token = PushCallToken()
  private(set) var coordinator: CallCoordinator?
  private(set) var intents: CallIntents?
  private var pushes: PushKitReceiver?
  /// Kept: a new one may not have the calls yet.
  private let observer = CXCallObserver()

  private init() {}

  /// A mobile call, or another app's, on hold or not.
  var hasOtherCall: Bool {
    coordinator?.hasOther(than: observer.calls.filter { !$0.hasEnded }.map(\.uuid)) ?? false
  }

  private static let clockKey = "vp_linphone.push_clock_ahead"

  /// `isSignedIn`: whether the phone holds an account. Before the first unlock
  /// after a restart the keychain can't be read; answer true then, so the call
  /// rings and the timeout decides.
  @discardableResult
  func start(control: VpCallControlling, isSignedIn: @escaping @MainActor () -> Bool) -> CallCoordinator {
    if let coordinator {
      coordinator.control = control
      return coordinator
    }
    let provider = CallKitProvider()
    let scheduler = MainQueueScheduler()
    var kit: CallKitPresenting = provider
    #if DEBUG
    if let proof = PushProof.shared { kit = proof.watch(provider, scheduler) }
    #endif
    let coordinator = CallCoordinator(
      kit: kit,
      scheduler: scheduler,
      emergencyNumber: { EmergencyNumbers.emergencyNumber(in: $0) },
      isSignedIn: isSignedIn,
      clock: PushCallClock(ahead: UserDefaults.standard.double(forKey: Self.clockKey), save: {
        UserDefaults.standard.set($0, forKey: Self.clockKey)
      }))
    provider.coordinator = coordinator
    coordinator.control = control
    coordinator.onCallComing = { PushChannel.shared.callComing() }
    coordinator.onHeldAnswer = {
      LinphoneEngine.shared.callLog.held($0)
      PushChannel.shared.heldAnswers.add($0)
    }
    coordinator.log = { LinphoneEngine.shared.log($0) }
    coordinator.hasOtherCall = { [weak self] in self?.hasOtherCall ?? false }
    #if DEBUG
    if case .report(let how) = PushProof.shared?.mode { coordinator.repeatReport = how }
    #endif
    self.coordinator = coordinator
    intents = CallIntents(coordinator: coordinator)
    // Last: a waiting push may be delivered as soon as this registers.
    pushes = PushKitReceiver(coordinator: coordinator, token: token)
    return coordinator
  }
}
