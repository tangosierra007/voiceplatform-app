import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/auth.dart';
import '../../calls/call_actions.dart';
import '../../calls/directory.dart';
import '../../calls/numbers.dart';
import '../../emergency/emergency.dart';
import '../../features/recents/recents_format.dart';
import '../../net/api.dart';
import '../../shell/edge_swipe_back.dart';
import '../../shell/layout.dart';
import '../../shell/list_detail.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_preference.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_fit_column.dart';
import '../../widgets/vp_icons.dart';
import '../../widgets/vp_list.dart';
import '../../widgets/vp_wide.dart';
import '../calls/transfer_screen.dart' show PresenceAvatar;
import 'colleague_detail.dart';

enum ContactsTab { colleagues, teams, phone }

final contactsTabProvider = NotifierProvider<ContactsTabNotifier, ContactsTab>(
  ContactsTabNotifier.new,
);

class ContactsTabNotifier extends Notifier<ContactsTab> {
  @override
  ContactsTab build() => ContactsTab.colleagues;
  void set(ContactsTab t) => state = t;
}

/// Each Contacts tab's place in its list, kept (in memory, for this run of
/// the app) across fold, unfold and rotation, a contact's page and back,
/// and a call: the screen's lists are rebuilt each time.
final contactsListPlacesProvider = Provider<Map<ContactsTab, double>>(
  (ref) => {},
);

/// The teams opened on Teams (by id), kept like the list's place: a
/// member's page and back finds them still open.
final contactsOpenTeamsProvider =
    NotifierProvider<OpenTeamsNotifier, Set<String>>(OpenTeamsNotifier.new);

class OpenTeamsNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void toggle(String id) =>
      state = state.contains(id) ? ({...state}..remove(id)) : {...state, id};
}

/// Whether READ_CONTACTS has been asked for. Asked once, the first time the
/// Phone contacts tab opens; never from anywhere else.
const contactsAskedKey = 'contacts.permission_asked';

/// The Phone contacts tab's view of the permission. [limited] is iPhone only:
/// the person picked which contacts the app sees.
enum PhoneAccess {
  unknown,
  granted,
  limited,
  refused;

  bool get canRead => this == granted || this == limited;
}

final phoneAccessProvider = NotifierProvider<PhoneAccessNotifier, PhoneAccess>(
  PhoneAccessNotifier.new,
);

class PhoneAccessNotifier extends Notifier<PhoneAccess> {
  @override
  PhoneAccess build() => PhoneAccess.unknown;

  Future<PhoneAccess> _allowed() async =>
      await ref.read(phoneContactsSourceProvider).isLimited()
      ? PhoneAccess.limited
      : PhoneAccess.granted;

  /// On opening the Phone contacts tab: granted already, or ask the first
  /// time only. Refusing leaves everything else working.
  Future<void> onTabOpened() async {
    final source = ref.read(phoneContactsSourceProvider);
    if (await source.isGranted()) {
      state = await _allowed();
      ref.invalidate(phoneContactsProvider);
      return;
    }
    final prefs = ref.read(sharedPreferencesProvider);
    if (prefs.getBool(contactsAskedKey) ?? false) {
      state = PhoneAccess.refused;
      return;
    }
    await prefs.setBool(contactsAskedKey, true);
    final ok = await source.request();
    state = ok ? await _allowed() : PhoneAccess.refused;
    if (ok) ref.invalidate(phoneContactsProvider);
  }

  /// Back in the foreground (B988): Contacts allowed in Settings while away
  /// shows the list straight away. Only a refusal is rechecked, and never
  /// with a dialog; still refused keeps "aren't shown". Limited access is
  /// rechecked too: the note goes once everything is allowed (the shell reads
  /// the list again on each resume, so a changed selection shows).
  Future<void> recheck() async {
    if (state == PhoneAccess.limited) {
      final source = ref.read(phoneContactsSourceProvider);
      final now = await source.isGranted()
          ? await _allowed()
          : PhoneAccess.refused;
      if (ref.mounted && state == PhoneAccess.limited) state = now;
      return;
    }
    if (state != PhoneAccess.refused) return;
    final granted = await ref.read(phoneContactsSourceProvider).isGranted();
    if (!ref.mounted || !granted || state != PhoneAccess.refused) return;
    final now = await _allowed();
    if (!ref.mounted) return;
    state = now;
    ref.invalidate(phoneContactsProvider);
  }
}

