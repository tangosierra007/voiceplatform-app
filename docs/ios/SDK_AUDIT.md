# What the iOS liblinphone build ships

liblinphone 5.5.49, Belledonne's "novideo" Swift package, audited 22 Dec 2026 on Linux. The findings come from the device (arm64) binaries, their debug symbols, and linphone-sdk's source at tag 5.5.49. Nothing here has run on an iPhone or been through an App Store upload.

To repeat it on an upgrade, change the version and checksums in `ios/vp_linphone/Package.swift`, then run `dart run tool/ios_linphone_notice.dart --write ../../NOTICE` from `packages/vp_linphone`. `licenses_test.dart` fails until NOTICE matches.

## To do

| # | What | Who |
|---|---|---|
| 1 | Give five frameworks a privacy manifest: written, to be proven on the Mac (see "The build phase") | Mac |
| 2 | Drop 9.3 MB of sample media from the app: the same build phase | Mac |
| 3 | Decide what a caller on hold hears: the platform's music. The phone sends none (IOS-18, see "Hold music") | done |
| 4 | `bctoolbox-ios` must be in the app: the build phase now stops a build without it | done |

Package.swift needs no change to its list. Its comment says why `bctoolbox-ios` is there, since nothing links it.

## Frameworks

All 17 zips match the SHA-256 in Belledonne's own Package.swift, and the 12 we pin have the same values.

| Framework | Links (ours only) | Kept |
|---|---|---|
| linphone | bctoolbox, belcard, belle-sip, belr, lime, mbedcrypto, mbedtls, mbedx509, mediastreamer2, ortp | yes |
| mediastreamer2 | bctoolbox, mbedcrypto, mbedtls, mbedx509, ortp | yes |
| belcard, belle-sip | bctoolbox, belr | yes |
| belr, lime, ortp | bctoolbox | yes |
| bctoolbox | mbedcrypto, mbedtls, mbedx509 | yes |
| mbedtls | mbedcrypto, mbedx509 | yes |
| mbedx509 | mbedcrypto | yes |
| mbedcrypto | none | yes |
| bctoolbox-ios | none, and nothing links it | **yes, required** |
| msamr, mscodec2, msopenh264, linphonetester | none | no |
| bctoolbox-tester | bctoolbox | no |

The simulator slices link the same frameworks. All are built for iOS 15.0 and later.

**bctoolbox-ios is required.** bctoolbox opens it by path at run time: `<app>/Frameworks/bctoolbox-ios.framework/bctoolbox-ios`. In an app, if the file is missing, `IOSUtils::openDynamicLib` throws a C++ exception. belle-sip gets there whenever it asks iOS for background time, and it does that as it creates every SIP transaction. So a build without it should start, then crash at the first REGISTER. That is from the source and the disassembly, not a run. On 22 Dec 2026 the Mac found the framework in both the device and the simulator app, and an attempt to register with it there did not crash.

**Leaving out the other five is safe.**
- No kept framework links them or contains their names.
- msamr, mscodec2 and msopenh264 are empty in this build: each holds one init function whose only instruction is `ret`. Including them would add no codec.
- mediastreamer2 looks for plugins in a folder, for files named `libms*.so`. A folder that can't be opened is logged and skipped. An iOS framework never has such a name, so nothing is looked for by name and missed.
- liblinphone looks for `liblinphone_*.so` in the same way.
- The echo canceller (mswebrtc) is not a plugin here. It is compiled into linphone.framework and started directly.

**Files that must not be stripped:** the `.belr` grammar files in linphone, belle-sip and belcard, and `rootca.pem`. They are loaded by name from their frameworks, found by bundle identifier (`org.linphone.*`), so those identifiers must not change either.

## Codecs

| | iOS 5.5.49 | Android 5.5.49 |
|---|---|---|
| Opus, G.722, PCMA, PCMU | yes | yes |
| telephone-event (RFC 4733) | yes | yes |
| Speex, GSM 06.10, L16 | yes | yes |
| BroadVoice16 | yes | yes |
| AAC-ELD | yes, through Apple's AudioToolbox | no |
| AMR, iLBC, G.729, Codec2 | no | no |
| H.264, H.265 | no | yes, through Android's MediaCodec |
| VP8, AV1 | no | yes (libvpx, aom, dav1d) |

The Android column was read from the 5.5.49 AAR, checked against its published SHA-256.

liblinphone still knows the names AMR, iLBC, G.729, H.264 and so on, as payload types with no encoder or decoder behind them. The engine should go on naming the codecs it enables, as Android does.

**SRTP with SDES is present** (the engine offers one suite, IOS-31): libsrtp 2.7.0, the key functions that take SDES keys (`ms_media_stream_sessions_set_srtp_send_key_b64` and the receive one), and the suites AES_CM_128_HMAC_SHA1_80 and _32, AES_256_CM, and AEAD_AES_128 and 256_GCM. ZRTP and DTLS-SRTP are there too.

