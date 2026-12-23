# Play Console declarations (as entered)

Draft for task 5.4, from spec 22 (Android specifics, decision 141). Paste into Play Console at the first upload (see `release-checklist.md`).

**Entered in Play Console on 22 Dec 2026.** Planning finished the entries at 22:15, in TJ's Chrome, at TJ's request. TJ typed the reviewer sign-in details himself. Nothing has been sent for review. The answers as entered are in "App content as entered" and "Store settings and listing" below.

## Foreground service types

The engine runs one foreground service (`android:foregroundServiceType="phoneCall|microphone"`) only while a call is ringing or in progress. It stops when the call ends. The app runs nothing in the background otherwise, except one short WorkManager job after a phone restart or an app update that registers the phone again so calls keep reaching it; that job starts no foreground service.

## `RECEIVE_BOOT_COMPLETED`

A normal permission with no declaration form; listed here for the permissions review. The app listens for `BOOT_COMPLETED` and `MY_PACKAGE_REPLACED` only to queue that job (WorkManager declares the permission too, for rescheduling its own jobs).

### `FOREGROUND_SERVICE_PHONE_CALL` (type `phoneCall`)

> VoicePlatform is a business calling app. It places and receives calls over the internet on the user's work number through Android's Telecom framework as a self-managed ConnectionService. The foreground service runs only while a call is ringing or in progress, so the call keeps going when the user leaves the app or locks the phone, and so Telecom can route audio to the earpiece, speaker, Bluetooth headsets and Android Auto. It stops when the call ends. The ongoing call notification is shown the whole time.

- User-visible: yes, the ongoing call notification and the in-call screen.
- Can't be deferred or interrupted: the call would drop.
- Video: **TJ's unlisted demo video** (entered 22 Dec). It was planned to show an incoming call on a locked phone, answer, lock the screen and keep talking, hang up, then show the notification has gone.
- Console task chosen: VoIP / telecom (phone call).

### `FOREGROUND_SERVICE_MICROPHONE` (type `microphone`)

> During a call the app captures the user's voice from the microphone and sends it to the other party. The microphone is used only while a call is in progress, inside the same foreground service, and the user is asked for microphone permission when their first call starts. The app doesn't record calls.

- User-visible: yes, the ongoing call notification and Android's microphone indicator.
- Video: the same video, TJ's unlisted demo video, covers it (entered 22 Dec).
- Console task chosen: background audio input (microphone).
- **Wording to fix in Play Console (found by task 3454, for TJ):** the app also uses the microphone outside calls, while it's open on screen, when the user records a voicemail greeting. No foreground service is involved. So "The microphone is used only while a call is in progress" is true of the foreground service, not of the app. Proposed text:

  > During a call the app captures the user's voice from the microphone and sends it to the other party. The microphone foreground service runs only while a call is in progress, and stops when the call ends. Outside calls, the app uses the microphone only while it's open on screen, when the user records a voicemail greeting. The user is asked for microphone permission when their first call starts or when they first record a greeting. The app doesn't record calls.

## Full-screen intent (`USE_FULL_SCREEN_INTENT`)

Declaration: **calling app** (the app's core function is making and receiving calls).

> VoicePlatform is a business calling app. It rings for incoming calls on the user's work number. On a locked phone it shows the incoming call screen with Answer and Decline through a full-screen intent, as the phone's own dialler does. When the phone is unlocked it shows a heads-up notification instead. Full-screen intents are used for incoming calls only. If the user turns full-screen alerts off, the app tells them that calls can't show on the locked screen and opens the setting so they can turn it back on.

Since 1.0.2 (task 2): if access is off, the app asks once after sign-in and again after a call that rang without it (at most once a day), and the Me screen shows a card with a link to the setting. Play grants the permission at install only once Google has approved this declaration, and Play sends nothing for review until the app dashboard (store listing and every App content item) is complete.

## Permissions not requested

For the reviewer: the app does not request `CALL_PHONE` (emergency calls open the phone's own dialler with `ACTION_DIAL`), `READ_PHONE_STATE`, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, location, SMS or call log permissions.

## App content as entered (22 Dec 2026)

Submitted for review on 23 Dec 2026 at 08:07 by TJ, and approved and published at 08:17, with the store listing, v1.0.8 (484) in closed testing (Alpha) and trader status. See "Play review status" in `release-checklist.md`.

| Item | Entered |
| --- | --- |
| Privacy policy | The published copy of `privacy-policy.md` (its link is in `listing.md`). |
| App access | Restricted: sign-in needed. Sign-in details for the store reviewer are saved as "Store reviewer account", typed by TJ (`reviewer-notes.md`). The reviewer account must be open whenever the app is in review: from the submission until Google's review result (TJ, 23 Dec 06:45). It stays on through the Production review that follows (TJ's step on production). |
| Ads | No ads. |
| Content rating | Everyone; PEGI Parental guidance. The questionnaire says users interact (calls and texts between users). |
| Target audience | 18 and over. |
| Data safety | As in `data-safety.md`. |
| Advertising ID | No (the app uses none). |
| Government app | No. |
| Financial features | None. |
| Health | None. |
| Foreground services | Microphone (background audio input) and phone call (VoIP / telecom), both with TJ's unlisted demo video. See "Foreground service types" above. |

## Store settings and listing as entered (22 Dec 2026)

- **App category:** Business.
- **Store contact:** the public support contact (see Play Console). It is shown on the store listing.
- **Default store listing (en-AU):** from `store-assets\listing-10nov` (outside this repo):
  - name, short and full description, icon and feature graphic;
  - 4 screenshots, in order 01 to 04.
  - The screenshots were padded at the edges to 9:16 (1215 x 2160), because Play now asks for that shape.
  - AI asset label: "Don't label".
