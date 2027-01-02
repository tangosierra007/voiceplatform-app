# iPhone handset tests (Stage B5)

The handset script for the VoicePlatform iPhone app, run from the internal TestFlight build. Items 1 to 20 have the same numbers as the [Android script](mobile-android-handset-tests.md), so results can be read side by side. The lettered sections:
- **F:** folding iPhone and landscape layouts.
- **M:** a mobile call during an app call.
- **R:** re-tests of faults Android had.
- **C:** things only an iPhone does.
- **N:** ordinary notifications.

The first hour with a phone, on a development build, has its own short script: [FIRST_PHONE_SESSION.md](ios/FIRST_PHONE_SESSION.md).

**"Needs push"** marks a part that isn't done yet and must come first: the platform can't send to Apple yet. Until then, mark the item "not ready", not failed. That goes for every item that rings a closed or locked iPhone.

**The key test is item 4:** an incoming call on a locked iPhone with the app killed, then the same after an edge restart. If it fails, the app isn't ready, whatever else passes.

## Rules for every run

- **Emergency numbers:** 000, 112 and 106 are never called, and no emergency `tel:` link is opened on a real iPhone (decision [IOS-3](ios/DECISIONS.md)). Android's "stop when the dialler opens" doesn't carry over: iOS shows a prompt, and the next tap dials ([Phone Links](https://developer.apple.com/library/archive/featuredarticles/iPhoneURLScheme_Reference/PhoneLinks/PhoneLinks.html)). Item 7 uses a fake launcher. A person may open the app's own sheet and tap Cancel, and **never taps "Call 000 now"**.
- **Emergency SOS:** holding the side button with a volume button starts a countdown to a real emergency call, and so can five quick side-button presses ([Emergency SOS](https://support.apple.com/102262)).
  - Press the side button once at a time.
  - Restart the phone from Settings, never with the buttons.
  - During a call, one press can hang up ([how to stop that](https://www.macrumors.com/how-to/stop-iphone-side-button-hanging-up-call/)). Before a run, turn on Settings, Accessibility, Touch, **Prevent Lock to End Call**.
- **Phone numbers:** live calls go only to the testers' own numbers, given at run time. No real number goes in this file, a commit, a pull request or a test log.
- **Secrets:** sign-in codes, passwords, push tokens and keys are never printed.
- **Lab changes:** only the app minimum version (item 11) and an extension's tier (item 3), on lab tenants. Each is logged, and restored at the end of its test. An edge restart (item 4) needs the owner's OK and its own window.
- **Recording:** time (`HH:MM:SS`), pass or fail, and evidence: call record, audit row, error report or screenshot name. A fault becomes a follow-up. Nothing is fixed during a run.
- **Before a run, note:** app version and build, iPhone model, iOS version, platform version, and which Apple push service the build uses.

**Who runs what:**
- **L:** the lead, by automation, from the Mac with the iPhone on a cable.
- **P:** a person holding the iPhone. Used only where a hand, an ear, a car or a second phone is needed.

**How L's items are automated:**

| Code | Tool | Used for |
|---|---|---|
| **IT** | `flutter test integration_test -d <iPhone>` | The app's own screens and API calls |
| **XT** | `xcodebuild test` with UI tests | iOS prompts, other apps, Siri, light and dark ([XCUIDevice](https://developer.apple.com/documentation/xcuiautomation/xcuidevice)) |
| **DC** | `xcrun devicectl` | Install, launch, end the app, read the lock state, copy crash logs ([Apple's guide](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line)) |
| **RING** | A test ring from the lab | An incoming call. A lab SIP client also stands in for the desk phone, to answer, decline or hang up |

- **Locking:** there is no UI test call for the lock button. Let the phone lock by itself, and check with `xcrun devicectl device info lockState`.
- **Audio "both ways"** is judged from the call's packet counts in each direction and the SRTP line in the call log. A person listens once, in item 20.
- **A locked phone** can't be driven by a UI test, so sliding to answer is always P.

## The shared items

### 1. Every phone artboard, light and dark (L: IT, XT)
- **Do:** open each screen in light, then dark, and take a screenshot: Keypad, Recents, Contacts, contact detail, Messages, thread, Voicemail, Me, in-call, incoming, AppOffline, AppMicrophone, AppSignedOut, AppBasic, AppUpdate.
- **Pass:** each matches its artboard, clear of the camera cut-out and the home bar. No Android wording, battery card or full-screen card appears.

### 2. Sign in by link and by code (L: IT, XT)
- **Do:**
  1. Sign in by code.
  2. Sign out, then ask for a link, paste it into Notes and open it from there.
  3. Open a link that another device asked for.
  4. Open a link on a computer.
  5. Ask for a link, swipe the app away, then open the link.
- **Pass:**
  - Steps 1 and 2 sign in, and step 2 opens the app, not Safari.
  - Steps 3 and 5 are refused: "This sign-in link has expired or was opened after the app closed. Ask for a new one." The app holds the request in memory only.
  - Step 4 shows "open on your phone" and completes nothing.
  - Audit shows each request and completion.
- **Note:** typing a link into Safari's address bar never opens an app, so that isn't a fault ([TN3155](https://developer.apple.com/documentation/technotes/tn3155-debugging-universal-links)). A TestFlight build needs the association file to be public. Only a development-signed build can read it from a private server ([alternate modes](https://developer.apple.com/documentation/xcode/configuring-an-associated-domain)).

### 3. Basic refused; "Ask my admin to upgrade" (L: IT)
- **Do:** set the lab extension to Basic and log it. Sign in. Tap "Ask my admin to upgrade". Restore the tier and log it.
- **Pass:** AppBasic shows, the admin gets a notification and an email, and audit has the refusal and the request. After the restore, sign-in works.

### 4. KEY TEST: incoming call on a locked iPhone, app killed, then after an edge restart (L: DC, RING; P)
- **Do:**
  1. L ends the app with `devicectl` and lets the phone lock. RING.
  2. P swipes the app away in the app switcher and locks the phone. RING. P slides to answer and speaks.
  3. In an approved window, the platform's SIP edge restarts. The app isn't opened. Repeat steps 1 and 2.
- **Pass, before and after the restart:**
  - The iPhone's own call screen appears within 8 s of the INVITE.
  - It shows the caller's name or number within 2 s of appearing.
  - It answers from the lock screen without unlocking.
  - Audio both ways, and the media is SRTP.
  - When the call ends, the call screen goes and the phone is still locked.
- **Evidence:** the platform's push time, INVITE time and registration time, the app's call log, the call record.
- **P's part:** the swipe and the slide to answer.

### 5. A call answered on the desk phone clears the app (L: RING)
- **Do:** ring the extension so both ring. The lab client answers as the desk phone. Do it with the app open, then killed.
- **Pass:** the iPhone stops ringing within 2 s and nothing shows as missed in the app. The call log says answered elsewhere, not failed. The call record names the desk phone.

### 6. Transfer, hold, merge; caller ID picker (L: IT, RING)
- **Do:** blind transfer, attended transfer, hold and resume, and add a call and merge. Then one call with each caller ID, and one with "Withheld".
- **Pass:** each completes with audio on every leg. The lab client sees the chosen caller ID, or "withheld". Each call has its record.
- **Write down** what the other person hears while on hold. The phone sends no music of its own ([IOS-18](ios/DECISIONS.md)), so it should be the platform's.

### 7. Emergency numbers go to the phone, nothing reaches the platform (L: IT with a fake launcher)
- **Do:** the test build swaps in a launcher that records the number and opens nothing. Type 000 and tap call, then 112, 106, and each with a leading 0. Repeat with the microphone refused, and signed in but offline. **Never run this with the real launcher.**
- **Pass:**
  - The fake launcher gets the right number each time, before any permission or registration check.
  - CallKit is never asked, and no INVITE reaches the platform.
  - `swift test` and `flutter test` pass the shared emergency table on the same commit.
  - With a faked iPad, the sheet shows "This device can't make emergency calls" and no call button (IOS-10).
- **What this leaves unproven:** that iOS shows its prompt for the real link. We accept that. Nobody checks it by hand.

### 8. Voicemail (L: IT, RING)
- **Do:** leave a message, play it, mark it heard, delete it. Record a greeting and play it.
- **Pass:** each step works, and the desk phone's message light clears when the message is heard. Playing a message never interrupts a call.

### 9. Office hours override, with and without the grant (L: IT)
- **Do:** with the grant, override office hours and put them back. Repeat without it.
- **Pass:** with the grant it works and is audited. Without it, it's refused or hidden.

### 10. Remote sign-out from the portal (L: IT, DC)
- **Do:** revoke the iPhone in the portal, once with the app open and once with it ended. RING after each.
- **Pass:**
  - AppSignedOut shows who and when: at once if open, on next open if closed. A closed app can't be relied on to act sooner, because iOS doesn't guarantee background notifications ([Apple](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app)).
  - The iPhone doesn't ring.
  - The Phone app's Recents shows none of our calls (IOS-9). AppSignedOut says nothing is kept on the phone, and this is part of that.

### 11. Forced update below the minimum version (L: IT)
- **Do:** raise the iOS minimum above the installed build, and log it. Open the app. Restore it and log that.
- **Pass:** AppUpdate shows and its button goes to the address in the app config. The API refuses the old version. After the restore, the app works. Android is unaffected.

### 12. A test error and send-logs, with no secrets (L: IT, DC)
- **Do:** in Me, **hold** the row "Send call logs to support" to send the test error. Then **tap** the same row to send the logs. Copy the iPhone's crash logs with `devicectl`.
- **Pass:** both arrive. No password, code, token, SIP credential, key or phone contact is in them. There is no crash log for the app that this run can't explain.
- **Internal builds only:** in a build for outside testers or the App Store, holding the row does nothing (IOS-71).
- **Note:** "Crash reports are off in this build." means the build has no address to report to. That is a fault in the build, not in the app.

### 13. Repeat caller (L: IT, RING)
- **Do:** ring twice from the same lab number, the first answered by the desk phone.
- **Pass:** the app's incoming screen shows the repeat-caller tag and who answered last. The iPhone's own call screen shows only the name or number.

### 14. SMS both ways on the lab mobile line (L: IT)
- **Do:** send an SMS from Messages to the lab line's test partner, which replies.
- **Pass:** both arrive in order in one thread. With the app closed, the notice says a message came and shows none of its text.

### 15. "Call from my desk phone instead" (L: IT, XT, RING)
The choice shows only when the app may not use the microphone. Run it with C10.
- **Do:** in Settings, turn the app's microphone off. Open the app again and call a number from a contact. On the sheet "Let the app use the microphone", tap "Call from my desk phone instead". The lab client answers as the desk phone. Turn the microphone back on.
- **Pass:** the desk phone rings first, then calls the number. The call record is from the desk extension.

### 16. Rings switch off stops the app ringing (L: IT, RING)
- **Do:** turn this device's Rings switch off, RING, then turn it on and RING.
- **Pass:** while off, the iPhone stays quiet, the platform sends it no push, and the desk phone rings. Once on, it rings again.

### 17. Phone contacts: refused, limited and full (L: IT, XT, RING)
- **Do:** on a fresh install each time, open Contacts and choose:
  1. Don't allow.
  2. Limited, with two contacts picked.
  3. Full access.
  4. Then RING from a saved contact.
- **Pass:**
  - iOS asks on first open of Contacts only.
  - Refused: the rest works, and the screen says how to allow it.
  - Limited: only the picked contacts show, the screen says so, and there is a way to pick more ([contact access](https://developer.apple.com/documentation/contacts/accessing-the-contact-store)).
  - Full: the name shows on the incoming call and in Recents.
  - Nothing from the address book appears in API requests, error reports or the call log.

### 18. Platform CPU, Opus against G.711
Not repeated. It measures the platform, and the iPhone app offers the same codecs in the same order as Android.

### 19. Presence (L: IT, DC)
- **Do:** with Contacts open, change a colleague's status from the lab. Then put the app in the background.
- **Pass:** the status changes within 2 s. In the background, the platform shows no presence stream open.

### 20. Echo test (L: IT; P once)
- **Do:** dial `*43`, speak, then wait. P does this once and listens. L repeats it on every build.
- **Pass:** your own voice comes back clearly, with no clipping at the start. The call ends by itself at 60 s. The call record says `echo`.

## F. Folding iPhone and landscape (L: XT, IT)

The layout goes by window width, not model, as on Android. Apple's folding phone is iPhone Duo, and its simulator is enough for this section ([preparing for iPhone Duo](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo)). A real one is needed only for F5.

- **F1. Widths:** record the window width on both displays, both ways up. Below 600: bottom tabs. From 600: the rail. From about 680: list and detail.
- **F2. Keypad and in-call:** both stay phone width on a wide screen.
- **F3. Fold and unfold mid-task:** a half-typed number and an open thread survive.
- **F4. Turning the phone:** every screen turns on a wide screen. Nothing important sits under the camera or in the fold.
- **F5. A call across a fold:** audio and controls carry on. Skipped until there is a device, and marked so.
- **F6. Largest text and VoiceOver:** the main screens stay usable at 200% text, and every control has a label.

## M. A mobile call during an app call (P, with a second phone)

CallKit manages app calls and mobile calls together, and iOS can hold one for the other ([WWDC 2016, session 230](https://developer.apple.com/videos/play/wwdc2016/230/)). L reads the logs. The iPhone needs a working SIM.

- **M1.** A mobile call comes in during an app call. Choose to hold and accept. Pass: the app call shows as held at both ends.
- **M2.** End the mobile call and go back to the app call. Pass: its audio returns both ways.
- **M3.** An app call comes in during a mobile call. Pass: it shows as waiting and takes no audio until answered.
- **M4.** As M1, but choose to end and accept. Pass: the app call ends cleanly at both ends, with no call left on screen.
- **M5.** During a mobile call, call the desk phone from the app. Do it once with the mobile call up, and once while it is still ringing out. Pass: either the mobile call is held and the app call goes through with sound both ways, or the app says "The call didn't start. Try again." and the desk phone never rings, not even once. Write down which. L checks the call log: "asks CallKit" comes before "outgoing", or "refused by CallKit" with no "outgoing" (IOS-52).
- **M6.** Call the desk phone from the app and don't answer it. A mobile call comes in: hold and accept. Then answer the desk phone. Pass: the desk phone hears nothing from the iPhone, and both the app and iOS show the app call on hold. After the mobile call, Resume brings the sound back both ways.
- **M7.** Merge two app calls on iOS's own screen just after answering the second, with the first desk phone unplugged. Pass: when the merge fails, iOS shows two separate calls again. Write down if it goes on showing them merged.
- **M8.** With one app call up, answer a second with "Hold & Accept", five times. Listen on the iPhone and at the caller. Pass: sound both ways at once, never only one way, and the first call's sound is back after each. Then the same once each: with a Bluetooth headset on, connecting the headset within a second of the answer, muted before the answer (the second caller hears nothing until Unmute), hanging up straight after the answer, and with a mobile call that comes in within a second of the answer: take it, end it, resume the app call. L looks for `early close:` in the call log (IOS-70).

## R. Re-tests of faults Android had

| # | What | Who | Pass |
|---|---|---|---|
| R1 | First call answered from the lock screen on a fresh install | L sets up, P answers | Audio goes out. Record when iOS asked for the microphone |
| R2 | "INCOMING CALL" label after answering | L: IT, RING | It goes as soon as the call is answered |
| R3 | Licence request reaches the admin (with item 3) | L: IT | Arrives |
| R4 | Timed do not disturb | L: IT | Ends by itself at its time |
| R5 | A licence refusal clears the call logs | L: IT, DC | The app's log folder is empty |
| R6 | App icon, all sizes, light, dark and tinted | L: XT | Matches the supplied icon |

## C. iPhone only

### C1. The iPhone's own call screen (L: XT, RING; P)
- **Do:**
  1. L: RING with another app open, then with our app open. Answer one and decline one from the system's call banner.
  2. P, on a locked phone: RING, silence it with one press of the side button, and let it ring out.
- **Pass:** it rings once, not twice. Decline stops this iPhone only, and the desk phone keeps ringing. Mute, speaker, keypad and hold on the system screen match the app's own screen.

### C2. Focus (P sets it, L: RING)
- **Do:** lock the phone, then RING each time:
  1. With a Focus that allows neither our app nor the caller. Let it ring out.
  2. The same Focus, with the caller allowed. The caller must be in the iPhone's contacts.
  3. The same Focus, with our app allowed.
  4. With the Focus off.
  5. With the Focus off, the caller blocked in the iPhone's settings, and our app open. Then the same with the phone locked. Unblock them after.
- **Pass:**
  - Step 1: the iPhone stays quiet and nothing is left on screen. **It isn't declined (IOS-26):** the caller keeps hearing ringing, the desk phone keeps ringing, and voicemail takes the call at its usual time. iOS refuses the call with [`filteredByDoNotDisturb`](https://developer.apple.com/documentation/callkit/cxerrorcodeincomingcallerror-swift.struct). The app's call log shows no decline.
  - Steps 2, 3 and 4: it rings. In step 2 iOS can only know the caller once the INVITE has brought the number, so it may start a moment later.
  - Step 5, app open: the iPhone stays quiet and the app declines the call on this phone only. The desk phone keeps ringing.
- **Write down** whether anything flashes on the screen in steps 1 and 2, and what a locked phone does in step 5. By reading, it rings: the push has no number for iOS to check.

### C3. Bluetooth (P)
- **Do:** with a headset, answer, mute and hang up from its button. Mid-call, turn the headset off and on.
- **Pass:** each works. Audio moves to the iPhone and back without ending the call, and the app shows the right route.

### C4. CarPlay (L: RING with CarPlay Simulator; P once in a car)
- **Do:** RING. Answer from the car screen, mute, then end.
- **Pass:** the call shows and works on the car screen, with audio through the car.
- **Note:** from iOS 27, CarPlay Simulator needs an iPhone on a cable ([Apple's guide](https://developer.apple.com/documentation/carplay/testing-your-app-in-carplay-simulator)). We have no CarPlay app of our own, so only the system call screen is tested. If the simulator can't show it, this is all P.

### C5. Face ID (P)
- **Do:** turn on unlock in Me. Leave the app and come back: once with your face, once looking away and then using the passcode. Then RING with the app locked.
- **Pass:** the app is covered until unlocked, and the passcode works as the fallback. The call can be answered without Face ID, and the call screen is never covered.

### C6. The Phone app's Recents, and a contact's card (L: XT, RING)
- **Do:**
  1. Make a call, answer one and miss one. Open the Phone app's Recents.
  2. Open the test contact in the Contacts app. Hold its call button, and see if VoicePlatform is offered. If it is, choose it.
- **Pass:**
  - Step 1: none of our calls is there, and none shows on another device with the same Apple Account (IOS-9). All three are in the app's own Recents.
  - Step 2: if the card offers us, one call starts in our app, to the right number, with the default caller ID. Signed out, it opens the sign-in screen and calls nobody. If it doesn't, write that down: it isn't a fault (IOS-22).
  - Emergency numbers are covered by unit tests on this path with the fake launcher. **Never try one from a contact.**

### C7. Low Power Mode (P sets it, L: RING)
- **Do:** turn it on, let the phone lock for 30 minutes, then RING.
- **Pass:** the same as item 4. Apple's list of what this mode limits doesn't mention calls ([Low Power Mode](https://support.apple.com/101604)), so a late ring is a fault.

### C8. A restart before the first unlock (P, L: RING)
- **Do:**
  1. Restart from Settings. **Don't unlock.** Wait a minute, then RING.
  2. Unlock once, lock, and don't open the app. RING.
  3. Unlock and open the app.
- **Pass:**
  - **Step 1:** the phone stays quiet, or shows "Incoming call" and ends it by itself at once. Both are right: the app can't read its credentials yet ([keychain access](https://developer.apple.com/documentation/security/ksecattraccessibleafterfirstunlockthisdeviceonly)), and Apple says launches then can't be counted on ([forum answer](https://developer.apple.com/forums/thread/784473)). The desk phone and voicemail still take the call. No crash log.
  - **Step 2:** it rings as in item 4.
  - **Step 3:** still signed in, with no trip through the sign-in screen.
- **Write down** if a call stays on screen in step 1, or if answering it gives silence.

### C9. Awkward pushes (L: RING, DC; P for step 5)
- **Do:** with the app killed:
  1. Hang up before the phone rings.
  2. Hang up as it starts ringing.
  3. Ring twice within 5 s.
  4. Make six calls in a row that are cancelled early, then one normal call.
  5. Decline a call as soon as it shows, then RING from a second lab number at once.
  6. L sends a call push with a `sentAt` two minutes old and no call behind it. The phone's clock must be right.
- **Pass:** no call stays on screen, and none can be answered into silence. In step 1 the call screen goes within 4 s of the phone registering (IOS-46), and never later than 10 s after the push. In step 5 the second call rings. In step 6 nothing keeps ringing: at most a call shows and goes at once. The last normal call rings. No crash log. iOS stops waking an app that fails to report calls ([PKPushType.voIP](https://developer.apple.com/documentation/pushkit/pkpushtype/voip)), so step 4 shows we never fail.
- **Note:** run this without the debugger. An Apple engineer says a debugger turns that check off ([forum answer](https://developer.apple.com/forums/thread/817976)).

### C10. The microphone refused (P, L: RING)
- **Do:** in Settings, turn the app's microphone off. iOS may close the app, so open it again.
  1. Call `*43`.
  2. Close the app and lock the phone. RING, and slide to answer.
  3. Open the app.
  4. Turn the microphone back on, open the app and call `*43` again.
- **Pass:**
  - Step 1: no call is made. The sheet "Let the app use the microphone" shows, with "Open Settings" and the desk phone choice (item 15).
  - Step 2: the call ends on this phone only, and the desk phone keeps ringing. The caller never hears silence.
  - Step 3: the app says why the call couldn't be answered.
  - Step 4: works, with sound both ways. The sheet's words match what really happens on an iPhone.

### C11. Swiping the app away during a call (P, L: RING)
iOS ends the app, and the call with it (IOS-13). Android keeps the call.
- **Do:** during an answered call, open the app switcher and swipe the app away. Do it once for a call you made and once for one you took. Then lock the phone and RING.
- **Pass:** the other end hears the call finish within 2 s, not a long silence. No call stays on the iPhone's screen. The next call rings, without the app being opened. The call record's end time matches the swipe.

### C12. Delete and install again (P or L: DC, RING)
- **Do:** while signed in, delete the app without signing out. RING. Install the same build again and open it. RING before signing in. Then sign in, and RING.
- **Pass:**
  - With the app deleted, and before sign-in, the iPhone stays quiet and the desk phone rings.
  - The app opens at the sign-in screen. No name, call or message from before shows anywhere.
  - After sign-in it asks for the microphone again, and it rings.
- **Note:** iOS keeps an app's keychain items when the app is deleted, so this is ours to clean up. The old sign-in still shows in the portal's device list until someone removes it.

### C13. The screen at the ear (P)
- **Do:** in a call on the earpiece, hold the phone to your ear for 10 seconds, then look at it. Do the same with Speaker on, then with a headset. Then make a call and lift the phone while it is still ringing out.
- **Pass:**
  - On the earpiece the screen goes dark at the ear and comes back when you lower the phone. No button is pressed by your cheek.
  - With Speaker or a headset, it stays on.
  - After the call, the screen no longer goes dark when covered.

### C14. Nothing private in the app switcher (P, L: RING)
- **Do:** with Face ID unlock on, open a message thread and go to the Home Screen. Open the app switcher and look at our card. Then come back in each of these ways:
  1. Tap the card.
  2. Open the switcher from the app and go straight back into it.
  3. With the phone locked, answer a call on the iPhone's screen, then open the app from it.
  4. Swipe the app away and lock the phone. RING, answer, then open the app.
- **Pass:**
  - The card shows a plain cover with our mark, never the thread. The same with Face ID unlock off.
  - Way 1 shows the unlock screen, with no flash of the thread first.
  - Ways 3 and 4 show the call with its Hang up button, within a second.
  - The cover never stays.

### C15. No sound lost at answer or at a switch (L: bench; P to listen)
Against the test bench on the Mac ([its README](../tool/sip_bench/README.md)), on a development build. L can do it with no one at the phone, and `gaps` does the judging.
- **Do:**
  1. Call `720` and wait 10 seconds. Turn Speaker on, wait 10 seconds, turn it off, wait 10 seconds. Do both again, then hang up. Run `bench.sh gaps`.
  2. Have the bench ring the phone and answer it. Wait 10 seconds, turn Speaker on, wait 10 seconds, hang up. Run `bench.sh gaps`.
  3. Turn Speaker on while a call is still ringing out, then have it answered.
  4. P, once: count aloud through step 1. `720` repeats you one second late, and that second isn't lost sound.
- **Pass:**
  - No more than **0.5 seconds** of sound is lost at the answer, or at any switch, in either direction.
  - After each switch the sound stays where it was put, and the app shows the same route. In step 3 the call starts on the speaker.
- **Evidence:** the `gaps` output and the call log. The log has "audio route asked", "audio route done", "audio route changed", "first audio packet", and an "audio gap" line for 0.1 seconds or more missing. A gap that `gaps` lists and the log doesn't is outside the phone's app. If the call log says "AudioUnit ... discontinuity" just after the first sound, note the "audio route changed" line before it.

### C16. A cancel push doesn't count against us (L: DC)
**Not ready:** it needs real VoIP pushes. It has to pass before the platform sends `call_cancelled` as a push (IOS-47).

- **Do:** the push proof, `tool/ios/push_proof.py`. `plan` prints when each push has to be sent, and `collect` says what the result means.
- **Then once on the TestFlight build,** which has no recorder: its `background` block by hand, locked. Ten calls, each cancelled after 2 seconds. RING 10 minutes later, and again the next day.
- **Pass:** the proof says PASS. On TestFlight no call stays on the screen, both RINGs ring, and the iPhone has no new crash log for the app.

### C17. Wi-Fi to mobile data and back, during a call (P, L: RING)
Only a person can do this: the test tools don't change the phone's settings. It needs a platform the phone can reach over mobile data, so not the bench on the Mac's Wi-Fi. A mobile call can't stand in for it.

- **Before (P):** in Settings, Mobile Service, mobile data is on, and on for VoicePlatform. Turn Low Data Mode and any VPN off, and note the carrier. Put a second phone or a desk phone in another room, with someone who counts aloud.
- **How to switch:** open Control Centre and tap the Wi-Fi button. It leaves the network until tomorrow, and mobile data takes over. Tap it again to go back. Never tap Aeroplane Mode, which cuts both.
- **Do:** wait 15 seconds after each switch, and talk both ways the whole time.
  1. Call the other phone from Wi-Fi. Switch to mobile data, then back to Wi-Fi. Hang up from the iPhone.
  2. The other phone calls the iPhone, already on mobile data. Answer, switch to Wi-Fi, then back. The other phone hangs up.
  3. As step 1 with the iPhone locked: answer on the lock screen, then switch from Control Centre there.
  4. In a call, press Hold, switch, wait 15 seconds, press Resume.
  5. Mute, switch, and have the other person say whether they hear anything. Then unmute.
  6. In a call on Wi-Fi, walk out of its range without touching the phone. Go on for a minute, then walk back.
  7. Make a call and switch while it still rings at the other end. Then have the other phone ring the iPhone, and switch before answering.
- **Pass:**
  - Steps 1 to 5: the call stays up, with the timer running on. Sound is back both ways within **10 seconds** of the switch (a proposed limit), and stays.
  - ENCRYPTED shows before and after. In step 4 the call stays on hold through the switch. In step 5 nobody is heard while muted.
  - Hanging up ends the call at both ends within 2 seconds, after every switch.
  - Step 6: the same, but the sound may be gone for longer, while the iPhone clings to weak Wi-Fi. If there is no sound for 30 seconds the app ends the call: write down whether that happened.
  - Step 7: a call that ends is no fault, if both phones show it's over within 20 seconds and a new call works at once. A call that rings on at one end only is one.
- **Write down:** the time of each switch, how long the sound was gone and in which direction, and the carrier.
- **Evidence:** "Send call logs to support" after each step. For each switch the log should show `network reachable false`, `network reachable true`, `registration ok`, then the call `updating` and `streamsRunning` with `media encryption SRTP`. On hold (step 4) the call goes `pausing` and `paused` instead. An `audio gap` line gives the seconds. L reads the platform's trace: a REGISTER from the new address, then a re-INVITE in the same call with a new `c=` address and an `a=crypto` line, answered 200.

### C18. Wi-Fi to mobile data and back, between calls (P, L: RING)
Before, how to switch, and what to write down: as C17. Steps 4 and 5 need push.
- **Do:**
  1. With the app open on Keypad, switch to mobile data. Watch the status chip for 30 seconds. Call `*43`.
  2. Switch back, watch, and have RING ring the iPhone.
  3. Turn Wi-Fi and mobile data both off in Control Centre for 20 seconds. Turn mobile data on.
  4. Go to the Home Screen and lock the phone on Wi-Fi. After a minute, switch to mobile data from the lock screen. RING a minute later. Do it once more the other way round.
  5. With the phone locked, leave the building's Wi-Fi for good. RING ten minutes later.
- **Pass:**
  - Steps 1 and 2: the chip is back to "Available" within 10 seconds without a tap. "Offline" may flash for a moment. "Not connected" doesn't show. Both calls have sound both ways.
  - Step 3: "Offline" while both are off, then "Available" within 30 seconds of mobile data coming back.
  - Steps 4 and 5: it rings within 8 seconds, as in item 4, and answers with sound both ways.
- **If "Not connected" stays:** note the time and send the call logs. The phone won't ring until it goes.

### C19. Nobody answers for a whole minute (P, L: RING)
iOS stops ringing 60 seconds after the push. The edge gives up on the phone 60 seconds after its INVITE, so a moment later the caller goes to voicemail or wherever the call goes next. Set the ring time on the platform to 60 seconds or more first, and put it back after. Touch nothing while it rings.

- **Do:**
  1. The iPhone locked. RING, and let it ring until it stops by itself. Then open the app.
  2. The same with the app open and its incoming screen in front.
  3. As step 1. As soon as the iPhone has gone quiet, RING it again and answer. Talk for half a minute.
  4. In a call on the iPhone, RING it from a third phone and let that ring until it stops. Then, still in the call, RING once more and take that one with Hold & Accept. Listen for half a minute.
  5. As step 1, and when it has gone quiet call out from the app.
  6. RING, and tap Decline after about 5 seconds, then again after about 50.
- **Pass:**
  - The platform's trace has **no 486 from the iPhone** in steps 1 to 5. It has none at all, or one 480 about 20 seconds after the ringing stopped.
  - When iOS stops ringing the call goes from iOS's screen and from the app's. It doesn't ring again. Recents has it once, as missed.
  - No sound is left: no ringing, and **no beep** in the call that is up or in the next one, steps 3 and 4 above all.
  - The next call rings, is answered at once and has sound both ways (steps 3 and 4). The call out does too (step 5). Nothing is left on the screen after them.
  - Step 4: the first call keeps its sound, its route and its mute until Hold & Accept.
  - Step 6: this iPhone stops at once, both times, and the trace has its 486.
- **Evidence:** the call log says "rang for iOS's minute" once for each call that rang out.
- **Write down** how long after the push iOS stopped ringing, and the iOS version: on another one it may not be 60 seconds. Also whether anything flashes on the screen when the caller gives up.

### C20. Answered before the call is here (P, L: RING, with the INVITE held back)
L holds the INVITE back at the lab's edge for as long as each step says.

- **Do,** each time answering on iOS's own screen as soon as it rings:
  1. The iPhone unlocked with the app open on Recents. The INVITE comes after 5 seconds.
  2. The same, and it never comes.
  3. The same, and the caller hangs up after 5 seconds.
  4. The same, and you tap Hang up in the app after 3 seconds.
  5. The iPhone unlocked on the Home Screen with the app closed. Answer, then open the app. The INVITE comes after 8 seconds.
  6. In a call: a second one rings, tap Hold & Accept. The INVITE never comes.
  7. An ordinary call, with nothing held back.
  8. As step 2 with the iPhone locked. Unlock it a minute later and open the app.
- **Pass:**
  - The app shows its call screen at once, with "Incoming call" and "Connecting". Only Hang up can be tapped. There is no timer until the call is connected.
  - Steps 1 and 5: the same screen goes on when the call comes, and there is sound both ways.
  - Step 2: "The call didn't connect" shows for about 3 seconds, about 13 seconds after the push. Then Recents is back, with a note over it. Open Recents fetches the list again and shows every call. The call is there once the caller has hung up.
  - Step 3: "Call ended", then Recents. This needs the platform's cancel push. Without it, it is as step 2.
  - Step 4: iOS's green mark goes as well, and the call doesn't ring again.
  - Step 6: the first call is back on the screen, on hold, and Resume works.
  - Steps 3 and 4: no note.
  - Step 6: the note comes once the first call is over.
  - Step 8: iOS says that the call failed, and the note is there when the app opens. Once.
  - Step 7: the keypad doesn't show between the answer and the call, and "Connecting" goes as soon as the call is there.
  - VoiceOver says "Connecting", and each later change, once.
- **Write down** what iOS itself shows on the unlocked phone in step 2.

## N. Ordinary notifications

Voicemail, message and sign-out notices. The design is [NOTIFICATIONS.md](ios/NOTIFICATIONS.md), and N1 to N6 are its section 11. The app's part is done. All but N7 need push. Every notice says only "New voicemail", "New message" or "You've been signed out".

### N1. A tap opens the right place, once (P or L: XT)
- **Do:** swipe the app away. L leaves a voicemail. Tap the notice on the lock screen. Repeat with a text message. Repeat both with the app in the background, not swiped away.
- **Pass:** a voicemail notice opens Recents on the Voicemail filter. A message notice opens Messages. Each opens one screen, once, and never an empty call screen. Going back works as normal.

### N2. Signed out while closed (L: DC)
- **Do:** revoke the iPhone in the portal, once with the app in the background and once after iOS has ended it. Don't open the app for 5 minutes.
- **Pass:** "You've been signed out" shows. The app wakes and removes its SIP account from the keychain before it's opened. The number on the icon goes to 0.
- **Note:** nothing outside the app shows the keychain today, and the call log is sealed by then. The debug build needs a check of its own before this can be proven.

### N3. Signed out after a swipe (P, L)
- **Do:** as N2, after swiping the app away. Then open the app.
- **Pass:** the notice shows. iOS doesn't start the app, so the account stays on the phone until it's opened. It is useless by then: the platform refuses it, and RING doesn't reach the phone. Opened, the app shows AppSignedOut.

### N4. A second voicemail sounds again (P)
- **Do:** with the phone locked, L leaves one voicemail, then another a minute later.
- **Pass:** each makes a sound. Only one notice shows, and the icon's number counts both.

### N5. The right Apple push service (L)
- **Do:** send a voicemail notice and a call to each of three builds: a debug build, a release build run from Xcode, and TestFlight.
- **Pass:** the platform holds `sandbox` for the first two and `production` for TestFlight, for both tokens. Each notice and call arrives at the first try.

### N6. Notifications refused (P, L: RING)
- **Do:** turn the app's notifications off in Settings. Swipe nothing away. RING with the phone locked. Then revoke the iPhone in the portal.
- **Pass:** the call rings. No voicemail or sign-out notice shows. The app still wakes for the sign-out, as in N2.

### N7. When the app asks (L: IT, XT)
- **Do:** on a fresh install, sign in, then open Recents. Choose "Not now". Open Messages, then Me. Tap "Turn on" there and refuse iOS's prompt.
- **Pass:**
  - Nothing is asked at sign-in, or during a call.
  - Our own sheet shows once, with the approved words (IOS-11). After "Not now" it doesn't come back, and iOS's prompt never showed.
  - Me shows "Notifications are off". After iOS's prompt is refused, its button is "Open Settings".

## What can't run on the simulator

| Items | Why |
|---|---|
| 4, 5, 10, 13, 16 (the ringing part), C1, C2, C7, C9, C16, C19, C20, R1, R2 | They need a real VoIP push and the system call screen. Apple's pages we checked don't say plainly what the simulator does with these, so we count only a phone |
| C8 | It needs a real restart and first unlock |
| C10 (step 2), C11, C12 (ringing) | As the first row |
| C13 | It needs the sensor at the ear |
| N1 to N6 | They must be proven with the real push service, on a phone that locks and ends apps by itself |
| M1 to M4, C17, C18 | They need a SIM. The simulator has only the Mac's network |
| C3, C4 | They need a headset, and an iPhone on a cable or a car |
| 6, 20 | Audio through the Mac proves nothing about the iPhone |
| C5, C6 | The real sensor, and the real Phone app and Siri |
| F5 | It needs a folding iPhone |
| 12 (crash logs) | They must come from the release build on a phone |
| 2 (the link half) | It needs the signed build and Apple's copy of the association file |

The rest can run there first as a quick check: 1, 2 (code), 3, 7, 8, 9, 11, 14, 15, 17, 19, F1 to F4, F6, R3 to R6, C10 (step 1), N7. A simulator pass never replaces the TestFlight run.

## What a person does

One sitting, with the iPhone, a headset and a second phone:
1. Item 4, steps 1 and 2, with R1 first on the fresh install.
2. Item 20, listening once, with C13 straight after.
3. C1, C2, C3, C5, C19 and C20.
4. M1 to M4.
5. C10 with item 15, then C11.
6. N1, N3, N4 and N6.
7. C17 and C18, with a second person. Then C8, then C7, because it waits 30 minutes. C12 last, as it removes the app.

Separately: item 4 again in the restart window, C4 once in a car, and C16 once real pushes exist.

## Results

Each run gets its own table: item, time, pass or fail, evidence. Results go to the platform's status document, not this repo. Faults become numbered follow-ups.
