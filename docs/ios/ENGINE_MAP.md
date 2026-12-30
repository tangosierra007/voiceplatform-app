# Engine map: Android to iOS

Where each part of the Android engine is on iOS. The Android code is the behaviour to match, except where this page says otherwise. Checked on 22 December 2026.

- **VpCore:** plain Swift rules, tested with `swift test`. `packages/vp_linphone/ios/vp_linphone/Sources/VpCore`.
- **Plugin:** thin code for Flutter, liblinphone, CallKit, PushKit and notifications. `Sources/vp_linphone`.
- **Seams:** the protocols in `VpCore/Seams.swift` that join them.
- **App:** the app target, `ios/Runner`.

"Gap" means a part that isn't done yet.

## The six differences that matter

1. **There is no foreground service.** iOS suspends the app. A VoIP push wakes it for each call.
2. **Every VoIP push reports a call to CallKit** (IOS-8). Android can ignore a push. iOS can't.
3. **`call_cancelled` as a VoIP push also reports a call** (IOS-47). It ends the call it names, unless that has been answered.
4. **CallKit owns the audio session.** The engine opens audio only between activation and deactivation.
5. **The SIP connection is closed on purpose** 5 s after the app leaves the front, unless a call is up. The platform keeps the contact. It opens again in front, for a push, or for a moment when iOS runs the background refresh (IOS-14).
6. **Nothing can be counted on to run after a restart** until the user opens the app or a push arrives.

## The iOS files

| File | What it does |
|---|---|
| VpCore `EngineCalls.swift` | Every call: which command each state allows, the emergency backstop, SRTP, what the app and CallKit are told |
| VpCore `EngineLink.swift` | When the connection is open, and the push wake |
| VpCore `EngineRegistration.swift` | What the app is told about the registration |
| VpCore `EngineInbox.swift` | Notices and "show this call" requests kept until Flutter takes them |
| VpCore `EngineAudio.swift` | Audio routes from the audio session's ports, and liblinphone's device for each |
| VpCore `EngineEarlyClose.swift` | A faster first sound when a second call is answered on iOS's screen, and the way back when something is not as expected (IOS-70) |
| VpCore `EngineAudioMoves.swift`, `EngineAudioWatch.swift` | The order in which a route is taken, and lost audio for the call log |
| VpCore `EngineLineCalled.swift` | The line called, for the system's call screen (IOS-29) |
| VpCore `EngineSrtp.swift` | The one SRTP suite (IOS-31) |
| VpCore `EngineRefresh.swift` | When to ask iOS for a background task that renews the registration (IOS-14) |
| VpCore `EngineProximity.swift` | When the screen goes dark at the ear (IOS-12) |
| VpCore `EngineExit.swift` | Telling the far end when the app is swiped away in a call (IOS-13) |
| VpCore `EngineCallerId.swift`, `EngineCodecs.swift`, `EngineHold.swift` | What may go in X-VP-Caller-Id (IOS-16), the codecs, and no hold music (IOS-18) |
| VpCore `EngineBuild.swift` | The test CA rule, the push environment, leftovers of an earlier install |
| VpCore `EngineTones.swift` | A call's keypad tones, so that a menu hears every key |
| VpCore `EngineDialler.swift` | The one `tel:` link the plugin may open: an emergency number from one of iOS's own screens |
| VpCore `CallCoordinator*.swift` | CallKit's calls against the engine's, and every push |
| VpCore `PushCall*.swift` | The VoIP push, its token, its age by a clock that may be wrong, and when to ask for pushes at all |
| VpCore `Alert*.swift` | Ordinary notifications |
| Plugin `LinphoneEngine.swift` | Owns the liblinphone Core and the account |
| Plugin `VpLinphonePlugin.swift` | The Pigeon API, `startAtLaunch()`, `startAlerts()`, what every sign-out does, and the `voiceplatform/microphone` channel (IOS-15) |
| Plugin `PushChannel.swift` | The `voiceplatform/push` channel, and the receiver of ordinary notifications, which needs no Flutter |
| Plugin `CallKitProvider.swift` | CallKit's provider and call controller, and `VpCallSystem`, which joins the parts |
| Plugin `PushKitReceiver.swift` | PushKit, on at every launch. When to ask again is in VpCore `PushCallRegistration` |
| Plugin `SystemCallReceiver.swift` | What becomes of a call from iOS's own screens that we don't place: the dialler, or words |
| Plugin `CallIntents.swift` | Calls from iOS's own screens (IOS-22) |
| Plugin `BackgroundRefresh.swift` | iOS's background task for `EngineRefresh` |
| Plugin `AudioRoutes.swift` | Moves the sound, and hears of changes |
| Plugin `CredentialStore.swift` | The account in the keychain |
| Plugin `AlertNotifications.swift` | Ordinary notifications. The app delegate starts it |

