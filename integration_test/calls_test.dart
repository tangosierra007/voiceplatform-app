// Keypad, caller ID, incoming, in call, transfer, hold and merge, and the
// microphone refused.
import 'package:call_engine/call_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../test/support/call_fakes.dart';
import 'support/real_app.dart';

void main() {
  handsetTest('6', 'Keypad: a match as you type, and the caller ID', (
    app,
  ) async {
    await app.start();
    await app.see(find.text('Calls show 03 5550 1200'));
    await app.dial('0491570737');
    await app.see(find.text('Jordan Price, Harbour Cafe'));
    await app.shot('AppKeypad');

    await app.tapLabel(RegExp('^Calls show'));
    await app.shot('AppKeypad', 'caller-ids');
    await app.tapText('Sales mobile 0491 571 266');
    await app.see(find.text('Calls show 0491 571 266'));
    await app.tapLabel('Call');
    await app.see(app.label('Hang up'));
    expect(app.engine.asked, [
      (number: '0491570737', callerId: '+61491571266'),
    ]);
    final id = app.engine.activeCalls.single.id;
    app.engine.remoteAnswer(id);
    await app.see(find.text('SALES MOBILE · 0491 571 266'));
    await app.shot('AppInCall', 'chosen-caller-id');
    await app.tapLabel('Hang up');
    await app.see(find.byType(VpTabBar));

    await app.tapLabel(RegExp('^Calls show'));
    await app.tapText('Withheld');
    await app.see(find.text('Calls show Withheld'));
    await app.dial('302');
    await app.tapLabel('Call');
    await app.see(app.label('Hang up'));
    expect(app.engine.asked.last, (number: '302', callerId: 'withheld'));
    app.engine.remoteAnswer(app.engine.activeCalls.single.id);
    await app.see(find.text('NUMBER WITHHELD'));
  });

  handsetTest('13', 'Incoming: the line called and the repeat caller', (
    app,
  ) async {
    await app.start();
    final id = app.ringAsArtboard();
    await app.see(find.text('INCOMING · SALES GROUP'));
    expect(find.text('3rd call this week'), findsOneWidget);
    expect(find.textContaining('Last answered by Tom Walsh'), findsOneWidget);
    await app.shot('AppIncoming');
    app.engine.simulateAnsweredElsewhere(id);
    await app.see(find.byType(VpTabBar));
    expect(app.engine.activeCalls, isEmpty);
  });

  handsetTest('R2', 'The label changes once a call is answered', (app) async {
    await app.start();
    app.engine.simulateIncoming(remoteNumber: '+61491570110');
    await app.see(find.text('INCOMING CALL'));
    await app.tapLabel('Answer');
    await app.see(find.text('CONNECTED'));
    expect(find.text('INCOMING CALL'), findsNothing);
  });

  handsetTest('6', 'In call: mute, keypad, speaker, hold, hang up', (
    app,
  ) async {
    await app.start();
    final id = await app.answerJordan();
    await app.see(find.text('ENCRYPTED'));
    await app.tapLabel('Speaker');
    expect(app.engine.audioState.route, AudioRoute.speaker);
    await app.shot('AppInCall');
    await app.tapLabel('Mute');
    expect(app.engine.muted, isTrue);
    await app.tapLabel('Mute');
    await app.tapLabel('Keypad');
    await app.tapLabel('1');
    await app.tapLabel('Hash');
    expect(app.engine.dtmfSent[id], '1#');
    await app.shot('AppInCall', 'keypad');
    await app.tapText('Hide keypad');
    await app.tapLabel('Hold');
    expect(app.call(id)?.state, CallState.heldByMe);
    await app.shot('AppInCall', 'on-hold');
    await app.tapLabel('Hold');
    expect(app.call(id)?.state, CallState.connected);
    await app.tapLabel('Hang up');
    await app.see(find.byType(VpTabBar));
    expect(app.engine.activeCalls, isEmpty);
  });

  handsetTest('6', 'Blind transfer', (app) async {
    await app.start();
    final id = await app.answerJordan();
    await app.tapLabel('Transfer');
    await app.tapLabel(RegExp('^Mia Rossi'));
    await app.shot('AppTransfer');
    await app.tapText('Send now');
    await app.see(find.byType(VpTabBar));
    expect(app.engine.transferredTo, {id: '206'});
  });

  handsetTest('6', 'Attended transfer', (app) async {
    await app.start();
    final id = await app.answerJordan();
    await app.tapLabel('Transfer');
    await app.tapLabel(RegExp('^Mia Rossi'));
    await app.tapText('Talk to Mia first');
    await app.until(() => app.engine.activeCalls.length == 2, 'both calls');
    expect(app.call(id)?.state, CallState.heldByMe);
    app.engine.remoteAnswer(
      app.engine.activeCalls.firstWhere((c) => c.id != id).id,
    );
    await app.see(app.label(RegExp('on hold, to transfer')));
    await app.shot('AppInCall', 'talk-first');
    await app.tapLabel('Complete transfer');
    await app.see(find.byType(VpTabBar));
    expect(app.engine.transferredTo, {id: '206'});
  });

  handsetTest('6', 'Hold, add a call, and merge', (app) async {
    await app.start();
    final first = await app.answerJordan();
    await app.tapLabel('Add call');
    await app.see(app.label(RegExp('Back to the call')));
    await app.dial('302');
    await app.tapLabel('Call');
    await app.until(() => app.engine.activeCalls.length == 2, 'both calls');
    expect(app.call(first)?.state, CallState.heldByMe);
    final second = app.engine.activeCalls.firstWhere((c) => c.id != first).id;
    app.engine.remoteAnswer(second);
    await app.see(app.label(RegExp('on hold. Swap')));
    await app.shot('AppInCall', 'two-calls');
    await app.tapLabel('Merge');
    expect(app.engine.merged, {first, second});
    expect(app.call(first)?.state, CallState.connected);
    expect(app.call(second)?.state, CallState.connected);
    await app.shot('AppInCall', 'merged');
  });

  handsetTest('15', 'Microphone refused: the desk phone can call instead', (
    app,
  ) async {
    await app.start(mic: FakeMic(granted: false, grantOnRequest: false));
    await app.dial('0491570737');
    await app.tapLabel('Call');
    await app.see(find.text('Let the app use the microphone'));
    await app.shot('AppMicrophone');
    expect(app.engine.asked, isEmpty);
    await app.tapText('Call from my desk phone instead');
    await app.see(find.textContaining('Desk phone 202'));
    expect(app.engine.asked, isEmpty);
  });
}