/// AppContacts: Colleagues (live presence), Teams, and the phone's own
/// contacts with the shared phonebook's entries marked "In the apps".
class ContactsScreen extends ConsumerStatefulWidget {
  const ContactsScreen({super.key});

  /// The tab's list (Colleagues, Teams or Phone contacts), in either layout.
  static const listKey = ValueKey('contacts.list');

  @override
  ConsumerState<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends ConsumerState<ContactsScreen> {
  final _query = TextEditingController();
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    if (ref.read(contactsTabProvider) == ContactsTab.phone) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => ref.read(phoneAccessProvider.notifier).onTabOpened(),
      );
    }
    // Back from Settings with Contacts allowed: the list shows (B988).
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (!mounted) return;
        unawaited(ref.read(phoneAccessProvider.notifier).recheck());
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _query.dispose();
    _list?.dispose();
    super.dispose();
  }

  void _select(ContactsTab t) {
    ref.read(contactsTabProvider.notifier).set(t);
    if (t == ContactsTab.phone) {
      unawaited(ref.read(phoneAccessProvider.notifier).onTabOpened());
    }
  }

  Widget _search(BuildContext context, String? tenant) {
    final c = context.vp;
    return TextField(
      controller: _query,
      onChanged: (_) => setState(() {}),
      style: VpType.body.copyWith(color: c.text),
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        isDense: true,
        hintText: 'Search ${tenant ?? 'contacts'}',
        hintStyle: VpType.body.copyWith(color: c.textMuted),
        prefixIcon: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: VpSvgIcon(VpIcon.search, size: 18, colour: c.textMuted),
        ),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 38,
          minHeight: 36,
        ),
        filled: true,
        fillColor: c.surface,
        constraints: const BoxConstraints(minHeight: 48),
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(VpRadius.md),
          borderSide: BorderSide(color: c.borderStrong),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(VpRadius.md),
          borderSide: BorderSide(color: c.focus, width: 2),
        ),
        semanticCounterText: 'Search contacts',
      ),
    );
  }

  Widget _tabs(ContactsTab tab) => VpSeg<ContactsTab>(
    label: 'Show',
    options: const [
      (ContactsTab.colleagues, 'Colleagues'),
      (ContactsTab.teams, 'Teams'),
      (ContactsTab.phone, 'Phone contacts'),
    ],
    value: tab,
    onChanged: _select,
  );

  /// The phone's contacts, when the person allowed them.
  List<PhoneContact> _phoneContacts() => ref.watch(phoneAccessProvider).canRead
      ? ref.watch(phoneContactsProvider).value ?? const <PhoneContact>[]
      : const <PhoneContact>[];

  /// Each tab has its own pick (TJ, 3 Nov): Colleagues a colleague, Teams a
  /// team's member, Phone contacts a phone contact or a shared phonebook
  /// entry. Switching tabs keeps each one.
  NotifierProvider<PickedNotifier, String?> _pickOf(ContactsTab tab) =>
      switch (tab) {
        ContactsTab.colleagues => pickedColleagueProvider,
        ContactsTab.teams => pickedTeamMemberProvider,
        ContactsTab.phone => pickedPhoneContactProvider,
      };

  void _pick(ContactsTab tab, String? id) =>
      ref.read(_pickOf(tab).notifier).pick(id);

  /// What [tab] has picked, if it's still there.
  _Shown _picked(ContactsTab tab) {
    final id = ref.watch(_pickOf(tab));
    if (id == null) return const _Shown();
    if (tab == ContactsTab.phone) {
      final shared = ref.watch(sharedContactsProvider).value ?? const [];
      return _Shown(
        phone: _phoneContacts().where((p) => phonePickKey(p) == id).firstOrNull,
        shared: shared.where((s) => sharedPickKey(s) == id).firstOrNull,
      );
    }
    return _Shown(
      colleague: (ref.watch(colleaguesProvider).value ?? const <Colleague>[])
          .where((x) => x.userId == id)
          .firstOrNull,
    );
  }

  /// Each tab's place in its list ([contactsListPlacesProvider]): the lists
  /// are new each time, so each new one starts where that tab's last one
  /// was.
  Map<ContactsTab, double> get _offsets => ref.read(contactsListPlacesProvider);
  ScrollController? _list;
  (ContactsTab, bool)? _listFor;

  ScrollController _listController(ContactsTab tab, {required bool wide}) {
    if (_list == null || _listFor != (tab, wide)) {
      _dropList();
      final next = ScrollController(initialScrollOffset: _offsets[tab] ?? 0);
      next.addListener(() {
        if (next.hasClients) _offsets[tab] = next.offset;
      });
      _list = next;
      _listFor = (tab, wide);
    }
    return _list!;
  }

  /// The list has gone (a contact's page shows): the next one gets a new
  /// controller, from the place kept.
  void _dropList() {
    final old = _list;
    _list = null;
    _listFor = null;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  Widget _tabList(
    ContactsTab tab,
    String q, {
    required bool wide,
    _Shown shown = const _Shown(),
  }) {
    final controller = _listController(tab, wide: wide);
    void pick(String id) => _pick(tab, id);
    return switch (tab) {
      ContactsTab.colleagues => _Colleagues(
        query: q,
        controller: controller,
        shownId: shown.colleague?.userId,
        onPick: pick,
      ),
      ContactsTab.teams => _Teams(
        query: q,
        controller: controller,
        shownId: shown.colleague?.userId,
        onPick: pick,
      ),
      ContactsTab.phone => _PhoneContacts(
        query: q,
        controller: controller,
        shownKey: shown.phone != null
            ? phonePickKey(shown.phone!)
            : shown.shared != null
            ? sharedPickKey(shown.shared!)
            : null,
        onPick: pick,
      ),
    };
  }

  /// The detail for what's shown: beside the list ([wide]), or its page.
  Widget? _detail(_Shown shown, {required bool wide, VoidCallback? onBack}) {
    final phone = shown.phone;
    final shared = shown.shared;
    final col = shown.colleague;
    if (phone != null) {
      return PhoneContactDetail(
        key: ValueKey(phonePickKey(phone)),
        contact: phone,
        wide: wide,
        onBack: onBack,
      );
    }
    if (shared != null) {
      return SharedContactDetail(
        key: ValueKey(sharedPickKey(shared)),
        contact: shared,
        wide: wide,
        onBack: onBack,
      );
    }
    if (col != null) {
      return ColleagueDetail(
        key: ValueKey(col.userId),
        colleague: col,
        wide: wide,
        onBack: onBack,
      );
    }
    return null;
  }

  /// FoldContacts: the list (280 to 360 dp) and, beside it, what this tab
  /// has picked (TJ, 3 Nov). Until then Colleagues shows the first
  /// colleague other than you (FoldContacts), and Teams and Phone contacts
  /// say how to pick one.
  Widget _wide(BuildContext context, ContactsTab tab, String q, _Shown shown) {
    final me = ref.watch(meProvider).value;
    if (shown.isEmpty && tab == ContactsTab.colleagues) {
      shown = _Shown(
        colleague: (ref.watch(colleaguesProvider).value ?? const <Colleague>[])
            .where((x) => x.extensionValue != me?.extensionValue)
            .firstOrNull,
      );
    }
    return SafeArea(
      bottom: false,
      child: ListDetailLayout(
        list: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            WideListHeader(
              title: 'Contacts',
              children: [_search(context, me?.tenantName), _tabs(tab)],
            ),
            Expanded(child: _tabList(tab, q, wide: true, shown: shown)),
          ],
        ),
        detail:
            _detail(shown, wide: true) ??
            switch (tab) {
              ContactsTab.colleagues => const SizedBox.shrink(),
              ContactsTab.teams => const _PaneEmpty(
                'Open a team and pick someone to see them here.',
              ),
              ContactsTab.phone => const _PaneEmpty(
                'Pick a contact to see their numbers here.',
              ),
            },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tab = ref.watch(contactsTabProvider);
    final me = ref.watch(meProvider).value;
    final q = _query.text.trim();
    final shown = _picked(tab);
    if (isListDetailLayout(context)) return _wide(context, tab, q, shown);
    void back() => _pick(tab, null);
    final page = _detail(shown, wide: false, onBack: back);
    if (page != null) {
      // The contact's own page on the phone (TJ, 3 Nov): the same detail,
      // full screen; folding with one picked lands here. Back returns to
      // the list where it was: once the list has gone, its controller goes
      // too, and the next list starts from the place kept.
      if (_list != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _list != null && !_list!.hasClients) _dropList();
        });
      }
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) back();
        },
        child: EdgeSwipeBack(
          onBack: back,
          behind: (context) => _phoneList(context, tab, q, me?.tenantName),
          child: SafeArea(bottom: false, child: page),
        ),
      );
    }
    return _phoneList(context, tab, q, me?.tenantName);
  }

  /// The phone's list, full width under the title.
  Widget _phoneList(
    BuildContext context,
    ContactsTab tab,
    String q,
    String? tenant,
  ) => SafeArea(
    bottom: false,
    child: VpFitPage.list(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // As tall as Recents' and Messages' title rows, so the title
              // doesn't jump between tabs.
              const VpPageTitle('Contacts', trailing: SizedBox(height: 48)),
              const SizedBox(height: 12),
              _search(context, tenant),
              const SizedBox(height: 12),
              _tabs(tab),
            ],
          ),
        ),
        VpFit.list(child: _tabList(tab, q, wide: false)),
      ],
    ),
  );
}

