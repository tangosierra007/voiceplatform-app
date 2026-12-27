import Foundation

/// Which SRTP suites a call may use.
public enum EngineSrtp {
  /// For liblinphone's `srtpCryptoSuites`: this one only. Every SRTP
  /// implementation must have it (RFC 3711, 5), and nothing we have says that the
  /// edge takes another. liblinphone's own list starts with
  /// AEAD_AES_128_GCM.
  ///
  /// Never one below it: no 32-bit tag, nothing without encryption or
  /// authentication.
  public static let suites = "AES_CM_128_HMAC_SHA1_80"
}

extension EngineSrtp {
  /// The registered name (IANA, SDP Security Descriptions) of liblinphone's
  /// `SrtpSuite`, for the call log. Nil until both directions have their keys.
  public static func name(ofSuite raw: Int) -> String? {
    switch raw {
    case 0: return "AES_CM_128_HMAC_SHA1_80"
    case 1: return "AES_CM_128_HMAC_SHA1_32"
    case 2: return "AES_192_CM_HMAC_SHA1_80"
    case 3: return "AES_192_CM_HMAC_SHA1_32"
    case 4: return "AES_256_CM_HMAC_SHA1_80"
    case 5: return "AES_256_CM_HMAC_SHA1_32"
    case 6: return "AEAD_AES_128_GCM"
    case 7: return "AEAD_AES_256_GCM"
    default: return nil
    }
  }
}
