import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:vp_linphone/vp_linphone.dart' show CallDiagnostics, NoCallLog;

import '../../auth/app_lock.dart';
import '../../auth/auth.dart';
import '../../calls/call_actions.dart';
import '../../calls/me_state.dart';
import '../../calls/numbers.dart';
import '../../diagnostics/diagnostics.dart';
import '../../diagnostics/refusal_diagnostic.dart';
import '../../engine/alerts.dart';
import '../../engine/engine_provider.dart';
import '../../engine/full_screen_access.dart';
import '../../engine/phone_extras.dart';
import '../../features/me/me_data.dart';
import '../../net/api.dart';
import '../../net/api_log.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_preference.dart';
import '../../widgets/privacy_link.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_icons.dart';
import '../../widgets/vp_list.dart';
import 'me_pages.dart' show askDeleteTitle;

/// The Me avatar's fill on dark (AppMeDark artboard; follow-up 48).
const meAvatarDark = Color(0xFF3D3834);

/// "Send call logs to support": WS3's `CallDiagnostics.sendCallLogs()` with
/// the last call's scrubbed, gzipped log, uploaded to `POST
/// /diagnostics/call-logs` (`application/gzip`, with the bearer and
/// X-VP-App). Answers the reference to quote, or null when no call has been
/// logged on this phone yet. On iPhone the log also has the requests to the
/// platform that failed before and during that call ([ApiLog]).
///
/// Licence refusal diagnostics under 7 days old (Q364-1: time, refusal code
/// and app version only) go first in the same upload, even with no call
/// logged, and are deleted once sent. The Me screen shows them before it
/// sends.
final sendCallLogsProvider = Provider<Future<String?> Function()>((ref) {
  return () async {
    final store = ref.read(refusalDiagnosticsProvider);
    final refusals = await store.read();
    Future<String> upload(Uint8List gz) async {
      final r = await ref
          .read(dioProvider)
          .post<Map<String, Object?>>(
            '/diagnostics/call-logs',
            data: Stream.fromIterable([gz]),
            options: Options(
              contentType: 'application/gzip',
              headers: {Headers.contentLengthHeader: gz.length},
            ),
          );
      return readAnswer(
        ref.read(apiLogProvider),
        r,
        PostDiagnosticsCallLogsResponse.fromJson,
      ).reference;
    }

    final d = CallDiagnostics(
      engine: ref.read(callEngineProvider),
      upload: upload,
    );
    try {
      if (refusals.isEmpty) return await d.sendCallLogs();
      final reference = await upload(
        withRefusalLines(await d.lastCallLog(), refusals),
      );
      try {
        await store.clear();
      } catch (_) {}
      return reference;
    } on NoCallLog {
      return null;
    }
  };
});

/// AppMe: status, what happens to calls, recordings, this phone, sign out.
class MeScreen extends ConsumerWidget {
  const MeScreen({super.key});

