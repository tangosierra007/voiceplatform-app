import 'dart:async';

import 'package:flutter/services.dart';

import 'push_channel.dart';

/// What became of an answer that waited for its call (Swift's `HeldAnswer.What`).
enum VpHeldAnswerNews { waiting, came, failed, cancelled, ended }

/// iPhone: a call answered on iOS's screen that the platform hasn't sent yet. The
/// engine has no such call, and nobody knows yet who it is.
final class VpHeldAnswer {
  const VpHeldAnswer(this.id, this.news, {this.callId});
  final String id;
  final VpHeldAnswerNews news;

  /// The engine's, with [VpHeldAnswerNews.came].
  final String? callId;

  static VpHeldAnswer? read(Object? m) {
    if (m is! Map) return null;
    final news = VpHeldAnswerNews.values.asNameMap()[m['what']];
    final id = m['id'];
    if (news == null || id is! String) return null;
    final callId = m['callId'];
    return VpHeldAnswer(id, news, callId: callId is String ? callId : null);
  }
}

/// Swift's news of them, over `voiceplatform/push`.
class VpHeldAnswers {
  VpHeldAnswers() {
    PushChannel.listen(_channel, 'onHeldAnswer', _on);
  }
  static const _channel = MethodChannel(PushChannel.name);

  /// In step with the engine's own events: a call that came is known here first.
  final _news = StreamController<VpHeldAnswer>.broadcast(sync: true);
  Stream<VpHeldAnswer> get news => _news.stream;

  void _on(Object? arguments) {
    final n = VpHeldAnswer.read(arguments);
    if (n != null) _news.add(n);
  }

  /// What came before anyone listened. Once.
  Future<List<VpHeldAnswer>> take() async {
    try {
      final all = await _channel.invokeMethod<List<Object?>>('takeHeldAnswers');
      return [for (final m in all ?? const []) ?VpHeldAnswer.read(m)];
    } catch (_) {
      return const [];
    }
  }

  /// Hang up.
  Future<void> end(String id) async {
    try {
      await _channel.invokeMethod<void>('endHeldAnswer', id);
    } catch (_) {
      // No native side: there is no call either.
    }
  }

  Future<void> close() async {
    PushChannel.stop(_channel, 'onHeldAnswer', _on);
    await _news.close();
  }
}
