import 'dart:async';
import 'dart:math' as math;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../calls/directory.dart';
import '../../calls/numbers.dart';
import '../../auth/auth.dart';
import '../../engine/engine_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_fit_column.dart';
import '../../widgets/vp_icons.dart';

/// Body copy on the ink call screens.
TextStyle callText(
  double size, {
  FontWeight weight = FontWeight.w500,
  Color? colour,
  double? height,
}) => TextStyle(
  fontFamily: VpFonts.body,
  fontSize: size,
  height: height,
  fontWeight: weight,
  fontVariations: [FontVariation('wght', weight.value.toDouble())],
  color: colour ?? VpCallColours.text,
);

/// The caller's name: Unbounded 800 28/34, -0.02em.
const callName = TextStyle(
  fontFamily: VpFonts.headline,
  fontSize: 28,
  height: 34 / 28,
  leadingDistribution: TextLeadingDistribution.even,
  fontWeight: FontWeight.w800,
  fontVariations: [FontVariation('wght', 800)],
  letterSpacing: -0.56,
  color: VpCallColours.text,
);

/// The small caps line at the top: "INCOMING · SALES GROUP".
TextStyle callEyebrow() => callText(
  13,
  weight: FontWeight.w700,
  colour: VpCallColours.muted,
).copyWith(letterSpacing: 0.78);

/// A call screen can take the place of another whose buttons sit in the same
/// spot: Answer on the first of two calls that came together, or Hang up where
/// To voicemail was. The second half of a double tap must not answer, decline or
/// end the other call, so with [waits] touches count only once the buttons have
/// been there a moment. Give it a key for each call.
class CallTapGuard extends StatefulWidget {
  const CallTapGuard({super.key, required this.waits, required this.child});

  /// Read once, when the buttons first show.
  final bool waits;
  final Widget child;

  @override
  State<CallTapGuard> createState() => _CallTapGuardState();
}

class _CallTapGuardState extends State<CallTapGuard> {
  static const _moment = Duration(milliseconds: 500);
  Timer? _wait;

