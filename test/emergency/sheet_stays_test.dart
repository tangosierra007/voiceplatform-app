// A call that comes while the emergency sheet is open rings on, and takes the
// screen only once the person has closed the sheet.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart' show EngineUi;
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/shell/full_screen_sheet.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpUiRequest, VpUiRequestKind;

import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

const _caller = '+61491570006';
const _other = '+61491570156';

class _Ui implements EngineUi {
  final out = StreamController<VpUiRequest>.broadcast();
  @override
  Stream<VpUiRequest> get requests => out.stream;
  @override
  Future<VpUiRequest?> take() async => null;
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  for (final ms in [0, 600, 0]) {
    await t.pump(Duration(milliseconds: ms));
  }
}

class _App {
  _App(this.t);
  final WidgetTester t;
  final phone = FakePhone();
  final mic = FakeMic();
  final extras = FakeExtras();
  final ui = _Ui();
  final auth = ScriptedAuth(const SignedIn('d1'));
  final engine = FakeCallEngine(
    outgoing: OutgoingScript.manual,
    registerAfter: Duration.zero,
  );

  Future<void> open({bool lock = false}) async {
    usePhone(t);
    await engine.start();
    await t.pumpWidget(
      await appUnderTest(
        engine: engine,
        phone: phone,
        mic: mic,
        extras: extras,
        ui: ui,
        authController: auth,
        biometricUnlock: lock,
      ),
    );
    await _settle(t);
  }

  ProviderContainer get c =>
      ProviderScope.containerOf(t.element(find.byType(Navigator).first));

  String get here =>
      c.read(routerProvider).routerDelegate.currentConfiguration.uri.path;

  /// Goes in as a contact's number would, on the keypad.
  Future<void> sheet() async {
    c.read(dialledProvider.notifier).set('000');
    await t.pump();
    await tap(find.bySemanticsLabel('Call'));
    expect(find.byType(EmergencySheet), findsOneWidget);
  }

  Future<void> tap(Finder f) async {
    await t.tap(f);
    await _settle(t);
  }

  Future<String> ring([String from = _caller]) async {
    final id = engine.simulateIncoming(remoteNumber: from);
    await _settle(t);
    return id;
  }

  Future<String> answered([String from = _caller]) async {
    final id = await ring(from);
    await engine.answer(id);
    await _settle(t);
    return id;
  }

  void stays() {
    expect(find.byType(EmergencySheet), findsOneWidget);
    expect(find.text('Call 000 now').hitTestable(), findsOneWidget);
    expect(find.byType(IncomingScreen), findsNothing);
  }

