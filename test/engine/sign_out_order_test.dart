// The sign-out order (lib/engine/sign_out_order.dart): the request that tells
// the platform waits for the phone's clearing, then for the un-REGISTER's
// answer for at most SignOutOrder.limit. Tests only.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/sign_out_order.dart';

/// One call of [SignOutOrder.unregistered], and how it ended.
class _Wait {
  _Wait(SignOutOrder order) {
    order.unregistered().then<void>(
      (_) {
        done = true;
      },
      onError: (Object e) {
        error = e;
      },
    );
  }

  bool done = false;
  Object? error;
}

void main() {
  test('the limit is 2 seconds', () {
    expect(SignOutOrder.limit, const Duration(seconds: 2));
  });

  test('nothing to wait for: ends at once', () {
    fakeAsync((async) {
      final w = _Wait(SignOutOrder());
      async.flushMicrotasks();
      expect(w.done, isTrue);
      expect(w.error, isNull);
      expect(async.elapsed, Duration.zero);
    });
  });

  test('no clearing: waits only for the un-REGISTER', () {
    fakeAsync((async) {
      final unregister = Completer<void>();
      final w = _Wait(SignOutOrder()..unregister = unregister.future);
      async.elapse(const Duration(milliseconds: 500));
      expect(w.done, isFalse);
      unregister.complete();
      async.flushMicrotasks();
      expect(w.done, isTrue);
      expect(async.elapsed, const Duration(milliseconds: 500));
    });
  });

  test('clearing comes first, with no limit on it', () {
    fakeAsync((async) {
      final clearing = Completer<void>();
      final order = SignOutOrder()
        ..clearing = clearing.future
        ..unregister = Future<void>.value();
      final w = _Wait(order);
      // The un-REGISTER has its answer, but the phone is still clearing.
      async.elapse(const Duration(seconds: 10));
      expect(w.done, isFalse);
      clearing.complete();
      async.flushMicrotasks();
      expect(w.done, isTrue);
      expect(w.error, isNull);
    });
  });

  test('clearing, then the un-REGISTER\'s answer', () {
    fakeAsync((async) {
      final clearing = Completer<void>();
      final unregister = Completer<void>();
      final order = SignOutOrder()
        ..clearing = clearing.future
        ..unregister = unregister.future;
      final w = _Wait(order);
      async.elapse(const Duration(milliseconds: 300));
      clearing.complete();
      async.flushMicrotasks();
      expect(w.done, isFalse);
      async.elapse(const Duration(seconds: 1));
      expect(w.done, isFalse);
      unregister.complete();
      async.flushMicrotasks();
      expect(w.done, isTrue);
      expect(async.elapsed, const Duration(milliseconds: 1300));
    });
  });

  test('an un-REGISTER that never answers ends at 2 s, with no error', () {
    fakeAsync((async) {
      final w = _Wait(SignOutOrder()..unregister = Completer<void>().future);
      async.elapse(const Duration(milliseconds: 1999));
      expect(w.done, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      expect(w.done, isTrue);
      expect(w.error, isNull);
    });
  });

  test('the 2 s start once the clearing is done', () {
    fakeAsync((async) {
      final order = SignOutOrder()
        ..clearing = Future<void>.delayed(const Duration(milliseconds: 1500))
        ..unregister = Completer<void>().future;
      final w = _Wait(order);
      async.elapse(const Duration(milliseconds: 3499));
      expect(w.done, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      expect(w.done, isTrue);
      expect(w.error, isNull);
    });
  });

  test('an un-REGISTER that starts during the clearing is waited for', () {
    fakeAsync((async) {
      final clearing = Completer<void>();
      final unregister = Completer<void>();
      final order = SignOutOrder()..clearing = clearing.future;
      final w = _Wait(order);
      async.flushMicrotasks();
      // The engine starts its un-REGISTER while the phone is cleared.
      order.unregister = unregister.future;
      clearing.complete();
      async.flushMicrotasks();
      expect(w.done, isFalse);
      unregister.complete();
      async.flushMicrotasks();
      expect(w.done, isTrue);
    });
  });

  // today: the class lets a failed un-REGISTER's error out. The engine never
  // fails it (engine_provider.dart completes it, never with an error), and the
  // only caller, PendingSignOut._run (pending_sign_out.dart), catches errors
  // from unregistered(). So nothing breaks, but the order itself doesn't
  // swallow it.
  test('today: a failed un-REGISTER\'s error comes out of unregistered()', () {
    fakeAsync((async) {
      final unregister = Completer<void>();
      final w = _Wait(SignOutOrder()..unregister = unregister.future);
      async.flushMicrotasks();
      unregister.completeError(StateError('refused'));
      async.flushMicrotasks();
      expect(w.done, isFalse);
      expect(w.error, isA<StateError>());
      expect(async.elapsed, Duration.zero);
    });
  });

  // today: the same for a failed clearing (auth.dart's sign-out rejected):
  // its error comes out at once, and the un-REGISTER isn't waited for.
  test('today: a failed clearing\'s error comes out at once', () {
    fakeAsync((async) {
      final clearing = Completer<void>();
      final order = SignOutOrder()
        ..clearing = clearing.future
        ..unregister = Completer<void>().future;
      final w = _Wait(order);
      async.flushMicrotasks();
      clearing.completeError(StateError('sign-out failed'));
      async.flushMicrotasks();
      expect(w.done, isFalse);
      expect(w.error, isA<StateError>());
      expect(async.elapsed, Duration.zero);
    });
  });

  test('one order per container, with nothing to wait for yet', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final order = c.read(signOutOrderProvider);
    expect(identical(order, c.read(signOutOrderProvider)), isTrue);
    expect(order.clearing, isNull);
    expect(order.unregister, isNull);
  });
}
