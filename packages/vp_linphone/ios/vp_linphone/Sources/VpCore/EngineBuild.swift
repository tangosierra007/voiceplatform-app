import Foundation

/// Facts about this build that change what the engine does.
public enum EngineBuild {

  /// G8: a debug build may trust one extra CA for SIP TLS, the test stack's.
  /// The root CA data to give liblinphone: `bundled` and then the test CA, or
  /// nil to keep liblinphone's own roots. The server certificate and its name
  /// are checked either way.
  ///
  /// `testCa` is the `VP_TEST_CA_B64` dart define, base64 of the CA's PEM file,
  /// as on Android.
  public static func rootCaData(debug: Bool, testCa: String?, bundled: String?) throws -> String? {
    guard debug, let testCa, !testCa.isEmpty else { return nil }
    guard let data = Data(base64Encoded: testCa, options: .ignoreUnknownCharacters),
      let pem = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !pem.isEmpty
    else { throw VpEngineError.invalidState("The test CA is not base64 of a PEM file") }
    guard !pem.contains("PRIVATE KEY") else {
      throw VpEngineError.invalidState("The test CA holds a private key; give the certificate only")
    }
    guard pem.contains("-----BEGIN CERTIFICATE-----") else {
      throw VpEngineError.invalidState("The test CA holds no PEM certificate")
    }
    let roots = bundled?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return (roots.isEmpty ? [pem] : [roots, pem]).joined(separator: "\n") + "\n"
  }

  /// Which of Apple's push services this build's tokens belong to: `sandbox` or
  /// `production`. `profile` is the app's embedded.mobileprovision, a signed
  /// blob with a plist inside. TestFlight and App Store builds have none, and
  /// theirs are always production.
  public static func pushEnvironment(profile: Data?) -> String {
    guard let profile,
      let key = profile.range(of: Data("<key>aps-environment</key>".utf8)),
      let open = profile.range(of: Data("<string>".utf8), in: key.upperBound..<profile.endIndex),
      let close = profile.range(of: Data("</string>".utf8), in: open.upperBound..<profile.endIndex)
    else { return "production" }
    return profile[open.upperBound..<close.lowerBound] == Data("development".utf8) ? "sandbox" : "production"
  }

  /// The keychain outlives a deleted app, UserDefaults doesn't: an account with
  /// no mark beside it is from an earlier install, and nobody has signed in to
  /// this one. Only decided with the phone unlocked, where both can be read.
  public static func isLeftover(marked: Bool, unlocked: Bool) -> Bool {
    unlocked && !marked
  }
}
