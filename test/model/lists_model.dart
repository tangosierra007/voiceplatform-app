// A person who goes through Recents, Voicemail, Messages and Contacts while the
// lists change under them, and what must hold all the while.
import 'dart:async';
import 'dart:math';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/features/loaded_list.dart';
import 'package:voiceplatform_app/features/me/me_data.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
import 'package:voiceplatform_app/features/recents/call_safe_audio.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart'
    show mediaOwnerProvider;
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/me/me_pages.dart';
import 'package:voiceplatform_app/screens/recents/voicemail_view.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/net/retry.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/shell/vp_nav_rail.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:voiceplatform_app/widgets/vp_long_list.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpPushType;

import '../support/call_fakes.dart';
import 'lists_platform.dart';
import 'phone_model.dart';

const _callers = [
  '+61491570006',
  '+61491570156',
  '+61491570737',
  '+61355501987',
  '+61491572549',
];

const _phone = Size(390, 844);
const _unfolded = Size(884, 1030);

/// Each thing asked of the player takes a moment. As just_audio, one that has been
/// stopped plays again from the top when it is told to.
class _Player extends FakeMediaPlayer {
  _Player(this._random);
  final Random _random;
  int busy = 0;

  Future<void> _soon(Future<void> Function() f) async {
    busy++;
    await Future<void>.delayed(Duration(milliseconds: _random.nextInt(250)));
    busy--;
    await f();
  }

  @override
  Future<void> open(Uri url, Map<String, String> headers) =>
      _soon(() => super.open(url, headers));

  @override
  Future<void> setSpeaker(bool on) => _soon(() => super.setSpeaker(on));
}

/// Ends a run without a fault: only a debug build stops here.
class DebugCheck implements Exception {
  const DebugCheck();
}

class ListsModel {
  ListsModel(
    this.t,
    int seed, {
    required bool ios,
    int pageSize = 50,
    int many = 0,
  }) : lists = ListsPlatform(
         Random(seed ^ 0x5bd1e995),
         () => t.binding.clock.now(),
         badgesOnOpen: seed.isEven,
         pageSize: pageSize,
         many: many,
       ) {
    m = PhoneModel(
      t,
      seed,
      ios: ios,
      platform: lists,
      live: LiveEvents(
        connect: lists.connect,
        poll: (_) async => (items: null, etag: null),
        random: Random(seed),
      ),
      retry: retryRequest,
      player: (engine) => ios
          ? CallSafeMediaPlayer(sound, engine, release: () async {})
          : sound,
    );
  }

  final WidgetTester t;
  final _onError = FlutterError.onError;
  String? _thrown;
  bool _debugCheck = false;
  final ListsPlatform lists;
  late final sound = _Player(Random(m.seed));

  /// The phone, with the app on it.
  late final PhoneModel m;
  Random get random => m.random;
  bool chance(int oneIn) => m.chance(oneIn);
  T pick<T>(List<T> from) => m.pick(from);
  void say(String s) => m.say(s);
  Lists get mine => lists.of(m.person!);

  Never _broken(String rule) => throw BrokenRule(rule);

  Future<void> start() async {
    lists.device = () => m.store.session?.deviceId;
    // Where the first of them came from: the binding keeps only what it was.
    FlutterError.onError = (d) {
      // go_router, at a second Back before a frame: that Back does nothing.
      if ('${d.stack}'.contains('GoRouterDelegate._findCurrentNavigators')) {
        return;
      }
      // Flutter 3.50.4, while a page slides in on an iPhone: the screen reader's
      // tree misses one frame, and the next has it.
      if ('${d.stack}'.contains('_updateSemanticsNodeGeometry')) return;
      // Riverpod, in debug builds only: a list asked for again twice in one frame.
      if ('${d.exception}'.contains(
        RegExp('uninitialized provider|_skippedNotification'),
      )) {
        _debugCheck = true;
        return;
      }
      _thrown ??= PhoneModel.from(d.stack ?? StackTrace.empty);
      _onError?.call(d);
    };
    _size(_phone);
    await m.start();
    _freshAll();
    await pass(3000);
  }

  bool _closed = false;

  Future<void> close() async {
    _closed = true;
    FlutterError.onError = _onError;
    _size(_phone);
    lists.dispose();
    await m.close();
  }

  void _size(Size s) => t.view.physicalSize = s * t.view.devicePixelRatio;

