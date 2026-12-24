import 'package:dio/dio.dart';
import 'package:vp_linphone/vp_linphone.dart'
    show VpPushEnvironment, VpPushKind, VpPushProvider, VpPushToken;

import '../net/api.dart';

/// [t] as the contract carries it. The one place that maps it.
///
/// `environment` and `kind` say which of Apple's services the token belongs
/// to, and which of an iPhone's two tokens it is. The API refuses both with
/// fcm, so Android never sends them. An environment the build couldn't tell is
/// left out: the API then takes production.
PushTokenInput pushTokenInput(VpPushToken t) {
  final apns = t.provider == VpPushProvider.apns;
  return PushTokenInput(
    provider: apns ? PushTokenInputProvider.apns : PushTokenInputProvider.fcm,
    token: t.token,
    environment: !apns
        ? null
        : switch (t.environment) {
            VpPushEnvironment.sandbox => PushTokenInputEnvironment.sandbox,
            VpPushEnvironment.production =>
              PushTokenInputEnvironment.production,
            null => null,
          },
    kind: !apns
        ? null
        : switch (t.kind) {
            VpPushKind.voip => PushTokenInputKind.voip,
            VpPushKind.alert => PushTokenInputKind.alert,
            null => null,
          },
  );
}

/// The API refused the token itself (400): the same one would be refused each
/// time. An iPhone doesn't send it again in this sign-in; a new token, the next
/// sign-in and the next start of the app each get one try.
bool isRefusedPushToken(Object error) =>
    error is DioException && error.response?.statusCode == 400;
