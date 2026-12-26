# Signed iPhone builds

Two scripts, run on the project's Mac:

- `tool/ios/release/device.sh` puts the app on an iPhone connected by cable.
- `tool/ios/release/testflight.sh` makes the internal TestFlight build. It can't upload without the owner's approval of that exact build.
- `testflight.sh external ...` makes builds for testers outside the company. It needs five confirmations from the owner, which `prepare` prints. A line that isn't true yet is left out, and the upload then refuses.

## Owner

**Once**
1. In Xcode, Settings, Accounts: sign in. This already works on the Mac, and it's all the scripts need.
2. Put the Team ID in `ios/Flutter/Signing.local.xcconfig`. Git ignores that file.
3. Make the app record in App Store Connect, and an internal group with automatic distribution **off**.

**For each TestFlight build**
1. Read the summary of the build: version, build number, what was tested, known faults.
2. To approve, save the line that the script printed as `approval.txt` in the build's folder, `~/VoicePlatformReleases/ios/<version>-<build>`:
   `I approve uploading VoicePlatform <version> (<build>) to TestFlight`
3. After the upload, answer Apple's encryption question if it asks, then add the build to the group.

The approval stops mistakes. It can't prove who wrote the file, so **only the owner ever writes it**.

## Whoever makes the build

**On a phone:** unlock it, connect the cable, then run `tool/ios/release/device.sh --seconds 120`. Without `--seconds`, Ctrl-C ends it, and the app too.
- The log is `build/ios_device/<time>/app.log`. It covers one run of the app, so a call that wakes a closed app isn't in it.
- `--mode profile` is the build already proven on the iPhone 13. `release`, the default, is closest to TestFlight.
- `--mode debug` is the only one that takes the test system's certificate (`--define VP_TEST_CA_B64=...`). It ends when the debugger lets go.
- `--define 'VP_DIAL_ONLY=*43,202'` makes a lab build: it calls those numbers only and sends no push token. The list can't have 201, an emergency number or anything with a 0 or + in front. Every release path refuses it.
- `--no-install` only builds and checks, with no iPhone, so a build can be got ready while the phone is in use. It prints where the app is and how to install it. The next build of the same mode replaces it. The iPhone must have had a build from this Mac before: this way Xcode can't add a new one to the signing profile.

**For TestFlight**
1. Put `VP_API_BASE=` and the production address in `~/.voiceplatform/ios-release.conf`. The platform gives the address, and nobody guesses it. Add `SENTRY_DSN=...` only if our own crash reports should be on.
2. `testflight.sh check <version>`: every check, no build. It goes on after a failure, and ends with one list of what is missing.
   - It runs on any computer with git and Python. What needs a Mac, Xcode or the network is listed as not checked, and `check` passes only when nothing is.
   - It also asks the platform (`/config`) for the lowest version iPhones may run, and warns if this build is below it: the app would open on "Update to keep calling" and nothing else.
3. `testflight.sh prepare <version>`: checks, archives and exports. Nothing is uploaded. With an API key it also asks Apple to validate. With the Apple Account it can't, because Xcode 27.3 validates only with the destination `upload`: Apple then checks the build at the upload, and emails if it refuses it. Give the owner the summary it prints, and stop.
4. Once the owner has saved the approval: `testflight.sh upload <version> <build>`.

**Internal or not:** the scripts set `VP_INTERNAL=true` for a phone build and an internal TestFlight build. It keeps the test error in Me (hold "Send call logs to support"). `external` never sets it, and refuses to archive if it's there (IOS-71).

**It refuses to archive** if anything is uncommitted, a test setting is on, the server address is wrong, the analyzer, phone number or project check fails, AMR, Codec2, H.264 or tester frameworks are pinned, or `bctoolbox-ios` isn't. It checks the frameworks again in the built app.