  @override
  void initState() {
    super.initState();
    if (widget.waits) {
      _wait = Timer(_moment, () => setState(() => _wait = null));
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      AbsorbPointer(absorbing: _wait != null, child: widget.child);
}

/// What the call screens say when an in-call button was refused, for a few
/// seconds; null when there is nothing to say.
final callNoticeProvider = NotifierProvider<CallNotice, String?>(
  CallNotice.new,
);

class CallNotice extends Notifier<String?> {
  static const shownFor = Duration(seconds: 4);
  Timer? _clear;

  @override
  String? build() {
    ref.onDispose(() => _clear?.cancel());
    return null;
  }

  /// Runs an in-call [action]. Refused by the engine: [refused] shows on the
  /// call screen, and the answer is false. A call that ended meanwhile needs
  /// no notice: its screen is closing. [why] may know better words than [refused].
  Future<bool> guard(
    Future<void> Function() action,
    String refused, {
    String Function(String reason)? why,
  }) async {
    try {
      await action();
      return true;
    } on NoSuchCall {
      return false;
    } on CallEngineError catch (e) {
      say(why?.call(e.message) ?? refused);
      return false;
    }
  }

  void say(String text) {
    if (!ref.mounted) return;
    state = text;
    _clear?.cancel();
    _clear = Timer(shownFor, () => state = null);
  }
}

/// [callNoticeProvider], over the top of a call screen. It takes the touches
/// that land on it: one on its words must not reach an End, or another button,
/// that it covers. So it stays clear of [pinned], and nothing moves for it.
class _CallNoticeBar extends ConsumerWidget {
  const _CallNoticeBar({required this.pinned});

  /// There is a [CallBody.pinned] at the bottom.
  final bool pinned;

  static const _margin = EdgeInsets.fromLTRB(16, 8, 16, 0);
  static const _padding = EdgeInsets.symmetric(horizontal: 14, vertical: 12);
  static const _most = 420.0;

  /// The height of the buttons at the bottom, at most, and a finger's width over
  /// them: Hang up, or Answer and Decline with their words.
  static double _below(BuildContext context) {
    final words = MediaQuery.textScalerOf(context).scale(12) * 22 / 12;
    final bar = MediaQuery.viewPaddingOf(context).bottom;
    // Under them the larger [CallBody.gap] of the two screens.
    return 8 + math.max(16 + 78, 68 + 8 + words) + 40 + math.max(34, bar);
  }

  /// As headings, and smaller where it would still be too high (a phone on its
  /// side), down to its ordinary size.
  static TextScaler _scaler(
    BuildContext context,
    String text,
    TextStyle style,
    Size room,
  ) {
    var scaler = vpHeadScaler(context);
    final size = style.fontSize!;
    for (var by = scaler.scale(size) / size; by > 1; by -= 0.1) {
      final p = TextPainter(
        text: TextSpan(
          text: text,
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textAlign: TextAlign.center,
        textDirection: Directionality.of(context),
        textScaler: scaler,
      )..layout(maxWidth: room.width);
      final fits = p.height <= room.height;
      p.dispose();
      if (fits) break;
      scaler = TextScaler.linear(math.max(1, by - 0.1));
    }
    return scaler;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = ref.watch(callNoticeProvider);
    if (text == null) return const SizedBox.shrink();
    final style = callText(14, weight: FontWeight.w700, height: 20 / 14);
    return LayoutBuilder(
      builder: (context, box) {
        final high = math.max(
          0.0,
          box.maxHeight - _margin.top - (pinned ? _below(context) : 0),
        );
        final wide = math.min(_most, box.maxWidth - _margin.horizontal);
        // Inside the border as well.
        final room = Size(
          wide - _padding.horizontal - 2,
          high - _padding.vertical - 2,
        );
        return Align(
          alignment: Alignment.topCenter,
          child: Semantics(
            liveRegion: true,
            child: Padding(
              padding: _margin,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                child: Container(
                  constraints: BoxConstraints(maxWidth: _most, maxHeight: high),
                  padding: _padding,
                  decoration: BoxDecoration(
                    color: VpPalette.charcoal800,
                    border: Border.all(color: VpCallColours.tagBorder),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    text,
                    textAlign: TextAlign.center,
                    textScaler: _scaler(context, text, style, room),
                    style: style,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The ink ground for incoming, in call and transfer, in both themes, with
/// light status bar text over it and any [callNoticeProvider].
class CallScaffold extends StatelessWidget {
  const CallScaffold({super.key, required this.child, this.pinned = true});
  final Widget child;

  /// [child] has a [CallBody.pinned] at the bottom, which a notice never covers.
  final bool pinned;

  @override
  Widget build(BuildContext context) => Theme(
    data: AppTheme.callScreen(),
    child: AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: VpCallColours.background,
        body: SafeArea(
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              child,
              _CallNoticeBar(pinned: pinned),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The round avatar with initials (or a phone glyph for a bare number).
class CallAvatar extends StatelessWidget {
  const CallAvatar({
    super.key,
    required this.name,
    required this.size,
    this.rings = false,
  });
  final String? name;
  final double size;

  /// The incoming screen's two brand rings (14 px and 30 px).
  final bool rings;

  @override
  Widget build(BuildContext context) {
    final initials = name == null ? '' : initialsOf(name!);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: VpCallColours.avatar,
        shape: BoxShape.circle,
        boxShadow: rings
            ? [
                BoxShadow(color: VpCallColours.ringInner, spreadRadius: 14),
                BoxShadow(color: VpCallColours.ringOuter, spreadRadius: 30),
              ]
            : null,
      ),
      child: initials.isEmpty
          ? VpSvgIcon(
              VpIcon.phone,
              size: size * 0.36,
              colour: VpCallColours.text,
            )
          // A screen reader has the name, just under it.
          : ExcludeSemantics(
              child: Text(
                initials,
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontFamily: VpFonts.headline,
                  fontSize: size * 0.34,
                  height: 1,
                  fontWeight: FontWeight.w800,
                  fontVariations: const [FontVariation('wght', 800)],
                  color: VpCallColours.text,
                ),
              ),
            ),
    );
  }
}

/// A 68 px round call control with its label under it (`.cbtn`).
class CallControl extends StatelessWidget {
  const CallControl({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.on = false,
    this.background,
    this.iconColour,
    this.size = 68,
    this.iconSize = 26,
    this.rotate = false,
    this.semanticLabel,
    this.semanticHint,
  });

  final String label;
  final VpIcon icon;
  final VoidCallback? onPressed;

  /// A toggle that is on (Mute, Speaker, Hold): grey-100 with an ink icon.
  final bool on;
  final Color? background;
  final Color? iconColour;
  final double size;
  final double iconSize;

  /// The hang-up handset, turned 135 degrees.
  final bool rotate;
  final String? semanticLabel;

  /// What more a tap does than its name says.
  final String? semanticHint;

  @override
  Widget build(BuildContext context) {
    final bg =
        background ?? (on ? VpCallColours.controlOn : VpCallColours.control);
    final fg =
        iconColour ?? (on ? VpCallColours.onControlOn : VpCallColours.text);
    Widget glyph = VpSvgIcon(
      icon,
      size: iconSize,
      colour: fg,
      strokeWidth: rotate || icon == VpIcon.phone ? 2.2 : 2,
    );
    if (rotate) {
      glyph = Transform.rotate(angle: 135 * math.pi / 180, child: glyph);
    }
    return Semantics(
      button: true,
      // Speaker off a single route is on and can't be changed: still said. One
      // with words of its own opens a list, and isn't a switch.
      toggled:
          semanticLabel == null &&
              (onPressed != null || (on && label == 'Speaker')) &&
              (label == 'Mute' || label == 'Speaker' || label == 'Hold')
          ? on
          : null,
      enabled: onPressed != null,
      label: semanticLabel ?? label,
      hint: semanticHint,
      excludeSemantics: true,
      onTap: onPressed,
      child: Opacity(
        opacity: onPressed == null ? 0.45 : 1,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Material(
              color: bg,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onPressed,
                child: SizedBox(
                  width: size,
                  height: size,
                  child: Center(child: glyph),
                ),
              ),
            ),
            if (label.isNotEmpty) ...[
              const SizedBox(height: 8),
              // At most 96 px wide: larger text shrinks to fit, never overflows.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: math.max(size, 96)),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    // 12 px on the artboard's inherited 22 px line.
                    style: callText(
                      12,
                      weight: FontWeight.w600,
                      height: 22 / 12,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The last state said aloud, so opening the call's screen again (Back to
/// call, a fold, a sheet closing) doesn't repeat it over the call.
final _lastSaidProvider = Provider<_LastSaid>((ref) => _LastSaid());

class _LastSaid {
  String? callId;
  String? words;
}

/// Has VoiceOver and TalkBack say [words] once as the call's state changes
/// (Calling, Ringing, Connected, On hold), and find them where [child] is.
/// Polite, so it waits for what is being read. The timer in [child] stays
/// outside: it would be read out every second.
class CallStateSpoken extends ConsumerStatefulWidget {
  const CallStateSpoken({
    super.key,
    required this.callId,
    required this.words,
    required this.child,
  });
  final String callId;
  final String words;
  final Widget child;

  @override
  ConsumerState<CallStateSpoken> createState() => _CallStateSpokenState();
}

class _CallStateSpokenState extends ConsumerState<CallStateSpoken> {
  /// Long enough for the phone to pick the change up. Any longer, and a sheet
  /// opened and closed over the call would have it said again.
  static const _liveFor = Duration(seconds: 1);
  bool _live = false;
  Timer? _quiet;

  @override
  void initState() {
    super.initState();
    _say();
  }

  @override
  void didUpdateWidget(CallStateSpoken old) {
    super.didUpdateWidget(old);
    _say();
  }

  void _say() {
    final last = ref.read(_lastSaidProvider);
    if (widget.words.isEmpty ||
        (last.callId == widget.callId && last.words == widget.words)) {
      return;
    }
    last
      ..callId = widget.callId
      ..words = widget.words;
    _live = true;
    _quiet?.cancel();
    _quiet = Timer(_liveFor, () => setState(() => _live = false));
  }

  @override
  void dispose() {
    _quiet?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      if (widget.words.isNotEmpty)
        Positioned.fill(
          child: Semantics(
            container: true,
            liveRegion: _live,
            label: widget.words,
            child: const SizedBox.expand(),
          ),
        ),
      widget.child,
    ],
  );
}

/// ENCRYPTED, HD: mono 700 11 px in a 4 px-radius outline.
class CallTag extends StatelessWidget {
  const CallTag(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
    decoration: BoxDecoration(
      border: Border.all(color: VpCallColours.tagBorder),
      borderRadius: BorderRadius.circular(VpRadius.sm),
    ),
    child: Text(
      text,
      // The artboard sets these in the mono family; JetBrains Mono is not
      // bundled and phones have no common monospace, so Manrope 700 (the body
      // font) draws them the same size everywhere.
      style: VpType.mono.copyWith(
        fontFamily: VpFonts.body,
        fontFamilyFallback: const <String>[],
        letterSpacing: 0.4,
        fontSize: 11,
        height: 1,
        fontWeight: FontWeight.w700,
        fontVariations: const [FontVariation('wght', 700)],
        color: VpCallColours.soft,
      ),
    ),
  );
}

/// The call timer from [since], ticking each second (`01:24`).
class CallTimer extends StatefulWidget {
  const CallTimer({super.key, required this.since, this.style, this.clock});
  final DateTime since;
  final TextStyle? style;

  /// Defaults to the app's clock (clockProvider).
  final DateTime Function()? clock;

  @override
  State<CallTimer> createState() => _CallTimerState();
}

class _CallTimerState extends State<CallTimer> {
  late final Timer _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  DateTime _now() {
    final own = widget.clock;
    if (own != null) return own();
    final DateTime Function() app = ProviderScope.containerOf(context)
        .read(clockProvider);
    return app();
  }

  @override
  Widget build(BuildContext context) => Text(
    callTimer(_now().difference(widget.since)),
    style:
        widget.style ??
        callText(
          18,
          weight: FontWeight.w700,
        ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
  );
}

/// The live waveform: ten 4 px bars, orange-400, their heights following the
/// engine's input level (about 20 Hz). Grey when muted.
class LiveWaveform extends ConsumerStatefulWidget {
  const LiveWaveform({super.key, required this.muted});
  final bool muted;

  /// The artboard's resting heights.
  static const heights = [10.0, 18, 28, 16, 24, 12, 20, 14, 26, 10];

  @override
  ConsumerState<LiveWaveform> createState() => _LiveWaveformState();
}

class _LiveWaveformState extends ConsumerState<LiveWaveform> {
  StreamSubscription<double>? _sub;
  final _levels = List<double>.filled(10, 0.6, growable: true);

  @override
  void initState() {
    super.initState();
    _sub = ref.read(callEngineProvider).inputLevel.listen((l) {
      if (!mounted) return;
      setState(() {
        _levels.removeAt(0);
        _levels.add(l);
      });
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colour = widget.muted ? VpCallColours.tagBorder : VpCallColours.wave;
    return ExcludeSemantics(
      child: SizedBox(
        height: 30,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 10; i++) ...[
              if (i > 0) const SizedBox(width: 4),
              Container(
                width: 4,
                height:
                    LiveWaveform.heights[i] *
                    (widget.muted
                        ? 0.45
                        : 0.45 + 0.55 * _levels[i].clamp(0, 1)),
                decoration: BoxDecoration(
                  color: colour,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The network's name for the caller, unless it is only a number (the
/// carrier often sends "+61491579760" as the display name) or only says the
/// number is hidden ("Private", "Withheld", "Restricted", in any case).
String? networkName(String? remoteName) {
  final n = remoteName?.trim() ?? '';
  if (n.isEmpty || !n.contains(RegExp('[A-Za-z]'))) return null;
  if (_noName.contains(n.toLowerCase())) return null;
  return n;
}

const _noName = {
  'anonymous',
  'unknown',
  'unavailable',
  'private',
  'withheld',
  'restricted',
};

/// Who is on a call, in the app's order (APP_DESIGN_SCOPE, Phone contacts):
/// a colleague, the shared phonebook, the phone's own contact (all matched
/// on this phone), then the network's name. Null when only the number is
/// known.
String? callerName(CallSnapshot c, ContactMatcher matcher) =>
    matcher.match(c.remoteNumber)?.name ?? networkName(c.remoteName);

/// The title for a call: its [name] (from [callerName]), else the number as
/// people read it, once.
String callTitle(CallSnapshot c, String? name) =>
    name ?? formatAuNumber(c.remoteNumber);

/// The number under the name, or null when the title already is the number.
String? callSubtitle(CallSnapshot c, String? name) =>
    name == null ? null : formatAuNumber(c.remoteNumber);

/// A call screen's body (incoming, in call): [children] fill the height,
/// their [VpFit] gaps closing up on a small phone, and scroll only when they
/// still don't fit (large text); [pinned] (hang up, or decline and answer)
/// stays at the bottom, where nothing above can move it, always clear of
/// Android's navigation bar: 48 dp of three buttons or a gesture handle,
/// which edge-to-edge apps (Android 15 and later) draw under. At least
/// [minBottom] below it, as the artboards' home indicator.
class CallBody extends StatelessWidget {
  const CallBody({
    super.key,
    required this.children,
    required this.pinned,
    required this.side,
    this.gap = 20,
    this.above = 0,
    this.minBottom = 34,
  });

  /// For a [VpFitColumn].
  final List<Widget> children;
  final Widget pinned;

  /// Left and right of everything.
  final double side;

  /// Over [pinned], where nothing of the page shows.
  final double above;

  /// Below [pinned], above the larger of [minBottom] and the system bar.
  final double gap;
  final double minBottom;

  @override
  Widget build(BuildContext context) {
    final bar = MediaQuery.viewPaddingOf(context).bottom;
    return Column(
      children: [
        Expanded(
          child: VpFitPage(side: side, children: children),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(side, above, side, 0),
          child: pinned,
        ),
        SizedBox(height: gap + math.max(minBottom, bar)),
      ],
    );
  }
}
