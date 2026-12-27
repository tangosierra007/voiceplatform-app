// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, unnecessary_cast, unused_import, invalid_annotation_target, unnecessary_import

import 'package:json_annotation/json_annotation.dart';

import 'push_token_input_environment.dart';
import 'push_token_input_kind.dart';
import 'push_token_input_provider.dart';

part 'push_token_input.g.dart';

/// Android sends provider and token only, as before; environment and kind are APNs only and refused with fcm. An iPhone puts each of its two tokens: kind voip (the PushKit token; incoming_call is a VoIP push, and from #899 so is call_cancelled) and kind alert (the default; every other type), each with the APNs environment of its build. An APNs token is 64 to 200 hex characters; any other token is refused with 400.
@JsonSerializable()
class PushTokenInput {
  const PushTokenInput({
    required this.provider,
    required this.token,
    this.environment,
    this.kind,
  });
  
  factory PushTokenInput.fromJson(Map<String, Object?> json) => _$PushTokenInputFromJson(json);
  
  final PushTokenInputProvider provider;
  final String token;

  /// APNs only. Default production (TestFlight and the App Store)
  final PushTokenInputEnvironment? environment;

  /// APNs only. Default alert
  final PushTokenInputKind? kind;

  Map<String, Object?> toJson() => _$PushTokenInputToJson(this);
}
