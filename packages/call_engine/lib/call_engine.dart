// CallEngine: the seam between the app's UI (WS4) and the SIP engine (WS3).
//
// Contract owned by mobile-lead (spec 22, section "Call engine"). WS4 builds
// against FakeCallEngine; WS3 implements it in packages/vp_linphone on top of
// liblinphone. A change to this file goes through the lead only.
//
// Rules every implementation keeps:
// - SIP credentials go in through register() and are never readable back,
//   never logged and never part of any event (APP4).
// - Emergency numbers always go to the phone's own dialler, before any
//   permission or registration check; the app never places one itself
//   (decision 139, amended 27 Oct; APP6). isEmergencyNumber() below is the one
//   rule for the UI and the engine. call() throws EmergencyNumberUseDialler for
//   any number it matches, ahead of every other check. If one reaches the
//   platform anyway, the platform still routes it and raises an alert
//   (CLAUDE.md rule 8).
// - Nothing here touches the network except SIP and RTP to the platform edge.
// - Platform-neutral: no Android or iOS type crosses this interface.

import 'dart:async';
import 'dart:typed_data';

/// Where the engine registers. Built from POST /app/v1/devices/me/sip-credentials;
/// held in memory and the platform keystore only.
final class SipAccount {
  const SipAccount({
    required this.authUsername,
    required this.password,
    required this.domain,
    required this.outboundProxy,
    required this.displayName,
    required this.expiresSeconds,
    required this.instanceId,
    this.push,
  });

  /// Per-device auth username (spec 22, Device model). Not the extension's.
  final String authUsername;

  /// The contact's `+sip.instance`, `urn:uuid:<device id>`. The edge accepts
  /// only this device's own id and removes a revoked device's contact by it.
  final String instanceId;

  /// Never logged, never in an event, never returned by any getter.
  final String password;

  /// Tenant SIP domain, for example `democo.sip.voiceplatform.com.au`.
  final String domain;

  /// `sip:sip.voiceplatform.com.au:5061;transport=tls` (plain sip: over TLS, decision 70).
  final String outboundProxy;
  final String displayName;
  final int expiresSeconds;

  /// RFC 8599 contact parameters; null on desktop (no push), and on iOS while
  /// the credentials have no `pushParam`.
  final PushParams? push;

  @override
  String toString() => 'SipAccount($authUsername@$domain)';
}

/// RFC 8599 contact parameters. Android: provider `fcm`, prid the FCM token,
/// param `voiceplatform-app`. iOS: provider `apns`, prid the PushKit (VoIP)
/// token in hex, param the credentials' `pushParam`. A 555 to a REGISTER with
/// these parameters means push is not available now: register again without
/// them, and try with push at the next registration.
final class PushParams {
  const PushParams({
    required this.provider,
    required this.prid,
    required this.param,
  });
  final String provider;
  final String prid;
  final String param;
}

enum RegistrationState { none, progress, ok, cleared, failed }

/// Why registration failed, mapped to what the UI shows.
enum RegistrationFailure {
  badCredentials,
  forbidden,
  network,
  tls,
  timeout,
  unknown,
}

final class RegistrationEvent {
  const RegistrationEvent(this.state, {this.failure, this.sipCode});
  final RegistrationState state;
  final RegistrationFailure? failure;
  final int? sipCode;
}

enum CallDirection { incoming, outgoing }

enum CallState {
  /// Outgoing: INVITE sent, no answer yet.
  dialling,

  /// Outgoing: 180 or 183 received.
  ringing,

  /// Incoming: ringing on this device.
  incoming,
  connected,
  heldByMe,
  heldByRemote,

  /// Attended transfer in progress from this call.
  transferring,
  ended,
}

enum EndReason {
  local,
  remote,
  declined,
  busy,
  noAnswer,

  /// Answered on another device (SIP CANCEL with Reason "Call completed elsewhere").
  answeredElsewhere,

  /// Sent to voicemail by this device.
  toVoicemail,
  networkLost,
  failed,
}

enum AudioRoute { earpiece, speaker, bluetooth, wiredHeadset, car }

/// Facts the platform puts in SIP headers for the incoming screen (A7, B27).
/// Same fields as the push payload; never more than the screen shows (APP5).
/// A push-woken device's INVITE also carries `X-VP-Push-Id`: the `pushId` of
/// the `incoming_call` push that woke it (#888), to match the call to its
/// push. No header means unknown (match by time), not "not pushed".
final class IncomingInfo {
  const IncomingInfo({
    this.calledNumber,
    this.calledLabel,
    this.alsoRinging = const [],
    this.repeatCount,
    this.lastAnsweredBy,
    this.lastAnsweredAt,
  });

  /// E.164 of the number or group dialled, for example `+61355501201`.
  final String? calledNumber;

  /// `Sales`, `Sales group`.
  final String? calledLabel;

