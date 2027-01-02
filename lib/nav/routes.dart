import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show MaterialPage;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../auth/auth.dart';
import '../auth/version.dart';
import '../calls/held_answer.dart';
import '../emergency/emergency.dart' show emergencyOpenProvider;
import '../engine/engine_provider.dart';
import '../screens/calls/call_widgets.dart' show callNoticeProvider;
import '../screens/calls/in_call_screen.dart';
import '../screens/calls/incoming_screen.dart';
import '../screens/calls/transfer_screen.dart';
import '../screens/contacts/contacts_screen.dart';
import '../screens/me/me_pages.dart';
import '../screens/me/me_screen.dart';
import '../screens/messages/messages_screen.dart';
import '../screens/messages/thread_screen.dart';
import '../screens/keypad/keypad_screen.dart';
import '../screens/recents/greeting_screen.dart';
import '../screens/recents/recents_screen.dart';
import '../screens/signin/basic_screen.dart';
import '../screens/signin/code_screen.dart';
import '../screens/signin/qr_screen.dart';
import '../screens/signin/sign_in_screen.dart';
import '../screens/signin/signed_out_screen.dart';
import '../screens/signin/starting_screen.dart';
import '../screens/signin/update_screen.dart';
import '../shell/app_shell.dart';
import '../shell/phone_width.dart';
import '../shell/shell_status.dart';
import '../shell/vp_tab_bar.dart';
import '../theme/app_theme.dart';

/// Every route in the app. Tabs live in one StatefulShellRoute (each keeps its
/// own stack); the full-screen flows sit above it with no tab bar.
abstract final class Routes {
  static const keypad = '/keypad';
  static const recents = '/recents';

  /// The Greeting link from Voicemail.
  static const greeting = '/recents/greeting';
  static const contacts = '/contacts';
  static const messages = '/messages';
  static const me = '/me';

  /// Reading the stored session at start.
  static const starting = '/starting';

  /// AppSignIn.
  static const signIn = '/sign-in';

  /// AppCode.
  static const signInCode = '/sign-in/code';

  /// "Scan the QR code instead".
  static const signInQr = '/sign-in/qr';

  /// AppBasic.
  static const signInBasic = '/sign-in/basic';

  /// AppSignedOut: signed out from elsewhere.
  static const signedOut = '/signed-out';

  /// AppUpdate (blocking).
  static const update = '/update';

  /// AppIncoming. Also the target of the full-screen incoming intent (WS3).
  static String incoming(String callId) => '/incoming/$callId';

  /// AppInCall.
  static String inCall(String callId) => '/in-call/$callId';

  /// AppTransfer, over the call it transfers.
  static String transfer(String callId) => '/in-call/$callId/transfer';

  static String forTab(AppTab t) => switch (t) {
    AppTab.keypad => keypad,
    AppTab.recents => recents,
    AppTab.contacts => contacts,
    AppTab.messages => messages,
    AppTab.me => me,
  };
}

/// Where the app must be for the sign-in and version state, or null to stay.
/// Pure, so tests can check every case.
String? gateRedirect({
  required String location,
  required AuthState auth,
  required bool updateRequired,
  required bool hasPendingEmail,
  String? liveCallRoute,
}) {
  final inSignIn = location.startsWith(Routes.signIn);
  if (location == Routes.signedOut && auth is! SignedOutRemotely) {
    return auth is SignedIn ? Routes.keypad : Routes.signIn;
  }
  // Below the minimum version nothing else opens (APP7), not even sign-in. But
  // a call that is up finishes first, and needs its Hang up.
  if (updateRequired) {
    if (liveCallRoute != null && (auth is SignedIn || auth is AuthStarting)) {
      return isCallRoute(location) ? null : liveCallRoute;
    }
    return location == Routes.update ? null : Routes.update;
  }
  if (location == Routes.update) return Routes.starting;
  switch (auth) {
    case AuthStarting():
      // A call the engine already has (a push woke it, the full-screen intent
      // opened the app) shows at once, without waiting for sign-in to load.
      // Nothing else opens, and Add call must not lead away from the only page
      // with its Hang up.
      return location == Routes.starting || isCallRoute(location)
          ? null
          : liveCallRoute ?? Routes.starting;
    case LicenceRefused():
      return location == Routes.signInBasic ? null : Routes.signInBasic;
    case SignedOutRemotely():
      return location == Routes.signedOut ? null : Routes.signedOut;
    case NotSignedIn():
      if (location == Routes.signInCode && !hasPendingEmail) {
        return Routes.signIn;
      }
      if (location == Routes.signInBasic) return Routes.signIn;
      return inSignIn ? null : Routes.signIn;
    case SignedIn():
      return inSignIn || location == Routes.starting
          ? (liveCallRoute ?? Routes.keypad)
          : null;
  }
}

