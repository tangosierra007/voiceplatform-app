#if DEBUG
import CallKit
import Foundation

/// Asks iOS for what the buttons on Apple's call screen ask for. Once a call is
/// answered on an unlocked iPhone, iOS opens the app and no test can get that
/// screen in front (docs/ios/HANDSET_UI_TESTS.md).
///
/// iOS performs an action through the app's CXProvider whoever asked for it. This
/// controller isn't the plugin's own, so the plugin hasn't heard of the request
/// and takes it for a press on Apple's screen. It is never in a shipped app.
@MainActor enum CallKitActions {
  private static let controller = CXCallController(queue: .main)

  /// Our calls that iOS has, by the engine's id: whether iOS has them on hold.
  /// Any other call on the phone is skipped, unread but for its UUID.
  static func onHold() -> [String: Bool] {
    var held: [String: Bool] = [:]
    let ours = EngineAccess.callKitIds
    for call in controller.callObserver.calls where !call.hasEnded {
      if let id = ours.first(where: { $0.value == call.uuid })?.key { held[id] = call.isOnHold }
    }
    return held
  }

  /// `calls`: the engine's ids; for a swap the one to hold, then the one to
  /// resume. `done` gets nil once iOS has accepted, which is before it performs.
  static func request(_ what: String, _ calls: [String], _ done: @escaping @MainActor (String?) -> Void) {
    let known = EngineAccess.callKitIds
    let ids = calls.compactMap { known[$0] }
    guard let first = ids.first, ids.count == calls.count else { return done("no such call in CallKit") }
    let actions: [CXAction]
    switch (what, ids.count) {
    case ("mute", 1): actions = [CXSetMutedCallAction(call: first, muted: true)]
    case ("unmute", 1): actions = [CXSetMutedCallAction(call: first, muted: false)]
    case ("hold", 1): actions = [CXSetHeldCallAction(call: first, onHold: true)]
    case ("resume", 1): actions = [CXSetHeldCallAction(call: first, onHold: false)]
    case ("swap", 2):
      actions = [CXSetHeldCallAction(call: first, onHold: true), CXSetHeldCallAction(call: ids[1], onHold: false)]
    case ("end", 1): actions = [CXEndCallAction(call: first)]
    default: return done("not something to ask")
    }
    controller.request(CXTransaction(actions: actions)) { error in
      let why = error.map { "iOS refused: \(($0 as NSError).code)" }
      DispatchQueue.main.async { done(why) }
    }
  }
}
#endif