  static const callSettingsPath = '/me/call-settings';
  static const recordingsPath = '/me/recordings';
  static const devicesPath = '/me/devices';
  static const askDeletePath = '/me/delete-account';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final meLoad = ref.watch(meProvider);
    final me = meLoad.value;
    // `GET /me` failed with no earlier answer held (a cold start offline):
    // the error state in place of the name; everything else still works.
    final meFailed = me == null && meLoad.hasError;
    final settings = ref.watch(callSettingsProvider).value;
    final hours = ref.watch(officeHoursProvider).value;
    final devices = ref.watch(devicesProvider).value;
    final battery = ref.watch(batteryCardProvider).value;
    final fullScreen = ref.watch(fullScreenAccessProvider);
    final microphoneRefused = ref.watch(microphoneRefusedProvider);
    final alerts = ref.watch(alertStatusProvider);
    final version = ref.watch(apiConfigProvider).appVersion;
    final build = ref.watch(apiConfigProvider).appBuild;
    final canHours = me?.permissions.officeHours ?? false;
    final canRecordings = me?.permissions.recordings ?? false;
    final licence = switch (me?.licence) {
      // Not on iPhone: it's the name of a plan (App Review 3.1.3).
      MeLicence.advanced when defaultTargetPlatform != TargetPlatform.iOS =>
        'Advanced',
      _ => null,
    };
    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(meProvider);
          try {
            await ref.read(meProvider.future);
          } catch (_) {}
        },
        child: ListView(
          padding: EdgeInsets.zero,
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            if (meFailed)
              const VpEmpty("Your details didn't load. Pull down to try again.")
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
                child: Row(
                  children: [
                    ExcludeSemantics(
                      child: Container(
                        width: 40,
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          // Ink on light; on dark the AppMeDark artboard lifts it
                          // to #3d3834, as ink on black nearly vanishes
                          // (follow-up 48). No token holds that value.
                          color: Theme.of(context).brightness == Brightness.dark
                              ? meAvatarDark
                              : c.ink900,
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          me?.initials ?? initialsOf(me?.name ?? ''),
                          textScaler: TextScaler.noScaling,
                          style: VpType.body.copyWith(
                            fontSize: 14,
                            height: 1,
                            fontWeight: FontWeight.w800,
                            fontVariations: const [FontVariation('wght', 800)],
                            color: c.grey100,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: VpWordSafeText(
                              me?.name ?? '',
                              style: vpTitle(context, size: 22, line: 28),
                            ),
                          ),
                          Text(
                            [
                              me?.extensionValue,
                              me?.tenantName,
                              licence,
                            ].whereType<String>().join(' · '),
                            style: vpMuted(context, size: 13, line: 18),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            const _StatusPicker(),
            if (battery != null) _BatteryCard(status: battery),
            if (!fullScreen) const _FullScreenCard(),
            if (microphoneRefused) const _MicrophoneCard(),
            if (alerts != null && alerts != VpAlertStatus.allowed)
              _NotificationsCard(status: alerts),
            const _Band('Calls'),
            _MeRow(
              icon: VpIcon.forward,
              title: "When I don't answer",
              subtitle: settings == null ? null : callSettingsSummary(settings),
              onTap: () => context.push(callSettingsPath),
            ),
            // Only with permissions.officeHours: the row and its fetch.
            if (canHours && hours != null)
              _MeRow(
                icon: VpIcon.clock,
                title: 'Office hours',
                subtitle:
                    hours.summary ??
                    (hours.openNow ? 'Open now' : 'Closed now'),
                trailing: _Chip(
                  'Change',
                  onTap: () => _changeHours(context, ref, hours),
                ),
              ),
            if (canRecordings)
              _MeRow(
                icon: VpIcon.mic,
                title: 'Recordings',
                subtitle: 'Your recorded calls, last 90 days',
                onTap: () => context.push(recordingsPath),
              ),
            const _Band('This phone'),
            _MeRow(
              icon: VpIcon.mobile,
              title: 'Signed-in devices',
              subtitle: devices == null ? null : devicesSummary(devices),
              onTap: () => context.push(devicesPath),
            ),
            // Holding the row sends a test error: the check that crash reports
            // reach the project (nothing else in the app can raise one on demand).
            // Not in an iPhone build for outside testers or the App Store.
            GestureDetector(
              onLongPress: ref.watch(testErrorProvider)
                  ? () => _sendTestError(context)
                  : null,
              child: _MeRow(
                icon: VpIcon.document,
                title: 'Send call logs to support',
                // Only the iPhone's log has the failed requests.
                subtitle: ref.watch(apiLogProvider) == null
                    ? 'For the last call, no passwords included'
                    : 'The last call and failed requests, no passwords',
                onTap: () => _sendLogs(context, ref),
              ),
            ),
            const _Band('Appearance'),
            const _Appearance(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _SignOutButton(onPressed: () => _signOut(context, ref)),
                  const SizedBox(height: 4),
                  // Easy to find, as App Review wants it (5.1.1(v)).
                  Center(
                    child: VpLink(
                      askDeleteTitle,
                      onTap: () => context.push(askDeletePath),
                    ),
                  ),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      // The build number too (FU81): "1.0.5 · " read as
                      // something missing after the dot.
                      Text(
                        build.isEmpty
                            ? 'Version $version · '
                            : 'Version $version ($build) · ',
                        style: vpMuted(context, size: 12, line: 18),
                      ),
                      VpLink(
                        'Open source licences',
                        size: 12,
                        onTap: () => showLicensePage(
                          context: context,
                          applicationName: 'VoicePlatform',
                          applicationVersion: version,
                        ),
                      ),
                    ],
                  ),
                  // iPhone only: draws nothing on Android.
                  const PrivacyPolicyLink(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _changeHours(
    BuildContext context,
    WidgetRef ref,
    OfficeHours hours,
  ) async {
    final mode = await showModalBottomSheet<OverrideInputMode>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Semantics(
                  header: true,
                  child: VpWordSafeText(
                    hours.name,
                    style: vpTitle(sheet, size: 20, line: 26),
                  ),
                ),
              ),
              for (final (m, label) in const [
                (OverrideInputMode.schedule, 'Follow the schedule'),
                (OverrideInputMode.open, 'Open until changed back'),
                (OverrideInputMode.closed, 'Closed until changed back'),
              ])
                VpRow(
                  onTap: () => Navigator.of(sheet).pop(m),
                  children: [
                    Expanded(child: VpRowText(title: label, subtitle: null)),
                    if (hours.mode.json == m.json)
                      VpSvgIcon(
                        VpIcon.check,
                        size: 20,
                        colour: sheet.vp.brandText,
                      ),
                  ],
                ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
    if (mode == null) return;
    try {
      await ref
          .read(appApiProvider)
          .me
          .postMeOfficeHoursIdOverride(
            id: hours.id,
            body: OverrideInput(mode: mode),
          );
      ref.invalidate(officeHoursProvider);
    } catch (_) {
      if (context.mounted) _say(context, "That didn't save. Try again.");
    }
  }

  Future<void> _sendLogs(BuildContext context, WidgetRef ref) async {
    // Q364-1: a licence refusal diagnostic goes too; the person sees it
    // first, word for word, and can cancel.
    List<RefusalDiagnostic> refusals = const [];
    try {
      refusals = await ref.read(refusalDiagnosticsProvider).read();
    } catch (_) {}
    if (!context.mounted) return;
    if (refusals.isNotEmpty) {
      final yes = await vpAsk(
        context,
        title: 'Send call logs to support?',
        text:
            'Also sent, from this phone:\n'
            '${refusals.map((r) => r.shown).join('\n')}\n\n'
            'Nothing else about the refusal is kept.',
        yes: 'Send',
      );
      if (yes != true || !context.mounted) return;
    }
    try {
      final reference = await ref.read(sendCallLogsProvider)();
      if (!context.mounted) return;
      _say(
        context,
        reference == null
            ? 'There is no call on this phone to send yet.'
            : 'Sent. Quote $reference to support.',
      );
    } catch (_) {
      if (context.mounted) _say(context, "The logs didn't send. Try again.");
    }
  }

  Future<void> _sendTestError(BuildContext context) async {
    final sent = await Diagnostics.sendTestError();
    if (context.mounted) {
      _say(
        context,
        sent ? 'Test error sent.' : 'Crash reports are off in this build.',
      );
    }
  }

  Future<void> _signOut(BuildContext context, WidgetRef ref) async {
    final yes = await vpAsk(
      context,
      title: 'Sign out of this phone?',
      text:
          'Calls stop ringing here. Your desk phone and other devices keep '
          'ringing.',
      yes: 'Sign out',
    );
    if (yes == true) await ref.read(authProvider.notifier).signOut();
  }
}

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));

class _Band extends StatelessWidget {
  const _Band(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
    child: Semantics(
      header: true,
      child: Text(
        text.toUpperCase(),
        style: VpType.label.copyWith(
          fontWeight: FontWeight.w800,
          fontVariations: const [FontVariation('wght', 800)],
          color: context.vp.textMuted,
        ),
      ),
    ),
  );
}

class _MeRow extends StatelessWidget {
  const _MeRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
    this.trailing,
  });
  final VpIcon icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final text = ExcludeSemantics(
      excluding: onTap != null,
      child: VpRowText(title: title, subtitle: subtitle),
    );
    // No room beside the words.
    final under = trailing != null && vpLargestText(context);
    return VpRow(
      background: c.surface,
      onTap: onTap,
      semanticLabel: [title, subtitle].whereType<String>().join(', '),
      children: [
        Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.surfaceRaised,
            borderRadius: BorderRadius.circular(10),
          ),
          child: VpSvgIcon(icon, size: 18, colour: c.text),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: under
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [text, trailing!],
                )
              : text,
        ),
        if (trailing != null && !under) ...[
          const SizedBox(width: 8),
          trailing!,
        ] else if (trailing == null && onTap != null)
          Transform.rotate(
            angle: -1.5708,
            child: VpSvgIcon(VpIcon.chevronDown, size: 18, colour: c.textMuted),
          ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, {required this.onTap});
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    return Semantics(
      container: true,
      button: true,
      label: text,
      excludeSemantics: true,
      onTap: onTap,
      child: VpTapPad(
        height: 28,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 28, minWidth: 48),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: c.borderStrong),
          ),
          child: Text(
            text,
            style: VpType.body.copyWith(
              fontSize: 13,
              height: 1.2,
              fontWeight: FontWeight.w700,
              fontVariations: const [FontVariation('wght', 700)],
              color: c.text,
            ),
          ),
        ),
      ),
    );
  }
}

