// A random hour with a phone: calls come, are answered, held, swapped, merged,
// transferred and ended by either side, and the rules in phone_model.dart hold
// after each step. A failure prints its seed and what was done.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/phone.dart';
import 'phone_model.dart';

/// These with every run of the tests. More, to look for faults:
/// `VP_MODEL_RUNS=2000 VP_MODEL_FROM=100 flutter test test/model`.
final _runs = int.tryParse(Platform.environment['VP_MODEL_RUNS'] ?? '') ?? 3;
final _from = int.tryParse(Platform.environment['VP_MODEL_FROM'] ?? '') ?? 1;

final _bothPhones = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void main() {
  setUpAll(loadAppFonts);

  for (final (what, account, lock, oneNumber, fromMerge) in [
    ('calls', false, false, false, false),
    ('calls with the app lock on', false, true, false, false),
    ('calls, and people who come and go', true, false, false, false),
    ('calls, all with one number', false, false, true, false),
    ('calls, from a merge on', false, false, false, true),
  ]) {
    testWidgets(
      what,
      (t) async {
        usePhone(t);
        final broken = <String, List<String>>{};
        for (var seed = _from; seed < _from + _runs; seed++) {
          final m = PhoneModel(
            t,
            seed,
            ios: defaultTargetPlatform == TargetPlatform.iOS,
            oneNumber: oneNumber,
            fromMerge: fromMerge,
          );
          try {
            await m.start(lock: lock);
            for (var i = 0; i < 30; i++) {
              await m.step(account: account);
              m.checkPeople();
            }
          } on BrokenRule catch (e) {
            final kind = e.rule.replaceAll(RegExp(r'c\d{4}|\d+'), '#');
            broken
                .putIfAbsent(kind, () => [])
                .add('seed $seed: ${e.rule}\n      ${m.done.join('\n      ')}');
          }
          for (final l in m.loose) {
            broken
                .putIfAbsent('uncaught ${l.split(', after').first}', () => [])
                .add('seed $seed, after${l.split(', after').last}');
          }
          await m.close();
        }
        if (broken.isEmpty) return;
        final b = StringBuffer();
        broken.forEach((kind, all) {
          all.sort((x, y) => x.length.compareTo(y.length));
          b.writeln('${all.length} x $kind\n    ${all.first}');
        });
        fail('$b'.length > 9000 ? '$b'.substring(0, 9000) : '$b');
      },
      variant: _bothPhones,
      timeout: const Timeout(Duration(minutes: 30)),
    );
  }
}
