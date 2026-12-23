// What every screen is walked for (every_screen_test.dart): what a finger can
// reach, what an eye can read and what a screen reader says.
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// [kind] and [what] name the fault wherever it shows; [detail] is the
/// measurement at one size.
@immutable
class Finding {
  const Finding(this.kind, this.what, this.detail);
  final String kind;
  final String what;
  final String detail;

  @override
  String toString() => '$kind | $what | $detail';
}

/// Runs [body] and hands back the layout overflows Flutter reported in it.
Future<List<Finding>> overflowsIn(Future<void> Function() body) async {
  final out = <Finding>[];
  final old = FlutterError.onError;
  FlutterError.onError = (d) {
    final text = d.exceptionAsString();
    if (!text.contains('overflowed')) return old?.call(d);
    final where = RegExp(r'(\w+):file://\S*/lib/(\S+?\.dart)')
        .firstMatch(d.toString());
    out.add(
      Finding(
        'overflow',
        where == null ? 'a layout' : '${where[1]} in ${where[2]}',
        text.split('\n').first.replaceAll('A RenderFlex overflowed', 'over'),
      ),
    );
  };
  try {
    await body();
  } finally {
    FlutterError.onError = old;
  }
  return out;
}

abstract final class Fault {
  static const unreachable = 'control out of reach';
  static const small = 'tap area too small';
  static const overlap = 'overlaps';
  static const cut = 'text cut off';
  static const short = 'mostly an ellipsis';
  static const broken = 'word broken';
  static const tiny = 'text too small';
  static const faint = 'contrast';
  static const unnamed = 'no name';
  static const role = 'no role';
  static const twice = 'read twice';
  static const order = 'read out of order';
}

String _short(String s) {
  final one = s.replaceAll('\n', ' ').trim();
  return one.length > 44 ? '${one.substring(0, 44)}…' : one;
}

/// Letters, digits or signs: not an icon font's glyph.
final _words = RegExp(r'[\u0021-\u024f]');

String _px(num v) => v.toStringAsFixed(0);

/// Where [box] can be seen: inside every clip above it, and the window. The
/// cuts are what is taken off it where nothing scrolls that way.
({Rect seen, double cutDown, double cutAcross, double scale}) _seen(
  RenderBox box,
  Rect local,
  Rect window,
) {
  var clip = window;
  var (left, right) = (window.left, window.right);
  var (top, bottom) = (window.top, window.bottom);
  var (down, across) = (false, false);
  RenderObject child = box;
  for (RenderObject? p = box.parent; p != null; p = p.parent) {
    if (p is RenderAbstractViewport) {
      // The private one of SingleChildScrollView has it too.
      final axis = (p as dynamic).axis as Axis;
      if (axis == Axis.vertical) down = true;
      if (axis == Axis.horizontal) across = true;
    }
    final c = p.describeApproximatePaintClip(child);
    if (c != null) {
      final at = MatrixUtils.transformRect(p.getTransformTo(null), c);
      clip = clip.intersect(at);
      if (!across) {
        left = math.max(left, at.left);
        right = math.min(right, at.right);
      }
      if (!down) {
        top = math.max(top, at.top);
        bottom = math.min(bottom, at.bottom);
      }
    }
    child = p;
  }
  final at = MatrixUtils.transformRect(box.getTransformTo(null), local);
  final seen = at.intersect(clip);
  double lost(double from, double to, double a, double b) =>
      math.max(0, a - from) + math.max(0, to - b);
  return (
    seen: seen.isEmpty ? Rect.zero : seen,
    cutDown: down ? 0 : lost(at.top, at.bottom, top, bottom),
    cutAcross: across ? 0 : lost(at.left, at.right, left, right),
    scale: local.height == 0 ? 1 : at.height / local.height,
  );
}

/// Only what is in front: not under an open sheet, nor behind the unlock
/// screen, which hides the app from a screen reader too.
bool _inFront(Element e) {
  var hidden = false;
  BuildContext at = e;
  for (var i = 0; i < 6; i++) {
    final route = ModalRoute.of(at);
    if (route == null) break;
    if (!route.isCurrent) return false;
    final nav = route.navigator;
    if (nav == null) break;
    at = nav.context;
  }
  at.visitAncestorElements((a) {
    final w = a.widget;
    hidden =
        (w is ExcludeSemantics && w.excluding) ||
        (w is IgnorePointer && w.ignoring) ||
        (w is AbsorbPointer && w.absorbing) ||
        (w is ExcludeFocus && w.excluding);
    return !hidden;
  });
  return !hidden;
}

