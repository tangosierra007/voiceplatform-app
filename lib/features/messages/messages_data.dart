import 'dart:io' show HandshakeException, SocketException;

import 'package:dio/dio.dart' show DioException, DioExceptionType;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../auth/account_cache.dart';
import '../../calls/directory.dart';
import '../../calls/numbers.dart';
import '../../net/api.dart';
import '../../shell/list_detail.dart';
import '../../shell/shell_status.dart';
import '../loaded_list.dart';

/// The SMS lines this user may text from (`GET /messages/lines`). This list,
/// the threads and a thread's messages are kept for the signed-in account
/// only ([AccountCache]).
final smsLinesProvider = FutureProvider.autoDispose<List<SmsLine>>((ref) async {
  if (ref.watch(accessTokenProvider) == null) return const [];
  ref.keepForAccount();
  return ref.watch(appApiProvider).messages.getMessagesLines();
});

/// The line chip picked on Messages; null is All.
final messagesLineProvider = NotifierProvider<MessagesLineNotifier, String?>(
  MessagesLineNotifier.new,
);

class MessagesLineNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? id) => state = id;
}

/// The conversation the person opened: full screen on the phone, beside the
/// list when the window splits ([listDetailMinWidth], about 680 dp). Kept
/// across fold and unfold.
final pickedThreadProvider = NotifierProvider<PickedNotifier, String?>(
  PickedNotifier.new,
);

/// A half-typed reply per conversation, in memory only, so it survives the
/// thread moving between its own page and the pane beside the list. Cleared
/// when it sends and at sign-out.
final threadDraftProvider =
    NotifierProvider.family<ThreadDraftNotifier, String, String>(
      ThreadDraftNotifier.new,
    );

class ThreadDraftNotifier extends Notifier<String> {
  ThreadDraftNotifier(this.threadId);
  final String threadId;

  @override
  String build() => '';

  void set(String text) => state = text;

  /// After a send: takes the sent words off the front of the draft and keeps
  /// anything typed after them meanwhile (in this box, or a new one after a
  /// fold), trimmed at the start. A draft that no longer starts with them,
  /// or carries the last word on ("Yes" to "Yesterday"), was rewritten while
  /// it sent, so it stays as it is.
  void removeSent(String sent) {
    final s = sent.trim();
    if (s.isEmpty) return;
    final now = state.trimLeft();
    if (!now.startsWith(s)) return;
    final rest = now.substring(s.length);
    // Only whole words: "Yes" sent leaves "Yesterday works" alone.
    if (rest.isNotEmpty && !_wordEnd.hasMatch(rest)) return;
    state = rest.trimLeft();
  }

  static final _wordEnd = RegExp(r'^[\s\p{P}\p{S}]', unicode: true);
}

final threadsProvider = FutureProvider.autoDispose.family<ThreadPage, String?>((
  ref,
  lineId,
) async {
  if (ref.watch(accessTokenProvider) == null) {
    return const ThreadPage(items: [], unreadTotal: 0);
  }
  ref.keepForAccount();
  return ref.watch(appApiProvider).messages.getMessagesThreads(lineId: lineId);
});

/// A line's conversations on the phone: [threadsProvider]'s page and the older
/// ones scrolled to.
final loadedThreadsProvider = NotifierProvider.autoDispose
    .family<LoadedThreads, Loaded<Thread>, String?>(LoadedThreads.new);

class LoadedThreads extends LoadedList<Thread> {
  LoadedThreads(this.lineId);
  final String? lineId;

  @override
  ProviderListenable<AsyncValue<List<Thread>>> get newest =>
      threadsProvider(lineId)
          .select((p) => p.whenData((p) => Paged(p.items, p.nextBefore)));

  @override
  Future<List<Thread>> older(String cursor) async {
    final p = await ref
        .read(appApiProvider)
        .messages
        .getMessagesThreads(lineId: lineId, before: cursor);
    return Paged(p.items, p.nextBefore);
  }

  @override
  Future<void> askNewest() {
    ref.invalidate(threadsProvider(lineId));
    return ref.read(threadsProvider(lineId).future);
  }

  @override
  String idOf(Thread item) => item.id;
  @override
  DateTime atOf(Thread item) => item.lastAt;
}

