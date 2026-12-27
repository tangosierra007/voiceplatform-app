import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../auth/auth.dart';
import '../../calls/numbers.dart';
import '../../features/me/me_data.dart';
import '../../features/recents/media_player.dart';
import '../../features/recents/recents_format.dart';
import '../../net/api.dart';
import '../../platform/phone.dart' show phoneLauncherProvider;
import '../../theme/app_theme.dart';
import '../../widgets/leaving_stops_player.dart';
import '../../widgets/privacy_link.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_icons.dart';
import '../../widgets/vp_list.dart';
import '../../widgets/vp_long_list.dart';

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));

/// A page under Me: back, title, then [children], scrolling.
class _MePage extends StatelessWidget {
  const _MePage({required this.title, required this.children, this.rows});
  final String title;
  final List<Widget> children;

  /// In place of the plain list, one that grows: [children] are its header.
  final VpLongList Function(List<Widget> header, EdgeInsets padding)? rows;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    const padding = EdgeInsets.only(bottom: 24);
    final all = [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 20, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Semantics(
            button: true,
            label: 'Back',
            excludeSemantics: true,
            onTap: () => context.pop(),
            child: InkWell(
              onTap: () => context.pop(),
              child: SizedBox(
                width: 48,
                height: 48,
                child: Center(
                  child: VpSvgIcon(VpIcon.back, size: 22, colour: c.text),
                ),
              ),
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: VpPageTitle(title),
      ),
      ...children,
    ];
    return Material(
      color: c.canvas,
      child: SafeArea(
        bottom: false,
        child:
            rows?.call(all, padding) ??
            ListView(padding: padding, children: all),
      ),
    );
  }
}

/// "When I don't answer": how long the desk phone and app ring, then a
/// mobile, then voicemail; or forward everything.
class CallSettingsScreen extends ConsumerStatefulWidget {
  const CallSettingsScreen({super.key});

  @override
  ConsumerState<CallSettingsScreen> createState() => _CallSettingsState();
}

class _CallSettingsState extends ConsumerState<CallSettingsScreen> {
  int? _ring;
  final _mobile = TextEditingController();
  int? _mobileSeconds;
  bool? _confirm;
  final _forward = TextEditingController();
  bool _seeded = false;
  bool _saving = false;

  /// The server's words for a refused number (422), shown by the field it
  /// was about. The body doesn't say which field: so under the one filled
  /// in, or with both filled in, once below the forward field, above Save;
  /// always a live region, read out as soon as Save fails.
  String? _refused;
  _Refused? _refusedAt;

  @override
  void dispose() {
    _mobile.dispose();
    _forward.dispose();
    super.dispose();
  }

