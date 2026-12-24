// A random week for the phone's SIP account and session: people sign in and
// out, tokens run out, passwords are refused, the network and the platform come
// and go, and the app is ended and started again at any moment. It never
// registers for somebody who has left, never sends a refused password again,
// and once all is well it always comes back to a phone that rings.
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/kept_account.dart';
import 'package:voiceplatform_app/engine/phone_extras.dart';
import 'package:voiceplatform_app/engine/push_handler.dart';
import 'package:voiceplatform_app/net/api.dart' hide Platform;
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/app_harness.dart' show quietLiveEvents;
import '../support/call_fakes.dart';
import '../support/fakes.dart';
import 'phone_engine.dart';
import 'platform.dart';

/// As in calls_model_test.dart.
final _runs = int.tryParse(Platform.environment['VP_MODEL_RUNS'] ?? '') ?? 5;
final _from = int.tryParse(Platform.environment['VP_MODEL_FROM'] ?? '') ?? 1;

final _bothPhones = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

class _Broken implements Exception {
  _Broken(this.rule);
  final String rule;
}

class _Phone {
  _Phone(this.t, int seed, {required this.ios})
    : random = Random(seed),
      platform = MemoryPlatform(Random(seed ^ 0x5bd1e995));
  final WidgetTester t;
  final bool ios;
  final Random random;
  final MemoryPlatform platform;
  final done = <String>[];
  final store = MemorySessionStore();
  final pending = MemoryPendingSignOutStore();
  final registers = <Registering>[];
  final signIns = <DateTime>[];
  late SharedPreferences sp;
  PhoneEngine? _engine;
  PhoneEngine get engine => _engine!;
  late FakeExtras extras;
  late ProviderContainer c;

  DateTime now() => t.binding.clock.now();
  bool chance(int oneIn) => random.nextInt(oneIn) == 0;