/// Available, Do not disturb (with an end), Away.
class _StatusPicker extends ConsumerWidget {
  const _StatusPicker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    // Unknown until `GET /me` answers: no option is shown as chosen, so a
    // failed Me never claims "Available" (WS4 leftover).
    final status = ref.watch(myStatusProvider);
    final until = ref.watch(dndUntilProvider);
    Future<void> pick(StatusInputStatus s) async {
      DateTime? end;
      if (s == StatusInputStatus.dnd) {
        final choice = await _dndUntil(context, ref);
        if (choice == null) return;
        end = choice.$1;
      }
      try {
        await ref.read(myStatusProvider.notifier).set(s, dndUntil: end);
        ref.read(dndUntilProvider.notifier).set(end);
      } catch (_) {
        if (context.mounted) _say(context, "That didn't save. Try again.");
      }
    }

    final options = [
      (
        StatusInputStatus.available,
        StatusStatus.available,
        'Available',
        c.statusOk,
      ),
      (StatusInputStatus.dnd, StatusStatus.dnd, 'Do not disturb', c.statusBad),
      (StatusInputStatus.away, StatusStatus.away, 'Away', c.borderStrong),
    ];
    final largest = vpLargestText(context);
    final now = ref.read(clockProvider)();
    // An end already gone isn't shown while Me is fetched again (FU60).
    final note =
        status == StatusStatus.dnd && until != null && until.isAfter(now)
        ? 'Do not disturb until ${_untilText(until, now)}. '
              'Your desk phone shows the same status.'
        : 'Your desk phone shows the same status.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: c.surfaceRaised,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Semantics(
            container: true,
            label: 'Status',
            explicitChildNodes: true,
            // One under the other where a third of the width is too little.
            child: Flex(
              direction: largest ? Axis.vertical : Axis.horizontal,
              children: [
                for (final (input, value, label, dot) in options) ...[
                  if (input != StatusInputStatus.available)
                    const SizedBox(width: 4),
                  Flexible(
                    flex: largest ? 0 : 1,
                    fit: FlexFit.tight,
                    child: Semantics(
                      button: true,
                      selected: status == value,
                      label: label,
                      excludeSemantics: true,
                      onTap: () => pick(input),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => pick(input),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 48),
                          alignment: Alignment.center,
                          decoration: status == value
                              ? BoxDecoration(
                                  color: c.surface,
                                  borderRadius: BorderRadius.circular(9),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Color(0x14000000),
                                      blurRadius: 2,
                                      offset: Offset(0, 1),
                                    ),
                                  ],
                                )
                              : null,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (status == value) ...[
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: dot,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              Flexible(
                                child: VpWordSafeText(
                                  label,
                                  textAlign: TextAlign.center,
                                  style: VpType.body.copyWith(
                                    fontSize: 13,
                                    height: 1.2,
                                    fontWeight: FontWeight.w700,
                                    fontVariations: const [
                                      FontVariation('wght', 700),
                                    ],
                                    color: status == value
                                        ? c.text
                                        : c.textMuted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
          child: Text(note, style: vpMuted(context, size: 12, line: 18)),
        ),
      ],
    );
  }
}

String _untilText(DateTime until, DateTime now) {
  final u = until.toLocal(), n = now.toLocal();
  final sameDay = u.year == n.year && u.month == n.month && u.day == n.day;
  return sameDay ? clockTime(u) : whenShort(u, now);
}

/// How long Do not disturb lasts: (end or null for until changed,).
Future<(DateTime?,)?> _dndUntil(BuildContext context, WidgetRef ref) {
  final now = ref.read(clockProvider)().toLocal();
  final tomorrow = DateTime(now.year, now.month, now.day + 1, 8);
  final choices = <(String, DateTime?)>[
    ('For 1 hour', now.add(const Duration(hours: 1))),
    ('For 2 hours', now.add(const Duration(hours: 2))),
    ('Until 8 am tomorrow', tomorrow),
    ('Until I change it', null),
  ];
  return showModalBottomSheet<(DateTime?,)>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Semantics(
                header: true,
                child: VpWordSafeText(
                  'Do not disturb',
                  style: vpTitle(sheet, size: 20, line: 26),
                ),
              ),
            ),
            for (final (label, end) in choices)
              VpRow(
                onTap: () => Navigator.of(sheet).pop((end,)),
                children: [
                  Expanded(child: VpRowText(title: label, subtitle: null)),
                ],
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    ),
  );
}

