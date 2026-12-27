# First internal testing release: checklist

For TJ and mobile-lead together. Internal testing only; nothing else in Play Console changes.

**Releases**

- **1.0.1 (376):** first internal release, 4 Nov 2026, uploaded by hand.
- **1.0.2:** tag `v1.0.2` on `49d00c6`, 10 Nov 2026. The app asks for full-screen access when it's off (task 2, #62; A53 tests passed 10 Nov). Run #390; the first upload attempt failed because the Google Play Android Developer API was off in the Cloud project (TJ enabled it 10 Nov). First release item: the full-screen intent declaration (`declarations.md`), which goes to Google's review only once the whole app dashboard is complete.
- **1.0.11 (pending merge and phone test):** tag `<v1.0.11 on commit, after merge>`, `<date>`. Five fixes. (1) The screen goes off at the cheek during a call on the earpiece, and stays on for speaker, Bluetooth and wired headsets and while an incoming call is only ringing (not yet answered) (B993, #147). (2) After the app starts offline with no network, Recents says "Recents didn't load. Pull down to try again." instead of "No calls yet." (B994, #148). (3) Back on the Unlock screen sends the app to the background, like Home, and the app stays locked (FU485, #149). (4) A call always keeps its buttons on the screen: a call that rings while two others are swapped, an app started again under a call, and Add call in that state (#152). (5) Two calls from the same number, or two hidden callers, can't be merged any more, as one of them could be hung up. The app says why, and both calls stay up (#153). Emergency calls are unchanged. A53 tests: `<pending>`. Run `<#>`.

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

## Rollback notes

Play only takes a higher versionCode, and ours is the run number of `android.yml`. So a rollback is the older version's code built again under a new run number. Android installs it as an update and keeps the app's data. Nobody is asked to sign in again unless a note below says so.

### 1.0.10 to 1.0.9: open the app once

1.0.10 keeps the SIP account on the phone in a newer format: a `v2` record in `CredentialStore.kt`, which adds the time the password was issued. 1.0.9 reads only `v1` records, so it treats the 1.0.10 record as unreadable. Nothing crashes: the read just comes back empty. The session itself (`SecureSessionStore`) is untouched, with the same keys and the same `flutter_secure_storage` in both versions.

**What the user sees**

- They stay signed in. Opening the app shows their phone as before, with no sign-in screen.
- Until they open the app once after the update, calls may not ring the phone. A push for an incoming call finds no SIP account it can read, so the phone can't register to take the call. The background re-register after the update fails the same way and stops after a few tries.
- Once they open the app, it gets a new SIP password, registers, and keeps the account in the 1.0.9 format. From then on calls ring as before, with the app closed too.

**What support tells them**

- "Please open the VoicePlatform app once. You don't need to sign in again. When the Ready for calls notification shows, you can close the app, and calls will ring as before."
- Calls that came in before they opened the app didn't ring. Ask them to check Recents and voicemail.
- Don't suggest uninstalling and reinstalling. That wipes the app's data, so they would have to sign in again and allow the app's permissions again.
- Going forward again later (1.0.9 to 1.0.10) needs nothing from the user. 1.0.10 reads a `v1` record, treats it as too old, and asks for a new password by itself.
