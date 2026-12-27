import 'dart:math' as math;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../calls/call_actions.dart';
import '../../calls/directory.dart';
import '../../calls/me_state.dart';
import '../../calls/numbers.dart';
import '../../engine/engine_provider.dart';
import '../../engine/fake_call_engine.dart';
import '../../nav/routes.dart';
import '../../net/api.dart';
import '../../shell/layout.dart';
import '../../theme/app_theme.dart';
import '../calls/call_widgets.dart' show callTitle, callerName;
import '../../widgets/vp_icons.dart';
import 'keypad_matches.dart';

/// The number on the keypad, kept while you switch tabs.
final dialledProvider = NotifierProvider<DialledNotifier, String>(
  DialledNotifier.new,
);

class DialledNotifier extends Notifier<String> {
  @override
  String build() => '';
  void set(String v) => state = v;
}

/// AppKeypad (and AppOffline): status chip, caller ID picker, the number with
/// its contact match, the keys, the orange call button with an ink icon.
class KeypadScreen extends ConsumerWidget {
  const KeypadScreen({super.key});

  static const _letters = {
    '1': '',
    '2': 'ABC',
    '3': 'DEF',
    '4': 'GHI',
    '5': 'JKL',
    '6': 'MNO',
    '7': 'PQRS',
    '8': 'TUV',
    '9': 'WXYZ',
    '*': '',
    '0': '+',
    '#': '',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final number = ref.watch(dialledProvider);
    final picked = ref.watch(pickedMatchProvider);
    return SafeArea(
      bottom: false,
      child: LayoutBuilder(
        builder: (context, box) {
          // Under 600 dp: the phone's keypad, as AppKeypad.
          if (!isWideLayout(context)) return const _KeypadPane(side: 20);
          // FoldKeypad: the keypad at phone width beside its matches; with
          // too little room for them, phone width and centred, with the
          // inline match as on the phone ([phonePaneSplit]).
          final split = phonePaneSplit(box.maxWidth);
          if (split == null) {
            return Center(
              child: SizedBox(
                width: math.min(box.maxWidth, phonePaneMaxWidth),
                child: const _KeypadPane(side: 20, note: true),
              ),
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: split.side,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: c.surface,
                    border: Border(right: BorderSide(color: c.border)),
                  ),
                  child: ClipRect(
                    child: KeypadMatchesPane(
                      // After a pick, the matches stay those for what was
                      // typed, with the picked one marked.
                      typed: picked?.number == number ? picked!.query : number,
                      number: number,
                      onPick: (n, label) {
                        HapticFeedback.selectionClick();
                        ref.read(pickedMatchProvider.notifier).set((
                          number: n,
                          label: label,
                          query: picked?.number == number
                              ? picked!.query
                              : number,
                        ));
                        ref.read(dialledProvider.notifier).set(n);
                      },
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: split.phone,
                child: const _KeypadPane(side: 28, note: true),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The keypad itself: banners, the status and caller ID chips, the number
/// with its match, the keys, the call button and Delete; in the wide
/// layout, the emergency note under them (FoldKeypad).
class _KeypadPane extends ConsumerWidget {
  const _KeypadPane({required this.side, this.note = false});

  /// The side padding: 20 on the phone, 28 beside the matches.
  final double side;
  final bool note;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final offline = ref.watch(offlineProvider);
    // Watched offline too, so that it has heard every event.
    final failing = ref.watch(notConnectedProvider);
    final notConnected = failing && !offline;
    final number = ref.watch(dialledProvider);
    final picked = ref.watch(pickedMatchProvider);
    final matchLine =
        ref.watch(contactMatcherProvider).match(number)?.line ??
        (picked != null && picked.number == number ? picked.label : null);
    final calls = ref.watch(activeCallsProvider).value ?? const [];
    final current = calls
        .where(
          (x) => x.state != CallState.incoming && x.state != CallState.ended,
        )
        .firstOrNull;
    final dialled = ref.read(dialledProvider.notifier);

    void press(String k) {
      HapticFeedback.selectionClick();
      if (number.length < 32) dialled.set(number + k);
    }

    Future<void> call() async {
      if (number.isEmpty) return;
      final id = await startCall(context, ref, number);
      if (id != null || isEmergencyNumber(number)) dialled.set('');
    }

    return LayoutBuilder(
      builder: (context, box) {
        // A short window (FU56, Q309-4): one control row and More, the keys
        // and the call button always in view.
        final shortBelow = keypadShortBelow(
          textScale: MediaQuery.textScalerOf(context).scale(13) / 13,
          note: note,
          offline: offline,
          inCall: current != null,
          notConnected: notConnected,
        );
        if (box.maxHeight < shortBelow) {
          final strip =
              current != null &&
              _ShortKeypad.needsStrip(context, box.maxWidth - 2 * side);
          // Under four rows of 48 px keys it scrolls, rather than push the
          // bottom row, Call with it, off the window.
          final keys = _ShortKeypad.least(
            context,
            note: note && !offline,
            notConnected: notConnected,
            strip: strip,
          );
          final hint = offline
              ? _ShortKeypad.hintHeight(
                  context,
                  width: box.maxWidth - 2 * side,
                  room: box.maxHeight - keys,
                )
              : 0.0;
          final least = keys + hint;
          final short = _ShortKeypad(
            side: side,
            strip: strip,
            hint: hint,
            note: note,
            offline: offline,
            notConnected: notConnected,
            number: number,
            matchLine: matchLine,
            current: current,
            onKey: press,
            onCall: call,
          );
          return box.maxHeight >= least
              ? short
              : SingleChildScrollView(
                  child: SizedBox(height: least, child: short),
                );
        }
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (offline)
                    const _Banner(
                      title: 'No internet on this phone',
                      text: _offlineText,
                    )
                  else if (notConnected)
                    // The chip below is its title.
                    const _Banner(text: _notConnectedText),
                  if (current != null) _BackToCall(call: current),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        side,
                        offline ? 12 : 6,
                        side,
                        12,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Large text (FU56): one chip a line, so the
                          // caller ID keeps its number.
                          if (_Chip.largeText(context))
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _StatusChip(
                                  offline: offline,
                                  notConnected: notConnected,
                                ),
                                CallerIdChip(dim: offline, alignEnd: false),
                              ],
                            )
                          else
                            Row(
                              children: [
                                _StatusChip(
                                  offline: offline,
                                  notConnected: notConnected,
                                ),
                                const SizedBox(width: 8),
                                Expanded(child: CallerIdChip(dim: offline)),
                              ],
                            ),
                          Expanded(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight: offline ? 90 : 120,
                              ),
                              child: Center(
                                child: offline
                                    ? Text(
                                        _offlineNote,
                                        textAlign: TextAlign.center,
                                        style: VpType.body.copyWith(
                                          fontSize: 14,
                                          height: 20 / 14,
                                          color: c.textMuted,
                                        ),
                                      )
                                    : _Display(number: number, line: matchLine),
                              ),
                            ),
                          ),
                          _Keys(
                            enabled: !offline,
                            onKey: press,
                            onLongZero: () => press('+'),
                          ),
                          const SizedBox(height: 18),
                          Row(
                            children: [
                              const Expanded(child: SizedBox()),
                              Expanded(
                                child: Center(
                                  child: _CallButton(
                                    offline: offline,
                                    onPressed: offline || number.isEmpty
                                        ? null
                                        : call,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Center(
                                  child: number.isEmpty || offline
                                      ? const SizedBox(width: 48, height: 48)
                                      : _DeleteKey(number: number),
                                ),
                              ),
                            ],
                          ),
                          // Offline, the display already says where 000 goes.
                          if (note && !offline) ...[
                            const SizedBox(height: 16),
                            Text(
                              _emergencyNote,
                              textAlign: TextAlign.center,
                              style: VpType.body.copyWith(
                                fontSize: 12,
                                height: 16 / 12,
                                color: c.textMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The wide layout's emergency note (FoldKeypad). No dialler opens on an iPhone,
/// and an iPad, where this mostly shows, can't call at all. The offline words are
/// true on both.
String get _emergencyNote => defaultTargetPlatform == TargetPlatform.iOS
    ? "For 000, 112 or 106, use your phone's own dialler."
    : "For 000, 112 or 106 the phone's own dialler opens.";

/// Offline, in the number's place.
const _offlineNote =
    "For 000, use your phone's own dialler.\nIt works without the app.";

/// Offline: the banner's text, behind More on the short Keypad.
const _offlineText =
    "The app can't make or take calls right now. Calls to you ring your desk phone, then voicemail. We'll reconnect by ourselves.";

/// Internet, but not registered.
const _notConnectedText =
    "Calls won't ring on this phone right now. We'll keep trying.";

/// Delete: a tap takes one digit, a hold clears; 48 px to touch.
class _DeleteKey extends ConsumerWidget {
  const _DeleteKey({required this.number});
  final String number;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dialled = ref.read(dialledProvider.notifier);
    void back() => dialled.set(number.substring(0, number.length - 1));
    return Semantics(
      button: true,
      label: 'Delete',
      hint: 'Hold to clear',
      excludeSemantics: true,
      onTap: back,
      child: InkResponse(
        onTap: back,
        onLongPress: () => dialled.set(''),
        radius: 28,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: VpSvgIcon(
              VpIcon.backspace,
              size: 28,
              colour: context.vp.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

/// The Keypad on a short window (FU56, Q309-4, task 401): one row of the
/// controls used while dialling (Back to call or Offline, the number,
/// Delete, More), the rest (status, caller ID, the offline banner's text)
/// behind More; the keys in four rows with the call button beside the
/// bottom one, as large as fits, 78 px at most and never under 48 px.
class _ShortKeypad extends ConsumerWidget {
  const _ShortKeypad({
    required this.side,
    required this.strip,
    required this.hint,
    required this.note,
    required this.offline,
    required this.notConnected,
    required this.number,
    required this.matchLine,
    required this.current,
    required this.onKey,
    required this.onCall,
  });

  final double side;

  /// Back to call as a strip over the row, not a chip in it ([needsStrip]).
  final bool strip;

  /// Offline, the height for [_offlineNote] ([hintHeight]).
  final double hint;
  final bool note;
  final bool offline;
  final bool notConnected;
  final String number;
  final String? matchLine;
  final CallSnapshot? current;
  final ValueChanged<String> onKey;
  final Future<void> Function() onCall;

  /// The gaps between keys, down and across.
  static const _gap = 8.0;

  /// True where a chip would cut off its own words (large text), or leave the
  /// number under half its 36 px: Delete, More and the gaps take 108 of [row],
  /// and "0491 570 737" is 224 wide.
  static bool needsStrip(BuildContext context, double row) {
    final chip = 26 + 76 * MediaQuery.textScalerOf(context).scale(13) / 13;
    return _Chip.largeText(context) || row - 108 - chip < 224 / 2;
  }

  static double _stripHeight(BuildContext context) =>
      math.max(48, 20 + MediaQuery.textScalerOf(context).scale(24));

  static TextStyle _hintStyle(BuildContext context) => VpType.body.copyWith(
    fontSize: 14,
    height: 20 / 14,
    color: context.vp.textMuted,
  );

  /// How high [_offlineNote] is, on its own lines under the control row: in
  /// the row, a phone left it 3 to 9 px letters. Large text gets the [room]
  /// the keys leave, and at least the 150 % of the emergency note.
  static double hintHeight(
    BuildContext context, {
    required double width,
    required double room,
  }) {
    final p = TextPainter(
      text: TextSpan(
        text: _offlineNote,
        style: DefaultTextStyle.of(context).style.merge(_hintStyle(context)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width);
    final full = p.height;
    p.dispose();
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return math.max(math.min(full, room), full * math.min(1, 1.5 / scale));
  }

  /// The control row and four rows of 48 px keys, with the note's two lines
  /// and the strip.
  static double least(
    BuildContext context, {
    required bool note,
    required bool notConnected,
    required bool strip,
  }) {
    final line = MediaQuery.textScalerOf(context)
        .clamp(maxScaleFactor: 1.5)
        .scale(12);
    return 4 +
        48 +
        8 +
        4 * 48 +
        3 * _gap +
        8 +
        (note ? 6 + 2 * line * 1.4 : 0) +
        (notConnected ? _NotConnectedStrip.height(context) : 0) +
        (strip ? _stripHeight(context) : 0);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final call = current;
    final chip = call != null && !strip
        ? ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: _BackToCallChip(call: call),
          )
        : offline
        // Large text: smaller, rather than cut at the row's height.
        ? const FittedBox(
            fit: BoxFit.scaleDown,
            child: _StatusChip(offline: true, notConnected: false),
          )
        : null;
    final page = Padding(
      padding: EdgeInsets.fromLTRB(side, 4, side, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (notConnected) const _NotConnectedStrip(),
          SizedBox(
            height: 48,
            child: Row(
              children: [
                if (offline)
                  Expanded(
                    child: Align(alignment: Alignment.centerLeft, child: chip),
                  )
                else ...[
                  ?chip,
                  const SizedBox(width: 8),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _Display(number: number, line: matchLine),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (number.isEmpty)
                    const SizedBox(width: 48, height: 48)
                  else
                    _DeleteKey(number: number),
                ],
                _MoreButton(offline: offline),
              ],
            ),
          ),
          if (offline)
            SizedBox(
              height: hint,
              child: LayoutBuilder(
                builder: (context, box) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SizedBox(
                    width: box.maxWidth,
                    child: Text(
                      _offlineNote,
                      textAlign: TextAlign.center,
                      style: _hintStyle(context),
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 8),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                // Four rows down; three keys and the call button across.
                final down = (box.maxHeight - 3 * _gap) / 4;
                final across = (box.maxWidth - 3 * _gap) / 4;
                final size = math.max(
                  48.0,
                  math.min(78.0, math.min(down, across)),
                );
                const keys = [
                  '1',
                  '2',
                  '3',
                  '4',
                  '5',
                  '6',
                  '7',
                  '8',
                  '9',
                  '*',
                  '0',
                  '#',
                ];
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var r = 0; r < 4; r++) ...[
                        if (r > 0) const SizedBox(height: _gap),
                        Row(
                          children: [
                            for (var i = 0; i < 3; i++)
                              Expanded(
                                child: Center(
                                  child: _Key(
                                    digit: keys[r * 3 + i],
                                    letters:
                                        KeypadScreen._letters[keys[r * 3 + i]]!,
                                    enabled: !offline,
                                    size: size,
                                    onTap: () => onKey(keys[r * 3 + i]),
                                    onLongPress: keys[r * 3 + i] == '0'
                                        ? () => onKey('+')
                                        : null,
                                  ),
                                ),
                              ),
                            Expanded(
                              child: Center(
                                child: r == 3
                                    ? _CallButton(
                                        offline: offline,
                                        size: size,
                                        onPressed: offline || number.isEmpty
                                            ? null
                                            : onCall,
                                      )
                                    : SizedBox(width: size, height: size),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
          if (note && !offline) ...[
            const SizedBox(height: 6),
            // Capped at 150 % and two lines, so the keys keep 48 px.
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.5,
              child: Text(
                _emergencyNote,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: VpType.body.copyWith(
                  fontSize: 12,
                  height: 16 / 12,
                  color: c.textMuted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
    if (call == null || !strip) return page;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: _stripHeight(context),
          child: _BackToCall(call: call),
        ),
        Expanded(child: page),
      ],
    );
  }
}

/// The short Keypad's line while the phone isn't registered: always in view
/// as the page opens, whatever the window and the text size. One line, which
/// shrinks to fit rather than being cut.
class _NotConnectedStrip extends StatelessWidget {
  const _NotConnectedStrip();

  static double _line(BuildContext context) =>
      MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5).scale(13) *
      1.5;

  static double height(BuildContext context) =>
      (_line(context) + 8).ceilToDouble() + 4;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    label: _notConnectedText,
    excludeSemantics: true,
    child: Container(
      height: height(context) - 4,
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: VpPalette.ink900,
        borderRadius: BorderRadius.circular(8),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          children: [
            const VpSvgIcon(
              VpIcon.wifiOff,
              size: 16,
              colour: VpPalette.warning300,
            ),
            const SizedBox(width: 8),
            Text(
              "Calls won't ring on this phone right now.",
              maxLines: 1,
              textScaler: MediaQuery.textScalerOf(context)
                  .clamp(maxScaleFactor: 1.5),
              style: VpType.body.copyWith(
                fontSize: 13,
                height: 1.5,
                fontWeight: FontWeight.w700,
                fontVariations: const [FontVariation('wght', 700)],
                color: VpPalette.grey100,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// More, on the short Keypad: status, caller ID, and offline the banner's
/// text.
class _MoreButton extends ConsumerWidget {
  const _MoreButton({required this.offline});
  final bool offline;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Semantics(
    button: true,
    label: 'More',
    hint: offline ? 'Why the app is offline' : 'Status and caller ID',
    excludeSemantics: true,
    onTap: () => _moreSheet(context, ref, offline: offline),
    child: InkResponse(
      onTap: () => _moreSheet(context, ref, offline: offline),
      radius: 28,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: VpSvgIcon(VpIcon.more, size: 28, colour: context.vp.text),
        ),
      ),
    ),
  );
}

Future<void> _moreSheet(
  BuildContext context,
  WidgetRef ref, {
  required bool offline,
}) {
  final c = context.vp;
  final status = ref.read(myStatusProvider) ?? StatusStatus.available;
  final statusLabel = switch (status) {
    StatusStatus.dnd => 'Do not disturb',
    StatusStatus.away => 'Away',
    _ => 'Available',
  };
  // As the chip does: what it says, and a tap that tries again at once.
  final failing = ref.read(notConnectedProvider);
  final statusWords = '${failing ? 'Not connected. ' : ''}Status: $statusLabel';
  void openStatus() {
    if (failing) ref.read(registerNowProvider)();
    showStatusSheet(context, ref, status);
  }

  final picked = ref.read(selectedCallerIdProvider);
  final ids = ref.read(callerIdsProvider).value ?? const <CallerId>[];
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (offline)
              ListTile(
                leading: VpSvgIcon(
                  VpIcon.wifiOff,
                  size: 24,
                  colour: c.textMuted,
                ),
                title: const Text('No internet on this phone'),
                subtitle: const Text(_offlineText),
              )
            else
              Semantics(
                button: true,
                label: statusWords,
                excludeSemantics: true,
                onTap: () {
                  Navigator.of(sheet).pop();
                  openStatus();
                },
                child: ListTile(
                  minTileHeight: 48,
                  title: Text(statusWords),
                  trailing: VpSvgIcon(
                    VpIcon.chevronDown,
                    size: 16,
                    colour: c.textMuted,
                  ),
                  onTap: () {
                    Navigator.of(sheet).pop();
                    openStatus();
                  },
                ),
              ),
            Semantics(
              button: true,
              enabled: !offline && ids.isNotEmpty,
              label: '${callsShow(picked)}. Change caller ID',
              excludeSemantics: true,
              onTap: offline || ids.isEmpty
                  ? null
                  : () {
                      Navigator.of(sheet).pop();
                      _callerIdSheet(context, ref, ids, picked);
                    },
              child: ListTile(
                minTileHeight: 48,
                enabled: !offline && ids.isNotEmpty,
                title: Text(callsShow(picked)),
                subtitle: const Text('Change caller ID'),
                trailing: VpSvgIcon(
                  VpIcon.chevronDown,
                  size: 16,
                  colour: c.textMuted,
                ),
                onTap: () {
                  Navigator.of(sheet).pop();
                  _callerIdSheet(context, ref, ids, picked);
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Display extends StatelessWidget {
  const _Display({required this.number, required this.line});
  final String number;

  /// Who the number is: "Jordan Price, Harbour Cafe".
  final String? line;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    return Semantics(
      liveRegion: true,
      label: number.isEmpty
          ? 'No number entered'
          : '${formatAuNumber(number)}${line == null ? '' : ', $line'}',
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              number.isEmpty ? ' ' : formatAuNumber(number),
              maxLines: 1,
              style: VpType.body.copyWith(
                fontSize: 36,
                height: 1.1,
                fontWeight: FontWeight.w600,
                fontVariations: const [FontVariation('wght', 600)],
                letterSpacing: 0.72,
                color: c.text,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            line ?? ' ',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: VpType.body.copyWith(fontSize: 14, color: c.textMuted),
          ),
        ],
      ),
    );
  }
}

class _Keys extends StatelessWidget {
  const _Keys({
    required this.enabled,
    required this.onKey,
    required this.onLongZero,
  });
  final bool enabled;
  final ValueChanged<String> onKey;
  final VoidCallback onLongZero;

  @override
  Widget build(BuildContext context) {
    const keys = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '*', '0', '#'];
    return Column(
      children: [
        for (var r = 0; r < 4; r++) ...[
          if (r > 0) const SizedBox(height: 14),
          Row(
            children: [
              for (var i = 0; i < 3; i++)
                Expanded(
                  child: Center(
                    child: _Key(
                      digit: keys[r * 3 + i],
                      letters: KeypadScreen._letters[keys[r * 3 + i]]!,
                      enabled: enabled,
                      onTap: () => onKey(keys[r * 3 + i]),
                      onLongPress: keys[r * 3 + i] == '0' ? onLongZero : null,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({
    required this.digit,
    required this.letters,
    required this.enabled,
    required this.onTap,
    this.onLongPress,
    this.size = 78,
  });
  final String digit;
  final String letters;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// 78 px as drawn; smaller on the short Keypad, never under 48.
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final label = switch (digit) {
      '*' => 'Star',
      '#' => 'Hash',
      '0' => '0, hold for plus',
      _ => letters.isEmpty ? digit : '$digit $letters',
    };
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      onTap: enabled ? onTap : null,
      child: Opacity(
        opacity: enabled ? 1 : 0.55,
        child: Material(
          color: c.surface,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: enabled ? onTap : null,
            onLongPress: enabled ? onLongPress : null,
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(color: c.border, offset: const Offset(0, 1)),
                ],
              ),
              padding: EdgeInsets.all(8 * size / 78),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      digit,
                      style: VpType.body.copyWith(
                        fontSize: 30,
                        height: 1,
                        fontWeight: FontWeight.w600,
                        fontVariations: const [FontVariation('wght', 600)],
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 1),
                    // As tall as the letters at the text size, so large
                    // text shrinks the key's face (FittedBox) rather than
                    // cutting them off.
                    SizedBox(
                      height: MediaQuery.textScalerOf(context).scale(10),
                      child: Text(
                        letters,
                        style: VpType.body.copyWith(
                          fontSize: 10,
                          height: 1,
                          fontWeight: FontWeight.w700,
                          fontVariations: const [FontVariation('wght', 700)],
                          letterSpacing: 1.4,
                          color: c.textMuted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Orange fill with an ink handset; dashed and off while offline.
class _CallButton extends StatelessWidget {
  const _CallButton({
    required this.offline,
    required this.onPressed,
    this.size = 78,
  });
  final bool offline;
  final VoidCallback? onPressed;

  /// 78 px as drawn; smaller on the short Keypad, never under 48.
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    if (offline) {
      return Semantics(
        label: 'Call, unavailable while offline',
        button: true,
        enabled: false,
        excludeSemantics: true,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: c.surfaceRaised,
            shape: BoxShape.circle,
            border: Border.all(color: c.borderStrong),
          ),
          child: Center(
            child: VpSvgIcon(
              VpIcon.phone,
              size: 30 * size / 78,
              colour: c.textMuted,
              strokeWidth: 2.2,
            ),
          ),
        ),
      );
    }
    return Semantics(
      button: true,
      label: 'Call',
      enabled: onPressed != null,
      excludeSemantics: true,
      onTap: onPressed,
      child: Material(
        color: c.brand,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: size,
            height: size,
            child: Center(
              child: VpSvgIcon(
                VpIcon.phone,
                size: 30 * size / 78,
                colour: c.onBrand,
                strokeWidth: 2.2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `.chip`: 32 px pill, 13 px 700.
class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    this.dot,
    this.background,
    this.foreground,
    this.border,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.semantics,
    this.shortLabel,
  });
  final String label;
  final Color? dot;
  final Color? background;
  final Color? foreground;
  final Color? border;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semantics;

  /// Shown instead of [label] with large text (150 % and up), so what
  /// matters stays readable rather than cut off (FU56: at 200 % "Calls show
  /// 03 55…" lost the number). The screen reader still says [semantics] or
  /// [label] in full. Chosen by the text size, not by measuring, since the
  /// keypad's row asks its chips for their intrinsic sizes.
  final String? shortLabel;

  /// The text size from which [shortLabel] is shown.
  static const shortLabelScale = 1.5;

  /// True at [shortLabelScale] and up, measured at the chip's own 13 px:
  /// Android 14 scales text non-linearly, so a 200 % setting grows large
  /// text far less than small (the emulator pass, FU56).
  static bool largeText(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(13) >= 13 * shortLabelScale;

  Widget _label(BuildContext context, Color fg) {
    final short = shortLabel;
    return Text(
      short != null && largeText(context) ? short : label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: VpType.body.copyWith(
        fontSize: 13,
        height: 1.2,
        fontWeight: FontWeight.w700,
        fontVariations: const [FontVariation('wght', 700)],
        color: fg,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final fg = foreground ?? c.text;
    return Semantics(
      button: onTap != null,
      label: semantics ?? label,
      excludeSemantics: true,
      onTap: onTap,
      // 32 px to see, 48 px to touch (Android's minimum tap target).
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Material(
            color: background ?? c.surface,
            shape: StadiumBorder(
              side: BorderSide(color: border ?? c.borderStrong),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onTap,
              onLongPress: onLongPress,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (dot != null) ...[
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
                      Flexible(child: _label(context, fg)),
                      if (trailing != null) ...[
                        const SizedBox(width: 6),
                        trailing!,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StatusChip extends ConsumerWidget {
  const _StatusChip({required this.offline, required this.notConnected});
  final bool offline;

  /// Not registered. The status itself can still be read and changed.
  final bool notConnected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    if (offline) {
      return _Chip(
        label: 'Offline',
        dot: c.borderStrong,
        background: c.surfaceRaised,
        foreground: c.textMuted,
        border: Colors.transparent,
      );
    }
    final s = ref.watch(myStatusProvider) ?? StatusStatus.available;
    final (label, bg, fg) = switch (s) {
      StatusStatus.dnd => ('Do not disturb', c.danger100, c.statusBad),
      StatusStatus.away => ('Away', c.surfaceRaised, c.textMuted),
      _ => ('Available', c.success100, c.statusOk),
    };
    if (notConnected) {
      return _Chip(
        label: 'Not connected',
        dot: c.borderStrong,
        background: c.surfaceRaised,
        foreground: c.textMuted,
        border: Colors.transparent,
        semantics: 'Not connected. Status: $label',
        onTap: () {
          ref.read(registerNowProvider)();
          showStatusSheet(context, ref, s);
        },
      );
    }
    return _Chip(
      label: label,
      dot: fg,
      background: bg,
      foreground: fg,
      border: Colors.transparent,
      semantics: 'Status: $label',
      onTap: () => showStatusSheet(context, ref, s),
    );
  }
}

/// The status sheet: Available, Do not disturb, Away. From the keypad chip
/// and the navigation rail's own status.
Future<void> showStatusSheet(
  BuildContext context,
  WidgetRef ref,
  StatusStatus current,
) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (s, label) in const [
            (StatusInputStatus.available, 'Available'),
            (StatusInputStatus.dnd, 'Do not disturb'),
            (StatusInputStatus.away, 'Away'),
          ])
            ListTile(
              title: Text(label),
              selected: s.json == current.json,
              trailing: s.json == current.json ? const Icon(Icons.check) : null,
              onTap: () {
                Navigator.of(context).pop();
                ref.read(myStatusProvider.notifier).set(s).catchError((_) {});
              },
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              'Your desk phone shows the same status.',
              style: VpType.small.copyWith(color: context.vp.textMuted),
            ),
          ),
        ],
      ),
    ),
  ),
);

/// "Calls show 03 5550 1200": the caller ID picker, on the keypad and in a
/// call's detail (FoldRecents).
class CallerIdChip extends ConsumerWidget {
  const CallerIdChip({super.key, this.dim = false, this.alignEnd = true});
  final bool dim;

  /// Right-aligned in the keypad's row; false where it sits in a wrap.
  final bool alignEnd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final picked = ref.watch(selectedCallerIdProvider);
    final ids = ref.watch(callerIdsProvider).value ?? const [];
    final engine = ref.watch(callEngineProvider);
    return Opacity(
      opacity: dim ? 0.6 : 1,
      child: Align(
        alignment: Alignment.centerRight,
        widthFactor: alignEnd ? null : 1,
        child: _Chip(
          label: callsShow(picked),
          shortLabel: callsShowShort(picked),
          semantics: '${callsShow(picked)}. Change caller ID',
          trailing: VpSvgIcon(VpIcon.chevronDown, size: 14, colour: c.text),
          onTap: dim || ids.isEmpty
              ? null
              : () => _callerIdSheet(context, ref, ids, picked),
          // Debug builds with the fake engine: hold to ring this phone with the
          // artboard's caller, to drive the call screens without SIP.
          onLongPress: kDebugMode && engine is FakeCallEngine
              ? () => simulateArtboardCall(engine)
              : null,
        ),
      ),
    );
  }
}

/// The AppIncoming caller (Westgate Supplies to the Sales group), for the
/// fake engine in debug builds.
void simulateArtboardCall(FakeCallEngine engine) => engine.simulateIncoming(
  remoteNumber: '+61355501987',
  remoteName: 'Westgate Supplies',
  info: IncomingInfo(
    calledNumber: '+61355501201',
    calledLabel: 'Sales group',
    alsoRinging: const ["Mia's desk phone"],
    repeatCount: 3,
    lastAnsweredBy: 'Tom Walsh',
    lastAnsweredAt: DateTime.now().subtract(const Duration(minutes: 30)),
  ),
);

Future<void> _callerIdSheet(
  BuildContext context,
  WidgetRef ref,
  List<CallerId> ids,
  CallerId? picked,
) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  // As high as its numbers, up to the status bar; then it scrolls.
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final id in ids)
            ListTile(
              title: Text(id.label),
              selected: id.value == picked?.value,
              trailing: id.value == picked?.value
                  ? const Icon(Icons.check)
                  : null,
              onTap: () {
                ref.read(selectedCallerIdProvider.notifier).pick(id);
                Navigator.of(context).pop();
              },
            ),
        ],
      ),
    ),
  ),
);

/// AppOffline's banner: ink card, amber wifi-off, what still works. The same
/// card when the phone has internet and isn't registered.
class _Banner extends StatelessWidget {
  const _Banner({this.title, required this.text});
  final String? title;
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    child: Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: VpPalette.ink900,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            // Artboard #ffb35c: warning-300, the warning colour on ink.
            child: VpSvgIcon(
              VpIcon.wifiOff,
              size: 20,
              colour: VpPalette.warning300,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  if (title case final t?)
                    TextSpan(
                      text: '$t\n',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        fontVariations: [FontVariation('wght', 700)],
                      ),
                    ),
                  TextSpan(text: text),
                ],
              ),
              style: VpType.body.copyWith(
                fontSize: 13,
                height: 19 / 13,
                color: VpPalette.grey100,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// A call is going on: a strip to go back to it (Add call puts the first on
/// hold while you dial).
class _BackToCall extends ConsumerWidget {
  const _BackToCall({required this.call});
  final CallSnapshot call;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final name = callTitle(
      call,
      callerName(call, ref.watch(contactMatcherProvider)),
    );
    final held = call.state == CallState.heldByMe;
    final text = held ? '$name · on hold' : '$name · on a call';
    return Semantics(
      button: true,
      label: '$text. Back to the call',
      excludeSemantics: true,
      onTap: () => backToCall(context, ref, call.id),
      child: Material(
        color: c.brandTint,
        child: InkWell(
          onTap: () => backToCall(context, ref, call.id),
          child: Container(
            // 48 px to touch on both phones; larger text makes it higher.
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: VpType.bodyStrong.copyWith(color: c.text),
                  ),
                ),
                Text(
                  'Back to call',
                  style: VpType.bodyStrong.copyWith(color: c.brandText),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The short Keypad's Back to call: a chip in the control row, read as the
/// strip is.
class _BackToCallChip extends ConsumerWidget {
  const _BackToCallChip({required this.call});
  final CallSnapshot call;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final name = callTitle(
      call,
      callerName(call, ref.watch(contactMatcherProvider)),
    );
    final held = call.state == CallState.heldByMe;
    final text = held ? '$name · on hold' : '$name · on a call';
    return _Chip(
      label: 'Back to call',
      semantics: '$text. Back to the call',
      background: c.brandTint,
      foreground: c.brandText,
      border: Colors.transparent,
      onTap: () => backToCall(context, ref, call.id),
    );
  }
}
