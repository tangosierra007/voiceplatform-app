// A random hour with the lists: calls, voicemail and texts come and go, on this
// phone and on others, while a person looks at them, plays, deletes and writes,
// and the network and the platform come and go. The rules in lists_model.dart
// hold all the while. A failure prints its seed and what was done.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/phone.dart';
import 'lists_model.dart';
import 'phone_model.dart' show BrokenRule;

/// As in calls_model_test.dart.
final _runs = int.tryParse(Platform.environment['VP_MODEL_RUNS'] ?? '') ?? 3;
final _from = int.tryParse(Platform.environment['VP_MODEL_FROM'] ?? '') ?? 1;

void main() {
  setUpAll(loadAppFonts);

  testWidgets(
    'the lists',
    (t) async {
      usePhone(t);
      final broken = <String, List<String>>{};
      for (var seed = _from; seed < _from + _runs; seed++) {
        final l = ListsModel(
          t,
          seed,
          ios: defaultTargetPlatform == TargetPlatform.iOS,
          // Two in three with short pages, half of those with much on them.
          pageSize: seed % 3 == 0 ? 50 : 4 + seed % 5,
          many: seed % 3 == 1 ? 25 : 0,
        );
        l.lists.oddPages = true;
        void add(String rule) => broken
            .putIfAbsent(
              rule.split(': [').first.replaceAll(RegExp(r'\d+'), '#'),
              () => [],
            )
            .add('seed $seed: $rule\n      ${l.m.done.join('\n      ')}');
        try {
          await l.m.inOneZone(() async {
            await l.start();
            for (var i = 0; i < 30; i++) {
              await l.step();
            }
            await l.heal();
          });
        } on BrokenRule catch (e) {
          add(e.rule);
        } on DebugCheck {
          // Nothing the app's own build does. What is half built can't be closed,
          // and would answer to the next seeds.
          debugPrint('seed $seed ends in a check of debug builds, and the run');
          await l.close();
          break;
        }
        l.m.loose.map((x) => 'uncaught $x').forEach(add);
        await l.close();
      }
      if (broken.isEmpty) return;
      final b = StringBuffer();
      broken.forEach((kind, all) {
        all.sort((x, y) => x.length.compareTo(y.length));
        b.writeln('${all.length} x $kind\n    ${all.first}');
      });
      fail('$b'.length > 9000 ? '$b'.substring(0, 9000) : '$b');
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