  Future<void> close() async {
    await t.pumpWidget(const SizedBox());
    await engine.dispose();
  }
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a call comes: the sheet stays, the call rings on, and can be '
      'answered after it', (t) async {
    final app = _App(t);
    await app.open();
    await app.sheet();
    final id = await app.ring();
    app.stays();
    expect(app.engine.activeCalls.single.state, CallState.incoming);
    await app.tap(find.text('Cancel'));
    expect(app.here, Routes.incoming(id));
    await _settle(t);
    await app.tap(find.bySemanticsLabel('Answer'));
    expect(app.engine.activeCalls.single.state, CallState.connected);
    expect(app.here, Routes.inCall(id));
    app.engine.remoteHangup(id);
    await _settle(t);
    expect(app.here, Routes.keypad);
    await app.close();
  }, variant: _both);

  testWidgets("the phone's dialler opens from it all the same", (t) async {
    final app = _App(t);
    await app.open();
    await app.sheet();
    final id = await app.ring();
    await app.tap(find.text('Call 000 now'));
    expect(app.phone.dialled, ['000']);
    expect(find.byType(EmergencySheet), findsNothing);
    expect(app.here, Routes.incoming(id));
    expect(app.engine.activeCalls.single.state, CallState.incoming);
    await app.close();
  }, variant: _both);

  testWidgets('a double tap on Cancel neither answers nor refuses the call', (
    t,
  ) async {
    final app = _App(t);
    await app.open();
    await app.sheet();
    final id = await app.ring();
    final at = t.getCenter(find.text('Cancel'));
    await t.tapAt(at);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    await t.tapAt(at);
    await _settle(t);
    expect(app.engine.activeCalls.map((c) => (c.id, c.state)), [
      (id, CallState.incoming),
    ]);
    expect(app.here, Routes.incoming(id));
    await app.close();
  }, variant: _both);

  testWidgets('the caller gives up meanwhile: back on the keypad', (t) async {
    final app = _App(t);
    await app.open();
    await app.sheet();
    app.engine.remoteHangup(await app.ring());
    await _settle(t);
    app.stays();
    await app.tap(find.text('Cancel'));
    expect(app.here, Routes.keypad);
    // And the next call takes the screen as ever.
    final next = await app.ring(_other);
    expect(app.here, Routes.incoming(next));
    await app.close();
  }, variant: _both);

  testWidgets('a call that was up already leaves the user on the keypad', (
    t,
  ) async {
    final app = _App(t);
    await app.open();
    await app.answered();
    await app.tap(find.bySemanticsLabel('Add call'));
    await app.sheet();
    app.engine.remoteHangup(await app.ring(_other));
    await _settle(t);
    app.stays();
    await app.tap(find.text('Cancel'));
    expect(app.here, Routes.keypad);
    await app.close();
  }, variant: _both);

  testWidgets('over Transfer: its caller hangs up, and another rings', (
    t,
  ) async {
    final app = _App(t);
    await app.open();
    final first = await app.answered();
    await app.tap(find.bySemanticsLabel('Transfer'));
    unawaited(
      showEmergencySheet(t.element(find.byType(Navigator).last), '000'),
    );
    await _settle(t);
    app.engine.remoteHangup(first);
    await _settle(t);
    app.stays();
    final second = await app.ring(_other);
    app.stays();
    // Transfer has one of its own, under it.
    await app.tap(find.text('Cancel').last);
    expect(app.here, Routes.incoming(second));
    app.engine.remoteHangup(second);
    await _settle(t);
    expect(app.here, Routes.keypad);
    await app.close();
  }, variant: _both);

  testWidgets("iPhone: answered on iOS's own screen, the sheet stays, and then "
      'the call shows', (t) async {
    final app = _App(t);
    await app.open();
    await app.sheet();
    final id = await app.ring();
    await app.engine.answer(id);
    app.ui.out.add(VpUiRequest(VpUiRequestKind.showCall, id));
    await _settle(t);
    app.stays();
    await app.tap(find.text('Cancel'));
    expect(app.here, Routes.inCall(id));
    await app.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets("Android: opened from the call's own notification, the call "
      'shows', (t) async {
    final app = _App(t);
    await app.open();
    await app.sheet();
    final id = await app.ring();
    app.ui.out.add(VpUiRequest(VpUiRequestKind.showIncoming, id));
    await _settle(t);
    expect(app.here, Routes.incoming(id));
    expect(find.byType(EmergencySheet), findsNothing);
    app.engine.remoteHangup(id);
    await _settle(t);
    expect(app.here, Routes.keypad);
    expect(app.c.read(emergencyOpenProvider), isFalse);
    await app.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android: no question of the app goes over it', (t) async {
    final app = _App(t);
    app.extras.fullScreenAllowed = false;
    await app.open();
    await app.sheet();
    final id = await app.ring();
    await app.engine.answer(id);
    await _settle(t);
    expect(app.mic.bluetoothAsks, 0);
    app.engine.remoteHangup(id);
    await _settle(t);
    app.stays();
    expect(find.byType(FullScreenSheet), findsNothing);
    await app.tap(find.text('Cancel'));
    expect(find.byType(FullScreenSheet), findsOneWidget);
    await app.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('with the app lock over it, Back to call leads to the call', (
    t,
  ) async {
    final app = _App(t);
    addTearDown(
      () => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    await app.open(lock: true);
    await app.tap(find.text('Unlock'));
    await app.sheet();
    const s = AppLifecycleState.values;
    for (final x in [s[2], s[3], s[4], s[3], s[2], s[1]]) {
      t.binding.handleAppLifecycleStateChanged(x);
    }
    await _settle(t);
    final id = await app.ring();
    await app.tap(find.text('Back to call'));
    expect(app.here, Routes.incoming(id));
    expect(find.bySemanticsLabel('Answer').hitTestable(), findsOneWidget);
    expect(app.c.read(emergencyOpenProvider), isFalse);
    await app.close();
  }, variant: _both);

  testWidgets('a sign-out closes it, as before, and later calls show', (
    t,
  ) async {
    final app = _App(t);
    await app.open();
    await app.sheet();
    app.auth.setState(const NotSignedIn());
    await _settle(t);
    expect(find.byType(EmergencySheet), findsNothing);
    expect(app.c.read(emergencyOpenProvider), isFalse);
    app.auth.setState(const SignedIn('d2'));
    await _settle(t);
    final id = await app.ring();
    expect(app.here, Routes.incoming(id));
    await app.close();
  }, variant: _both);

  testWidgets('a notice was tapped as well: the ringing call comes first', (
    t,
  ) async {
    final app = _App(t);
    await app.open();
    await app.sheet();
    final id = await app.ring();
    app.ui.out.add(const VpUiRequest(VpUiRequestKind.showMessages, ''));
    await _settle(t);
    app.stays();
    await app.tap(find.text('Cancel'));
    expect(app.here, Routes.incoming(id));
    app.engine.remoteHangup(id);
    await _settle(t);
    expect(app.here, Routes.messages);
    await app.close();
  }, variant: _both);

  for (final how in ['Back', 'a swipe down', 'a tap beside it']) {
    testWidgets('closed with $how: the ringing call shows', (t) async {
      final app = _App(t);
      await app.open();
      await app.sheet();
      final id = await app.ring();
      switch (how) {
        case 'Back':
          await t.binding.handlePopRoute();
        case 'a swipe down':
          await t.fling(
            find.textContaining('Emergency calls use'),
            const Offset(0, 600),
            3000,
          );
        default:
          await t.tapAt(const Offset(20, 60));
      }
      await _settle(t);
      await _settle(t);
      expect(find.byType(EmergencySheet), findsNothing);
      expect(app.here, Routes.incoming(id));
      await app.close();
    }, variant: _both);
  }

  testWidgets('one is answered and a second rings: the one ringing shows, then '
      'the other', (t) async {
    final app = _App(t);
    await app.open();
    await app.sheet();
    final one = await app.answered();
    final two = await app.ring(_other);
    app.stays();
    await app.tap(find.text('Cancel'));
    expect(app.here, Routes.incoming(two));
    app.engine.remoteHangup(two);
    await _settle(t);
    expect(app.here, Routes.inCall(one));
    await app.close();
  }, variant: _both);
}
