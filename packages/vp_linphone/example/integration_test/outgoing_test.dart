// Calls the app makes: tool/ios/call_tests.sh runs these.
import 'package:call_engine/call_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/bench.dart';
import 'support/phone.dart';

void main() => benchSuite((phone) {
  Future<BenchCall> far() async => (await phone().bench.calls()).last;

  benchTest(first: true, 'an echo call has audio both ways, all of it SRTP', () async {
    final id = await phone().connect(Dial.echo);
    await phone().audioFlows(during: const Duration(seconds: 4));
    final call = await far();
    expect(call.srtpGood, isTrue, reason: 'the far end could decrypt what we sent');
    expect(call.fromApp, greaterThan(150));
    expect(call.toApp, greaterThan(150));
    expect(call.plainFromApp, 0);
    // RTCP, in the app's own terms.
    final quality = await phone().until('call quality', () => phone().quality.where((q) => q.callId == id).lastOrNull);
    expect(quality.localLossPercent, lessThan(5));
    await phone().engine.hangup(id);
    await phone().ended(id, EndReason.local);
  });

  benchTest(first: true, 'the audio we hear is really decoded', () async {
    await phone().connect(Dial.tone);
    await phone().untilTrue('tone in the speaker', () async => (await phone().nativeCalls()).single.playVolume > -40);
  });

  benchTest('goes from dialling to connected and keeps one id', () async {
    final id = await phone().connect(Dial.echo);
    final states = [for (final c in phone().history[id]!) c.state];
    expect(states.first, CallState.dialling);
    expect(states, isNot(contains(CallState.ended)));
    expect(phone().latest(id)!.direction, CallDirection.outgoing);
    expect(phone().latest(id)!.connectedAt, isNotNull);
  });

  benchTest('hold stops our audio and resume brings it back', () async {
    final id = await phone().connect(Dial.echo);
    await phone().audioFlows();
    await phone().engine.hold(id);
    await phone().state(id, CallState.heldByMe);
    await phone().untilTrue(
      'hold at the far end',
      () async => {'sendonly', 'inactive'}.contains((await far()).direction),
    );
    await phone().engine.resume(id);
    await phone().state(id, CallState.connected);
    await phone().untilTrue('resume at the far end', () async => (await far()).direction == 'sendrecv');
    await phone().encrypted(id);
    await phone().audioFlows();
    expect((await far()).plainFromApp, 0);
  });

  benchTest('the far end can hold us and let us go', () async {
    final id = await phone().connect(Dial.holdsUs);
    await phone().state(id, CallState.heldByRemote, within: const Duration(seconds: 20));
    await phone().state(id, CallState.connected, within: const Duration(seconds: 20));
    await phone().encrypted(id);
    await phone().audioFlows();
  });

  benchTest('mute and unmute', () async {
    final id = await phone().connect(Dial.echo);
    await phone().engine.setMuted(true);
    await phone().untilTrue('muted', () => phone().latest(id)!.muted);
    // Whether the far end hears nothing needs someone to speak (item 20).
    await phone().audioFlows();
    await phone().engine.setMuted(false);
    await phone().untilTrue('unmuted', () => !phone().latest(id)!.muted);
    await phone().audioFlows();
  });

  benchTest('a call that ends muted leaves the next one unmuted', () async {
    final first = await phone().connect(Dial.echo);
    await phone().engine.setMuted(true);
    await phone().untilTrue('muted', () => phone().latest(first)!.muted);
    await phone().hangUpAll();
    final next = await phone().connect(Dial.echo);
    expect(phone().latest(next)!.muted, isFalse);
  });

  /// A call to the number that collects tones, with the far end's sound coming in.
  /// Before that FreeSWITCH itself loses tones: it throws away what waits in its
  /// socket when it joins the two legs (tool/sip_bench/README.md).
  Future<String> keypadCall() async {
    final id = await phone().connect(Dial.keypad);
    await phone().untilTrue('sound from the far end', () async => (await far()).toApp > 50);
    return id;
  }

  /// Both counts, so a failure says who lost a tone: the app or FreeSWITCH.
  Future<void> hears(String tones) async {
    late BenchCall call;
    try {
      await phone().untilTrue('all ${tones.length} tones', () async => (call = await far()).dtmf == tones);
    } catch (e) {
      fail('The far end heard "${call.dtmf}" and not "$tones". The app sent ${call.tonesSent} tones. $e');
    }
    expect(call.tonesSent, tones.length, reason: 'tones that left the app');
  }

  benchTest('the far end hears keypad tones', () async {
    final id = await keypadCall();
    await phone().engine.sendDtmf(id, '159*0#');
    await hears('159*0#');
    await expectLater(phone().engine.sendDtmf(id, 'x'), throwsA(isA<InvalidState>()));
  });

  benchTest('keys pressed quickly are all heard', () async {
    final id = await keypadCall();
    for (final key in ['4', '4', '7', '#']) {
      await phone().engine.sendDtmf(id, key);
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    await hears('447#');
  });

  for (final (what, number, reason) in [
    ('busy', Dial.busy, EndReason.busy),
    ('declined', Dial.declines, EndReason.declined),
  ]) {
    benchTest('$what is reported as $what', () async {
      final id = await phone().engine.call(number);
      await phone().ended(id, reason);
      expect(phone().latest(id)!.connectedAt, isNull);
    });
  }

  benchTest('no answer is reported as no answer', seconds: 90, () async {
    final id = await phone().engine.call(Dial.noAnswer);
    await phone().state(id, CallState.ringing);
    await phone().ended(id, EndReason.noAnswer, within: const Duration(seconds: 40));
  });

  benchTest('giving up while it rings cancels the call', () async {
    final id = await phone().engine.call(Dial.neverAnswers);
    await phone().state(id, CallState.ringing);
    await phone().engine.hangup(id);
    await phone().ended(id, EndReason.local);
    expect((await phone().bench.trace()).any((m) => m.fromApp && m.method == 'CANCEL'), isTrue);
  });

  for (final callerId in ['+61355501234', 'withheld']) {
    benchTest('the caller ID $callerId is asked for and what was shown comes back', () async {
      final id = await phone().connect(Dial.callerIdBack, callerId: callerId);
      expect((await far()).callerId, callerId);
      await phone().untilTrue('X-VP-Caller-Applied', () => phone().latest(id)!.callerApplied == callerId);
    });
  }

  benchTest('with no caller ID chosen none is sent', () async {
    await phone().connect(Dial.echo);
    expect((await far()).callerId, isNull);
  });

  benchTest('offers Opus, G.722 and G.711 in that order, over SRTP only', () async {
    await phone().connect(Dial.echo);
    final sdp = (await phone().bench.trace()).firstWhere((m) => m.fromApp && m.method == 'INVITE').body;
    final audio = RegExp(r'^m=audio \d+ (\S+) (.+?)\s*$', multiLine: true).firstMatch(sdp)!;
    expect(audio[1], 'RTP/SAVP');
    expect(sdp, contains('a=crypto:'));
    expect(sdp, isNot(contains('m=video')));
    const fixed = {'0': 'pcmu', '8': 'pcma', '9': 'g722'};
    final names = {
      ...fixed,
      for (final m in RegExp(r'a=rtpmap:(\d+) ([^/\s]+)').allMatches(sdp)) m[1]!: m[2]!.toLowerCase(),
    };
    final offered = [for (final type in audio[2]!.split(' ')) names[type]];
    expect(offered.where((n) => n != 'telephone-event'), ['opus', 'g722', 'pcma', 'pcmu']);
    expect(offered, contains('telephone-event'));
  });

  for (final (what, number, codec, hd) in [
    ('Opus', Dial.echo, 'opus/48000', true),
    ('G.722', Dial.g722Only, 'g722/8000', true),
    ('G.711', Dial.pcmaOnly, 'pcma/8000', false),
  ]) {
    benchTest('$what is ${hd ? 'shown as HD' : 'not shown as HD'}', () async {
      final id = await phone().connect(number);
      expect((await phone().nativeCalls()).single.codec, codec);
      expect(phone().latest(id)!.hdAudio, hd);
      await phone().audioFlows();
    });
  }

  phoneOnly('speech is heard clearly both ways, with no echo', 'item 20: needs a person and a real microphone');
  phoneOnly('speaker, earpiece, Bluetooth and wired headset', 'C3: the simulator has none of them');
  phoneOnly('CarPlay', 'C4');
  phoneOnly('the audio session comes from the real CallKit', 'C1: SimulatedCallKit stands in for it here');
  phoneOnly('a mobile call takes over and gives back', 'M1 to M4: needs a SIM');
});