  /// Everything has just been asked for.
  void _freshAll() {
    for (final p in Part.values) {
      lists.tell(m.person!, p);
    }
  }

  /// Time passes, and at every frame nothing shows that mustn't.
  Future<void> pass(int ms, {int step = 60}) async {
    for (var left = ms; left > 0; left -= step) {
      await t.pump(Duration(milliseconds: min(left, step)));
      watch();
    }
  }

  /// Until every answer is here and what follows has been drawn.
  Future<void> settle() async {
    // A request can lead to the next, a moment later.
    var quiet = 0;
    for (var i = 0; i < 150 && quiet < 4; i++) {
      await pass(100, step: 100);
      quiet = m.engine.quiet && lists.pending == 0 && sound.busy == 0
          ? quiet + 1
          : 0;
    }
  }

  // -------------------------------------------------------- what is shown

  AppTab? get tab {
    final bar = find.byType(VpTabBar).evaluate();
    if (bar.isNotEmpty) return (bar.first.widget as VpTabBar).current;
    final rail = find.byType(VpNavRail).evaluate();
    if (rail.isNotEmpty) return (rail.first.widget as VpNavRail).current;
    return null;
  }

  RecentsFilter get filter => m.c.read(recentsFilterProvider);
  String? get box => m.c.read(voicemailBoxProvider);
  String? get line => m.c.read(messagesLineProvider);
  bool get onVoicemail =>
      tab == AppTab.recents &&
      path == Routes.recents &&
      filter == RecentsFilter.voicemail;

  /// Voicemail, or a call's page with its message.
  bool get _showsCard =>
      onVoicemail ||
      tab == AppTab.recents &&
          path == Routes.recents &&
          find.byType(VoicemailPlayerCard).evaluate().isNotEmpty;

  /// The conversation that fills the screen.
  String? get thread => path.startsWith('/thread/') ? path.substring(8) : null;

  /// The page on top.
  String get path => m.c
      .read(routerProvider)
      .routerDelegate
      .currentConfiguration
      .last
      .matchedLocation;

  // ---------------------------------------------------------------- rules

  /// Deleted here, and gone from the screen since.
  final _gone = <String>{};
  String _where = '';

  /// Signing out: the screens go in a moment.
  bool _leaves = false;

  void watch() {
    final e = t.takeException();
    if (_debugCheck) throw const DebugCheck();
    if (e != null) {
      _broken('an exception: ${'$e'.split('\n').first}, from $_thrown');
    }
    m.checkPeople();
    if (lists.sent.length > lists.sent.toSet().length) {
      _broken('a text went out twice');
    }
    // Said, and what played before plays on.
    if (lists.failed.any((f) => f.startsWith('POST /recordings'))) {
      _wanted = null;
    }
    // Gone elsewhere since: what failed there may go unsaid.
    if (_where != _here) _where = '';
    if (!m.inFront || !m.signedIn) return;
    if (lists.failed.isNotEmpty &&
        m.texts.any(
          (s) => s.contains(RegExp("didn't|can't be deleted|may have gone")),
        )) {
      lists.failed.clear();
    }
    _whole();
    _still();
    if (tab == AppTab.recents) {
      final v = m.c.read(loadedVoicemailProvider(box).exists) && onVoicemail
          ? m.c.read(loadedVoicemailProvider(box)).items
          : null;
      if (v != null) {
        final ids = {for (final x in v) x.id};
        if (_gone.any(ids.contains)) _broken('a deleted voicemail came back');
        for (final d in lists.done) {
          if (!d.endsWith('/delete')) continue;
          final id = d.split('/')[3];
          if (!ids.contains(id)) _gone.add(id);
        }
      }
    }
  }

  /// The list on the screen as far as it is on the phone, and the platform's.
  (String, Loaded<Object?>, List<Json>)? get _list {
    final c = m.c;
    if (thread case final id?) {
      if (!c.read(loadedTextsProvider(id).exists)) return null;
      return (
        'a conversation',
        c.read(loadedTextsProvider(id)),
        [...?mine.texts[id]?.reversed],
      );
    }
    if (path == _recordings) {
      if (!c.read(loadedRecordingsProvider.exists)) return null;
      return ('Recordings', c.read(loadedRecordingsProvider), mine.recordings);
    }
    if (tab == AppTab.recents && path == Routes.recents) {
      if (filter == RecentsFilter.voicemail) {
        if (!c.read(loadedVoicemailProvider(box).exists)) return null;
        return (
          'Voicemail',
          c.read(loadedVoicemailProvider(box)),
          mine.messages(box),
        );
      }
      if (!c.read(loadedCallsProvider(filter).exists)) return null;
      return (
        'Recents',
        c.read(loadedCallsProvider(filter)),
        _calls(mine, filter),
      );
    }
    if (tab == AppTab.messages && path == Routes.messages) {
      if (!c.read(loadedThreadsProvider(line).exists)) return null;
      return (
        'Messages',
        c.read(loadedThreadsProvider(line)),
        mine.conversations(line),
      );
    }
    return null;
  }

