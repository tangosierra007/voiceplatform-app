import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../features/loaded_list.dart';
import '../theme/app_theme.dart';
import 'vp_controls.dart';
import 'vp_list.dart';

/// A sliver of rows known by their keys that keeps the row being read where it
/// is on the screen when others come or go above it. (Flutter's own keeps the
/// offset from the top, so a new call moved every row down by one.) At the very
/// top it shows what is new, as ever.
class VpKeepingList extends SliverList {
  VpKeepingList({
    super.key,
    required int count,
    required Object Function(int index) idOf,
    required Widget Function(BuildContext context, int index) row,
  }) : super(
         delegate: SliverChildBuilderDelegate(
           (context, i) =>
               KeyedSubtree(key: ValueKey(idOf(i)), child: row(context, i)),
           childCount: count,
           findChildIndexCallback: _finder(count, idOf),
         ),
       );

  /// Only asked when the rows change, and then for each one on the screen.
  static int? Function(Key) _finder(int count, Object Function(int) idOf) {
    Map<Object, int>? at;
    return (key) => (at ??= {
      for (var i = count - 1; i >= 0; i--) idOf(i): i,
    })[(key as ValueKey<Object>).value];
  }

  @override
  SliverMultiBoxAdaptorElement createElement() => _KeepingElement(this);
}

class _KeepingElement extends SliverMultiBoxAdaptorElement {
  _KeepingElement(VpKeepingList super.widget)
    : super(replaceMovedChildren: true);

  static SliverMultiBoxAdaptorParentData _at(RenderObject o) =>
      o.parentData! as SliverMultiBoxAdaptorParentData;

  List<(Key?, RenderBox)> get _rows {
    final rows = <(Key?, RenderBox)>[];
    visitChildren((e) {
      final box = e.renderObject;
      if (box is RenderBox && !_at(box).keptAlive) {
        rows.add((e.widget.key, box));
      }
    });
    return rows;
  }

  @override
  void performRebuild() {
    final list = renderObject;
    // Before its first layout it has no rows to keep.
    final top = list.geometry == null ? 0.0 : list.constraints.scrollOffset;
    if (top <= 0) return super.performRebuild();
    final was = [
      for (final (key, box) in _rows)
        if (_at(box).layoutOffset case final offset? when box.hasSize)
          (
            key,
            _at(box).index,
            offset,
            offset +
                (list.constraints.axis == Axis.vertical
                    ? box.size.height
                    : box.size.width),
          ),
    ];
    super.performRebuild();
    final now = _rows
      ..sort((a, b) => _at(a.$2).index!.compareTo(_at(b.$2).index!));
    // The first row on the screen that is still there.
    for (final (key, index, offset, end) in was) {
      if (end <= top) continue;
      final i = now.indexWhere((r) => r.$1 == key);
      if (i < 0) continue;
      // Nothing has come or gone above it: rows are built from there again.
      final above = {
        for (final w in was)
          if (w.$3 < offset) w.$1,
      };
      if (_at(now[i].$2).index == index &&
          now.take(i).every((r) => above.contains(r.$1))) {
        return;
      }
      // The layout starts from this row, and puts the others above it again.
      for (final r in now.take(i)) {
        _at(r.$2).layoutOffset = null;
      }
      _at(now[i].$2).layoutOffset = offset;
      list.markNeedsLayout();
      return;
    }
  }
}

/// A list that goes on downwards (or up, [reverse]) for as long as there is
/// more: [onMore] asks for the next page as its last rows come near, one line at
/// the end says that it loads or that it failed, and the row being read stays
/// where it is ([VpKeepingList]).
class VpLongList extends StatelessWidget {
  const VpLongList({
    super.key,
    this.controller,
    this.padding = EdgeInsets.zero,
    this.reverse = false,
    this.header = const [],
    this.footer = const [],
    required this.count,
    required this.idOf,
    required this.row,
    required this.what,
    required this.more,
    required this.failed,
    required this.full,
    required this.onMore,
  });

  final ScrollController? controller;
  final EdgeInsets padding;
  final bool reverse;

  /// Before the rows and after the last one's line, scrolling with them.
  final List<Widget> header;
  final List<Widget> footer;

  final int count;
  final Object Function(int index) idOf;
  final Widget Function(BuildContext context, int index) row;

  /// "calls", for the words at the end.
  final String what;
  final bool more;
  final bool failed;
  final bool full;
  final VoidCallback onMore;

  /// So many rows before the last one the next page is asked for.
  static const _near = 10;

  void _ask(BuildContext context) {
    // A tab that isn't on the screen can wait.
    if (!TickerMode.valuesOf(context).enabled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) onMore();
    });
  }

  @override
  Widget build(BuildContext context) {
    final asks = more && !failed;
    Widget part(EdgeInsets inset, Widget sliver) =>
        SliverPadding(padding: inset, sliver: sliver);
    final sides = EdgeInsets.only(left: padding.left, right: padding.right);
    return CustomScrollView(
      controller: controller,
      reverse: reverse,
      physics: const AlwaysScrollableScrollPhysics(),
      semanticChildCount: count,
      slivers: [
        part(
          sides.copyWith(
            top: reverse ? 0 : padding.top,
            bottom: reverse ? padding.bottom : 0,
          ),
          SliverList.list(children: header),
        ),
        part(
          sides,
          VpKeepingList(
            count: count,
            idOf: idOf,
            row: (context, i) {
              if (asks && i >= count - _near) _ask(context);
              return row(context, i);
            },
          ),
        ),
        part(
          sides.copyWith(
            top: reverse ? padding.top : 0,
            bottom: reverse ? 0 : padding.bottom,
          ),
          SliverList.list(
            children: [
              if (more || full)
                _End(
                  what: what,
                  loads: asks,
                  failed: failed && !full,
                  onShown: asks && count == 0 ? _ask : null,
                  onAgain: onMore,
                ),
              ...footer,
            ],
          ),
        ),
      ],
    );
  }
}

/// The line under the last row, while there is more than that.
class _End extends StatelessWidget {
  const _End({
    required this.what,
    required this.loads,
    required this.failed,
    required this.onShown,
    required this.onAgain,
  });
  final String what;
  final bool loads;
  final bool failed;
  final void Function(BuildContext context)? onShown;
  final VoidCallback onAgain;

  @override
  Widget build(BuildContext context) {
    // With no rows to come near the end: none of what is here shows.
    onShown?.call(context);
    final c = context.vp;
    return ConstrainedBox(
      // The same height in turn, so that nothing moves.
      constraints: const BoxConstraints(minHeight: 64),
      child: Center(
        child: loads
            ? Semantics(
                label: 'Loading older $what',
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: c.textMuted,
                  ),
                ),
              )
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Semantics(
                      // Said, or the spinner is just gone.
                      liveRegion: failed,
                      child: Text(
                        failed
                            ? "Older $what didn't load."
                            : 'Only the newest ${LoadedList.most} $what are here.',
                        textAlign: TextAlign.center,
                        style: vpMuted(context, size: 13, line: 18),
                      ),
                    ),
                    if (failed) VpLink('Try again', size: 13, onTap: onAgain),
                  ],
                ),
              ),
      ),
    );
  }
}
