import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

/// The phone's model for DeviceInfo at sign-in, for example `Pixel 8` or
/// `iPhone 15 Pro`. Read before the first screen, so [knownIpad] is set by the
/// time anyone could open the emergency sheet. iOS gets a second to answer:
/// no answer must not keep the app, and that sheet, from opening.
Future<String> readDeviceModel([DeviceInfoPlugin? plugin]) async {
  final p = plugin ?? DeviceInfoPlugin();
  try {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return _fit((await p.androidInfo).model);
      case TargetPlatform.iOS:
        final i = await _iosInfo(p).timeout(const Duration(seconds: 1));
        return iosModel(modelName: i.modelName, machine: i.utsname.machine);
      default:
    }
  } catch (_) {
    // Fall through.
  }
  return defaultTargetPlatform == TargetPlatform.iOS ? 'iPhone' : 'Android';
}

/// Whether this is an iPad (see [isIpad]), once iOS has said; null until then.
bool? get knownIpad => _knownIpad;
bool? _knownIpad;

@visibleForTesting
void forgetIpad() => _knownIpad = null;

/// Asks iOS, and keeps what it says about [knownIpad], also when the answer
/// comes after the caller gave up waiting.
Future<IosDeviceInfo> _iosInfo(DeviceInfoPlugin p) async {
  final i = await p.iosInfo;
  _knownIpad =
      i.model.startsWith('iPad') ||
      i.utsname.machine.startsWith('iPad') ||
      i.isiOSAppOnMac ||
      i.isiOSAppOnVision;
  return i;
}

/// True on an iPad, and on a Mac or Vision Pro running the iPad app. By the
/// model iOS gives, never the window: a wide iPhone is still an iPhone. No
/// answer within a second counts as an iPhone, so nothing here can keep the
/// emergency button from one.
Future<bool> isIpad([DeviceInfoPlugin? plugin]) async {
  if (defaultTargetPlatform != TargetPlatform.iOS) return false;
  try {
    if (_knownIpad == null) {
      await _iosInfo(plugin ?? DeviceInfoPlugin())
          .timeout(const Duration(seconds: 1));
    }
    return _knownIpad ?? false;
  } catch (_) {
    return false;
  }
}

/// The model's selling name; for one newer than the plugin's list, Apple's
/// identifier (`iPhone19,1`), which still tells two phones apart.
String iosModel({required String modelName, required String machine}) {
  for (final m in [modelName, machine]) {
    final t = m.trim();
    if (t.isNotEmpty && t.toLowerCase() != 'unknown') return _fit(t);
  }
  return 'iPhone';
}

/// The contract's limit.
String _fit(String model) => model.length > 64 ? model.substring(0, 64) : model;