  static const _recordings = '/me/recordings';

  static List<Json> _calls(Lists l, RecentsFilter f) => l.calls(
    f == RecentsFilter.missed ? 'missed' : 'all',
    mine: f == RecentsFilter.mine,
  );

  static (String, DateTime) _idAt(Object? x) => switch (x) {
    HistoryEntry() => (x.id, x.at),
    VoicemailMessage() => (x.id, x.at),
    Thread() => (x.id, x.lastAt),
    Message() => (x.id, x.at),
    Recording() => (x.id, x.at),
    _ => throw StateError('$x'),
  };

  /// Nothing twice, nothing out of order, and between the first and the last
  /// nothing missing.
  void _whole() {
    final (what, loaded, there) = _list ?? ('', const Loaded(), const []);
    if (loaded.items.isEmpty) return;
    final rows = [for (final x in loaded.items) _idAt(x)];
    final ids = {for (final (id, _) in rows) id};
    if (ids.length < rows.length) _broken('$what shows one twice');
    for (var i = 1; i < rows.length; i++) {
      if (rows[i].$2.isAfter(rows[i - 1].$2)) _broken('$what is out of order');
    }
    for (final r in there) {
      final at = DateTime.parse('${r['lastAt'] ?? r['at']}');
      if (at.isBefore(rows.first.$2) &&
          at.isAfter(rows.last.$2) &&
          !ids.contains(r['id']) &&
          !(lists.leftOut &&
              const ['Voicemail', 'Recordings'].contains(what))) {
        _broken('$what misses one in the middle');
      }
    }
    if (rows.length > LoadedList.most) _broken('$what goes on and on');
  }

  /// The first whole row on the screen, and where it was.
  (Key?, double, double)? _held;

  /// Unless the person does something, the row being read stays where it is.
  void _still() {
    final was = _held;
    _held = null;
    final f = find.byType(VpKeepingList).hitTestable();
    if (f.evaluate().isEmpty) return;
    final list = f.evaluate().last;
    final sliver = list.renderObject! as RenderSliverList;
    final p = Scrollable.of(list).position;
    final top = sliver.constraints.scrollOffset;
    if (top <= 0 || p.outOfRange || p.isScrollingNotifier.value) return;
    (Key?, double)? first;
    list.visitChildElements((e) {
      final at =
          (e.renderObject!.parentData! as SliverMultiBoxAdaptorParentData)
              .layoutOffset;
      if (at == null) return;
      if (was != null &&
          e.widget.key == was.$1 &&
          (at - top - was.$2).abs() > 1 &&
          p.extentAfter > 0 &&
          p.viewportDimension == was.$3) {
        _broken('the row being read moved by ${at - top - was.$2}');
      }
      if (at >= top && at < (first?.$2 ?? double.infinity)) {
        first = (e.widget.key, at);
      }
    });
    if (first case (final key, final at)) {
      _held = (key, at - top, p.viewportDimension);
    }
  }

