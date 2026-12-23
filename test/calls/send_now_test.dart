// Send now on Transfer: it shows that it was tapped, and says when nothing came
// of it.

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/screens/calls/call_widgets.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

class _Engine extends FakeCallEngine {
  _Engine()
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);

  /// Takes the transfer, and nothing comes of it.
  bool transfersWait = false;
  bool refuses = false;
  int transfers = 0;

  @override
  Future<void> transferBlind(String callId, String target) async {
    transfers++;
    if (refuses) throw const InvalidState('Transfer failed');
    if (!transfersWait) return super.transferBlind(callId, target);
  }
}

class _App {
  _App(this.t, this.e);
  final WidgetTester t;
  final _Engine e;

  /// Each notice as it came up.
  final said = <String>[];

  Future<void> settle() async {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(Finder f) async {
    await t.tap(f);
    await settle();
  }

  Future<void> end() async {
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await e.dispose();
  }
}

/// The app with one call up, on its screen.
Future<(_App, String)> _onACall(WidgetTester tester) async {
  usePhone(tester);
  final e = _Engine();
  await e.start();
  await e.register(
    const SipAccount(
      authUsername: 'mock-202-pixel8',
      password: 'test-password',
      domain: 'sip.demo-co.example',
      outboundProxy: 'sip:sip.voiceplatform.example:5061;transport=tls',
      displayName: 'Ava Nguyen',
      expiresSeconds: 600,
      instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
    ),
  );
  final app = _App(tester, e);
  await tester.pumpWidget(await appUnderTest(engine: e));
  await app.settle();
  ProviderScope.containerOf(tester.element(find.byType(Navigator).first))
      .listen(callNoticeProvider, (_, text) {
        if (text != null) app.said.add(text);
      });
  late String id;
  await tester.runAsync(
    () async => id = e.simulateIncoming(remoteNumber: '+61491570737'),
  );
  await app.settle();
  await app.tap(find.bySemanticsLabel('Answer'));
  return (app, id);
}

void main() {
  setUpAll(loadAppFonts);

  // Android's engine tells nobody when the far end refuses a blind transfer.
  testWidgets('Send now is accepted and nothing comes of it: shown at once as '
      'sending, and then said', (tester) async {
    final (app, id) = await _onACall(tester);
    app.e.transfersWait = true;
    await app.tap(find.bySemanticsLabel('Transfer'));
    await tester.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
    await tester.pump();
    await tester.tap(find.text('Send now'));
    await tester.pump();
    // The tap has landed: anybody can see it.
    expect(find.text('Sending'), findsOneWidget);
    expect(find.text('Send now'), findsNothing);
    // One REFER, however often it is tapped, and no second call beside it.
    await tester.tap(find.text('Sending'));
    await tester.tap(find.text('Talk to Mia first'));
    await tester.pump(const Duration(seconds: 11));
    expect(app.e.transfers, 1);
    expect(app.e.activeCalls, hasLength(1));
    expect(app.said, isEmpty, reason: 'the engine may still say why');
    await tester.pump(const Duration(seconds: 2));
    expect(app.said, [transferNotYet]);
    // The notice goes, and the page goes on saying it.
    await tester.pump(const Duration(seconds: 5));
    expect(find.text(transferNotYet), findsOneWidget);
    app.e.transfersWait = false;
    await app.tap(find.text('Send now'));
    expect(app.e.transferredTo[id], '206');
    await app.end();
  }, variant: _both);

  testWidgets('Send now is refused: said for as long as the page is open', (
    tester,
  ) async {
    final (app, _) = await _onACall(tester);
    app.e.refuses = true;
    await app.tap(find.bySemanticsLabel('Transfer'));
    await tester.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
    await tester.pump();
    await app.tap(find.text('Send now'));
    expect(app.said, [transferRefused]);
    await tester.pump(const Duration(seconds: 20));
    expect(app.said, [transferRefused], reason: 'once');
    expect(find.text(transferRefused), findsOneWidget);
    // Another choice, another try.
    await tester.tap(find.bySemanticsLabel(RegExp('^Priya Shah')));
    await tester.pump();
    expect(find.text(transferRefused), findsNothing);
    await app.end();
  }, variant: _both);
}
