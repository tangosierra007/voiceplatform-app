// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, unnecessary_cast, unused_import, invalid_annotation_target, unnecessary_import

import 'package:dio/dio.dart';
import 'package:retrofit/retrofit.dart';

import '../models/app_config.dart';
import '../models/auth_email_requests_request_id_resend_request_body.dart';
import '../models/auth_licence_requests_request_body.dart';
import '../models/complete_input.dart';
import '../models/email_request_accepted.dart';
import '../models/email_request_input.dart';
import '../models/platform.dart';
import '../models/qr_complete_input.dart';
import '../models/refresh_input.dart';
import '../models/session.dart';
import '../models/tokens.dart';

part 'signin_client.g.dart';

@RestApi()
abstract class SigninClient {
  factory SigninClient(Dio dio, {String? baseUrl, ParseErrorLogger? errorLogger}) = _SigninClient;

  /// Minimum and recommended app versions (AppUpdate)
  @GET('/config')
  Future<AppConfig> getConfig({
    @Query('platform') required Platform platform,
  });

  /// Start sign-in by email (AppSignIn).
  ///
  /// The app generates a 32-byte request secret, keeps it in memory, and sends it here. The.
  /// email holds a link and a 6-digit code, both tied to this request; completing needs the.
  /// secret, so a forwarded link is useless (APP1). Same 202 whether or not the email exists,.
  /// is an end user, or is Advanced (APP2). Rate limited per email and per IP (429).
  @POST('/auth/email-requests')
  Future<EmailRequestAccepted> postAuthEmailRequests({
    @Body() required EmailRequestInput body,
  });

  /// Send again (AppCode timer)
  @POST('/auth/email-requests/{requestId}/resend')
  Future<EmailRequestAccepted> postAuthEmailRequestsRequestIdResend({
    @Path('requestId') required String requestId,
    @Body() required AuthEmailRequestsRequestIdResendRequestBody body,
  });

  /// Finish sign-in with the code or the link token, and bind this device.
  ///
  /// Exactly one of `code` or `linkToken`. Single use, 10 minutes, the request locks after.
  /// 5 wrong codes (APP1). Refused for Basic extensions with 403 `licence_basic` (APP3). The.
  /// device's public key (Android Keystore, P-256) is bound to the refresh token. A user.
  /// already at 5 app and desktop devices gets 409 `device_limit` (A3).
  @POST('/auth/email-requests/{requestId}/complete')
  Future<Session> postAuthEmailRequestsRequestIdComplete({
    @Path('requestId') required String requestId,
    @Body() required CompleteInput body,
  });

  /// Sign in from the QR on the end user portal ("Scan the QR code instead").
  ///
  /// The portal's "Sign in the VoicePlatform app" QR (new `POST /v1/me/app-qr`, WS1 1.1) holds.
  /// `vpapp://signin/<qrToken>`: 32 random bytes, SHA-256 stored, single use, 10 minutes,.
  /// refused for Basic at generation and here.
  @POST('/auth/qr/complete')
  Future<Session> postAuthQrComplete({
    @Body() required QrCompleteInput body,
  });

  /// New access token; rotates the refresh token.
  ///
  /// Signed with the device key. Re-checks the licence (APP3), the device's revocation and.
  /// the minimum version. Reuse of an old refresh token revokes the device, with one exception.
  /// for a lost answer (decisions 505 and 511): for 24 hours after a rotation, the refresh.
  /// token that rotation spent, sent again with a valid signature from the same device's key.
  /// while its replacement has never been used and has not expired, answers 200 with that same.
  /// replacement and no new rotation, after the same checks as a refresh; the access token is.
  /// the rotation's own while it is live, else a new one.
  @POST('/auth/refresh')
  Future<Tokens> postAuthRefresh({
    @Body() required RefreshInput body,
  });

  /// A sign-out made with no network, sent on the next connection.
  ///
  /// When Sign out can't reach the platform, the app signs the refresh token it held with.
  /// the device key over `sign-out.<deviceId>.<refreshToken>.<timestamp>` (the timestamp of.
  /// the sign-out), keeps only that record, clears everything else, and sends it here first.
  /// on its next connection, once. Revokes the device as Sign out does (its registration.
  /// removed, tokens and push token ended, audited `app.device_revoked` with reason.
  /// `signed_out`). Accepted up to 30 days after the timestamp. 204 also when the device was.
  /// already revoked; 401 `refresh_invalid` for a wrong signature, token or age. Limited per.
  /// source address: 30 posts in 10 minutes, then 503 `rate_limited` with Retry-After (FU347).
  /// On 204, or on a platform 4xx (JSON with an `error` code) other than 404, 408, 426 and 429,.
  /// the app drops the record. On those four, on no answer, on a 5xx or on an answer that isn't.
  /// the platform's, it keeps it for the next connection.
  @POST('/auth/sign-out')
  Future<void> postAuthSignOut({
    @Body() required RefreshInput body,
  });

  /// "Ask my admin to upgrade" (AppBasic, A6).
  ///
  /// Carries the `refusalToken` from a `licence_basic` refusal (single use, 1 hour). Notifies.
  /// the tenant admins in the portal and by email, linking to the extension's licence.
  /// setting. One open request per extension; a repeat answers 202 without a new email.
  /// Audited `app.licence_requested`.
  @POST('/auth/licence-requests')
  Future<void> postAuthLicenceRequests({
    @Body() required AuthLicenceRequestsRequestBody body,
  });
}