  /// With everything answered.
  void check() {
    final p = sound.state.playing;
    if (p && !m.signedIn) _broken('voicemail plays with nobody signed in');
    if (p && m.ios && m.engine.anyUp) _broken('voicemail plays during a call');
    // Until it has slid away.
    final recordings = find.byType(RecordingsScreen).evaluate().isNotEmpty;
    // On the way out the card goes first.
    final hidden = !_showsCard && !recordings && !_leaves;
    if (p && m.inFront && !m.engine.anyUp && hidden) {
      _broken('voicemail plays with nothing on the screen to stop it');
    }
    if (p && !recordings && m.c.read(mediaOwnerProvider) == null) {
      _broken('a voicemail plays that nothing on the screen can pause');
    }
    if (p && recordings && _wanted != null) {
      final id = sound.opened.last.$1.pathSegments.last;
      final name = mine.recordings
          .where((r) => r['id'] == id)
          .map((r) => r['name'])
          .firstOrNull;
      if (name != null && !_wanted!.startsWith('Play $name ')) {
        _broken('"$_wanted" was tapped last, and $name plays');
      }
    }
    if (!m.inFront || !m.signedIn || m.engine.anyUp) {
      return lists.failed.clear();
    }
    if (_overtaken) {
      lists.failed.removeWhere((f) => f.startsWith('POST /recordings'));
      _overtaken = false;
    }
    final asked = lists.failed
        .where((f) => !f.endsWith('/read') && _where == _here && !_leaves)
        .firstOrNull;
    lists.failed.clear();
    if (asked != null) {
      _broken(
        '${asked.replaceAll(RegExp('/[^/]*-[^/]*'), '')} '
        'failed and nothing says so',
      );
    }
    // Not behind a sheet, or the lock.
    if (m.locked || find.byType(BottomSheet).evaluate().isNotEmpty) return;
    if (_empty case final what?) {
      if (!m.texts.any((s) => s.contains("didn't load"))) {
        _broken('$what failed and nothing says so');
      }
      if (find.byType(RefreshIndicator).hitTestable().evaluate().isEmpty &&
          find.text('Try again').hitTestable().evaluate().isEmpty) {
        _broken('$what failed and there is no way on');
      }
    }
  }

  String get _here =>
      '$path $tab $filter $box $line ${m.c.read(pickedRecentProvider)}';

  /// The list on the screen that has nothing to show because of a failure.
  String? get _empty {
    bool bad(AsyncValue<Object?> v) =>
        v.hasError && !v.hasValue && !v.isLoading;
    final c = m.c;
    if (thread case final id?) {
      return bad(c.read(threadMessagesProvider(id))) ? 'a conversation' : null;
    }
    if (path == '/new-message') {
      return bad(c.read(smsLinesProvider)) ? 'the lines to text from' : null;
    }
    return switch (tab) {
      AppTab.recents when path != Routes.recents => null,
      AppTab.recents when filter == RecentsFilter.voicemail =>
        bad(c.read(voicemailMessagesProvider(box))) ? 'Voicemail' : null,
      AppTab.recents => bad(c.read(historyProvider(filter))) ? 'Recents' : null,
      AppTab.messages when path == Routes.messages =>
        bad(c.read(threadsProvider(line))) ? 'Messages' : null,
      _ => null,
    };
  }

  // ---------------------------------------------------------------- steps

  Future<void> step() async {
    _held = null;
    if (!m.inFront) {
      if (chance(3)) {
        await _far();
      } else if (chance(m.seed % 4 == 2 ? 2 : 4)) {
        await _restart();
      } else {
        say('to the front');
        front();
      }
    } else if (m.engine.anyUp) {
      chance(3) ? await _endCall() : await m.step(account: false);
      if (!m.engine.anyUp) _callEnded(known: false);
    } else if (m.locked) {
      await m.tap('Unlock');
    } else if (m.c.read(authProvider) is AuthStarting) {
      if (m.store.refuses) m.refuse(on: false);
      await m.tap('Try again');
      await settle();
      if (m.signedIn) _freshAll();
    } else if (!m.signedIn) {
      if (m.store.refuses) m.refuse(on: false);
      final who = pick(['ava', 'ben']);
      say('sign in as $who');
      await m.signIn(who);
      _leaves = false;
      // Both have the fixtures' ids.
      _gone.clear();
      lists.done.clear();
      if (m.signedIn) _freshAll();
    } else {
      final n = random.nextInt(100);
      if (n < 58) {
        await _user();
      } else if (n < 80) {
        await _far();
      } else {
        await _phoneStep();
      }
    }
    if (chance(3)) {
      await pass(random.nextInt(150));
    } else {
      await settle();
      check();
    }
  }

  void front() {
    m.front();
    // The app asks for everything two seconds later: what is there just before.
    Timer(const Duration(milliseconds: 1900), () {
      if (!_closed && m.inFront && m.signedIn) _freshAll();
    });
  }

  static final _notThese = RegExp(
    '^(Call|Back to call|Status|Greeting|Text |Message |Send)',
  );