/// What a tab has picked: a colleague (Colleagues, Teams), or a phone
/// contact or shared phonebook entry (Phone contacts).
class _Shown {
  const _Shown({this.colleague, this.phone, this.shared});
  final Colleague? colleague;
  final PhoneContact? phone;
  final SharedContact? shared;

  bool get isEmpty => colleague == null && phone == null && shared == null;
}

/// The pane with nothing picked on Teams or Phone contacts.
class _PaneEmpty extends StatelessWidget {
  const _PaneEmpty(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(28, 48, 28, 22),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: vpMuted(context, size: 14, line: 20),
      ),
    ),
  );
}

bool _matches(String q, List<String?> fields) {
  if (q.isEmpty) return true;
  final lower = q.toLowerCase();
  final digits = nationalDigits(q);
  for (final f in fields) {
    if (f == null) continue;
    if (f.toLowerCase().contains(lower)) return true;
    if (digits.length >= 2 && nationalDigits(f).contains(digits)) return true;
  }
  return false;
}

/// Free now: available, or available on mobile.
bool _isFree(Presence p) => presenceLook(p) == PresenceLook.free;

class _Colleagues extends ConsumerWidget {
  const _Colleagues({
    required this.query,
    required this.controller,
    this.shownId,
    this.onPick,
  });
  final String query;
  final ScrollController controller;

