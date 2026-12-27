import 'dart:async' show Timer;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:permission_handler/permission_handler.dart';
import 'package:vp_linphone/vp_linphone.dart'
    show VpCommandFailure, VpLinphoneEngine;

import '../auth/version.dart' show updateRequiredProvider;
import '../emergency/emergency.dart';
import '../engine/engine_provider.dart';
import '../nav/routes.dart' show isCallRoute, routerProvider;
import '../net/api.dart';
import '../screens/calls/call_widgets.dart' show callNoticeProvider;
import '../screens/calls/microphone_sheet.dart';
import 'calls_together.dart';
import 'dial_only.dart';
import 'me_state.dart';

/// RECORD_AUDIO: asked once at sign-in, after notifications and before the
/// full-screen sheet (FU43), and again when a call starts if refused (spec 22,
/// Microphone).
abstract interface class MicPermission {
  Future<bool> isGranted();

  /// Refused, so that only Settings can turn it on. False while it hasn't
  /// been asked for. Told apart on an iPhone only.
  Future<bool> isRefused();

  /// Asks the system once; true when granted.
  Future<bool> request();

  /// The app's page in the phone's Settings.
  Future<void> openSettings();

  /// POST_NOTIFICATIONS (Android 13+), asked once after sign-in: without it
  /// Telecom still rings, but no incoming-call notification shows (WS3).
  Future<void> requestNotifications();

  /// BLUETOOTH_CONNECT (Android 12+), asked once a call connects (never
  /// before answering), so headsets and car kits can carry it. Refusing
  /// leaves the earpiece and speaker. Nothing to ask on an iPhone: call audio
  /// over Bluetooth needs no permission there.
  Future<void> requestBluetooth();
}

class DeviceMicPermission implements MicPermission {
  const DeviceMicPermission();

  @override
  Future<bool> isGranted() => Permission.microphone.isGranted;

  /// On an iPhone permission_handler says "denied" for "not asked yet".
  @override
  Future<bool> isRefused() async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return false;
    try {
      final s = await Permission.microphone.status;
      return s.isPermanentlyDenied || s.isRestricted;
    } catch (_) {
      return false;
    }
  }

  /// A prompt already open (Answer while the sign-in ask is up) makes
  /// permission_handler throw; then the answer is whatever is granted now.
  @override
  Future<bool> request() async {
    try {
      return (await Permission.microphone.request()).isGranted;
    } catch (_) {
      return Permission.microphone.isGranted;
    }
  }

  @override
  Future<void> openSettings() => openAppSettings();

  @override
  Future<void> requestNotifications() async {
    try {
      if (!await Permission.notification.isGranted) {
        await Permission.notification.request();
      }
    } catch (_) {}
  }

  @override
  Future<void> requestBluetooth() async {
    if (defaultTargetPlatform == TargetPlatform.iOS) return;
    try {
      if (!await Permission.bluetoothConnect.isGranted) {
        await Permission.bluetoothConnect.request();
      }
    } catch (_) {}
  }
}

final micPermissionProvider = Provider<MicPermission>(
  (ref) => const DeviceMicPermission(),
);

/// What the call screens know beyond the engine's snapshot: the caller ID
/// each outgoing call used, and an attended transfer in progress.
@immutable
class CallBook {
  const CallBook({this.callerIds = const {}, this.transfer});

  final Map<String, CallerId?> callerIds;

  /// (call on hold, consult call) while "Talk to `<name>` first" is under way.
  final (String held, String consult)? transfer;

  CallBook copyWith({
    Map<String, CallerId?>? callerIds,
    (String, String)? transfer,
    bool clearTransfer = false,
  }) => CallBook(
    callerIds: callerIds ?? this.callerIds,
    transfer: clearTransfer ? null : transfer ?? this.transfer,
  );
}

final callBookProvider = NotifierProvider<CallBookNotifier, CallBook>(
  CallBookNotifier.new,
);