  /// What a tap on the screen does something with, by its name.
  Map<String, Finder> get buttons {
    final all = <String, Finder>{};
    for (final e
        in find
            .byWidgetPredicate(
              (w) =>
                  w is Semantics &&
                  w.properties.button == true &&
                  w.properties.enabled != false &&
                  (w.properties.label ?? '').isNotEmpty &&
                  !_notThese.hasMatch(w.properties.label!),
            )
            .hitTestable()
            .evaluate()) {
      all[(e.widget as Semantics).properties.label!] = find.byWidget(e.widget);
    }
    for (final e in find.byType(TextButton).hitTestable().evaluate()) {
      final text = find.descendant(
        of: find.byWidget(e.widget),
        matching: find.byType(Text),
      );
      all['answer ${(text.evaluate().first.widget as Text).data}'] = find
          .byWidget(e.widget);
    }
    return all;
  }

  /// The last recording asked for, and whether another was on its way then: how
  /// that one ends is nobody's business any more.
  String? _wanted;
  bool _overtaken = false;

  Future<void> _touch(String name, Finder f) async {
    say('tap $name');
    _wanted = path == _recordings && name.startsWith('Play ') ? name : null;
    if (_wanted != null && lists.pending > 0) _overtaken = true;
    m.touch(t.getCenter(f.first));
    await t.pump();
    if (name.startsWith(RegExp('Send|Play|answer'))) _where = _here;
  }

  Future<void> _goTo(AppTab x) async {
    final f = find
        .descendant(
          of: find.byWidgetPredicate((w) => w is VpTabBar || w is VpNavRail),
          matching: find.text(x.label),
        )
        .hitTestable();
    if (f.evaluate().isEmpty) return;
    await _touch('the ${x.name} tab', f);
  }

  /// The lists on the screen, two of them side by side on a wide one.
  List<ScrollPosition> get _positions {
    for (final f in [
      find.descendant(
        of: find.byType(VpLongList),
        matching: find.byType(Scrollable),
      ),
      find.byType(Scrollable),
    ]) {
      final all = [
        for (final e in f.hitTestable().evaluate())
          ((e as StatefulElement).state as ScrollableState).position,
      ].where((p) => p.hasContentDimensions).toList();
      if (all.isNotEmpty) return all;
    }
    return [];
  }

  /// Down to the end of [list], a page at a time.
  Future<void> _toTheEnd(Loaded<Object?> Function() list) async {
    for (var i = 0; i < 60; i++) {
      final all = _positions;
      if (all.every((p) => p.extentAfter == 0) && !list().more) return;
      for (final p in all) {
        p.jumpTo(p.maxScrollExtent);
      }
      _held = null;
      await t.pump();
      await settle();
    }
    _broken('there is more, and the list ends');
  }

  int _words = 0;

  Future<void> _user() async {
    final fields = find.byType(TextField).hitTestable();
    if (tab != AppTab.contacts && fields.evaluate().isNotEmpty && !chance(3)) {
      return _write(fields);
    }
    switch (random.nextInt(12)) {
      case 0 || 1:
        return _goTo(
          pick([
            AppTab.recents,
            AppTab.recents,
            AppTab.messages,
            AppTab.messages,
            AppTab.contacts,
            AppTab.keypad,
          ]),
        );
      case 2:
        final f = find.byType(RefreshIndicator).hitTestable();
        if (f.evaluate().isEmpty) return;
        say('pull down');
        unawaited(t.state<RefreshIndicatorState>(f.last).show());
        return;
      case 3:
        return m.goBack();
      case 4:
        final p = _positions.firstOrNull;
        if (p == null) return;
        final to = pick([0, .3, .6, 1, 1]);
        say('scroll to $to');
        p.jumpTo(p.maxScrollExtent * to);
        return;
    }
    if (chance(10) && !path.startsWith('/thread')) {
      say('Me, Recordings');
      return m.goTo(_recordings);
    }
    if (path != _recordings && (tab == AppTab.me || tab == AppTab.keypad)) {
      return _goTo(AppTab.recents);
    }
    final all = buttons;
    if (all.isEmpty) return;
    final loud = [
      for (final n in all.keys)
        if (n.contains(RegExp('^(Play|Pause|Delete|answer|New message)'))) n,
    ];
    final n = loud.isNotEmpty && chance(2) ? pick(loud) : pick([...all.keys]);
    if (n.startsWith(RegExp('Play|answer')) && chance(3)) _fate();
    await _touch(n, all[n]!);
    if (n == 'Play' && chance(3)) {
      await _goTo(pick([AppTab.contacts, AppTab.keypad]));
    }
  }