  /// Beside the detail, the colleague shown; a tap shows another there, or
  /// on the phone opens their page.
  final String? shownId;
  final ValueChanged<String>? onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dir = ref.watch(colleagueDirectoryProvider);
    final presence = ref.watch(presenceProvider);
    final list = dir.value?.items ?? const <Colleague>[];
    // Desks (spec 31, G14): extensions with no signed-in person. The
    // platform leaves out the ones an admin switched out of the apps.
    final desks = dir.value?.desks ?? const <Desk>[];
    final total = dir.value?.total ?? list.length;
    // The free count comes from the same place as each row's status (live
    // presence, else the directory's own), counted over the colleagues, so
    // the band and the rows agree (FU56). Live presence holds every
    // extension of the tenant, the user's own and the desks included, which
    // the colleague list leaves out: counting all of it counted the user as
    // a free colleague. Desks have their own count. Your own extension is
    // left out here too, should a colleague list ever hold it, as the
    // Keypad's free list does (Fold pass, 15 Nov).
    final me = ref.watch(meProvider).value?.extensionValue;
    final free = list.isEmpty
        ? (dir.value?.freeNow ?? 0)
        : list
              .where(
                (col) =>
                    col.extensionValue != me &&
                    _isFree(
                      (presence[col.extensionValue] ?? col.presence).presence,
                    ),
              )
              .length;
    final desksFree = presence.isEmpty
        ? (dir.value?.desksFree ?? 0)
        : desks
              .where(
                (d) => _isFree(
                  (presence[d.extensionValue] ?? d.presence).presence,
                ),
              )
              .length;
    final shownDesks = [
      for (final d in desks)
        if (_matches(query, [d.name, d.extensionValue, d.team])) d,
    ];
    final shown = [
      for (final col in list)
        if (_matches(query, [
          col.name,
          col.extensionValue,
          col.team,
          col.role,
          col.mobile,
        ]))
          col,
    ];
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(colleagueDirectoryProvider);
        try {
          await ref.read(colleagueDirectoryProvider.future);
        } catch (_) {}
      },
      child: ListView(
        key: ContactsScreen.listKey,
        controller: controller,
        padding: EdgeInsets.zero,
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          if (dir.hasValue)
            VpBand(
              '$total ${total == 1 ? 'colleague' : 'colleagues'} · '
              '$free free now',
            ),
          if (dir.hasError && !dir.hasValue)
            const VpEmpty("Colleagues didn't load. Pull down to try again.")
          else if (dir.hasValue && shown.isEmpty && shownDesks.isEmpty)
            VpEmpty(query.isEmpty ? 'No colleagues yet.' : 'No one matches.'),
          for (final col in shown)
            ColleagueRow(
              colleague: col,
              presence: presence[col.extensionValue] ?? col.presence,
              selected: col.userId == shownId,
              onTap: onPick == null ? null : () => onPick!(col.userId),
            ),
          if (shownDesks.isNotEmpty)
            VpBand(
              '${desks.length} ${desks.length == 1 ? 'desk' : 'desks'} · '
              '$desksFree free now',
            ),
          for (final d in shownDesks)
            DeskRow(
              desk: d,
              presence: presence[d.extensionValue] ?? d.presence,
            ),
        ],
      ),
    );
  }
}

