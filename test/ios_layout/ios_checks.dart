// What every screen is checked for, on every size. Each check returns plain
// findings; the tests compare them with the known ones.
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/shell/vp_nav_rail.dart';

import 'ios_devices.dart';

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

abstract final class Kind {
  static const overflow = 'overflow';
  static const unsafe = 'under the notch or home indicator';
  static const tapTarget = 'tap target under 44';
  static const cut = 'text cut';
  static const brokenWord = 'word broken';
  static const offSide = 'off the side';
  static const statusBar = 'status bar text';
  static const unlabelled = 'no VoiceOver label';
  static const stretched = 'wider than a phone';
  static const physics = 'no iOS bounce';
  static const wording = 'Android wording';
  static const hidden = 'needs a scroll to see';
  static const heading = 'no heading';
  static const brokenHeading = 'heading broken';
  static const twice = 'read twice';
  static const picked = 'picked row hard to read';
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
        Kind.overflow,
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

String _short(String s) {
  final one = s.replaceAll('\n', ' ').trim();
  return one.length > 48 ? '${one.substring(0, 48)}…' : one;
}

/// Digits and names change with fixtures and time; the fault doesn't.
String _px(double v) => v.toStringAsFixed(1).replaceAll('.0', '');

class _Node {
  _Node(this.data, this.rect, this.upDown, this.sideways);
  final SemanticsData data;

  /// Where it is on the screen; already cut off at the edge of a scroller.
  final Rect rect;

  /// The scroller it is in, up and down or sideways, if any.
  final Rect? upDown;
  final Rect? sideways;

  /// It may be bigger than [rect]: it touches the edge it scrolls past.
  /// Everything is scrolled to one end, so the other edge is where it is cut.
  bool cutOff({required bool atEnd}) {
    final v = upDown, h = sideways;
    if (v != null) {
      if (!atEnd && rect.bottom >= v.bottom - 0.5) return true;
      if (atEnd && rect.top <= v.top + 0.5) return true;
    }
    return h != null && rect.right >= h.right - 0.5;
  }

  String get label {
    final d = data;
    final l = [
      d.label,
      d.hint,
      d.tooltip,
      d.value,
    ].firstWhere((s) => s.trim().isNotEmpty, orElse: () => '');
    return _short(l);
  }

