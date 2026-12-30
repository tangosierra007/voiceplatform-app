import Foundation

/// A call answered on iOS's screen before its INVITE is here, for the app's own
/// screen (IOS-75). There is no call yet, so it never goes among the engine's calls.
/// Nobody knows who it is either: a push doesn't say (APP5).
public struct HeldAnswer: Equatable, Sendable {
  public enum What: String, Sendable {
    case waiting
    /// The INVITE is here, and from now on it is the engine's `callId`.
    case came
    case failed
    /// The caller gave up.
    case cancelled
    /// By the user, here or on iOS's screen.
    case ended
  }
  public let id: String
  public let what: What
  public let callId: String?

  init(_ id: UUID, _ what: What, callId: String? = nil) {
    self.id = id.uuidString
    self.what = what
    self.callId = callId
  }

  public var channelMap: [String: String] {
    var map = ["id": id, "what": what.rawValue]
    map["callId"] = callId
    return map
  }
}

/// What Dart hasn't heard yet. Flutter may not be up, or not listening.
@MainActor public final class HeldAnswerBox {
  private var untold: [HeldAnswer] = []
  /// Sends it to Dart, and says whether Dart took it. Nil with no Flutter.
  public var send: ((HeldAnswer, @escaping @MainActor (Bool) -> Void) -> Void)?

  public init() {}

  public func add(_ news: HeldAnswer) {
    untold.removeAll { $0.id == news.id }
    // Of the rest Dart needs to know only when it has heard of the call.
    if news.what == .waiting || news.what == .failed { untold.append(news) }
    send?(news) { [weak self] took in
      if took { self?.untold.removeAll { $0 == news } }
    }
  }

  /// Dart asks as it starts. Once.
  public func take() -> [HeldAnswer] {
    defer { untold = [] }
    return untold
  }

  /// Sign-out.
  public func clear() { untold = [] }
}
