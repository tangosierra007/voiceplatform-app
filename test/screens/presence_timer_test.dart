// "On a call · 1:37" in Contacts and on a colleague's own page: drawn again only as its words change, and only
// while it can be seen. Counted in rebuilds.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

Finder _tab(String label) =>
    find.descendant(of: find.byType(VpTabBar), matching: find.text(label));

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

void main() {
  setUpAll(loadAppFonts);
  late int drawn;

  /// Contacts, where two of the fixture are on a call: Ava since 1:37 and
  /// Reception since 4:12, and 400 ms by the time it has settled.
  Future<FakeCallEngine> contacts(WidgetTester t) async {
    usePhone(t);
    final started = t.binding.clock.now();
    final at = DateTime.utc(2026, 10, 27, 0, 10);
    final engine = FakeCallEngine(registerAfter: Duration.zero);
    await engine.start();
    await t.pumpWidget(
      await appUnderTest(
        engine: engine,
        clock: () => at.add(t.binding.clock.now().difference(started)),
      ),
    );
    await _settle(t);
    await t.tap(_tab('Contacts'));
    await _settle(t);
    drawn = 0;
    debugOnRebuildDirtyWidget = (e, _) {
      if ('${e.widget.runtimeType}' == 'OnCallTime') drawn++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    return engine;
  }

  Future<void> end(WidgetTester t, FakeCallEngine engine) async {
    debugOnRebuildDirtyWidget = null;
    await t.pumpWidget(const SizedBox());
    await engine.dispose();
  }

  Future<void> pass(WidgetTester t, int ms) async {
    for (var i = 0; i < ms; i += 100) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  /// What the row of [extension] says, on the screen or not.
  String line(WidgetTester t, String extension) => t
      .widgetList<Text>(
        find.textContaining('$extension · On a call', skipOffstage: false),
      )
      .single
      .data!;

  testWidgets(
    'on the screen: once a second for each on a call, as the words '
    'change',
    variant: _both,
    (t) async {
      final e = await contacts(t);
      expect(line(t, '202'), '202 · On a call · 1:37');
      // 0.8 s have passed, so it changes in the next 0.3 s and not a second on.
      await pass(t, 300);
      expect(line(t, '202'), '202 · On a call · 1:38');
      expect(drawn, 2);
      await pass(t, 5000);
      expect(line(t, '202'), '202 · On a call · 1:43');
      expect(line(t, '201'), '201 · On a call · 4:18');
      expect(drawn, 12);
      await end(t, e);
    },
  );

  testWidgets(
    'on another tab it is not drawn, and is right on coming '
    'back',
    variant: _both,
    (t) async {
      final e = await contacts(t);
      await t.tap(_tab('Keypad'));
      await _settle(t);
      drawn = 0;
      await pass(t, 20000);
      expect(drawn, 0);
      await t.tap(_tab('Contacts'));
      await t.pump();
      expect(line(t, '202'), '202 · On a call · 1:58');
      drawn = 0;
      await pass(t, 3000);
      expect(drawn, 6);
      await end(t, e);
    },
  );

  testWidgets('nor under a call, or with the app away', variant: _both, (
    t,
  ) async {
    final e = await contacts(t);
    late String id;
    await t.runAsync(
      () async => id = e.simulateIncoming(remoteNumber: '+61491570006'),
    );
    await _settle(t);
    await _settle(t);
    drawn = 0;
    await pass(t, 5000);
    expect(drawn, 0);
    await t.runAsync(() async => e.remoteHangup(id));
    await _settle(t);
    // The lists are fetched again after a call, which draws them all.
    await pass(t, 9000);
    drawn = 0;
    await pass(t, 2000);
    expect(drawn, 4);

    void state(AppLifecycleState s) =>
        t.binding.handleAppLifecycleStateChanged(s);
    // Beside another app in a split screen it can still be seen.
    state(AppLifecycleState.inactive);
    drawn = 0;
    await pass(t, 2000);
    expect(drawn, 4);
    state(AppLifecycleState.hidden);
    state(AppLifecycleState.paused);
    // No frame is drawn away, but a timer would still ask for one.
    await t.binding.delayed(const Duration(seconds: 20));
    final asked = find.byElementPredicate(
      (e) => '${e.widget.runtimeType}' == 'OnCallTime' && e.dirty,
      skipOffstage: false,
    );
    expect(asked, findsNothing);
    final before = line(t, '202');
    state(AppLifecycleState.hidden);
    state(AppLifecycleState.inactive);
    state(AppLifecycleState.resumed);
    await t.pump();
    expect(line(t, '202'), isNot(before));
    await end(t, e);
  });

  testWidgets(
    "a colleague's own page counts up too, by the same "
    'rule',
    variant: _both,
    (t) async {
      final e = await contacts(t);
      await t.tap(find.text('Reception'));
      await _settle(t);
      String page() => t
          .widget<Text>(
            find.textContaining('ext 201 · On a call', skipOffstage: false),
          )
          .data!;
      int seconds() {
        final time = page().split(' · ').last.split(':');
        return int.parse(time[0]) * 60 + int.parse(time[1]);
      }

      final was = seconds();
      drawn = 0;
      await pass(t, 5000);
      expect(seconds(), was + 5);
      expect(drawn, 5);

      await t.tap(_tab('Keypad'));
      await _settle(t);
      drawn = 0;
      await pass(t, 20000);
      expect(drawn, 0);
      await t.tap(_tab('Contacts'));
      await t.pump();
      expect(seconds(), greaterThan(was + 24));

      void state(AppLifecycleState s) =>
          t.binding.handleAppLifecycleStateChanged(s);
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.hidden);
      state(AppLifecycleState.paused);
      await t.binding.delayed(const Duration(seconds: 20));
      expect(
        find.byElementPredicate(
          (e) => '${e.widget.runtimeType}' == 'OnCallTime' && e.dirty,
          skipOffstage: false,
        ),
        findsNothing,
      );
      final away = seconds();
      state(AppLifecycleState.hidden);
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.resumed);
      await t.pump();
      expect(seconds(), greaterThanOrEqualTo(away + 20));
      await end(t, e);
    },
  );

  testWidgets('nobody on a call the screen shows: no timer at all', (t) async {
    final e = await contacts(t);
    await t.tap(find.text('Phone contacts'));
    await _settle(t);
    drawn = 0;
    await pass(t, 3000);
    expect(drawn, 0);
    await end(t, e);
  });
}