class _BatteryCard extends ConsumerWidget {
  const _BatteryCard({required this.status});
  final VpBatteryStatus status;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.statusWarn),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Calls may ring late on this phone',
            style: VpType.body.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              fontVariations: const [FontVariation('wght', 700)],
              color: c.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${status.lateWakesLastWeek} calls this week reached this phone '
            'late because Android was saving battery. Let the app run in the '
            'background so calls ring on time.',
            style: vpMuted(context, size: 13, line: 19),
          ),
          VpLink(
            'Open battery settings',
            onTap: () => ref.read(phoneExtrasProvider).openBatterySettings(),
          ),
        ],
      ),
    );
  }
}

/// Full-screen notifications are off (Android 14+): shown until they're on.
class _FullScreenCard extends ConsumerWidget {
  const _FullScreenCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.statusWarn),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "Calls can't show on your locked screen",
            style: VpType.body.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              fontVariations: const [FontVariation('wght', 700)],
              color: c.text,
            ),
          ),
          VpLink(
            'Open settings',
            onTap: () => ref.read(phoneExtrasProvider).openFullScreenSettings(),
          ),
        ],
      ),
    );
  }
}

/// iPhone, while the microphone is refused: iOS lets the lock screen answer, and
/// the call is then lost, so this says it before one comes.
class _MicrophoneCard extends ConsumerWidget {
  const _MicrophoneCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) => _WarningCard(
    title: "Calls can't be answered on this phone",
    text: 'The microphone is off for VoicePlatform. Turn it on in Settings.',
    link: 'Open Settings',
    onTap: () => ref.read(micPermissionProvider).openSettings(),
  );
}