  /// The words of the last text that hasn't gone.
  Future<void> _write(Finder fields) async {
    final send = find
        .byWidgetPredicate(
          (w) =>
              w is Semantics &&
              w.properties.label == 'Send' &&
              w.properties.enabled != false,
        )
        .hitTestable();
    final again = m.texts.any((s) => s.contains("didn't send")) && !chance(4);
    // What the app says may have gone isn't sent again.
    if (send.evaluate().isEmpty || !again) {
      final words = 'mine ${m.seed} ${++_words}';
      say('type "$words"');
      final n = fields.evaluate().length;
      if (n > 1) {
        await t.enterText(fields.first, '0${pick(_callers).substring(3)}');
      }
      // A call or a sign-out can take the page away.
      if (fields.evaluate().isEmpty) return;
      await t.enterText(fields.last, words);
      await t.pump();
    }
    if (send.evaluate().isEmpty) return;
    if (!again && chance(2)) _fate();
    await _touch('Send', send);
  }

  void _fate() {
    lists.next = pick(Fate.values);
    say('the next request is ${lists.next!.name}');
  }

  Future<void> _far() async {
    final l = mine;
    final who = pick(_callers);
    switch (random.nextInt(11)) {
      case 9:
        say('a recording');
        lists.recording(l, who);
      case 10:
        if (l.recordings.isEmpty) return;
        say('a recording is deleted');
        lists.unrecord(l, '${pick(l.recordings)['id']}');
      case 0:
        say('a missed call, on no phone of ours');
        lists.call(l, who, 'missed');
      case 1:
        say('a call somebody else answers');
        lists.call(l, who, 'answered_elsewhere');
      case 2 || 3:
        final push = chance(2);
        say('a voicemail${push ? ' and its push' : ''}');
        lists.voicemail(l, who);
        if (push) _push(VpPushType.voicemail, Part.recents);
      case 4 || 5:
        final push = chance(2);
        say('a text${push ? ' and its push' : ''}');
        lists.text(l, who);
        if (push) _push(VpPushType.message, Part.messages);
      case 6:
        final v = l.voicemails.where((v) => v['heard'] != true).firstOrNull;
        if (v == null) return;
        say('a voicemail is heard on another phone');
        lists.change(l, () => v['heard'] = true);
      case 7:
        if (l.voicemails.isEmpty) return;
        say('a voicemail is deleted on another phone');
        lists.delete(l, '${pick(l.voicemails)['id']}');
      case 8:
        final x = l.threads.where((x) => x['unread'] != 0).firstOrNull;
        if (x == null) return;
        say('a conversation is read on another phone');
        lists.read(l, '${x['id']}');
    }
  }

  void _push(VpPushType type, Part part) {
    if (!lists.network) return;
    m.extras.push(type);
    if (m.inFront) lists.tell(m.person!, part);
  }

  Future<void> _restart() async {
    unawaited(sound.stop());
    lists.networkGone();
    await m.startStep();
    _where = '';
    _freshAll();
  }

  Future<void> _phoneStep() async {
    switch (random.nextInt(14)) {
      case 10:
        await _restart();
      case 11:
        if (chance(2)) return;
        m.refuse(on: !m.store.refuses);
      case 12:
        final unlock = m.c.read(biometricUnlockProvider);
        say('the app lock ${unlock ? 'off' : 'on'}');
        await m.c.read(biometricUnlockProvider.notifier).set(!unlock);
      case 13:
        await _goTo(AppTab.keypad);
        await settle();
        say('dial an emergency number');
        m.emergency();
      case 0 || 1:
        final on = !lists.network;
        say('network ${on ? 'back' : 'lost'}');
        if (!on) lists.networkGone();
        m.network(on: on);
      case 2:
        lists.ill = !lists.ill;
        say('platform ${lists.ill ? 'ill' : 'well'}');
      case 3:
        say('to the back');
        m.back();
      case 4:
        final wide = t.view.physicalSize.width / t.view.devicePixelRatio > 600;
        say(wide ? 'folds' : 'unfolds');
        _size(wide ? _phone : _unfolded);
      case 5:
        say('access tokens expire');
        lists.expireTokens();
      case 6:
        _fate();
      case 7:
        final n = random.nextInt(90);
        say('$n seconds');
        await pass(n * 1000, step: 1000);
      case 8:
        final id = m.engine.ring(pick(_callers));
        if (id == null) return;
        say('it rings');
      case 9:
        if (!chance(2)) return;
        say('sign out');
        _leaves = true;
        m.signOut();
        // Its search for leftover greetings has no phone to look in here, and
        // is given up after ten seconds.
        if (!chance(4)) await pass(11000, step: 500);
    }
  }

