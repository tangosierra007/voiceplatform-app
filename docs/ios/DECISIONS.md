# iOS decisions

Decisions for the iPhone app. Each one stands until a later entry here replaces it by number. All were made from 22 to 30 December 2026.

## IOS-1. Minimum iOS 17.0

- **Decision:** the app and the `vp_linphone` plugin support iOS 17.0 and later. Confirmed by the owner.
- **Reason:** Xcode 27 can debug on a phone only from iOS 17 ([Xcode 27.2 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_2-release-notes)). We don't support a version we can't debug.
- **Date:** 22 Dec 2026

## IOS-2. liblinphone 5.5.49 through Swift Package Manager

- **Decision:** the no-video build of liblinphone 5.5.49, pinned by version and checksum in `packages/vp_linphone/ios/vp_linphone/Package.swift`. Confirmed by the owner.
- **Reason:** it is the version the Android build on Play uses, so a SIP or media difference between the two apps is ours, not the library's. The app has no video.
- **Note:** Android moved to 5.5.49 in v1.0.8, so compare the two apps against v1.0.8 or later.
- **Date:** 22 Dec 2026

## IOS-3. No emergency `tel:` link on a real iPhone in a test

- **Decision:** no test, script or person opens a `tel:` link for 000, 112 or 106 on a real iPhone. The handoff is proven with a fake launcher that records the number and opens nothing.
- **Reason:** on Android the dialler waits with the number typed in. On an iPhone there is no such stop: iOS asks for confirmation, and the next tap dials ([Phone Links](https://developer.apple.com/library/archive/featuredarticles/iPhoneURLScheme_Reference/PhoneLinks/PhoneLinks.html)). A real emergency call would be one tap away.
- **Unchanged:** for users, the app still hands these numbers to the phone, before every other check.
- **What a person may do:** open the app's own sheet for 000 and tap Cancel. The sheet only asks iOS whether there is a dialler. "Call 000 now" is never tapped.
- **Date:** 22 Dec 2026

## IOS-4. Builds and tests run on the project's Mac

- **Decision:**
  - iOS builds and tests run on the project's Mac.
  - One push per milestone.
  - No macOS CI job for now.
  - The Mac is never a self-hosted runner for this repo.
- **Reason:** it keeps CI use low. The repo is public, so a self-hosted runner could end up running a stranger's pull request on our own machine.
- **Date:** 22 Dec 2026

## IOS-5. No Firebase on iOS

- **Decision:** the iOS app doesn't include Firebase. The call push token comes from PushKit.
- **Reason:** only PushKit gives the token that a VoIP push needs ([Supporting PushKit notifications](https://developer.apple.com/documentation/pushkit/supporting-pushkit-notifications-in-your-app)). Firebase would add a dependency and no function.
- **How:** the shared Dart packages still list Firebase, so empty stand-in packages take its place on iOS (`ios/stand_ins`). `tool/ios/build_check.sh` fails if Firebase is in the app.
- **Date:** 22 Dec 2026

## IOS-6. The same Flutter as Android

- **Decision:** iOS work uses the Flutter version Android's current release uses: 3.50.4 since `v1.0.9`, and 3.47.8 before that. It moves when Android moves.
- **Reason:** both apps share the Dart code and its golden images. Two Flutter versions would give differences that aren't bugs.
- **Date:** 22 Dec 2026. Moved to 3.50.4 on 23 Dec 2026

## IOS-7. Unused media plugins are left out

- **Decision:** the iOS build leaves out liblinphone's AMR, Codec2 and H.264 plugins and its test frameworks.
- **Reason:** nothing we use links them. Our codecs are Opus, G.722 and G.711, and there is no video.
- **Kept on purpose:** `bctoolbox-ios`. Nothing links it either, but the library opens it by path when the app registers ([SDK_AUDIT.md](SDK_AUDIT.md)).
- **Date:** 22 Dec 2026

## IOS-8. A VoIP push only for an incoming call, and every one reports a call

- **Decision:**
  - The platform sends a VoIP push for `incoming_call` and nothing else.
  - The app reports a call to CallKit for every VoIP push it gets. That includes a duplicate, a push after sign-out, and one it can't act on.
  - A cancelled call is cleared by SIP, never by a second push.
  - Voicemail, message, sign-out and config notices use ordinary notifications.
- **Reason:** iOS ends an app that takes a VoIP push without reporting a call, and stops waking one that keeps doing it ([PKPushType.voIP](https://developer.apple.com/documentation/pushkit/pkpushtype/voip)). Apple also says not to send further pushes to cancel or update a call ([Responding to VoIP notifications](https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit)).
- **Differs from Android:** Android drops a duplicate push and takes `call_cancelled` as a push. iOS must do neither.
- **Date:** 22 Dec 2026

## IOS-9. Our calls stay out of the Phone app's Recents

- **Decision:** `includesCallsInRecents` is off. Our calls show in the app's own Recents and nowhere else on the phone.
- **Reason:**
  - The Phone app's Recents goes to the user's other Apple devices through iCloud. Customers' numbers would leave the app (APP5).
  - We can't clear it at sign-out, and the signed-out screen says nothing is kept on the phone.
  - A push with no call to show would leave an "Incoming call" entry.
- **What we give up:** calling back from the Phone app. People call back from our own Recents.
- **Code:** `CallCoordinator.includesCallsInRecents`, with a test.
- **Replaces:** what item C6 of the handset script expected.
- **Date:** 22 Dec 2026

## IOS-10. An iPad never offers "Call 000 now"

- **Decision:** on an iPad, the emergency sheet has no call button. It shows the notice the app already has: "This device can't make emergency calls. Use a mobile phone or a desk phone to call 000."
- **Reason:** an iPad can say it opens `tel:` links because it passes calls to a nearby iPhone. Nobody should depend on that in an emergency.
- **Unchanged:** the number still never goes to the platform or to CallKit. On an iPhone the button stays.
- **From iOS's own screens too:** an emergency number from a contact's card shows the same words in an alert, and the `tel:` link isn't opened.
- **Before the dialler opens,** a call of ours still waiting to go out is dropped, so it can't be dialled during the emergency call. The dialler never waits for that.
- **In the code:** the app asks iOS for the model before its first screen (`knownIpad` in `lib/platform/device_model.dart`). So an iPhone has its button from the sheet's first frame, and an iPad never shows one. `IosPhoneLauncher.canDial` holds to the same answer.
- **If iOS hasn't given the model:** it counts as an iPhone and the button shows. A missing button on an iPhone is the worse mistake. If iOS then answers that it's an iPad, the notice takes the button's place.
- **Tests:** `test/ios/phone_test.dart`, with a faked iPad, a faked iPhone and a model that never comes.
- **Date:** 22 Dec 2026

## IOS-11. Notification wording, and when the app asks

- **Decision:** the wording in [NOTIFICATIONS.md](NOTIFICATIONS.md), section 6, is approved. The app asks at the first visit to Recents or Messages after sign-in, never at sign-in and never during a call. Our own sheet comes first, and iOS's prompt only after "Turn on".
- **Reason:** those two tabs are what the notices are about. iOS shows its prompt only once, and calls ring without it.
- **Differs from Android:** Android asks at sign-in, because its incoming calls need the permission.
- **Date:** 22 Dec 2026

## IOS-12. The proximity sensor turns the screen off at the ear

- **Decision:** the sensor is on while a call is dialling, ringing out, connected or held by the far end, the route is the earpiece, and the app isn't in the background. Otherwise it's off. A call that only rings here doesn't turn it on, because Answer is on the screen.
- **Reason:** with our call screen open, a cheek can press Hang up or Mute.
- **Limit:** Apple documents the property only as reporting the sensor ([isProximityMonitoringEnabled](https://developer.apple.com/documentation/uikit/uidevice/isproximitymonitoringenabled)). That the screen goes dark is long-standing behaviour, not a promise, so a phone must prove it.
- **Date:** 22 Dec 2026

## IOS-13. Swiping the app away ends its calls

- **Decision:** when iOS says the app is about to end, every call ends: a BYE or CANCEL, or 486 for one still ringing, so the user's other phones keep ringing. The app then holds the main thread for at most 2 seconds, until the far end has answered. It doesn't unregister, so the next call still rings by push.
- **Reason:** iOS ends the process, and the call with it. Without this the far end hears silence until the platform's media timeout.
- **Time available:** Apple gives about five seconds for the whole of [applicationWillTerminate](https://developer.apple.com/documentation/uikit/uiapplicationdelegate/applicationwillterminate(_:)). Our notification comes after that method, so Flutter and its plugins use the same five seconds.
- **Not covered:** a crash, or iOS ending the app without notice. Then the media timeout still ends the call.
- **Differs from Android:** Android's foreground service keeps the call going after a swipe. An iPhone can't.
- **Date:** 22 Dec 2026

## IOS-14. The registration is renewed by a background refresh task

- **Decision:** one `BGAppRefreshTask`, `au.com.voiceplatform.app.renew-registration`, opens the connection, registers and closes it. The app asks for it at half the expiry after the last registration, and never later than one day after. That suits any expiry from 60 seconds up: with 30 days there are about 29 chances. It's asked for each time the app goes to the background, and after every registration there. After a failure it's asked for again in 15 minutes.
- **Also renews:** opening the app, and any call push.
- **What iOS doesn't promise:**
  - It promises only that the task won't run before the time asked for ([earliestBeginDate](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate)). It may run hours late or never.
  - How often it runs depends on how much the app is used.
  - It doesn't run while Background App Refresh is off for the app. After the user swipes the app away, don't count on it until the app is opened again.
  - It has about 30 seconds. We stop at 20.
- **So:** an expiry of minutes or hours can't be kept alive on an iPhone, whatever the app does. The platform must serve days, and 30 is a good number. A phone with no calls and no refresh for one whole expiry stops ringing until it's opened. Only the platform can see that coming, for example by sending an ordinary notification before the contact lapses.
- **The longest expiry** is now 30 days with push and 10 minutes without (IOS-60).
- **Differs from Android:** Android's service stays registered, and a job registers again after a restart, an update or a failed register.
- **Date:** 22 Dec 2026

## IOS-15. A locked answer with the microphone off is explained later

- **Decision:** when a call answered on the system's screen fails because the microphone is refused, the engine keeps a request in `EngineInbox`. The app takes it once and shows AppMicrophone, unless the microphone has been turned on since. It's one yes or no in the app's settings, with no number and no call, and it goes at sign-out.
- **Reason:** CallKit's screen can't say why the call vanished, and iOS may end the app before the user opens it.
- **Differs from Android:** Android opens our own call screen to answer, so it can explain at once.
- **Date:** 22 Dec 2026

## IOS-16. Only `withheld` or an E.164 number goes in X-VP-Caller-Id

- **Decision:** any other value refuses the call before an INVITE is built. The rule is the one Dart uses for the answer: a plus, then 6 to 15 ASCII digits, the first not 0. Nothing is trimmed or repaired.
- **Reason:** the value becomes a SIP header, so a line break in it could add another one.
- **Date:** 22 Dec 2026

## IOS-17. A call made as the app opens waits for the registration

- **Decision:** a call from the app waits up to 10 seconds for the phone to register, and shows as dialling. Then it goes out, or ends as `networkLost` with no connected time, which means only this. It's refused at once, as before, when nobody is signed in, the account was refused, or another call is up.
- **Emergency numbers** are checked first and never wait.
- **Reason:** iOS closes the connection in the background (`EngineLink`), so the app is briefly unregistered each time it opens. Siri and car calls already wait as long.
- **Differs from Android:** Android's service stays registered, so it refuses with "not registered".
- **Date:** 22 Dec 2026

## IOS-18. The phone sends no hold music

- **Decision:** the engine clears liblinphone's hold music file after each start of the Core. A hold is still a re-INVITE with `a=sendonly`, which tells the platform to play its own music. The phone sends no audio while it holds.
- **Reason:** with no file set, liblinphone picks its own sample track (`get_default_onhold_music` in `linphonecore.c`) and plays it to the other person.
- **Why not `inactive`:** liblinphone can send that instead (`inactive_audio_on_pause`), but `sendonly` is the usual sign of a hold (RFC 3264, section 8.4) and what Android sends.
- **Date:** 22 Dec 2026

## IOS-19. The engine never lets liblinphone place a call

- **Decision:**
  - **REFER:** `[sip] auto_accept_refer` is 0. The far end gets 202 Accepted (liblinphone always sends that) and nothing follows: no call, and no NOTIFY. Our call carries on. Our own transfers don't use this setting.
  - **301 or 302 to our INVITE:** the call ends, as `failed`.
  - **Any other outgoing call that `place` didn't ask for** is ended, and neither the app nor CallKit hears of it.
- **Reason:** every call goes out through the app's own checks and CallKit.
- **How a redirect is stopped:** there is no setting. liblinphone sends the INVITE on inside its SIP layer with no callback to the app. Before it does, it looks our call up by Call-ID, and it ends the call if it finds none (`process_redirect` in `callbacks.c`). So the engine changes the Call-ID in the call's log while the call is unanswered, and puts it back after. The function for that is exported by the library but isn't in its public headers, so it is looked up by name. If a later version drops it, the engine logs an error at start, and a redirected call is ended just after its new INVITE has gone.
- **Date:** 22 Dec 2026

## IOS-20. Our own hold is checked for SRTP too

- **Decision:** a call is judged when it becomes paused, as in the other states that can carry audio.
- **Safe with IOS-18:** a hold with no audio still reads as SRTP. liblinphone goes by the negotiated SDP and the stream's keys, not by what is being sent, and with both ends on hold by the SDP alone.
- **Date:** 22 Dec 2026

## IOS-21. The audio session is set up again before each call

- **Decision:** before a call, the engine sets the category, mode and options, asks for 48 kHz, and clears the preferred microphone. It does nothing while CallKit has the session active. CallKit still does the activating.
- **Reason:** the player and the greeting recorder share the one session, and a recording leaves it asking for 16 kHz.
- **Input channels** are left alone. A recording asks for one, which is what a call uses, and iOS refuses a request for fewer than one ([setPreferredInputNumberOfChannels](https://developer.apple.com/documentation/avfaudio/avaudiosession/setpreferredinputnumberofchannels(_:))).
- **Differs from Android:** there each player has its own audio focus and attributes.
- **Date:** 22 Dec 2026

## IOS-22. No Siri. A call from a contact's card still works

- **Decision:** the app has no Siri handler. It still takes a call that iOS's own screens hand to it, such as a contact's card. The number is checked for an emergency number first, and one goes to the phone's own dialler, never to us.
- **Reason, Siri:** iOS asks an app delegate for a handler [only in an app with several scenes](https://developer.apple.com/documentation/sirikit/dispatching-intents-to-handlers), and Siri needs [its own capability](https://developer.apple.com/documentation/xcode/configuring-siri-support). We have neither, so the handler could never run. It's gone.
- **Reason, the rest:** Apple says an app with CallKit [may be sent this intent by system screens](https://developer.apple.com/documentation/intents/instartcallintent), and [showed one on a contact's card](https://developer.apple.com/videos/play/wwdc2016/230/). With IOS-9 the Phone app's Recents can't send one. Whether a card offers us at all, only a phone can show.
- **When the call starts the app,** the engine isn't up yet. That counts as not registered yet: the call waits up to 10 seconds, then goes out or fails.
- **A failure is said** in an iOS alert with words the app already has, because Flutter may not be running. Signed out, there is no alert: the sign-in screen is showing.
- **Also taken:** `INStartAudioCallIntent`. It's deprecated, but a developer [reports iOS 17 still sending it](https://developer.apple.com/forums/thread/777724).
- **Date:** 22 Dec 2026

## IOS-23. The phone asks for VoIP pushes at every launch, signed in or not

- **Decision:** `desiredPushTypes` is set to VoIP at every launch and never cleared. Every push is reported to CallKit (IOS-8), whether or not somebody is signed in. The token is kept over a sign-out.
- **Replaces** the first IOS-23, which switched PushKit off at sign-out.
- **Reason:** Apple says to [create the registry and configure it at every launch](https://developer.apple.com/documentation/pushkit/pkpushregistry), and doesn't describe switching it off. A push that starts the app and finds nobody registered can't be reported, and a phone that switched off and never got its token back would be signed in and never ring. A call that shows for a moment on a signed-out phone is the smaller harm.
- **The ghost calls** are stopped where they start: a sign-out made with no network is kept and sent later, so the platform stops sending.
- **No token:** PushKit has no "failed" callback. While there is no token, the app asks again when Dart wants it, at each registration and each time the app opens, and logs that it did. Whether asking again helps isn't documented, so a phone has to show it.
- **Support can see it:** after 3 minutes signed in with no token, "Send call logs to support" ends with a line that says so, even if no call was logged.
- **Date:** 22 Dec 2026

## IOS-24. A plain cover in the app switcher

- **Decision:** when the app goes to the background, a plain cover with our mark goes over it, whether or not Face ID unlock is on. It comes off 0.2 seconds after the app is active again.
- **Reason:** iOS [takes its picture](https://developer.apple.com/documentation/uikit/preparing-your-ui-to-run-in-the-background) for the switcher just after that moment. Flutter has stopped drawing by then, so the app's own lock screen can't be in it.
- **Never over a live call:** Flutter draws nothing between the background and being active, so until then the cover hides only an old picture.
- **Date:** 22 Dec 2026

## IOS-25. A call is shown as connected once its media is known

- **Decision:** liblinphone reports Connected before the streams start, and a good call reads as not encrypted there. The app is told of the connection with the next state, or after 1 second if none comes. CallKit is told at once, because it hands over the sound. The SRTP check and the end of a call never wait.
- **Reason:** the first real call was shown as unencrypted for a moment.
- **Date:** 22 Dec 2026

## IOS-26. A Focus or Do Not Disturb lets the call ring out

- **Decision:** the call is reported again with its number when the INVITE comes, so callers the Focus allows get through. If iOS still refuses it because of a Focus, this phone stays silent and the call rings out. It is declined only when iOS says the caller is blocked.
- **Why:** the caller hears ringing, and the user's other devices keep ringing. Answering 486 at once would look like a busy phone.
- **Date:** 22 Dec 2026

## IOS-27. The first release is for iPhone only

- **Decision:** the app supports iPhone and not iPad. Confirmed by the owner.
- **Reason:** an iPad version needs its own screenshots and testing. Developers report that it [can't be taken back once published](https://developer.apple.com/forums/thread/852260), while adding it later is open to us.
- **Set in:** `TARGETED_DEVICE_FAMILY = 1`, with no iPad orientations in `Info.plist`. `tool/ios/check_project.py` fails if either comes back.
- **An iPad can still install it.** iPads [run iPhone apps in a phone-sized frame](https://developer.apple.com/forums/thread/817867), so IOS-10 stays: an iPad never offers "Call 000 now".
- **How code must tell an iPad:** by the model, never by `userInterfaceIdiom`. The idiom says phone when an iPhone app runs on an iPad. Reported by developers, so check it once on a real iPad or the simulator.
- **The wide layout stays.** Android and an open folding iPhone use it.
- **Not used:** requiring `telephony` in `Info.plist`, which hides an app from iPads in the App Store. Apple says to require only what the app can't work without.
- **Date:** 22 Dec 2026

## IOS-28. `ITSAppUsesNonExemptEncryption` isn't set

- **Decision:** the key stays out of `Info.plist`. App Store Connect then asks about encryption for each build.
- **Date:** 22 Dec 2026

## IOS-29. The system's call screen says which line was called

- **Decision (owner):** a user with more than one line sees "Jordan Price (Sales)" on the iPhone's own call screen. A user with one line sees just the name or number.
- **The line's name** comes from `X-VP-Called`. The header is taken whole or not at all: an E.164 number or none, and a label of letters, digits and plain punctuation. Anything else changes nothing. The word "group" at the end goes, as in the app.
- **More than one line** is true once calls have come in on two, or once the app says so. The app counts the caller IDs the user may show, without "withheld", at each registration and when the list changes. That is the nearest thing the platform tells: someone with one line who may also show the main number counts as two, and sees the line's name. It's kept on the phone, because a push starts the app without Flutter, and forgotten at sign-out. If the count isn't known, calls on the first line show no line.
- **Long texts** are cut at 24 characters for the caller and 18 for the line, between words where possible, because iOS cuts the end off and the line is there.
- **A caller with no name:** the line can only be shown as part of a name, and iOS doesn't look a number up when it's given a name. So the engine looks in the phone's contacts itself, if the app may already read them. Otherwise it shows the number: "0491 570 006 (Sales)".
- **Date:** 22 Dec 2026

## IOS-30. An account replaced by one at the same address is not un-registered

- **Decision:** when the app registers again with the same user and domain, whatever the password, nothing is sent for the old registration. An account at another address un-registers first, with its own password, for up to 5 seconds.
- **Reason:** both share one contact, so the new REGISTER takes the old one's place. liblinphone un-registers a removed account by itself, and when the old REGISTER is still waiting for its answer, it does so after that answer. The un-REGISTER can then arrive after the new REGISTER and remove it: the app shows "registered", and no call comes.
- **After a refused password** the earlier registration stays on the server until it runs out. An un-REGISTER can't remove it, because the platform would want a password it accepts. The API drops the device's contacts itself each time it makes a new password.
- **Date:** 22 Dec 2026

## IOS-31. One SRTP suite: AES_CM_128_HMAC_SHA1_80

- **Decision:** the engine offers and accepts only this suite.
- **Reason:** it is the one every SRTP implementation must have ([RFC 3711, section 5](https://www.rfc-editor.org/rfc/rfc3711#section-5)), and the one the bench runs. Nothing in this repository says which others the platform's edge takes. liblinphone's own list also has AES-256 and two GCM suites, a GCM one first.
- **Not the cause of the RTCP errors.** The bench allows only AES-CM, so a call on it can't have used GCM. liblinphone sends a plain STUN packet to the RTCP port when a stream starts, and one more every half second until RTCP comes back (`check_stun_sending` in `msrtp.c`). FreeSWITCH would try to decrypt those as RTCP. They carry no sound and no keys, and they open the way through a NAT, so they stay. This is from reading the source; a capture would prove it.
- **Differs from Android:** Android uses liblinphone's list.
- **Date:** 22 Dec 2026

## IOS-32. liblinphone never answers a call by itself

- **Decision:** `[sip] auto_answer_replacing_calls` is 0. An INVITE that replaces a live call rings like any other. When the user answers it, liblinphone ends the call it replaces.
- **Reason:** left on, liblinphone answers without the user, without CallKit and with its own call settings.
- **Attended transfers don't need it.** The app sends REFER with Replaces to the platform, and the platform joins the two calls itself. An app should see at most a re-INVITE.
- **Date:** 22 Dec 2026

## IOS-33. Merged calls go on hold together

- **Decision:** holding or resuming either call of a merge holds or resumes both. The phone leaves the conference and comes back to it. No SIP hold is sent, so the two others still hear each other, and there is no hold music.
- **Reason:** liblinphone refuses to pause a call in a conference, so CallKit's hold for a mobile call failed.
- **Also:** liblinphone leaves the conference by itself when a third call is answered. The app and CallKit are told then too.
- **Date:** 22 Dec 2026

## IOS-34. The INVITE says which push it belongs to

- **Decision:** an INVITE joins the waiting call whose push it names in `X-VP-Push-Id`. An id that no waiting call has makes a new call. No header means unknown, not "no push": the INVITE then joins the oldest call still waiting.
- **A decline before the INVITE** counts for that push only. If another push has come since, an INVITE with no header isn't declined. At worst the declined call rings once more.
- **Reason:** matched by order alone, declining one call could decline the next caller's.
- **The platform** sends the header only to the device it woke.
- **Date:** 22 Dec 2026

## IOS-35. A push older than 60 seconds doesn't ring

- **Decision:** it's reported to CallKit and ended at once (IOS-8). The engine still registers, so a call that is there after all rings from its INVITE.
- **Reason:** the edge holds an INVITE for 8 seconds, so a push that old has no call behind it. The rest of the minute allows for the phone's clock.
- **A wrong clock:** a call that comes with an old push shows how far ahead the phone's clock is. That is kept, and later pushes are judged by it. With no `sentAt`, or one from the future, the push rings.
- **Date:** 22 Dec 2026

## IOS-36. A call with no INVITE ends 2 seconds after registering

- **Decision:** the call shown for a push ends when no INVITE has come 2 seconds after the phone registered, or 10 seconds after the push, whichever is first.
- **Reason:** the edge sends a held INVITE as soon as the phone registers. None by then means the caller has gone.
- **If the edge was only slow,** the INVITE still rings, as a new call.
- **Date:** 22 Dec 2026

## IOS-37. A push with nothing new to show uses the UUID of the call on the screen

- **Decision:** a repeat, and any other push with no call of its own, is reported with the UUID of a call CallKit already has. CallKit refuses it, and the user sees nothing. With no call on the screen it's reported as a new one and ended at once.
- **Reason:** iOS wants every push reported (IOS-8), and a second call would flash over the first. Advice from Apple's forum: [thread 817976](https://developer.apple.com/forums/thread/817976).
- **Date:** 22 Dec 2026

## IOS-38. A silent call answered in the app becomes a call the user started

- **Decision:** when iOS has refused to show a call (IOS-26) and the user answers it in our own screen, CallKit is asked to start it as an outgoing call. If CallKit refuses that too, the call ends.
- **Reason:** without CallKit the call has no sound, and a Focus doesn't stop calls the user makes.
- **Date:** 22 Dec 2026

## IOS-39. When the two screens disagree about mute, the microphone is off

- **Decision:** a tap on the system's screen looks the same as CallKit's echo of our own request. While both are under way a mute is believed and an unmute isn't. The last one CallKit performs settles it. Hold is settled by the last one too.
- **If CallKit refuses an unmute,** the microphone goes off again, because the screen still shows muted.
- **A new Core** is muted before it gets the sound, if the call was muted.
- **Reason:** a user who sees "muted" must never be heard.
- **Date:** 22 Dec 2026

## IOS-40. CallKit is told when a merge comes off hold

- **Decision:** only the resume that is part of joining two calls is left out, for up to 5 seconds, because the merge itself tells CallKit. After that, merged calls that are held and resumed (IOS-33) are resumed in CallKit like any other.
- **Reason:** CallKit answers a plain resume by holding the other call, so the first one must not be sent. Leaving out the later ones left CallKit showing a hold that was over.
- **Date:** 22 Dec 2026

## IOS-41. A private caller's line is shown

- **Decision:** with more than one line, a hidden number shows as "Private" with the line called (IOS-29). Nothing else about the caller is shown.
- **Date:** 22 Dec 2026

## IOS-42. An emergency number from iOS's own screens drops a call still waiting

- **Decision:** a call asked for from another of iOS's screens can wait up to 10 seconds for the account. If an emergency number is asked for there meanwhile, the waiting call is dropped before the number goes to the phone's dialler.
- **Reason:** no call of ours may start while the user is on that one.

## IOS-43. Hold, Resume, Transfer and Merge wait their turn

- **Decision:**
  - A call shows as on hold from the tap on Hold until its sound runs again. The microphone is off for that whole time, also while the far end hasn't answered yet.
  - What the user taps next waits until liblinphone can take it, for up to 10 seconds. The last of Hold and Resume counts.
  - If the far end refuses a hold, the call goes back to connected, the microphone comes back on and the engine asks for the sound again. If it refuses a resume or doesn't answer one, the call stays on hold. The app gets `onCommandFailed` for each.
  - A hold with no answer stays a hold: nothing is sent, whether the far end knows it or not. It is only logged.
- **Reason:** liblinphone sends one offer at a time. Asked to resume during a hold it answers "no", queues the request and resumes later (`MediaSession::resume`). The user saw "Resume failed" and was then heard. A refused REFER is queued the same way (`CallSession::transfer`), so a transfer could go out after "Transfer failed". The engine now asks only when liblinphone can say yes.
- **CallKit** gets its answer at once. It hears what was asked for, so that a mobile call can take a hold back before a resume is through.
- **Date:** 22 Dec 2026

## IOS-44. A merge adds its calls one at a time

- **Decision:** `Conference.addParticipant` for each call, never `addParticipants`.
- **Reason:** `linphone_conference_add_participants` returns C++'s true as a 1, and liblinphone's Swift takes anything but 0 for an error. The merge was made and reported as failed. The shipped 5.5.49 library does this too, not only its source.
- **Date:** 22 Dec 2026

## IOS-45. An app that must be updated takes no new calls

- **Decision:** while the last calls finish, the engine refuses every new one. A call from here fails with a reason, after the emergency check. A call from outside gets 486 and never rings. If iOS was sent a push for it, CallKit is still told, and that call ends at once. `register` turns this off.
- **Reason:** Dart alone hears of a call only once it shows, and never of one started from a contact's card or a car.
- **Android** has no such call yet. There, Dart goes on declining a new call when it hears of it.
- **Date:** 22 Dec 2026

## IOS-46. A call with no INVITE ends 4 seconds after registering

- **Decision:** the call shown for a push ends when no INVITE has come 4 seconds after the phone registered. It ends as ended by the caller. The limit of 10 seconds after the push stays, for a phone that can't register.
- **Reason:** the edge waits up to 1 second for the push's id, and the gateway up to 2, before they give up. Two seconds could have ended a call that was still on its way.
- **If they were slower still,** the INVITE rings as a new call.
- **Not for a call somebody has answered** (changed 30 Dec 2026). They hold the phone to their ear and wait, so it has 13 seconds from the push (`answeredInviteTimeout`), whether they answered before the phone registered or after. The edge's 8 seconds, its 1 for the push's id and the gateway's 2 can come to more than 10. An INVITE in that time is answered at once. With none the call ends as failed. A cancel push still ends it at once, and nothing changes for a call that nobody has answered.
- **What was wrong:** an INVITE 5 seconds after registering found the call gone, and rang as a new one. The person had answered, and nobody was there.
- **The voicemail player and the greeting recorder** keep off the audio session for 13 seconds after a push, or until the call has been (IOS-67). They aren't told of an answer, so it's 13 for every call. On the iPhone only.
- **CallKit waits longer than that for an answer:** about 60 seconds, by [an Apple engineer on the forum](https://developer.apple.com/forums/thread/761019). We haven't measured it. If it does give up first, the call ends as failed and the action isn't completed any more.
- **Replaces:** IOS-36.
- **Date:** 22 Dec 2026

## IOS-47. A cancelled call can be cleared by a push

- **Decision:** `call_cancelled` may come as a VoIP push, with the `pushId` of the call it cancels. The app is ready for it; the platform's half comes later.
  - **Waiting or ringing:** the push is reported with that call's UUID, and the call ends once, as ended by the caller. If the INVITE is here, this phone declines it (486). Other devices aren't touched.
  - **Answered:** a push never ends it.
  - **Signed out:** the same. The call may still be on the screen.
  - **Not known, or over already:** reported, and ended at once. The `pushId` is remembered for 60 seconds, so a call push that comes late doesn't ring. The memory holds 64, and goes if iOS ends the app.
- **An INVITE that comes after the cancel push still rings.** An INVITE that is really here means that the caller may be too. If they have gone, SIP's CANCEL follows on the same connection. Not ringing could lose a real call; ringing costs a moment. The same cancel push again doesn't end that call.
- **An INVITE with no `X-VP-Push-Id` is never ended by a push,** once it is here. It was matched by order (IOS-34), so it may be another call, with its caller still there. The random-order test found that case. SIP's CANCEL ends it.
- **Reason:** when the caller hangs up before the INVITE reaches the phone, SIP has nothing to cancel, and the iPhone went on ringing.
- **Against Apple's advice:** Apple says not to send further pushes to cancel or update a call ([Responding to VoIP notifications](https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit)). Each one costs a report, so the push proof has to pass before the platform sends them (`tool/ios/push_proof.py`, handset test C16).
- **If Apple doesn't count the refused report:** `CallCoordinator.repeatReport` is the one switch. `freshWhileRinging` reports a new UUID and ends it at once, and the user may see a second call for a moment.
- **Changes:** IOS-8, where a second push was never sent for a call.
- **Date:** 22 Dec 2026

## IOS-48. Known limit: a blocked caller can still ring

- **What happens:** someone blocked in the iPhone's own settings still rings when the call comes by push. The push has no number (APP5), so iOS takes the call. The INVITE then only fills in who it is.
- **What Apple documents:** iOS checks the caller when a call is [reported](https://developer.apple.com/documentation/callkit/cxprovider/reportnewincomingcall(with:update:completion:)), and may refuse it if "the caller handle is blocked". The page for an [update](https://developer.apple.com/documentation/callkit/cxprovider/reportcall(with:updated:)) says nothing of a check. Handset test C2, step 5, shows what a real phone does.
- **Decision:** no workaround. Reporting the call a second time to have it checked would show two calls for everyone else, and a number in the push isn't wanted, for privacy.
- **Best option, if it's wanted:** block callers on the platform, so no push is sent. That covers the user's other devices as well.

## IOS-49. Which answers drop a kept sign-out

- **Decision:** `POST /auth/sign-out` has settled a record in two cases only:
  - 204.
  - A 4xx whose body is the API's own error: JSON with a `message` and an `error` written as the API writes its codes (`refresh_invalid`, `validation`).
- Everything else keeps the record for the next connection: no answer, a 5xx, a body that isn't the API's (a proxy, a hotel's login page, a web server's "Not Found"), `rate_limited`, and any 404, 408, 426 or 429. Those four are about the address, the time, the app's version or the number of requests, never about the record.
- **Age:** a record is sent whatever its age by the phone's clock, which may be wrong. The platform refuses one older than 30 days itself, with 401 `refresh_invalid`.
- **Reason:** a dropped record leaves a phone signed in on the platform, still counted as one of the 5 devices, and nobody is told.
- **The contract** (`contracts/app-api.openapi.yaml`) says the same.
- **Android:** the same code, so the same rule.
- **Date:** 22 Dec 2026

## IOS-50. How a sign-out clears the phone

- **Decision:** the session and the device key go first, the settings after them. While that runs, the settings hold a mark with the device id. The next start finishes the sign-out if it finds that mark, or a kept sign-out with the same device id and refresh token as the stored session.
- A store that fails, or doesn't answer within 5 seconds, never stops a sign-out: the app ends signed out and the platform is told. What wouldn't go is tried again after 1 second, 10 seconds and a minute, before a new sign-in, and at the next start.
- **Reason:** the settings went first, so an app ended in between opened signed in, with the unlock switch off.
- **The token is compared too**, because the platform may give a phone its old device id back at a new sign-in.
- **Android:** the same code, so the same behaviour.
- **Date:** 22 Dec 2026

## IOS-51. What the unlock screen leaves open

- **Decision:** the incoming and in-call screens are never covered. Transfer is, since IOS-66. Everything else is, as soon as the route changes: also the keypad that Add call opens, and the tab a finished call goes back to. With a call up, the unlock screen has "Back to call", which names nobody.
- While it is covered, the app takes no touch, key or focus, and a screen reader finds nothing in it. Android's Back leaves the app.
- **Date:** 22 Dec 2026

## IOS-52. CallKit accepts a call before anything is sent

- **Decision:** the engine checks an outgoing call, the emergency rule first, and asks CallKit to start it. The INVITE goes out only when CallKit performs the start, and everything is checked again at that moment. The call shows as dialling meanwhile.
- **When iOS refuses,** or doesn't answer within 5 seconds, nothing is sent. The user reads "The call didn't start. Try again.", keeps the number typed in, and gets back the call that was put on hold for it. A lost registration says "Not connected yet. Try again in a moment.", now also for a call that waited for it (IOS-17).
- **Hung up while it waits:** nothing is sent, and there is no message.
- **One at a time:** a second tap while a call is starting is refused, so two quick taps are one call.
- **Calls from Siri, a car or a contact's card** go the same way. If iOS refuses one, the app says so.
- **Reason:** the INVITE used to go first. When iOS refused the call, for example during a mobile call it can't hold, the far end's phone rang for a moment.
- **How the app hears:** `call()` in Dart asks `whenSent` on the iPhone's own channel, and finishes when the INVITE is out. `call()` in the Pigeon API can't wait, and Android shares it.
- **Without CallKit** (tests) the INVITE goes out at once, as before.
- **Date:** 22 Dec 2026

## IOS-53. Two callers with one number both ring

- **Decision:** `[sip] reject_duplicated_calls` is 0. liblinphone's default refuses a second call from an address it already has a call with, with 486, and tells nobody.
- **Reason:** a company shows one number for all its staff, and withheld callers all look the same. The second caller heard busy and the user saw nothing. Found by the hands-free test on an iPhone.

## IOS-54. Answering a call ends one of ours that nobody has answered

- **Decision:** if a call of ours is still ringing out, or waiting to go out, when the user answers another, ours ends and the other is answered. It's the same from the app and from iOS's screen, whichever button iOS shows.
- **Reason:** liblinphone can't hold a call that rings out, so it refused the answer, and the caller was declined (486). "End & Accept" on iOS's screen means this too.
- **While another call is still being held or resumed,** the answer waits for that, for up to 10 seconds.
- **A second call of ours** is refused at once while the first rings out. It could never go out, and iOS had already put the first one on hold for it.
- **Date:** 22 Dec 2026

## IOS-55. The last tap decides, and a hold wins when in doubt

- **The rule:** the user is never heard while either screen says on hold, muted or ended.
- **Hold after Merge:** a merge that still waits is dropped, and the app says "Couldn't merge the calls. Try again." Hold while the merge is coming together holds it.
- **A merge on hold stays on hold** when one of the two leaves, whatever the far end does.
- **Hold from iOS while our call rings out** (for a mobile call the user answers) is kept. The microphone is off, and the call goes on hold when it's answered.
- **A late echo from CallKit** can hold a call but never resume one.
- **An emergency number** also drops a transfer or a merge that waits, and a resume that isn't out yet is a hold again (adds to IOS-42).
- **A merge that fails** is taken back on iOS's screen, by asking CallKit to ungroup the calls.
- **Mute** ends only when neither the engine nor CallKit's side has a call left.
- **Date:** 22 Dec 2026

## IOS-56. An emergency number drops an answer that waits

- **Decision:** when the phone's dialler opens for an emergency number, an answer that hasn't gone through yet is dropped, and that call ends in CallKit. It covers an answer that waits for another call to settle, and one given on iOS's screen before the INVITE is here. A call that only rings goes on ringing, and calls that are up are left alone.
- **The caller** gets 486, now or when the INVITE comes, so the user's other phones go on ringing. An answer that fails late gets 486 too. It used to be 603, which stops them all.
- **Reason:** either answer could connect up to 10 seconds later. It is dropped so nothing of ours competes with the phone's own call.
- **The dialler never waits for this.** Which numbers count is unchanged. This adds to IOS-42 and IOS-55.
- **Date:** 23 Dec 2026

## IOS-57. iOS isn't told that merged calls can be split

- **Decision:** `supportsUngrouping` stays false.
- **What Apple says:** it [indicates whether the call can be ungrouped](https://developer.apple.com/documentation/callkit/cxcallupdate/supportsungrouping), and [CXSetGroupCallAction](https://developer.apple.com/documentation/callkit/cxsetgroupcallaction) covers grouping and ungrouping. Apple doesn't say what iOS then shows, or whether false also stops an app's own ungrouping.
- **Reason:** true tells iOS, and so the user, that a merged call can be split. The engine can't do that, so a button for it on iOS's screen would fail.
- **What is left:** after a merge that fails we still ask iOS to ungroup the calls. If iOS refuses, its screen shows them as merged until one ends. Sound, hold and mute are right all the same, and the app shows two calls. Handset test M7 shows which it is.
- **Date:** 23 Dec 2026

## IOS-58. The first sound of a second call may take 0.8 s

- **Measured on the iPhone** with "Hold & Accept", three times: 0.48, 0.58 and 0.61 s from the answer to the first packet at the bench. A first call that we answer takes about 0.4 s. One that we make takes 0.2 to 0.3 s, as iOS has usually opened the audio session by the time the far end answers.
- **Where it goes,** from the app's call log, in ms after `connected`. "About" is because packets are counted every 50 ms.

| Step | First call answered (9 calls) | Second call (3 calls) | Whose |
|---|---|---|---|
| liblinphone starts the stream, then we fulfil the answer | 14 to 127 | 143 to 185 | liblinphone |
| iOS takes the audio session away from the held call (`audio session not active`) | none | 6 to 15 | iOS |
| iOS opens it again (`audio session active`) | 142 to 210 | 165 to 242 | iOS |
| The sound unit and microphone start, first packet | about 170 to 235 | about 190 to 200 | liblinphone |
| **Together** | **about 390 to 490** | **about 515 to 630** | |

- **Why the second is slower:** when it is answered, iOS hasn't told us yet that the held call's session is closing. liblinphone thinks it is still open and starts the sound unit at once, on the main thread. iOS then closes the session, and the unit is made and started a second time (`AudioUnit was marked as zombified`).
- **What doesn't cost anything:** muting the held call is a gain of 0, not a restart (`disable_record_on_mute` is off). The answer doesn't wait for the far end to accept the hold.
- **Also seen:** 0.58 to 0.62 s from the first call's `pausing` to the second's `connected`. The caller hears it as ringing, so the bench doesn't count it. We think most of it is liblinphone turning the session off and on (`configure_audio_session` in msiounit.mm). The log now times that step.
- **Decision:** at first the code stayed as it was, as neither way to make it faster was safe without an iPhone to try it on. Both have been tried since, and **IOS-70 settles it**: liblinphone is told early that the session is closed. The table above is from before that.
- **The limit:** 0.8 s for the first sound of a call that is answered while another is up. 0.6 s would pass or fail by chance. 0.5 s stays for every other call and for every gap. The bench still has one limit, 0.5 s.
- **A call that we make can miss 0.5 s** when the far end answers within about 0.1 s, as the bench's 720 does: iOS may still be opening the session. A call that rings first gives it time.
- **Date:** 23 Dec 2026

## IOS-59. With no push on the platform the phone registers without it, and asks again every 15 minutes

- **Decision:** a 555 to a REGISTER with `pn-` parameters means the platform can't send pushes now. The app registers again without them at once.
- **When it tries with push again:**
  - when the connection opens (the app comes back to the front, a background renewal, a push), with a new token and with new credentials, if the last 555 is at least 10 minutes old
  - every 15 minutes while the app stays open, but never during a call
  - at each start of the app
- **Reason for the 15 minutes:** the contract says "at the next registration". The refresh of a 30-day contact could be weeks away. In an open app liblinphone also refreshes the contact without push as it is, and would never ask. Each try costs two small messages. The background task asks as often, since a closed app can't ring until push works.
- **What the user sees:** nothing. Calls work while the app is open. The app isn't told of a 555 that is dealt with, and doesn't show that it's connecting for each try. It never counts as a refused password.
- **A 555 without `pn-` parameters** is a failure that may pass, like a server's fault (IOS-62). There is no loop.
- **Together with a refused account (IOS-62):** a 555 is never a refusal, and it uses up none of the tries there. Once the account is refused, the 15 minute timer stops: only new credentials, or a push or background task after the rest, register again.
- **Left alone,** liblinphone 5.5.49 sends the same REGISTER again about once a minute (`refresher.c` in belle-sip), so the phone would have no calls at all.
- **Code:** `EnginePushContact`, with tests against a made-up edge. No real edge has answered 555 to it yet.
- **Date:** 23 Dec 2026

## IOS-60. The registration lasts 30 days with push, and 10 minutes without

- **Decision:** the app asks for the API's `expiresSeconds`, up to 30 days, when the contact has `pn-` parameters. Without them it asks for 10 minutes at most, whatever the API says.
- **Reason:** without push the edge can't reach a closed app. A contact kept for days would only point at a connection that is gone. An open app renews it in time.
- **liblinphone refreshes at 80 per cent of the expiry, not its own 90.** belle-sip counts the wait in milliseconds in a C int. For 30 days 90 per cent is too big, and it would then never refresh.
- **Tokens:** one that isn't 64 to 200 hex characters is treated as no token, since the API refuses it. One the API refuses all the same (400) is sent once per sign-in and start of the app, and a new token goes at once.
- **Changes:** the 7 day limit in IOS-14.
- **Date:** 23 Dec 2026

## IOS-61. Only a `signed_out` that names this phone signs it out

- **Decision:** the phone forgets its account at once only when the push's `deviceId` is its own. For a push with no `deviceId`, or while the keychain can't be read, the app asks the server instead.
- **Reason:** the contract says `deviceId` is always there. The platform sends the push only after this device's registration and VoIP token are gone, so a phone that waits for the server can't ring meanwhile.
- **Changes:** before, a push without `deviceId` signed the phone out.

## IOS-62. A failed registration is tried again soon, and a refused one is not

- **Behind this:** a phone must not go on sending a refused password.
- **A failure that may pass** (no connection, a bad certificate, no answer, a server's fault): with a call up, or the app in front, the engine registers again after 1 second, 3 times at most for each change of network. Not on a new connection: a call may be on this one. The same with a call up while a push for a second one waits for its INVITE, 3 times for that push. The background keeps its own rules (a push, a renewal).
  - **Reason:** after a change of network the sound may come back only with a registration. Left alone, liblinphone tries at once when a connection breaks, and then waits 45 to 75 seconds (`refresher.c` in belle-sip). It ends a call after 30 seconds with no sound.
- **A refusal** (401, 403, 404 and the other codes that say no to the account): the engine stops liblinphone's own tries and closes the connection, so a change of network registers nothing either. With a call up, the connection stays until the call ends, and the account is switched off in liblinphone (`registerEnabled`) when the network next goes, so a change of network sends nothing for it.
  - **Reason:** liblinphone sends a refused password again about once a minute, twice each time, for as long as the app runs.
    - **Not before the network goes:** liblinphone un-REGISTERs an account that has failed when it's switched off, with the refused password (`Account::unregister` in account.cpp). Once the network is down its state is None, and nothing is sent.
  - **What tries again:** new credentials from the app, at once. A push or the background task, 10 minutes after the refusal.
  - **After iOS has ended the app too:** the time of the refusal is kept with the account in the keychain. New credentials, a success or a sign-out clear it.
  - **A push that comes meanwhile** is reported to CallKit, and its call ends at once as failed. So does the call of the push that met the refusal. Before, it rang on for up to 10 seconds with nobody there.
  - **A refusal later than now,** or one that can't be read, doesn't count, in the app or the engine: the phone's clock may have been set back.
- **New credentials:** the app fetches them by itself 5 seconds after a refusal, or when it's opened. If those are refused too it waits (`sip_retry.dart`).
  - **What counts (after the review):** also a refusal the engine met by itself on a push, and on an iPhone those from before the app was closed and opened again (`vp.sipRefusals` in the settings). Before, each start of the app allowed two more.
  - **Signing out and in again** gets one try at once, and no second until the earlier ones are 10 minutes old.
  - **Not with a call up:** the timer waits until the call has ended, and so does opening the app again. So does the first start of the app during a call that a push brought: the call uses the account that is kept, and new credentials would replace it. An account the engine gets through by itself after all, on a push, is kept, and the app asks for no new one.
- **Credentials that can't be fetched:** the app tries again by itself, in front only, after about 10 seconds, 30 seconds, 1 minute, and then every 2 minutes. After 5 seconds it says "Not connected".
- **Date:** 23 Dec 2026

## IOS-63. Known limit: after a change of network, a call can ring 16 seconds after its caller has gone

- **What happens:** the phone changes network while a call rings. The caller's CANCEL goes to the old connection and never comes. belle-sip gives the call up 16 seconds after the connection is lost (32 times SIP's timer T1, `transaction.c`).
- **Decision:** the engine doesn't end it sooner.
- **Reason:** nothing on the phone tells a caller who has gone from one who waits. The answer is still sent in those 16 seconds, on a new connection to the edge, so by the source a real call can still be answered. Ending it sooner would lose that call.
- **If the user answers and the caller has gone,** liblinphone ends the call when no ACK has come for 32 seconds. Handset test C17, step 7, shows what a phone does.
- **What would help is on the platform:** a `call_cancelled` push for a phone it woke (IOS-47) ends the ringing at once, on any network. For a phone with the app open, the edge could send the INVITE again when the phone registers from its new address.
- **Date:** 23 Dec 2026

## IOS-64. Two calls that ring together: one answered, the other shows at once

- **What happened:** on 23 December two calls reached the iPhone 9 ms apart. One was answered, and the app opened its call screen. The other rang on for 16 seconds with no Answer button in the app. iOS's own call screen still offered one, as a picture from the bench shows, so an iPhone user could answer. The app's own screen could not.
- **Decision:** while another call rings, the app shows that one, as it does for a second call during a call. The answered call's screen comes back once the other is answered, declined or gone. A call that ends also makes way for one that rings before one that is up.
- **Touches count half a second later** on an incoming screen that shows while another call is up. Its Answer takes the place of the one just pressed, and a double tap must not answer the next caller too.
- **The same half second when a call has just ended and another takes its place,** on the incoming screen and on Hang up. Found in review: a double tap on Decline refused both callers, and one on To voicemail hung up the call that was up, as Hang up came to the same spot. The in-call keypad and its digits no longer stay for the next call either.
- **Shared with Android:** `call_flow.dart`, `routes.dart`, `incoming_screen.dart`, `in_call_screen.dart` and `call_widgets.dart`.
- **Date:** 23 Dec 2026

## IOS-65. Update opens Apple's page for the app, else TestFlight, else says what to do

- **What was wrong:** with no address from the platform, "Update now" opened the App Store's front page. The app isn't there, so a TestFlight user could neither update nor call.
- **Decision:** in this order, on the update screen and on the banner:
  1. The `storeUrl` from `GET /config`, if it's an https page on `apps.apple.com` or `testflight.apple.com`. A front page, or any other address, counts as none.
  2. In a build that came from TestFlight, the TestFlight app.
  3. Otherwise words: open the app you got VoicePlatform from and update it there, or ask your administrator.
- **How a TestFlight build is known:** its receipt file is named `sandboxReceipt`, and it has no provisioning profile. Only the names are read, so there's no network and no Apple sign-in. If Apple changes this, the answer is no, and the words show.
- **Not used:** MarketplaceKit's `AppDistributor.current`. It needs iOS 17.4, and [a developer reported that it never answered](https://developer.apple.com/forums/thread/786511). Apple marks the receipt address as deprecated from iOS 18, so look at this again when the minimum version rises.
- **Not proven yet:** `itms-beta://`, the link that opens TestFlight, is widely used, but we found no page of Apple's about it. Try it on the first TestFlight build.
- **Still wanted from the platform:** the real address in the `ios` row of `/config`.
- **Android is unchanged.**
- **Date:** 23 Dec 2026

## IOS-66. The unlock screen covers Transfer too

- **What was wrong:** during a call, someone holding a locked phone could open Transfer. It lists the colleagues and has a field that takes any number.
- **Decision:** with the unlock switch on, the app's unlock screen covers Transfer until the user unlocks. The incoming and in-call screens stay open (IOS-51).
- **The call is never lost to it:**
  - After the unlock, Transfer is there as it was, with what was typed. The caller is still on hold.
  - "Back to call" goes to the call that was being transferred, also with two calls up, and takes its caller off hold. A sheet open over Transfer closes with it.
  - A caller who hangs up meanwhile leaves the unlock screen, with no way back to a call.
- **Transfer is a pushed page,** and go_router leaves those out of its address. The lock asks for the top page instead (`topLocation`). Without that, Transfer passes for the call screen under it and stays open.
- **Android:** the same code, so the same rule.
- **Date:** 23 Dec 2026

## IOS-67. A greeting's recording stops when a call shows, not when the engine has it

- **What changed:** since `record_darwin` 2.0.0 (with `v1.0.9`) a recording to a file runs on AVAudioEngine. While it records, the plugin starts that engine again by itself when the audio session's route or format changes. The older one never did.
- **Once stopped it can't,** by its source: stopping drops the recording first, takes its observers away and closes the engine, and every later event finds no recording. A recording that an interruption has paused stays paused too, because we use its `pause` mode.
- **What could go wrong:** the app stopped the recording when the engine told it of the call. After a push the user can answer before the INVITE comes. The INVITE, the answer and the call's audio set-up then come in one go, and the recorder could start again on the call's session before the app had heard.
- **Decision:** the app is told as soon as a push puts a call on the screen (`onCallComing` on `voiceplatform/push`). The recording stops then, and none starts until that call has been, or 13 seconds have passed without it (10 until 30 Dec 2026, IOS-46).
- **If the call never comes,** the sheet says that a call stopped the recording, and offers to record again.
- **The voicemail player follows the same rule.** It pauses then, and doesn't play until that call has been, or for 13 seconds. It would set the audio session for itself, under a call that has been answered already.
- **Still to do on an iPhone:** record a greeting, call it with the app woken by a push, answer at once, and check the sound both ways.
- **Date:** 23 Dec 2026

## IOS-68. A sign-out tells the platform once the un-REGISTER has its answer

- **What was wrong:** the un-REGISTER and the sign-out request left the phone side by side. The platform challenges every REGISTER once. The request had revoked the SIP password before the second try came, so that try was refused. The user noticed nothing, as the API removes the contact itself.
- **Decision:** the request waits for the un-REGISTER's final answer, for 2 seconds at most (`SignOutOrder`).
- **Why 2 seconds:** the answer takes two round trips. A new sign-in waits up to 3 seconds for an old sign-out, which leaves the request one.
- **What doesn't wait:** the screen, and the clearing of the phone. The signed record is kept before either, so a sign-out that the app's end cuts short goes at the next start, as before.
- **Nothing sent for a sign-out overtakes it:** not a return to the front, nor a refresh that comes back while the phone is being cleared.
- **With no registration there's no wait.** With no network the record stays, and goes later.
- **Not covered:** a phone that finds out from the server that it was signed out. Its password has gone already, so its un-REGISTER is refused whatever the order.
- **Shared with Android:** `auth.dart`, `pending_sign_out.dart` and `engine_provider.dart`.

## IOS-69. Failed requests to the platform are in the iPhone's call log

- **What was wrong:** when a list stayed empty, the log couldn't say whether the request failed, was refused, or had an answer the app couldn't read.
- **Decision:** the app writes a line for each, beside the engine's own (`lib/net/api_log.dart`). It has the method, the path without ids, the status or the kind of failure, the platform's error code and the time it took. For an answer that can't be read it has the field and the types.
- **Never in it:** a value, a message, an address, a header, a token, or anything typed at sign-in. Only fixed words, known paths and codes that look like codes are written, so nothing depends on the scrubber.
- **Not in crash reports.** Nothing is printed, and Sentry isn't told.
- **Failed sign-ins are kept too.** After a sign-out the log is shut until the next account registers. Up to 20 of these lines wait in memory and go into the next user's log. They are lost if the app closes first.
- **Sending needs a sign-in and a call.** The upload carries the user's token, and the log that goes is the last call's. Someone who can't sign in can't send it, so ask for the time and the words on the screen.
- **On Me,** the row on iPhone says "The last call and failed requests, no passwords". Android's words are unchanged, as its log doesn't have these lines.
- **Shared with Android:** `tool/gen_api.dart` and the clients it writes take an optional error logger. Android passes none.
- **Date:** 23 Dec 2026

## IOS-70. A second call answered with "Hold & Accept": liblinphone hears early that the audio session closes

- **Decision:** when the user answers on iOS's screen and that same tap has put another call on hold, liblinphone is told that the audio session is closed just before it answers. It then makes its sound unit and doesn't start it. iOS closes the session and opens it again, and the unit starts, once. This closes what IOS-58 left open.
- **Measured on the iPhone,** two runs on 23 December 2026, 10 answers for each way in each run. From the answer to the first packet at the bench, the middle of the ten:

| | Run 1 | Run 2 | Slowest | Unit made twice | Fell back |
|---|---|---|---|---|---|
| As it was | 0.55 s | 0.54 s | 0.74 s | 11 and 11 | |
| **A: told early** | **0.35 s** | **0.36 s** | **0.44 s** | **0** | **0 of 20** |
| B: iOS's answer fulfilled first, then liblinphone answers | 0.30 s | 0.24 s | 0.44 s | 1 and 0 | 1 of 20 |
| Both | 0.33 s | 0.35 s | 0.41 s | 0 | 0 of 20 |

- **Why A:** by the rule written down before the runs, the first gave A and the second B. B was faster, but fell back once in 20. A never did, and both together were no better. A also keeps the order in which an answer that liblinphone refuses can still be failed on iOS's screen.
- **The danger in A:** liblinphone hears something that isn't so yet. When iOS then does close the session, liblinphone ignores it as old news, and doesn't mark the unit as one to replace. Its source says such a unit "is unlikely to work". In a quick change it does. So everything else goes back to the old way (`EngineEarlyClose`):
  - **iOS doesn't close the session within 0.3 s:** liblinphone hears that it's open, and starts the unit.
  - **iOS opens it a second or more after the early word** (a mobile call, a call that has ended meanwhile): the unit is made again at once. Only the quick change has been measured.
  - **No sound has gone out 0.6 s after iOS opened it:** the unit is made again. It looks until sound has gone out, also when a hold or an offer comes in between. liblinphone's own check takes 3 to 6 s.
  - **In an interruption** (an alarm, a mobile call coming in) no unit is started or made again until it is over: a unit that fails to start is never tried again.
- **Only for that tap.** As before: a first call, an answer in our own app, a call held earlier, merged calls, a third call, and an answer during a mobile call.
- **Stricter than what was tried:** the trial looked for sound once, and trusted a unit after a late opening. No iPhone has run these additions. In the 20 measured answers none of them would have done anything.
- **What nothing here can see:** an earpiece that stays silent while packets go out. A person has to listen (handset test M8).
- **Listened to on an iPhone, 23 Dec 2026:** a person answered every call of M8 with Hold & Accept, on the earpiece and the speaker, and with mute. No delay, and good sound. Still to be tried by a person: Bluetooth, a headset connected during the change, and a mobile call in the same second.
- **Found by reading and tests only:** Bluetooth, a mobile call in the middle of the change, and an interruption.
- **The limit** stays 0.8 s. `tool/ios/handset_ui.sh timing` measures ten answers and fails above it.
- **Date:** 23 Dec 2026

## IOS-71. Nothing hidden or unfinished in a build App Review sees

- **Why:** Apple wants no hidden features ([2.5.19](https://developer.apple.com/app-store/review/guidelines/)) and no placeholders (2.1).
- **The test error in Me** (hold "Send call logs to support") is in an iPhone release build only with `VP_INTERNAL=true`. The release scripts set it for phone builds and internal TestFlight, and refuse it for an external build. A build made any other way goes without. Debug and profile builds keep it.
- **"Not shown yet"** in the wide call panel, which an open iPhone Duo shows, is left out on an iPhone: Calls this month, and the call quality now.
- **Picture messages** say "This app can't show pictures." The platform's own "(not shown yet)" is taken off in the list. A person's own text is never changed.
- **Android is unchanged** in all of these.
- **Date:** 23 Dec 2026

## IOS-72. On an iPad everything stays clear of iPadOS's own buttons

- **What was wrong:** iPadOS lays two round buttons of its own over the bottom right of every iPhone app, up to 69 points from the bottom. They took the taps on the middle of Me and part of Messages. By measurement, a conversation's Send was under them too.
- **Decision:** on an iPad the whole app has a bottom inset of at least 74 points (`lib/shell/ipad_corner.dart`). The tab bar, pages and sheets already keep clear of the bottom inset, so all of them follow.
- **An iPad is told by the model iOS gives** (`knownIpad`, IOS-10), never by the window. Every iPhone, an open folding one included, and Android have nothing added.
- **The three window dots at the top left** covered the back arrow of a conversation and of the pages under Me, and the start of titles. So the top inset is 36 points taller there, and at least 48. The dots' lower end was measured at 66 in the tall window and 44 in the smallest. Full screen may have no dots: then there is only some room too much.
- **Tests:** `test/ios/ipad_corner_test.dart`, with the buttons where they were measured on an iPad Pro 11 inch (iOS 27.3), and every screen of the layout tests under the dots. To be tapped once in the iPad simulator: the tests can't see iPadOS's buttons.
- **Date:** 24 Dec 2026

## IOS-73. A call nobody answers is missed after a minute, and never declined

- **Measured on an iPhone (iOS 26.5):** CallKit ends an incoming call that nobody answers by itself, 60.06 seconds after it was reported. It sends the same `CXEndCallAction` as a tap on Decline, with no reason. The app took it for one and sent 486, so the caller was treated as if the phone was busy.
- **Decision:** an End from 59.5 to 65 seconds after the report, for a call nobody has answered, sends nothing. On this phone the call is over at once, on iOS's screen and in the app, as a missed call: the app hears what it hears when a caller hangs up.
- **The window:** the time counts from the report, which for a push comes before the INVITE. Half a second early allows for a timer that isn't ours, and five late for a busy main queue. It ends there in case another iOS lets a call ring longer. A person's tap on Decline inside it rings out too, which does no harm.
- **liblinphone's call rings on unseen** until the CANCEL, or for 20 seconds. The app no longer counts it: it can't be answered, held, merged or hung up, and calls in and out, sign-out and the connection go on as if it wasn't there. Another INVITE of the same call gets no answer either, and a repeat of its push doesn't ring.
- **480 after those 20 seconds,** for a CANCEL that was lost with the connection. The edge waits 60 seconds from the INVITE, and that comes at most 13 seconds after the push, so by then nobody waits for this phone. A 480 ends one branch only: other phones ring on, and the caller hears of it only when every branch has failed. It also gets 480 at once when the engine has to stop, at a sign-out for example: liblinphone would end it with 603, which stops the user's other phones.
- **No beep for it in another call.** During a call liblinphone beeps for whatever else rings, and looks for that again each time some call stops ringing. It would find this one as the next call is answered. So the tone is turned off in this call's own params (`toneIndicationsEnabled`), which liblinphone reads each time. By reading its source, and not yet heard on a phone.
- **Not left on our own screen** to be answered there, as a call that a Focus keeps quiet is (IOS-38). iOS may suspend the app before the CANCEL comes, and then a call that is long over would stay on the screen.
- **Answered in the app just before, and still waiting for another call's sound** (10 seconds at most): declined, as before. CallKit has no call left to give it sound with.
- **No INVITE yet:** this takes one push after another. The waiting call is forgotten and nobody is declined, so an INVITE that still comes rings.
- **Date:** 30 Dec 2026

## IOS-74. While the phone's dialler has the line, a call of ours stays on hold until somebody resumes it

- **Decision:** for a call that was up when the dialler was opened, the app never asks iOS by itself to take it off hold or to answer it, whatever happened: a merge, a caller who left, or a far end that wouldn't take the hold. The app shows the call on hold, with Resume to tap. A tap on Resume, in the app or on iOS's screen, lets the app ask once.
- **For the rest of that call,** as nothing tells the app when the dialler is done.
- **On hold for the far end too, when it can be:** a call that came back by itself is held again. A far end that says no is asked once more. If it still says no, its call goes on without sound: it hears silence and not the hold music, our microphone is off, and nothing is heard here. So on hold is what the app shows. Resume starts the sound again.
- **Two merged calls** keep their sound as long as iOS has one of them live. Left alone, the last one is on hold. If iOS has both on hold, the merge is.
- **The same while iOS lists a call that isn't ours,** an ordinary mobile call for example: the app never asks by itself for any call of ours, also one that came later. What the person taps, and what iOS does itself, is as ever. So a call whose far end won't take the hold no longer comes back over the mobile call, and the last of two merged calls, left alone beside one, waits for a tap on Resume.
- **Two calls that are both on hold, and are merged beside a mobile call,** wait for a tap on Resume as well.
- **A merge that fails there** goes on showing on iOS's screen, as undoing it is a request too. The next Resume undoes it, and so does merging the two again.
- **iOS refuses a Resume:** the app shows the call on hold again, and the next tap asks once more. That is so for every call, with or without another one on the phone.
- **Not covered:** both calls are on hold, somebody taps Merge, and a far end refuses its hold only then. For up to 10 seconds, until the merge goes through or is given up, that call can show as connected. There is no sound either way, and iOS isn't asked for anything.
- **A call that begins within 30 minutes of the app opening the dialler** counts as one that was there then, as nothing tells the app when the dialler is done. Answering, calling, Hold and Resume are as ever, also for somebody who cancelled the dialler. What it costs them is one tap on Resume in the cases above.
- **Before this,** such a call could show as connected and be silent both ways.
- **Date:** 30 Dec 2026

## IOS-75. A call that is answered and not here yet has the app's call screen

- **Seen on an iPhone:** the user answers a pushed call on iOS's screen, and the platform hasn't sent it yet. That can take up to 13 seconds (IOS-46). On a locked phone iOS says "connecting", and "call failed" if it never comes. On an unlocked one iOS shows only a small green mark, and the app showed its keypad and never a word.
- **Decision:** the app's call screen opens at once. It says "Incoming call" and "Connecting", and only Hang up works. When the call comes the same screen goes on with its name and number. Approved by the owner.
- **No name before that:** a push never says who calls (APP5).
- **If it never comes,** the screen says "The call didn't connect" for 3 seconds. If the caller gives up it says "Call ended" for 1.5 seconds. Then the app is back where it was, or at the call that was up before.
- **A note follows when it never came:** "You answered a call, but it never reached this phone. Recents may show who it was.", with Open Recents and Close. Open Recents shows every call, fetched again: one that went on to voicemail isn't among the missed. "May", because the platform writes a call down only once it is over, and a caller can hide their number. No Call back: nobody knows the number.
- **When the note waits:** the app isn't in front, another call is up, or the emergency sheet is open. It shows once, over the tabs. A call that rings takes it away, as that may be the very call, late. It is kept in memory only, and goes with a sign-out or when iOS ends the app.
- **It is no call of the engine's.** `CallCoordinator` tells the app of it beside the engine's events (`HeldAnswer`, over `voiceplatform/push`), and it never gets into `CallState` or `activeCalls`. So nobody can hold, merge or transfer a call that isn't there.
- **What comes first:** the emergency sheet, then a call that rings, then this, then calls that were up. When the emergency sheet closes, the screen shows what is true by then.
- **With a first call up,** the user can swap back to that one. A bar on its screen then says that the other is still connecting, and leads to it. If that one ends meanwhile, the first call has the screen at once, and says "The other call didn't connect." or "The other call ended." for a few seconds. One that is over never covers a call.
- **App not up yet:** Swift keeps the news until Dart asks for it.
- **The call log:** an answer that waits counts as a call, from the answer to its end. So "Send call logs" straight after one whose call never came sends that one, with the push before it, and it is on disk if iOS ends the app. It is one of the last 5 kept. When the call comes, or another is up beside it, all of it is in one log.
- **Android** has none of it: a call can't be answered there before it is on the phone.
- **Date:** 30 Dec 2026
