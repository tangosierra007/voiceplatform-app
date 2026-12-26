import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../net/api.dart';
import '../../shell/shell_status.dart';
import 'media_player.dart';
import 'recents_data.dart';

/// Whether voicemail plays on the loudspeaker. What is loaded is
/// [mediaOwnerProvider]'s to say.
final voicemailPlayerProvider = NotifierProvider<VoicemailPlayerNotifier, bool>(
  VoicemailPlayerNotifier.new,
);

class VoicemailPlayerNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  MediaPlayer get _player => ref.read(mediaPlayerProvider);
  MediaOwnerNotifier get _owner => ref.read(mediaOwnerProvider.notifier);

  /// Play or pause [m]. Throws when it can't be played, unless by then nobody
  /// waits for it: Recents was left, or another one asked for. A fresh signed URL
  /// each time it is loaded: the URL lasts 5 minutes and the audio is streamed,
  /// never kept (APP8).
  Future<void> toggle(VoicemailMessage m) async {
    final starts = await _owner.toggle(
      'voicemail:${m.id}',
      () async =>
          (await ref
                  .read(appApiProvider)
                  .voicemail
                  .postVoicemailMessagesIdMediaUrl(id: m.id))
              .url,
      speaker: () => state,
    );
    // Heard once it plays. If the server refuses, the counts are already
    // back to what it has, and the message stays new: the next play asks
    // again. Nothing to tell the person while it plays.
    if (starts && !m.heard) {
      unawaited(markHeard(m, heard: true).catchError((Object _) {}));
    }
  }

  Future<void> setSpeaker(bool on) async {
    state = on;
    await _player.setSpeaker(on);
  }

  Future<void> seek(Duration to) => _player.seek(to);

  /// Mark heard or new again. The Recents chip, the box counts and the tab
  /// badge move at once, then follow the server. Throws when the server
  /// refused it, after the counts are back to what the server has.
  Future<void> markHeard(VoicemailMessage m, {required bool heard}) => _counted(
    m,
    heard == m.heard ? 0 : (heard ? -1 : 1),
    () => ref
        .read(appApiProvider)
        .voicemail
        .postVoicemailMessagesIdRead(
          id: m.id,
          body: VoicemailMessagesIdReadRequestBody(heard: heard),
        ),
    heard: heard,
  );

  /// Heard, new again or, with null, deleted: an older message isn't in the page
  /// that is asked for again.
  void _changedHere(VoicemailMessage m, bool? heard) {
    for (final box in [null, m.boxId]) {
      final p = loadedVoicemailProvider(box);
      if (!ref.read(p.exists)) continue;
      final list = ref.read(p.notifier);
      heard == null
          ? list.remove(m.id)
          : list.put(
              VoicemailMessage.fromJson({...m.toJson(), 'heard': heard}),
            );
    }
  }

  /// Delete [m]; a new one takes one off the counts at once. Throws when
  /// the server refused it (the counts are back as the server has them).
  Future<void> delete(VoicemailMessage m) async {
    await _owner.stop('voicemail:${m.id}');
    await _counted(
      m,
      m.heard ? 0 : -1,
      () => ref
          .read(appApiProvider)
          .voicemail
          .postVoicemailMessagesIdDelete(id: m.id),
    );
  }

  /// Applies [delta] to the new counts at once, sends [change], then reads
  /// every count again (history, boxes, messages, `/me`) and drops the
  /// local change: from then on the counts are the server's. Rethrows the
  /// server's refusal, with the local change dropped already.
  Future<void> _counted(
    VoicemailMessage m,
    int delta,
    Future<void> Function() change, {
    bool? heard,
  }) async {
    final pending = ref.read(voicemailPendingProvider.notifier);
    if (delta != 0) pending.add(m.id, m.boxId, delta);
    Object? failed;
    StackTrace? trace;
    try {
      await change();
      pending.ack(m.id);
      _changedHere(m, heard);
    } catch (e, s) {
      failed = e;
      trace = s;
      pending.remove(m.id);
    }
    // What the reads below will include: this change and any other the
    // server took before them (two changes in flight).
    final upTo = pending.mark;
    ref.invalidate(voicemailBoxesProvider);
    ref.invalidate(voicemailMessagesProvider);
    for (final f in RecentsFilter.values) {
      ref.invalidate(historyProvider(f));
    }
    ref.invalidate(callsWithProvider);
    ref.read(liveBadgesProvider.notifier).forget();
    ref.invalidate(meProvider);
    // Said at once: with no network the reads below are tried for 40 seconds.
    // (The API's own Error model hides dart:core's here.)
    if (failed != null) return Future<void>.error(failed, trace);
    await Future.wait<Object?>([
      for (final f in [
        ref.read(historyProvider(RecentsFilter.all).future),
        ref.read(voicemailBoxesProvider.future),
        ref.read(meProvider.future),
      ])
        f.then<Object?>((v) => v, onError: (_) => null),
    ]);
    pending
      ..settle(VoicemailCount.history, upTo: upTo)
      ..settle(VoicemailCount.boxes, upTo: upTo)
      ..remove(m.id);
  }

  /// Recents was left, or what plays has gone from the screen.
  Future<void> leave() => _owner.leave('voicemail');
}
