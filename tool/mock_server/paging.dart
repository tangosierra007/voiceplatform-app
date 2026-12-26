// Pages as the platform gives them: `?limit=` (1 to 100, default 50) and
// `?before=` the `nextBefore` of the previous page, newest first.
import 'dart:convert';

typedef Row = Map<String, Object?>;

/// What a cursor stands for, which differs from list to list. The app is told
/// nothing of it.
enum By {
  /// The last row of the page, by its time and id: Recents and conversations. A
  /// row that arrives or goes meanwhile puts none on two pages, and takes none
  /// from both.
  row,

  /// How many rows came before: voicemail and recordings, for now. A new row
  /// between two pages repeats one, and a deleted one skips one.
  position,

  /// The time of the last row: the texts of a conversation. Others of that same
  /// instant are skipped.
  time,
}

/// One page of [rows] (newest first by [at]) and the cursor of the next; null
/// when [limit] isn't allowed. With a [before] that is no cursor of this list it
/// is the first page again.
({List<Row> items, String? next})? pageOf(
  List<Row> rows, {
  String? before,
  int limit = 50,
  String at = 'at',
  By by = By.row,
}) {
  if (limit < 1 || limit > 100) return null;
  DateTime of(Row r) => DateTime.parse('${r[at]}');
  int from(int i) => i < 0 ? rows.length : i;
  final start = switch ((by, _read(before))) {
    (By.position, [final int n]) => n,
    (By.time, [final String time]) when DateTime.tryParse(time) != null => from(
      rows.indexWhere((r) => of(r).isBefore(DateTime.parse(time))),
    ),
    (By.row, [final String time, final Object id])
        when DateTime.tryParse(time) != null =>
      () {
        final t = DateTime.parse(time);
        final last = rows.indexWhere((r) => r['id'] == id && of(r) == t);
        if (last >= 0) return last + 1;
        // Deleted since, or moved up by a newer text.
        return from(rows.indexWhere((r) => !of(r).isAfter(t)));
      }(),
    _ => 0,
  };
  final items = rows.skip(start).take(limit).toList();
  if (items.isEmpty || start + items.length >= rows.length) {
    return (items: items, next: null);
  }
  final cursor = switch (by) {
    By.row => [items.last[at], items.last['id']],
    By.position => [start + items.length],
    By.time => [items.last[at]],
  };
  return (
    items: items,
    next: base64Url.encode(utf8.encode(jsonEncode(cursor))),
  );
}

List<Object?>? _read(String? cursor) {
  try {
    return jsonDecode(utf8.decode(base64Url.decode(cursor!))) as List;
  } catch (_) {
    return null;
  }
}

/// Conversations stop here on a line, for now.
const mostThreads = 500;