/// Not the field under the code boxes, which is there but never drawn.
bool _drawn(Element e) {
  var drawn = true;
  e.visitAncestorElements((a) {
    final w = a.widget;
    if (w is Opacity && w.opacity == 0) drawn = false;
    return drawn && w is! Scaffold;
  });
  return drawn;
}

bool _takesTaps(Widget w) =>
    (w is GestureDetector && w.onTap != null) ||
    (w is InkResponse && w.onTap != null);

String _name(Element e) {
  String? found;
  void look(Element c) {
    if (found != null) return;
    final w = c.widget;
    if (w is Semantics && (w.properties.label ?? '').trim().isNotEmpty) {
      found = w.properties.label;
    } else if (w is RichText && w.text.toPlainText().trim().length > 1) {
      found = w.text.toPlainText();
    }
    if (found == null) c.visitChildren(look);
  }

  e.visitAncestorElements((a) {
    final w = a.widget;
    if (w is Semantics &&
        w.properties.namesRoute != true &&
        (w.properties.label ?? '').trim().isNotEmpty) {
      found = w.properties.label;
    }
    return found == null && w is! Scaffold && !_takesTaps(w);
  });
  if (found == null) look(e);
  return _short(found ?? '${e.widget.runtimeType}');
}

/// One walk down one screen at one size: [step] at every stop, then [end].
class Walk {
  Walk(this.tester, {required this.least});
  final WidgetTester tester;

  /// The least a finger needs: 44 on iPhone, 48 on Android.
  final double least;

  final _all = <Element, String>{};
  final _reached = <Element>{};
  final _biggest = <Element, Size>{};

  double get _dpr => tester.view.devicePixelRatio;
  Rect get _window => Offset.zero & tester.view.physicalSize / _dpr;

  List<Finding> step() => [..._controls(), ..._text(), ..._spoken()];

  /// With a row scrolled along: only what can be reached there.
  void along() => _controls();

  List<Finding> _controls() {
    final out = <Finding>[];
    final here = <(Element, Rect)>[];
    for (final e in find.byWidgetPredicate(_takesTaps).evaluate()) {
      final box = e.renderObject;
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      if (box.size.isEmpty || !_inFront(e)) continue;
      // One control can be several of these, one in another: the outermost
      // that a tap reaches is the control.
      var inner = false;
      e.visitAncestorElements((a) {
        inner = _takesTaps(a.widget) && a.renderObject is RenderBox;
        // The field itself is a control, not what it is made of.
        if (a.widget is TextField) return !(inner = true);
        // A page that puts the keyboard away is no control.
        if (inner && _wholePage(a.renderObject! as RenderBox)) inner = false;
        return !inner && a.widget is! Scaffold;
      });
      if (inner || _wholePage(box)) continue;
      final name = _all[e] ??= _name(e);
      final s = _seen(box, Offset.zero & box.size, _window);
      if (s.seen.width < 1 || s.seen.height < 1) continue;
      final hit = tester
          .hitTestOnBinding(s.seen.center)
          .path
          .any((x) => x.target == box);
      if (!hit) continue;
      here.add((e, s.seen));
      final was = _biggest[e];
      _biggest[e] = Size(
        math.max(was?.width ?? 0, s.seen.width),
        math.max(was?.height ?? 0, s.seen.height),
      );
      if (s.seen.height >= math.min(least, box.size.height) - 0.5 &&
          s.seen.width >= math.min(least, box.size.width) - 0.5) {
        _reached.add(e);
      }
      final (w, h) = (box.size.width * s.scale, box.size.height * s.scale);
      if (w < least - 0.5 || h < least - 0.5) {
        // Flutter's own buttons take touches 48 around what they draw.
        var padded = false;
        e.visitAncestorElements((a) {
          padded = a.widget is ButtonStyleButton || a.widget is IconButton;
          return !padded && a.widget is! Scaffold;
        });
        if (!padded) {
          out.add(Finding(Fault.small, name, '${_px(w)} x ${_px(h)}'));
        }
      }
    }
    for (var i = 0; i < here.length; i++) {
      for (var j = i + 1; j < here.length; j++) {
        final o = here[i].$2.intersect(here[j].$2);
        if (o.width < 8 || o.height < 8) continue;
        out.add(
          Finding(
            Fault.overlap,
            '${_all[here[i].$1]} / ${_all[here[j].$1]}',
            'controls, by ${_px(o.width)} x ${_px(o.height)}',
          ),
        );
      }
    }
    return out;
  }