**The push setting is checked after the export**, not before the archive. An archive is signed for development, and Xcode changes [`aps-environment`](https://developer.apple.com/documentation/bundleresources/entitlements/aps-environment) to production as it exports. A build that isn't production by then can't be uploaded.

**The version** is the one given. With none, it's the one in `pubspec.yaml`, which nothing here changes. It may stay the same from build to build, but it can't be lower than `pubspec.yaml`, Android's newest release tag, or an iPhone build made on this Mac. Fetch the tags first (`git fetch --tags`): with none, `check` says it couldn't compare.

**Build numbers** are `YYMM.D.N`: the date in Melbourne and that day's count, so 2612.23.1, then 2612.23.2. They only rise, also across versions, and a failed build uses its number up. Android's is one whole number, so the two can't be equal. Phone builds have count 0. To choose one, put it after the version (`prepare <version> <build>`): it must be higher than the last. An upload is refused if a later build or version has gone up already.

## Signing in with a key instead

If the Apple Account stops working, add `VP_ASC_KEY_PATH`, `VP_ASC_KEY_ID` and `VP_ASC_ISSUER_ID` to `~/.voiceplatform/ios-release.conf`. The owner [makes a team key](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api), keeps it outside the repo under Apple's file name, and runs `chmod 600` on it. The scripts pass on its path and never open it.

| Step | Smallest role | Source |
|---|---|---|
| Phone build, archive | Developer, with access to Certificates, Identifiers & Profiles | [Apple's role table](https://developer.apple.com/help/account/access/roles/) |
| Export | **Admin**, in practice | Apple lets an Admin [allow a Developer](https://developer.apple.com/videos/play/wwdc2021/10204/) to use its cloud-held distribution certificate. Developers reported in 2022 [no such switch for a key](https://developer.apple.com/forums/thread/698117). Apple's pages don't settle it |
| Validate (key only), upload | Developer | [Upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/). The role table adds the same access as above |

- **Can automatic signing with a key make certificates and profiles?** Yes. `-allowProvisioningUpdates` lets `xcodebuild` make both ([manual](https://keith.github.io/xcode-man-pages/xcodebuild.1.html)), if the key's role allows it. An individual key can't: Apple shuts those out of provisioning.
- **An Admin team key reaches every app and can manage users.** Prefer the Apple Account. If a key is needed, revoke it when the build is done.

## Reading a crash

- **Keep the build's folder** for as long as anyone has the build. Its archive holds the debug symbols (`dSYMs`) of the app, our Dart code and Flutter. `prepare` fails without those three.
- **Nothing extra leaves the Mac.** Symbols aren't sent to Apple or to our crash server. Apple's reports then come without names, and [Xcode adds them](https://developer.apple.com/documentation/xcode/building-your-app-to-include-debugging-information) on the Mac that has the symbols.
- By hand: `xcrun crashlog <report.ips>` ([Apple's steps](https://developer.apple.com/documentation/xcode/adding-identifiable-symbol-names-to-a-crash-report)).
- Dart is neither [obfuscated nor split from its symbols](https://docs.flutter.dev/deployment/obfuscate), so Dart errors are readable as they are.

## Undo

| What | How | Who |
|---|---|---|
| An approval, before the upload | Delete `approval.txt` | Owner |
| An uploaded build | App Store Connect, TestFlight, the build, [Expire Build](https://developer.apple.com/help/app-store-connect/test-a-beta-version/stop-testing-a-build/). Nobody can install it after that. An upload can't be taken back, and its number is used | Owner |
| A certificate | [Revoke it](https://developer.apple.com/help/account/certificates/revoke-a-certificate/). Profiles that hold it stop working, and [uploaded builds may become invalid](https://developer.apple.com/help/account/certificates/certificates-overview/). The next build makes a new one | Owner |
| An API key | [Revoke it](https://developer.apple.com/documentation/appstoreconnectapi/revoking-api-keys), for good, then delete the file | Owner |
| The app on a phone | Delete it from the phone | Anyone |
| A build never uploaded | Delete its contents but keep the empty folder, which holds its number | Whoever made it |

## Where each flag comes from

The manual links go to a copy of Apple's own manual pages. On the Mac, `man xcodebuild` shows the installed one.

- `xcodebuild` sign-in and export flags: its [manual](https://keith.github.io/xcode-man-pages/xcodebuild.1.html), and [Xcode 15's notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-15-release-notes) for uploading with a key.
- Export options, such as `testFlightInternalTestingOnly`: Apple lists them only in `xcodebuild -help`, so `check` looks for them there. [What internal only means](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/).
- `altool`: its [manual](https://keith.github.io/xcode-man-pages/altool.1.html). `devicectl`: [Apple's guide](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line), and [Xcode 16's notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-16-release-notes) for `--console`.
- `flutter build ios --config-only` and `--build-number`: `flutter build ios -h`, and [Flutter's iOS guide](https://docs.flutter.dev/deployment/ios).
