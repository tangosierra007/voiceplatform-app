// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, unnecessary_cast, unused_import, invalid_annotation_target, unnecessary_import

import 'package:json_annotation/json_annotation.dart';

/// APNs only. Default production (TestFlight and the App Store)
@JsonEnum()
enum PushTokenInputEnvironment {
  @JsonValue('sandbox')
  sandbox('sandbox'),
  @JsonValue('production')
  production('production'),
  /// Default value for all unparsed values, allows backward compatibility when adding new values on the backend.
  $unknown(null);

  const PushTokenInputEnvironment(this.json);

  factory PushTokenInputEnvironment.fromJson(String json) => values.firstWhere(
        (e) => e.json == json,
        orElse: () => $unknown,
      );

  final String? json;
  String toJson() {
    final value = json;
    if (value == null) {
      throw StateError('Cannot convert enum value with null JSON representation to String. '
          'This usually happens for \$unknown or @JsonValue(null) entries.');
    }
    return value as String;
  }

  @override
  String toString() => json?.toString() ?? super.toString();
  /// Returns all defined enum values excluding the $unknown value.
  static List<PushTokenInputEnvironment> get $valuesDefined => values.where((value) => value != $unknown).toList();
}
