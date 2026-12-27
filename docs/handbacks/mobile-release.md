# Handback: mobile-release (WS5)

## 5.1 `ci/app-pipelines`: Android CI

### What is built

`.github/workflows/android.yml`, on every push, pull request, `v*` tag and manual dispatch:

| Job | What it does |
| --- | --- |
| Analyze and test | Flutter 3.50.4 (pinned, checked), `flutter analyze` over the whole tree, `flutter test` for the app, then every `packages/*/` with a `test/` folder: `flutter test` if its pubspec depends on the Flutter SDK, `dart test` otherwise. New packages are picked up without editing the workflow. |
| Build | Temurin JDK 17, Android platform 36, build-tools 36.0.0, NDK 28.2.13676358; debug APK and release App Bundle. The release bundle is **unsigned** here (this job gets no key) and the job says so in a notice and the run summary. Both files are kept as a run artifact for 14 days. |
| Play track guard | `.github/scripts/play-track-guard.sh` over every tracked text file except Markdown (`*.md`); `docs/` is scanned too, and so is the script itself. Fails on: any track setting (plain or quoted key, `track:`, `tracks:`, `track =`, `track_promote_to:`, `--track`, `--track=`) whose value isn't the literal `internal`; `promote`, `rollout`, `userFraction`, `promote_track` or `track_promote` anywhere; `production` in CI, fastlane, Gradle or script files, but for four iPhone files, by exact path, that must name Apple's push environment of the same name (`release_tool.py`, `release_test.py` and `fake_tools.py` in `tool/ios/release/`, and `tool/ios/mutations.py`; every other check still reads them); fastlane files outside `android/fastlane/`; a Play upload tool anywhere but `android.yml` and `android/fastlane/`; the Gradle Play Publisher plugin or a `play { }` block; a workflow or script running a `.md` file or naming a fixtures folder; any `uses:` other than the exact actions already in use (owner/repo@sha) or a `./` path. The self-test (`play-track-guard-test.sh`) writes its fixtures from heredocs into `$RUNNER_TEMP`, outside the tree: 28 bad cases, each expecting its refusal message, and two good sets expecting a pass. This guard is defence in depth; the real control is the `play-internal` environment. |
| Upload to Play internal testing | Only on manual dispatch from `main` or a `v*` tag; needs the three jobs above. Skips with a notice when no upload secret is set, fails if only some are set. Builds a bundle signed with the upload key, refuses it if unsigned or debug-signed, and uploads to the **internal** track with `r0adkll/upload-google-play` v1.1.5 (pinned by commit). |

Caching: the Flutter SDK and pub cache (flutter-action), Gradle (setup-java). Every action is pinned to a full commit SHA with its tag in a comment. Permissions are empty at the top and `contents: read` per job. `secret-scan.yml` is unchanged.

Note: `subosito/flutter-action` uses `actions/cache@v5` internally by tag; we can't pin inside a composite action.

### Signing (`android/app/build.gradle.kts`)

