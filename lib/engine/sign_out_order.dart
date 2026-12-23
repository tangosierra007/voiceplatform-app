import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Which goes first when the user signs out: the engine's un-REGISTER, then the
/// request that tells the platform.
///
/// The request revokes the phone's SIP password. The platform challenges every
/// REGISTER once, so one still on its way when that happens is refused on its
/// second try, and a refused sign-in counts against the network's address.
class SignOutOrder {
  /// No longer than this for the un-REGISTER's answer. It takes two round trips,
  /// far less than this on any network that carries calls. A new sign-in waits
  /// 3 seconds at most for the old sign-out, which leaves the request one.
  static const limit = Duration(seconds: 2);

  /// The phone is being cleared for a sign-out. The un-REGISTER comes after it.
  Future<void>? clearing;

  /// The last un-REGISTER, until it has its answer or needs none. Never fails.
  Future<void>? unregister;

  /// When the platform may hear of a sign-out. Only the request waits here, never
  /// the screen or the clearing of the phone. Its signed record is kept by then,
  /// should the app end meanwhile.
  Future<void> unregistered() async {
    await clearing;
    await unregister?.timeout(limit, onTimeout: () {});
  }
}

final signOutOrderProvider = Provider<SignOutOrder>((ref) => SignOutOrder());