## App size

Device files, without headers and module maps (Xcode leaves those out):

| | Bytes |
|---|---|
| linphone (binary) | 21,314,544 |
| belle-sip | 2,350,744 |
| mediastreamer2 | 2,171,512 |
| belcard | 1,994,392 |
| lime | 888,232 |
| mbedcrypto | 705,808 |
| bctoolbox | 626,632 |
| belr | 505,952 |
| ortp | 415,664 |
| mbedtls | 227,904 |
| mbedx509 | 108,208 |
| bctoolbox-ios | 71,384 |
| **All 12 binaries** | **31,380,976** |
| Sample media in linphone.framework | 9,308,446 |
| Everything, on disk | 40,995,951 |
| Everything, zipped | 17,459,389 |
| Zipped without the media | 8,375,231 |

So the media is about half of what a user would download. The App Store's own figure will differ.

| File | Bytes | Needed? |
|---|---|---|
| dont_wait_too_long.mkv | 3,650,842 | Default hold music. No, if hold music is set (below) |
| its_a_game, soft_as_snow, house_keeping, four_hands_together, notes_of_the_optimistic, leaving_dreams (.mkv) | 4,384,566 | No. Ring tones: CallKit rings |
| toy-mono.wav, oldphone-mono.wav | 633,578 | No. Used when Matroska is off |
| hello8000.wav, hello16000.wav | 520,280 | No |
| incoming_chat.wav | 51,244 | No. The app has no liblinphone chat |
| silence.mkv | 43,316 | No use found in the SDK's code |
| ringback.wav | 24,620 | **Keep.** Ringback when the far end sends none |

Without the default ring tone liblinphone logs an error at start and carries on. This is from the source, not a test.

**Hold music.** When a call is put on hold, liblinphone plays `callOnHoldMusicFile` to the other person, and by default that is `dont_wait_too_long.mkv`. Our iOS engine clears it after each start of the Core (IOS-18), so the phone sends nothing and the platform plays its own music. The build phase removes the track from the iPhone app as well. What a held caller really hears is item 6 of the handset script.

## Privacy manifests

No framework in the release has a `PrivacyInfo.xcprivacy`.

**Are they needed?** Yes, by Apple's rules, though it isn't certain that an upload without them is refused. Read 22 Dec 2026:

| Apple's page | What it says |
|---|---|
| [Describing use of required reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) | The bundle holding each dynamic library that uses a listed API needs its own manifest, and an SDK can't rely on the app's. Since 1 May 2024 App Store Connect doesn't accept an app that leaves a use out |
| [Upcoming requirements](https://developer.apple.com/news/upcoming-requirements/) | The same date, and it counts use by third-party SDKs |
| [Reminder of 26 April 2024](https://developer.apple.com/news/?id=pvszzano) | Narrower. A missing reason stops an app only if the code is in an embedded dynamic framework **and** that framework is a newly added SDK on Apple's list. It is to cover the whole app at some later date |
| [Apple's list of SDKs](https://developer.apple.com/support/third-party-SDK-requirements/) | liblinphone and its parts aren't on it |
| [Adding a privacy manifest](https://developer.apple.com/documentation/bundleresources/adding-a-privacy-manifest-to-your-app-or-third-party-sdk) | In an iOS framework the file goes at the root. An app with an **invalid** manifest is rejected |

By the April 2024 post, a missing liblinphone manifest brings an email and not a refusal. No later post was found that says the wider check has begun, but the other two pages are already worded as if it has. So the manifests go in.

| Framework | API used | Category (`NSPrivacyAccessedAPICategory...`) | Reason |
|---|---|---|---|
| linphone | `stat`, `fstat` | `FileTimestamp` | C617.1 |
| linphone | `NSUserDefaults`, by app group name | `UserDefaults` | 1C8F.1 |
| mediastreamer2 | `stat` | `FileTimestamp` | C617.1 |
| mediastreamer2 | `statfs` | `DiskSpace` | E174.1 |
| bctoolbox | `stat`, `fstat` | `FileTimestamp` | C617.1 |
| belle-sip | `stat` | `FileTimestamp` | C617.1 |
| mbedx509 | `stat` | `FileTimestamp` | C617.1 |

The other seven use none. The device and simulator slices were both checked again against [Apple's current list](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype), all five categories, and nothing in the table changed. The page shows its list only with JavaScript on. The same text is in the page's data, at `developer.apple.com/tutorials/data/documentation/...json`.

- **UserDefaults:** liblinphone only opens an app group's defaults, for sharing chat messages with an extension. We set no app group, so that code should never run, but Apple's check reads the binary. CA92.1 in the app's manifest is for the app's own settings and doesn't describe this use.
- **DiskSpace:** the call is in `GetPathFreeSpace`, in the Matroska library. Nothing in the framework calls it directly. E174.1 (checking for room before writing) is the nearest reason, but Apple adds that users must be able to see the difference it makes. This is the weakest of the seven.
- **The app's own manifest** needs no 1C8F.1 now. Its liblinphone entries do no harm, and are a second line until an upload has passed.
- Ask Belledonne to ship manifests. When they do, the build stops and says so.

## The build phase

`tool/ios/sdk_frameworks.sh` is Runner's last build phase, "Liblinphone Frameworks". In the built app it:

1. checks that all 12 frameworks, the `.belr` files, `rootca.pem` and `ringback.wav` are there, and stops the build if not
2. copies the five manifests in from `tool/ios/sdk_privacy/`
3. removes the 13 media files, by name
4. signs those five frameworks again with the build's own identity. An unsigned or simulator build skips this

**Order.** This was read in the source of [Swift Build](https://github.com/swiftlang/swift-build), the build system in Xcode, at commit 6c838b6. The Mac's Xcode may differ.

- Xcode embeds a Swift package's frameworks in a step of its own that runs **alongside** the build phases (`ProductPlanner.swift`). Being the last phase does not put a script after it.
- A phase waits for its input files. Naming `linphone.framework` waits only for the copy. Naming `linphone.framework/_CodeSignature` waits for Xcode's signing of the copy, because only that step writes it. The phase names both for each of the five.
- An unsigned build never makes `_CodeSignature`. Xcode lets a script's input be missing, so the same list works.
- If a signed build still ran the phase too early, the script stops when it finds no `_CodeSignature`. On a repeat build an old one could hide that, so check the order on a clean build.
- The phase names no output files. One inside a framework could make Xcode's signing wait for the script, which is a cycle.
- The app itself is signed after all of this, so its seal covers the changed frameworks. Exporting for TestFlight signs everything again.
- Flutter's "Thin Binary" phase copies only App, Flutter and native asset frameworks, so it doesn't undo the work.
- Script sandboxing (`ENABLE_USER_SCRIPT_SANDBOXING`) is off, as Flutter needs. If Xcode offers to turn it on, say no. The script stops the build if it is on.

**Simulator builds** keep the signature Xcode made before the change, so it no longer matches the files. The code itself is unchanged, so it should still load, but this hasn't been tried.

**If the order doesn't hold on the Mac,** the smallest alternative is to repackage once per SDK version: check Belledonne's zips against their checksums, put the manifests in and take the media out of the `.xcframework` folders, zip them, and pin our own checksums in Package.swift. Xcode then embeds and signs finished frameworks, with no script. The cost is somewhere to host the zips.

`python3 tool/ios/sdk_frameworks_test.py` tests the script anywhere, with a made-up app and `codesign`. `tool/ios/sdk_frameworks.sh --check <Runner.app>` looks at a finished app and changes nothing.

Two other things to watch at the first upload:
- **Location.** linphone.framework refers to `CLLocationManager`, only to read whether location is allowed before looking up the Wi-Fi name. Apple may ask for a location purpose string because of it (ITMS-90683). The app doesn't use location and shouldn't ask for it.
- **Abseil** is on [Apple's list of SDKs](https://developer.apple.com/support/third-party-SDK-requirements) that need a manifest and a signature, and the rule covers SDKs that repackage a listed one. mswebrtc uses a few Abseil headers. No Abseil name is left in the binary, so this is unlikely to be raised.

linphone.framework also reads `identifierForVendor`. The app's manifest already declares a device ID.

## Licences

NOTICE has two iOS sections: one generated from the SDK's own files, and one kept by hand. The app shows an iPhone user the iOS list and an Android user the Android list (`iosBundledLicences` and `bundledLicences` in `licenses.dart`).

- **What the SDK states:** the release's LICENSE.txt is the AGPL-3.0 text. No framework holds a licence file or a licence statement.
- **Sources:** gitlab.linphone.org answered this time (it refused in October), so every text was checked against Belledonne's exact pinned source.
- **LinphoneWrapper.swift** is byte for byte the release's file. NOTICE records its SHA-256 and a test checks it.
- **Different texts from Android's:** GSM 06.10 and OpenLDAP's COPYRIGHT use the forks' own files.
- **Not stated anywhere:** the ring tones and sample sounds, and the 1993 CMU code that G.722 is based on.

**BroadVoice16.** Belledonne's own fork, at the commit 5.5.49 pins, has no licence file. Every source file compiled in says "Copyright 2000-2012 Broadcom Corporation" and LGPL 2.1. Both texts are in the app's list. NOTICE has the rest.
