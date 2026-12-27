import Foundation

/// What the tests may dial, touch and read on a phone that belongs to somebody.
/// Every dial and every tap goes through here. Plain Foundation, so it can be
/// checked without a phone.
enum Safety {
  // ---- Dialling

  /// The bench's echo number. The app has a button for this one and no other,
  /// and no way to type a number.
  static let numbers: Set<String> = ["720"]

  /// Checked before every dial. The bench's codes are 7 and two more digits, so
  /// nothing that passes can be an emergency number, even if the list were wrong.
  static func mayDial(_ number: String) -> Bool {
    numbers.contains(number) && number.utf8.count == 3 && number.utf8.first == UInt8(ascii: "7")
      && number.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
  }

  // ---- Where

  /// The only three things on the phone the tests look at.
  enum Place: String, CaseIterable {
    case app = "au.com.voiceplatform.vp-linphone-example"
    /// Permission questions and the call banner.
    case springboard = "com.apple.springboard"
    /// Apple's call screen, full size.
    case callScreen = "com.apple.InCallService"
  }

  /// What the test bench calls itself. Apple's call screen is touched only while
  /// it shows this name: a private call may come in during a test.
  static let callerPrefix = "VP Bench"

  /// The caller of the test's first or second call. A call is answered or
  /// declined only under its own name. handset_ui.py rings with the same names.
  static func caller(_ number: Int) -> String { number == 1 ? "VP Bench A" : "VP Bench B" }

  // ---- Buttons

  /// The test app's own, by their words.
  enum AppButton: String, CaseIterable {
    case hangUp = "Hang up"
    case mute = "Mute"
    case unmute = "Unmute"
    case hold = "Hold"
    case resume = "Resume"
    case swap = "Swap"
    case toSpeaker = "Sound: earpiece"
    case toEarpiece = "Sound: speaker"
    // The same through iOS, as Apple's call screen does it (CallKitActions.swift).
    case iOSMute = "iOS mute"
    case iOSUnmute = "iOS unmute"
    case iOSHold = "iOS hold"
    case iOSResume = "iOS resume"
    case iOSSwap = "iOS swap"
    case iOSEnd = "iOS end"
  }

  /// Apple's, while a call rings. Its screen for a call that is up can't be
  /// reached on an unlocked phone. The words vary with the iOS version and between banner and full
  /// screen, so there are several for each.
  enum CallButton: CaseIterable {
    case answer, decline, holdAndAnswer

    var labels: [String] {
      switch self {
      case .answer: ["Accept", "Answer", "Accept call", "Answer call"]
      case .decline: ["Decline", "Decline call", "Reject"]
      case .holdAndAnswer: ["Hold & Accept", "Hold and Accept", "Hold & Answer", "Hold and Answer"]
      }
    }
  }

  /// The label once more just before a tap: the screen may have changed since
  /// the button was found.
  static func mayPress(_ label: String, for button: CallButton) -> Bool {
    button.labels.contains { plain($0) == plain(label) }
  }

  // ---- Questions from iOS

  enum Prompt: String { case microphone, notifications, localNetwork = "local network" }

  /// Nil when it isn't one of the three, or isn't about our app: then nobody
  /// touches it, and its words aren't written down.
  static func prompt(_ words: String) -> Prompt? {
    let words = plain(words)
    guard words.contains("vp call tests") else { return nil }
    if words.contains("microphone") { return .microphone }
    if words.contains("send you notifications") { return .notifications }
    if words.contains("local network") { return .localNetwork }
    return nil
  }

  static let allowLabels = ["Allow", "OK"]

  // ---- The rules, checked

  /// Run before each test. Returns what is wrong, or nil.
  static func selfCheck() -> String? {
    let never = ["000", "112", "106", "911", "999", "0000", "+61 000", "720 ", "7 20", "٧٢٠", "7200", "0355500720", ""]
    if let bad = never.first(where: mayDial) { return "the allow list lets \"\(bad)\" through" }
    if !numbers.allSatisfy(mayDial) { return "the allow list has a number that isn't one of the bench's" }
    let banned = ["emergency", "sos", "facetime", "message", "remind", "contact", "add", "keypad", "slide", "end and"]
    for label in CallButton.allCases.flatMap(\.labels) + AppButton.allCases.map(\.rawValue) {
      if let word = banned.first(where: plain(label).contains) { return "a button's words hold \"\(word)\"" }
    }
    return nil
  }

  /// Case, "&" and odd spaces don't matter.
  static func plain(_ label: String) -> String {
    label.lowercased().replacingOccurrences(of: "&", with: "and")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
