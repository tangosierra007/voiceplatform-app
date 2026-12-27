// Picks the simulator or iPhone from what xcrun prints. Only the JSON is read:
// Apple says the plain output of devicectl may change with any release
// (Interacting with devices using the command line).
import 'dart:convert';

/// Nothing usable, or more than one and no way to choose.
class NoDevice implements Exception {
  const NoDevice(this.message);
  final String message;

  @override
  String toString() => message;
}

class HandsetDevice {
  const HandsetDevice({
    required this.udid,
    required this.name,
    required this.os,
    required this.booted,
    required this.simulator,
  });

  final String udid;

  /// The simulator's name, or the iPhone's model. Never the name its owner
  /// gave it: that is often a person's.
  final String name;
  final String os;
  final bool booted;
  final bool simulator;

  Map<String, Object?> toJson() => {
    'udid': udid,
    'name': name,
    'os': os,
    'booted': booted,
    'simulator': simulator,
  };

  static HandsetDevice fromJson(Map<String, Object?> j) => HandsetDevice(
    udid: j['udid']! as String,
    name: j['name']! as String,
    os: j['os']! as String,
    booted: j['booted'] == true,
    simulator: j['simulator'] == true,
  );
}

/// iPhones whose screen is the artboards' 390 x 844 points, best first.
const _artboardSize = [
  'iPhone 16e',
  'iPhone 14',
  'iPhone 13',
  'iPhone 13 Pro',
  'iPhone 12',
  'iPhone 12 Pro',
];

Map<String, Object?> _object(String text, String what) {
  try {
    if (jsonDecode(text) case final Map<String, Object?> m) return m;
  } on FormatException {
    // Below.
  }
  throw NoDevice("$what didn't answer with JSON.");
}

List<int> _version(String os) => [
  for (final p in os.split('.')) int.tryParse(p) ?? 0,
];

int _newestFirst(String a, String b) {
  final x = _version(a), y = _version(b);
  for (var i = 0; i < 3; i++) {
    final d = (i < y.length ? y[i] : 0).compareTo(i < x.length ? x[i] : 0);
    if (d != 0) return d;
  }
  return 0;
}

/// Every iPhone simulator in `simctl list devices available iOS --json`.
List<HandsetDevice> simulators(String json) {
  final devices = _object(json, 'simctl')['devices'];
  if (devices is! Map<String, Object?>) {
    throw const NoDevice('simctl listed no devices.');
  }
  final runtime = RegExp(r'\.iOS-(\d+(?:-\d+)*)$');
  return [
    for (final MapEntry(:key, :value) in devices.entries)
      if (runtime.firstMatch(key) case final m? when value is List)
        for (final d in value.whereType<Map<String, Object?>>())
          if (d case {'udid': final String udid, 'name': final String name}
              when name.startsWith('iPhone') && d['isAvailable'] != false)
            HandsetDevice(
              udid: udid,
              name: name,
              os: m[1]!.replaceAll('-', '.'),
              booted: d['state'] == 'Booted',
              simulator: true,
            ),
  ];
}

/// [want] is a UDID or a name. Without it: one that is shut down, so nobody's
/// open simulator is taken over; an artboard-sized model first, then the
/// newest iOS.
HandsetDevice pickSimulator(String json, {String? want}) {
  final all = simulators(json);
  if (want != null) {
    final byId = all.where((d) => d.udid == want).firstOrNull;
    if (byId != null) return byId;
    final byName = all.where((d) => d.name == want).toList()
      ..sort((a, b) => _newestFirst(a.os, b.os));
    if (byName.isNotEmpty) return byName.first;
    throw NoDevice(
      'No available iPhone simulator is called or has the ID '
      '"$want".',
    );
  }
  int size(HandsetDevice d) {
    final i = _artboardSize.indexOf(d.name);
    return i < 0 ? _artboardSize.length : i;
  }

  final free = all.where((d) => !d.booted).toList()
    ..sort((a, b) {
      final s = size(a).compareTo(size(b));
      return s != 0 ? s : _newestFirst(a.os, b.os);
    });
  if (free.isEmpty) {
    throw NoDevice(
      all.isEmpty
          ? 'There is no iPhone simulator. Add one in Xcode.'
          : 'Every iPhone simulator is in use. Name one with --simulator.',
    );
  }
  return free.first;
}

/// Every iPhone in the file `devicectl list devices --json-output` writes that
/// is paired and can be reached now.
List<HandsetDevice> iphones(String json) {
  final result = _object(json, 'devicectl')['result'];
  final devices = result is Map<String, Object?> ? result['devices'] : null;
  if (devices is! List) throw const NoDevice('devicectl listed no devices.');
  Map<String, Object?> part(Map<String, Object?> d, String key) =>
      switch (d[key]) {
        final Map<String, Object?> m => m,
        _ => const {},
      };
  return [
    for (final d in devices.whereType<Map<String, Object?>>())
      if ((
            part(d, 'hardwareProperties'),
            part(d, 'connectionProperties'),
            part(d, 'deviceProperties'),
          )
          case (final hw, final link, final about)
          when hw['deviceType'] == 'iPhone' &&
              hw['udid'] is String &&
              hw['reality'] != 'virtual' &&
              link['pairingState'] == 'paired' &&
              link['tunnelState'] != 'unavailable')
        HandsetDevice(
          udid: hw['udid']! as String,
          name: hw['marketingName'] as String? ?? 'iPhone',
          os: about['osVersionNumber'] as String? ?? '?',
          booted: true,
          simulator: false,
        ),
  ];
}

HandsetDevice pickIphone(String json, {String? want}) {
  final all = iphones(json);
  if (want != null) {
    return all.where((d) => d.udid == want).firstOrNull ??
        (throw const NoDevice(
          'The iPhone with that UDID is not connected and paired.',
        ));
  }
  return switch (all) {
    [final one] => one,
    [] => throw const NoDevice(
      'No paired iPhone is connected. Plug it in, unlock it and trust this Mac.',
    ),
    _ => throw const NoDevice(
      'More than one iPhone is connected. Name one with --iphone <UDID>.',
    ),
  };
}

/// Whether [bundleId] is in the file `devicectl device info apps` writes.
/// Throws rather than guess: "no" lets the run replace and remove the app.
bool appInstalled(String json, String bundleId) {
  final result = _object(json, 'devicectl')['result'];
  final apps = result is Map<String, Object?> ? result['apps'] : null;
  if (apps is! List) {
    throw const NoDevice("devicectl didn't say which apps are installed.");
  }
  return apps.any((a) => a is Map && a['bundleIdentifier'] == bundleId);
}

/// The app's own crash logs in what `devicectl device info files` writes for
/// systemCrashLogs. Any string in it that is such a file's path counts, as
/// Apple doesn't document the file's fields.
Set<String> crashLogs(String json) {
  final ours = RegExp(r'(^|/)Runner[-_.][^/]*\.(ips|crash)$');
  final found = <String>{};
  void walk(Object? v) {
    switch (v) {
      case final String s when ours.hasMatch(s):
        found.add(s);
      case final Map<Object?, Object?> m:
        m.values.forEach(walk);
      case final List<Object?> l:
        l.forEach(walk);
    }
  }

  walk(_object(json, 'devicectl'));
  // The same file as a bare name and as a path: keep the path.
  return {
    for (final p in found)
      if (p.contains('/') || !found.any((o) => o.endsWith('/$p'))) p,
  };
}