class CallBookNotifier extends Notifier<CallBook> {
  @override
  CallBook build() {
    final sub = ref.watch(callEngineProvider).calls.listen((c) {
      if (c.state != CallState.ended) return;
      final t = state.transfer;
      if (t != null && (t.$1 == c.id || t.$2 == c.id)) {
        state = state.copyWith(clearTransfer: true);
      }
    });
    ref.onDispose(sub.cancel);
    return const CallBook();
  }

  void usedCallerId(String callId, CallerId? id) =>
      state = state.copyWith(callerIds: {...state.callerIds, callId: id});

  void startTransfer(String held, String consult) =>
      state = state.copyWith(transfer: (held, consult));

  void endTransfer() => state = state.copyWith(clearTransfer: true);
}

/// Holds, resumes, transfers and merges that the engine had accepted and that
/// then failed. Only `CallFlow` says them, so each is said once. Only the
/// iPhone's engine sends any: Android's and the fake never do.
final commandFailuresProvider = Provider<Stream<VpCommandFailure>>((ref) {
  final engine = ref.watch(callEngineProvider);
  return engine is VpLinphoneEngine
      ? engine.commandFailures
      : const Stream.empty();
});

/// True, and said, when this is a test build that may not call [number]
/// ([dialOnlyProvider]). Asked after the emergency check.
bool refusedByTestBuild(
  BuildContext context,
  ProviderRead read,
  String number,
) {
  if (mayDial(read(dialOnlyProvider), number)) return false;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    const SnackBar(content: Text("This test build can't call that number.")),
  );
  return true;
}

/// Places a call from any screen (keypad, Recents, contacts, add call).
///
/// 1. Emergency numbers go to AppEmergency and the phone's dialler, before
///    anything else (APP6).
/// 2. The microphone is asked for now, and only now. Refused: AppMicrophone.
/// 3. A call already connected is put on hold first (Add call).
/// 4. The engine places it with the picked caller ID (null: the default).
Future<String?> startCall(
  BuildContext context,
  WidgetRef ref,
  String number, {
  CallerId? callerId,
}) => startCallWith(
  context,
  // Not ref.read: on an iPhone the engine answers once CallKit has let the call
  // out, and by then the call screen has taken the place of this widget.
  ProviderScope.containerOf(context, listen: false).read,
  number,
  callerId: callerId,
);

/// Reads providers.
typedef ProviderRead = T Function<T>(ProviderListenable<T> provider);

/// The call being placed, from the tap until the engine has it or refuses it. A
/// second tap meanwhile is a double tap: it neither makes another call nor says
/// that one failed.
class _Placing {
  /// Only for so long: an engine that never answers must not leave every later
  /// tap on Call without a word.
  static const tapsIgnoredFor = Duration(seconds: 3);

  Timer? _ignoring;
  bool get ignoresTaps => _ignoring?.isActive ?? false;

  /// The user goes to the phone's own dialler: a call that isn't out yet stays in.
  bool dropped = false;

  void begin() => _ignoring = Timer(tapsIgnoredFor, () {});
  void over() => _ignoring?.cancel();
}

/// The last one, in a list of one.
final _placingProvider = Provider<List<_Placing>>((ref) {
  final last = [_Placing()];
  ref.onDispose(() => last.single.over());
  return last;
});

