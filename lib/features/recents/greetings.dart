import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpLinphoneEngine;

import '../../engine/engine_provider.dart';
import '../../net/api.dart';
import '../../net/api_log.dart';
import '../../net/retry.dart';
import 'call_safe_audio.dart';

/// The longest greeting the platform takes (contract: up to 2 minutes, 5 MB).
const greetingLimit = Duration(minutes: 2);

/// My three greetings: when I can't answer, when I'm busy, and my name.
final greetingsProvider = FutureProvider.autoDispose<List<Greeting>>((
  ref,
) async {
  if (ref.watch(accessTokenProvider) == null) return const [];
  return ref.keepOnceAnswered(
    ref.watch(appApiProvider).voicemail.getVoicemailGreetings(),
  );
});

/// Records a greeting to a file in the app's cache, as AAC in an M4A
/// container (`audio/mp4`), mono speech quality.
abstract interface class GreetingRecorder {
  Future<void> start();

  /// Stops and returns the file, or null if nothing was recorded.
  Future<File?> stop();
  Future<void> cancel();
  Future<void> dispose();
}

/// The name of every recording: `greeting-<when>.m4a`, in the app's cache.
const _filePrefix = 'greeting-';
const _fileSuffix = '.m4a';

/// Deletes greeting recordings left in the app's cache: the app was killed
/// while one was being made. At start, before any can be recorded, and at
/// sign-out.
Future<void> deleteLeftoverGreetings({Directory? cacheDir}) async {
  try {
    final dir = cacheDir ?? await getTemporaryDirectory();
    await for (final f in dir.list(followLinks: false)) {
      final name = f.uri.pathSegments.last;
      if (f is! File ||
          !name.startsWith(_filePrefix) ||
          !name.endsWith(_fileSuffix)) {
        continue;
      }
      try {
        await f.delete();
      } catch (_) {}
    }
  } catch (_) {
    // No cache folder, or not this platform.
  }
}

/// Run once at start; tests replace it.
final greetingLeftoversProvider = Provider<Future<void> Function()>(
  (ref) => deleteLeftoverGreetings,
);

/// Playing or recording was refused because a call is up.
class CallInProgress implements Exception {
  const CallInProgress();

  @override
  String toString() => 'CallInProgress';
}

/// What a call did to a greeting someone was recording.
enum GreetingCut {
  /// Stopped while they were speaking.
  recording,

  /// Finished, but not saved yet.
  unsaved,
}

/// A greeting a call has just lost, to tell the person about once the tabs
/// are back; null when there is nothing to say.
final greetingCutProvider = NotifierProvider<GreetingCutNotifier, GreetingCut?>(
  GreetingCutNotifier.new,
);

class GreetingCutNotifier extends Notifier<GreetingCut?> {
  @override
  GreetingCut? build() => null;
  void set(GreetingCut? cut) {
    // The app may have closed with the sheet.
    if (ref.mounted) state = cut;
  }
}

class DeviceGreetingRecorder implements GreetingRecorder {
  DeviceGreetingRecorder({AudioRecorder? recorder, this.cacheDir})
    : _rec = recorder ?? AudioRecorder();

  final AudioRecorder _rec;

  /// In place of the app's cache (tests).
  final Directory? cacheDir;

  /// The file being recorded; null once [stop] has handed it over.
  String? _path;
  bool _disposed = false;

  /// The [start] in progress. Whatever ends a recording waits for it: ended
  /// first, it would go on recording with no one to stop it.
  Future<void>? _starting;

  Future<void> _started() async {
    try {
      await _starting;
    } catch (_) {
      // Whoever started it is told.
    }
  }

  @override
  Future<void> start() => _starting = _start();

  Future<void> _start() async {
    final dir = cacheDir ?? await getTemporaryDirectory();
    if (_disposed) throw StateError('closed');
    _path =
        '${dir.path}/$_filePrefix'
        '${DateTime.now().microsecondsSinceEpoch}$_fileSuffix';
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      // [CallSafeGreetingRecorder] looks after the audio session.
      await _rec.ios?.manageAudioSession(false);
    }
    await _rec.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        sampleRate: 16000,
        numChannels: 1,
        bitRate: 48000,
      ),
      path: _path!,
    );
  }

  @override
  Future<File?> stop() async {
    await _started();
    final p = await _rec.stop();
    _path = null;
    return p == null ? null : File(p);
  }

  @override
  Future<void> cancel() async {
    await _started();
    await _rec.cancel();
    _path = null;
  }

  /// Closed while recording (a call took the screen): the file goes.
  @override
  Future<void> dispose() async {
    _disposed = true;
    await _started();
    final p = _path;
    _path = null;
    if (p != null) {
      try {
        await _rec.cancel();
      } catch (_) {}
      try {
        await File(p).delete();
      } catch (_) {
        // Already gone with the cancel.
      }
    }
    await _rec.dispose();
  }
}

/// A call is on the screen that the engine doesn't have yet. iPhone only.
final callsComingProvider = Provider<Stream<void>>((ref) {
  final engine = ref.watch(callEngineProvider);
  return engine is VpLinphoneEngine ? engine.callsComing : const Stream.empty();
});

final greetingRecorderProvider = Provider.autoDispose<GreetingRecorder>((ref) {
  final GreetingRecorder r = defaultTargetPlatform == TargetPlatform.iOS
      ? CallSafeGreetingRecorder(
          DeviceGreetingRecorder(),
          ref.watch(callEngineProvider),
          coming: ref.watch(callsComingProvider),
        )
      : DeviceGreetingRecorder();
  ref.onDispose(r.dispose);
  return r;
});

/// Uploads a recording as the greeting of [kind] (`PUT
/// /voicemail/greetings/{kind}`, `audio/mp4`), then deletes the local file;
/// on failure the file stays for a retry.
typedef GreetingUpload = Future<Greeting> Function(GreetingKind kind, File f);

final greetingUploadProvider = Provider<GreetingUpload>((ref) {
  return (kind, file) async {
    final bytes = await file.readAsBytes();
    final r = await ref
        .read(dioProvider)
        .put<Map<String, Object?>>(
          '/voicemail/greetings/${kind.json}',
          data: Stream.fromIterable([bytes]),
          options: Options(
            contentType: 'audio/mp4',
            headers: {Headers.contentLengthHeader: bytes.length},
          ),
        );
    final g = readAnswer(ref.read(apiLogProvider), r, Greeting.fromJson);
    // Only once it is stored: a failed upload keeps the file so Save can be
    // tried again; the sheet deletes it on Cancel, Record again or close.
    try {
      await file.delete();
    } catch (_) {}
    return g;
  };
});
