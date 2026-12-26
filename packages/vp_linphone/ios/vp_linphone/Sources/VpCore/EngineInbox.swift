import Foundation

/// The ordinary notifications the app acts on. Calls come by PushKit only
/// (IOS-8), so `incoming_call` and `call_cancelled` are not taken here.
public enum EngineNoticeType: String, Sendable, CaseIterable {
  case voicemail
  case message
  case signedOut = "signed_out"
  case config
}

/// The contract's PushMessage: `type`, `pushId` and `sentAt`, nothing personal
/// (APP5).
public struct EngineNotice: Equatable, Sendable {
  public let type: EngineNoticeType
  public let pushId: String
  public let sentAt: String?

  public init(type: EngineNoticeType, pushId: String, sentAt: String?) {
    self.type = type
    self.pushId = pushId
    self.sentAt = sentAt
  }

  /// `userInfo`: our keys sit beside `aps`. Nil when the notification isn't
  /// one of ours.
  public init?(userInfo: [AnyHashable: Any]) {
    guard let type = (userInfo["type"] as? String).flatMap(EngineNoticeType.init(rawValue:)),
      let id = userInfo["pushId"] as? String, !id.trimmingCharacters(in: .whitespaces).isEmpty
    else { return nil }
    self.init(type: type, pushId: id, sentAt: userInfo["sentAt"] as? String)
  }
}

/// Which screen the app should show for a call answered in the system's own.
public struct EngineUiRequest: Equatable, Sendable {
  public let callId: String
  public init(callId: String) { self.callId = callId }
}

/// What the inbox keeps when iOS ends the app.
@MainActor public protocol EngineInboxMemory: AnyObject {
  var microphoneNeeded: Bool { get set }
}

/// Holds what arrives before Flutter is there to take it. In memory: a notice
/// is a hint to fetch, and the app fetches at every start anyway. Only the
/// microphone request is kept for longer (`EngineInboxMemory`): the app may not
/// be opened for hours, and nothing else would tell the user.
@MainActor public final class EngineInbox {
  public static let maxPending = 20
  private static let remembered = 64

  private var seen: [String] = []
  private var pending: [EngineNotice] = []
  private var uiRequest: EngineUiRequest?
  private let memory: any EngineInboxMemory

  private final class InThisRun: EngineInboxMemory { var microphoneNeeded = false }

  public init(memory: (any EngineInboxMemory)? = nil) { self.memory = memory ?? InThisRun() }

  /// False for a repeat: iOS can hand the same notification over twice, when it
  /// arrives and when it is tapped.
  public func isNew(_ notice: EngineNotice) -> Bool {
    if seen.contains(notice.pushId) { return false }
    seen.append(notice.pushId)
    if seen.count > Self.remembered { seen.removeFirst() }
    return true
  }

  public func keep(_ notice: EngineNotice) {
    pending.append(notice)
    if pending.count > Self.maxPending { pending.removeFirst() }
  }

  /// Oldest first, once.
  public func takeNotices() -> [EngineNotice] {
    defer { pending.removeAll() }
    return pending
  }

  public func keep(_ request: EngineUiRequest) { uiRequest = request }

  /// Dart has it: forget it, unless a newer one has come since.
  public func delivered(_ request: EngineUiRequest) {
    if uiRequest == request { uiRequest = nil }
  }

  public func takeUiRequest() -> EngineUiRequest? {
    defer { uiRequest = nil }
    return uiRequest
  }

  /// Nothing to show for a call that is over.
  public func callEnded(_ callId: String) {
    if uiRequest?.callId == callId { uiRequest = nil }
  }

  /// A call answered on the system's screen was lost because the microphone is
  /// off for this app. Its own request, not an `EngineUiRequest`: that one goes
  /// when its call ends, and this call has ended already. No number, no call id.
  public func keepMicrophoneRequest() { memory.microphoneNeeded = true }

  /// True once, for the app to explain it, and only while it still holds.
  public func takeMicrophoneRequest(microphoneGranted: Bool) -> Bool {
    guard memory.microphoneNeeded else { return false }
    memory.microphoneNeeded = false
    return !microphoneGranted
  }

  /// Sign-out. `seen` stays: it holds random ids only.
  public func clear() {
    memory.microphoneNeeded = false
    pending.removeAll()
    uiRequest = nil
  }
}
