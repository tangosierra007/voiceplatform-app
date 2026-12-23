// FU54: the greeting sheet keeps its recorder alive while it records.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/recents/greeting_screen.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';

import '../support/phone.dart';

/// Like the device recorder: it can't start once disposed, and start takes
/// a moment (the temporary directory lookup).
class _FakeRecorder implements GreetingRecorder {
  bool disposed = false;
  bool started = false;
  bool stopped = false;

  @override
  Future<void> start() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (disposed) throw StateError('Record has been disposed');
    started = true;
  }

  @override
  Future<File?> stop() async {
    if (disposed) throw StateError('Record has been disposed');
    stopped = true;
    return null;
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async => disposed = true;
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the greeting sheet starts recording and keeps its recorder', (
    tester,
  ) async {
    final recorders = <_FakeRecorder>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          greetingRecorderProvider.overrideWith((ref) {
            final r = _FakeRecorder();
            recorders.add(r);
            ref.onDispose(r.dispose);
            return r;
          }),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: RecordGreetingSheet(kind: GreetingKind.unavailable),
          ),
        ),
      ),
    );
    // Frames go by while start() is still waiting, as on a phone.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(recorders, hasLength(1));
    expect(recorders.single.disposed, isFalse);
    expect(recorders.single.started, isTrue);
    expect(find.text("Recording didn't start."), findsNothing);

    // Closing the sheet releases the recorder.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(recorders.single.disposed, isTrue);
  });

  testWidgets('on its side at 200% text, the sheet scrolls to Cancel', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(640, 312);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          greetingRecorderProvider.overrideWith((ref) => _FakeRecorder()),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: RecordGreetingSheet(kind: GreetingKind.unavailable),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    // Save and Record again take more room than Stop.
    await tester.tap(find.text('Stop'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Record again'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Cancel'));
    await tester.pump();
    expect(find.text('Cancel').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
