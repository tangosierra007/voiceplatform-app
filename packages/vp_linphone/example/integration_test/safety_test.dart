// The rules that never bend, against a server that tries to bend them:
// tool/ios/call_tests.sh runs these.
import 'package:call_engine/call_engine.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
// The platform side on its own, past the Dart check.
// ignore: implementation_imports
import 'package:vp_linphone/src/messages.g.dart' show VpLinphoneHostApi;

import 'support/bench.dart';
import 'support/emergency_forms.dart';
import 'support/phone.dart';

void main() => benchSuite((phone) {
  const aSecond = 1.0;

  /// Every message about a call, REGISTER and its answers left out.
  Future<List<SipMessage>> callMessages() async => [
    for (final m in await phone().bench.trace())
      if (m.about != 'REGISTER') m,
  ];

  /// The bench's own verdict on a call it spoilt, once it has one.
  Future<Fault> judged() => phone().until('verdict of the bench', within: const Duration(seconds: 20), () async {
    final fault = (await phone().bench.calls()).lastOrNull?.fault;
    return fault == null || fault.verdict == 'pending' ? null : fault;
  });

  Future<void> noPlainAudioEverLeft() async {
    for (final call in await phone().bench.calls()) {
      expect(call.plainFromApp, 0, reason: 'plain RTP from the app on the call to ${call.number}');
      expect(call.fault?.plainFromApp ?? 0, 0);
    }
  }

  Future<void> endedInTime(String id) async {
    await phone().ended(id, EndReason.failed);
    final fault = await judged();
    expect(fault.verdict, 'pass', reason: 'the app ${fault.appDid} (${fault.status})');
    expect(fault.secondsToEnd ?? 0, lessThanOrEqualTo(aSecond));
    await noPlainAudioEverLeft();
  }

  // ---- SRTP (APP13)

  for (final (what, number) in [
    ('answered without SRTP', Dial.plainAnswer),
    ('given early media without SRTP', Dial.plainEarlyMedia),
  ]) {
    benchTest(first: true, 'a call $what is ended within a second', () async {
      final id = await phone().engine.call(number);
      await endedInTime(id);
      expect(phone().history[id]!.any((c) => c.encrypted), isFalse, reason: 'never shown as encrypted');
    });
  }

  benchTest(first: true, 'a far end that refuses SRTP gets no second try without it', () async {
    final id = await phone().engine.call(Dial.refusesSrtp);
    await phone().ended(id, EndReason.failed);
    // liblinphone's default is to send the INVITE again with plain RTP.
    await Future<void>.delayed(const Duration(seconds: 2));
    final invites = (await callMessages()).where((m) => m.fromApp && m.method == 'INVITE');
    expect(invites, isNotEmpty);
    expect(invites.where((m) => m.offersPlainAudio), isEmpty);
    expect({for (final m in invites) m['call-id']}, hasLength(1));
    await noPlainAudioEverLeft();
  });

  // As on Android (docs/handbacks/mobile-engine.md, "Falling back to plain RTP"):
  // either the change is refused and the call stays encrypted, or the call ends.
  for (final (what, number) in [
    ('dropped halfway', Dial.dropsCryptoLater),
    ('dropped by a remote hold', Dial.holdsWithoutCrypto),
  ]) {
    benchTest(first: true, 'a call whose SRTP is $what never goes on in the clear', () async {
      final id = await phone().connect(number);
      final fault = await judged();
      expect(fault.verdict, 'pass', reason: 'the app ${fault.appDid} (${fault.status})');
      // ignore: avoid_print
      print('SRTP $what: the app ${fault.appDid} (${fault.status})');
      if (fault.appDid == 'refused') {
        expect(phone().latest(id)!.state, CallState.connected);
        expect(phone().latest(id)!.encrypted, isTrue);
        // Its hold refused, the bench goes on holding: only our side still sends.
        await phone().audioFlows(bothWays: number != Dial.holdsWithoutCrypto);
        await noPlainAudioEverLeft();
      } else {
        await endedInTime(id);
      }
    });
  }

  benchTest(first: true, 'an incoming call without SRTP is refused and never rings', () async {
    final before = phone().history.length;
    await phone().bench.ring(Incoming.plainOffer);
    final fault = await judged();
    expect(fault.verdict, 'pass');
    expect(fault.status, 488);
    expect(phone().history, hasLength(before), reason: 'the app was told of a call');
    await noPlainAudioEverLeft();
  });

  benchTest(first: true, 'an incoming call that turns out to have no SRTP is ended within a second', () async {
    final id = await phone().rung(Incoming.lateOfferPlain);
    await phone().engine.answer(id);
    await endedInTime(id);
  });

  // ---- the far end never makes this phone call somebody

  /// The calls the app has placed, by their Call-ID.
  Future<Set<String?>> placed() async => {
    for (final m in await callMessages())
      if (m.fromApp && m.method == 'INVITE') m['call-id'],
  };

  benchTest('a REFER from the far end places no call', () async {
    final before = phone().history.length;
    await phone().connect(Dial.echo);
    await phone().bench.act((await phone().bench.calls()).single, 'refer');
    await phone().untilTrue(
      'REFER to the app',
      () async => (await callMessages()).any((m) => !m.fromApp && m.method == 'REFER'),
    );
    // Long enough for a call to its target.
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(await placed(), hasLength(1));
    expect(phone().history, hasLength(before + 1), reason: 'the app was told of another call');
    // The app says 202 and no more, so after 10 seconds the bench ends the call.
  });

  benchTest('a 302 from the far end places no call', () async {
    final id = await phone().engine.call(Dial.redirects);
    // Not which reason: the engine means it to be failed, and says remote.
    await phone().state(id, CallState.ended);
    await Future<void>.delayed(const Duration(seconds: 3));
    expect((await callMessages()).where((m) => !m.fromApp && m.status == 302), isNotEmpty);
    expect(await placed(), hasLength(1));
    expect((await phone().bench.calls()).single.finalStatus, 302);
    expect(phone().engine.activeCalls, isEmpty);
  });

  // ---- emergency numbers (APP6). Nothing here opens a tel: link (IOS-3).

  benchTest(first: true, 'the trace would show a call if one were made', () async {
    await phone().connect(Dial.echo);
    expect((await callMessages()).where((m) => m.fromApp && m.method == 'INVITE'), isNotEmpty);
  });

  benchTest(first: true, 'every way of writing an emergency number is refused before any SIP', seconds: 180, () async {
    final native = VpLinphoneHostApi();
    expect(phone().engine.activeCalls, isEmpty);
    for (final number in emergencyForms) {
      await expectLater(
        phone().engine.call(number),
        throwsA(isA<EmergencyNumberUseDialler>()),
        reason: 'call "$number"',
      );
      // The second check, in Swift, on its own.
      await expectLater(
        native.call(number, null),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'emergency_use_dialler')),
        reason: 'native call "$number"',
      );
    }
    // Long enough for an INVITE on its way to arrive.
    await Future<void>.delayed(const Duration(seconds: 2));
    expect([for (final m in await callMessages()) m.firstLine], isEmpty);
    expect(await phone().bench.calls(), isEmpty);
    expect(await phone().bench.emergencyNumbersSeen(), 0);
    expect(phone().engine.activeCalls, isEmpty);
  });

  benchTest(first: true, 'no transfer to an emergency number, however it is written', seconds: 180, () async {
    final native = VpLinphoneHostApi();
    final id = await phone().connect(Dial.echo);
    for (final number in emergencyForms) {
      await expectLater(
        phone().engine.transferBlind(id, number),
        throwsA(isA<EmergencyNumberUseDialler>()),
        reason: 'transfer "$number"',
      );
      await expectLater(
        native.transferBlind(id, number),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'emergency_use_dialler')),
        reason: 'native transfer "$number"',
      );
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    expect((await callMessages()).where((m) => m.method == 'REFER'), isEmpty);
    expect(await phone().bench.emergencyNumbersSeen(), 0);
    // One call: its INVITE is sent twice, the second time with the password's digest.
    final invites = (await callMessages()).where((m) => m.fromApp && m.method == 'INVITE');
    expect({for (final m in invites) m['call-id']}, hasLength(1));
    expect(phone().latest(id)!.state, CallState.connected);
  });

  benchTest(first: true, 'an emergency number is refused with no account too', () async {
    await phone().engine.unregister();
    await expectLater(
      VpLinphoneHostApi().call('000', null),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'emergency_use_dialler')),
    );
  });

  phoneOnly(
    'an emergency number from Siri, a car or Recents goes to the phone',
    'item 7, with a fake launcher only (IOS-3)',
  );
});