  Future<void> _endCall() async {
    final id = m.engine.states.keys.first;
    final l = m.signedIn ? mine : null;
    final answered = chance(2);
    if (answered) {
      say('answered');
      unawaited(m.engine.answer(id).then((_) {}, onError: (Object _) {}));
      await settle();
      check();
    }
    say('the call ends');
    m.engine.farEnds(id, EndReason.remote);
    if (l == null) return;
    _callEnded(answered: answered);
  }

  /// [known]: it ended just now, so the app is about to look for it.
  void _callEnded({bool answered = false, bool known = true}) {
    if (!m.signedIn) return;
    final l = mine;
    // The platform writes it down in its own time.
    final who = pick(_callers);
    Timer(Duration(milliseconds: 200 + random.nextInt(5000)), () {
      if (!_closed) lists.call(l, who, answered ? 'answered' : 'missed');
    });
    if (!known) return;
    // Two seconds later the app looks for it, and once more if it isn't there.
    Timer(const Duration(milliseconds: 1900), () {
      if (_closed) return;
      if (m.inFront && m.signedIn && lists.of(m.person!) == l) {
        lists.tell(m.person!, Part.recents);
      }
    });
  }

  // ----------------------------------------------------------------- heal

  /// All is well again. After a while the lists have all that the app was told
  /// of, and once it has been away and back, all there is.
  Future<void> heal() async {
    say('all is well');
    lists.ill = false;
    lists.oddPages = false;
    m.store.refuses = m.signOuts.broken = false;
    lists.next = null;
    if (!lists.network) m.network(on: true);
    for (final id in m.engine.states.keys) {
      m.engine.farEnds(id, EndReason.remote);
    }
    if (!m.inFront) front();
    await m.tap('Unlock');
    await m.tap('Cancel');
    await pass(11000, step: 500);
    await m.tap('Try again');
    await m.c.read(biometricUnlockProvider.notifier).set(false);
    await _signedIn();
    await pass(190000, step: 1900);
    // Its tokens can be refused only now, their last answer lost.
    await _signedIn();
    await _compare(all: false);
    say('away and back');
    m.back();
    await pass(1000);
    front();
    await pass(12000, step: 200);
    await _compare(all: true);
  }

  void _same(bool all, String what, Object? shown, Object? there) {
    if ('$shown' == '$there') return;
    _broken(
      '${all ? 'back in front' : 'all is well'}: $what shows '
      'other than the platform has: $shown, and $there',
    );
  }

  Future<void> _signedIn() async {
    for (var i = 0; i < 5 && !m.signedIn; i++) {
      await pass(3000);
      await m.signIn(pick(['ava', 'ben']));
      _gone.clear();
      lists.done.clear();
      _freshAll();
    }
  }

