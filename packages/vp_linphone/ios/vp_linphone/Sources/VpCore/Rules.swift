import Foundation

/// Dial-string rules, the same as the Kotlin `Rules`. The emergency rule is
/// `EmergencyNumbers`; it is passed in where a rule here needs it.
///
/// Everything works on Unicode scalars, never on Characters: Swift joins a
/// digit and a following combining mark into one Character that no longer
/// equals the digit, and Kotlin and Dart still see the digit.
public enum Rules {

  /// The checks a call makes, in order, as the error to throw or nil to place
  /// it. An emergency number is refused first, before the account, the
  /// registration and the microphone (decision 139 as amended): the app never
  /// places one; the UI opens the phone's dialler.
  ///
  /// The number is checked as written, by the shared rule, exactly as on Android.
  ///
  /// `emergencyNumber` is `EmergencyNumbers.emergencyNumber(in:)`. It has no
  /// default, so no caller can leave the check out.
  public static func callGate(
    number: String,
    hasAccount: Bool,
    registered: Bool,
    microphone: Bool,
    emergencyNumber: (String) -> String?
  ) -> VpEngineError? {
    if emergencyNumber(number) != nil {
      return .emergencyUseDialler
    }
    if !hasAccount || !registered { return .notRegistered }
    if !microphone { return .microphoneDenied }
    return nil
  }

  /// Keeps ASCII digits, `*`, `#` and a leading `+`; drops everything else,
  /// other Unicode digits included (as the emergency rule does).
  public static func dialString(_ number: String) -> String {
    let trimmed = number.unicodeScalars.drop { $0.properties.isWhitespace }
    var out = String.UnicodeScalarView()
    for (i, c) in trimmed.enumerated() where isDialScalar(c) || (c == "+" && i == 0) {
      out.append(c)
    }
    return String(out)
  }

  /// A user part we can put in a SIP URI: an extension, a number, or a feature code.
  public static func isDialable(_ dial: String) -> Bool {
    let rest = dial.unicodeScalars.drop { $0 == "+" }
    return dial.unicodeScalars.count <= 32 && !rest.isEmpty && rest.allSatisfy(isDialScalar)
  }

  public static func isValidDtmf(_ digits: String) -> Bool {
    let s = digits.unicodeScalars
    return (1...64).contains(s.count) && s.allSatisfy { isDialScalar($0) || ("A"..."D") ~= $0 || ("a"..."d") ~= $0 }
  }

  /// `urn:uuid:<uuid>` (the contract's instanceId) to the bare lower-case UUID
  /// liblinphone keeps in `[misc] uuid`; nil if it isn't one.
  public static func instanceUuid(_ instanceId: String) -> String? {
    let v = instanceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let prefix = "urn:uuid:"
    guard v.hasPrefix(prefix) else { return nil }
    let bare = String(v.dropFirst(prefix.count))
    let groups = bare.unicodeScalars.split(separator: "-", omittingEmptySubsequences: false)
    guard groups.map(\.count) == [8, 4, 4, 4, 12],
      groups.joined().allSatisfy({ ("0"..."9") ~= $0 || ("a"..."f") ~= $0 })
    else { return nil }
    return bare
  }

  private static func isDialScalar(_ c: Unicode.Scalar) -> Bool {
    ("0"..."9") ~= c || c == "*" || c == "#"
  }
}
