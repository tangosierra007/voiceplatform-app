import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_zxing/flutter_zxing.dart';
import 'package:go_router/go_router.dart';

import '../../auth/auth.dart';
import '../../auth/links.dart';
import '../../calls/call_actions.dart' show micPermissionProvider;
import '../../theme/app_theme.dart';
import '../../widgets/vp_controls.dart';

/// "Scan the QR code instead": the camera is asked for when this opens (on
/// the tap), never earlier. Reads `vpapp://signin/<token>` from the end user
/// portal's "Sign in the VoicePlatform app".
class QrScreen extends ConsumerStatefulWidget {
  const QrScreen({super.key});

  @override
  ConsumerState<QrScreen> createState() => _QrScreenState();
}

class _QrScreenState extends ConsumerState<QrScreen> {
  bool _busy = false;
  String? _message;

  /// The camera was refused, or didn't start.
  bool _noCamera = false;

  static const _cameraOff =
      "The camera isn't available. If you turned it off for VoicePlatform, turn "
      'it on in Settings, or go back and sign in with your email.';

  /// Open Settings was tapped. Back from there the camera is tried again: the
  /// scanner doesn't, when it never started. Not after any other return, as
  /// Android's own question about the camera is one.
  bool _inSettings = false;
  int _camera = 0;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (!_inSettings) return;
        _inSettings = false;
        if (_noCamera) setState(() => _camera++);
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _onCamera(Exception? error) {
    if (mounted) setState(() => _noCamera = error != null);
  }

  /// The code the platform has refused. The camera reads it again every second
  /// for as long as it's in view.
  String? _refused;

  Future<void> _onScan(Code code) async {
    if (_busy) return;
    final token = qrSignInToken(code.text ?? '');
    if (token == null) {
      setState(() => _message = "That isn't a VoicePlatform sign-in code.");
      return;
    }
    if (token == _refused) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await ref.read(authProvider.notifier).completeWithQr(token);
    } on SignInFailure catch (e) {
      // With no answer, or one that isn't the platform's, it may still be good:
      // tried again.
      if (e.message != SignInFailure.offline) _refused = token;
      if (mounted && e.message.isNotEmpty) setState(() => _message = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewPaddingOf(context);
    // An email's link that failed, tapped with this page open.
    ref.listen(authProvider, (_, s) {
      final notice = s is NotSignedIn ? s.notice : null;
      if (notice != null) setState(() => _message = notice);
    });
    return Theme(
      data: AppTheme.callScreen(),
      child: Scaffold(
        backgroundColor: VpPalette.ink900,
        appBar: AppBar(
          backgroundColor: VpPalette.ink900,
          foregroundColor: VpPalette.grey100,
          leading: BackButton(onPressed: () => context.pop()),
          title: const Text('Scan the QR code'),
        ),
        body: Stack(
          children: [
            ReaderWidget(
              key: ValueKey(_camera),
              onScan: _onScan,
              onControllerCreated: (_, error) => _onCamera(error),
              codeFormat: Format.qrCode,
              showGallery: false,
              showToggleCamera: false,
              tryHarder: true,
              // Clear of the card below, which covered it.
              actionButtonsAlignment: Alignment.topLeft,
              showFlashlight: !_noCamera,
              // The scanner's own icons, with the name they lack.
              flashOffIcon: const Icon(
                Icons.flash_off,
                semanticLabel: 'Turn the torch on',
              ),
              flashOnIcon: const Icon(
                Icons.flash_on,
                semanticLabel: 'Turn the torch off',
              ),
            ),
            Positioned(
              // Open Settings is in here: clear of the home indicator and of a
              // folding iPhone's camera at the side.
              left: 16 + inset.left,
              right: 16 + inset.right,
              // Under the torch.
              top: _noCamera ? 16 : 80,
              bottom: math.max(32, inset.bottom + 8),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: SingleChildScrollView(
                  child: Semantics(
                    liveRegion: true,
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: VpPalette.ink900.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            _busy
                                ? 'Signing in'
                                : _noCamera
                                ? [?_message, _cameraOff].join('\n\n')
                                : _message ?? 'In the portal, open "Sign in the VoicePlatform app" and point the camera at the code.',
                            style: VpType.body.copyWith(
                              color: VpPalette.grey100,
                            ),
                          ),
                          if (_noCamera) ...[
                            const SizedBox(height: 10),
                            VpButton(
                              label: 'Open Settings',
                              kind: VpButtonKind.outline,
                              onPressed: () {
                                _inSettings = true;
                                ref.read(micPermissionProvider).openSettings();
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
