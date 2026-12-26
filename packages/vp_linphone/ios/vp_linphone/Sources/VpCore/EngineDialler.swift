import Foundation

/// The handoff of an emergency number to the phone's own dialler, for a number
/// that came from Siri, a car or the phone's Recents (APP6). Dart does the same
/// for one typed in the app.
public enum EngineDialler {
  /// What an emergency number from one of iOS's own screens leads to.
  public enum Handoff: Equatable, Sendable {
    case open(URL)
    /// An iPad says it can open the link, because it passes calls to a nearby
    /// iPhone. Nobody should depend on that in an emergency (IOS-10).
    case explain(String)
  }

  /// Nil for anything but an emergency number.
  public static func handoff(for number: String, isPad: Bool) -> Handoff? {
    emergencyLink(for: number).map { isPad ? .explain(cannotCall) : .open($0) }
  }

  /// A `tel:` link to 000, 112 or 106, or nil for anything else: nothing but an
  /// emergency number is ever opened from here. The shared rule decides, as
  /// everywhere.
  public static func emergencyLink(for number: String) -> URL? {
    EmergencyNumbers.emergencyNumber(in: number).flatMap { URL(string: "tel:\($0)") }
  }

  /// Call it just before the dialler opens, from the app or from iOS's screens. A
  /// call still waiting for the registration would otherwise be dialled while the
  /// user is talking to emergency services.
  ///
  /// `cancel` runs after this turn of the main queue: the dialler never waits for
  /// it, and is already on its way if anything goes wrong in there.
  @MainActor public static func clearTheWay(
    for number: String, scheduler: any VpScheduling, cancel: @escaping @MainActor () -> Void
  ) {
    if EmergencyNumbers.isEmergency(number) { _ = scheduler.after(0, cancel) }
  }

  /// By the model and never by the idiom, which says phone when an iPhone app runs
  /// on an iPad (IOS-27). Dart's `isIpad` does the same. Anything unknown is an
  /// iPhone: nothing here may keep the dialler from one.
  public static func isPad(model: String, machine: String, onMac: Bool) -> Bool {
    onMac || model.hasPrefix("iPad") || machine.hasPrefix("iPad")
  }

  /// The link waits for the app to come to the front, but not for long: opening
  /// the app much later must not bring up a call to 000.
  public static func isStillWanted(since: Date, now: Date) -> Bool {
    (0...10).contains(now.timeIntervalSince(since))
  }

  /// The emergency sheet's own words (emergency.dart).
  static let cannotCall = "This device can't make emergency calls. Use a mobile phone or a desk phone to call 000."
}

/// What the app says when a call the phone asked for wasn't placed. The words
/// are the app's own, from call_actions.dart and microphone_sheet.dart: the
/// call may have started the app, so Flutter may not be there to say them.
public enum EngineSystemCallFailure {
  /// `error` is nil when it wasn't a phone number.
  public static func words(_ error: VpEngineError?) -> (title: String, text: String?) {
    switch error {
    case .notRegistered: return ("Not connected yet. Try again in a moment.", nil)
    case .microphoneDenied:
      return (
        "Let the app use the microphone",
        "Without it, people can't hear you on calls. It's only used during a call, never in the background."
      )
    default: return ("The call didn't start. Try again.", nil)
    }
  }
}
