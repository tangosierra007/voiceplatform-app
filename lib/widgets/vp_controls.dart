import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'vp_icons.dart';

/// The artboards' `.ttl` title: Unbounded 800, 28/34, -0.02em.
TextStyle vpTitle(BuildContext context, {double size = 28, double line = 34}) =>
    TextStyle(
      fontFamily: VpFonts.headline,
      fontSize: size,
      height: line / size,
      leadingDistribution: TextLeadingDistribution.even,
      fontWeight: FontWeight.w800,
      fontVariations: const [FontVariation('wght', 800)],
      letterSpacing: -0.02 * size,
      color: context.vp.text,
    );

/// `.muted` body copy, 15/22 unless given.
TextStyle vpMuted(BuildContext context, {double size = 15, double line = 22}) =>
    VpType.body.copyWith(
      fontSize: size,
      height: line / size,
      color: context.vp.textMuted,
    );

/// The bottom space the artboards keep for the home indicator (34 px), or
/// the phone's own inset when larger.
double vpBottomInset(BuildContext context) =>
    math.max(34, MediaQuery.viewPaddingOf(context).bottom);

/// The accessibility text sizes of an iPhone, over 200% and up to 310%, where
/// a row has no room for two things side by side. Android stops at 200%.
bool vpLargestText(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(10) > 20;

/// Headings and the words on buttons grow to twice their size and no further,
/// as iOS's own do: they are large already, and at 310% one word fills the
/// screen. What there is to read keeps growing.
TextScaler vpHeadScaler(BuildContext context) =>
    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 2);

/// A question with its answers. The words scroll when they don't fit, with the
/// answers under them in view, and grow to twice their size at the most.
Future<bool?> vpAsk(
  BuildContext context, {
  required String title,
  required String text,
  required String yes,
  String no = 'Cancel',
}) => showDialog<bool>(
  context: context,
  builder: (d) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 2,
    child: AlertDialog(
      scrollable: true,
      title: Semantics(
        header: true,
        child: VpWordSafeText(
          title,
          // The dialog's sides, and its own padding.
          width: math.min(560, MediaQuery.sizeOf(d).width) - 2 * (40 + 24),
          style:
              DialogTheme.of(d).titleTextStyle ??
              Theme.of(d).textTheme.headlineSmall!,
        ),
      ),
      content: Text(text),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(d).pop(false),
          child: Text(no),
        ),
        TextButton(
          onPressed: () => Navigator.of(d).pop(true),
          child: Text(yes),
        ),
      ],
    ),
  ),
);

enum VpButtonKind { primary, outline, ghost }