  void _seed(CallSettings s) {
    if (_seeded) return;
    _seeded = true;
    _ring = s.ringSeconds;
    _mobile.text = s.followMeTo == null ? '' : formatAuNumber(s.followMeTo!);
    _mobileSeconds = s.followMeSeconds ?? 20;
    _confirm = s.followMeConfirm ?? true;
    _forward.text = s.forwardAlwaysTo == null
        ? ''
        : formatAuNumber(s.forwardAlwaysTo!);
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _refused = null;
      _refusedAt = null;
    });
    try {
      await ref.read(callSettingsSaveProvider)(
        ringSeconds: _ring ?? 15,
        followMeTo: _mobile.text,
        followMeSeconds: _mobileSeconds,
        followMeConfirm: _confirm,
        forwardAlwaysTo: _forward.text,
      );
      ref.invalidate(callSettingsProvider);
      if (mounted) context.pop();
    } on CallSettingsRefused catch (e) {
      // Refused (decision 187's own numbers, a barred or invalid number):
      // the typed numbers stay, and nothing is sent again until Save.
      if (!mounted) return;
      final mobile = _mobile.text.trim().isNotEmpty;
      final forward = _forward.text.trim().isNotEmpty;
      setState(() {
        _refused = e.message;
        _refusedAt = mobile && forward
            ? _Refused.both
            : mobile
            ? _Refused.mobile
            : _Refused.forward;
      });
    } catch (_) {
      if (mounted) _say(context, "That didn't save. Try again.");
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Typing again takes the refusal away.
  void _clearRefused() {
    _refused = null;
    _refusedAt = null;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final s = ref.watch(callSettingsProvider).value;
    if (s != null) _seed(s);
    // A refusal under its field, read out (TalkBack) as soon as Save fails.
    Widget refusal(String words) => Semantics(
      container: true,
      liveRegion: true,
      child: Text(
        words,
        style: VpType.body.copyWith(fontSize: 13, color: c.statusBad),
      ),
    );
    InputDecoration field(String hint, {String? error}) => InputDecoration(
      hintText: hint,
      // The red border; the words go under the field, as their own live
      // region (an `error` widget isn't read out).
      error: error == null ? null : const SizedBox.shrink(),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(VpRadius.md),
        borderSide: BorderSide(color: c.statusBad),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(VpRadius.md),
        borderSide: BorderSide(color: c.statusBad, width: 2),
      ),
      hintStyle: VpType.body.copyWith(color: c.textMuted),
      filled: true,
      fillColor: c.surface,
      constraints: const BoxConstraints(minHeight: 48),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(VpRadius.md),
        borderSide: BorderSide(color: c.borderStrong),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(VpRadius.md),
        borderSide: BorderSide(color: c.focus, width: 2),
      ),
    );
    Widget section(String title, String? help, List<Widget> body) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          VpRowText(title: title, subtitle: null),
          if (help != null)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 8),
              child: Text(help, style: vpMuted(context, size: 13, line: 18)),
            )
          else
            const SizedBox(height: 8),
          ...body,
        ],
      ),
    );
    return _MePage(
      title: "When I don't answer",
      children: [
        if (s == null)
          const VpEmpty('Loading your call settings.')
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              callSettingsSummary(s),
              style: vpMuted(context, size: 14, line: 20),
            ),
          ),
          section('Ring my desk phone and app for', null, [
            VpSeg<int>(
              label: 'Ring for',
              options: [
                for (final n in {10, 15, 20, 30, _ring ?? 15}.toList()..sort())
                  (n, '$n s'),
              ],
              value: _ring ?? 15,
              onChanged: (n) => setState(() => _ring = n),
            ),
          ]),
          section('Then ring my mobile', 'Leave empty to go straight on.', [
            TextField(
              controller: _mobile,
              keyboardType: TextInputType.phone,
              style: VpType.body.copyWith(color: c.text),
              decoration: field(
                'Mobile number',
                error: _refusedAt == _Refused.mobile ? _refused : null,
              ),
              onChanged: (_) => setState(_clearRefused),
            ),
            if (_refusedAt == _Refused.mobile && _refused != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: refusal(_refused!),
              ),
            if (_mobile.text.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              VpSeg<int>(
                label: 'Mobile rings for',
                options: [
                  for (final n in {
                    15,
                    20,
                    30,
                    _mobileSeconds ?? 20,
                  }.toList()..sort())
                    (n, '$n s'),
                ],
                value: _mobileSeconds ?? 20,
                onChanged: (n) => setState(() => _mobileSeconds = n),
              ),
              MergeSemantics(
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const VpRowText(
                    title: 'Ask me to press 1 to take it',
                    subtitle: "So calls don't land in my mobile voicemail",
                  ),
                  value: _confirm ?? true,
                  onChanged: (v) => setState(() => _confirm = v),
                ),
              ),
            ],
          ]),
          section(
            'Forward all calls to',
            'Nothing rings here while this is set. Leave empty to turn it '
                'off.',
            [
              TextField(
                controller: _forward,
                keyboardType: TextInputType.phone,
                style: VpType.body.copyWith(color: c.text),
                decoration: field(
                  'Number',
                  error: _refusedAt == _Refused.forward ? _refused : null,
                ),
                onChanged: (_) => setState(_clearRefused),
              ),
              if (_refusedAt != _Refused.mobile && _refused != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: refusal(_refused!),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: VpButton(label: 'Save', busy: _saving, onPressed: _save),
          ),
        ],
      ],
    );
  }
}

/// Recordings: this user's recorded calls (90 days, by permission), each
/// streamed from a fresh signed URL and never saved (APP8).
class RecordingsScreen extends ConsumerStatefulWidget {
  const RecordingsScreen({super.key});

  @override
  ConsumerState<RecordingsScreen> createState() => _RecordingsState();
}

class _RecordingsState extends ConsumerState<RecordingsScreen> {
  String? get _playing {
    final o = ref.read(mediaOwnerProvider);
    return o != null && o.startsWith('recording:') ? o.substring(10) : null;
  }

