import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'device_model.dart' as device;

/// What the app asks of the phone itself: its dialler and the store.
abstract interface class PhoneLauncher {
  /// True when something on the phone handles a tel: number (Android:
  /// ACTION_DIAL resolves).
  Future<bool> canDial();

  /// Hands [number] to the phone's own dialler. Android opens it with the
  /// number filled in (ACTION_DIAL: the user presses call there; the app
  /// holds no CALL_PHONE permission). iPhone shows the system's own "Call"
  /// confirmation over the app instead.
  Future<void> openDialler(String number);

  /// Opens the store listing (or any https URL).
  Future<void> openUrl(String url);

  /// iPhone: opens Apple's TestFlight app when this build came from it. False
  /// when it didn't, or the app isn't there. Always false on Android.
  Future<bool> openTestFlight();
}

class AndroidPhoneLauncher implements PhoneLauncher {
  const AndroidPhoneLauncher();

  static AndroidIntent _dial(String number) =>
      AndroidIntent(action: 'android.intent.action.DIAL', data: 'tel:$number');

  @override
  Future<bool> canDial() async =>
      (await _dial('000').canResolveActivity()) ?? false;

  @override
  Future<void> openDialler(String number) => _dial(number).launch();

  @override
  Future<void> openUrl(String url) =>
      AndroidIntent(action: 'android.intent.action.VIEW', data: url).launch();

  @override
  Future<bool> openTestFlight() async => false;
}

/// The iPhone didn't open its dialler. The emergency sheet stays up and says
/// what to do instead.
class DiallerNotOpened implements Exception {
  const DiallerNotOpened();

  @override
  String toString() => 'DiallerNotOpened';
}

/// iPhone, through the `voiceplatform/phone` channel. The Swift side is a
/// FlutterMethodChannel (standard codec) set up with the Flutter engine,
/// before the first frame, and must hold to this:
///
/// - `canDial`, no arguments, returns Bool:
///   `UIApplication.shared.canOpenURL(URL(string: "tel:000")!)`. It only
///   asks; nothing opens.
/// - `openDialler`, arguments `{"number": String}` (digits, with a leading +
///   at most), returns Bool: `UIApplication.shared.open` of `tel:<number>`,
///   answering with what its completion handler was given. Never
///   `telprompt:` (private).
/// - `openUrl`, arguments `{"url": String}`, returns Bool: the same `open`,
///   for https only; anything else answers false.
/// - `openTestFlight`, no arguments, returns Bool: opens the TestFlight app,
///   and answers false when this build didn't come from there (IOS-65).
///
/// This is the emergency path (APP6). It must work before sign-in and with
/// every permission refused, so the handler asks for no permission, waits
/// for nothing (not the engine, CallKit or the network), runs on the main
/// thread, and is registered whatever else fails at launch. The number is
/// never logged.
class IosPhoneLauncher implements PhoneLauncher {
  const IosPhoneLauncher({this.isIpad = device.isIpad});

  final Future<bool> Function() isIpad;

  static const channel = MethodChannel('voiceplatform/phone');

  /// No answer is not "can't call": an iPhone has a dialler, so the button
  /// stays and [openDialler] reports a failure. An iPad says it can, because
  /// it passes calls to a nearby iPhone; nobody should depend on that in an
  /// emergency, so the answer there is always no (IOS-10).
  @override
  Future<bool> canDial() async {
    try {
      if (await channel.invokeMethod<bool>('canDial') == false) return false;
    } catch (_) {
      // Taken as yes.
    }
    return !await isIpad();
  }

  @override
  Future<void> openDialler(String number) async {
    bool? opened;
    try {
      opened = await channel.invokeMethod<bool>('openDialler', {
        'number': number.replaceAll(RegExp('[^0-9+]'), ''),
      });
    } catch (_) {
      // Reported below.
    }
    if (opened != true) throw const DiallerNotOpened();
  }

  @override
  Future<void> openUrl(String url) async {
    if (Uri.tryParse(url)?.scheme != 'https') return;
    await channel.invokeMethod<bool>('openUrl', {'url': url});
  }

  @override
  Future<bool> openTestFlight() async {
    try {
      return await channel.invokeMethod<bool>('openTestFlight') ?? false;
    } catch (_) {
      return false;
    }
  }
}

/// What the emergency sheet goes by until [PhoneLauncher.canDial] answers, so
/// an iPhone has its button from the first frame. Only a device known to be
/// an iPad has none (IOS-10); a model not known yet counts as an iPhone. Null
/// on Android: its answer comes at once, and the sheet leaves the button's
/// place empty until then.
bool? get canDialAtOnce => defaultTargetPlatform == TargetPlatform.iOS
    ? device.knownIpad != true
    : null;

final phoneLauncherProvider = Provider<PhoneLauncher>(
  (ref) => defaultTargetPlatform == TargetPlatform.iOS
      ? const IosPhoneLauncher()
      : const AndroidPhoneLauncher(),
);
