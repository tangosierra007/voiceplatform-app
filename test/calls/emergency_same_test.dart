// Every action for calls with an emergency number among them, as one list. It has
// to be what it was before Hang up learned about merged and waiting calls
// (calls_together.dart): fixtures/emergency_hang_up.txt was written by the code from
// before. The number is set here, never typed.
import 'dart:io';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

const _ann = '+61491570006', _bob = '+61491579455', _service = '000';

class _Engine extends FakeCallEngine {
  _Engine()
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);
  final did = <String>[];
  String n(String id) =>
      activeCalls
          .where((c) => c.id == id)
          .map((c) => c.remoteNumber)
          .firstOrNull ??
      'gone';
  @override
  Future<void> hold(String id) {
    did.add('hold ${n(id)}');
    return super.hold(id);
  }

  @override
  Future<void> resume(String id) {
    did.add('resume ${n(id)}');
    return super.resume(id);
  }

  @override
  Future<void> hangup(String id) {
    did.add('hangup ${n(id)}');
    return super.hangup(id);
  }

  @override
  Future<void> merge(String a, String b) {
    did.add('merge ${n(a)} ${n(b)}');
    return super.merge(a, b);
  }
}

void main() {
  setUpAll(loadAppFonts);
  testWidgets(
    'with an emergency number among the calls, every action is as it was',
    (t) async {
      final out = StringBuffer();
      Future<void> settle() async {
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump();
        await t.pump(const Duration(milliseconds: 600));
        await t.pump();
      }

      const orders = [
        [_service],
        [_ann, _service],
        [_service, _ann],
        [_ann, _bob, _service],
        [_ann, _service, _bob],
        [_service, _ann, _bob],
      ];
      const plans = [
        ['Hang up'],
        ['Hang up', 'Hang up'],
        ['2x'],
        ['Hold', 'Hang up'],
        ['Hold', 'Hold', 'Hang up'],
        ['Merge', 'Hang up'],
        ['Merge', 'wait', 'Hang up'],
        ['Merge', 'wait', '2x'],
        ['Merge', 'Hold', 'Hang up'],
        ['Merge', 'Merge', 'Hang up'],
        ['Swap', 'Hang up'],
        ['Swap', 'Merge', 'wait', 'Hang up'],
        ['Merge', 'far', 'Hang up'],
        ['far', 'Hang up'],
        ['Merge', 'far', 'wait', 'Hang up'],
        ['two live', 'wait', 'Hang up'],
        ['two live', 'Hang up'],
      ];
      for (final order in orders) {
        for (final plan in plans) {
          usePhone(t);
          final e = _Engine();
          await e.start();
          await e.register(
            const SipAccount(
              authUsername: 'mock-202',
              password: 'test-password',
              domain: 'sip.demo-co.example',
              outboundProxy: 'sips:edge.example.test:5061',
              displayName: 'Ava Nguyen',
              expiresSeconds: 600,
              instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
            ),
          );
          await t.pumpWidget(await appUnderTest(engine: e));
          await settle();
          for (final number in order) {
            final id = e.simulateIncoming(remoteNumber: number);
            await settle();
            for (final c in e.activeCalls) {
              if (c.state == CallState.connected) await e.hold(c.id);
            }
            await e.answer(id);
            await settle();
          }
          e.did.clear();
          out.write('$order $plan:');
          for (final step in plan) {
            switch (step) {
              case 'wait':
                await t.pump(const Duration(seconds: 2));
              case 'far':
                if (e.activeCalls.isEmpty) break;
                e.remoteHangup(e.activeCalls.last.id);
              case 'two live':
                for (final c in [...e.activeCalls]) {
                  e.simulateState(c.id, CallState.connected);
                }
              case '2x':
                final f = find.bySemanticsLabel('Hang up');
                if (f.evaluate().isEmpty) break;
                final at = t.getCenter(f);
                await t.tapAt(at);
                await t.tapAt(at);
              case 'Swap':
                final f = find.text('Swap');
                if (f.evaluate().isNotEmpty) await t.tap(f.first);
              default:
                final f = find.bySemanticsLabel(step);
                if (f.evaluate().isNotEmpty) await t.tap(f);
            }
            await settle();
            out.write(' [$step] ${e.did.join(', ')};');
            e.did.clear();
          }
          out.writeln(
            ' left ${{for (final c in e.activeCalls) c.remoteNumber: c.state.name}}',
          );
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 5));
          await e.dispose();
        }
      }
      const write = String.fromEnvironment('OUT');
      if (write.isNotEmpty) File(write).writeAsStringSync('$out');
      expect(
        '$out'.split('\n'),
        File('test/fixtures/emergency_hang_up.txt')
            .readAsStringSync()
            .split('\n'),
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
    variant: _both,
  );
}
