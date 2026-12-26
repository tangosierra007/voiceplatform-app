import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/phone.dart';
import 'vp_list.dart';

/// The published copy of docs/store/privacy-policy.md, as in both listings.
const privacyPolicyUrl =
    'https://tangosierra007.github.io/voiceplatform-app/privacy/';

/// iPhone: the privacy policy, opened in the browser. App Review wants a link
/// inside the app, easy to reach (guideline 5.1.1(i)). Draws nothing on
/// Android, whose screens stay as designed.
class PrivacyPolicyLink extends ConsumerWidget {
  const PrivacyPolicyLink({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      return const SizedBox.shrink();
    }
    return VpLink(
      'Privacy policy',
      size: 12,
      onTap: () => ref.read(phoneLauncherProvider).openUrl(privacyPolicyUrl),
    );
  }
}