## Kotlin files

All are in `packages/vp_linphone/android/src/main/kotlin/au/com/voiceplatform/vp_linphone/`.

| Kotlin file | iOS counterpart | Notes |
|---|---|---|
| `AccountSetup.kt` | `AccountPlan` | Same addresses, TLS only. The expiry differs: 60 s to 30 days with push, 10 minutes at most without (IOS-60) |
| `BackgroundRegistration.kt` | `EngineRefresh`, `BackgroundRefresh` | Not the same: iOS decides whether and when its background task runs, and promises nothing after a restart or update (IOS-14). The registration is also renewed at each push wake and each time the app comes to the front |
| `CallActionActivity.kt` | Not needed | CallKit draws the call screen and sends Answer and Decline to us directly |
| `CallActionGate.kt`: `CallActionGate` | Not needed | Its tokens stop other apps answering through an intent. Only iOS can call our CallKit delegate |
| `CallActionGate.kt`: `PendingUiRequest` | `EngineInbox` | Kept: an answer can come before Flutter is running, so the request to show the call waits for it |
| `CallActionGate.kt`: `LockScreenPolicy` | Not needed | An app can't show itself over the iPhone's lock screen. CallKit does it |
| `CallLogFile.kt` | `CallLogFile` | Same limits (5 calls, 10 MB) and sealing at sign-out. Also takes the app's lines about failed requests (IOS-69). An answer that waits for its INVITE counts as a call (IOS-75). Left out of backups. Not written before the first unlock |
| `ConnectionMachine.kt` | `CallCoordinator` | Same idea: engine states in, CallKit reports out. Maps end reasons to [`CXCallEndedReason`](https://developer.apple.com/documentation/callkit/cxcallendedreason) |
| `CredentialStore.kt` | `CredentialStore`, record in `EngineAccountRecord` | A keychain item, this device only, readable after the first unlock |
| `EngineLifecycle.kt` | Not needed | No service to wait for: the Core starts and stops in one step on the main thread |
| `EngineService.kt` | Not needed | CallKit and the `voip` and `audio` background modes keep a call alive. They don't keep it through a swipe from the app switcher: the app ends its calls first (IOS-13) |
| `EngineStartup.kt` | Not needed | It exists to meet Android's start-foreground deadline. The iOS deadline is reporting the call, in the push handler |
| `HeadlessCore.kt` | Not needed | It decides who stops a Core made without the service. iOS has one owner |
| `IncomingCallNotifier.kt` | Not needed | CallKit rings and shows the call |
| `IncomingSpec.kt` | Not needed | As above. Call waiting is CallKit's too |
| `LinphoneEngine.kt` | `LinphoneEngine`, rules in `EngineCalls` | Method by method below |
| `LogScrubber.kt` | `LogScrubber` | Same rules, tested against the shared scrub table |
| `Mapping.kt`: `Mapping` | `Mapping`, `MappingTypes` | Same states, end reasons, codec order. `car` is a CarPlay route. A car on plain Bluetooth reads as Bluetooth |
| `Mapping.kt`: `Rules` | `EmergencyNumbers`, `Rules` | Same emergency rule and call gate, tested against `packages/vp_linphone/test/fixtures/emergency_numbers.txt` |
| `MediaSecurity.kt` | `MediaSecurity`, applied by `EngineCalls` | Same: SRTP mandatory, and a call without it is ended (APP13) |
| `Messages.g.kt` | `Messages.g.swift` | Generated from the same Pigeon file. Never edited by hand |
| `PushHandler.kt`: `PushHandler` | `CallCoordinator.pushArrived`, `EngineLink.push` | Different rules, below |
| `PushHandler.kt`: `WakeLog` | None | Late wakes aren't counted. There is no battery card to show them on |
| `PushTokenFlag.kt` | `LinphoneEngine.pushTokenUnsent` | Kept: PushKit can give a new token while Flutter isn't running, and only the Dart side can send it to the API |
| `ReregisterWork.kt` | `EngineRefresh` | See `BackgroundRegistration.kt` |
| `ServiceNotice.kt` | Not needed | No service notification |
| `TelecomBridge.kt` | `CallKitProvider` | Behind the `VpCallReporting` and `VpCallControlling` seams |
| `TestCaTrust.kt` | `EngineBuild.rootCaData`, `tool/ios/debug_info_plist.sh` | Debug builds only, as on Android |
| `VpConnection.kt` | `CallCoordinator` | CallKit calls are UUIDs, not objects, so this is a table of engine call IDs and UUIDs |
| `VpLinphonePlugin.kt` | `VpLinphonePlugin` | The same Pigeon host API. The Android-only parts answer "nothing to do" |
| `VpPush.kt` | `PushKitReceiver`, `AlertNotifications` | A PushKit registry, made at every launch, for calls. Ordinary notifications for the other types |

**A VoIP push, step by step:**

1. The call is reported to CallKit as "Incoming call", before anything else. PushKit's completion runs once CallKit has answered.
2. The engine registers on a fresh connection, and the INVITE joins the waiting call.
   - **Which call** is what the INVITE's `X-VP-Push-Id` header says: the `pushId` of the push sent for it (IOS-34). An id that no waiting call has makes a new call.
   - **No header means unknown,** not "no push". The INVITE then joins the oldest call still waiting.
3. An answer before the INVITE is held until it comes. After a decline before the INVITE, that push's INVITE is declined when it comes. One with no header is declined only if no other push has come since.
4. No INVITE within 4 s of registering ends the call as ended by the caller, unless the user has answered it (IOS-46). With no registration it ends 10 s after the push, as unanswered. An answered one ends 13 s after the push, as failed. The connection stays open for 25 s from the push, so a later INVITE rings as a new call.
5. Some pushes have no call of their own to show. iOS still wants each one reported (IOS-37).
   - **A repeat** is reported with the UUID of the call it repeats. CallKit refuses that, so the user sees nothing.
   - **A second push while a call waits for its INVITE** counts as the same call, and its time starts again. If it was another call, its INVITE rings as a new one.
   - **A cancel push** is reported with the UUID of its call, which then ends (IOS-47). A push for a call that is over doesn't ring for 60 s.
   - **Older than 60 s, after sign-out, or not a call:** with a call on the screen, the same as a repeat. With none, it's reported as a separate call and ended at once. For an old one the engine still registers, so a call that is there after all rings from its INVITE (IOS-35).
6. iOS may refuse the call (IOS-26).
   - **Before the INVITE** nothing is declined. The push had no number, so iOS is asked again when the INVITE brings it. A caller the Focus allows then rings.
   - **Refused again because of a Focus,** or for any reason but a block: this phone stays silent and the call rings out. The user's other devices keep ringing, and voicemail takes it as usual.
   - **A caller the user has blocked** is declined on this phone only (486). iOS can only say so when it's given the number. If it has already taken the nameless call from the push, the INVITE only fills in the caller, so a blocked caller still rings (IOS-48).
7. Nobody answers, and CallKit ends the call by itself 60 s after the report (IOS-73). `CallCoordinator` knows that End by its time, and drops the call. `EngineCalls.ringOut` tells the app that it was missed, and sends nothing: liblinphone's call rings on unseen and without a beep until the CANCEL, or gets 480 after 20 s.

The rest of `android/src/main`:

| Android | iOS counterpart |
|---|---|
| `AndroidManifest.xml` | `ios/Runner/Info.plist` (background modes, usage texts) and the two entitlements files (push, associated domains) |
| `res/values/strings.xml` | Not needed: the texts are for notifications CallKit replaces |
| `res/drawable/vp_linphone_ic_call.xml` | `CallKitIcon` in the asset catalogue, from the launcher mark (`tool/ios/render_icons.py`) |

## CallEngine methods

From `packages/call_engine/lib/call_engine.dart`. The Dart class `VpLinphoneEngine` is shared, so only what sits under it changes.

**Which way a command goes.** From our own screen it goes to the engine at once, and `CallCoordinator` then tells CallKit, so both screens agree. From the system's screen, a headset or a car it comes through CallKit to the engine.

| Method or stream | On iOS |
|---|---|
| `start()` | Starts the Core. Also safe when a push has already started it. Clears an account left by an earlier install |
| `stop()` | Ends every call and stops the Core, then tells CallKit and the app |
| `register()` | Same. Keeps the account in the keychain first, then registers. Push details only when the API serves them |
| `unregister()` | Same. Forgets the account, clears the call logs, seals them. Waits up to 5 s for the platform |
| `updatePush()` | Same, with the PushKit token |
| `registration` | Same, but a connection we closed ourselves isn't reported as offline |
| `call()` | Emergency check first, then the account, registration and microphone. CallKit is asked to start the call, and the INVITE goes out when it does. If it refuses, or takes more than 5 s, nothing is sent (IOS-52) |
| `answer()` | Answers in the engine. Once connected, CallKit is asked to answer too, and it then turns the audio on. From the system's screen, CallKit comes first |
| `decline()` | SIP 486, so other devices keep ringing |
| `toVoicemail()` | SIP 302, then the call is reported as ended. The system screen has no such button, so it is in the app only |
| `hangup()` | Ends the call, then tells CallKit |
| `hold()`, `resume()` | Same, and CallKit is told. A second tap waits for the first to be answered (IOS-43). Merged calls go together (IOS-33). iOS also holds calls itself, for a mobile call |
| `setMuted()` | One microphone for all calls, and both screens show the same. The next call starts unmuted |
| `sendDtmf()` | RFC 4733. One tone at a time, the next once the audio thread has sent the last (`EngineTones`): liblinphone's own sequence loses keys. Android has the same queue since #118. Tones from the system keypad arrive through CallKit. A hold drops the ones not sent yet |
| `transferBlind()` | Same. An emergency target is refused first |
| `transferAttended()` | Same, once a hold on its way is answered (IOS-43) |
| `merge()` | Same local conference, once a hold on its way is answered (IOS-43). CallKit is told first that the calls are grouped, or it would hold one of them. If it fails, they are ungrouped (IOS-55) |
| `setAudioRoute()` | Moves the sound while CallKit has the audio on. Asked for earlier, it is applied then |
| `audio` | From the audio session's route changes, so it follows the system screen, a headset or a car |
| `calls`, `activeCalls` | Same |
| `inputLevel` | Same, at about 20 Hz, only with the app in front |
| `exportLastCallLog()` | Same format and size limit |

## Android extras on the Dart engine

Not in the `CallEngine` contract, but in the shared Pigeon file, so the iOS side must answer them.

| Method or stream | On iOS |
|---|---|
| `syncState()` | Needed: Flutter can start after a push has already woken the engine |
| `pushMessages`, `takePendingPushes()` | Needed. `AlertNotifications` feeds them |
| `uiRequests`, `takeUiRequest()` | `showCall`, after an answer in the system's screen or a call from another of iOS's screens. `showVoicemail` and `showMessages`, after a tapped notice. `showIncoming` is never sent |
| `callQuality` | Same |
| `pushTokenUnsent()`, `markPushTokenSent()` | Needed, as above |
| `fullScreenIntentDenied`, `canUseFullScreenIntent()`, `openFullScreenIntentSettings()` | CallKit always has the lock screen. Answers "allowed" and never fires |
| `batteryStatus()`, `openBatteryOptimizationSettings()` | iOS has no such setting. Answers "exempt", so the card never shows |
| `isKeyguardLocked()` | Answers whether protected data is locked away |
| `moveToBackAfterCall()` | Answers "no" and does nothing: an iPhone app can't put itself behind another. The app doesn't ask on an iPhone |

## In the app, outside the plugin

| Android | On iOS |
|---|---|
| `keys/DeviceKeyStore.kt` | `ios/Runner/Keys/DeviceKeyStore.swift`: the same P-256 key and formats, in the Secure Enclave, behind the same Pigeon API. The simulator uses a software key |
| `lib/platform/phone.dart`, `AndroidPhoneLauncher` | `ios/Runner/PhoneChannel.swift`, set up before every other channel. Its Dart side is `IosPhoneLauncher`. Tests always use a fake (IOS-3) |
| Firebase token in `push_tokens.dart` | The `voiceplatform/push` channel. Its Dart side is `PushKitTokenSource` for calls and `VpAlerts` for ordinary notifications |
| `lib/engine/full_screen_access.dart`, the battery card | Never shown |