  Future<void> _compare({required bool all}) async {
    final l = mine;
    // Before Recents is opened: that moves a count, and is news by itself.
    final knew = {
      for (final p in Part.values)
        if (lists.knows(m.person!, p)) p,
    };
    bool must(Part p) => all || knew.contains(p);

    /// The newest page by itself; and after a pull down, by scrolling, all.
    Future<void> whole<T>(
      String what,
      Iterable<T>? newest,
      Loaded<T> Function() loaded,
      List<Json> Function() there,
      String Function(T) shown,
      String Function(Json) of,
    ) async {
      final page = there().take(lists.pageSize).map(of).toList();
      _same(all, what, newest?.map(shown).toList(), page);
      _same(
        all,
        what,
        loaded().items.take(page.length).map(shown).toList(),
        page,
      );
      if (!all) return;
      final f = find.byType(RefreshIndicator).hitTestable();
      if (f.evaluate().isNotEmpty) {
        unawaited(t.state<RefreshIndicatorState>(f.last).show());
        _held = null;
        await settle();
      }
      await _toTheEnd(loaded);
      _same(
        all,
        '$what, to the end',
        loaded().items.map(shown).toList(),
        there().map(of).toList(),
      );
    }

    void same(String what, Object? shown, Object? there) =>
        _same(all, what, shown, there);

    for (var i = 0; i < 5 && !_atTabs; i++) {
      unawaited(t.binding.handlePopRoute());
      await settle();
    }
    if (!_atTabs) _broken('no way back to the tabs from $path');
    final c = m.c;
    void badges() {
      final s = c.read(shellStatusProvider);
      if (must(Part.recents)) {
        same('the badge of Recents', s.recentsBadge, l.badges['recents']);
      }
      if (must(Part.messages)) {
        same('the badge of Messages', s.messagesBadge, l.badges['messages']);
      }
    }

    badges();
    await _goTo(AppTab.keypad);
    await settle();
    await _goTo(AppTab.recents);
    if (c.read(pickedRecentProvider) != null) {
      c.read(pickedRecentProvider.notifier).pick(null);
    }
    await _loaded();
    if (must(Part.recents)) {
      for (final f in RecentsFilter.values) {
        c.read(recentsFilterProvider.notifier).set(f);
        await _loaded();
        if (f != RecentsFilter.voicemail) {
          await whole(
            'Recents, ${f.name}',
            c.read(historyProvider(f)).value?.items,
            () => c.read(loadedCallsProvider(f)),
            () => _calls(l, f),
            (h) => h.id,
            (h) => '${h['id']}',
          );
          continue;
        }
        final boxes = c.read(voicemailBoxesProvider).value ?? const [];
        for (final b in [null, ...boxes.map((b) => b.id)]) {
          c.read(voicemailBoxProvider.notifier).set(b);
          await _loaded();
          await whole(
            'Voicemail',
            c.read(voicemailMessagesProvider(b)).value,
            () => c.read(loadedVoicemailProvider(b)),
            () => l.messages(b),
            (v) => '${v.id} ${v.heard}',
            (v) => '${v['id']} ${v['heard']}',
          );
        }
        same(
          'the boxes',
          c.read(voicemailBoxesProvider).value?.map((b) => b.newCount).toList(),
          [
            for (final b in boxes)
              l.fresh.where((v) => v['boxId'] == b.id).length,
          ],
        );
      }
      final counts = c.read(historyProvider(RecentsFilter.all)).value?.counts;
      same('the voicemail count', counts?.voicemail, l.fresh.length);
    }
    // Voicemail and Mine only don't list them.
    c.read(recentsFilterProvider.notifier).set(RecentsFilter.all);
    await _loaded();
    if (l.unseen.isNotEmpty) {
      _broken('Recents showed its missed calls and they still count');
    }
    await _goTo(AppTab.messages);
    await _loaded();
    if (must(Part.messages)) {
      for (final x in [
        null,
        ...?c.read(smsLinesProvider).value?.map((x) => x.id),
      ]) {
        c.read(messagesLineProvider.notifier).set(x);
        await _loaded();
        await whole(
          'Messages',
          c.read(threadsProvider(x)).value?.items,
          () => c.read(loadedThreadsProvider(x)),
          () => l.conversations(x),
          (x) => '${x.id} ${x.unread} ${x.lastText.split(' ~').first}',
          (x) => '${x['id']} ${x['unread']} ${x['lastText']}',
        );
      }
      final id = '${pick(l.threads)['id']}';
      unawaited(c.read(routerProvider).push('/thread/$id'));
      await _loaded();
      await whole(
        'a conversation',
        c.read(threadMessagesProvider(id)).value?.reversed,
        () => c.read(loadedTextsProvider(id)),
        () => [...l.texts[id]!.reversed],
        (x) => x.id,
        (x) => '${x['id']}',
      );
      unawaited(t.binding.handlePopRoute());
      await settle();
    }
    badges();
  }

  bool get _atTabs =>
      tab != null &&
      find
          .descendant(
            of: find.byWidgetPredicate((w) => w is VpTabBar || w is VpNavRail),
            matching: find.text(AppTab.keypad.label),
          )
          .hitTestable()
          .evaluate()
          .isNotEmpty;

  /// What is on the screen has come, by a pull down where it says so.
  Future<void> _loaded() async {
    await settle();
    if (_empty == null) return;
    check();
    final f = find.byType(RefreshIndicator).hitTestable();
    if (f.evaluate().isEmpty) return;
    unawaited(t.state<RefreshIndicatorState>(f.last).show());
    await settle();
    await settle();
  }
}