/// One colleague: avatar with the presence dot, name, then role, extension,
/// status and, on a call, how long.
class ColleagueRow extends ConsumerWidget {
  const ColleagueRow({
    super.key,
    required this.colleague,
    required this.presence,
    this.selected = false,
    this.onTap,
  });
  final Colleague colleague;
  final PresenceEntry presence;

  /// Beside the detail (FoldContacts): the one shown, on the brand tint.
  final bool selected;

  /// A tap shows the colleague: beside the list when it splits, else their
  /// own page (TJ, 3 Nov). The call button calls their extension.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final col = colleague;
    return VpRow(
      onTap: onTap,
      background: selected ? context.vp.brandTint : null,
      children: [
        ExcludeSemantics(
          child: PresenceAvatar(name: col.name, presence: presence.presence),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _PresenceLine(
            name: col.name,
            role: col.role,
            extension: col.extensionValue,
            presence: presence,
          ),
        ),
        const SizedBox(width: 8),
        VpRoundIconButton(
          icon: VpIcon.phone,
          label: 'Call ${col.name}',
          onPressed: () => dialNumber(context, ref, col.extensionValue),
        ),
      ],
    );
  }
}

/// A desk (spec 31, G14): an extension with no signed-in person, such as a
/// front desk or a shared phone. Name, extension and status, and a call
/// button; no page of its own.
class DeskRow extends ConsumerWidget {
  const DeskRow({super.key, required this.desk, required this.presence});
  final Desk desk;
  final PresenceEntry presence;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return VpRow(
      children: [
        ExcludeSemantics(
          child: PresenceAvatar(name: desk.name, presence: presence.presence),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _PresenceLine(
            name: desk.name,
            extension: desk.extensionValue,
            presence: presence,
          ),
        ),
        const SizedBox(width: 8),
        VpRoundIconButton(
          icon: VpIcon.phone,
          label: 'Call ${desk.name}',
          onPressed: () => dialNumber(context, ref, desk.extensionValue),
        ),
      ],
    );
  }
}