/// A thread's newest messages, oldest first for the screen.
final threadMessagesProvider = FutureProvider.autoDispose
    .family<List<Message>, String>((ref, threadId) async {
      if (ref.watch(accessTokenProvider) == null) return const [];
      ref.keepForAccount();
      return _textsPage(ref.watch(appApiProvider), threadId);
    });

/// In a conversation, in place of a picture. On an iPhone it says what the app
/// can't do, and not that something is still to come: App Review takes that for
/// an unfinished app (2.1).
String get pictureMessageText => defaultTargetPlatform == TargetPlatform.iOS
    ? "Picture message. This app can't show pictures."
    : 'Picture message (not shown yet)';

/// The platform's words for a picture, in the contract's Thread.lastText.
const _pictureLastText = 'Sent a picture message (not shown yet)';

/// The last text in the list of conversations. A text somebody wrote is never
/// changed, only the platform's own words, and only on an iPhone.
String lastTextShown(Thread t) =>
    defaultTargetPlatform == TargetPlatform.iOS &&
        (t.lastText == _pictureLastText ||
            t.lastText == 'You: $_pictureLastText')
    ? t.lastText.replaceFirst(' (not shown yet)', '')
    : t.lastText;

Future<Paged<Message>> _textsPage(
  AppApi api,
  String threadId, {
  String? before,
}) async {
  final p = await api.messages.getMessagesThreadsIdMessages(
    id: threadId,
    before: before,
  );
  return Paged(
    [...p.items]..sort((a, b) => a.at.compareTo(b.at)),
    p.nextBefore,
  );
}

/// A conversation on the phone, newest first: [threadMessagesProvider]'s page
/// and the older ones scrolled to.
final loadedTextsProvider = NotifierProvider.autoDispose
    .family<LoadedTexts, Loaded<Message>, String>(LoadedTexts.new);

class LoadedTexts extends LoadedList<Message> {
  LoadedTexts(this.threadId);
  final String threadId;

  static List<Message> _newestFirst(List<Message> page) =>
      Paged([...page.reversed], nextOf(page));

  @override
  ProviderListenable<AsyncValue<List<Message>>> get newest =>
      threadMessagesProvider(threadId).select((p) => p.whenData(_newestFirst));

  @override
  Future<List<Message>> older(String cursor) async => _newestFirst(
    await _textsPage(ref.read(appApiProvider), threadId, before: cursor),
  );

  @override
  Future<void> askNewest() {
    ref.invalidate(threadMessagesProvider(threadId));
    return ref.read(threadMessagesProvider(threadId).future);
  }

  @override
  String idOf(Message item) => item.id;
  @override
  DateTime atOf(Message item) => item.at;
}

/// Marks the conversations out of date: what is on screen is fetched again
/// now, the rest when it is next opened.
void refreshThreads(Ref ref) {
  ref.invalidate(threadsProvider);
  ref.invalidate(threadMessagesProvider);
}

/// After a send or a read: lists, the thread, the badge.
void refreshMessages(Ref ref) {
  refreshThreads(ref);
  ref.read(liveBadgesProvider.notifier).forget();
  ref.invalidate(meProvider);
}

final messageActionsProvider = Provider<MessageActions>(MessageActions.new);

class MessageActions {
  MessageActions(this._ref);
  final Ref _ref;

  Future<void> markRead(String threadId) async {
    try {
      await _ref
          .read(appApiProvider)
          .messages
          .postMessagesThreadsIdRead(id: threadId);
      _readHere(threadId);
      refreshMessages(_ref);
    } catch (_) {
      // Next time.
    }
  }

  /// An older conversation isn't in the page that is asked for again.
  void _readHere(String threadId) {
    final lines = _ref.read(smsLinesProvider).value ?? const <SmsLine>[];
    for (final line in [null, for (final l in lines) l.id]) {
      final p = loadedThreadsProvider(line);
      if (!_ref.read(p.exists)) continue;
      final t = _ref.read(p).items.where((t) => t.id == threadId).firstOrNull;
      if (t == null || t.unread == 0) continue;
      _ref.read(p.notifier).put(Thread.fromJson({...t.toJson(), 'unread': 0}));
    }
  }

  Future<Message> send({
    required String lineId,
    required String to,
    required String text,
  }) async {
    final Message m;
    try {
      m = await _ref
          .read(appApiProvider)
          .messages
          .postMessagesSend(
            body: SendInput(lineId: lineId, to: to, text: text),
          );
    } catch (e) {
      // To show it, if it did go.
      if (_mayHaveGone(e)) refreshMessages(_ref);
      rethrow;
    }
    refreshMessages(_ref);
    return m;
  }
}

