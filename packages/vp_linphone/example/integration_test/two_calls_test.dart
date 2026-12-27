// Transfers and the 3-way call: tool/ios/call_tests.sh runs these.
import 'package:call_engine/call_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/bench.dart';
import 'support/phone.dart';

void main() => benchSuite((phone) {
  Future<Map<String, Object?>> refer() => phone().until('REFER', () async {
    final all = [for (final c in await phone().bench.calls()) ...c.refers];
    return all.where((r) => r['from'] == 'app').firstOrNull;
  });

  /// The first call on hold and a second one up, both with sound first, as when
  /// people speak. FreeSWITCH joins a call to its other side just after it answers.
  /// A REFER with Replaces 33 ms after the answer once found it halfway: it said
  /// 200, waited 5 s for the replaced call to park, and never sent its BYE.
  Future<(String, String)> two() async {
    final held = await phone().connect(Dial.tone);
    await phone().audioRuns();
    await phone().engine.hold(held);
    await phone().state(held, CallState.heldByMe);
    final second = await phone().connect(Dial.echo);
    await phone().audioRuns(calls: 2);
    return (held, second);
  }

  benchTest('a blind transfer sends the other party on and ends here', () async {
    final id = await phone().connect(Dial.echo);
    await phone().engine.transferBlind(id, Dial.tone);
    final sent = await refer();
    expect(sent['referTo'], contains(Dial.tone));
    expect(sent['replaces'], isFalse);
    await phone().ended(id, EndReason.local, within: const Duration(seconds: 20));
  });

  benchTest('an attended transfer joins the two and leaves both', () async {
    final (held, consult) = await two();
    await phone().engine.transferAttended(held, consult);
    expect((await refer())['replaces'], isTrue);
    // The call to replace is the one to the colleague, not the one being moved.
    final trace = await phone().bench.trace();
    final colleague = trace.firstWhere(
      (m) => m.fromApp && m.method == 'INVITE' && m.firstLine.contains(':${Dial.echo}@'),
    );
    final sent = trace.firstWhere((m) => m.fromApp && m.method == 'REFER');
    expect(Uri.decodeComponent(sent['refer-to']), contains('Replaces=${colleague['call-id']}'));
    await phone().state(held, CallState.ended, within: const Duration(seconds: 20));
    await phone().state(consult, CallState.ended, within: const Duration(seconds: 20));
    expect(phone().latest(held)!.endReason, EndReason.local);
  });

  benchTest('a transfer to an emergency number is refused and the call goes on', () async {
    final id = await phone().connect(Dial.tone);
    await expectLater(phone().engine.transferBlind(id, '000'), throwsA(isA<EmergencyNumberUseDialler>()));
    await phone().audioFlows();
    expect([for (final c in await phone().bench.calls()) ...c.refers], isEmpty);
  });

  benchTest('a merge puts both on one call, still SRTP', () async {
    final (first, second) = await two();
    await phone().engine.merge(first, second);
    await phone().state(first, CallState.connected);
    await phone().state(second, CallState.connected);
    await phone().encrypted(first);
    await phone().encrypted(second);
    await phone().audioFlows(calls: 2, during: const Duration(seconds: 3));
    final far = await phone().bench.calls();
    expect(far, hasLength(2));
    for (final call in far) {
      expect(call.direction, 'sendrecv', reason: call.number);
      expect(call.plainFromApp, 0, reason: call.number);
    }
  });

  // Two taps on Merge, or a tap while the held call is still coming back. That the
  // system's screen puts neither on hold needs the real CallKit (C1).
  for (final apart in const [0, 20, 60, 120, 300, 900]) {
    benchTest('merge tapped twice, $apart ms apart, is still one call', () async {
      final (first, second) = await two();
      final said = <String>[];
      final failures = <String>[];
      final sub = phone().engine.commandFailures.listen((f) => failures.add('${f.command.name} ${f.callId}'));
      addTearDown(sub.cancel);
      Future<void> tap() async {
        try {
          await phone().engine.merge(first, second);
          said.add('accepted');
        } on CallEngineError catch (e) {
          said.add('$e');
        }
      }

      final one = tap();
      await Future<void>.delayed(Duration(milliseconds: apart));
      await Future.wait([one, tap()]);
      // Anything the second one set off has happened by then.
      await Future<void>.delayed(const Duration(seconds: 3));
      final states = [
        for (final id in [first, second]) phone().latest(id)!.state.name,
      ];
      expect(states, ['connected', 'connected'], reason: '$said $failures');
      // Or the app says that it couldn't merge them, over calls that are merged.
      expect(
        [said, failures],
        [
          ['accepted', 'accepted'],
          isEmpty,
        ],
      );
      await phone().audioFlows(calls: 2, during: const Duration(seconds: 3));
      for (final call in await phone().bench.calls()) {
        expect(call.direction, 'sendrecv', reason: call.number);
        expect(call.plainFromApp, 0, reason: call.number);
      }
    });
  }

  // liblinphone tells the people in a conference apart by address and Contact, a
  // hidden one by Contact alone. Two who look the same: the first is hung up. So
  // such a merge is refused, and both calls stay as they are.
  const same = 'merge_same_number', hidden = 'merge_hidden_number';
  for (final (who, one, other, refusal) in const [
    ('two different numbers', Incoming.plainCall, Incoming.withHeaders, null),
    ('the same number twice', Incoming.plainCall, Incoming.plainCall, same),
    ('two hidden numbers', Incoming.anonymous, Incoming.anonymous, hidden),
    ('a hidden number, then a shown one', Incoming.anonymous, Incoming.plainCall, null),
    ('a shown number, then a hidden one', Incoming.plainCall, Incoming.anonymous, null),
    ('two different numbers, own Contacts', Incoming.plainOwnContact, Incoming.otherOwnContact, null),
    ('the same number twice, own Contacts', Incoming.plainOwnContact, Incoming.plainOwnContact, null),
    ('two hidden numbers, own Contacts', Incoming.anonymousOwnContact, Incoming.anonymousOwnContact, null),
    ('a hidden number, then a shown one, own Contacts', Incoming.anonymousOwnContact, Incoming.plainOwnContact, null),
    ('a shown number, then a hidden one, own Contacts', Incoming.plainOwnContact, Incoming.anonymousOwnContact, null),
  ]) {
    benchTest('${refusal == null ? 'merged' : 'refused'}: $who', () async {
      final first = await phone().rung(one);
      await phone().engine.answer(first);
      await phone().state(first, CallState.connected);
      await phone().audioRuns();
      final second = await phone().rung(other);
      await phone().engine.hold(first);
      await phone().state(first, CallState.heldByMe);
      await phone().engine.answer(second);
      await phone().state(second, CallState.connected);
      await phone().audioRuns(calls: 2);

      String? why;
      try {
        await phone().engine.merge(second, first);
      } on InvalidState catch (e) {
        why = e.message;
      }
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(why, refusal == null ? isNull : contains(refusal));
      final states = [
        for (final id in [first, second]) phone().latest(id)!.state.name,
      ];
      expect(states, [refusal == null ? 'connected' : 'heldByMe', 'connected']);
      if (refusal == null) return phone().audioFlows(calls: 2, during: const Duration(seconds: 3));
      // The refused one leaves two calls that still work.
      await phone().engine.hold(second);
      await phone().state(second, CallState.heldByMe);
      await phone().engine.resume(first);
      await phone().state(first, CallState.connected);
      Future<int> heard() async => (await phone().nativeCalls()).fold<int>(0, (sum, c) => sum + c.received);
      final before = await heard();
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(await heard() - before, greaterThan(75));
      expect(phone().latest(second)!.state, CallState.heldByMe);
    });
  }

  // It compares them again whenever one of them starts its sound.
  for (final (who, script) in const [
    ('the same number twice', Incoming.plainOwnContact),
    ('two hidden numbers', Incoming.anonymousOwnContact),
  ]) {
    benchTest('merged, own Contacts, then on hold and back: $who', () async {
      final first = await phone().rung(script);
      await phone().engine.answer(first);
      await phone().state(first, CallState.connected);
      await phone().audioRuns();
      final second = await phone().rung(script);
      await phone().engine.hold(first);
      await phone().state(first, CallState.heldByMe);
      await phone().engine.answer(second);
      await phone().state(second, CallState.connected);
      await phone().audioRuns(calls: 2);
      await phone().engine.merge(second, first);
      Future<void> stillMerged(String when) async {
        await Future<void>.delayed(const Duration(seconds: 3));
        final states = [
          for (final id in [first, second]) phone().latest(id)!.state.name,
        ];
        expect(states, ['connected', 'connected'], reason: when);
        await phone().audioFlows(calls: 2);
      }

      await stillMerged('merged');
      for (final far in await phone().bench.calls()) {
        await phone().bench.act(far, 'hold');
        await Future<void>.delayed(const Duration(seconds: 2));
        await phone().bench.act(far, 'resume');
        await stillMerged('${far.id} was on hold at its far end');
      }
      await phone().engine.hold(first);
      await phone().state(first, CallState.heldByMe);
      await Future<void>.delayed(const Duration(seconds: 2));
      await phone().engine.resume(first);
      await stillMerged('on hold here');
    });
  }

  // Called out, and called by the same number meanwhile.
  for (final (who, script) in const [
    ('as every call of the bench', Incoming.fromTheEcho),
    ('own Contact', Incoming.fromTheEchoOwnContact),
  ]) {
    benchTest('merged: a call out and one in, the same number, $who', () async {
      final out = await phone().connect(Dial.echo);
      await phone().audioRuns();
      final back = await phone().rung(script);
      await phone().engine.hold(out);
      await phone().state(out, CallState.heldByMe);
      await phone().engine.answer(back);
      await phone().state(back, CallState.connected);
      await phone().audioRuns(calls: 2);
      await phone().engine.merge(back, out);
      await Future<void>.delayed(const Duration(seconds: 3));
      final states = [
        for (final id in [out, back]) phone().latest(id)!.state.name,
      ];
      expect(states, ['connected', 'connected']);
      await phone().audioFlows(calls: 2, during: const Duration(seconds: 3));
    });
  }

  benchTest('a merge of a call with itself is refused', () async {
    final id = await phone().connect(Dial.echo);
    await expectLater(phone().engine.merge(id, id), throwsA(isA<InvalidState>()));
  });

  phoneOnly('merge, hold and swap from the system call screen', 'C1');
});