  bool get control =>
      data.hasAction(SemanticsAction.tap) ||
      data.hasAction(SemanticsAction.longPress);
}

List<_Node> _nodes(WidgetTester tester) {
  final out = <_Node>[];
  final dpr = tester.view.devicePixelRatio;
  void walk(SemanticsNode n, Matrix4 parent, Rect? upDown, Rect? sideways) {
    final m = n.transform == null
        ? parent
        : (parent.clone()..multiply(n.transform!));
    final px = MatrixUtils.transformRect(m, n.rect);
    final rect = Rect.fromLTRB(
      px.left / dpr,
      px.top / dpr,
      px.right / dpr,
      px.bottom / dpr,
    );
    final data = n.getSemanticsData();
    if (data.flagsCollection.isHidden) return;
    final vertical =
        data.hasAction(SemanticsAction.scrollUp) ||
        data.hasAction(SemanticsAction.scrollDown);
    final across =
        data.hasAction(SemanticsAction.scrollLeft) ||
        data.hasAction(SemanticsAction.scrollRight);
    if (!n.isMergedIntoParent) out.add(_Node(data, rect, upDown, sideways));
    n.visitChildren((c) {
      walk(c, m, vertical ? rect : upDown, across ? rect : sideways);
      return true;
    });
  }

  final root = tester
      .binding
      .renderViews
      .first
      .owner!
      .semanticsOwner!
      .rootSemanticsNode!;
  walk(root, Matrix4.identity(), null, null);
  return out;
}

/// Controls the notch, Dynamic Island or home indicator would sit on.
/// Something that scrolls may pass under the home indicator, as iOS lists
/// do; at the end of its scroll ([atEnd]) it must be clear.
List<Finding> unsafeControls(
  WidgetTester tester,
  IosDevice d, {
  required bool atEnd,
}) {
  final out = <Finding>[];
  for (final n in _nodes(tester)) {
    if (!n.control || n.label == 'Scrim') continue;
    final r = n.rect;
    // The whole screen (a barrier) is not a control to reach.
    if (r.height > d.height * 0.8 && r.width > d.width * 0.8) {
      continue;
    }
    void add(String where, double by) {
      if (by > 0.5) {
        out.add(Finding(Kind.unsafe, n.label, '$where by ${_px(by)}'));
      }
    }

    final scrolls = n.upDown != null;
    if (!scrolls || !atEnd) add('top', d.top - r.top);
    if (!scrolls || atEnd) add('bottom', r.bottom - (d.height - d.bottom));
    // A row of filters may run under the side it scrolls to.
    if (n.sideways != null) continue;
    add('left', d.left - r.left);
    add('right', r.right - (d.width - d.right));
  }
  return out;
}

/// Tappable things VoiceOver knows about, and ones only a finger finds.
List<Finding> smallTargets(WidgetTester tester, {required bool atEnd}) {
  final out = <Finding>[];
  bool small(Size s) => s.width < 43.99 || s.height < 43.99;
  String dims(Size s) => '${_px(s.width)} x ${_px(s.height)}';
  for (final n in _nodes(tester)) {
    if (!n.control || n.label == 'Scrim' || n.cutOff(atEnd: atEnd)) continue;
    if (n.data.flagsCollection.isTextField) continue;
    if (small(n.rect.size)) {
      out.add(Finding(Kind.tapTarget, n.label, dims(n.rect.size)));
    }
  }
  // The touch area itself, which can be smaller than what VoiceOver outlines.
  // Flutter's own buttons take touches 48 high around what they draw.
  bool taps(Widget w) =>
      (w is GestureDetector && w.onTap != null) ||
      (w is InkResponse && w.onTap != null);
  for (final e in find.byWidgetPredicate(taps).evaluate()) {
    final box = e.renderObject;
    if (box is! RenderBox || !box.hasSize || !small(box.size)) continue;
    var covered = false;
    e.visitAncestorElements((a) {
      final r = a.renderObject;
      covered =
          a.widget is ButtonStyleButton ||
          a.widget is InkResponse ||
          (taps(a.widget) && r is RenderBox && r.hasSize && !small(r.size));
      return !covered && a.widget is! Scaffold;
    });
    if (covered || out.any((f) => f.detail == dims(box.size))) continue;
    final at = box.localToGlobal(box.size.center(Offset.zero));
    if (!tester.hitTestOnBinding(at).path.any((x) => x.target == box)) continue;
    out.add(
      Finding(Kind.tapTarget, 'touch area of ${_nearText(e)}', dims(box.size)),
    );
  }
  return out;
}

String _nearText(Element e) {
  String? found;
  void look(Element c) {
    if (found != null) return;
    final w = c.widget;
    if (w is RichText) found = _short(w.text.toPlainText());
    c.visitChildren(look);
  }

  look(e);
  if (found != null) return found!;
  e.visitAncestorElements((a) {
    final w = a.widget;
    if (w is Semantics && (w.properties.label ?? '').isNotEmpty) {
      found = _short(w.properties.label!);
    }
    return found == null;
  });
  return found ?? '${e.widget.runtimeType}';
}

/// How much of a last line can go before a letter does: the space under the
/// baseline, unless something hangs into it.
double _spare(RenderParagraph p, String text) =>
    !text.contains(RegExp(r'[\ngjpqy,;()Q]'))
    ? 0.2 * p.getMaxIntrinsicHeight(1e5)
    : 0.5;

bool _isHeading(Element e) {
  var found = false;
  e.visitAncestorElements((a) {
    final w = a.widget;
    found = w is Semantics && w.properties.header == true;
    return !found && w is! Scaffold;
  });
  return found;
}

/// A row that gives the same words in its label and in its text.
List<Finding> readTwice(WidgetTester tester) => [
  for (final n in _nodes(tester))
    if (n.data.label.split('\n').where((l) => l.trim().isNotEmpty).toList()
        case final lines when lines.toSet().length < lines.length)
      Finding(Kind.twice, _short(lines.first), 'label "${n.label}"'),
];

/// The picked row of a sheet against what it lies on: 4.5:1
/// (APP_DESIGN_SCOPE, Checks for every app screen PR).
List<Finding> pickedRows(WidgetTester tester) {
  final out = <Finding>[];
  final rows = find.byWidgetPredicate((w) => w is ListTile && w.selected);
  for (final row in rows.evaluate()) {
    Color? under;
    row.visitAncestorElements((a) {
      final w = a.widget;
      if (w is Material && w.type != MaterialType.transparency) under = w.color;
      return under == null;
    });
    final words =
        find
                .descendant(
                  of: find.byElementPredicate((e) => e == row),
                  matching: find.byType(RichText),
                )
                .evaluate()
                .first
                .widget
            as RichText;
    final (a, b) = (
      words.text.style!.color!.computeLuminance(),
      under!.computeLuminance(),
    );
    final ratio = (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
    if (ratio < 4.5) {
      out.add(
        Finding(
          Kind.picked,
          _short(words.text.toPlainText()),
          '${ratio.toStringAsFixed(2)}:1',
        ),
      );
    }
  }
  return out;
}

/// Text that loses letters with no ellipsis, breaks inside a word, or runs
/// past the side of the screen.
List<Finding> badText(WidgetTester tester, IosDevice d) {
  final out = <Finding>[];
  for (final e in find.byType(RichText).evaluate()) {
    final p = e.renderObject;
    if (p is! RenderParagraph || !p.attached || !p.hasSize) continue;
    final text = p.text.toPlainText(
      includeSemanticsLabels: false,
      includePlaceholders: false,
    );
    if (text.trim().isEmpty) continue;
    final name = _short(text);
    final ellipsis = p.overflow == TextOverflow.ellipsis;
    if (p.didExceedMaxLines && !ellipsis) {
      out.add(Finding(Kind.cut, name, 'more than ${p.maxLines} lines'));
    } else if (!ellipsis &&
        (p.textSize.height - p.size.height > _spare(p, text) ||
            p.textSize.width > p.size.width + 0.5)) {
      out.add(
        Finding(
          Kind.cut,
          name,
          'text ${_px(p.textSize.width)} x ${_px(p.textSize.height)} in '
          '${_px(p.size.width)} x ${_px(p.size.height)}',
        ),
      );
    }
    if (p.softWrap && p.textSize.height > p.getMaxIntrinsicHeight(1e5) * 1.5) {
      for (final w in RegExp(r'\S+').allMatches(text)) {
        if (w.end - w.start < 3 || w[0]!.contains(RegExp(r'[-/@.]'))) continue;
        final boxes = p.getBoxesForSelection(
          TextSelection(baseOffset: w.start, extentOffset: w.end),
        );
        if (boxes.map((b) => b.top.round()).toSet().length > 1) {
          // Only where the ellipsis hasn't already ended the text.
          if (boxes.last.bottom <= p.size.height + 0.5) {
            out.add(
              Finding(
                _isHeading(e) ? Kind.brokenHeading : Kind.brokenWord,
                w[0]!,
                'in "$name"',
              ),
            );
          }
        }
      }
    }
    final at = MatrixUtils.transformRect(
      p.getTransformTo(null),
      Offset.zero & p.size,
    );
    var sideways = false;
    e.visitAncestorElements((a) {
      final w = a.widget;
      if (w is Scrollable &&
          axisDirectionToAxis(w.axisDirection) == Axis.horizontal) {
        sideways = true;
      }
      return !sideways;
    });
    final off = [
      // Logical pixels already.
      -at.left,
      at.right - d.width,
    ].reduce((a, b) => a > b ? a : b);
    if (!sideways && off > 0.5) {
      out.add(Finding(Kind.offSide, name, 'by ${_px(off)}'));
    }
  }
  return out;
}

/// The status bar's text must be light on a dark top and dark on a light one.
List<Finding> statusBar({required bool darkTop}) {
  final got = SystemChrome.latestStyle?.statusBarBrightness;
  final want = darkTop ? Brightness.dark : Brightness.light;
  return [
    if (got != want)
      Finding(
        Kind.statusBar,
        darkTop ? 'dark text on a dark screen' : 'light text on a light screen',
        'bar set for a ${got?.name ?? 'default'} background',
      ),
  ];
}

/// A control VoiceOver can only call "button" or read by its value.
List<Finding> unlabelled(WidgetTester tester) => [
  for (final n in _nodes(tester))
    if (n.data.flagsCollection.isTextField
        ? '${n.data.label}${n.data.hint}'.trim().isEmpty
        : n.control && n.label.isEmpty)
      Finding(
        Kind.unlabelled,
        n.data.flagsCollection.isTextField
            ? 'field holding "${_short(n.data.value)}"'
            : 'a control',
        '${_px(n.rect.width)} x ${_px(n.rect.height)}',
      ),
];

/// The controls that must be in view as the screen opens.
List<Finding> notAtOnce(WidgetTester tester, List<String> labels) {
  final nodes = _nodes(tester);
  return [
    for (final l in labels)
      if (!nodes.any(
        (n) =>
            n.data.label.split('\n').first == l &&
            n.rect.height > 1 &&
            !n.cutOff(atEnd: false),
      ))
        Finding(Kind.hidden, l, 'below the fold'),
  ];
}

List<Finding> noHeading(WidgetTester tester) => [
  if (!_nodes(tester).any(
    (n) => n.data.flagsCollection.isHeader && n.data.label.trim().isNotEmpty,
  ))
    // Not const: each size keeps its own.
    // ignore: prefer_const_constructors
    Finding(Kind.heading, 'the page', 'nothing for the rotor'),
];

/// "Screens without a wide artboard stay centred at phone width"
/// (APP_DESIGN_SCOPE, Screen sizes).
List<Finding> stretched(WidgetTester tester, IosDevice d) {
  // In a tab the page is what is right of the rail.
  final rail = find.byType(VpNavRail);
  final from = rail.evaluate().isEmpty ? 0 : tester.getRect(rail).right;
  Rect? all;
  for (final n in _nodes(tester)) {
    if (n.rect.right <= from + 0.5) continue;
    if (!n.control && !n.data.flagsCollection.isHeader) continue;
    if (n.rect.height > d.height * 0.8) continue;
    all = all == null ? n.rect : all.expandToInclude(n.rect);
  }
  if (all == null || all.width <= 421) return const [];
  return [Finding(Kind.stretched, 'the page', '${_px(all.width)} wide')];
}

/// iOS lists bounce; every up and down scroller must.
List<Finding> stiffScrolling(WidgetTester tester) => [
  for (final s in tester.stateList<ScrollableState>(find.byType(Scrollable)))
    if (axisDirectionToAxis(s.axisDirection) == Axis.vertical &&
        !_bounces(s.position.physics))
      Finding(Kind.physics, 'a scrolling part', '${s.position.physics}'),
];

bool _bounces(ScrollPhysics? p) {
  for (var x = p; x != null; x = x.parent) {
    if (x is BouncingScrollPhysics) return true;
    if (x is NeverScrollableScrollPhysics) return true;
  }
  return false;
}

final _android = RegExp(
  r'android|google|play store|fingerprint|full-screen notif|battery',
  caseSensitive: false,
);

List<Finding> androidWording(WidgetTester tester) => {
  for (final w in tester.widgetList<RichText>(find.byType(RichText)))
    if (_android.hasMatch(w.text.toPlainText())) _short(w.text.toPlainText()),
}.map((t) => Finding(Kind.wording, t, 'shown on iOS')).toList();

/// Takes every up and down scroller in front to its end (or its start). A long
/// list only guesses its end until its last rows are built, so more than once.
Future<void> scrollAll(WidgetTester tester, {required bool toEnd}) async {
  for (var i = 0; i < 5; i++) {
    var moved = false;
    for (final s in tester.stateList<ScrollableState>(
      find.byType(Scrollable),
    )) {
      if (axisDirectionToAxis(s.axisDirection) != Axis.vertical) continue;
      if (!s.position.hasContentDimensions) continue;
      // A reversed list (a conversation) ends at the bottom already.
      final end = s.axisDirection == AxisDirection.up ? !toEnd : toEnd;
      final to = end ? s.position.maxScrollExtent : s.position.minScrollExtent;
      if (i > 0 && (s.position.pixels - to).abs() < 0.5) continue;
      s.position.jumpTo(to);
      moved = true;
    }
    if (!moved) return;
    await tester.pump();
  }
}

/// A finger from the left edge, as iOS's swipe back.
Future<void> swipeBack(WidgetTester tester, {double by = 330}) async {
  final y = tester.view.physicalSize.height / tester.view.devicePixelRatio / 2;
  final g = await tester.startGesture(Offset(4, y));
  for (var i = 0; i < 11; i++) {
    await g.moveBy(Offset(by / 11, 0));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 600));
}

/// Drags use touch, as a finger does.
const finger = PointerDeviceKind.touch;