/// The subtitle ticks once a second while the colleague or desk is on a
/// call.
class _PresenceLine extends ConsumerStatefulWidget {
  const _PresenceLine({
    required this.name,
    required this.extension,
    required this.presence,
    this.role,
  });
  final String name;
  final String? role;
  final String extension;
  final PresenceEntry presence;

  @override
  ConsumerState<_PresenceLine> createState() => _PresenceLineState();
}

class _PresenceLineState extends ConsumerState<_PresenceLine> {
  Timer? _tick;

  bool get _onCall =>
      widget.presence.presence == Presence.onCall &&
      widget.presence.since != null;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_PresenceLine old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (_onCall && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!_onCall) {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.presence;
    final now = ref.watch(clockProvider)();
    final status = switch (p.presence) {
      Presence.onCall when p.since != null =>
        'On a call · ${minutesSeconds(now.difference(p.since!).inSeconds)}',
      Presence.dnd when p.dndUntil != null =>
        'Do not disturb until ${clockTime(p.dndUntil!.toLocal())}',
      _ => presenceText(p.presence),
    };
    final sub = [
      widget.role,
      widget.extension,
      status,
    ].whereType<String>().join(' · ');
    return Semantics(
      label: '${widget.name}, $sub',
      excludeSemantics: true,
      child: VpRowText(title: widget.name, subtitle: sub),
    );
  }
}

class _Teams extends ConsumerStatefulWidget {
  const _Teams({
    required this.query,
    required this.controller,
    this.shownId,
    this.onPick,
  });
  final String query;
  final ScrollController controller;
  final String? shownId;
  final ValueChanged<String>? onPick;

  @override
  ConsumerState<_Teams> createState() => _TeamsState();
}

