// A call that arrives while someone records a greeting. The recording
// is lost, so no voice file may stay on the phone, and the person is told
// once the call is over.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/screens/recents/greeting_screen.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

const _stopped =
    "A call stopped your recording, so the greeting wasn't saved. "
    'Record it again.';
const _unsaved =
    'A call came in before you saved your greeting. Record it again.';

/// Writes a real file, as the device recorder does.
class _FileRecorder implements GreetingRecorder {
  _FileRecorder(this.file);
  final File file;
  final log = <String>[];

  @override
  Future<void> start() async {
    log.add('start');
    file.writeAsStringSync('voice');
  }

  @override
  Future<File?> stop() async {
    log.add('stop');
    return file;
  }

  @override
  Future<void> cancel() async {
    log.add('cancel');
    if (file.existsSync()) file.deleteSync();
  }

  @override
  Future<void> dispose() async => log.add('dispose');
}

Future<void> _pump(WidgetTester t) async {
  for (var i = 0; i < 4; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  setUpAll(loadAppFonts);
  late Directory dir;
  late File file;
  late _FileRecorder recorder;
  late FakeCallEngine engine;
  late StreamController<void> comings;

  setUp(() {
    comings = StreamController<void>.broadcast();
    dir = Directory.systemTemp.createTempSync('greeting');
    file = File('${dir.path}/greeting-1.m4a');
    recorder = _FileRecorder(file);
  });
  tearDown(() {
    unawaited(comings.close());
    dir.deleteSync(recursive: true);
  });

  Future<void> open(WidgetTester tester) async {
    usePhone(tester);
    engine = FakeCallEngine(
      outgoing: OutgoingScript.manual,
      registerAfter: Duration.zero,
    );
    await engine.start();
    await tester.pumpWidget(
      await appUnderTest(
        status: null,
        engine: engine,
        recorder: () => recorder,
        comings: comings.stream,
      ),
    );
    await _pump(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(VpTabBar),
        matching: find.text('Recents'),
      ),
    );
    await _pump(tester);
    await tester.tap(find.text('Voicemail 2'));
    await _pump(tester);
    await tester.tap(find.text('Greeting'));
    await _pump(tester);
    await tester.tap(find.textContaining('Record').first);
    await _pump(tester);
    expect(find.byType(RecordGreetingSheet), findsOneWidget);
    expect(file.existsSync(), isTrue);
  }

  testWidgets('recording: the file goes, and the person is told afterwards', (
    tester,
  ) async {
    await open(tester);
    final id = engine.simulateIncoming(remoteNumber: '+61355501200');
    await _pump(tester);
    expect(find.byType(RecordGreetingSheet), findsNothing);
    expect(file.existsSync(), isFalse);
    expect(recorder.log.last, 'dispose');
    expect(find.text(_stopped), findsNothing, reason: 'not over the call');
    engine.remoteHangup(id);
    await _pump(tester);
    expect(find.text(_stopped), findsOneWidget);
    // Once.
    await tester.pump(const Duration(seconds: 10));
    await _pump(tester);
    expect(find.text(_stopped), findsNothing);
  });

  testWidgets('iPhone: a call that shows before the engine has it stops the '
      'recording, and the sheet says so if it never comes', (tester) async {
    await open(tester);
    comings.add(null);
    await _pump(tester);
    expect(recorder.log, ['start', 'stop']);
    expect(find.byType(RecordGreetingSheet), findsOneWidget);
    expect(
      find.textContaining('Recording stopped because of a call.'),
      findsOneWidget,
    );
    expect(find.text('Stop'), findsNothing);
    // It came after all.
    engine.remoteHangup(engine.simulateIncoming(remoteNumber: '+61355501200'));
    for (var i = 0; i < 3 && find.text(_stopped).evaluate().isEmpty; i++) {
      await _pump(tester);
    }
    expect(recorder.log.where((l) => l == 'stop'), hasLength(1));
    expect(file.existsSync(), isFalse);
    expect(find.text(_stopped), findsOneWidget);
  });

  testWidgets('recorded, not saved: the same, in its own words', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Stop'));
    await _pump(tester);
    expect(find.text('Save'), findsOneWidget);
    final id = engine.simulateIncoming(remoteNumber: '+61355501200');
    await _pump(tester);
    expect(file.existsSync(), isFalse);
    engine.remoteHangup(id);
    await _pump(tester);
    expect(find.text(_unsaved), findsOneWidget);
  });

  testWidgets('a call over before the screen changed: the same', (
    tester,
  ) async {
    await open(tester);
    // Both in one go, as when the phone is locked and draws nothing.
    final id = engine.simulateIncoming(remoteNumber: '+61355501200');
    engine.remoteHangup(id);
    // The call's page slides in and out first.
    for (var i = 0; i < 3 && find.text(_stopped).evaluate().isEmpty; i++) {
      await _pump(tester);
    }
    expect(find.byType(RecordGreetingSheet), findsNothing);
    expect(file.existsSync(), isFalse);
    expect(find.text(_stopped), findsOneWidget);
  });

  testWidgets('cancelled by the person: nothing said after a later call', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Cancel'));
    await _pump(tester);
    expect(file.existsSync(), isFalse);
    final id = engine.simulateIncoming(remoteNumber: '+61355501200');
    await _pump(tester);
    engine.remoteHangup(id);
    await _pump(tester);
    expect(find.text(_stopped), findsNothing);
  });

  testWidgets('the app looks for leftover recordings once, at start', (
    tester,
  ) async {
    usePhone(tester);
    var looked = 0;
    await tester.pumpWidget(
      await appUnderTest(greetingLeftovers: () async => looked++),
    );
    await _pump(tester);
    expect(looked, 1);
  });
}
