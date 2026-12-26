// Registering with the bench: tool/ios/call_tests.sh runs these.
import 'package:call_engine/call_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/bench.dart';
import 'support/phone.dart';

void main() => benchSuite(registered: false, (phone) {
  Future<List<SipMessage>> registers() async => [
    for (final m in await phone().bench.trace())
      if (m.fromApp && m.method == 'REGISTER') m,
  ];

  benchTest(first: true, 'registers over TLS with its device id and push details', () async {
    final event = await phone().register(phone().bench.account());
    expect(event.failure, isNull);
    final there = (await phone().bench.registered())!;
    expect(there.instance, phone().bench.account().instanceId);
    expect(there.pushParams, {'pn-provider', 'pn-prid', 'pn-param'});
    expect((await registers()).last['contact'], contains('pn-provider=${Bench.push.provider}'));
  });

  benchTest(first: true, 'a wrong password is refused and says so', () async {
    // A refusal leaves an earlier good registration on the server, so take that away first.
    await phone().engine.unregister();
    await phone().untilTrue('no registration', () async => await phone().bench.registered() == null);
    final event = await phone().register(
      phone().bench.account(password: 'not-the-password'),
      until: RegistrationState.failed,
    );
    // The edge asks again (401); FreeSWITCH, which the bench runs, says 403.
    expect((
      event.sipCode,
      event.failure,
    ), anyOf((401, RegistrationFailure.badCredentials), (403, RegistrationFailure.forbidden)));
    expect(await phone().bench.registered(), isNull);
    await expectLater(phone().engine.call(Dial.echo), throwsA(isA<NotRegistered>()));
  });

  benchTest('registers after a wrong password was put right', () async {
    await phone().register(phone().bench.account());
  });

  benchTest(first: true, 'unregisters, and then has no account', () async {
    if (phone().registrations.lastOrNull?.state != RegistrationState.ok) {
      await phone().register(phone().bench.account());
    }
    await phone().bench.reset();
    final from = phone().registrations.length;
    await phone().engine.unregister();
    await phone().nextRegistration(RegistrationState.cleared, from: from);
    final last = (await registers()).last;
    expect('${last['expires']} ${last['contact']}', matches(RegExp(r'^0 |expires=0\b')));
    expect(await phone().bench.registered(), isNull);
    await expectLater(phone().engine.call(Dial.echo), throwsA(isA<NotRegistered>()));
  });

  benchTest('registers again by itself after the server restarts', seconds: 150, () async {
    await phone().register(phone().bench.account());
    await phone().bench.restart();
    final clock = Stopwatch()..start();
    await phone().untilTrue(
      'registration at the restarted server',
      within: const Duration(seconds: 120),
      () async => await phone().bench.registered() != null,
    );
    // Not a limit yet: the number to compare with Android's.
    // ignore: avoid_print
    print('registered again ${clock.elapsed.inMilliseconds} ms after the restart');
    await phone().untilTrue('registered', () => phone().registrations.last.state == RegistrationState.ok);
    await phone().connect(Dial.echo);
  });

  phoneOnly(
    'stays reachable while the app is suspended',
    'items 4 and C7: the simulator does not suspend as a phone does',
  );
  phoneOnly('registers when a VoIP push wakes it', 'items 4 and C9: PushKit needs a real token');
  phoneOnly('moves between Wi-Fi and mobile data', 'M1 to M4: the simulator has the network of the Mac');
});
