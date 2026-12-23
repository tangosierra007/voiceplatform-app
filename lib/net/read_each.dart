/// The entries of a list from the platform, each read on its own, so that one
/// the app can't read (from a newer platform, or a mistake there) doesn't take
/// the whole page with it: it is left out. With entries but none that can be
/// read this fails like any other answer, or a screen would say there is
/// nothing.
///
/// tool/gen_api.dart writes the calls to this into the generated client.
List<T> readEach<T>(
  List<dynamic> list,
  T Function(Map<String, dynamic> json) read,
) => _readEach(list, read, mayGo: false)!;

/// [readEach] for a list the platform may leave out of its answer. With no entry
/// that can be read it counts as left out, and the rest of the answer stays.
List<T>? readEachIfSent<T>(
  List<dynamic>? list,
  T Function(Map<String, dynamic> json) read,
) => list == null ? null : _readEach(list, read, mayGo: true);

/// A list that is told which of its entries were left out: a log's own. Without
/// one nobody is told, as with any other answer that can't be read.
abstract interface class NotesLeftOut {
  /// The entry just read is unreadable, because of [error].
  void leftOut(Object error);

  /// That was the last entry. Not [kept]: the list failed as a whole.
  void done({required bool kept});
}

List<T>? _readEach<T>(
  List<dynamic> list,
  T Function(Map<String, dynamic> json) read, {
  required bool mayGo,
}) {
  final notes = list is NotesLeftOut ? list as NotesLeftOut : null;
  final entries = <T>[];
  (Object, StackTrace)? last;
  for (var i = 0; i < list.length; i++) {
    try {
      entries.add(read(list[i] as Map<String, dynamic>));
    } catch (e, s) {
      last = (e, s);
      notes?.leftOut(e);
    }
  }
  final none = entries.isEmpty && last != null;
  notes?.done(kept: !none || mayGo);
  if (!none) return entries;
  if (mayGo) return null;
  Error.throwWithStackTrace(last.$1, last.$2);
}