class _TeamsState extends ConsumerState<_Teams> {
  @override
  Widget build(BuildContext context) {
    final open = ref.watch(contactsOpenTeamsProvider);
    final teams = ref.watch(teamsProvider);
    final colleagues = {
      for (final c
          in ref.watch(colleaguesProvider).value ?? const <Colleague>[])
        c.userId: c,
    };
    final presence = ref.watch(presenceProvider);
    final list = teams.value ?? const <Team>[];
    final shown = [
      for (final t in list)
        if (_matches(widget.query, [t.name, t.number])) t,
    ];
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(teamsProvider);
        try {
          await ref.read(teamsProvider.future);
        } catch (_) {}
      },
      child: ListView(
        key: ContactsScreen.listKey,
        controller: widget.controller,
        padding: EdgeInsets.zero,
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          if (teams.hasValue)
            VpBand('${list.length} ${list.length == 1 ? 'team' : 'teams'}'),
          if (teams.hasError && !teams.hasValue)
            const VpEmpty("Teams didn't load. Pull down to try again.")
          else if (teams.hasValue && shown.isEmpty)
            VpEmpty(
              widget.query.isEmpty ? 'No teams yet.' : 'No team matches.',
            ),
          for (final t in shown) ...[
            _teamRow(context, t, colleagues, presence),
            if (open.contains(t.id))
              for (final id in t.members)
                if (colleagues[id] case final col?)
                  Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: ColleagueRow(
                      colleague: col,
                      presence: presence[col.extensionValue] ?? col.presence,
                      selected: col.userId == widget.shownId,
                      onTap: widget.onPick == null
                          ? null
                          : () => widget.onPick!(col.userId),
                    ),
                  ),
          ],
        ],
      ),
    );
  }

  Widget _teamRow(
    BuildContext context,
    Team t,
    Map<String, Colleague> colleagues,
    Map<String, PresenceEntry> presence,
  ) {
    final c = context.vp;
    // Live: members free now, from presence; the server's count until then.
    final members = [for (final id in t.members) ?colleagues[id]];
    final free = members.isEmpty
        ? t.freeCount
        : members
              .where(
                (m) => _isFree(
                  (presence[m.extensionValue] ?? m.presence).presence,
                ),
              )
              .length;
    final number = t.number;
    final sub = [
      '${t.memberCount} ${t.memberCount == 1 ? 'person' : 'people'}',
      '$free free now',
      if (number != null) formatAuNumber(number),
    ].join(' · ');
    final open = ref.watch(contactsOpenTeamsProvider).contains(t.id);
    void toggle() => ref.read(contactsOpenTeamsProvider.notifier).toggle(t.id);
    return VpRow(
      onTap: toggle,
      semanticLabel: '${t.name}, $sub, ${open ? 'hide' : 'show'} members',
      children: [
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.surfaceRaised,
            shape: BoxShape.circle,
          ),
          child: ExcludeSemantics(
            child: Text(
              initialsOf(t.name),
              textScaler: TextScaler.noScaling,
              style: VpType.body.copyWith(
                fontSize: 14,
                height: 1,
                fontWeight: FontWeight.w800,
                fontVariations: const [FontVariation('wght', 800)],
                color: c.text,
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: ExcludeSemantics(
            child: VpRowText(title: t.name, subtitle: sub),
          ),
        ),
        if (number != null) ...[
          const SizedBox(width: 8),
          VpRoundIconButton(
            icon: VpIcon.phone,
            label: 'Call ${t.name}',
            onPressed: () => dialNumber(context, ref, number),
          ),
        ],
      ],
    );
  }
}

class _PhoneContacts extends ConsumerWidget {
  const _PhoneContacts({
    required this.query,
    required this.controller,
    this.shownKey,
    this.onPick,
  });
  final String query;
  final ScrollController controller;

  /// The contact shown beside the list ([phonePickKey], [sharedPickKey]);
  /// a tap shows one there, or on the phone opens its page. A shared
  /// phonebook entry has a row per number: any of them picks the entry.
  final String? shownKey;
  final ValueChanged<String>? onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(phoneAccessProvider);
    final shared = ref.watch(sharedContactsProvider).value ?? const [];
    final phone = access.canRead
        ? ref.watch(phoneContactsProvider).value ?? const <PhoneContact>[]
        : const <PhoneContact>[];
    final sharedShown = [
      for (final s in shared)
        if (_matches(query, [
          s.name,
          s.company,
          for (final n in s.numbers) n.number,
        ]))
          s,
    ];
    final phoneShown = [
      for (final p in phone)
        if (_matches(query, [p.name, ...p.numbers])) p,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return ListView(
      key: ContactsScreen.listKey,
      controller: controller,
      padding: EdgeInsets.zero,
      children: [
        if (sharedShown.isNotEmpty) ...[
          const VpBand('Shared phonebook'),
          for (final s in sharedShown)
            for (final n in s.numbers)
              _NumberRow(
                name: s.name,
                detail: [
                  s.company,
                  formatAuNumber(n.number),
                ].whereType<String>().where((d) => d != s.name).join(' · '),
                number: n.number,
                inTheApps: true,
                selected: sharedPickKey(s) == shownKey,
                onTap: onPick == null ? null : () => onPick!(sharedPickKey(s)),
              ),
        ],
        const VpBand('On this phone'),
        if (access == PhoneAccess.limited) const _LimitedAccess(),
        switch (access) {
          PhoneAccess.unknown => const SizedBox(height: 48),
          PhoneAccess.refused => const _NoAccess(),
          // The note above says why.
          PhoneAccess.limited when phone.isEmpty => const SizedBox.shrink(),
          _ when phoneShown.isEmpty => VpEmpty(
            query.isEmpty ? 'No contacts on this phone.' : 'No one matches.',
          ),
          _ => Column(
            children: [
              for (final p in phoneShown)
                _NumberRow(
                  name: p.name,
                  detail: formatAuNumber(p.numbers.first),
                  number: p.numbers.first,
                  selected: phonePickKey(p) == shownKey,
                  onTap: onPick == null ? null : () => onPick!(phonePickKey(p)),
                ),
            ],
          ),
        },
      ],
    );
  }
}

