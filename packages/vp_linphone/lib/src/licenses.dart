import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A component compiled into the liblinphone SDK's native libraries and the
/// licence texts that ship for it in `packages/vp_linphone/licenses/`.
/// NOTICE (repository root) lists the same components with their source.
final class BundledLicence {
  const BundledLicence(this.name, this.files, {this.note});
  final String name;

  /// Paths under `licenses/`; empty when no text could be obtained.
  final List<String> files;
  final String? note;
}

const String _notObtained =
    'The upstream licence text for this component could not be obtained or '
    'confirmed for the version in the liblinphone SDK. See NOTICE in the '
    'source repository.';

/// Kept in step with NOTICE and the licenses/ folder (test/licenses_test.dart).
const List<BundledLicence> bundledLicences = [
  // Belledonne Communications, from linphone-sdk 5.5.49 (exact).
  BundledLicence('liblinphone', ['LICENSE.liblinphone']),
  BundledLicence('mediastreamer2', ['LICENSE.mediastreamer2']),
  BundledLicence('oRTP', ['LICENSE.ortp']),
  BundledLicence('bctoolbox', ['LICENSE.bctoolbox']),
  BundledLicence('belle-sip', ['LICENSE.belle-sip']),
  BundledLicence('belr', ['LICENSE.belr']),
  BundledLicence('bzrtp', ['LICENSE.bzrtp']),
  BundledLicence('lime', ['LICENSE.lime']),
  BundledLicence('postquantumcryptoengine', ['LICENSE.postquantumcryptoengine']),
  BundledLicence('msaaudio', ['LICENSE.msaaudio']),
  BundledLicence('msandroidcamera2', ['LICENSE.msandroidcamera2']),
  BundledLicence('mswebrtc', ['LICENSE.mswebrtc']),
  BundledLicence('Ooura FFT (in mswebrtc)', ['LICENSE.mswebrtc-ooura']),
  BundledLicence('Abseil (in mswebrtc)', ['LICENSE.mswebrtc-abseil']),
  // Third-party code in the native libraries.
  BundledLicence('opus', ['LICENSE.opus']),
  BundledLicence('speex', ['LICENSE.speex']),
  BundledLicence('libvpx', ['LICENSE.libvpx', 'LICENSE.libvpx-patents']),
  BundledLicence('libsrtp', ['LICENSE.libsrtp']),
  BundledLicence('mbedTLS', ['LICENSE.mbedtls']),
  BundledLicence('zlib', ['LICENSE.zlib']),
  BundledLicence('SQLite', ['LICENSE.sqlite']),
  BundledLicence('libjpeg-turbo', ['LICENSE.libjpeg-turbo', 'LICENSE.libjpeg-turbo-ijg']),
  BundledLicence('dav1d', ['LICENSE.dav1d']),
  BundledLicence('jsoncpp', ['LICENSE.jsoncpp']),
  BundledLicence('ZXing-C++', ['LICENSE.zxing-cpp']),
  BundledLicence('xerces-c', ['LICENSE.xerces-c', 'LICENSE.xerces-c-notice']),
  BundledLicence('soci', ['LICENSE.soci']),
  BundledLicence('CodeSynthesis XSD runtime (libxsd, in liblinphone)', [
    'LICENSE.xsd',
    'LICENSE.xsd-flosse',
    'LICENSE.xsd-gplv2',
  ]),
  BundledLicence('libyuv', ['LICENSE.libyuv', 'LICENSE.libyuv-patents']),
  BundledLicence('libxml2', ['LICENSE.libxml2']),
  BundledLicence('OpenLDAP', ['LICENSE.openldap', 'LICENSE.openldap-copyright']),
  BundledLicence('liboqs (ML-KEM)', ['LICENSE.liboqs']),
  BundledLicence('LLVM libc++', ['LICENSE.libc++']),
  BundledLicence('aom (AV1)', ['LICENSE.aom', 'LICENSE.aom-patents']),
  BundledLicence('GSM 06.10', ['LICENSE.gsm']),
  BundledLicence('decaf (Ed448)', ['LICENSE.decaf']),
  BundledLicence('WebRTC audio processing (in mswebrtc)', [
    'LICENSE.mswebrtc-webrtc',
    'LICENSE.mswebrtc-webrtc-patents',
  ]),
  BundledLicence('BroadVoice16', [], note: _notObtained),
];