  Future<void> _toggle(Recording r) async {
    try {
      await ref
          .read(mediaOwnerProvider.notifier)
          .toggle(
            'recording:${r.id}',
            () async =>
                (await ref
                        .read(appApiProvider)
                        .recordings
                        .postRecordingsIdMediaUrl(id: r.id))
                    .url,
            speaker: () => true,
          );
    } catch (_) {
      if (mounted) _say(context, "This recording didn't play. Try again.");
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final list = ref.watch(recordingsProvider);
    ref.watch(mediaOwnerProvider);
    final playback = ref.watch(playbackProvider).value;
    final now = ref.watch(clockProvider)();
    final loaded = ref.watch(loadedRecordingsProvider);
    final items = list.hasValue ? loaded.items : null;
    return LeavingStopsPlayer(
      whose: 'recording',
      child: _MePage(
        title: 'Recordings',
        rows: (header, padding) => VpLongList(
          padding: padding,
          what: 'recordings',
          more: loaded.more,
          failed: loaded.failed,
          full: loaded.full,
          onMore: ref.read(loadedRecordingsProvider.notifier).load,
          header: header,
          count: items?.length ?? 0,
          idOf: (i) => items![i].id,
          row: (context, i) {
            final r = items![i];
            return VpRow(
              background: c.surface,
              children: [
                Expanded(
                  child: VpRowText(
                    title: r.name ?? formatAuNumber(r.number),
                    subtitle:
                        '${r.direction == RecordingDirection.outgoing ? 'Outgoing' : 'Incoming'}'
                        ' · ${recentsWhen(r.at, now)}'
                        ' · ${minutesSeconds(r.durationSeconds)}',
                  ),
                ),
                VpRoundIconButton(
                  icon: _playing == r.id && (playback?.playing ?? false)
                      ? VpIcon.pause
                      : VpIcon.play,
                  label: _playing == r.id && (playback?.playing ?? false)
                      ? 'Pause'
                      : 'Play ${r.name ?? formatAuNumber(r.number)}',
                  onPressed: () => _toggle(r),
                ),
              ],
            );
          },
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'Your recorded calls from the last 90 days. They play here and '
              'are never saved on this phone.',
              style: vpMuted(context, size: 14, line: 20),
            ),
          ),
          if (items == null && list.hasError)
            const VpEmpty("Recordings didn't load. Try again in a moment.")
          else if (items != null && items.isEmpty)
            const VpEmpty('No recorded calls.'),
        ],
      ),
    );
  }
}

/// The kinds this user switches on and off here: the apps and desktops.
bool _userDevice(DeviceSummary d) => const {
  DeviceSummaryKind.android,
  DeviceSummaryKind.ios,
  DeviceSummaryKind.windows,
  DeviceSummaryKind.macos,
}.contains(d.kind);

/// Signed-in devices: which ring, and signing others out.
class DevicesScreen extends ConsumerWidget {
  const DevicesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final list = ref.watch(devicesProvider);
    final now = ref.watch(clockProvider)();
    final items = list.value;
    Future<void> rings(DeviceSummary d, bool on) async {
      try {
        await ref
            .read(appApiProvider)
            .device
            .patchMeDevicesId(
              id: d.id,
              body: MeDevicesIdRequestBody(rings: on),
            );
        ref.invalidate(devicesProvider);
      } catch (_) {
        if (context.mounted) _say(context, "That didn't save. Try again.");
      }
    }

    Future<void> signOut(DeviceSummary d) async {
      final yes = await vpAsk(
        context,
        title: 'Sign out ${d.label}?',
        text: 'Calls stop ringing there straight away.',
        yes: 'Sign out',
      );
      if (yes != true) return;
      try {
        await ref.read(appApiProvider).device.postMeDevicesIdSignOut(id: d.id);
        ref.invalidate(devicesProvider);
      } catch (_) {
        if (context.mounted) _say(context, "That didn't work. Try again.");
      }
    }

