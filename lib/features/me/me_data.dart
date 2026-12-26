import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../calls/numbers.dart';
import '../../net/api.dart';
import '../../net/retry.dart';
import '../loaded_list.dart';

final callSettingsProvider = FutureProvider.autoDispose<CallSettings?>((
  ref,
) async {
  if (ref.watch(accessTokenProvider) == null) return null;
  return ref.keepOnceAnswered(ref.watch(appApiProvider).me.getMeCallSettings());
});

/// `PATCH /me/call-settings` with a hand-built body: the contract clears a
/// number with an explicit `null`, which the generated model leaves out
/// (`include_if_null: false` everywhere else). A blank number is sent as
/// `null`, never as an empty string.
typedef CallSettingsSave = Future<CallSettings> Function({
  required int ringSeconds,
  required String? followMeTo,
  required int? followMeSeconds,
  required bool? followMeConfirm,
  required String? forwardAlwaysTo,
});

/// The server refused a number (422): `invalid_number`, `number_barred`, or
/// `forward_to_own_number` (one of the tenant's own numbers, decision 187),
/// with the [message] to show as it is.
class CallSettingsRefused implements Exception {
  const CallSettingsRefused(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => 'CallSettingsRefused($code)';
}

String? _numberOrNull(String? n) =>
    n == null || n.trim().isEmpty ? null : dialDigits(n);

final callSettingsSaveProvider = Provider<CallSettingsSave>((ref) {
  return ({
    required ringSeconds,
    required followMeTo,
    required followMeSeconds,
    required followMeConfirm,
    required forwardAlwaysTo,
  }) async {
    final mobile = _numberOrNull(followMeTo);
    try {
      final r = await ref
          .read(dioProvider)
          .patch<Map<String, Object?>>(
            '/me/call-settings',
            data: <String, Object?>{
              'ringSeconds': ringSeconds,
              'followMeTo': mobile,
              if (mobile != null) 'followMeSeconds': followMeSeconds,
              if (mobile != null) 'followMeConfirm': followMeConfirm,
              'forwardAlwaysTo': _numberOrNull(forwardAlwaysTo),
            },
          );
      return CallSettings.fromJson(r.data!);
    } on DioException catch (e) {
      // Only a 422 with words to show is a refusal; anything else (no body,
      // plain text, no or empty message) is an ordinary failure.
      final data = e.response?.data;
      final message = data is Map<String, Object?> && data['message'] is String
          ? (data['message']! as String).trim()
          : '';
      if (e.response?.statusCode == 422 && message.isNotEmpty) {
        final code = (data as Map<String, Object?>)['error'];
        throw CallSettingsRefused(code is String ? code : '', message);
      }
      rethrow;
    }
  };
});

/// The office-hours schedule this user may change (the first one).
/// Only fetched with `permissions.officeHours`.
final officeHoursProvider = FutureProvider.autoDispose<OfficeHours?>((
  ref,
) async {
  if (ref.watch(accessTokenProvider) == null) return null;
  final me = await ref.watch(meProvider.future);
  if (me == null || !me.permissions.officeHours) return null;
  final list = await ref.keepOnceAnswered(
    ref.watch(appApiProvider).me.getMeOfficeHours(),
  );
  return list.firstOrNull;
});

final devicesProvider = FutureProvider.autoDispose<List<DeviceSummary>>((
  ref,
) async {
  if (ref.watch(accessTokenProvider) == null) return const [];
  return ref.keepOnceAnswered(ref.watch(appApiProvider).device.getMeDevices());
});

final recordingsProvider = FutureProvider.autoDispose<List<Recording>>((
  ref,
) async {
  if (ref.watch(accessTokenProvider) == null) return const [];
  return ref.keepOnceAnswered(_recordingsPage(ref.watch(appApiProvider)));
});

Future<Paged<Recording>> _recordingsPage(AppApi api, {String? before}) async {
  final p = await api.recordings.getRecordings(before: before);
  return Paged(p.items, p.nextBefore);
}

/// The recordings on the phone: [recordingsProvider]'s page and the older ones
/// scrolled to.
final loadedRecordingsProvider =
    NotifierProvider.autoDispose<LoadedRecordings, Loaded<Recording>>(
      LoadedRecordings.new,
    );

class LoadedRecordings extends LoadedList<Recording> {
  @override
  ProviderListenable<AsyncValue<List<Recording>>> get newest =>
      recordingsProvider;

  @override
  bool get byPosition => true;

  @override
  Future<List<Recording>> older(String cursor) =>
      _recordingsPage(ref.read(appApiProvider), before: cursor);

  @override
  Future<void> askNewest() {
    ref.invalidate(recordingsProvider);
    return ref.read(recordingsProvider.future);
  }

  @override
  String idOf(Recording item) => item.id;
  @override
  DateTime atOf(Recording item) => item.at;
}

/// When Do not disturb ends, if it was set with an end.
final dndUntilProvider = NotifierProvider<DndUntilNotifier, DateTime?>(
  DndUntilNotifier.new,
);

class DndUntilNotifier extends Notifier<DateTime?> {
  @override
  DateTime? build() {
    // Answers only, as `myStatusProvider`: not the old end while `/me` loads.
    ref.listen(meProvider, (_, me) {
      if (!me.isLoading && !me.hasError) state = me.value?.status.dndUntil;
    });
    return ref.read(meProvider).value?.status.dndUntil;
  }

  void set(DateTime? until) => state = until;
}

/// "Desk phone and app 15 s, then voicemail".
String callSettingsSummary(CallSettings s) {
  final forward = s.forwardAlwaysTo;
  if (forward != null && forward.isNotEmpty) {
    return 'All calls go to ${formatAuNumber(forward)}';
  }
  final devices = [
    for (final d in s.ringDevices)
      switch (d) {
        CallSettingsRingDevices.deskPhone => 'desk phone',
        CallSettingsRingDevices.apps => 'app',
        _ => 'mobile',
      },
  ];
  final ring = devices.isEmpty ? 'Nothing rings' : devices.join(' and ');
  final parts = [
    '${ring[0].toUpperCase()}${ring.substring(1)} ${s.ringSeconds} s',
    if (s.followMeTo != null && s.followMeTo!.isNotEmpty)
      '${formatAuNumber(s.followMeTo!)}${s.followMeSeconds == null ? '' : ' ${s.followMeSeconds} s'}',
    s.thenTo == CallSettingsThenTo.hangup ? 'end the call' : 'voicemail',
  ];
  return parts.join(', then ');
}

/// "This Pixel 8, Windows PC".
String devicesSummary(List<DeviceSummary> devices) => [
  for (final d in devices)
    if (d.kind != DeviceSummaryKind.deskPhone &&
        d.kind != DeviceSummaryKind.dect)
      d.isThisDevice ? 'This ${d.label}' : d.label,
].join(', ');