  /// Display strings, for example `Mia's desk phone`.
  final List<String> alsoRinging;

  /// Calls from this number this week including this one (3 shows "3rd call this week").
  final int? repeatCount;
  final String? lastAnsweredBy;
  final DateTime? lastAnsweredAt;
}

final class CallSnapshot {
  const CallSnapshot({
    required this.id,
    required this.direction,
    required this.state,
    required this.remoteNumber,
    this.remoteName,
    this.startedAt,
    this.connectedAt,
    this.muted = false,
    this.encrypted = false,
    this.hdAudio = false,
    this.incoming,
    this.endReason,
    this.callerApplied,
  });

  /// Engine-local call id, stable for the life of the call.
  final String id;
  final CallDirection direction;
  final CallState state;

  /// As the platform sent it; `anonymous` for withheld.
  final String remoteNumber;
  final String? remoteName;
  final DateTime? startedAt;
  final DateTime? connectedAt;
  final bool muted;

  /// True when TLS signalling and SRTP media are both in use.
  final bool encrypted;

  /// True for a wideband codec (Opus, G.722). App devices offer Opus first
  /// (decision 135).
  final bool hdAudio;
  final IncomingInfo? incoming;
  final EndReason? endReason;

  /// On an outgoing call, the caller ID the platform actually presented:
  /// `withheld` or an E.164 number, from `X-VP-Caller-Applied` in its 18x or
  /// 200 (follow-up 51). Null until the platform says, and on an incoming
  /// call. The in-call screen shows this, never what the user asked for.
  final String? callerApplied;
}

/// Engine-wide audio facts for the in-call screen.
final class AudioState {
  const AudioState({required this.route, required this.available});
  final AudioRoute route;
  final Set<AudioRoute> available;
}

sealed class CallEngineError implements Exception {
  const CallEngineError(this.message);
  final String message;
}

/// The number is an emergency number: the UI opens the phone's dialler with it.
final class EmergencyNumberUseDialler extends CallEngineError {
  const EmergencyNumberUseDialler()
    : super('Emergency numbers use the phone dialler');
}

/// The emergency number [dialled] dials, as the phone's dialler takes it
/// ("000", "112" or "106"); null when it is not one. The one emergency rule
/// for the UI and the engine; [isEmergencyNumber] is this != null. Anything
/// that could become 000, 112 or 106 goes to the phone's own dialler (TJ).
///
/// First only the ASCII digits and "+", "*" and "#" are kept, so spaces of
/// any kind, punctuation and invisible characters never hide one (the Kotlin
/// backstop keeps the same characters). Then, in order:
/// - every leading caller-ID prefix: "1831", "1832", "#31#" or "*31#"
///   ("1831 000", "1831 1831 000", "#31#1832 112"; TJ);
/// - then only the digits count, so a "+", "*" or "#" doesn't hide one, and
///   each step below applies at most once;
/// - an international prefix in front of 61: "0011 61" (from Australia) or
///   "00 61";
/// - the country code 61: "+61 000", "61 000", "0061 000", and also
///   "61000", "61112" and "61106" written together;
/// - after "+61", "0061" or "0011 61", a leftover "00" is 000 ("+61 00");
///   a bare "61 00" is not;
/// - a trunk 0: "0000", "+61 0 112", "+61 (0) 106".
/// What is left must be exactly 000, 112 or 106: "0001", "1120",
/// "+61 0001" and "1833 000" are not emergency numbers.
///
/// The rule reads the number as typed and also as the engine would dial it
/// (the Kotlin `Rules.dialString`: the ASCII digits, "*" and "#", and a "+"
/// only as the first character after leading whitespace). Either one being
/// an emergency number is enough, so this only ever adds forms. "18+31 000"
/// dials 1831000, which the platform routes as 000 (CLAUDE.md rule 8), so it
/// goes to the phone's dialler too, as does "(+1831) 000". "+1831 000" dials
/// +1831000, which neither reading takes as 000.
String? emergencyNumberIn(String dialled) =>
    _emergencyRule(dialled) ?? _emergencyRule(_dialledForm(dialled));

/// The number as the engine dials it: a mirror of the Kotlin
/// `Rules.dialString` (packages/vp_linphone). A "+" is kept only as the first
/// character once leading whitespace, as Kotlin's `Char.isWhitespace()` reads
/// it, is skipped.
String _dialledForm(String dialled) {
  final out = StringBuffer();
  var leading = true;
  for (final c in dialled.runes) {
    if (leading && _kotlinWhitespace(c)) continue;
    final first = leading;
    leading = false;
    if ((c >= 0x30 && c <= 0x39) || c == 0x2A || c == 0x23) {
      out.writeCharCode(c);
    } else if (c == 0x2B && first) {
      out.writeCharCode(c);
    }
  }
  return out.toString();
}

