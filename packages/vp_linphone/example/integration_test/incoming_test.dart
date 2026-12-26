// Calls to the app, with it open: tool/ios/call_tests.sh runs these.
import 'package:call_engine/call_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/bench.dart';
import 'support/phone.dart';

void main() => benchSuite((phone) {
  Future<int> finalAnswer() =>
      phone().until('final answer at the bench', () async => (await phone().bench.calls()).last.finalStatus);

  benchTest(first: true, 'answered: audio both ways, all of it SRTP', () async {
    final id = await phone().rung(Incoming.plainCall);
    expect(phone().latest(id)!.state, CallState.incoming);
    await phone().engine.answer(id);
    await phone().state(id, CallState.connected);
    await phone().encrypted(id);
    await phone().audioFlows(during: const Duration(seconds: 4));
    expect(await finalAnswer(), 200);
    final call = (await phone().bench.calls()).last;
    expect(call.srtpGood, isTrue);
    expect(call.fromApp, greaterThan(150));
    expect(call.plainFromApp, 0);
    await expectLater(phone().engine.answer(id), throwsA(isA<InvalidState>()));
    await phone().engine.hangup(id);
    await phone().ended(id, EndReason.local);
  });

  benchTest('the caller and the X-VP headers are shown', () async {
    final call = phone().latest(await phone().rung(Incoming.withHeaders))!;
    expect(call.remoteNumber, SentHeaders.number);
    expect(call.remoteName, SentHeaders.name);
    final info = call.incoming!;
    expect(info.calledNumber, SentHeaders.called);
    expect(info.calledLabel, SentHeaders.calledLabel);
    expect(info.alsoRinging, SentHeaders.alsoRinging);
    expect(info.repeatCount, SentHeaders.repeat);
    expect(info.lastAnsweredBy, SentHeaders.lastAnsweredBy);
    expect(info.lastAnsweredAt, DateTime.parse(SentHeaders.lastAnsweredAt));
  });

  benchTest('a hidden number is anonymous, with nothing made up', () async {
    final call = phone().latest(await phone().rung(Incoming.anonymous))!;
    expect(call.remoteNumber, 'anonymous');
    expect(call.incoming!.calledNumber, isNull);
    expect(call.incoming!.alsoRinging, isEmpty);
  });

  benchTest('declined: 486, so other phones go on ringing', () async {
    final id = await phone().rung(Incoming.plainCall);
    await phone().engine.decline(id);
    await phone().ended(id, EndReason.declined);
    expect(await finalAnswer(), 486);
  });

  // A 6xx on one branch has the platform cancel the user's other phones, and
  // liblinphone makes 603 of a call that is ended before it was answered.
  benchTest('hung up before it was answered: 486', () async {
    final id = await phone().rung(Incoming.plainCall);
    await phone().engine.hangup(id);
    await phone().ended(id, EndReason.local);
    expect(await finalAnswer(), 486);
  });

  benchTest('answered and hung up at once, with another call up: never 6xx', () async {
    final first = await phone().connect(Dial.echo);
    final second = await phone().rung(Incoming.plainCall);
    await phone().engine.hold(first);
    await phone().state(first, CallState.heldByMe);
    // The answer waits for the first call's sound.
    final resumed = phone().engine.resume(first);
    final answered = phone().engine.answer(second);
    final hungUp = phone().engine.hangup(second);
    await Future.wait([resumed, answered, hungUp].map((f) => f.catchError((Object _) {})));
    await phone().ended(second, EndReason.local);
    expect(await finalAnswer(), anyOf(200, 486));
  });

  benchTest('signed out while it rings: 480', () async {
    final id = await phone().rung(Incoming.plainCall);
    final clock = Stopwatch()..start();
    await phone().engine.unregister();
    await phone().engine.stop();
    expect(clock.elapsed, lessThan(const Duration(seconds: 6)));
    expect(await finalAnswer(), 480);
    expect(phone().latest(id)!.state, CallState.ended);
    await phone().register(phone().bench.account());
  });

  benchTest('the engine stops while one rings and another is up: 480 and BYE', () async {
    final up = await phone().connect(Dial.echo);
    final id = await phone().rung(Incoming.plainCall);
    await phone().engine.stop();
    expect(await finalAnswer(), 480);
    for (final call in [up, id]) {
      expect(phone().latest(call)!.state, CallState.ended);
    }
    final trace = await phone().bench.trace();
    expect(trace.where((m) => m.fromApp && (m.status ?? 0) >= 600), isEmpty);
    expect(trace.any((m) => m.fromApp && m.method == 'BYE'), isTrue);
    await phone().register(phone().bench.account());
  });

  benchTest('to voicemail: 302 to *97', () async {
    final id = await phone().rung(Incoming.plainCall);
    await phone().engine.toVoicemail(id);
    await phone().ended(id, EndReason.toVoicemail);
    expect(await finalAnswer(), 302);
    final sent = (await phone().bench.trace()).lastWhere((m) => m.fromApp && m.status == 302);
    expect(sent['contact'], contains('sip:*97@${phone().bench.domain}'));
  });

  benchTest(first: true, 'the caller gives up while it rings', () async {
    final id = await phone().rung(Incoming.cancels);
    await phone().ended(id, EndReason.remote, within: const Duration(seconds: 20));
    expect(phone().latest(id)!.connectedAt, isNull);
  });

  benchTest('answered on another phone', () async {
    final id = await phone().rung(Incoming.answeredElsewhere);
    await phone().ended(id, EndReason.answeredElsewhere, within: const Duration(seconds: 20));
  });

  benchTest('the caller hangs up after we answered', () async {
    final id = await phone().rung(Incoming.hangsUpAfterAnswer);
    await phone().engine.answer(id);
    await phone().state(id, CallState.connected);
    await phone().ended(id, EndReason.remote, within: const Duration(seconds: 20));
  });

  benchTest('a caller that leaves the SDP to us gets SRTP too', () async {
    final id = await phone().rung(Incoming.lateOffer);
    await phone().engine.answer(id);
    await phone().state(id, CallState.connected);
    await phone().encrypted(id);
    await phone().audioFlows();
    expect((await phone().bench.calls()).last.plainFromApp, 0);
  });

  benchTest('a second call can be answered with the first on hold', () async {
    final first = await phone().connect(Dial.echo);
    final second = await phone().rung(Incoming.plainCall);
    await phone().engine.hold(first);
    await phone().state(first, CallState.heldByMe);
    await phone().engine.answer(second);
    await phone().state(second, CallState.connected);
    await phone().encrypted(second);
    expect(phone().latest(first)!.state, CallState.heldByMe);
  });

  phoneOnly('rings with the app closed or the phone locked', 'item 4: VoIP push and the lock screen');
  phoneOnly('the system call screen, answered and declined there', 'C1: nobody can press it in the simulator');
  phoneOnly('Focus, and awkward pushes', 'C2 and C9');
});
