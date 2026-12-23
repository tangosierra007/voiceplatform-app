import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show KeepAliveLink;

import '../net/api.dart';

/// Per-user lists live only as long as the account that fetched them (FU463).
///
/// Riverpod keeps a provider's last value while it loads again and after an
/// error, and a provider nobody listens to keeps its value until it is read
/// again. So a list kept across a sign-out showed the last person's calls,
/// messages or colleagues to the next one until their own answer came, and
/// for good if that failed.
///
/// So each per-user list is `autoDispose`, and while someone is signed in it
/// holds one [KeepAliveLink] here ([AccountCacheRef.keepForAccount]): kept
/// as before while signed in, even with no screen on it. Sign-out and the
/// next sign-in close every link ([dropAll]): a list no screen shows is
/// disposed, one still on screen goes with its screen, and the next account
/// starts with no value at all (loading, then its own answer or its error).
class AccountCache {
  final _links = <KeepAliveLink>{};

  /// Links held now (tests).
  int get length => _links.length;

  /// Lets go of every list held for the account that is leaving.
  void dropAll() {
    final links = [..._links];
    _links.clear();
    for (final l in links) {
      l.close();
    }
  }
}

final accountCacheProvider = Provider<AccountCache>((ref) => AccountCache());

extension AccountCacheRef on Ref {
  /// Keeps this `autoDispose` provider until the account changes, when
  /// someone is signed in (an access token is held). Signed out, nothing is
  /// kept: the provider goes as soon as nothing listens.
  void keepForAccount() {
    if (read(accessTokenProvider) == null) return;
    final cache = read(accountCacheProvider);
    final link = keepAlive();
    cache._links.add(link);
    onDispose(() => cache._links.remove(link));
  }
}