/// `.vp-btn`: Unbounded 700, 8 px radius, 2 px border. `--lg` is 15 px text;
/// the artboards set 54 px height on the large ones.
class VpButton extends StatelessWidget {
  const VpButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.kind = VpButtonKind.primary,
    this.icon,
    this.height = 54,
    this.large = true,
    this.busy = false,
    this.dense = false,
    this.toggled,
  });

  final String label;
  final VoidCallback? onPressed;
  final VpButtonKind kind;
  final VpIcon? icon;
  final double height;
  final bool large;
  final bool busy;

  /// 8 px sides and a 16 px icon, for buttons sharing a row (the artboards'
  /// `padding: 0 8px`).
  final bool dense;

  /// A switch-like button (Speaker): on shows the brand tint and border.
  final bool? toggled;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final enabled = onPressed != null && !busy;
    // .vp-btn[disabled]: dimmed until it can be used (busy keeps its look).
    final off = onPressed == null;
    final (bg, fg, border) = switch (kind) {
      VpButtonKind.primary when off => (
        c.surfaceRaised,
        c.textDisabled,
        c.border,
      ),
      VpButtonKind.outline when off => (c.surface, c.textDisabled, c.border),
      VpButtonKind.ghost when off => (
        Colors.transparent,
        c.textDisabled,
        Colors.transparent,
      ),
      VpButtonKind.primary => (c.brand, c.onBrand, c.brand),
      VpButtonKind.outline when toggled == true => (
        c.brandTint,
        c.text,
        c.brand,
      ),
      VpButtonKind.outline => (c.surface, c.text, c.borderStrong),
      VpButtonKind.ghost => (Colors.transparent, c.text, Colors.transparent),
    };
    final text = TextStyle(
      fontFamily: VpFonts.headline,
      fontSize: large ? 15 : 14,
      height: 20 / (large ? 15 : 14),
      fontWeight: FontWeight.w700,
      fontVariations: const [FontVariation('wght', 700)],
      letterSpacing: -0.005 * (large ? 15 : 14),
      color: fg,
    );
    return Semantics(
      button: true,
      enabled: enabled,
      toggled: toggled,
      label: label,
      excludeSemantics: true,
      onTap: enabled ? onPressed : null,
      // Shorter than 48 px to see (the artboards' 40 px), 48 px to touch.
      child: VpTapPad(
        height: height,
        onTap: enabled ? onPressed : null,
        child: Material(
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(VpRadius.md),
            side: BorderSide(color: border, width: 2),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onPressed : null,
            overlayColor: WidgetStatePropertyAll(
              kind == VpButtonKind.primary
                  ? c.brandHover.withValues(alpha: 0.4)
                  : c.surfaceRaised,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: height),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: dense
                      ? VpSpace.s2
                      : large
                      ? VpSpace.s5
                      : VpSpace.s4,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (busy)
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: fg,
                        ),
                      )
                    else if (icon != null)
                      VpSvgIcon(icon!, size: dense ? 16 : 20, colour: fg),
                    if (busy || icon != null) const SizedBox(width: VpSpace.s2),
                    Flexible(
                      // On a narrow phone or at large text, one word
                      // ("Speaker") shrinks rather than breaks; otherwise, and
                      // with several words, it wraps between words as before.
                      child:
                          label.contains(' ') ||
                              (MediaQuery.textScalerOf(context).scale(10) <=
                                      13 &&
                                  MediaQuery.sizeOf(context).width >= 360)
                          ? Text(
                              label,
                              style: text,
                              textAlign: TextAlign.center,
                              textScaler: vpHeadScaler(context),
                              softWrap: true,
                            )
                          : FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                label,
                                style: text,
                                textScaler: vpHeadScaler(context),
                                maxLines: 1,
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

/// Text that wraps between words but never inside one (not for intrinsic
/// sizing, as it measures its box, unless given its [width]): at large text in a narrow box, a word wider
/// than the box ("Speaker", "Westgate") shrinks to fit instead of breaking
/// ("Speake / r"). At sizes where every word fits, it is plain [Text]. A
/// double-barrelled name may still wrap after its hyphen.
class VpWordSafeText extends StatelessWidget {
  const VpWordSafeText(
    this.text, {
    super.key,
    required this.style,
    this.textAlign,
    this.maxLines,
    this.width,
    this.heading = true,
    this.address = false,
  });

  final String text;
  final TextStyle style;
  final TextAlign? textAlign;
  final int? maxLines;

  /// Has an email address in it: one that is too long for a line goes on after
  /// the @ or a dot, where it can still be read as one.
  final bool address;

  /// The room it has, where a parent asks for its size before giving it any.
  final double? width;

  /// Stops growing at twice its size ([vpHeadScaler]). Other text isn't made
  /// smaller than its ordinary size: a word too wide for that breaks, and the
  /// others stay as large as they can.
  final bool heading;

  @override
  Widget build(BuildContext context) {
    final scaler = heading
        ? vpHeadScaler(context)
        : MediaQuery.textScalerOf(context);
    final dir = Directionality.of(context);
    final merged = DefaultTextStyle.of(context).style.merge(style);
    final size = merged.fontSize ?? 14;
    final scale = scaler.scale(size) / size;
    // In a list, not below ordinary size: a word that doesn't fit there either
    // is broken all the same, so it doesn't make the rest smaller.
    final least = heading ? 0.0 : math.min(1, scale) / scale;
    double widthOf(String word) {
      final p = TextPainter(
        text: TextSpan(text: word, style: merged),
        textDirection: dir,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final width = p.width;
      p.dispose();
      return width;
    }

    Widget fitted(double room) {
      var fit = 1.0;
      var shown = text;
      if (address && room.isFinite) {
        shown = text.replaceAllMapped(RegExp(r'\S+@\S+'), (m) {
          final word = m[0]!;
          if (widthOf(word) <= room) return word;
          return word.replaceAllMapped(
            RegExp(r'[@.](?=\w)'),
            (at) => '${at[0]}\u200B',
          );
        });
      }
      if (room.isFinite) {
        for (final word in shown.split(RegExp(r'[\s\u200B]+|(?<=-)'))) {
          if (word.isEmpty) continue;
          final fits = room / widthOf(word);
          if (fits < 1 && fits >= least) {
            // A little less, so that rounding never tips it over.
            fit = math.min(fit, math.max(least, fits * 0.98));
          }
        }
      }
      return Text(
        shown,
        semanticsLabel: shown == text ? null : text,
        style: style,
        textAlign: textAlign,
        maxLines: maxLines,
        overflow: maxLines == null ? null : TextOverflow.ellipsis,
        softWrap: true,
        // Shrunk just enough for the widest word to fit.
        textScaler: fit >= 1 ? scaler : TextScaler.linear(scale * fit),
      );
    }

    if (width case final w?) return fitted(w);
    return LayoutBuilder(builder: (context, box) => fitted(box.maxWidth));
  }
}

/// Centred lines of about the same length, so that no word stands alone on the
/// last one: as narrow as it can be with no more lines.
class VpBalancedText extends StatelessWidget {
  const VpBalancedText(
    this.text, {
    super.key,
    required this.width,
    required this.style,
  });

  final String text;

  /// The room it has: this works where a parent asks for its size first.
  final double width;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textAlign: TextAlign.center,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width);
    final height = p.height;
    // No word is broken for it.
    var low = math.min(width, p.minIntrinsicWidth), high = width;
    while (high - low > 1) {
      final middle = (low + high) / 2;
      p.layout(maxWidth: middle);
      p.height > height ? low = middle : high = middle;
    }
    p.dispose();
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: math.min(width, high.ceilToDouble()),
      ),
      child: Text(text, textAlign: TextAlign.center, style: style),
    );
  }
}