  Future<void> open() async {
    final before = _engine;
    final e = _engine = PhoneEngine(random, now, ios: ios)
      ..kept = before?.kept
      ..keptAt = before?.keptAt
      ..network = platform.network
      ..accepts = platform.accepts;
    extras = FakeExtras();
    c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        callEngineProvider.overrideWithValue(e),
        keptSipAccountProvider.overrideWithValue(ios ? null : PhoneKept(e)),
        phoneExtrasProvider.overrideWithValue(extras),
        refuseNewCallsProvider.overrideWithValue(e.refuseNewCalls),
        liveEventsProvider.overrideWithValue(quietLiveEvents()),
        appConfigProvider.overrideWith(NoConfigCheck.new),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(pending),
        clockProvider.overrideWithValue(now),
        apiConfigProvider.overrideWithValue(
          ApiConfig(
            baseUrl: 'http://127.0.0.1:9/app/v1',
            platform: ios ? 'ios' : 'android',
            appVersion: '1.0.0',
          ),
        ),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = platform.api,
        ),
        micPermissionProvider.overrideWithValue(FakeMic()),
        phoneContactsSourceProvider.overrideWithValue(
          FixedPhoneContacts(const []),
        ),
      ],
    );
    c
      ..listen(authProvider, (_, _) {})
      ..listen(engineSessionProvider, (_, _) {})
      ..listen(notConnectedProvider, (_, _) {})
      ..listen(pushHandlerProvider, (_, _) {});
    await pass(const Duration(milliseconds: 300));
  }

  void close() {
    registers.addAll(engine.registers);
    _opened = registers.length;
    c.dispose();
    engine.dispose();
  }

  Future<void> pass(Duration d) async {
    for (var left = d; left > Duration.zero;) {
      final step = left > const Duration(seconds: 1)
          ? const Duration(seconds: 1)
          : left;
      await t.pump(step);
      left -= step;
      rules();
    }
  }

  // --------------------------------------------------------------- rules

  List<Registering> get _all => [...registers, ...engine.registers];
  int _looked = 0;

  /// How many had gone out when the app was last opened.
  int _opened = 0;

  /// The device of the session on the phone.
  String? get device => store.session?.deviceId;
  final left = <String>{};

  void rules() {
    final all = _all;
    for (; _looked < all.length; _looked++) {
      final r = all[_looked];
      if (left.contains(r.user)) {
        throw _Broken('registered ${r.user}, who had signed out');
      }
      // In one run of the app. Ended before it had new ones, Android's tries the
      // account it keeps once more, and that counts too.
      final again = all
          .take(_looked)
          .skip(_opened)
          .where((o) => o.refused && o.password == r.password);
      if (again.isNotEmpty) throw _Broken('a refused password went out again');
      if (!r.refused) continue;
      final since = r.at.subtract(const Duration(minutes: 10));
      final refused = all
          .take(_looked + 1)
          .where((o) => o.refused && o.at.isAfter(since))
          .length;
      final fresh = signIns.where((s) => s.isAfter(since)).length;
      if (refused > 2 + fresh) {
        throw _Broken('$refused refused in 10 minutes, $fresh sign-ins');
      }
    }
  }

  // --------------------------------------------------------------- steps

  bool inFront = true;
  void move({required bool front}) {
    if (front == inFront) return;
    inFront = front;
    const s = AppLifecycleState.values;
    for (final x in front ? [s[3], s[2], s[1]] : [s[2], s[3], s[4]]) {
      t.binding.handleAppLifecycleStateChanged(x);
    }
  }

  bool get signedIn => c.read(authProvider) is SignedIn;

  Future<void> signIn(String who) async {
    signIns.add(now());
    var over = false;
    unawaited(
      c
          .read(authProvider.notifier)
          .completeWithQr(who)
          .then((_) {}, onError: (Object _) {})
          .whenComplete(() => over = true),
    );
    while (!over) {
      await pass(const Duration(milliseconds: 200));
    }
  }

  Future<void> step() async {
    final up = engine.states;
    switch (random.nextInt(17)) {
      case 0 || 1:
        if (!signedIn && inFront) {
          final who = chance(2) ? 'ava' : 'ben';
          done.add('sign in as $who');
          await signIn(who);
        }
      case 2:
        if (!signedIn) return;
        done.add('sign out');
        unawaited(c.read(authProvider.notifier).signOut());
        await pass(Duration(milliseconds: random.nextInt(4) * 50));
      case 3:
        if (!signedIn || device == null) return;
        done.add('signed out by the admin');
        platform.revoke(device!);
        if (!chance(3)) extras.push(VpPushType.signedOut);
      case 4:
        platform.network = !platform.network;
        done.add('network ${platform.network ? 'back' : 'lost'}');
        platform.network ? engine.networkComes() : engine.networkGoes();
      case 5:
        platform.ill = !platform.ill;
        done.add('platform ${platform.ill ? 'ill' : 'well'}');
      case 6:
        platform.refusesSip = !platform.refusesSip;
        done.add('SIP ${platform.refusesSip ? 'refused' : 'taken again'}');
      case 7:
        if (device == null) return;
        done.add('the password no longer counts');
        platform.passwords[device!] = 'another';
        if (platform.network && chance(2)) engine.networkComes();
      case 8 || 9:
        done.add(inFront ? 'to the back' : 'to the front');
        move(front: !inFront);
      case 10:
        done.add('access tokens expire');
        platform.expireTokens();
      case 11:
        if (up.isEmpty && engine.registered) {
          done.add('a call');
          final id = engine.ring('302');
          if (id == null) return;
          await pass(const Duration(seconds: 1));
          unawaited(engine.answer(id).then((_) {}, onError: (Object _) {}));
        } else if (up.isNotEmpty) {
          done.add('the call ends');
          engine.farEnds(up.keys.first, EndReason.remote);
        }
      case 12:
        final raise = c.read(updateRequiredProvider) == null;
        done.add('minimum version ${raise ? 'raised' : 'lowered'}');
        c
            .read(updateRequiredProvider.notifier)
            .set(raise ? configWithMinimum('9.0.0') : null);
      case 13:
        done.add('the app is ended and started again');
        close();
        move(front: true);
        await open();
      case 14:
        // It is only there to be tapped while it says so.
        if (!c.read(notConnectedProvider)) return;
        done.add('a tap on Not connected');
        c.read(registerNowProvider)();
      case 15:
        final d = Duration(minutes: random.nextInt(15));
        done.add('$d');
        await pass(d);
      case 16:
        if (!chance(4)) return;
        done.add('eight days');
        await t.pump(const Duration(days: 8));
    }
    await pass(Duration(milliseconds: chance(3) ? random.nextInt(200) : 3000));
  }

  /// Everything is well again: soon the phone rings, or holds nothing.
  Future<void> heal() async {
    platform
      ..ill = false
      ..refusesSip = false;
    if (!platform.network) {
      platform.network = true;
      engine.networkComes();
    }
    for (final id in engine.states.keys) {
      engine.farEnds(id, EndReason.remote);
    }
    c.read(updateRequiredProvider.notifier).set(null);
    move(front: true);
    await pass(const Duration(minutes: 13));
    final auth = c.read(authProvider);
    if (auth is! SignedIn) {
      if (engine.account != null) throw _Broken('signed out, and registered');
      if (engine.kept != null) throw _Broken('signed out, and an account kept');
      if (store.session != null) {
        throw _Broken('signed out, and a session kept');
      }
      return;
    }
    if (engine.account?.authUsername != auth.deviceId || !engine.registered) {
      throw _Broken(
        'signed in, all is well, and it is not registered '
        '(${engine.account == null ? 'no account' : 'an account'}, '
        'not connected ${c.read(notConnectedProvider)})',
      );
    }
    if (c.read(notConnectedProvider)) {
      throw _Broken('registered, and it says Not connected');
    }
    if (c.read(accessTokenProvider) == null) throw _Broken('no access token');
  }
}

void main() {
  testWidgets(
    'the account and the session',
    (t) async {
      final broken = <String, List<String>>{};
      for (var seed = _from; seed < _from + _runs; seed++) {
        SharedPreferences.setMockInitialValues({});
        final p = _Phone(
          t,
          seed,
          ios: defaultTargetPlatform == TargetPlatform.iOS,
        )..sp = await SharedPreferences.getInstance();
        await p.sp.clear();
        await p.open();
        try {
          await p.signIn('ava');
          for (var i = 0; i < 25; i++) {
            final was = p.device;
            await p.step();
            if (was != null && p.device != was && !p.signedIn) p.left.add(was);
          }
          await p.heal();
        } on _Broken catch (e) {
          broken
              .putIfAbsent(
                e.rule.replaceAll(RegExp(r'd\d+\w+|\d+'), '#'),
                () => [],
              )
              .add('seed $seed: ${e.rule}\n      ${p.done.join('\n      ')}');
        }
        p.move(front: true);
        p.close();
        await t.pump(const Duration(minutes: 1));
      }
      if (broken.isEmpty) return;
      final b = StringBuffer();
      broken.forEach((kind, all) {
        all.sort((x, y) => x.length.compareTo(y.length));
        b.writeln('${all.length} x $kind\n    ${all.first}');
      });
      fail('$b');
    },
    variant: _bothPhones,
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