/// Kotlin's `Char.isWhitespace()` on the JVM and Android: Java's
/// `Character.isWhitespace` or `Character.isSpaceChar` (tab to carriage
/// return, the four separators U+001C to U+001F, and the Zs, Zl and Zp
/// characters). Not U+0085 or U+FEFF, which Dart's own `trim` takes.
bool _kotlinWhitespace(int c) =>
    (c >= 0x09 && c <= 0x0D) ||
    (c >= 0x1C && c <= 0x20) ||
    c == 0xA0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200A) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202F ||
    c == 0x205F ||
    c == 0x3000;

/// The rule on one reading of the number (see [emergencyNumberIn]).
String? _emergencyRule(String dialled) {
  final kept = dialled.replaceAll(RegExp(r'[^0-9+*#]'), '');
  final prefix = RegExp(r'^(?:[#*]31#|183[12])');
  var rest = kept;
  while (prefix.hasMatch(rest)) {
    rest = rest.replaceFirst(prefix, '');
  }
  var d = rest.replaceAll(RegExp(r'[^0-9]'), '');
  var international = rest.startsWith('+');
  for (final idd in ['0011', '00']) {
    if (d.startsWith('${idd}61')) {
      d = d.substring(idd.length);
      international = true;
      break;
    }
  }
  if (d.startsWith('61')) {
    d = d.substring(2);
    if (international && d == '00') d = '000';
  }
  if (d.length == 4 && d.startsWith('0')) d = d.substring(1);
  return const {'000', '112', '106'}.contains(d) ? d : null;
}

/// True for 000, 112 and 106 however they are written: alone, with a trunk
/// 0, after +61, 61, 0061 or 0011 61, or after a caller-ID prefix, as typed
/// or as the engine dials it ([emergencyNumberIn]).
bool isEmergencyNumber(String dialled) => emergencyNumberIn(dialled) != null;

final class NotRegistered extends CallEngineError {
  const NotRegistered() : super('Not registered');
}

final class MicrophoneDenied extends CallEngineError {
  const MicrophoneDenied() : super('Microphone permission not granted');
}

final class NoSuchCall extends CallEngineError {
  const NoSuchCall(String id) : super('No call $id');
}

final class InvalidState extends CallEngineError {
  const InvalidState(super.message);
}

abstract interface class CallEngine {
  /// Starts the engine (Android: the foreground service and one liblinphone Core).
  Future<void> start();
  Future<void> stop();

  /// Registers with the given account; replaces any earlier one.
  Future<void> register(SipAccount account);

  /// Unregisters and forgets the account (sign-out, revoke, update required).
  Future<void> unregister();

  /// Refreshes the RFC 8599 params after an FCM token change, without dropping calls.
  Future<void> updatePush(PushParams push);
  Stream<RegistrationEvent> get registration;

  /// Places a call. [callerId] is an E.164 from GET /app/v1/me/caller-ids or
  /// `withheld`; null uses the extension default. Sent as the X-VP-Caller-Id
  /// header; the edge passes it on from an app device only, and the dialplan
  /// checks it against the numbers the extension may present (rule 6; a
  /// refused one keeps the extension's own). What was really presented comes
  /// back as [CallSnapshot.callerApplied] (follow-up 51).
  /// Throws [EmergencyNumberUseDialler] for any number [isEmergencyNumber]
  /// matches, before any other check; otherwise [NotRegistered] when no
  /// account is held.
  Future<String> call(String number, {String? callerId});
  Future<void> answer(String callId);

  /// Decline: 486 for this device only; other devices keep ringing.
  Future<void> decline(String callId);

  /// "To voicemail": 302 to the extension's voicemail (A5).
  Future<void> toVoicemail(String callId);
  Future<void> hangup(String callId);
  Future<void> hold(String callId);
  Future<void> resume(String callId);
  Future<void> setMuted(bool muted);
  Future<void> sendDtmf(String callId, String digits);

  /// Blind transfer (REFER) to [target], an extension or number.
  Future<void> transferBlind(String callId, String target);

  /// Attended transfer: [callId] is on hold, [consultCallId] is the call to the
  /// colleague; REFER with Replaces joins them.
  Future<void> transferAttended(String callId, String consultCallId);

  /// Local 3-way: mixes both calls on this device.
  Future<void> merge(String callIdA, String callIdB);
  Future<void> setAudioRoute(AudioRoute route);
  Stream<AudioState> get audio;

  /// Every change to any call, latest snapshot per call.
  Stream<CallSnapshot> get calls;
  List<CallSnapshot> get activeCalls;

  /// Input level 0..1 at about 20 Hz while a call is connected, for the waveform.
  Stream<double> get inputLevel;

  /// The rotating log for the most recent call, already scrubbed of passwords,
  /// tokens and full numbers (APP9), for "Send call logs to support".
  /// Returned gzip-compressed.
  Future<Uint8List> exportLastCallLog();
}