  bool _wholePage(RenderBox b) {
    final v = tester.view.physicalSize / _dpr;
    return b.size.width > v.width * 0.9 && b.size.height > v.height * 0.6;
  }

  List<Finding> _text() {
    final out = <Finding>[];
    final lines = <(RenderParagraph, String, Rect)>[];
    for (final e in find.byType(RichText).evaluate()) {
      final p = e.renderObject;
      if (p is! RenderParagraph || !p.attached || !p.hasSize) continue;
      if (!_inFront(e) || !_drawn(e)) continue;
      final text = p.text.toPlainText(
        includeSemanticsLabels: false,
        includePlaceholders: false,
      );
      if (!_words.hasMatch(text)) continue;
      final name = _short(text);
      final s = _seen(p, Offset.zero & p.size, _window);
      final whole = _seen(p, Offset.zero & p.textSize, _window);
      final ellipsis = p.overflow == TextOverflow.ellipsis;
      final line = p.getMaxIntrinsicHeight(double.infinity);
      if (s.cutAcross > 1 || s.cutDown > line * 0.25) {
        out.add(
          Finding(
            Fault.cut,
            name,
            '${_px(s.cutAcross)} across, ${_px(s.cutDown)} down',
          ),
        );
      } else if (p.textSize.height - p.size.height > line * 0.25) {
        final more = p.textSize.height - p.size.height;
        out.add(Finding(Fault.cut, name, '${_px(more)} more than its box'));
      } else if (p.didExceedMaxLines && !ellipsis) {
        out.add(Finding(Fault.cut, name, 'more than ${p.maxLines} lines'));
      }
      if (p.didExceedMaxLines && ellipsis) {
        final share =
            p.size.width *
            (p.maxLines ?? 1) /
            p.getMaxIntrinsicWidth(double.infinity);
        // A name longer than any real one is there to be cut.
        if (share < 0.45 && text.length < 40) {
          out.add(Finding(Fault.short, name, '${_px(share * 100)}% shows'));
        }
      }
      final style = _style(p.text);
      if (style?.fontSize case final size?) {
        final drawn = p.textScaler.scale(size) * whole.scale;
        if (drawn < 9) {
          out.add(Finding(Fault.tiny, name, '${drawn.toStringAsFixed(1)} px'));
        }
      }
      for (final w in RegExp(r'\S+').allMatches(text)) {
        if (w.end - w.start < 3 || w[0]!.contains(RegExp(r'[-/@._]'))) continue;
        final tops = {
          for (final b in p.getBoxesForSelection(
            TextSelection(baseOffset: w.start, extentOffset: w.end),
          ))
            // Letters can hang under their line: by the middle.
            if ((b.top + b.bottom) / 2 < p.size.height) b.top.round(),
        };
        if (tops.length > 1) {
          out.add(Finding(Fault.broken, w[0]!, 'in "$name"'));
        }
      }
      if (s.seen.width < 2 || s.seen.height < 2) continue;
      for (final b in p.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
      )) {
        final r = _seen(p, b.toRect(), _window).seen;
        // The letters themselves, without the room over and under them.
        if (r.width > 2 && r.height > 2) {
          lines.add((
            p,
            name,
            Rect.fromLTRB(
              r.left,
              r.top + r.height * 0.22,
              r.right,
              r.bottom - r.height * 0.22,
            ),
          ));
        }
      }
    }
    final said = <String>{};
    for (var i = 0; i < lines.length; i++) {
      for (var j = i + 1; j < lines.length; j++) {
        if (identical(lines[i].$1, lines[j].$1)) continue;
        final (a, b) = (lines[i].$3, lines[j].$3);
        final o = a.intersect(b);
        if (o.width < 2 ||
            o.height < math.max(2, 0.15 * math.min(a.height, b.height))) {
          continue;
        }
        final what = '${lines[i].$2} / ${lines[j].$2}';
        if (said.add(what)) {
          out.add(
            Finding(
              Fault.overlap,
              what,
              'words, by ${_px(o.width)} x ${_px(o.height)}',
            ),
          );
        }
      }
    }
    return out;
  }

  List<Finding> _spoken() {
    final out = <Finding>[];
    SemanticsNode? was;
    for (final n in tester.semantics.simulatedAccessibilityTraversal()) {
      final d = n.getSemanticsData();
      final f = d.flagsCollection;
      if (f.isHidden || d.label == 'Scrim') continue;
      final words = [
        d.label,
        d.value,
        d.hint,
        d.tooltip,
      ].where((s) => s.trim().isNotEmpty).join(' ');
      final tap = d.hasAction(SemanticsAction.tap);
      if (tap && words.isEmpty) {
        out.add(Finding(Fault.unnamed, 'a control', _px(n.rect.width)));
      }
      final has =
          f.isButton ||
          f.isLink ||
          f.isTextField ||
          f.isSlider ||
          f.isToggled != ui.Tristate.none ||
          f.isChecked != ui.CheckedState.none ||
          f.isSelected != ui.Tristate.none;
      if (tap && !has && words != 'Dismiss') {
        out.add(Finding(Fault.role, _short(words), 'can be pressed'));
      }
      final parts = d.label.split('\n').where((l) => l.trim().isNotEmpty);
      if (parts.toSet().length < parts.length) {
        out.add(Finding(Fault.twice, _short(d.label), 'in one label'));
      }
      if (was != null) {
        final before = was.getSemanticsData().label.trim();
        if (before.length > 2 && before == d.label.trim()) {
          out.add(Finding(Fault.twice, _short(before), 'one after the other'));
        }
        final (a, b) = (_at(was), _at(n));
        // Back up the page, in the same column.
        if (b.bottom < a.top - 4 &&
            b.left < a.right &&
            a.left < b.right &&
            a.height > 0) {
          out.add(
            Finding(
              Fault.order,
              '${_short(before)} > ${_short(d.label)}',
              '${_px(a.top)} then ${_px(b.top)}',
            ),
          );
        }
      }
      was = n;
    }
    return out;
  }

  Rect _at(SemanticsNode n) {
    var r = n.rect;
    if (n.parentSemanticsClipRect case final c?) r = r.intersect(c);
    for (SemanticsNode? x = n; x != null; x = x.parent) {
      if (x.transform case final t?) r = MatrixUtils.transformRect(t, r);
    }
    return Rect.fromLTRB(
      r.left / _dpr,
      r.top / _dpr,
      r.right / _dpr,
      r.bottom / _dpr,
    );
  }

  /// The controls never seen whole at any stop.
  List<Finding> end() => [
    for (final MapEntry(key: e, value: name) in _all.entries)
      if (e.mounted && !_reached.contains(e))
        Finding(Fault.unreachable, name, switch (_biggest[e]) {
          null => 'never in view',
          final s => 'at most ${_px(s.width)} x ${_px(s.height)} in view',
        }),
  ];
}

