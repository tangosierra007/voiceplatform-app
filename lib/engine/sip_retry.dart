import 'dart:math';

/// When the app gets new SIP credentials by itself, after it couldn't fetch any
/// or the platform refused the account.
///
/// A refused sign-in counts against the network's address, which everyone behind
/// it shares. So a refused account gets new credentials once, soon. If those are
/// refused as well the fault isn't on this phone, and it waits: never more than
/// two refusals in any 10 minutes. A fetch that fails isn't a SIP sign-in.
///
/// The refusals outlive a sign-out, as it is the address they count against, and
/// with [kept] and [keep] the app itself: a phone that says "Not connected" is
/// one that people sign out of, or close and open again.
class SipRetry {
  SipRetry(
    this._now, {
    Random? random,
    List<DateTime> kept = const [],
    this._keep,
  }) : _random = random ?? Random(),
       _refusals = [...kept];

  final DateTime Function() _now;
  final Random _random;
  final void Function(List<DateTime>)? _keep;

  /// After the first failed fetch, the second, and so on.
  static const waits = [
    Duration(seconds: 10),
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
  ];
  static const afterRefusal = Duration(seconds: 5);
  static const refusalRest = Duration(minutes: 10);

  int _failures = 0;

  /// The refusals that still count.
  final List<DateTime> _refusals;

  void failed() => _failures++;

  void refused() {
    _forgetOld();
    _refusals.add(_now());
    _keep?.call(List.of(_refusals));
  }

  /// One to an account the app didn't just give. Right after another it is the
  /// same one: liblinphone may send a refused password twice.
  void refusedUnasked() {
    _forgetOld();
    if (_refusals.isNotEmpty &&
        _now().difference(_refusals.last) < afterRefusal) {
      return;
    }
    refused();
  }

  /// Registered. The refusals before it still count: the platform counts them.
  void worked() => _failures = 0;

  /// Not on the way back to the front either, while this is false.
  bool get mayTry {
    _forgetOld();
    return _refusals.length < 2;
  }

  /// No refusal counts any more, so one more would be the only one.
  bool get rested {
    _forgetOld();
    return _refusals.isEmpty;
  }

  /// Until the next try.
  Duration get next {
    if (!mayTry) {
      // The older of the last two has to be out of the way.
      return _refusals[_refusals.length - 2]
          .add(refusalRest)
          .difference(_now());
    }
    if (_failures == 0) return afterRefusal;
    final wait = waits[min(_failures, waits.length) - 1];
    // A platform that comes back isn't met by every phone in the same second.
    return wait * (0.8 + 0.4 * _random.nextDouble());
  }

  void _forgetOld() {
    final now = _now();
    _refusals.removeWhere((t) {
      final age = now.difference(t);
      // Less than nothing: the phone's clock was set back.
      return age.isNegative || age >= refusalRest;
    });
  }
}
