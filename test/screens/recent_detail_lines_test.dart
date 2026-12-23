// The words on a call's own page that the screen tests don't reach: an
// answered call when the app doesn't know the person's first name, and the
// last answered call when nobody is named. Pure functions; no app.
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/recents/recent_detail.dart';

HistoryEntry _call(
  String id,
  String outcome, {
  String direction = 'incoming',
  String at = '2026-12-23T01:00:00.000Z',
  int? seconds = 95,
}) => HistoryEntry.fromJson({
  'id': id,
  'at': at,
  'direction': direction,
  'outcome': outcome,
  'number': '202',
  'durationSeconds': ?seconds,
});

void main() {
  final now = DateTime.utc(2026, 12, 23, 6);

  test('answered, with no first name known: "Answered" and the length', () {
    expect(callWithLine(_call('h1', 'answered')), 'Answered, 1:35');
    expect(callWithLine(_call('h2', 'answered', seconds: null)), 'Answered');
    expect(
      callWithLine(_call('h3', 'answered'), myFirstName: 'Ava'),
      'Answered by Ava, 1:35',
    );
  });

  test('last answered with nobody named says when only', () {
    final line = lastAnsweredLine([
      _call('h1', 'missed'),
      _call('h2', 'answered'),
    ], now);
    expect(line, startsWith('Last answered '));
    expect(line, isNot(contains(' by ')));
  });

  test('answered elsewhere by nobody named also says when only', () {
    final line = lastAnsweredLine([_call('h1', 'answered_elsewhere')], now);
    expect(line, startsWith('Last answered '));
    expect(line, isNot(contains(' by ')));
  });

  test('outgoing calls and calls nobody answered give no line', () {
    expect(
      lastAnsweredLine([
        _call('h1', 'answered', direction: 'outgoing'),
        _call('h2', 'missed'),
      ], now),
      isNull,
    );
  });
}