/// The components in the iOS frameworks (ios/vp_linphone/Package.swift), in the
/// order of NOTICE's iOS section. Not Android's list: the iOS build has no
/// video, takes SQLite, zlib and libxml2 from iOS, and its texts were checked
/// against Belledonne's exact sources. Texts the two share are one file.
const List<BundledLicence> iosBundledLicences = [
  // Belledonne Communications, from linphone-sdk 5.5.49 (exact).
  BundledLicence('liblinphone', ['LICENSE.liblinphone']),
  BundledLicence('mediastreamer2', ['LICENSE.mediastreamer2']),
  BundledLicence('oRTP', ['LICENSE.ortp']),
  BundledLicence('bctoolbox', ['LICENSE.bctoolbox']),
  BundledLicence('belcard', ['LICENSE.belcard']),
  BundledLicence('belle-sip', ['LICENSE.belle-sip']),
  BundledLicence('belr', ['LICENSE.belr']),
  BundledLicence('bzrtp', ['LICENSE.bzrtp']),
  BundledLicence('lime', ['LICENSE.lime']),
  BundledLicence('mswebrtc', ['LICENSE.mswebrtc']),
  BundledLicence('Ooura FFT (in mswebrtc)', ['LICENSE.mswebrtc-ooura']),
  BundledLicence('Abseil (in mswebrtc)', ['LICENSE.mswebrtc-abseil']),
  BundledLicence('WebRTC audio processing (in mswebrtc)', [
    'LICENSE.mswebrtc-webrtc',
    'LICENSE.mswebrtc-webrtc-patents',
  ]),
  BundledLicence('CodeSynthesis XSD runtime (libxsd, in liblinphone)', [
    'LICENSE.xsd',
    'LICENSE.xsd-flosse',
    'LICENSE.xsd-gplv2',
  ]),
  // Third-party code kept inside Belledonne's own source trees.
  BundledLicence('dns.c by William Ahern (in belle-sip)', ['LICENSE.belle-sip-dns']),
  BundledLicence('md5.c by L. Peter Deutsch (in belle-sip)', ['LICENSE.belle-sip-md5']),
  BundledLicence('G.711 by Sun Microsystems (in mediastreamer2)', ['LICENSE.mediastreamer2-g711']),
  BundledLicence('G.722 by Steve Underwood (in mediastreamer2)', ['LICENSE.mediastreamer2-g722']),
  BundledLicence('Kiss FFT (in mediastreamer2)', ['LICENSE.mediastreamer2-kiss-fft']),
  BundledLicence('Speex filters (in mediastreamer2)', ['LICENSE.mediastreamer2-dsptools']),
  BundledLicence('aqsnd.m by Hiroki Mori (in mediastreamer2)', ['LICENSE.mediastreamer2-aqsnd']),
  // Third-party code.
  BundledLicence('Matroska (bcmatroska2)', ['LICENSE.bcmatroska2-corec', 'LICENSE.bcmatroska2-matroska']),
  BundledLicence('opus', ['LICENSE.opus']),
  BundledLicence('speex', ['LICENSE.speex']),
  BundledLicence('libsrtp', ['LICENSE.libsrtp']),
  BundledLicence('mbedTLS', ['LICENSE.mbedtls']),
  BundledLicence('decaf (Ed448)', ['LICENSE.decaf']),
  BundledLicence('GSM 06.10', ['LICENSE.gsm-belledonne']),
  BundledLicence('jsoncpp', ['LICENSE.jsoncpp']),
  BundledLicence('soci', ['LICENSE.soci']),
  BundledLicence('xerces-c', ['LICENSE.xerces-c', 'LICENSE.xerces-c-notice']),
  BundledLicence('OpenLDAP', ['LICENSE.openldap', 'LICENSE.openldap-copyright-belledonne']),
  BundledLicence('BroadVoice16', ['LICENSE.bv16', 'LICENSE.bv16-lgpl']),
  BundledLicence('Mozilla CA certificates (rootca.pem)', ['LICENSE.rootca-mpl']),
];

/// Adds the native components' licences to Flutter's [LicenseRegistry], so the
/// in-app licence list ("Open source licences") shows them. Call once at app
/// start, before the licence page can open. Texts load lazily from the
/// plugin's assets. [platform] is the phone's own unless a test sets it.
void addVpLinphoneLicenses({AssetBundle? bundle, TargetPlatform? platform}) {
  LicenseRegistry.addLicense(() async* {
    final b = bundle ?? rootBundle;
    final ios = (platform ?? defaultTargetPlatform) == TargetPlatform.iOS;
    for (final l in ios ? iosBundledLicences : bundledLicences) {
      final texts = <String>[for (final f in l.files) await b.loadString('packages/vp_linphone/licenses/$f'), ?l.note];
      yield LicenseEntryWithLineBreaks(['${l.name} (in the liblinphone SDK)'], texts.join('\n\n'));
    }
  });
}
