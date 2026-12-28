# Ordinary notifications on iPhone

For the platform team (sections 1 to 4) and the app (the rest). It covers `voicemail`, `message`, `signed_out` and `config`. Incoming calls are not here: they use PushKit and CallKit (IOS-8).

Every statement about iOS links to Apple's page, read on 22 December 2026. Anything Apple doesn't settle is in [Handset checks](#11-handset-checks).

## 1. What the platform sends

From `PushMessage` in `contracts/app-api.openapi.yaml`, as the platform built it. The contract has had these details per type since #138:

| | `voicemail` | `message` | `signed_out` | `config` |
|---|---|---|---|---|
| **Kind of push** | Visible | Visible | Visible, and wakes the app | Background |
| `apns-push-type` | `alert` | `alert` | `alert` | `background` |
| `apns-topic` | `au.com.voiceplatform.app` | same | same | same |
| `apns-priority` | `10` | `10` | `10` | `5` |
| `apns-expiration` | `sentAt` + 7 days | `sentAt` + 7 days | `sentAt` + 7 days | `0` |
| `apns-collapse-id` | `voicemail` | `message` | `signed_out` | none |
| `apns-id` | the `pushId` | same | same | same |

All go to the **alert** token. The `voip` token and the `.voip` topic are for calls only.

`voicemail`:

```json
{
  "aps": { "alert": { "loc-key": "push.voicemail" }, "sound": "default", "badge": 3 },
  "type": "voicemail",
  "pushId": "5e0c1a52-3b0f-4d6e-8a51-0c8e5f1d2a01",
  "sentAt": "2026-12-22T01:02:03Z"
}
```

`message`:

```json
{
  "aps": { "alert": { "loc-key": "push.message" }, "sound": "default", "badge": 4 },
  "type": "message",
  "pushId": "5e0c1a52-3b0f-4d6e-8a51-0c8e5f1d2a02",
  "sentAt": "2026-12-22T01:02:03Z"
}
```

`signed_out`:

```json
{
  "aps": { "alert": { "loc-key": "push.signed_out" }, "content-available": 1, "badge": 0 },
  "type": "signed_out",
  "pushId": "5e0c1a52-3b0f-4d6e-8a51-0c8e5f1d2a03",
  "sentAt": "2026-12-22T01:02:03Z",
  "deviceId": "0b7a5d0e-6c1f-4f3e-9a57-2f6f0f6b1a01"
}
```

`config`:

```json
{
  "aps": { "content-available": 1 },
  "type": "config",
  "pushId": "5e0c1a52-3b0f-4d6e-8a51-0c8e5f1d2a04",
  "sentAt": "2026-12-22T01:02:03Z"
}
```

- **The words are the app's.** iOS looks each `loc-key` up in `ios/Runner/en.lproj/Localizable.strings`. `push.config` is there too, in case that push ever comes as a visible one.
- **`badge` can be missing** from `voicemail` and `message`, when the platform can't read the count. The number on the icon then stays as it is.
- **The app reads only the keys beside `aps`,** so it also takes the shapes we had before.

`AlertDocExamplesTests.swift` runs these examples through the app's own parser, and holds the keys to the strings file. Change them here first.

### Rules for every push

- **Generic wording only (APP5).** No name, number, message text, mailbox or line name, in any field. Apple's servers see the payload. The badge number is the one fact about the user in it.
- `pushId` is a lower-case UUID, new for each push, and also goes in `apns-id`, which [must be one](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns).
- Our keys sit beside `aps`, not in it. The payload limit is [4 KB](https://developer.apple.com/documentation/usernotifications/generating-a-remote-notification).
- No `mutable-content`, `category` or `interruption-level`.

### Why these choices

- **Voicemail and message are visible, not background.** Apple [doesn't promise to deliver](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app) a background push and suggests at most two or three an hour. A visible one needs none of the app's code to run.
- **They don't also wake the app.** If iOS starts the app in the background all the same, Dart may run ([section 12](#12-a-start-in-the-background)) but fetches nothing. The app fetches when it opens.
- **`signed_out` is one push that does both.** The notice tells the user even when the app can't run. `content-available` gives the app a chance to forget its account at once. Two separate pushes would be worse: for a phone that is offline Apple [keeps only one per app](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns), so one could replace the other.
- **`config` is background only.** There is nothing to tell the user. It is a hint for an app that is open. A closed app checks when it opens, so the platform must never rely on this push. Priority 5 is [required](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns) for the background type.
- **`config` expires at once (`0`)**, so it is never stored in place of a voicemail notice. This is the same one-per-app rule.
- **One notice per type (collapse ID).** Five that all read "New voicemail" say no more than one. The badge carries the count.

## 2. Tokens

An iPhone has two tokens. Store both against the device:

| Kind | From | Topic | Used for |
|---|---|---|---|
| `voip` | PushKit | `au.com.voiceplatform.app.voip` | `incoming_call`, and the SIP contact's `pn-prid` |
| `alert` | `registerForRemoteNotifications` | `au.com.voiceplatform.app` | everything on this page |

The contract's `PushTokenInput` has a field for each. The app sends both for APNs, and neither from Android, as the API refuses them with FCM:

- **`kind`:** `voip` or `alert`. The app sends each token with its own.
- **`environment`:** `sandbox` or `production`. Left out when the app can't tell. The API then takes production.
- **The alert token** goes at every sign-in. **The VoIP token** goes only once the platform serves an APNs `pushParam`: before that nothing could use it.
- **The shape:** 64 to 200 hex characters, or the API answers 400. The app treats any other token as none. One that is refused all the same isn't sent again until the token changes, somebody signs in or the app starts (IOS-60).

What we expect of the platform:

- A `PUT` replaces only the stored token of the same `kind`.
- `sandbox` goes to `api.sandbox.push.apple.com`, `production` to `api.push.apple.com`.
- `environment` missing, or a `BadDeviceToken` answer: try the other server once and store the one that worked. The code also means [the wrong environment](https://developer.apple.com/documentation/usernotifications/handling-notification-responses-from-apns). If both refuse, delete that token. Don't loop: Apple closes a connection that makes too many errors.
- `410`: delete that token only, unless the app has sent it again since Apple's `timestamp`.

**How the app knows its environment** (`AlertEnvironment.detect`). It is the [`aps-environment`](https://developer.apple.com/documentation/bundleresources/entitlements/aps-environment) the build was signed with. Debug or release doesn't decide it: a release build run from Xcode still has a development profile. iOS has [no call that reads it](https://developer.apple.com/forums/thread/756403).

| Build | What the app finds | Answer |
|---|---|---|
| Run from Xcode, debug or release | `embedded.mobileprovision` says `development` | sandbox |
| Ad hoc | The same file says `production` | production |
| TestFlight, App Store | No file: [Apple takes it out](https://developer.apple.com/forums/thread/767609) | production |
| Simulator | Known when compiled; it uses [the sandbox only](https://developer.apple.com/documentation/xcode-release-notes/xcode-14-release-notes) | sandbox |
| A file it can't read | | unknown, so the field is left out |

The app asks for its token at every launch and never stores it, as [Apple says to](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns). With no token it asks again each time it comes to the front. No permission is needed for a token.

## 3. The number on the icon

**The rule:** new voicemail, plus missed calls not yet seen, plus unread messages. It equals the Recents badge plus the Messages badge. Messages count only for a user who has that tab (`permissions.messages`).

**Who sets it:**

| When | Owner | How |
|---|---|---|
| App closed or suspended | Platform | `badge` in the push. Always the whole number, from the same query as `Me.badges`, never "one more" |
| App in front | App | Set each time a tab badge changes. A `badge` in a push is ignored |
| Signed out | Both | The platform sends `0` in `signed_out`. The app sets `0` at any sign-out |

**Badge only push: not in the contract.** We have asked for it. Send it when the count changes with no other push, and the device has no open event stream. For example, voicemail heard on the desk phone, a message read elsewhere, or a missed call. Wait 30 seconds so several changes go as one. It isn't needed for the first test build.

**A gap for the platform:** the contract has no push type for a missed call. A phone that never registered after its call push should get an ordinary notice. Until there is a type for it, only the badge shows it.

## 4. `signed_out`

### What the platform must do, in this order

1. Refuse the device from that moment: its access and refresh tokens, and its SIP login for every request.
2. Remove its SIP contact, push parameters included, so no call rings it and no VoIP push goes out.
3. Send `signed_out` to the alert token.
4. When Apple has answered, delete both tokens. Send that device nothing more: a later push could replace the stored `signed_out`.

Don't send it when the user signs out on the phone itself.

**`deviceId`** is in the contract, always, and only for this type. It is the app's own device ID and names nobody. Apple may hold the push for days, and the alert token doesn't change when someone signs in again on that phone. The app ignores one that names another device.

### What happens on the phone

| The app is | The notice shows | The app forgets its SIP account |
|---|---|---|
| Open | No, the app shows AppSignedOut | At once |
| Suspended | Yes | Expected soon after. Not guaranteed |
| Ended by iOS | Yes | Expected: iOS [starts it in the background](https://developer.apple.com/documentation/uikit/uiapplicationdelegate/application(_:didreceiveremotenotification:fetchcompletionhandler:)). Not guaranteed |
| Swiped away by the user | Yes | **No.** iOS won't start it until the user opens it or restarts the phone (same page) |
| Offline | When it is back, if within 7 days | As above, by then |
| Notifications refused | No | As above: the wake needs no permission |

So the phone can hold a SIP password after a sign-out. **It must be worthless by then**, which is why step 1 comes first and never waits for the app.

When the app does run:

1. It forgets the SIP account in the keychain, stops the engine and tells Dart `cleared`. This needs no Flutter. With no account on the phone it stops nothing: somebody may be signing in just then.
2. It keeps the API session until Dart has asked the server, because the `device_revoked` answer is what says who and when. The server has already revoked it.
3. Dart clears the session and the device key, and shows AppSignedOut.
4. The badge goes to 0 and old notices are removed. "You've been signed out" stays until the app opens.

The same check runs at every start, so a push that never arrives changes only when the user finds out.

**One without `deviceId`, or while the keychain can't be read:** the phone can't tell whether it's meant, so step 1 is left out. Dart asks the server, which knows (IOS-61). If Flutter isn't running, the check at the next start does it.

## 5. Each app state

| The app is | `voicemail`, `message` | `config` |
|---|---|---|
| Open | Dart refetches and the tab badge changes. No banner or sound | Checked at once |
| Suspended or ended | iOS shows the notice. No code runs | The app may wake. Dart acts at the next open |

- **Opened by its icon:** notices still in Notification Center are handed to Dart, then cleared. One the user swiped away never reaches the app, so Dart also has to refetch each time it comes to the front.
- **Tapped, from the lock screen or a cold start:** the notice is handed over, then the place to open: `voicemail` to Recents with the Voicemail filter, `message` to Messages. For `signed_out` the app goes to AppSignedOut by itself.
- **An unknown type** is ignored, so the platform can add one without breaking older apps.

### How a tap reaches the screen

`onPush` says something arrived. It doesn't say the user tapped, and a push that arrived earlier is dropped as a repeat. So a tap sends its own request, `showVoicemail` or `showMessages`, through `onUiRequest` with an empty `callId`. If Flutter isn't up yet, `takeUiRequest` gives it once. If a call waits as well, the call is the answer and the tap follows through `onUiRequest`.

The app opens the tab once it knows somebody is signed in. Signed out, the tap is dropped. With a call on the screen, the tab opens after the call. Android never sends these two.

## 6. Permission

Calls ring without it. Only the notices, their sound and the badge need it.

- **When:** the first time the user opens Recents or Messages after signing in, and never during a call. Those are the tabs the notices match. Sign-in already asks for the microphone, and Apple advises [asking in context](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications), not at first launch.
- **How:** our own short sheet first. iOS shows its prompt [only once](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications), so it comes only after "Turn on".
- **"Not now" or refused:** never asked again by itself. Me shows a row until notifications are on.
- **No trial ("provisional") permission:** it gives [no sound, banner or lock screen notice](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications), so people would think voicemail notices don't work.

### Wording (approved, IOS-11)

| Where | Text |
|---|---|
| Notices | New voicemail / New message / You've been signed out |
| `config`, if it ever comes as a visible notice | Your settings have changed |
| Sheet, title | Turn on notifications? |
| Sheet, text | They tell you about new voicemail and messages when the app is closed. They never show who it's from or what it says. Calls ring either way. |
| Sheet, text with no SMS line | They tell you about new voicemail when the app is closed. They never show who it's from. Calls ring either way. |
| Sheet, buttons | Turn on / Not now |
| Me, row title | Notifications are off |
| Me, row text | Calls still ring. You won't be told about new voicemail or messages. |
| Me, button | Turn on, or Open Settings after a refusal |

## 7. How it is built

- **`VpCore/Alert*.swift`:** every rule above, tested on Linux.
- **`vp_linphone/PushChannel.swift`:** the channel in section 8, and the receiver, which lives as long as the app.
- **`vp_linphone/AlertNotifications.swift`:** thin. It adds itself to Flutter's application delegate hooks, through `FlutterAppLifeCycleProvider`, when the app launches. That is the same list `registrar.addApplicationDelegate` fills, without waiting for a plugin: iOS may start the app in the background with no scene, and then no plugin is registered.
- **No swizzling and no Firebase.** The app leaves Firebase out (IOS-5), so nothing else takes the notification delegate.
- **A push is never logged with its token.** Printing `AlertToken` doesn't show it.

## 8. What the plugin and app add

Done, except what the Dart part at the end still waits for.

**App target:**

1. `remote-notification` in `UIBackgroundModes`. Background pushes [need it](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app).
2. In `AppDelegate`, start it after `super` and before returning:

   ```swift
   VpLinphonePlugin.startAtLaunch()
   let ok = super.application(application, didFinishLaunchingWithOptions: launchOptions)
   VpLinphonePlugin.startAlerts()  // AlertNotifications.shared.start(receiver:)
   return ok
   ```

   Before returning, because Apple says a later delegate [can miss notifications](https://developer.apple.com/documentation/usernotifications/unusernotificationcenterdelegate). After `super`, because Flutter takes a hook that is already there to mean its plugins have had the launch event, and then doesn't send it to them.
3. In `SceneDelegate`, `scene(_:willConnectTo:options:)`: call `super`, then pass [`connectionOptions.notificationResponse`](https://developer.apple.com/documentation/uikit/uiscene/connectionoptions/notificationresponse), if there is one, to `AlertNotifications.shared.opened(_:)`. A second report of the same tap is ignored.

**Plugin:**

1. A receiver that lives as long as the app, not the plugin instance: `AlertReceiving` for the notices, `AlertTokenReceiving` on `AlertNotifications.shared.token`.
2. Drop the plugin's own `didReceiveRemoteNotification` hook. This one takes them all.
3. Call `AlertNotifications.shared.signedOut()` on every sign-out.
4. On the `voiceplatform/push` channel, beside the VoIP calls:

| Method | Direction | Arguments and answer |
|---|---|---|
| `alertToken` | Dart asks | `{token, environment?, kind: "alert"}`, or nil |
| `onAlertToken` | Swift tells | the same map |
| `alertStep` | Dart asks | `{moment: recents, messages or turnOn, callUp}`, answers `nothing`, `explain`, `systemPrompt` or `openSettings` |
| `alertStatus` | Dart asks | `notAsked`, `refused` or `allowed` |
| `askAlerts` | Dart asks | shows iOS's prompt, answers true when allowed |
| `openAlertSettings` | Dart asks | nothing |
| `setBadge` | Dart tells | `{recents, messages, showsMessages}` |
| `userLines` | Dart tells | `{count}`, for the system's call screen (IOS-29) |

**PushKit** has its token on the same channel. Dart asks `voipToken`. Swift tells `onVoipToken`: the token's map, or nil when iOS has withdrawn it. PushKit stays on, signed in or not (IOS-23).

**Dart** (`lib/engine/alerts.dart`, `lib/shell/phone_prompts.dart`): sends the alert token to the API and never to the SIP contact, sets the badge, and asks for permission as in section 6, never at sign-in.

Still open:
- The counts aren't yet refetched each time the app comes to the front.

## 9. No notification service extension for now

An extension can change a visible notice before it shows, and would run [even after the user swiped the app away](https://developer.apple.com/forums/thread/769303). We don't need that yet:

- There is nothing to add to a notice. Names and text are left out on purpose (APP5).
- It could wipe the SIP account after a swipe, but only by sharing the keychain item with a second program. Section 4 already makes that account worthless.
- It costs another target, app ID and profile to sign and test.

Look again if the owner wants names in notices, or requires the account to be wiped even after a swipe.

## 10. Contract changes asked for

**Done:** `environment` and `kind` on `PushTokenInput`, `deviceId` on `PushMessage`, and the payloads and headers of section 1, type by type.

**Still asked for:**

- A push that only changes the badge (section 3).
- To decide: a type for a missed call (section 3).

## 11. Handset checks

Nothing here can be proven on Linux:

1. A tap on a killed app opens the right place, once. Apple's pages name both the delegate and the scene as the way it arrives.
2. `signed_out` wakes a suspended app, and one ended by iOS. The keychain item is gone before the app is opened.
3. After a swipe the notice shows and the item stays, until the app opens.
4. A second voicemail with the same collapse ID sounds again.
5. The token's environment is right in a debug build, a release build run from Xcode, and TestFlight.
6. With notifications refused, calls ring, and `signed_out` still wakes the app.
7. A phone signed in with no network gets its VoIP token once it is online and the app is opened, and then rings when closed. Apple's page says a new value for `desiredPushTypes` registers; it doesn't say the same value does.
8. After a sign-out with no network, a call shows for a moment and ends, and the next sign-in rings.

## 12. A start in the background

iOS can start the app without anyone opening it: for a push, for the daily renewal of the registration, or for a finished download.

- **Measured, 26 Dec 2026, in the simulator (iOS 27.3), for a finished download:** iOS connects a scene in the background, so Flutter and Dart run. Scene and Flutter within 0.2 s, Dart's refresh of the session after 1.0 s, its request for a new SIP password after 1.15 s. The app was never in front.
- **Not measured:** whether a VoIP push does the same on an iPhone. The simulator can't send one. Nor what happens after the app was swiped away.
- **So both must work.** Calls, tokens and `signed_out` count on native code alone. Dart may not take running for being open.
- **In the background Dart doesn't refresh the session.** It waits until iOS has the app active (`UIApplication.applicationState`; inactive isn't enough, see `AppFront`), and everything that needs an access token waits with it. iOS suspends the app soon after such a start, and the answer can be lost. A refresh token counts once: the platform revokes a phone that sends a spent one, and it stops ringing. There is one exception, for a lost answer: for 24 hours the platform answers the last spent token again, while its replacement hasn't been used. The app doesn't count on it, and a platform without it signs the phone out. A new SIP password drops the phone's contacts, so an answer that is lost leaves it unreachable too.
- **One exception:** after a `signed_out` push Dart asks at once, as the phone doesn't ring until that is settled.
- **Not opened for 30 days** (somebody who only answers from the lock screen): the session has run out, and the next opening asks them to sign in again. Until then calls go on ringing, by the platform's code: a session that has run out revokes nothing, and the phone's SIP password holds until the phone is revoked. The registration itself has to be renewed as always, by the daily task or a call.
- **Tests:** `test/ios/background_start_test.dart`.
