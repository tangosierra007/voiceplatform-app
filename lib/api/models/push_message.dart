// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, unnecessary_cast, unused_import, invalid_annotation_target, unnecessary_import

import 'package:json_annotation/json_annotation.dart';

import 'push_message_type.dart';

part 'push_message.g.dart';

/// The push from the push gateway (WS2). Carries no caller or message content (APP5):.
/// the app wakes and fetches. Incoming-call facts come in the SIP INVITE headers (spec.
/// 22, Incoming call path), not the push. The gateway refuses any other field, and.
/// `deviceId` is on `signed_out` only, which always carries it.
///
/// Android (FCM): a data-only message, high priority; `data` is exactly these fields.
///
/// iPhone (APNs), by type. The topic is the app's bundle id, `au.com.voiceplatform.app`,.
/// with `.voip` added for a VoIP push:.
/// - `incoming_call`: a VoIP push (`apns-push-type: voip`, topic.
///   `au.com.voiceplatform.app.voip`, to the PushKit token). PushKit hands the app the.
///   whole payload, which is exactly `{"type", "pushId", "sentAt"}`, with no `aps`.
/// - `call_cancelled`: from #899, after iOS's device proof: a VoIP push like.
///   `incoming_call`, exactly `{"type", "pushId", "sentAt"}` with no `aps`, under its.
///   call's `pushId`, and only to an iPhone whose branch never got the call's INVITE.
///   (the SIP CANCEL ends a call that rang). Because it is a VoIP push, the app must.
///   report it to CallKit under the call's UUID (CallKit answers `callUUIDAlreadyExists`.
///   while the call still shows) and then end it at once (`.remoteEnded`), or iOS kills.
///   the app and in time stops its VoIP pushes. That is the device proof #899 is gated.
///   on. Until then `call_cancelled` is not sent to APNs.
/// - `voicemail` and `message`: an alert (`apns-push-type: alert`, topic.
///   `au.com.voiceplatform.app`, to the alert token). The payload is.
///   `{"aps": {"alert": {"loc-key": "push.<type>"}, "sound": "default", "badge"}, "type",.
///   "pushId", "sentAt"}`, where `badge` is the user's whole count when the API gives.
///   one, and is left out when it doesn't.
/// - `signed_out`: an alert that also wakes the app and clears the badge, to the alert.
///   token: `{"aps": {"alert": {"loc-key": "push.signed_out"}, "content-available": 1,.
///   "badge": 0}, "type", "pushId", "sentAt", "deviceId"}`.
/// - `config`: a background push (`apns-push-type: background`, topic.
///   `au.com.voiceplatform.app`, to the alert token): `{"aps": {"content-available": 1},.
///   "type", "pushId", "sentAt"}`, with no alert, sound or badge.
/// - The app localises an alert's `loc-key`; the text is never content. No push sets.
///   `mutable-content`.
/// - Headers: `apns-priority: 10`, except `config`'s 5 (Apple's rule for a background.
///   push). `apns-id` is the `pushId`, except on a `call_cancelled` (from #899), whose.
///   `apns-id` is a random id of its own. `apns-expiration`, in epoch seconds, is.
///   `sentAt` plus 10 s for `incoming_call` and `call_cancelled`, `sentAt` plus 7 days.
///   for `voicemail`, `message` and `signed_out`, and `0` for `config` (now or never).
///   `voicemail`, `message` and `signed_out` each go under `apns-collapse-id` equal to.
///   their type, so a phone that comes back gets only the latest of each.
///
@JsonSerializable()
class PushMessage {
  const PushMessage({
    required this.type,
    required this.pushId,
    required this.sentAt,
    this.deviceId,
  });
  
  factory PushMessage.fromJson(Map<String, Object?> json) => _$PushMessageFromJson(json);
  
  final PushMessageType type;

  /// For de-duplication and the Homer trace. Random per push, and per device for a call push: an `incoming_call`'s is the edge's lower-case v4 UUID (#888), and a push-woken device's INVITE carries the same id in `X-VP-Push-Id`, so the app matches the call to its push by it; an INVITE without the header means unknown (match by time), not 'not pushed'. A `call_cancelled` reuses its call's `pushId` on an iPhone (from #899), so it is never a duplicate of its call's push; on Android it has a fresh one.
  final String pushId;
  final DateTime sentAt;

  /// signed_out only, and always on it: the app device signed out, the id the app got at sign-in. The app acts only when it is its own device id (a push can arrive late, after another sign-in on the phone). The API sends it only once that device's SIP registration and PushKit token are gone.
  final String? deviceId;

  Map<String, Object?> toJson() => _$PushMessageToJson(this);
}
