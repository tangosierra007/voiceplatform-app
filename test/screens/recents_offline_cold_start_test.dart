// B994 (S1 step 25, Sat 26): after a force stop and a cold start with no
// network, the banner said "Your tabs are as this phone last saw them" and
// Recents said "No calls yet.". Signed in from the stored session, the app
// has no access token until the refresh works, and Recents' page is then
// empty: that is no answer from the platform, so Recents now says it didn't
// load. Nothing about the calls is kept on the phone (FU463). The whole app
// with no network; nothing is dialled.
//
// Review 3959 M1: nor may "No calls yet." show before the refresh fails (a
// slow network, no banner yet) or while the page loads once the token comes.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/shell/me_failed_banner.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

const _didntLoad = "Recents didn't load. Pull down to try again.";

const _noCalls = HistoryPage(
  items: [],
  counts: Counts(missed: 0, voicemail: 0),
);

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> _openRecents(WidgetTester t) async {
  await t.tap(
    find.descendant(of: find.byType(VpTabBar), matching: find.text('Recents')),
  );
  await _settle(t);
}

/// A cold start with no network: signed in (the stored session), no access
/// token, `GET /me` unavailable, the tab set kept from before. The real shell
/// status, so the banner is the phone's.
Future<Widget> _coldStartOffline({void Function()? onMe}) => appUnderTest(
  status: null,
  prefs: const {LastKnownShellNotifier.storageKey: true},
  history: const [],
  me: () async {
    onMe?.call();
    throw const MeUnavailable();
  },
);

void main() {
  testWidgets('a cold start with no network: Recents says it did not load, '
      'not "No calls yet."', (t) async {
    usePhone(t);
    await t.pumpWidget(await _coldStartOffline());
    await _settle(t);
    await _openRecents(t);
    expect(find.byType(MeFailedBanner), findsOneWidget);
    expect(
      find.textContaining(MeFailedBanner.knownTabs, findRichText: true),
      findsOneWidget,
    );
    expect(find.text(_didntLoad), findsOneWidget);
    expect(find.text('No calls yet.'), findsNothing);
  });

  testWidgets('the Missed filter says the same', (t) async {
    usePhone(t);
    await t.pumpWidget(await _coldStartOffline());
    await _settle(t);
    await _openRecents(t);
    await t.tap(find.textContaining('Missed').first);
    await _settle(t);
    expect(find.text(_didntLoad), findsOneWidget);
    expect(find.text('No missed calls.'), findsNothing);
  });

  testWidgets('pulling down asks for the session again', (t) async {
    usePhone(t);
    var asked = 0;
    await t.pumpWidget(await _coldStartOffline(onMe: () => asked++));
    await _settle(t);
    await _openRecents(t);
    final before = asked;
    await t.fling(find.text(_didntLoad), const Offset(0, 400), 1500);
    await t.pumpAndSettle();
    expect(asked, greaterThan(before));
    expect(find.text(_didntLoad), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
  });

  testWidgets('with an access token an empty list is an answer: '
      '"No calls yet." even under the banner', (t) async {
    usePhone(t);
    await t.pumpWidget(
      await appUnderTest(
        status: const ShellStatus(hasSmsLine: true, meFailed: true),
        accessToken: 'tok',
        history: const [],
      ),
    );
    await _settle(t);
    await _openRecents(t);
    expect(find.byType(MeFailedBanner), findsOneWidget);
    expect(find.text('No calls yet.'), findsOneWidget);
    expect(find.text(_didntLoad), findsNothing);
  });

  testWidgets('signed in, no token yet and no banner (the refresh still '
      'trying on a slow network): no "No calls yet."', (t) async {
    usePhone(t);
    await t.pumpWidget(await appUnderTest(history: const []));
    await _settle(t);
    await _openRecents(t);
    expect(find.byType(MeFailedBanner), findsNothing);
    expect(find.text('No calls yet.'), findsNothing);
    expect(find.text(_didntLoad), findsNothing);
  });

  testWidgets('the same slow start on the Missed filter: no "No missed '
      'calls." and no load error either', (t) async {
    usePhone(t);
    await t.pumpWidget(await appUnderTest(history: const []));
    await _settle(t);
    await _openRecents(t);
    await t.tap(find.textContaining('Missed').first);
    await _settle(t);
    expect(find.byType(MeFailedBanner), findsNothing);
    expect(find.text('No missed calls.'), findsNothing);
    expect(find.text('No calls yet.'), findsNothing);
    expect(find.text(_didntLoad), findsNothing);
  });

  testWidgets('the token comes: no "No calls yet." while the page loads, '
      'then the answer', (t) async {
    usePhone(t);
    final reply = Completer<HistoryPage>();
    await t.pumpWidget(
      await appUnderTest(
        historyFor: (token, _) =>
            token == null ? Future.value(_noCalls) : reply.future,
      ),
    );
    await _settle(t);
    await _openRecents(t);
    expect(find.text('No calls yet.'), findsNothing);
    ProviderScope.containerOf(
      t.element(find.byType(VpTabBar)),
    ).read(accessTokenProvider.notifier).set('tok');
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('No calls yet.'), findsNothing);
      expect(find.text(_didntLoad), findsNothing);
    }
    reply.complete(_noCalls);
    await _settle(t);
    expect(find.text('No calls yet.'), findsOneWidget);
    expect(find.text(_didntLoad), findsNothing);
  });

  testWidgets('online (a token) with no calls: still "No calls yet."', (
    t,
  ) async {
    usePhone(t);
    await t.pumpWidget(
      await appUnderTest(accessToken: 'tok', history: const []),
    );
    await _settle(t);
    await _openRecents(t);
    expect(find.byType(MeFailedBanner), findsNothing);
    expect(find.text('No calls yet.'), findsOneWidget);
    expect(find.text(_didntLoad), findsNothing);
  });
}