/// The platform may have had the text, and no answer says what became of it: a
/// second send could be a second text. Not when there was no connection (a Wi-Fi
/// sign-in page in between counts as none), or when it was refused: a 4xx, or a
/// 503, which takes nothing on. A 500 can come after the text went, and so can an
/// answer this app can't read.
bool _mayHaveGone(Object e) {
  if (e is! DioException) return true;
  if (e.response?.statusCode case final status?) {
    return status < 400 || (status >= 500 && status != 503);
  }
  return switch (e.type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.badCertificate ||
    DioExceptionType.cancel => false,
    // Only while connecting: dio's adapter gives a later loss another type.
    DioExceptionType.connectionError => e.error is! SocketException,
    _ => e.error is! HandshakeException,
  };
}

/// Under the box when a text failed.
String sendFailedText(Object e) => _mayHaveGone(e)
    ? 'This text may have gone. Check the conversation before you send it '
          'again.'
    : "The text didn't send. Try again.";

// ------------------------------------------------------------- SMS parts

/// The GSM 03.38 default alphabet, and its extension table (two septets).
const _gsm7 =
    '@£\$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !"#¤%&\'()*+,-./0123456789:;<=>?'
    '¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà';
const _gsm7Ext = '^{}\\[~]|€\f';

/// The most parts a text may take; longer is refused before sending.
const maxSmsParts = 10;

@immutable
class SmsCount {
  const SmsCount({
    required this.units,
    required this.parts,
    required this.perPart,
    required this.unicode,
  });

  /// Septets (GSM-7) or UTF-16 code units (UCS-2).
  final int units;
  final int parts;

  /// 160 or 153 (GSM-7), 70 or 67 (UCS-2).
  final int perPart;
  final bool unicode;

  bool get tooLong => parts > maxSmsParts;

  /// Left in this part.
  int get left => parts * perPart - units;
}

/// GSM-7: 160 in one part, 153 a part when split; anything outside it makes
/// the whole text UCS-2: 70, then 67 a part. Split texts are packed part by
/// part as phones send them: an extension character's two septets (an
/// escape and the character) and a surrogate pair's two code units never
/// straddle two parts, so they start the next one.
SmsCount smsCount(String text) {
  final gsmCosts = <int>[];
  var gsm = true;
  for (final ch in text.runes) {
    final s = String.fromCharCode(ch);
    if (_gsm7.contains(s)) {
      gsmCosts.add(1);
    } else if (_gsm7Ext.contains(s)) {
      gsmCosts.add(2);
    } else {
      gsm = false;
      break;
    }
  }
  final costs = gsm
      ? gsmCosts
      : [for (final ch in text.runes) ch > 0xFFFF ? 2 : 1];
  final single = gsm ? 160 : 70;
  final split = gsm ? 153 : 67;
  final units = costs.fold(0, (a, b) => a + b);
  if (units <= single) {
    return SmsCount(
      units: units,
      parts: units == 0 ? 0 : 1,
      perPart: single,
      unicode: !gsm,
    );
  }
  var parts = 1, used = 0;
  for (final c in costs) {
    if (used + c > split) {
      parts++;
      used = c;
    } else {
      used += c;
    }
  }
  return SmsCount(units: units, parts: parts, perPart: split, unicode: !gsm);
}

/// "21 of 160 characters · 1 part", "200 of 306 characters · 2 parts"
/// (FoldMessages; TJ, 2 Nov: both layouts).
String smsCountText(SmsCount c) {
  if (c.parts <= 1) {
    return '${c.units} of ${c.perPart} characters · 1 part';
  }
  if (c.tooLong) {
    return '${c.parts} parts, up to $maxSmsParts. Shorten to send.';
  }
  return '${c.units} of ${c.parts * c.perPart} characters · '
      '${c.parts} parts';
}

/// Who a conversation is with, in the scope's order (TJ, 2 Nov): a
/// colleague, the shared phonebook, the phone's own contact (all matched on
/// the device), then the name the API sends, else the number.
String threadTitle(Thread t, ContactMatcher matcher) =>
    matcher.match(t.number)?.name ??
    (t.name == null || t.name!.isEmpty ? null : t.name) ??
    formatAuNumber(t.number);