/// A page that opens over another: on an iPhone the system's own, which slides
/// in and swipes back (Flutter's theme for page transitions gives it).
/// Android's opens with no animation, as it always has: go_router 18 looks for
/// the MaterialApp of the `material_ui` package, doesn't find Flutter's, and so
/// gave both phones this plain page.
Page<void> _pushed(GoRouterState state, Widget child) =>
    defaultTargetPlatform == TargetPlatform.iOS
    ? MaterialPage(
        key: state.pageKey,
        name: state.name ?? state.path,
        arguments: _arguments(state),
        restorationId: state.pageKey.value,
        child: child,
      )
    : _still(state, child);

/// A page that is just there: no animation and nothing to swipe. The same as
/// go_router's own when it is left to choose.
Page<void> _still(GoRouterState state, Widget child, {LocalKey? key}) =>
    NoTransitionPage(
      key: key ?? state.pageKey,
      name: state.name ?? state.path,
      arguments: _arguments(state),
      restorationId: state.pageKey.value,
      child: child,
    );

Map<String, String> _arguments(GoRouterState state) => {
  ...state.pathParameters,
  ...state.uri.queryParameters,
};

/// Transfer puts the caller on hold as it opens. Going back to the call takes
/// them off again, as Cancel does: by a swipe on an iPhone or Back on Android,
/// which used to leave them holding.
///
/// Only back to this same call. A call to a colleague first, or another call
/// ringing, also closes Transfer, and there the caller goes on waiting.
class _OffHoldOnLeaving extends ConsumerWidget {
  const _OffHoldOnLeaving({required this.callId, required this.child});
  final String callId;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PopScope(
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) return;
      final engine = ref.read(callEngineProvider);
      final router = ref.read(routerProvider);
      final notice = ref.read(callNoticeProvider.notifier);
      // Once the router has settled on where this led.
      scheduleMicrotask(() async {
        final here = router.routerDelegate.currentConfiguration.uri.path;
        final held = engine.activeCalls.any(
          (c) => c.id == callId && c.state == CallState.heldByMe,
        );
        if (here != Routes.inCall(callId) || !held) return;
        // Refused: the call screen says so, and Hold there tries again.
        await notice.guard(() => engine.resume(callId), resumeRefused);
      });
    },
    child: child,
  );
}

/// Re-runs the redirect when sign-in or the version gate changes.
class _GateListenable extends ChangeNotifier {
  void ping() => notifyListeners();
}

