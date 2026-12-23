// FU473: when Recents says "Couldn't refresh. Showing your last list.", on a
// fake clock.
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';

const AsyncValue<int> _answer = AsyncData(1);
final AsyncValue<int> _failed = AsyncError(
  StateError('no signal'),
  StackTrace.empty,
);
const AsyncValue<int> _asking = AsyncLoading();

void main() {
  test('the threshold is 10 seconds', () {
    expect(recentsStaleAfter, const Duration(seconds: 10));
  });

  test('a failure answered on a quick retry is never said', () {
    fakeAsync((clock) {
      var changes = 0;
      final hint = RecentsStaleHint(onChange: () => changes++);
      hint.see(_answer);
      hint.see(_failed);
      expect(hint.out, isFalse);
      clock.elapse(const Duration(milliseconds: 200));
      hint.see(_asking);
      hint.see(_answer);
      expect(hint.out, isFalse);
      clock.elapse(recentsStaleAfter * 3);
      expect(hint.out, isFalse);
      expect(changes, 0);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('a list out of date for recentsStaleAfter is said, once', () {
    fakeAsync((clock) {
      var changes = 0;
      final hint = RecentsStaleHint(onChange: () => changes++);
      hint.see(_answer);
      hint.see(_failed);
      clock.elapse(recentsStaleAfter - const Duration(milliseconds: 1));
      // Retries on the way and failing again don't start the time again.
      hint.see(_asking);
      hint.see(_failed);
      expect(hint.out, isFalse);
      expect(changes, 0);
      clock.elapse(const Duration(milliseconds: 1));
      expect(hint.out, isTrue);
      expect(changes, 1);
      clock.elapse(recentsStaleAfter * 3);
      expect(changes, 1);

      hint.see(_answer);
      expect(hint.out, isFalse);
    });
  });

  test('after a pull down a failure is said at once', () {
    fakeAsync((clock) {
      final hint = RecentsStaleHint(onChange: () {});
      hint.see(_answer);
      hint.pulled();
      expect(hint.out, isFalse, reason: 'nothing failed yet');
      hint.see(_asking);
      expect(hint.out, isFalse);
      hint.see(_failed);
      expect(hint.out, isTrue);

      // An answer clears the pull too: the next failure by itself waits.
      hint.see(_answer);
      hint.see(_failed);
      expect(hint.out, isFalse);
      hint.dispose();
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('reset forgets the failure and its timer', () {
    fakeAsync((clock) {
      var changes = 0;
      final hint = RecentsStaleHint(onChange: () => changes++);
      hint.see(_failed);
      hint.reset();
      clock.elapse(recentsStaleAfter * 2);
      expect(hint.out, isFalse);
      expect(changes, 0);
    });
  });
}