/// Pads a short control to a 48 px tap target without changing how it looks.
class VpTapPad extends StatelessWidget {
  const VpTapPad({
    super.key,
    required this.height,
    required this.onTap,
    required this.child,
  });
  final double height;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (height >= 48) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: (48 - height) / 2),
        child: child,
      ),
    );
  }
}

class VpIconTile extends StatelessWidget {
  const VpIconTile({
    super.key,
    required this.icon,
    required this.size,
    required this.radius,
    required this.iconSize,
    required this.background,
    required this.colour,
    this.border,
  });

  final VpIcon icon;
  final double size;
  final double radius;
  final double iconSize;
  final Color background;
  final Color colour;
  final Color? border;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(radius),
      border: border == null ? null : Border.all(color: border!),
    ),
    child: VpSvgIcon(icon, size: iconSize, colour: colour),
  );
}

/// The logo: five ink bars tracing a V on an orange tile, then the wordmark
/// "Voice" (Unbounded 800) "Platform" (500), as AppSignIn draws it.
class VpLogo extends StatelessWidget {
  const VpLogo({super.key});

  @override
  Widget build(BuildContext context) {
    const bars = [
      (6.0, -7.0),
      (10.0, -3.0),
      (14.0, 2.0),
      (10.0, -3.0),
      (6.0, -7.0),
    ];
    final word = TextStyle(
      fontFamily: VpFonts.headline,
      fontSize: 18,
      height: 1,
      fontWeight: FontWeight.w800,
      fontVariations: const [FontVariation('wght', 800)],
      color: context.vp.text,
    );
    return Semantics(
      label: 'VoicePlatform',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: VpPalette.orange500,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final (i, (h, top)) in bars.indexed) ...[
                  if (i > 0) const SizedBox(width: 2),
                  Transform.translate(
                    offset: Offset(0, top / 2),
                    child: Container(
                      width: 3,
                      height: h,
                      decoration: BoxDecoration(
                        color: VpPalette.ink900,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text.rich(
            TextSpan(
              text: 'Voice',
              children: [
                TextSpan(
                  text: 'Platform',
                  style: word.copyWith(
                    fontWeight: FontWeight.w500,
                    fontVariations: const [FontVariation('wght', 500)],
                  ),
                ),
              ],
            ),
            style: word,
            // A brand mark: its size is fixed; the label carries the name.
            textScaler: TextScaler.noScaling,
          ),
        ],
      ),
    );
  }
}