TextStyle? _style(InlineSpan s) {
  TextStyle? found;
  s.visitChildren((c) {
    if (c is TextSpan && (c.text ?? '').trim().isNotEmpty) {
      found = c.style ?? s.style;
      if (found?.fontSize == null) found = s.style?.merge(found);
    }
    return found == null;
  });
  return found ?? s.style;
}

double _ratio(Color a, Color b) {
  final (x, y) = (a.computeLuminance(), b.computeLuminance());
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

/// Text under 4.5:1 against what is really drawn behind it, and 3:1 from
/// 24 px, or 18.7 bold (WCAG 1.4.3). A control that is off may be fainter.
Future<List<Finding>> faintText(WidgetTester tester) async {
  final view = tester.binding.renderViews.first;
  final dpr = tester.view.devicePixelRatio;
  final size = tester.view.physicalSize;
  late final ByteData px;
  late final int across;
  await tester.runAsync(() async {
    // The view's own layer is in physical pixels already.
    final layer = view.debugLayer! as OffsetLayer;
    final image = await layer.toImage(Offset.zero & size);
    across = image.width;
    px = (await image.toByteData())!;
    image.dispose();
  });
  final out = <Finding>[];
  for (final e in find.byType(RichText).evaluate()) {
    final p = e.renderObject;
    if (p is! RenderParagraph || !p.attached || !p.hasSize) continue;
    if (!_inFront(e) || !_drawn(e)) continue;
    final text = p.text.toPlainText(includePlaceholders: false).trim();
    if (!_words.hasMatch(text)) continue;
    final style = _style(p.text);
    // The code boxes draw what their see-through field holds.
    if (style?.color == null || style!.color!.a < 0.05) continue;
    var alpha = 1.0;
    var off = false;
    e.visitAncestorElements((a) {
      final w = a.widget;
      if (w is Opacity) alpha *= w.opacity;
      if (w is Semantics && (w.properties.enabled == false)) {
        off = true;
      }
      if (w is ButtonStyleButton && !w.enabled) off = true;
      if (w is ListTile && !w.enabled) off = true;
      return w is! Scaffold;
    });
    if (off) continue;
    final s = _seen(p, Offset.zero & p.size, Offset.zero & size / dpr).seen;
    if (s.width < 3 || s.height < 6) continue;
    // Most of a line of text is what is behind it.
    final seen = <int, int>{};
    for (var y = (s.top * dpr).ceil(); y < s.bottom * dpr; y += 2) {
      for (var x = (s.left * dpr).ceil(); x < s.right * dpr; x += 2) {
        final at = (y * across + x) * 4;
        if (x < 0 || y < 0 || at + 3 >= px.lengthInBytes || x >= across) {
          continue;
        }
        final rgb = px.getUint32(at) >> 8;
        seen[rgb] = (seen[rgb] ?? 0) + 1;
      }
    }
    if (seen.isEmpty) continue;
    final most = seen.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    final back = Color(0xFF000000 | most);
    final ink = style.color!;
    final front = Color.alphaBlend(ink.withValues(alpha: ink.a * alpha), back);
    final drawn = (style.fontSize ?? 14);
    final bold = (style.fontWeight?.value ?? 400) >= 700;
    final least = drawn >= 24 || (bold && drawn >= 18.7) ? 3.0 : 4.5;
    final ratio = _ratio(front, back);
    if (ratio < least - 0.005) {
      out.add(
        Finding(Fault.faint, _short(text), '${ratio.toStringAsFixed(2)}:1'),
      );
    }
  }
  return out;
}

/// Down everything that scrolls, most of a page at a time: [at] each stop.
Future<void> walkDown(
  WidgetTester tester,
  FutureOr<void> Function() at, {
  void Function()? along,
  int most = 40,
}) async {
  List<ScrollableState> all(Axis axis) => [
    for (final e in find.byType(Scrollable).evaluate())
      if (_inFront(e))
        if ((e as StatefulElement).state case final ScrollableState s
            when axisDirectionToAxis(s.axisDirection) == axis &&
                s.position.hasContentDimensions)
          s,
  ];
  for (final s in all(Axis.vertical)) {
    s.position.jumpTo(
      s.axisDirection == AxisDirection.up
          ? s.position.maxScrollExtent
          : s.position.minScrollExtent,
    );
  }
  await tester.pump();
  for (var i = 0; i < most; i++) {
    await at();
    if (along != null) {
      // Rows that scroll along, and lists inside a page that scrolls.
      final within = [
        for (final s in all(Axis.vertical))
          if (Scrollable.maybeOf(s.context, axis: Axis.vertical) != null) s,
      ];
      for (final s in [...all(Axis.horizontal), ...within]) {
        final p = s.position;
        if (p.maxScrollExtent <= 0 || s.widget.controller is PageController) {
          continue;
        }
        while (p.pixels < p.maxScrollExtent - 0.5) {
          p.jumpTo(
            math.min(p.maxScrollExtent, p.pixels + p.viewportDimension * 0.5),
          );
          await tester.pump();
          along();
        }
        p.jumpTo(p.minScrollExtent);
        await tester.pump();
      }
    }
    var moved = false;
    for (final s in all(Axis.vertical)) {
      if (Scrollable.maybeOf(s.context, axis: Axis.vertical) != null) continue;
      final p = s.position;
      final up = s.axisDirection == AxisDirection.up;
      final to = (p.pixels + (up ? -1 : 1) * p.viewportDimension * 0.55).clamp(
        p.minScrollExtent,
        p.maxScrollExtent,
      );
      if ((to - p.pixels).abs() < 0.5) continue;
      p.jumpTo(to);
      moved = true;
    }
    if (!moved) return;
    await tester.pump();
  }
}
