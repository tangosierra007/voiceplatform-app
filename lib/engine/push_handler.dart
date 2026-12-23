import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth.dart';
import '../auth/version.dart';
import '../features/auto_refresh.dart';
import 'phone_extras.dart';

/// Acts on the app's data pushes. They carry no content (APP5): each one
/// only says what to fetch again. A new voicemail or text also moves a badge
/// on the event stream, so [autoRefreshProvider] makes the two one fetch.
final pushHandlerProvider = Provider<void>((ref) {
  final extras = ref.watch(phoneExtrasProvider);

  void handle(VpPushMessage p) {
    switch (p.type) {
      case VpPushType.message:
        ref.read(autoRefreshProvider).ask(const {
          RefreshPart.messages,
          RefreshPart.badges,
        });
      case VpPushType.voicemail:
        ref.read(autoRefreshProvider).ask(const {
          RefreshPart.recents,
          RefreshPart.badges,
        });
      case VpPushType.signedOut:
        unawaited(ref.read(authProvider.notifier).onSignedOutPush());
      case VpPushType.config:
        unawaited(ref.read(appConfigProvider.notifier).check());
    }
  }

  final sub = extras.pushes.listen(handle);
  ref.onDispose(sub.cancel);
  unawaited(
    extras.takePendingPushes().then((list) {
      for (final p in list) {
        handle(p);
      }
    }),
  );
});
