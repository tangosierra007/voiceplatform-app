// The keypad's matches (keypadMatches) as a pure function: which sources
// match, in what order, each number once, and what a pick puts under the
// number. Typed keys are 4 4 7 only. Numbers are ACMA's fictional ones.
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_matches.dart';

final _now = DateTime(2026, 12, 23, 11, 0);

Colleague _colleague(String ext, String name, String presence) =>
    Colleague.fromJson({
      'userId': '60000000-0000-4000-8000-000000000$ext',
      'name': name,
      'initials': name.split(' ').map((w) => w[0]).join(),
      'extension': ext,
      'presence': {'extension': ext, 'presence': presence},
    });

HistoryEntry _recent(
  String number, {
  String? name,
  HistoryEntryOutcome outcome = HistoryEntryOutcome.answered,
  HistoryEntryDirection direction = HistoryEntryDirection.incoming,
  DateTime? at,
}) => HistoryEntry(
  id: 'h-$number-${outcome.name}',
  at: at ?? _now.subtract(const Duration(hours: 1)),
  direction: direction,
  outcome: outcome,
  number: number,
  name: name,
);

List<KeypadMatch> _matches(
  String typed, {
  List<Colleague> colleagues = const [],
  Map<String, PresenceEntry> presence = const {},
  List<SharedContact> shared = const [],
  List<HistoryEntry> history = const [],
}) => keypadMatches(
  typed: typed,
  colleagues: colleagues,
  presence: presence,
  shared: shared,
  history: history,
  matcher: ContactMatcher(colleagues: colleagues, shared: shared),
  now: _now,
);

void main() {
  final starts = _colleague('447', 'Noah Kim', 'available');
  final contains = _colleague('244', 'Ella Tran', 'on_call');

  test('nothing typed, or no digits: no matches', () {
    expect(_matches('', colleagues: [starts]), isEmpty);
    expect(_matches('#', colleagues: [starts]), isEmpty);
  });

  test('a colleague by extension: Free on the row, the name and ext under '
      'the number', () {
    final m = _matches('447', colleagues: [starts]).single;
    expect(m.source, KeypadMatchSource.colleague);
    expect(m.source.tag, 'Colleague');
    expect(m.name, 'Noah Kim');
    expect(m.detail, '447 · Free');
    expect(m.number, '447');
    expect(m.label, 'Noah Kim, ext 447');
  });

  test('numbers that start with the digits come before those that only '
      'contain them', () {
    final list = _matches('44', colleagues: [contains, starts]);
    expect([for (final m in list) m.number], ['447', '244']);
  });

  test('live presence wins over the directory answer', () {
    final m = _matches(
      '447',
      colleagues: [starts],
      presence: {
        '447': PresenceEntry.fromJson({'extension': '447', 'presence': 'dnd'}),
      },
    ).single;
    expect(m.detail, isNot('447 · Free'));
    expect(m.detail, startsWith('447 · '));
  });

  test(
    'a phonebook entry with no company: its name alone under the number',
    () {
      final shared = SharedContact(
        id: 's1',
        name: 'Harbour Cafe',
        numbers: [Numbers(label: 'Main', number: '+61355504470')],
      );
      final m = _matches('447', shared: [shared]).single;
      expect(m.source, KeypadMatchSource.phonebook);
      expect(m.number, '0355504470');
      expect(m.detail, '03 5550 4470');
      expect(m.label, 'Harbour Cafe');
    },
  );

  test('a number in the phonebook and in Recents shows once, from the '
      'phonebook', () {
    final shared = SharedContact(
      id: 's1',
      name: 'Jordan Price',
      company: 'Harbour Cafe',
      numbers: [Numbers(label: 'Main', number: '0355504470')],
    );
    final list = _matches(
      '447',
      shared: [shared],
      history: [_recent('+61355504470')],
    );
    expect(list, hasLength(1));
    expect(list.single.source, KeypadMatchSource.phonebook);
    expect(list.single.detail, 'Harbour Cafe · 03 5550 4470');
    expect(list.single.label, 'Jordan Price, Harbour Cafe');
  });

  test('a recent call with no name: the number is the title, and the line '
      'says only what and when', () {
    final m = _matches(
      '447',
      history: [
        _recent(
          '+61355504470',
          outcome: HistoryEntryOutcome.missed,
          at: _now.subtract(const Duration(days: 1)),
        ),
      ],
    ).single;
    expect(m.source, KeypadMatchSource.recent);
    expect(m.name, '03 5550 4470');
    expect(m.detail, 'missed yesterday');
    expect(m.label, isNull);
  });

  test('a named outgoing recent; private callers never match', () {
    final list = _matches(
      '447',
      history: [
        _recent('anonymous'),
        _recent(
          '0355504470',
          name: 'Westgate Supplies',
          direction: HistoryEntryDirection.outgoing,
        ),
      ],
    );
    expect(list.single.name, 'Westgate Supplies');
    expect(list.single.detail, '03 5550 4470 · outgoing 10:00 am');
    expect(list.single.label, 'Westgate Supplies');
  });
}