/// iPhone, until notifications are on (docs/ios/NOTIFICATIONS.md, section 6).
class _NotificationsCard extends ConsumerWidget {
  const _NotificationsCard({required this.status});
  final VpAlertStatus status;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _WarningCard(
    title: 'Notifications are off',
    text:
        "Calls still ring. You won't be told about new voicemail or messages.",
    link: status == VpAlertStatus.refused ? 'Open Settings' : 'Turn on',
    onTap: () => ref.read(alertStatusProvider.notifier).turnOn(),
  );
}

/// The look of [_BatteryCard], for the iPhone's cards.
class _WarningCard extends StatelessWidget {
  const _WarningCard({
    required this.title,
    required this.text,
    required this.link,
    required this.onTap,
  });
  final String title;
  final String text;
  final String link;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.statusWarn),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: VpType.body.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              fontVariations: const [FontVariation('wght', 700)],
              color: c.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(text, style: vpMuted(context, size: 13, line: 19)),
          VpLink(link, onTap: onTap),
        ],
      ),
    );
  }
}

class _Appearance extends ConsumerWidget {
  const _Appearance();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final theme = ref.watch(themePreferenceProvider);
    final bio = ref.watch(biometricUnlockProvider);
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final unlock = ios
        ? ref.watch(unlockLabelProvider).value ?? unlockLabelIos
        : unlockLabel;
    return Material(
      color: c.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The group below says it.
                const ExcludeSemantics(
                  child: VpRowText(title: 'Dark mode', subtitle: null),
                ),
                const SizedBox(height: 8),
                VpSeg<ThemePreference>(
                  label: 'Dark mode',
                  options: const [
                    (ThemePreference.system, 'System'),
                    (ThemePreference.light, 'Light'),
                    (ThemePreference.dark, 'Dark'),
                  ],
                  value: theme,
                  onChanged: (t) =>
                      ref.read(themePreferenceProvider.notifier).set(t),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: c.border),
          MergeSemantics(
            child: SwitchListTile(
              contentPadding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
              title: VpRowText(
                title: unlock,
                subtitle: 'Asked when the app opens',
              ),
              value: bio,
              onChanged: (on) async {
                final ok = await ref
                    .read(biometricUnlockProvider.notifier)
                    .set(on);
                if (!ok && context.mounted) {
                  _say(context, "This phone can't unlock the app that way.");
                }
              },
            ),
          ),
          Divider(height: 1, thickness: 1, color: c.border),
        ],
      ),
    );
  }
}

class _SignOutButton extends StatelessWidget {
  const _SignOutButton({required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    return Semantics(
      container: true,
      button: true,
      label: 'Sign out',
      excludeSemantics: true,
      onTap: onPressed,
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(VpRadius.md),
          side: BorderSide(color: c.statusBad, width: 2),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox(
            height: 54,
            child: Center(
              child: Text(
                'Sign out',
                style: TextStyle(
                  fontFamily: VpFonts.headline,
                  fontSize: 15,
                  height: 20 / 15,
                  fontWeight: FontWeight.w700,
                  fontVariations: const [FontVariation('wght', 700)],
                  color: c.statusBad,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
