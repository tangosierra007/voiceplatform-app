#if DEBUG
import AVFAudio
import Foundation
import VpCore

/// Stands in for CallKit in the simulator, where nobody can answer a system call
/// screen and iOS doesn't reliably activate the audio session. Without that the
/// engine opens no audio, as it should.
///
/// Everything else is the real code: the real `CallCoordinator` asks, and this
/// performs what was asked, in CallKit's order. It says yes to every request.
/// What it can't show (the system screen, the lock screen, another app's call,
/// a session taken away while a call is held) needs a phone.
@MainActor final class SimulatedCallKit: CallKitPresenting {
  weak var coordinator: CallCoordinator?
  /// Calls that are up in "CallKit": started or answered, and not ended.
  private var up: Set<UUID> = []

  func reportIncoming(_ call: UUID, _ display: CallKitDisplay, _ done: @escaping @MainActor (CallKitRefusal?) -> Void) {
    later { done(nil) }
  }

  func update(_ call: UUID, _ display: CallKitDisplay) {}
  func reportOutgoingConnecting(_ call: UUID) {}
  func reportOutgoingConnected(_ call: UUID) {}
  func keepAwake(_ on: Bool) {}

  func reportEnded(_ call: UUID, _ reason: CallKitEndReason) {
    up.remove(call)
    guard up.isEmpty else { return }
    later { [weak self] in
      guard let self, self.up.isEmpty else { return }
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      self.coordinator?.audioDeactivated()
    }
  }

  func request(_ request: CallKitRequest, _ done: @escaping @MainActor (Bool) -> Void) {
    later { [weak self] in
      done(true)
      self?.later { self?.perform(request) }
    }
  }

  private func perform(_ request: CallKitRequest) {
    guard let coordinator else { return }
    switch request {
    case .start(let call, let handle):
      coordinator.performStart(call, handle.value) { [weak self] ok in if ok { self?.activate(call) } }
    case .answer(let call):
      coordinator.performAnswer(call) { [weak self] ok in if ok { self?.activate(call) } }
    case .hold(let call, let held): coordinator.performHold(call, held) { _ in }
    case .mute(let call, let muted): coordinator.performMute(call, muted) { _ in }
    case .group(let call, let other): coordinator.performGroup(call, with: other) { _ in }
    }
  }

  /// CallKit activates the session after the action is fulfilled, never before.
  private func activate(_ call: UUID) {
    up.insert(call)
    later { [weak self] in
      guard let self, self.up.contains(call) else { return }
      do {
        try AVAudioSession.sharedInstance().setActive(true)
        self.coordinator?.audioActivated()
      } catch {
        NSLog("simulated CallKit: the audio session didn't start: %@", "\(error)")
      }
    }
  }

  private func later(_ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(work) }
  }
}
#endif
