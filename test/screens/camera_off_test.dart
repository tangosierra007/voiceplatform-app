// The QR sign-in with no camera: refused, or not there, as in any test.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/flutter_zxing.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/signin/sign_in_screen.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('with the camera off, the scanner says so and opens Settings', (
    tester,
  ) async {
    usePhone(tester);
    final mic = FakeMic();
    await tester.pumpWidget(
      await appUnderTest(auth: const NotSignedIn(), mic: mic),
    );
    await tester.pumpAndSettle();
    final at = tester.element(find.byType(SignInScreen));
    at.push(Routes.signInQr);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining("The camera isn't available"), findsOneWidget);
    expect(find.textContaining('point the camera'), findsNothing);

    // The app goes to the back and comes to the front again.
    Future<void> awayAndBack() async {
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await tester.pump();
      await tester.pump();
    }

    State camera() => tester.state(find.byType(ReaderWidget));
    final first = camera();
    // Android's own question about the camera is no return from Settings: asked
    // again by itself, it would come up twice.
    await awayAndBack();
    expect(camera(), same(first));

    await tester.tap(find.text('Open Settings'));
    expect(mic.settingsOpened, 1);
    // Found by the independent review: turned on there, the camera has to come on
    // here. The scanner never tries again by itself.
    await awayAndBack();
    expect(camera(), isNot(same(first)));
    final second = camera();
    await awayAndBack();
    expect(camera(), same(second), reason: 'once for each time');
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.mobile());
}