/// iPhone, limited access: the list is only what the person picked, and the
/// app's page in Settings (Contacts) is where they change it.
class _LimitedAccess extends ConsumerWidget {
  const _LimitedAccess();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Only the contacts you picked are shown. To change them, open '
          'Settings, then Contacts.',
          style: vpMuted(context, size: 14, line: 20),
        ),
        const SizedBox(height: 4),
        VpLink(
          'Open Settings',
          onTap: () => ref.read(micPermissionProvider).openSettings(),
        ),
      ],
    ),
  );
}

class _NoAccess extends ConsumerWidget {
  const _NoAccess();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "Your phone's contacts aren't shown. Allow Contacts in Settings to "
          'see them here. They stay on this phone and are never uploaded.',
          style: vpMuted(context, size: 14, line: 20),
        ),
        const SizedBox(height: 4),
        VpLink(
          'Open Settings',
          onTap: () => ref.read(micPermissionProvider).openSettings(),
        ),
      ],
    ),
  );
}

class _NumberRow extends ConsumerWidget {
  const _NumberRow({
    required this.name,
    required this.detail,
    required this.number,
    this.inTheApps = false,
    this.selected = false,
    this.onTap,
  });
  final String name;
  final String detail;
  final String number;
  final bool inTheApps;

  /// Beside the detail: the one shown, on the brand tint.
  final bool selected;

  /// Shows the contact (beside the list, or its own page).
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    // Large text: the tag goes under the name rather than squeeze it.
    final tagBelow =
        inTheApps && MediaQuery.textScalerOf(context).scale(10) > 13;
    return VpRow(
      onTap: onTap,
      background: selected ? c.brandTint : null,
      children: [
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.surfaceRaised,
            shape: BoxShape.circle,
          ),
          child: ExcludeSemantics(
            child: Text(
              initialsOf(name),
              textScaler: TextScaler.noScaling,
              style: VpType.body.copyWith(
                fontSize: 14,
                height: 1,
                fontWeight: FontWeight.w800,
                fontVariations: const [FontVariation('wght', 800)],
                color: c.text,
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Semantics(
            label: '$name, $detail${inTheApps ? ', in the apps' : ''}',
            excludeSemantics: true,
            child: tagBelow
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      VpRowText(title: name, subtitle: detail),
                      const SizedBox(height: 4),
                      _Tag('In the apps'),
                    ],
                  )
                : VpRowText(title: name, subtitle: detail),
          ),
        ),
        if (inTheApps && !tagBelow) ...[
          const SizedBox(width: 8),
          ExcludeSemantics(child: _Tag('In the apps')),
        ],
        const SizedBox(width: 8),
        VpRoundIconButton(
          icon: VpIcon.phone,
          label: 'Call $name',
          onPressed: () => dialNumber(context, ref, number),
        ),
      ],
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: c.border),
      ),
      child: Text(
        text,
        style: VpType.caption.copyWith(
          fontSize: 11,
          color: c.textMuted,
          fontWeight: FontWeight.w700,
          fontVariations: const [FontVariation('wght', 700)],
        ),
      ),
    );
  }
}