final routerProvider = Provider<GoRouter>((ref) {
  final gate = _GateListenable();
  ref.listen(authProvider, (_, _) => gate.ping());
  ref.listen(updateRequiredProvider, (_, _) => gate.ping());
  ref.listen(pendingSignInProvider, (_, _) => gate.ping());
  // An update waits for the last call to end: then AppUpdate.
  final calls = ref.read(callEngineProvider).calls.listen((c) {
    if (c.state == CallState.ended &&
        ref.read(updateRequiredProvider) != null) {
      gate.ping();
    }
  });
  ref.onDispose(calls.cancel);
  // So does an answer whose call isn't here yet (iPhone).
  ref.listen(heldAnswerProvider, (_, _) {
    if (ref.read(updateRequiredProvider) != null) gate.ping();
  });

  final router = GoRouter(
    initialLocation: Routes.starting,
    refreshListenable: gate,
    redirect: (context, state) {
      final held = ref.read(heldAnswerProvider.notifier);
      final calls = ref.read(callEngineProvider).activeCalls;
      final live = liveCallRoute(calls, held: held);
      final gate = gateRedirect(
        location: state.matchedLocation,
        auth: ref.read(authProvider),
        updateRequired: ref.read(updateRequiredProvider) != null,
        hasPendingEmail: ref.read(pendingSignInProvider) != null,
        liveCallRoute: live,
      );
      if (gate != null) return gate;
      final here = state.matchedLocation;
      // A tap in the moment that it ended.
      if (held.isEmptyScreen(here)) return live ?? Routes.keypad;
      // Alone, one that waits always has the screen: the tabs don't show it.
      final alone =
          calls.isEmpty &&
          held.last != null &&
          !isCallRoute(here) &&
          !ref.read(emergencyOpenProvider);
      return alone ? live : null;
    },
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => AppShell(shell: shell),
        branches: [
          for (final t in AppTab.values)
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: Routes.forTab(t),
                  pageBuilder: (context, state) => NoTransitionPage(
                    child: switch (t) {
                      AppTab.keypad => const KeypadScreen(),
                      AppTab.recents => const RecentsScreen(),
                      AppTab.contacts => const ContactsScreen(),
                      AppTab.messages => const MessagesScreen(),
                      AppTab.me => const PhoneWidth(child: MeScreen()),
                    },
                  ),
                  routes: [
                    if (t == AppTab.recents)
                      GoRoute(
                        path: 'greeting',
                        pageBuilder: (context, state) => _pushed(
                          state,
                          const PhoneWidth(child: GreetingScreen()),
                        ),
                      ),
                    if (t == AppTab.me) ...[
                      GoRoute(
                        path: 'call-settings',
                        pageBuilder: (context, state) => _pushed(
                          state,
                          const PhoneWidth(child: CallSettingsScreen()),
                        ),
                      ),
                      GoRoute(
                        path: 'recordings',
                        pageBuilder: (context, state) => _pushed(
                          state,
                          const PhoneWidth(child: RecordingsScreen()),
                        ),
                      ),
                      GoRoute(
                        path: 'devices',
                        pageBuilder: (context, state) => _pushed(
                          state,
                          const PhoneWidth(child: DevicesScreen()),
                        ),
                      ),
                      GoRoute(
                        path: 'delete-account',
                        pageBuilder: (context, state) => _pushed(
                          state,
                          const PhoneWidth(child: AskDeleteScreen()),
                        ),
                      ),
                    ],
                  ],
                  redirect: t == AppTab.messages
                      ? (context, state) =>
                            ProviderScope.containerOf(context)
                                .read(shellStatusProvider)
                                .allowsMessages
                            ? null
                            : Routes.keypad
                      : null,
                ),
              ],
            ),
        ],
      ),
      GoRoute(
        path: Routes.starting,
        pageBuilder: (context, state) =>
            const NoTransitionPage(child: _Starting()),
      ),
      GoRoute(
        path: Routes.signIn,
        pageBuilder: (context, state) =>
            const NoTransitionPage(child: PhoneWidth(child: SignInScreen())),
        routes: [
          GoRoute(
            path: 'code',
            pageBuilder: (context, state) =>
                _pushed(state, const PhoneWidth(child: CodeScreen())),
          ),
          GoRoute(
            path: 'qr',
            pageBuilder: (context, state) => _pushed(state, const QrScreen()),
          ),
          GoRoute(
            path: 'basic',
            pageBuilder: (context, state) =>
                const NoTransitionPage(child: PhoneWidth(child: BasicScreen())),
          ),
        ],
      ),
      GoRoute(
        path: '/thread/:id',
        pageBuilder: (context, state) =>
            _pushed(state, ThreadScreen(threadId: state.pathParameters['id']!)),
      ),
      GoRoute(
        path: '/new-message',
        pageBuilder: (context, state) =>
            _pushed(state, const PhoneWidth(child: NewMessageScreen())),
      ),
      GoRoute(
        path: Routes.signedOut,
        pageBuilder: (context, state) =>
            const NoTransitionPage(child: PhoneWidth(child: SignedOutScreen())),
      ),
      GoRoute(
        path: Routes.update,
        pageBuilder: (context, state) =>
            const NoTransitionPage(child: PhoneWidth(child: UpdateScreen())),
      ),
      // A call is never swiped away: no transition, so no swipe back.
      GoRoute(
        path: '/incoming/:callId',
        pageBuilder: (context, state) => _still(
          state,
          PhoneWidth(
            colour: VpCallColours.background,
            child: IncomingScreen(
              callId: state.pathParameters['callId']!,
              afterAnother: state.extra == afterAnotherCall,
            ),
          ),
          // A page for each call, so that the microphone's sheet over one doesn't
          // stay for the next and cover its Answer.
          key: ValueKey(state.matchedLocation),
        ),
      ),
      GoRoute(
        path: '/in-call/:callId',
        pageBuilder: (context, state) => _still(
          state,
          InCallScreen(
            // The keypad and its digits, perhaps a PIN, stay with their call.
            key: ValueKey(state.pathParameters['callId']),
            callId: state.pathParameters['callId']!,
            afterAnother: state.extra == afterAnotherCall,
          ),
        ),
        routes: [
          GoRoute(
            path: 'transfer',
            pageBuilder: (context, state) {
              final id = state.pathParameters['callId']!;
              return _pushed(
                state,
                _OffHoldOnLeaving(
                  callId: id,
                  child: PhoneWidth(
                    colour: VpCallColours.background,
                    child: TransferScreen(callId: id),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    ],
  );
  ref.onDispose(router.dispose);
  ref.onDispose(gate.dispose);
  return router;
});

/// The canvas while the stored session is read (a few milliseconds).
class _Starting extends StatelessWidget {
  const _Starting();

  @override
  Widget build(BuildContext context) =>
      ColoredBox(color: context.vp.canvas, child: const StartingScreen());
}

/// Goes along (`extra`) when a call has ended and another takes its place on
/// the screen.
const afterAnotherCall = 'after-another-call';

/// A tap that leads to a call's screen. Not once the call has ended, which may
/// be in the same moment: that screen would be empty, with nothing to close it.
void backToCall(BuildContext context, WidgetRef ref, String callId) {
  final calls = ref.read(callEngineProvider).activeCalls;
  if (!calls.any((c) => c.id == callId)) return;
  // One that began to ring in the same moment comes first: nothing else would
  // answer it.
  final held = ref.read(heldAnswerProvider.notifier);
  final ringing = calls
      .where((c) => c.id != callId && c.state == CallState.incoming)
      .where((c) => !held.wasAnswered(c.id))
      .firstOrNull;
  context.go(
    ringing == null ? Routes.inCall(callId) : Routes.incoming(ringing.id),
  );
}

/// True for the full-screen call routes.
bool isCallRoute(String location) =>
    location.startsWith('/incoming/') || location.startsWith('/in-call/');

/// Where the app is, for the app lock. A page that was pushed counts:
/// [RouteMatchList.uri] leaves it out, so Transfer would pass for the call
/// screen under it.
String topLocation(RouteMatchList now) =>
    now.isEmpty ? now.uri.path : now.last.matchedLocation;

/// The screens the app lock never covers: the incoming screen
/// (`/incoming/<id>`) and the call screen (`/in-call/<id>`), so a call can
/// always be answered and handled. Transfer (`/in-call/<id>/transfer`) is
/// covered like any other screen: it shows the colleague directory and a
/// free number field.
bool isUncoveredCallRoute(String location) {
  final s = location.split('/');
  return s.length == 3 &&
      s[0].isEmpty &&
      (s[1] == 'incoming' || s[1] == 'in-call') &&
      s[2].isNotEmpty;
}

/// The call that Transfer is open for, or null on any other screen.
String? transferringCall(String location) {
  final s = location.split('/');
  return s.length == 4 && location == Routes.transfer(s[2]) ? s[2] : null;
}

/// Where a live call wants the app: the incoming screen of the first call
/// ringing, else the call screen of the first call up, one that is on hold here
/// only when there is no other; null with no call.
///
/// iPhone: those answered on iOS's screen ([held]) don't ring any more, and the last of
/// them comes before the calls that were up.
String? liveCallRoute(List<CallSnapshot> calls, {HeldAnswers? held}) {
  for (final c in calls) {
    if (c.state == CallState.incoming && !(held?.wasAnswered(c.id) ?? false)) {
      return Routes.incoming(c.id);
    }
  }
  final waits = held?.last;
  if (waits != null) {
    // Its own until the engine speaks of the call.
    final here = calls.any((c) => c.id == waits.callId);
    return Routes.inCall(here ? waits.callId! : waits.id);
  }
  final up = calls.where((c) => c.state != CallState.ended);
  final call =
      up.where((c) => c.state != CallState.heldByMe).firstOrNull ??
      up.firstOrNull;
  return call == null ? null : Routes.inCall(call.id);
}
