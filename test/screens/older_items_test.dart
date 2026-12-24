// Older calls, voicemail, conversations and texts, as far as a person scrolls:
// the whole app against the model's platform, which has 130 more of each.
import 'package:call_engine/call_engine.dart' show EndReason;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/features/loaded_list.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../model/lists_model.dart';
import '../support/phone.dart';

Finder _tab(String name) =>
    find.descendant(of: find.byType(VpTabBar), matching: find.text(name));

final _phones = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void main() {
  setUpAll(loadAppFonts);

  void older(
    String what,
    Future<void> Function(WidgetTester t, ListsModel l) body,
  ) => testWidgets(what, variant: _phones, (t) async {
    usePhone(t);
    final l = ListsModel(
      t,
      1,
      ios: defaultTargetPlatform == TargetPlatform.iOS,
      many: 130,
    );
    await l.start();
    await body(t, l);
    await l.close();
  });

  Future<void> open(WidgetTester t, ListsModel l, String tab) async {
    await t.tap(_tab(tab));
    await l.settle();
  }

  ScrollPosition list(WidgetTester t) => t
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(CustomScrollView).hitTestable().last,
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  /// Down (or up a conversation) a screen at a time.
  Future<void> scroll(WidgetTester t, ListsModel l, {int times = 100}) async {
    for (var i = 0; i < times; i++) {
      final p = list(t);
      if (p.extentAfter == 0) return;
      p.jumpTo(p.pixels + 500);
      await t.pump();
      await l.settle();
    }
  }

  older('Recents goes on to the last call, page by page', (t, l) async {
    await open(t, l, 'Recents');
    expect(l.lists.olderPages, 0);
    await scroll(t, l);
    expect(find.textContaining('Old 130'), findsOneWidget);
    expect(l.lists.olderPages, 2);
    expect(find.textContaining('older calls'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  older('a filter goes on with that filter', (t, l) async {
    await open(t, l, 'Recents');
    await t.tap(find.textContaining('Mine only'));
    await l.settle();
    await scroll(t, l);
    expect(find.textContaining('Old 130'), findsOneWidget);
    expect(
      l.m.c.read(loadedCallsProvider(RecentsFilter.mine)).items,
      hasLength(l.mine.calls('all', mine: true).length),
    );
  });

  older('Messages and a conversation: older ones too, the texts at the '
      'top', (t, l) async {
    await open(t, l, 'Messages');
    await scroll(t, l);
    expect(find.textContaining('Old 130'), findsOneWidget);
    list(t).jumpTo(0);
    await l.settle();
    await t.tap(find.textContaining('Olivia Chen').first);
    await l.settle();
    await scroll(t, l);
    expect(find.textContaining('older text 130'), findsOneWidget);
    expect(l.lists.olderPages, 4);
  });

  older('an older conversation opens with its name and can be answered', (
    t,
    l,
  ) async {
    await open(t, l, 'Messages');
    await scroll(t, l, times: 14);
    final row = find.textContaining(RegExp(r'^Old \d+')).hitTestable().at(3);
    final name = (row.evaluate().single.widget as Text).data!;
    await t.tap(row);
    await l.settle();
    expect(find.text(name).hitTestable(), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Thanks');
    await l.settle();
    await t.tap(find.bySemanticsLabel('Send').first);
    await l.settle();
    await l.pass(3000);
    expect(l.lists.sent, ['Thanks']);
    expect(find.textContaining('Thanks'), findsWidgets);
    await t.binding.handlePopRoute();
    await l.settle();
    final items = l.m.c.read(loadedThreadsProvider(null)).items;
    expect(items.first.lastText, contains('Thanks'));
    expect({for (final x in items) x.id}, hasLength(items.length));
  });

  older('the place stays when calls come in or go above it', (t, l) async {
    await open(t, l, 'Recents');
    await scroll(t, l, times: 9);
    final row = find.textContaining(RegExp(r'^Old \d+')).hitTestable().at(3);
    final name = (row.evaluate().single.widget as Text).data!;
    final at = t.getTopLeft(find.text(name)).dy;
    for (var i = 0; i < 3; i++) {
      l.lists.call(l.mine, '+61491570006', 'missed');
    }
    l.lists.voicemail(l.mine, '+61491570156');
    await l.pass(5000);
    expect(
      l.m.c.read(loadedCallsProvider(RecentsFilter.all)).items.first.id,
      l.mine.history.first['id'],
    );
    expect(t.getTopLeft(find.text(name)).dy, moreOrLessEquals(at));
    // All the way back up, to the newest.
    for (var i = 0; i < 60 && list(t).pixels > 0; i++) {
      list(t).jumpTo((list(t).pixels - 300).clamp(0, double.infinity));
      await t.pump();
    }
    await l.settle();
    expect(list(t).pixels, 0);
    expect(
      find.textContaining('${l.mine.history.first['name']}'),
      findsWidgets,
    );
  });

  older('a new text while reading older ones: the place stays', (t, l) async {
    await open(t, l, 'Messages');
    await t.tap(find.textContaining('Olivia Chen').first);
    await l.settle();
    await scroll(t, l, times: 5);
    final row = find.textContaining(RegExp(r'^older text')).hitTestable().at(2);
    final words = (row.evaluate().single.widget as Text).data!;
    final at = t.getTopLeft(find.text(words)).dy;
    final thread = l.mine.threads.firstWhere(
      (x) => '${x['name']}' == 'Olivia Chen',
    );
    l.lists.textIn(l.mine, thread, 'And one more thing');
    await l.pass(5000);
    expect(
      l.m.c.read(loadedTextsProvider('${thread['id']}')).items.first.text,
      'And one more thing',
    );
    expect(t.getTopLeft(find.text(words)).dy, moreOrLessEquals(at));
  });

  older("a page that doesn't load says so, and can be tried again", (
    t,
    l,
  ) async {
    await open(t, l, 'Recents');
    l.lists.ill = true;
    await scroll(t, l);
    final said = find.text("Older calls didn't load.");
    expect(
      find.ancestor(
        of: said,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.liveRegion == true,
        ),
      ),
      findsOneWidget,
    );
    expect(said, findsOneWidget);
    l.lists.ill = false;
    await t.tap(find.text('Try again'));
    await l.settle();
    await scroll(t, l);
    expect(find.textContaining('Old 130'), findsOneWidget);
  });

  older('an older voicemail deleted here goes at once and for good', (
    t,
    l,
  ) async {
    await open(t, l, 'Recents');
    await t.tap(find.textContaining(RegExp('^Voicemail')).first);
    await l.settle();
    await scroll(t, l);
    final row = find.textContaining(RegExp(r'^Old \d+')).hitTestable().last;
    final name = (row.evaluate().single.widget as Text).data!;
    await t.tap(row);
    await l.settle();
    list(t).jumpTo(0);
    await l.settle();
    expect(find.text(name), findsOneWidget);
    await t.tap(find.bySemanticsLabel('Delete').first);
    await l.settle();
    await t.tap(find.widgetWithText(TextButton, 'Delete'));
    await l.settle();
    expect(find.text(name), findsNothing);
    await scroll(t, l);
    expect(find.text(name), findsNothing);
  });

  older("an older call's page finds its voicemail", (t, l) async {
    await open(t, l, 'Recents');
    await scroll(t, l);
    // Old 130 left one, on a page of its own.
    final details = find.bySemanticsLabel(RegExp('^Details for Old 130')).first;
    await t.tap(details);
    await l.settle();
    await l.settle();
    expect(find.bySemanticsLabel('Play'), findsWidgets);
  });

  older('a call too short to show takes nothing from the next opening of '
      'Recents', (t, l) async {
    await open(t, l, 'Recents');
    final id = l.m.engine.ring('+61491570006')!;
    l.m.engine.farEnds(id, EndReason.remote);
    await l.settle();
    await open(t, l, 'Keypad');
    l.lists.call(l.mine, '+61491570006', 'missed');
    await l.pass(5000);
    expect(l.mine.unseen, isNotEmpty);
    await open(t, l, 'Recents');
    expect(l.mine.unseen, isEmpty);
  });

  testWidgets('500 at most, and it says so', (t) async {
    usePhone(t);
    final l = ListsModel(t, 1, ios: false, many: 700);
    await l.start();
    await open(t, l, 'Recents');
    await scroll(t, l, times: 200);
    expect(find.text('Only the newest 500 calls are here.'), findsOneWidget);
    expect(
      l.m.c.read(loadedCallsProvider(RecentsFilter.all)).items,
      hasLength(LoadedList.most),
    );
    expect(l.lists.olderPages, 9);
    await l.close();
  });
}
