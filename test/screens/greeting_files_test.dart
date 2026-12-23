// No greeting recording stays in the app's cache once its sheet has
// closed, after a sign-out, or after the app was killed while recording.
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';

/// The plugin's recorder, writing a real file.
class _Rec implements AudioRecorder {
  final log = <String>[];
  String? path;
  Completer<void>? holdStart;
  Completer<void>? holdStop;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    final hold = holdStart;
    if (hold != null) await hold.future;
    log.add('start');
    this.path = path;
    File(path).writeAsStringSync('voice');
  }

  @override
  Future<String?> stop() async {
    log.add('stop');
    await holdStop?.future;
    return path;
  }

  /// Leaves the file, as a plugin that failed to delete it would.
  @override
  Future<void> cancel() async => log.add('cancel');

  @override
  Future<void> dispose() async => log.add('dispose');

  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('greeting'));
  tearDown(() => dir.deleteSync(recursive: true));
  List<String> left() => [
    for (final f in dir.listSync(recursive: true))
      if (f is File) f.uri.pathSegments.last,
  ]..sort();

  group('the device recorder', () {
    test('closed while recording: the file goes', () async {
      final rec = _Rec();
      final r = DeviceGreetingRecorder(recorder: rec, cacheDir: dir);
      await r.start();
      expect(left().single, matches(r'^greeting-\d+\.m4a$'));
      await r.dispose();
      expect(left(), isEmpty);
      expect(rec.log, ['start', 'cancel', 'dispose']);
    });

    test('closed while starting: the file goes once it has', () async {
      final rec = _Rec()..holdStart = Completer<void>();
      final r = DeviceGreetingRecorder(recorder: rec, cacheDir: dir);
      unawaited(r.start());
      await pumpEventQueue();
      final closed = r.dispose();
      rec.holdStart!.complete();
      await closed;
      expect(left(), isEmpty);
      expect(rec.log, ['start', 'cancel', 'dispose']);
    });

    test('stopped while starting: it stops, and hands over the file', () async {
      final rec = _Rec()..holdStart = Completer<void>();
      final r = DeviceGreetingRecorder(recorder: rec, cacheDir: dir);
      unawaited(r.start());
      await pumpEventQueue();
      final stopped = r.stop();
      rec.holdStart!.complete();
      expect((await stopped)!.existsSync(), isTrue);
      expect(rec.log, ['start', 'stop']);
    });

    test('a file handed over is left to whoever has it', () async {
      final rec = _Rec();
      final r = DeviceGreetingRecorder(recorder: rec, cacheDir: dir);
      await r.start();
      final f = await r.stop();
      await r.dispose();
      expect(f!.existsSync(), isTrue);
      expect(rec.log, ['start', 'stop', 'dispose']);
    });
  });

  test(
    'leftovers: only greeting recordings, whatever is beside them',
    () async {
      for (final n in ['greeting-1.m4a', 'greeting-22.m4a', 'other.m4a']) {
        File('${dir.path}/$n').writeAsStringSync('x');
      }
      File('${dir.path}/greeting-notes.txt').writeAsStringSync('x');
      Directory('${dir.path}/greeting-3.m4a').createSync();
      await deleteLeftoverGreetings(cacheDir: dir);
      expect(left(), ['greeting-notes.txt', 'other.m4a']);
      // No folder at all is fine.
      await deleteLeftoverGreetings(cacheDir: Directory('${dir.path}/none'));
    },
  );

  test('signing out runs it', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    expect(c.read(localDataWipersProvider), contains(deleteLeftoverGreetings));
  });
}