/// [startCall] for code that holds a container rather than a WidgetRef.
Future<String?> startCallWith(
  BuildContext context,
  ProviderRead read,
  String number, {
  CallerId? callerId,
}) async {
  if (isEmergencyNumber(number)) {
    final sheet = showEmergencySheet(context, number);
    // The screen of a call that goes out now, or the microphone's sheet for it,
    // would take this one's place.
    try {
      read(_placingProvider).single
        ..dropped = true
        ..over();
    } catch (_) {}
    await sheet;
    return null;
  }
  if (refusedByTestBuild(context, read, number)) return null;
  // APP7: only the call that was up when the update became required goes on.
  if (read(updateRequiredProvider) != null) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('Update the app to make calls.')),
    );
    return null;
  }
  // Kept from here: an iPhone can refuse the call once the call screen is up,
  // and the screen the call was made from has gone by then.
  final messenger = ScaffoldMessenger.maybeOf(context);
  // Over before any sheet: the call can be made again from there.
  final last = read(_placingProvider);
  if (last.single.ignoresTaps) return null;
  final placing = last.first = _Placing()..begin();
  // What was said of the call before this one would stay on the call screen, as
  // if this one had failed.
  messenger?.clearSnackBars();

  final mic = read(micPermissionProvider);
  final bool allowed;
  try {
    allowed = await mic.isGranted() || await mic.request();
  } catch (_) {
    placing.over();
    rethrow;
  }
  if (!allowed) {
    placing.over();
    if (context.mounted && !placing.dropped) {
      await showMicrophoneSheet(context, number: number, callerId: callerId);
    }
    return null;
  }
  // BLUETOOTH_CONNECT is asked by CallFlow once the call connects.
  final engine = read(callEngineProvider);
  final held = <String>[];
  // The new call didn't start: the call put on hold for it comes back.
  Future<void> resumeHeld() async {
    for (final id in held) {
      try {
        await engine.resume(id);
      } on CallEngineError {
        // Ended meanwhile.
      }
    }
  }

  final id = callerId ?? read(selectedCallerIdProvider);
  final together = read(callsTogetherProvider.notifier);
  final asked = <String>[];
  try {
    for (final c in engine.activeCalls) {
      if (c.state == CallState.connected) {
        asked.add(c.id);
        together.holdingForACall(c.id);
        await engine.hold(c.id);
        held.add(c.id);
      }
    }
    if (placing.dropped) {
      await resumeHeld();
      return null;
    }
    final callId = await engine.call(
      number,
      callerId: id == null || id.isDefault ? null : id.value,
    );
    placing.over();
    read(callBookProvider.notifier).usedCallerId(callId, id);
    return callId;
  } on CallEngineError catch (e) {
    placing.over();
    await resumeHeld();
    switch (e) {
      case EmergencyNumberUseDialler():
        if (context.mounted) await showEmergencySheet(context, number);
      case MicrophoneDenied():
        if (!context.mounted || placing.dropped) return null;
        await showMicrophoneSheet(context, number: number, callerId: callerId);
      default:
        // Tapped again meanwhile: that call is the one that counts.
        if (!identical(last.single, placing)) return null;
        final text = e is NotRegistered
            ? 'Not connected yet. Try again in a moment.'
            : "The call didn't start. Try again.";
        // Another call is up and on the screen: a snack bar would cover Hang
        // up there.
        if (engine.activeCalls.isNotEmpty &&
            isCallRoute(
              read(routerProvider).routerDelegate.currentConfiguration.uri.path,
            )) {
          read(callNoticeProvider.notifier).say(text);
        } else if (messenger?.mounted == true) {
          messenger!.showSnackBar(SnackBar(content: Text(text)));
        }
    }
  } catch (_) {
    placing.over();
    await resumeHeld();
    rethrow;
  } finally {
    together.heldForACall(asked);
  }
  return null;
}

/// "Call from my desk phone instead" (A1): the platform rings the desk phone,
/// then the number (`POST /calls/via-desk-phone`; WS1 1.3b builds it, the
/// mock answers today). Returns the desk phone's name, for example
/// `Desk phone 202`.
typedef DeskPhoneCall = Future<String> Function(
  String number,
  CallerId? callerId,
);

final deskPhoneCallProvider = Provider<DeskPhoneCall>((ref) {
  return (number, callerId) async {
    // The platform would make the call, so the engine never sees it.
    if (!mayDial(ref.read(dialOnlyProvider), number)) {
      throw const InvalidState('This test build may not call that number');
    }
    final r = await ref
        .read(appApiProvider)
        .calls
        .postCallsViaDeskPhone(
          body: ViaDeskPhoneInput(
            number: number,
            callerId: callerId == null || callerId.isDefault
                ? null
                : callerId.value,
          ),
        );
    return r.deskPhone;
  };
});
