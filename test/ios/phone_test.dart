// iPhone: the dialler and store launcher over `voiceplatform/phone`, and the
// model name. No test opens a tel: link: the channel is a fake.
import 'dart:async';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/net/api.dart' hide Platform;
import 'package:voiceplatform_app/platform/device_model.dart';
import 'package:voiceplatform_app/platform/phone.dart';
import 'package:voiceplatform_app/screens/signin/update_screen.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';

import '../support/app_harness.dart';

final _ios = TargetPlatformVariant.only(TargetPlatform.iOS);

class _DeviceInfo extends Fake implements DeviceInfoPlugin {
  _DeviceInfo(this.info);
  final Future<IosDeviceInfo> Function() info;

  @override
  Future<IosDeviceInfo> get iosInfo => info();
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final calls = <MethodCall>[];

  void answer(Object? Function(MethodCall)? reply) =>
      messenger.setMockMethodCallHandler(
        IosPhoneLauncher.channel,
        reply == null
            ? null
            : (c) async {
                calls.add(c);
                return reply(c);
              },
      );

  setUp(() {
    calls.clear();
    forgetIpad();
  });
  tearDown(() => answer(null));

  test('each platform has its own launcher', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final (p, type) in [
      (TargetPlatform.iOS, isA<IosPhoneLauncher>()),
      (TargetPlatform.android, isA<AndroidPhoneLauncher>()),
    ]) {
      debugDefaultTargetPlatformOverride = p;
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(phoneLauncherProvider), type);
    }
    debugDefaultTargetPlatformOverride = null;
  });

  test('the channel carries the number and https URLs only', () async {
    answer((_) => true);
    const p = IosPhoneLauncher();
    expect(await p.canDial(), isTrue);
    await p.openDialler('(03) 5550 1200');
    await p.openUrl('https://apps.apple.com/');
    for (final u in ['tel:0355501200', 'http://x.example', 'itms:x', '']) {
      await p.openUrl(u);
    }
    expect(calls.map((c) => c.method), ['canDial', 'openDialler', 'openUrl']);
    expect(calls[1].arguments, {'number': '0355501200'});
    expect(calls[2].arguments, {'url': 'https://apps.apple.com/'});
  });

  test('a dialler that did not open is reported, never swallowed', () async {
    const p = IosPhoneLauncher();
    // No native side: an iPhone still has a dialler.
    expect(await p.canDial(), isTrue);
    await expectLater(p.openDialler('1'), throwsA(isA<DiallerNotOpened>()));
    answer((_) => false);
    expect(await p.canDial(), isFalse);
    await expectLater(p.openDialler('1'), throwsA(isA<DiallerNotOpened>()));
    answer((_) => throw PlatformException(code: 'x'));
    await expectLater(p.openDialler('1'), throwsA(isA<DiallerNotOpened>()));
  });

  IosDeviceInfo device(String model, String machine, {bool mac = false}) =>
      IosDeviceInfo.setMockInitialValues(
        name: model,
        systemName: 'iOS',
        systemVersion: '18.0',
        model: model,
        modelName: 'Unknown',
        localizedModel: model,
        freeDiskSize: 1,
        totalDiskSize: 1,
        isPhysicalDevice: true,
        isiOSAppOnMac: mac,
        isiOSAppOnVision: false,
        physicalRamSize: 1,
        availableRamSize: 1,
        utsname: IosUtsname.setMockInitialValues(
          sysname: 'Darwin',
          nodename: '',
          release: '',
          version: '',
          machine: machine,
        ),
      );

  test(
    'an iPad never says it can dial; an iPhone does, whatever else',
    () async {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      answer((_) => true);
      Future<bool> canDial(Future<IosDeviceInfo> Function() info) =>
          IosPhoneLauncher(
            isIpad: () {
              forgetIpad();
              return isIpad(_DeviceInfo(info));
            },
          ).canDial();

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(await canDial(() async => device('iPad', 'iPad16,3')), isFalse);
      // The simulator gives the Mac's own processor as the machine.
      expect(await canDial(() async => device('iPad', 'arm64')), isFalse);
      expect(await canDial(() async => device('iPhone', 'iPhone17,1')), isTrue);
      expect(
        await canDial(() async => device('iPhone', 'Mac15,3', mac: true)),
        isFalse,
      );
      // The model can't be read, or never comes: the button stays.
      expect(await canDial(() => throw StateError('x')), isTrue);
      expect(await canDial(() => Completer<IosDeviceInfo>().future), isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(
        await isIpad(_DeviceInfo(() async => device('iPad', ''))),
        isFalse,
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );

  const deviceInfo = MethodChannel('dev.fluttercommunity.plus/device_info');

  /// [answers] false: the model never comes.
  Future<void> openSheet(
    WidgetTester tester, {
    bool ipad = false,
    bool answers = true,
    bool settle = true,
  }) async {
    messenger.setMockMethodCallHandler(
      deviceInfo,
      (_) => !answers
          ? Completer<Object?>().future
          : Future.value(
              (ipad
                      ? device('iPad', 'iPad16,3')
                      : device('iPhone', 'iPhone17,1'))
                  .data,
            ),
    );
    addTearDown(() => messenger.setMockMethodCallHandler(deviceInfo, null));
    // Nobody signed in, no engine, no permission: only the launcher.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          callEngineProvider.overrideWith((_) => throw StateError('engine')),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => dialNumber(context, ref, '000'),
              child: const Text('dial'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('dial'));
    // Without [settle]: the frame that puts the sheet up.
    await (settle ? tester.pumpAndSettle() : tester.pump());
  }

  testWidgets(
    'emergency: straight to the phone, before sign-in or any permission',
    (tester) async {
      answer((_) => true);
      await openSheet(tester);
      await tester.tap(find.text('Call 000 now'));
      await tester.pumpAndSettle();
      expect(calls.map((c) => c.method), ['canDial', 'openDialler']);
      expect(calls.last.arguments, {'number': '000'});
      expect(find.byType(EmergencySheet), findsNothing);
    },
    variant: _ios,
  );

  testWidgets('emergency on an iPad: the notice, and nothing to tap', (
    tester,
  ) async {
    // iOS says yes, as an iPad with an iPhone nearby does.
    answer((_) => true);
    await openSheet(tester, ipad: true);
    expect(
      find.text(
        "This device can't make emergency calls. Use a mobile phone or a desk "
        'phone to call 000.',
      ),
      findsOneWidget,
    );
    expect(find.text('Call 000 now'), findsNothing);
    expect(find.textContaining('tap Call'), findsNothing);
    expect(calls.map((c) => c.method), ['canDial']);
  }, variant: _ios);

  testWidgets('emergency: the button is there on the first frame', (
    tester,
  ) async {
    // The app has asked for the model before its first screen, as main does.
    // Neither the model nor canDial answers again.
    messenger.setMockMethodCallHandler(
      deviceInfo,
      (_) async => device('iPhone', 'iPhone17,1').data,
    );
    await readDeviceModel(DeviceInfoPlugin());
    expect(knownIpad, isFalse);
    answer((_) => Completer<Object?>().future);
    await openSheet(tester, answers: false, settle: false);
    expect(find.text('Call 000 now'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('Call 000 now'), findsOneWidget);
  }, variant: _ios);

  testWidgets('emergency: a model that never comes keeps nobody waiting', (
    tester,
  ) async {
    answer((_) => true);
    await openSheet(tester, answers: false, settle: false);
    expect(find.text('Call 000 now'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Call 000 now'), findsOneWidget);
  }, variant: _ios);

  testWidgets('emergency on an iPad known at the start: never a button', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(
      deviceInfo,
      (_) async => device('iPad', 'iPad16,3').data,
    );
    await readDeviceModel(DeviceInfoPlugin());
    answer((_) => true);
    await openSheet(tester, ipad: true, settle: false);
    expect(find.text('Call 000 now'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Call 000 now'), findsNothing);
  }, variant: _ios);

  test('a model that never comes does not hold up the app', () async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final late = Completer<IosDeviceInfo>();
    expect(await readDeviceModel(_DeviceInfo(() => late.future)), 'iPhone');
    expect(knownIpad, isNull);
    // It still counts when it comes.
    late.complete(device('iPad', 'iPad16,3'));
    await pumpEventQueue();
    expect(knownIpad, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('emergency: not opened, the sheet stays and says what to do', (
    tester,
  ) async {
    answer((c) => c.method == 'canDial');
    await openSheet(tester);
    await tester.tap(find.text('Call 000 now'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        "For 000, use your phone's own dialler.\nIt works without the app.",
      ),
      findsOneWidget,
    );
    expect(find.text('Call 000 now'), findsOneWidget);
  }, variant: _ios);

  testWidgets('emergency at 200% on a small iPhone: the button and what to do '
      'both show', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 667);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    answer((c) => c.method == 'canDial');
    await openSheet(tester);
    final button = find.text('Call 000 now').hitTestable();
    expect(button, findsOneWidget);
    final at = tester.getRect(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(
      find.textContaining("use your phone's own dialler").hitTestable(),
      findsOneWidget,
    );
    expect(tester.getRect(button), at);
  }, variant: _ios);

  AppConfig config(String url) => AppConfig.fromJson({
    'platform': 'ios',
    'minimumVersion': '2.0.0',
    'recommendedVersion': '2.0.0',
    'storeUrl': url,
  });
  const play =
      'https://play.google.com/store/apps/details?id=au.com.voiceplatform.app';
  const flight = 'https://testflight.apple.com/join/example';

  test("the store address: on an iPhone, only a page of Apple's", () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    for (final good in [
      flight,
      'https://apps.apple.com/au/app/voiceplatform/id1234567890',
    ]) {
      expect(storeListing(config(good)), good);
    }
    expect(storeListing(null), isNull);
    for (final bad in [
      '',
      play,
      'https://apps.apple.com',
      'https://testflight.apple.com/',
      'http://testflight.apple.com/join/example',
      'itms-beta://testflight.apple.com/join/example',
      'https://testflight.apple.com:8443/join/example',
      'https://testflight.apple.com@example.com/join/example',
      'https://someone@testflight.apple.com/join/example',
      'https://testflight.apple.com.example.com/join/example',
      r'https://example.com\@testflight.apple.com/join/example',
      '//testflight.apple.com/join/example',
      'not a link',
      'https://[',
    ]) {
      expect(storeListing(config(bad)), isNull, reason: bad);
    }
    // Android opens what it's given, as before.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(storeListing(null), play);
    for (final any in [play, '', flight, 'http://example.com']) {
      expect(storeListing(config(any)), any);
    }
    debugDefaultTargetPlatformOverride = null;
  });

  test('TestFlight: no answer or an error is a no', () async {
    const p = IosPhoneLauncher();
    expect(await p.openTestFlight(), isFalse);
    answer((_) => throw PlatformException(code: 'x'));
    expect(await p.openTestFlight(), isFalse);
    answer((_) => false);
    expect(await p.openTestFlight(), isFalse);
    calls.clear();
    answer((_) => true);
    expect(await p.openTestFlight(), isTrue);
    expect(calls.single.method, 'openTestFlight');
    expect(await const AndroidPhoneLauncher().openTestFlight(), isFalse);
  });

  Future<void> tapUpdateNow(
    WidgetTester tester,
    FakePhone phone,
    String url,
  ) async {
    await tester.pumpWidget(
      await appUnderTest(phone: phone, updateRequired: config(url)),
    );
    await tester.pumpAndSettle();
    expect(find.text(updateByHand), findsNothing);
    await tester.tap(find.text('Update now'));
    await tester.pumpAndSettle();
  }

  testWidgets("Update now: the platform's address wins", (tester) async {
    final phone = FakePhone()..hasTestFlight = true;
    await tapUpdateNow(tester, phone, flight);
    expect(phone.opened, [flight]);
    expect(phone.testFlightOpened, 0);
    expect(find.text(updateByHand), findsNothing);
  }, variant: _ios);

  testWidgets('Update now: with none, a TestFlight build opens TestFlight', (
    tester,
  ) async {
    final phone = FakePhone()..hasTestFlight = true;
    await tapUpdateNow(tester, phone, '');
    expect(phone.opened, isEmpty);
    expect(phone.testFlightOpened, 1);
    expect(find.text(updateByHand), findsNothing);
  }, variant: _ios);

  testWidgets('Update now: otherwise it says what to do', (tester) async {
    final phone = FakePhone();
    await tapUpdateNow(tester, phone, play);
    expect(phone.opened, isEmpty);
    expect(find.text(updateByHand).hitTestable(), findsOneWidget);
  }, variant: _ios);

  testWidgets('Update now: the words fit a small phone at large text', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 667);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      await appUnderTest(phone: FakePhone(), updateRequired: config('')),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Update now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update now'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text(updateByHand));
    await tester.pumpAndSettle();
    expect(find.text(updateByHand).hitTestable(), findsOneWidget);
  }, variant: _ios);

  testWidgets('the banner does the same', (tester) async {
    for (final (url, testFlight) in [(flight, true), ('', true), ('', false)]) {
      final phone = FakePhone()..hasTestFlight = testFlight;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        await appUnderTest(phone: phone, config: config(url)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(find.text('A new version of the app is ready.'), findsNothing);
      expect(phone.opened, [if (url.isNotEmpty) url]);
      expect(phone.testFlightOpened, url.isEmpty && testFlight ? 1 : 0);
      expect(
        find.text(updateByHand),
        url.isEmpty && !testFlight ? findsOneWidget : findsNothing,
      );
    }
  }, variant: _ios);

  test('the model: its name, else the identifier, else iPhone', () async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(
      iosModel(modelName: 'iPhone 15 Pro', machine: 'iPhone16,1'),
      'iPhone 15 Pro',
    );
    expect(iosModel(modelName: '', machine: 'iPhone19,1'), 'iPhone19,1');
    expect(iosModel(modelName: 'Unknown', machine: 'iPhone19,1'), 'iPhone19,1');
    expect(iosModel(modelName: '', machine: ''), 'iPhone');
    expect(iosModel(modelName: 'x' * 80, machine: ''), hasLength(64));
    // The plugin doesn't answer in a test.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(await readDeviceModel(), 'iPhone');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(await readDeviceModel(), 'Android');
    debugDefaultTargetPlatformOverride = null;
  });
}
