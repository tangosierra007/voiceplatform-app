import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

/// Signing out leaves no crash-report data behind: the scope (user, tags,
/// breadcrumbs) is cleared, and sentry-android's cache folder, where its
/// outbox and unsent envelopes wait (`<cacheDir>/sentry`), is deleted. The
/// SDK makes the folder again when it next needs it.
///
/// iPhone: `<Caches>/io.sentry` (getTemporaryDirectory is Caches there too).
/// Only the files go: sentry-cocoa makes its folders once, at start.
Future<void> clearDiagnosticsOnDevice({Directory? cacheDir}) async {
  try {
    await Sentry.configureScope((s) => s.clear());
  } catch (_) {
    // Not initialised (no DSN): nothing in memory.
  }
  try {
    final base = cacheDir ?? await getTemporaryDirectory();
    final sentry = Directory('${base.path}/sentry');
    if (await sentry.exists()) await sentry.delete(recursive: true);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await _deleteFiles(Directory('${base.path}/io.sentry'));
    }
  } catch (_) {
    // Nothing there, or not this platform.
  }
}

/// Every file under [dir], the folders kept. One that has just been sent and
/// deleted by the SDK doesn't stop the rest.
Future<void> _deleteFiles(Directory dir) async {
  if (!await dir.exists()) return;
  final files = await dir
      .list(recursive: true, followLinks: false)
      .where((f) => f is File)
      .toList();
  for (final f in files) {
    try {
      await f.delete();
    } catch (_) {}
  }
}
