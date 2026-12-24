import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/version.dart';
import '../../net/api.dart';
import '../../platform/phone.dart';
import '../../theme/app_theme.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_fit_column.dart';
import '../../widgets/vp_icons.dart';

const _playListing =
    'https://play.google.com/store/apps/details?id=au.com.voiceplatform.app';

/// The only two places an iPhone app is updated from.
const _appleStores = {'apps.apple.com', 'testflight.apple.com'};

/// Where "Update" goes: the API's address, else Play's on Android. Null on an
/// iPhone the platform has no address of Apple's for: neither store's front
/// page has our update on it (IOS-65).
String? storeListing(AppConfig? config) {
  final url = config?.storeUrl;
  if (defaultTargetPlatform != TargetPlatform.iOS) return url ?? _playListing;
  final link = Uri.tryParse(url ?? '');
  final usable =
      link != null &&
      link.isScheme('https') &&
      _appleStores.contains(link.host) &&
      link.userInfo.isEmpty &&
      link.port == 443 &&
      link.pathSegments.any((s) => s.isNotEmpty);
  // As it was checked, not as it came.
  return usable ? '$link' : null;
}

/// What to do by hand, when the app can't open the right place itself.
const updateByHand =
    'Open the app you got VoicePlatform from, TestFlight or the App Store, and '
    "update it there. If there's no update, ask your administrator.";

/// Opens the store, or TestFlight in a build that came from it. False when
/// neither can be opened: show [updateByHand].
Future<bool> _openUpdate(PhoneLauncher phone, AppConfig? config) async {
  final store = storeListing(config);
  if (store == null) return phone.openTestFlight();
  await phone.openUrl(store);
  return true;
}

/// AppUpdate: below the minimum version (APP7). Blocking: no back, no other
/// route while it holds.
class UpdateScreen extends ConsumerStatefulWidget {
  const UpdateScreen({super.key});

  @override
  ConsumerState<UpdateScreen> createState() => _UpdateScreenState();
}

class _UpdateScreenState extends ConsumerState<UpdateScreen> {
  bool _byHand = false;

  Future<void> _update() async {
    final opened = await _openUpdate(
      ref.read(phoneLauncherProvider),
      ref.read(updateRequiredProvider),
    );
    if (mounted) setState(() => _byHand = !opened);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final version = ref.watch(apiConfigProvider).appVersion;
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: VpFitPage(
            side: 32,
            children: [
              const SizedBox(height: 90),
              VpIconTile(
                icon: VpIcon.update,
                size: 72,
                radius: 20,
                iconSize: 34,
                background: c.brandTint,
                colour: c.brandText,
              ),
              const SizedBox(height: 16),
              Semantics(
                header: true,
                child: VpWordSafeText(
                  'Update to keep calling',
                  textAlign: TextAlign.center,
                  style: vpTitle(context),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'This version ($version) can no longer make or take calls. '
                'The update takes about a minute. Calls ring your desk phone in the meantime.',
                textAlign: TextAlign.center,
                style: vpMuted(context),
              ),
              if (_byHand) ...[
                const SizedBox(height: 16),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    updateByHand,
                    textAlign: TextAlign.center,
                    style: VpType.small.copyWith(color: c.text),
                  ),
                ),
              ],
              const VpFit.gap(16, least: 16, fill: true),
              SizedBox(
                width: double.infinity,
                child: VpButton(label: 'Update now', onPressed: _update),
              ),
              const SizedBox(height: 10),
              Text(
                "For emergencies, use your phone's dialler.",
                textAlign: TextAlign.center,
                // 12 px on the artboard's inherited 22 px line.
                style: vpMuted(context, size: 12, line: 22),
              ),
              SizedBox(height: 20 + vpBottomInset(context)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Between the minimum and recommended versions: once a day, dismissible.
class UpdateBanner extends ConsumerWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(updateBannerProvider)) return const SizedBox.shrink();
    final c = context.vp;
    final banner = ref.read(updateBannerProvider.notifier);
    // At large text the buttons go under the words, which beside them ran down
    // the page a letter or two a line.
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    final words = Text(
      'A new version of the app is ready.',
      style: VpType.small.copyWith(color: c.text),
    );
    final buttons = [
      TextButton(
        onPressed: () async {
          // Read first: the banner is gone once it's dismissed.
          final phone = ref.read(phoneLauncherProvider);
          final config = ref.read(appConfigProvider);
          final messenger = ScaffoldMessenger.maybeOf(context);
          unawaited(banner.dismiss());
          if (await _openUpdate(phone, config)) return;
          messenger?.showSnackBar(
            const SnackBar(
              content: Text(updateByHand),
              duration: Duration(seconds: 10),
            ),
          );
        },
        child: const Text('Update'),
      ),
      TextButton(
        onPressed: banner.dismiss,
        style: TextButton.styleFrom(foregroundColor: c.text),
        child: const Text('Not now'),
      ),
    ];
    return Semantics(
      container: true,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        decoration: BoxDecoration(
          color: c.info100,
          borderRadius: BorderRadius.circular(VpRadius.md),
        ),
        child: large
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  words,
                  Wrap(alignment: WrapAlignment.end, children: buttons),
                ],
              )
            : Row(
                children: [
                  Expanded(child: words),
                  ...buttons,
                ],
              ),
      ),
    );
  }
}
