// Task 3445: after the edge refuses the SIP password, the app asks for new
// credentials on a resume or from the status chip at most while fewer than
// 2 refusals fall in the last 10 minutes (the edge bans at 5).
import 'package:call_engine/call_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';

void main() {
  test('two refusals in ten minutes hold the retries until the first is '
      'ten minutes old', () {
    var now = DateTime.utc(2026, 12, 23, 10);
    final r = RegistrationRetries(() => now);
    addTearDown(r.dispose);
    expect(r.mayRetry, isTrue);

    r.refused();
    expect(r.mayRetry, isTrue, reason: 'one refusal: one more try');
    now = now.add(const Duration(minutes: 3));
    r.refused();
    expect(r.mayRetry, isFalse);

    now = now.add(const Duration(minutes: 6, seconds: 59));
    expect(r.mayRetry, isFalse);
    now = now.add(const Duration(seconds: 1));
    expect(r.mayRetry, isTrue, reason: 'the first is 10 minutes old');
  });

  test('the chip\'s request goes through only when allowed', () async {
    var now = DateTime.utc(2026, 12, 23, 10);
    final r = RegistrationRetries(() => now);
    addTearDown(r.dispose);
    var asked = 0;
    final sub = r.requests.listen((_) => asked++);
    addTearDown(sub.cancel);

    expect(r.request(), isTrue);
    await pumpEventQueue();
    expect(asked, 1);

    r
      ..refused()
      ..refused();
    expect(r.request(), isFalse);
    await pumpEventQueue();
    expect(asked, 1, reason: 'nothing asked while it must wait');

    now = now.add(RegistrationRetries.window);
    expect(r.request(), isTrue);
    await pumpEventQueue();
    expect(asked, 2);
  });

  test('a new sign-in counts from nothing', () {
    final r = RegistrationRetries(() => DateTime.utc(2026, 12, 23, 10));
    addTearDown(r.dispose);
    r
      ..refused()
      ..refused();
    expect(r.mayRetry, isFalse);
    r.reset();
    expect(r.mayRetry, isTrue);
  });

  test('only the edge\'s refusals of the credentials count: 401/407, 403', () {
    RegistrationEvent failed(RegistrationFailure f, int code) =>
        RegistrationEvent(RegistrationState.failed, failure: f, sipCode: code);

    expect(
      isRegistrationRefusal(failed(RegistrationFailure.badCredentials, 401)),
      isTrue,
    );
    expect(
      isRegistrationRefusal(failed(RegistrationFailure.forbidden, 403)),
      isTrue,
    );
    for (final f in [
      RegistrationFailure.network,
      RegistrationFailure.tls,
      RegistrationFailure.timeout,
      RegistrationFailure.unknown,
    ]) {
      expect(isRegistrationRefusal(failed(f, 503)), isFalse, reason: '$f');
    }
    expect(
      isRegistrationRefusal(
        const RegistrationEvent(RegistrationState.ok, sipCode: 200),
      ),
      isFalse,
    );
  });
}
