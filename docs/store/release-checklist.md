# First internal testing release: checklist

For TJ and mobile-lead together. Internal testing only; nothing else in Play Console changes.

**Releases**

- **1.0.1 (376):** first internal release, 4 Nov 2026, uploaded by hand.
- **1.0.2:** tag `v1.0.2` on `49d00c6`, 10 Nov 2026. The app asks for full-screen access when it's off (task 2, #62; A53 tests passed 10 Nov). Run #390; the first upload attempt failed because the Google Play Android Developer API was off in the Cloud project (TJ enabled it 10 Nov). First release item: the full-screen intent declaration (`declarations.md`), which goes to Google's review only once the whole app dashboard is complete.
- **1.0.8 (484):** in closed testing (Alpha) for Google's first review (TJ, 23 Dec 2026: the first review uses v1.0.8, not v1.0.9).

**Play review status**

- **Submitted for review 23 Dec 2026 11:24 (TJ).** TJ pressed "Submit 16 changes for review" in Play Console. The submission covers:
  - v1.0.8 (release 484) in closed testing (Alpha);
  - the store listing (`listing.md`);
  - the declarations (`declarations.md`, `data-safety.md`);
  - trader status.
- **Reviewer account:** it must stay open from the submission until Google's review result (TJ, 23 Dec 06:45), and is turned off after the result. Its details are never written in this repo (`reviewer-notes.md`).
- **Play Console changes stay TJ's job,** including any wording or declaration Google asks to change. Claude only writes up what Google asks for.
- **Review result:** pending.

1. **Before the run**
   - [ ] `main` is green; `pubspec.yaml` `version:` is the versionName wanted (for example `1.0.0`). The versionCode is the run number of `android.yml` (it only goes up).
   - [x] The `play-internal` environment has its five secrets (set 27 Oct), a required reviewer (TJ) with admin bypass off, and deploys only from `main` and `v*` tags.
   - [x] A tag ruleset protects `v*` tags.
   - [ ] Optional: the `SENTRY_DSN` repository secret, if this build should report crashes to GlitchTip.
2. **Build and sign**
   - [ ] Run `android` by hand from `main` (Actions, Run workflow, release status `draft`), or push the tag `v<versionName>` (it must match `pubspec.yaml`).
   - [ ] TJ approves the `play-internal` deployment.
   - [ ] Check the job log: "Signed with the upload key" and the SHA-256 `E0:C6:75:63:BE:C0:2A:6F:42:7A:18:7E:15:DE:25:98:66:30:47:48:94:14:A2:A4:22:CD:6C:D9:D1:DD:97:09`.
3. **First upload (by hand, if Play refuses the API)**
   - [ ] Play may refuse API uploads until a first bundle has been uploaded by hand. If the upload step fails that way, download the artifact `android-signed-<run>` (kept 7 days).
   - [ ] Play Console, VoicePlatform, Testing, Internal testing, Create new release: upload `app-release.aab`, release name as the version, save as draft.
4. **Declarations and listing** (texts in this folder). All of these are required: Play sends nothing for review, the full-screen intent declaration included, until the dashboard is complete.
   - [ ] Full-screen intent: calling app (`declarations.md`). First, so it reaches Google's review as early as possible.
   - [ ] Foreground service types: phone call and microphone, with the video (`declarations.md`).
   - [ ] Data safety (`data-safety.md`), privacy policy URL (`privacy-policy.md` published first), ads (none), content rating, target audience, app access (`reviewer-notes.md`).
   - [ ] Store listing text and graphics (`listing.md`). The app icon is `graphics/ic_launcher-playstore-512.png`.
5. **Release to testers**
   - [ ] Internal testing, testers: the "Internal testers" list. Start the release.
   - [ ] Later releases come from CI: run `android` again; the upload job sends to the internal track.
6. **After the first upload**
   - [ ] Play Console, Setup, App integrity, App signing: copy the **app signing key** SHA-256 (and SHA-1).
   - [ ] `assetlinks.json` on each portal host (WS1 1.4): `au.com.voiceplatform.app` with both the Play App Signing SHA-256 and the upload key SHA-256 above.
   - [ ] **F1:** in Google Cloud for the Firebase project, restrict the `google-services.json` API key to Android apps. Add package `au.com.voiceplatform.app` with the SHA-1 of the Play App Signing key and of the upload key. Then check push still arrives on the test phone.
   - [ ] Install from the internal testing link on TJ's phone and start the handset tests.
   - [ ] Icon checks (A3):
     - The home screen icon is the VoicePlatform mark, not the Flutter default, under the launcher's own mask.
     - With Material You themed icons on (Android 13+), the icon follows the wallpaper colours.
     - The status bar shows the white mark for the "ready" and in-call notifications and for an incoming call.
     - The internal testing listing shows the 512 icon.