    return _MePage(
      title: 'Signed-in devices',
      children: [
        if (items == null && list.hasError)
          const VpEmpty("Devices didn't load. Try again in a moment.")
        else if (items != null && items.isEmpty)
          const VpEmpty('No devices.'),
        for (final d in items ?? const <DeviceSummary>[])
          Container(
            decoration: BoxDecoration(
              color: c.surface,
              border: Border(bottom: BorderSide(color: c.border)),
            ),
            padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MergeSemantics(
                  child: Row(
                    children: [
                      Expanded(
                        child: VpRowText(
                          title: d.isThisDevice
                              ? '${d.label} (this phone)'
                              : d.label,
                          subtitle: d.isThisDevice
                              ? (d.rings
                                    ? 'Rings for your calls'
                                    : "Doesn't ring for your calls")
                              : d.lastSeenAt == null
                              ? null
                              : 'Last used ${recentsWhen(d.lastSeenAt!, now)}',
                        ),
                      ),
                      // Apps and desktops only: desk phones and other
                      // admin-managed devices are set in the portal.
                      if (_userDevice(d)) ...[
                        Text(
                          'Rings',
                          style: VpType.caption.copyWith(color: c.textMuted),
                        ),
                        Switch(value: d.rings, onChanged: (on) => rings(d, on)),
                      ],
                    ],
                  ),
                ),
                if (d.canSignOut)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: VpLink('Sign out', onTap: () => signOut(d)),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

const askDeleteTitle = 'Ask to delete my account';
const supportEmail = 'support@voiceplatform.com.au';

/// Who can delete the account, and what stays whatever they decide. The app
/// can't do it: the workplace's administrator makes the accounts, and the
/// platform has no request for it. So the page promises nothing, and leaves
/// what goes and by when to the people asked and to the privacy policy.
class AskDeleteScreen extends ConsumerWidget {
  const AskDeleteScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Without an answer yet, the same words with no names in them.
    final me = ref.watch(meProvider).value;
    final workplace = me?.tenantName.trim() ?? '';
    final provider = me?.support.name.trim() ?? '';
    // As the provider wrote it, which may be "03 5550 4000 (option 2)": words
    // to read, never a link.
    final phone = me?.support.phone?.trim() ?? '';
    return _MePage(
      title: askDeleteTitle,
      children: [
        _Words(
          'Your account belongs to your workplace'
          "${workplace.isEmpty ? '' : ', $workplace'}, so it can't be deleted "
          'in the app. You can ask for that.',
        ),
        const _Heading('How to ask'),
        const _Words('Ask one of these:'),
        const _Point("Your workplace's administrator for VoicePlatform."),
        _Point(
          'Your phone provider'
          "${provider.isEmpty ? '' : ', $provider'}"
          "${phone.isEmpty ? '' : ', on $phone'}.",
        ),
        const _Point(
          'Us, by email to $supportEmail, with the subject "Delete my data".',
        ),
        _PageLink(
          'Copy our email address',
          onTap: () async {
            await Clipboard.setData(const ClipboardData(text: supportEmail));
            if (context.mounted) _say(context, 'Email address copied.');
          },
        ),
        const _Words(
          "Give your name, your work email address and your workplace's name. "
          'Your workplace and we then go through it with you.',
        ),
        const _Heading('What stays'),
        const _Point('Call and billing records.'),
        const _Point(
          'Our record of account actions, such as signing in. It can have your '
          'name, your email address and the numbers you entered in it.',
        ),
        const _Point(
          'What belongs to your workplace, such as texts, call history and '
          'call recordings on its lines.',
        ),
        const _Words('The privacy policy says more, and for how long.'),
        _PageLink(
          'Read the privacy policy',
          onTap: () =>
              ref.read(phoneLauncherProvider).openUrl(privacyPolicyDeletionUrl),
        ),
        const _Words(
          "Signing out or removing the app doesn't delete your account.",
        ),
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
    child: Semantics(
      header: true,
      child: VpWordSafeText(text, style: vpTitle(context, size: 18, line: 24)),
    ),
  );
}

class _Words extends StatelessWidget {
  const _Words(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
    child: VpWordSafeText(text, heading: false, style: _pageText(context)),
  );
}

/// One of a list. The dot is for the eye only.
class _Point extends StatelessWidget {
  const _Point(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(child: Text('•', style: _pageText(context))),
        const SizedBox(width: 10),
        Expanded(
          child: VpWordSafeText(
            text,
            heading: false,
            address: true,
            style: _pageText(context),
          ),
        ),
      ],
    ),
  );
}

class _PageLink extends StatelessWidget {
  const _PageLink(this.text, {required this.onTap});
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 0, 20, 6),
    child: Align(
      alignment: Alignment.centerLeft,
      child: VpLink(text, onTap: onTap),
    ),
  );
}

TextStyle _pageText(BuildContext context) =>
    VpType.body.copyWith(color: context.vp.text);

/// Which field a refused number is shown by.
enum _Refused { mobile, forward, both }
