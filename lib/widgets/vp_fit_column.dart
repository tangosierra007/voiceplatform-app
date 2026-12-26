import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A page that fits its screen: [VpFitColumn] at least as high as the space
/// it gets, scrolling only when it can't be made to fit.
class VpFitPage extends StatelessWidget {
  const VpFitPage({
    super.key,
    this.side = 0,
    this.stretch = false,
    required this.children,
  }) : _list = false;

  /// A header over a [VpFit.list]. The list fills the screen and scrolls as
  /// ever; in a window too low for both, the page scrolls as well.
  const VpFitPage.list({super.key, required this.children})
    : side = 0,
      stretch = true,
      _list = true;

  /// Left and right of the column.
  final double side;
  final bool stretch;
  final List<Widget> children;
  final bool _list;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      // A tap on the iPhone's status bar is for the list.
      primary: _list ? false : null,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: side),
          child: VpFitColumn(stretch: stretch, children: children),
        ),
      ),
    ),
  );
}

/// A column whose [VpFit] children give up height, each its share, when the
/// whole is higher than the least height it is given. With room to spare
/// they have their full height, and the one that fills takes the rest. So a
/// screen looks as drawn on an ordinary phone, and keeps its controls in
/// view on a small one.
///
/// Children may measure their box (LayoutBuilder), which a Spacer inside
/// IntrinsicHeight doesn't allow.
class VpFitColumn extends MultiChildRenderObjectWidget {
  const VpFitColumn({super.key, this.stretch = false, super.children});

  /// Children as wide as the column; otherwise centred.
  final bool stretch;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFitColumn(stretch);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderFitColumn).stretch = stretch;
}

/// How high a child of [VpFitColumn] is: [most] when there is room, down to
/// [least] when there isn't.
class VpFit extends ParentDataWidget<_FitData> {
  const VpFit({
    super.key,
    this.least,
    required this.most,
    this.fill = false,
    required super.child,
  });

  /// Empty space.
  const VpFit.gap(
    this.most, {
    super.key,
    double this.least = 0,
    this.fill = false,
  }) : super(child: const SizedBox.shrink());

  /// The list of a [VpFitPage.list]: the room left, and enough to use.
  const VpFit.list({super.key, required super.child})
    : least = 120,
      most = 120,
      fill = true;

  /// Null: as high as the child itself, at the text size in use.
  final double? least;
  final double most;

  /// Takes the room nothing else needs. One in a column.
  final bool fill;

  @override
  void applyParentData(RenderObject renderObject) {
    final d = renderObject.parentData! as _FitData;
    if (d.least == least && d.most == most && d.fill == fill) return;
    d
      ..least = least
      ..most = most
      ..fill = fill;
    renderObject.parent?.markNeedsLayout();
  }

  @override
  Type get debugTypicalAncestorWidgetClass => VpFitColumn;
}

/// [children] three to a row (the in-call keypad and controls), [gap] between
/// the rows: children of the page's own [VpFitColumn], so the rows can give
/// way too. With [most], each row is a
/// [VpFit].
List<Widget> vpFitRows(
  List<Widget> children, {
  required Widget gap,
  double? least,
  double? most,
}) {
  Widget row(int from) {
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = from; i < from + 3; i++)
          Expanded(
            child: Center(
              child: i < children.length ? children[i] : const SizedBox(),
            ),
          ),
      ],
    );
    return most == null ? row : VpFit(least: least, most: most, child: row);
  }

  return [
    for (var r = 0; r < children.length; r += 3) ...[if (r > 0) gap, row(r)],
  ];
}

class _FitData extends ContainerBoxParentData<RenderBox> {
  double? least;

  /// Null: a plain child, always its own height.
  double? most;
  bool fill = false;
}

class _RenderFitColumn extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FitData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FitData> {
  _RenderFitColumn(this._stretch);

  bool _stretch;
  set stretch(bool v) {
    if (_stretch == v) return;
    _stretch = v;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FitData) child.parentData = _FitData();
  }

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    final across = BoxConstraints(
      minWidth: _stretch ? width : 0,
      maxWidth: width,
    );
    final children = getChildrenAsList();
    final low = <double>[], high = <double>[];
    for (final c in children) {
      final d = c.parentData! as _FitData;
      var least = d.least;
      if (d.most == null || least == null) {
        c.layout(across, parentUsesSize: true);
        least = c.size.height;
      }
      low.add(least);
      high.add(math.max(least, d.most ?? least));
    }
    double sum(List<double> l) => l.fold(0, (a, b) => a + b);
    final least = sum(low), most = sum(high);
    final room = constraints.minHeight;
    // 1: as drawn. 0: everything that can give has given.
    final share = most <= room
        ? 1.0
        : least >= room
        ? 0.0
        : (room - least) / (most - least);
    var y = 0.0;
    for (final (i, c) in children.indexed) {
      final d = c.parentData! as _FitData;
      if (d.most != null) {
        var h = low[i] + (high[i] - low[i]) * share;
        if (d.fill) h += math.max(0, room - most);
        c.layout(across.tighten(height: h), parentUsesSize: true);
      }
      d.offset = Offset(_stretch ? 0 : (width - c.size.width) / 2, y);
      y += c.size.height;
    }
    // Exactly the room when it fits: a rounding error more, and the page
    // would scroll by it.
    size = constraints.constrain(Size(width, least <= room ? room : y));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}