The upload key comes from environment variables `VP_UPLOAD_STORE_FILE`, `VP_UPLOAD_STORE_PASSWORD`, `VP_UPLOAD_KEY_ALIAS`, `VP_UPLOAD_KEY_PASSWORD`, or from `android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`; a relative `storeFile` is resolved against `android/`). Both are kept out of git (`.gitignore` and the secret scan's key-file check).

- Key configured: release signed with it.
- No key, `CI=true`: release unsigned, with a warning.
- No key, local: release signed with the machine's own debug key, so `flutter run --release` still works (never uploadable).
- Some values set but not all, or a keystore path that doesn't exist: the build fails.
- `VP_REQUIRE_UPLOAD_KEY=true` (set by the upload job): no key means the build fails.

Tested locally: CI unsigned bundle, a partial configuration (fails), and a throwaway test keystore (signed, signer checked, keystore deleted).

### Versions

- `versionName`: the name part of `version:` in `pubspec.yaml`.
- `versionCode`: `github.run_number` of `android.yml` (`--build-number`). One counter for all runs of this workflow, so it only goes up. It restarts if the workflow file is renamed; if that ever happens, add a fixed offset above the last code uploaded.
- A `v*` tag must equal `v<pubspec version name>` or the upload job fails.

### Repository settings for TJ to apply (not done by this task)

The upload job (and no other job) declares `environment: play-internal`. As of 27 October the environment exists with deployment policies `main` and `v*` and the five secrets set in it only; no required reviewer and no tag ruleset yet. TJ decides on those; the settings below are the proposal.

1. **Settings → Environments →** `play-internal` (exists; check each item):
   - **Required reviewers**: TJ (and mobile-lead's account if wanted). Tick **Prevent self-review** if more than one reviewer is listed.
   - **Deployment branches and tags → Selected branches and tags**: add branch rule `main` and tag rule `v*`.
   - **Allow administrators to bypass**: off.
   - **Environment secrets**: the five secrets below (not repository secrets).
2. **Settings → Rules → Rulesets → New tag ruleset** `release tags`:
   - Enforcement **Active**; target tags matching `v*`.
   - Rules: **Restrict creations**, **Restrict updates**, **Restrict deletions**; bypass list: TJ only.
3. Leave no Play or keystore secret at repository level.

### Secrets the upload job expects (`play-internal` environment secrets)

| Secret | What goes in it |
| --- | --- |
| `PLAY_UPLOAD_JSON` | The full JSON key of the `play-upload` service account (the text of the file, as is). |
| `ANDROID_UPLOAD_KEYSTORE_BASE64` | The upload keystore (`.jks`), base64-encoded on one line (`base64 -w0 upload.jks`). |
| `ANDROID_UPLOAD_STORE_PASSWORD` | The keystore password. |
| `ANDROID_UPLOAD_KEY_ALIAS` | The key's alias in the keystore. |
| `ANDROID_UPLOAD_KEY_PASSWORD` | The key's password (the same as the store password if one was set for both). |

Set all five or none. Set by mobile-lead in the `play-internal` environment (not by this task); this task generated no keystore. The key alias is `voiceplatform-upload`; the keystore is PKCS12, so the key password equals the store password.

### Upload key certificate (for App Links, WS1 1.4)

SHA-256: `E0:C6:75:63:BE:C0:2A:6F:42:7A:18:7E:15:DE:25:98:66:30:47:48:94:14:A2:A4:22:CD:6C:D9:D1:DD:97:09`

`assetlinks.json` also needs Play App Signing's SHA-256, from Play Console after the first upload. The upload job prints the signer's SHA-256 on every run; check it against this one.

### Proposed (for mobile-lead to decide)

1. versionCode from the run number as above; no offset for now.
2. Manual dispatch defaults to release status `draft`; tags use `completed`. Play only accepts `draft` releases until the app's first release is set up in Play Console.
3. `production` is refused only in CI, fastlane, Gradle and script files (any other track name is refused everywhere through the track check), so app code can still say for example a Sentry environment of `production` in 5.3.

### Open questions for TJ (through mobile-lead)

- Play may refuse API uploads until a first bundle has been uploaded by hand in Play Console. If so, TJ uploads the signed bundle kept by that run (artifact `android-signed-<run>`, 7 days) by hand once; after that CI uploads.
- Play App Signing's SHA-256 (after the first upload) is needed for `assetlinks.json` (WS1 1.4) alongside the upload key's above.

### Accepted residual risks (track guard)

The guard is defence in depth; the `play-internal` environment is the real control. Accepted by mobile-review (WS6):

- A `.md` file fed to a shell on stdin (`bash < x.md`) or through a pipe (`cat x.md | sh`) is not detected.
- Names built from pieces at run time (split strings, variables, encoded text) are not detected.

### Deviations

- None from the brief. `docs/handbacks/` is created by this task.

## 5.2 `feat/sentry`: GlitchTip through sentry_flutter (app repo part)

### What is built

- `sentry_flutter` 10.2.0, pinned exactly (with `sentry` 10.2.0); licences in `NOTICE`.
- `lib/diagnostics/diagnostics.dart`: `Diagnostics.init` from `main.dart`. Off unless the build has `--dart-define=SENTRY_DSN=...`; debug and test builds have none. Release `voiceplatform-app@<versionName>+<versionCode>`, `dist` = versionCode, environment from `--dart-define=VP_ENV` (`prod`, anything else is `dev`).
- No PII defaults: `sendDefaultPii` off, no screenshots, no view hierarchy, no user-interaction or native breadcrumbs, no user object, no server name, no device name, no cookies. Transactions, feedback and logs are dropped.
- Scrubbed twice: in `beforeSend` and `beforeBreadcrumb`, then again on the finished envelope in `ScrubbingTransport`, the last gate before the SDK's transport. That gate also covers scope attachments, which the SDK adds after `beforeSend`. Text attachments are scrubbed; binary ones and any other item type are dropped. Anything that can't be scrubbed is dropped (fails closed).
- `lib/diagnostics/scrubber.dart`: the rules listed in its header. They cover the headers `Authorization`, `Proxy-Authorization`, `Cookie`, `Set-Cookie` and `X-Api-Key`, and SIP digest parameters. Any key containing password, passwd, secret or token is caught, quoted with `"` or `' or not, with quoted or bare values. Also: request secrets, App Link, QR and media tokens, secret query parameters, emails, long opaque strings, and 6+ digit runs with up to three separator characters. SDK fields are kept raw only at their known event paths. Address-book keys, breadcrumbs and files are dropped. Address-book values registered in memory become `[contact]`, as whole words with their name parts, any case and spacing.
- Queued events: the native Android SDK's on-disk queue holds envelopes only after `ScrubbingTransport`, so nothing unscrubbed is stored.
- CI: `android.yml` passes the repo secret `SENTRY_DSN` and `VP_ENV=prod` to release bundle builds on push and in the upload job only. Pull request builds get no DSN and `VP_ENV=dev`. With no secret, Sentry is off (notice, no failure). The debug APK never gets it.

### Tests (for the APP9 and APP12 rows)

- APP9: `test/scrubber_test.dart` (every rule; the table shared with vp_linphone in `test/diagnostics/shared_scrub_cases.dart`), `test/diagnostics/crash_reaches_transport_scrubbed_test.dart` (a crash with a fake password, token, code, email, phone number and contact goes through the real SDK pipeline; the bytes reaching the transport hold none of them, and no binary attachment).
- APP12: `test/scrubber_test.dart` groups "APP12: address-book data is dropped entirely" and "APP12: an address-book breadcrumb is dropped", plus the contact in the transport test.

### Deviations and follow-ups

- **Native crash capture is off.** Kotlin crashes and ANR are off through `enableNativeCrashHandling=false`. NDK (C/C++) capture is off through `<meta-data android:name="io.sentry.ndk.enable" android:value="false"/>` in `android/app/src/main/AndroidManifest.xml`. Native breadcrumbs, NDK scope sync and sessions are off too. CI checks the merged release manifest, and `test/diagnostics/android_manifest_test.dart` checks the source manifest. Native events are built by the native SDK and would bypass the Dart scrubber. Note: sentry_flutter turns on the native SDK's logs and metrics; they send only if native code calls Sentry's logger, which none does. Proposed follow-up: a native `beforeSend` in Kotlin reusing vp_linphone's Kotlin `LogScrubber`, then turn native capture back on.
- **Shared rules with vp_linphone:** not a shared package. The app scrubber has vp_linphone's placeholders and SIP rules plus wider ones (compound keys, single quotes, more headers, three digit separators). `shared_scrub_cases.dart` is the table both must pass. Proposed: WS3 copies it into `packages/vp_linphone/test/` and adopts the wider rules.
- **Contacts:** the scrubber drops address-book data by key and category and replaces registered values. WS4's contacts feature must call `DiagnosticsScrubber.instance.rememberAddressBookValues(...)` when it loads contacts. A free-text name that was never registered can't be recognised.
- **Outside `lib/diagnostics/`:** one added call to `Diagnostics.init` in `lib/main.dart`, and the NDK meta-data in `android/app/src/main/AndroidManifest.xml`.
- **GlitchTip side:** no client IP reaches GlitchTip; Caddy passes no client-address header (WS6, #108).
- The release bundle is about 11 MB larger (Sentry's native libraries).

## 5.4 `docs/store-listing`: store drafts (no uploads)

`docs/store/`: `listing.md`, `privacy-policy.md`, `data-safety.md`, `declarations.md`, `reviewer-notes.md`, `release-checklist.md`. Nothing uploaded, no Play Console changes, no tags.

Open for mobile-lead or TJ:

- Where the privacy policy is published (a public page) and the support email for the listing.
- Data deletion answer: accounts come from the workplace administrator; proposed "yes, through the administrator or support", with a page saying so.
- Call audio is declared under voice or sound recordings, processed in transit and not stored (it passes through our servers and isn't end-to-end encrypted). Voicemail greetings are declared there too.
- "Encrypted in transit": Yes only if every app call uses SRTP. Spec 22 turns SRTP on only when the edge carries it; if audio can be plain RTP, the answer is No.
- "No IP address" in crash reports, verified: sentry 10.2.0 adds an IP only when `sendDefaultPii` is on (`_createUserOrSetDefaultIpAddress` in `sentry_client.dart`), and it is off. The app scrubber also removes `user` from every event. Caddy passes no client-address header to GlitchTip (WS6, #108), so GlitchTip sees only Caddy's internal address.
- GlitchTip retention for crash reports: proposed 90 days (the privacy policy says so in brackets).
- The foreground service video (TJ records it on the handset).
- `READ_CONTACTS` comes with PR #16 and the full-screen intent with PR #15; the declarations cover both.