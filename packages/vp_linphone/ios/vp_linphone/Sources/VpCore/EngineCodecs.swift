import Foundation

/// One of liblinphone's audio payload types.
public protocol EngineCodec {
  var mimeType: String { get }
  var clockRate: Int { get }
  /// Read from liblinphone, not remembered.
  var isOn: Bool { get }
  func turn(on: Bool)
}

/// Which codecs a call may offer or accept. An allow list
/// (`Mapping.preferredCodecs` and telephone-event): 5.5.49 also has GSM, BV16,
/// L16, Speex and AAC switched on, and whatever a later version adds is off
/// until it is named there.
public enum EngineCodecs {
  /// Switches every one on or off, and returns them in the order to offer.
  public static func apply<C: EngineCodec>(to offered: [C]) -> [C] {
    Mapping.codecPlan(offered.map(\.mimeType)).map { index, enabled in
      offered[index].turn(on: enabled)
      return offered[index]
    }
  }

  /// On, and not on the list. For a second look at what the Core has afterwards:
  /// `turn` can be refused.
  public static func unwanted<C: EngineCodec>(in codecs: [C]) -> [C] {
    let allowed = Set(Mapping.codecPlan(codecs.map(\.mimeType)).filter(\.enabled).map(\.index))
    return codecs.indices.filter { codecs[$0].isOn && !allowed.contains($0) }.map { codecs[$0] }
  }

  /// `opus/48000,G722/8000`, for the call log.
  public static func summary<C: EngineCodec>(of codecs: [C]) -> String {
    codecs.filter(\.isOn).map { "\($0.mimeType)/\($0.clockRate)" }.joined(separator: ",")
  }
}
