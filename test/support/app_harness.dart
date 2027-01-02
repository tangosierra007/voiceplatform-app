import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/app.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/dial_only.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/calls/held_answer.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/links.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/diagnostics/diagnostics.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/platform/phone.dart';
import 'package:voiceplatform_app/engine/alerts.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/engine/phone_extras.dart';
import 'package:voiceplatform_app/features/auto_refresh.dart';
import 'package:voiceplatform_app/features/me/me_data.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/screens/me/me_screen.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
import 'package:vp_linphone/vp_linphone.dart'
    show VpCommandFailure, VpHeldAnswers;

import '../../tool/mock_server/fixtures.dart' as fx;
import 'call_fakes.dart';
import 'fake_api.dart';
import 'fakes.dart';

export 'call_fakes.dart';
export 'fake_api.dart';
export 'fakes.dart';

/// The badges and lines the artboards show: Recents 2, Messages 1.
const artboardStatus = ShellStatus(
  recentsBadge: 2,
  messagesBadge: 1,
  hasSmsLine: true,
);

/// The whole app with no network: fixed shell status and a FakeCallEngine.
/// [theme] is stored the way the Me switch stores it. [status] null runs the
/// real shell status (from [me], the last known tab set and live badges).
Future<Widget> appUnderTest({
  ShellStatus? status = artboardStatus,

  /// In place of `GET /me` (the fixture Ava Nguyen by default).
  Future<Me?> Function()? me,
  CallEngine? engine,
  ThemePreference theme = ThemePreference.system,
  LiveEvents? live,
  AuthState auth = const SignedIn('60000000-0000-4000-8000-000000000001'),
  ScriptedAuth? authController,

  /// The real AuthController (empty session store, fake key, no network).
  bool realAuth = false,
  AppConfig? updateRequired,
  AppConfig? config,
  FakePhone? phone,
  FakeBiometrics? biometrics,
  bool biometricUnlock = false,
  PendingSignIn? pending,
  DateTime Function()? clock,
  Stream<Uri>? links,
  String appVersion = '1.0.0',
  String appBuild = '',
  Map<String, Object> prefs = const {},
  FakeMic? mic,
  List<PhoneContact> phoneContacts = const [],

  /// In place of the fixture's shared phonebook.
  List<SharedContact>? sharedContacts,
  bool offline = false,

  /// Internet, but no registration.
  bool notConnected = false,
  RegisterNow? registerNow,
  DeskPhoneCall? deskPhone,
  EngineUi? ui,

  /// iPhone: commands that fail after they were accepted.
  Stream<VpCommandFailure>? failures,

  /// A call of the phone's own that the engine doesn't have.
  Future<bool> Function()? otherPhoneCall,

  /// iPhone: ordinary notifications, over a faked channel.
  VpAlerts? alerts,

  /// iPhone: calls answered before they are here, over a faked channel.
  VpHeldAnswers? held,
  StatusStatus? myStatus = StatusStatus.available,
  MediaPlayer? player,
  FixedPhoneContacts? phoneSource,
  Future<void> Function()? onHistorySeen,

  /// Marks the missed calls seen over [api], as the app does.
  bool realHistorySeen = false,
  FakeApi? api,
  String? accessToken,
  void Function(Iterable<String>)? addressBook,
  FakeExtras? extras,
  PresetStatus? statusController,
  Future<String?> Function()? sendCallLogs,
  String platform = 'android',

  /// Recents in place of the fixture calls.
  List<HistoryEntry>? history,

  /// While this answers true, Recents' `GET /history` fails as with no
  /// connection (FU473).
  bool Function()? historyFails,

  /// In place of [history]: Recents' page for the access token (null until
  /// the refresh works) and the filter, asked again when the token comes, as
  /// the app's provider is (B994).
  Future<HistoryPage> Function(String? token, RecentsFilter filter)? historyFor,

  /// The scope's retry rule in place of none (the app's is `retryRequest`).
  Duration? Function(int count, Object error)? retry,

  /// A build that sends crash reports. Test builds have no address for them.
  bool? crashReports,

  /// Voicemail that changes as the app hears and deletes it (counts tests).
  VoicemailServer? voicemail,

  /// In place of the fixture's `GET /directory/colleagues` reply (desks).
  Colleagues? directory,

  /// In place of the device's greeting recorder.
  GreetingRecorder Function()? recorder,

  /// Calls an iPhone shows before the engine has them.
  Stream<void>? comings,

  /// In place of the search for leftover greeting recordings at start.
  Future<void> Function()? greetingLeftovers,

  /// In place of the fixture's texts (refresh tests).
  ThreadPage Function(String? line)? threads,
  List<Message> Function(String id)? threadMessages,
  List<SmsLine> Function()? smsLines,

  /// A lab build's list (dial_only.dart).
  Set<String>? dialOnly,

  /// How long the lists wait once the stream is back (auto_refresh.dart).
  Duration refreshSpread = Duration.zero,

  /// False as in an iPhone build for outside testers or the App Store.
  bool? testError,
}) async {
  SharedPreferences.setMockInitialValues({
    if (theme != ThemePreference.system)
      ThemePreferenceNotifier.storageKey: theme.name,
    if (biometricUnlock) BiometricUnlockNotifier.storageKey: true,
    ...prefs,
  });
  final sp = await SharedPreferences.getInstance();
  final e = engine ?? FakeCallEngine(outgoing: OutgoingScript.manual);
  return ProviderScope(
    // No automatic retries unless asked: a failing fake never leaves a timer
    // behind.
    retry: retry ?? (_, _) => null,
    overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      if (status != null) shellStatusProvider.overrideWithValue(status),
      callEngineProvider.overrideWithValue(e),
      dialOnlyProvider.overrideWithValue(dialOnly),
      if (testError != null) testErrorProvider.overrideWithValue(testError),
      if (crashReports != null)
        crashReportsProvider.overrideWithValue(crashReports),
      liveEventsProvider.overrideWithValue(live ?? quietLiveEvents()),
      refreshSpreadProvider.overrideWithValue(() => refreshSpread),
      if (!realAuth)
        authProvider.overrideWith(() => authController ?? ScriptedAuth(auth)),
      appConfigProvider.overrideWith(() => NoConfigCheck(config)),
      if (updateRequired != null)
        updateRequiredProvider.overrideWith(
          () => PresetUpdateRequired(updateRequired),
        ),
      phoneLauncherProvider.overrideWithValue(phone ?? FakePhone()),
      biometricsProvider.overrideWithValue(biometrics ?? FakeBiometrics()),
      deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
      sessionStoreProvider.overrideWithValue(MemorySessionStore()),
      pendingSignOutStoreProvider.overrideWithValue(
        MemoryPendingSignOutStore(),
      ),
      incomingLinksProvider.overrideWithValue(links ?? const Stream.empty()),
      apiConfigProvider.overrideWithValue(
        ApiConfig(
          baseUrl: 'http://127.0.0.1:9/app/v1',
          platform: platform,
          appVersion: appVersion,
          appBuild: appBuild,
          deviceModel: 'Pixel 8',
        ),
      ),
      if (clock != null) clockProvider.overrideWithValue(clock),
      if (api != null)
        dioProvider.overrideWith(
          (ref) => Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
            ..httpClientAdapter = api
            ..interceptors.add(
              AppHeadersInterceptor(
                appHeader: 'android/$appVersion',
                accessToken: () => ref.read(accessTokenProvider),
              ),
            ),
        ),
      if (accessToken != null)
        accessTokenProvider.overrideWith(() => _PresetToken(accessToken)),
      micPermissionProvider.overrideWithValue(mic ?? FakeMic()),
      if (ui != null) engineUiProvider.overrideWithValue(ui),
      if (failures != null) commandFailuresProvider.overrideWithValue(failures),
      if (otherPhoneCall != null)
        otherPhoneCallProvider.overrideWithValue(otherPhoneCall),
      if (comings != null) callsComingProvider.overrideWithValue(comings),
      if (alerts != null) alertsProvider.overrideWithValue(alerts),
      if (held != null) heldAnswersChannelProvider.overrideWithValue(held),
      deskPhoneCallProvider.overrideWithValue(
        deskPhone ?? (n, id) async => 'Desk phone 202',
      ),
      phoneContactsSourceProvider.overrideWithValue(
        phoneSource ?? FixedPhoneContacts(phoneContacts),
      ),
      addressBookScrubberProvider.overrideWithValue(addressBook ?? (_) {}),
      colleagueDirectoryProvider.overrideWith(
        (ref) async => directory ?? fixtureDirectory(now: clock?.call()),
      ),
      colleaguesProvider.overrideWith(
        (ref) async => fixtureColleagues(now: clock?.call()),
      ),
      teamsProvider.overrideWith((ref) async => fixtureTeams()),
      meProvider.overrideWith(
        (ref) async => me != null
            ? await me()
            : voicemail?.me() ??
                  Me.fromJson(
                    fx.me(status: (myStatus ?? StatusStatus.available).json!),
                  ),
      ),
      historyProvider.overrideWith(
        (ref, f) async => historyFor != null
            ? await historyFor(ref.watch(accessTokenProvider), f)
            : (historyFails?.call() ?? false)
            ? throw DioException.connectionError(
                requestOptions: RequestOptions(path: '/history'),
                reason: 'GET /history failed',
              )
            : history != null
            ? HistoryPage(
                items: history,
                counts: const Counts(missed: 0, voicemail: 0),
              )
            : (voicemail?.history ?? fixtureHistory)(
                filter: switch (f) {
                  RecentsFilter.missed => 'missed',
                  RecentsFilter.voicemail => 'voicemail',
                  _ => 'all',
                },
                mine: f == RecentsFilter.mine,
              ),
      ),
      if (!realHistorySeen)
        markHistorySeenProvider.overrideWithValue(() async {
          await onHistorySeen?.call();
          return true;
        }),
      voicemailBoxesProvider.overrideWith(
        (ref) async => voicemail?.boxes() ?? fixtureBoxes(),
      ),
      voicemailMessagesProvider.overrideWith(
        (ref, box) async =>
            voicemail?.messages(box: box) ?? fixtureVoicemails(box: box),
      ),
      greetingsProvider.overrideWith((ref) async => fixtureGreetings()),
      smsLinesProvider.overrideWith(
        (ref) async => smsLines?.call() ?? fixtureLines(),
      ),
      threadsProvider.overrideWith(
        (ref, line) async =>
            threads?.call(line) ?? fixtureThreads(lineId: line),
      ),
      threadMessagesProvider.overrideWith(
        (ref, id) async =>
            threadMessages?.call(id) ?? fixtureThreadMessages(id),
      ),
      callSettingsProvider.overrideWith((ref) async => fixtureCallSettings()),
      officeHoursProvider.overrideWith((ref) async => fixtureOfficeHours()),
      devicesProvider.overrideWith((ref) async => fixtureDevices()),
      recordingsProvider.overrideWith((ref) async => fixtureRecordings()),
      greetingLeftoversProvider.overrideWithValue(
        greetingLeftovers ?? () async {},
      ),
      if (recorder != null)
        greetingRecorderProvider.overrideWith((ref) {
          final r = recorder();
          ref.onDispose(r.dispose);
          return r;
        }),
      phoneExtrasProvider.overrideWithValue(extras ?? FakeExtras()),
      if (sendCallLogs != null)
        sendCallLogsProvider.overrideWithValue(sendCallLogs),
      mediaPlayerProvider.overrideWithValue(player ?? FakeMediaPlayer()),
      sharedContactsProvider.overrideWith(
        (ref) async => sharedContacts ?? fixtureShared(),
      ),
      callerIdsProvider.overrideWith((ref) async => fixtureCallerIds()),
      myStatusProvider.overrideWith(
        () => statusController ?? PresetStatus(myStatus),
      ),
      if (offline) offlineProvider.overrideWith(PresetOffline.new),
      if (!realAuth && accessToken == null)
        credentialsMissingProvider.overrideWith(CredentialsNotAsked.new),
      if (notConnected)
        notConnectedProvider.overrideWith(PresetNotConnected.new),
      if (registerNow != null)
        registerNowProvider.overrideWithValue(registerNow),
      if (pending != null)
        pendingSignInProvider.overrideWith(() => PresetPending(pending)),
    ],
    child: const VoicePlatformApp(),
  );
}

/// Live events with no network: the stream opens and stays silent.
LiveEvents quietLiveEvents() => LiveEvents(
  connect: () => StreamController<ServerEvent>().stream,
  poll: (_) async => (items: null, etag: null),
);

class _PresetToken extends AccessTokenNotifier {
  _PresetToken(this.token);
  final String token;

  @override
  String? build() => token;
}
