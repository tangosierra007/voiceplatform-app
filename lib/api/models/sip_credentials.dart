// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, unnecessary_cast, unused_import, invalid_annotation_target, unnecessary_import

import 'package:json_annotation/json_annotation.dart';

part 'sip_credentials.g.dart';

/// Maps one to one onto `SipAccount` in `call_engine.dart`
@JsonSerializable()
class SipCredentials {
  const SipCredentials({
    required this.authUsername,
    required this.instanceId,
    required this.password,
    required this.domain,
    required this.outboundProxy,
    required this.displayName,
    required this.expiresSeconds,
    this.pushParam,
  });
  
  factory SipCredentials.fromJson(Map<String, Object?> json) => _$SipCredentialsFromJson(json);
  
  final String authUsername;

  /// The contact's `+sip.instance`: `urn:uuid:` and this device's id. The edge refuses any other instance and removes a revoked device's contact by it.
  final String instanceId;
  final String password;
  final String domain;
  final String outboundProxy;
  final String displayName;

  /// The Expires to ask for: 604800 (7 days); an iPhone given a `pushParam` gets the platform's APNs contact lifetime instead (2592000, 30 days, by default).
  final int expiresSeconds;

  /// The contact's RFC 8599 `pn-param`, per platform: `voiceplatform-app` on Android (`pn-provider=fcm`), `<Team ID>.au.com.voiceplatform.app.voip` on iOS (`pn-provider=apns`). Absent on iOS while the platform has no Team ID: the app then registers without `pn-` parameters. The edge refuses any other. A 555 (Push Notification Service Not Supported) to a REGISTER with these `pn-` parameters means push is not available now, even with a `pushParam`: register again without `pn-` parameters, and try with push at the next registration.
  final String? pushParam;

  Map<String, Object?> toJson() => _$SipCredentialsToJson(this);
}
