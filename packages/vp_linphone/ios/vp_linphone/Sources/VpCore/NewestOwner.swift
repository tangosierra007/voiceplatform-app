import Foundation

/// Something that belongs to the newest Flutter engine. iOS can start a second
/// one before the first has said goodbye, and the first must then not take the
/// second one's with it.
@MainActor public final class NewestOwner<Value> {
  private var held: (owner: ObjectIdentifier, value: Value)?

  public init() {}

  public var current: Value? { held?.value }

  public func attach(_ value: Value, for owner: AnyObject) { held = (ObjectIdentifier(owner), value) }

  /// What `owner` attached, to be shut down; nil when a newer one has taken over.
  public func detach(_ owner: AnyObject) -> Value? {
    guard let held, held.owner == ObjectIdentifier(owner) else { return nil }
    self.held = nil
    return held.value
  }
}
