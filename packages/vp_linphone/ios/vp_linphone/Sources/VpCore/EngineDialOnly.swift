import Foundation

/// The only numbers a test build may call, for a session on a lab platform. From
/// `VPDialOnly` in Info.plist, which tool/ios/debug_info_plist.sh writes from the
/// `VP_DIAL_ONLY` dart define, and never in a release build. Dart holds the same
/// list (dial_only.dart); this one
/// also covers a transfer, and a call from a contact's card.
///
/// Asked after the emergency check, never before it. It can only refuse.
public struct EngineDialOnly: Sendable {
  public static let off = EngineDialOnly(nil)

  /// Nil when nothing is restricted.
  private let allowed: Set<String>?

  /// `list` is comma separated. One that is there but names no number allows
  /// nothing: a typing mistake must not turn the restriction off. Neither may one
  /// widen it, so a list with a single entry that is never allowed allows nothing.
  public init(_ list: String?) {
    guard let list else {
      allowed = nil
      return
    }
    let entries = list.split(separator: ",").map(String.init)
    allowed = entries.contains(where: Self.isNever) ? [] : Set(entries.map(Rules.dialString).filter(Rules.isDialable))
  }

  /// Such a build uses no push either: no token leaves the phone, and the SIP
  /// contact has no `pn-` parameters.
  public var isOn: Bool { allowed != nil }

  public func allows(_ number: String) -> Bool {
    guard let allowed else { return true }
    return !Self.isNever(number) && allowed.contains(Rules.dialString(number))
  }

  /// What no list can allow. Calls stay inside the lab, never to an emergency
  /// number, and never to 201, which is reserved there. So it has to look like an
  /// extension: up to five digits, no 0 or + in front, and no caller-ID prefix.
  public static func isNever(_ entry: String) -> Bool {
    let kept = String(String.UnicodeScalarView(entry.unicodeScalars.filter { !$0.properties.isWhitespace }))
    if EmergencyNumbers.isEmergency(kept) { return true }
    if kept.unicodeScalars.contains(where: { !"0123456789*#".unicodeScalars.contains($0) }) { return true }
    let digits = kept.filter { $0 != "*" && $0 != "#" }
    return digits.hasPrefix("0") || digits == reservedExtension || digits.count > 5
      || ["1831", "1832", "#31#", "*31#"].contains(where: kept.hasPrefix)
  }

  private static let reservedExtension = "201"
}
