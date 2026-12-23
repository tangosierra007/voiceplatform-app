import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth.dart';
import '../net/api.dart';
import '../theme/app_theme.dart';
import '../widgets/vp_icons.dart';
import 'shell_status.dart';

/// `GET /me` failed with no answer held: said on every tab, so the tab set
/// never looks confident when it isn't. Drawn as AppOffline's banner (ink
/// card, amber icon, grey text). No artboard has this state; the copy
/// follows the sign-in screens' "Can't reach VoicePlatform". Also said here:
/// the platform refuses the phone's clock ([wrongClockProvider]).
class MeFailedBanner extends ConsumerWidget {
  const MeFailedBanner({super.key, required this.status});

  final ShellStatus status;

  static const title = "Can't reach VoicePlatform";
  static const unknownTabs = 'Some tabs may be missing until the app connects.';
  static const knownTabs =
      'Your tabs are as this phone last saw them. Details may be out of date.';

  static const clockTitle = "Check this phone's date and time";
  static const clockBody =
      "VoicePlatform can't connect until they're right. Let the phone set them "
      'automatically in its settings.';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clock = ref.watch(wrongClockProvider);
    final body = clock
        ? clockBody
        : (status.tabsKnown ? knownTabs : unknownTabs);
    void again() {
      if (clock) {
        ref.read(authProvider.notifier).clockAgain();
      } else {
        ref.invalidate(meProvider);
      }
    }

    // At large text the button goes under the words, which beside it ran down
    // the page a letter or two a line.
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    final words = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '${clock ? clockTitle : title}\n',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              fontVariations: [FontVariation('wght', 700)],
            ),
          ),
          TextSpan(text: body),
        ],
      ),
      style: VpType.body.copyWith(
        fontSize: 13,
        height: 19 / 13,
        color: VpPalette.grey100,
      ),
    );
    final retry = Semantics(
      container: true,
      button: true,
      label: 'Try again',
      onTap: again,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: again,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Center(
              widthFactor: 1,
              child: Text(
                'Try again',
                maxLines: 1,
                style: VpType.body.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  fontVariations: const [FontVariation('wght', 700)],
                  color: VpPalette.grey100,
                  decoration: TextDecoration.underline,
                  decorationColor: VpPalette.grey100,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        decoration: BoxDecoration(
          color: VpPalette.ink900,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: VpSvgIcon(
                VpIcon.wifiOff,
                size: 20,
                colour: VpPalette.warning300,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: large
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        words,
                        Align(alignment: Alignment.centerRight, child: retry),
                      ],
                    )
                  : words,
            ),
            if (!large) retry,
          ],
        ),
      ),
    );
  }
}
