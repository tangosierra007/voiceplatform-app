// The mock server's pages: every row once, whatever comes and goes meanwhile.
import 'package:flutter_test/flutter_test.dart';

import '../../tool/mock_server/paging.dart';

Row row(int id, [int? minute]) => {
  'id': '$id',
  'at': DateTime.utc(
    2026,
    10,
    27,
  ).add(Duration(minutes: minute ?? id)).toIso8601String(),
};

List<String> ids(({List<Row> items, String? next})? p) => [
  for (final r in p!.items) '${r['id']}',
];

void main() {
  test('a new row and a deleted one between two pages', () {
    final rows = [for (var i = 9; i > 0; i--) row(i)];
    final first = pageOf(rows, limit: 4);
    expect(ids(first), ['9', '8', '7', '6']);
    rows
      ..insert(0, row(10))
      ..removeWhere((r) => r['id'] == '6');
    final second = pageOf(rows, before: first!.next, limit: 4);
    expect(ids(second), ['5', '4', '3', '2']);
    final last = pageOf(rows, before: second!.next, limit: 4);
    expect(ids(last), ['1']);
    expect(last!.next, isNull);
  });

  test('rows of the same time are on one page or the next', () {
    final rows = [for (var i = 6; i > 0; i--) row(i, 0)];
    final first = pageOf(rows, limit: 4);
    expect(ids(pageOf(rows, before: first!.next, limit: 4)), ['2', '1']);
  });

  test('by position, a new row repeats one and a deleted one skips one', () {
    final rows = [for (var i = 9; i > 0; i--) row(i)];
    final first = pageOf(rows, limit: 4, by: By.position);
    rows.insert(0, row(10));
    final again = pageOf(rows, before: first!.next, limit: 4, by: By.position);
    expect(ids(again), ['6', '5', '4', '3']);
    rows.removeWhere((r) => int.parse('${r['id']}') > 8);
    final second = pageOf(rows, before: first.next, limit: 4, by: By.position);
    expect(ids(second), ['4', '3', '2', '1']);
  });

  test('by time, others of that instant are skipped', () {
    final rows = [row(5), row(4, 3), row(3), row(2)];
    final first = pageOf(rows, limit: 2, by: By.time);
    expect(ids(pageOf(rows, before: first!.next, limit: 2, by: By.time)), [
      '2',
    ]);
  });

  test(
    'a limit from 1 to 100, 50 by default; no cursor of its own is the first '
    'page',
    () {
      final rows = [for (var i = 200; i > 0; i--) row(i)];
      expect(ids(pageOf(rows)), hasLength(50));
      expect(pageOf(rows, limit: 0), isNull);
      expect(pageOf(rows, limit: 101), isNull);
      for (final by in By.values) {
        expect(ids(pageOf(rows, before: '50', by: by)).first, '200');
      }
    },
  );
}
