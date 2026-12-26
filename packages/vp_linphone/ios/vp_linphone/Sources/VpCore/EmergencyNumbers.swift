import Foundation

/// A mirror of the contract's `emergencyNumberIn()` (packages/call_engine),
/// which stays the one rule. The Dart engine refuses these before anything
/// reaches Swift; this copy is the native backstop, so no INVITE and no CallKit
/// call can ever be made for one. Dart, Kotlin and this are tested against the
/// same table, `packages/vp_linphone/test/fixtures/emergency_numbers.txt`.
public enum EmergencyNumbers {
  /// The emergency number `dialled` dials, as the phone's dialler takes it
  /// ("000", "112" or "106"); nil when it is not one.
  public static func emergencyNumber(in dialled: String) -> String? {
    // Scalars, not Characters: Swift joins a digit and an invisible or
    // combining mark into one Character, which would hide the digit.
    // ASCII digits only, as in Dart and Kotlin.
    let kept = dialled.unicodeScalars.filter { isDigit($0) || $0 == "+" || $0 == "*" || $0 == "#" }
    var rest = String(String.UnicodeScalarView(kept))
    // Every leading caller-ID prefix, not just one ("1831 1831 000").
    while let prefix = callerIdPrefixes.first(where: rest.hasPrefix) {
      rest.removeFirst(prefix.count)
    }

    // Then only the digits count, and each step applies at most once.
    var digits = rest.filter { $0 != "+" && $0 != "*" && $0 != "#" }
    var international = rest.hasPrefix("+")
    for idd in ["0011", "00"] where digits.hasPrefix(idd + "61") {
      digits.removeFirst(idd.count)
      international = true
      break
    }
    if digits.hasPrefix("61") {
      digits.removeFirst(2)
      // "+61 00" is 000; a bare "61 00" is not.
      if international && digits == "00" { digits = "000" }
    }
    // A trunk 0: "0000", "+61 0 112".
    if digits.count == 4 && digits.hasPrefix("0") { digits.removeFirst() }
    return numbers.contains(digits) ? digits : nil
  }

  /// True for 000, 112 and 106 however they are written.
  public static func isEmergency(_ dialled: String) -> Bool {
    emergencyNumber(in: dialled) != nil
  }

  private static let numbers: Set<String> = ["000", "112", "106"]
  private static let callerIdPrefixes = ["#31#", "*31#", "1831", "1832"]

  private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
    ("0"..."9").contains(scalar)
  }
}
