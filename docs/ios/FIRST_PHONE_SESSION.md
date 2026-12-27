# The first hour with a real iPhone

For the person holding the iPhone 13, with a helper on another phone and the lead at the Mac. The checks most likely to fail come first.

**Safety**
- **Never tap "Call 000 now".** If the iPhone asks whether to call 000, tap Cancel. If a call to 000 ever connects, stay on the line and say it was a mistake.
- **Press the side button once at a time.** Five quick presses, or holding it with a volume button, can start a real emergency call.

**Before you start (the lead)**
- [ ] The build has the shared iPhone code merged, the real call engine (`VP_ENGINE=linphone`, or a debug build uses a pretend one) and the right server. All tests pass on that commit.
- [ ] The platform lets this phone register without push details.
- [ ] The iPhone is on the cable and Wi-Fi, with Developer Mode on and Focus off. In Settings, Accessibility, Touch, **Prevent Lock to End Call** is on.
- [ ] The app is started from the Mac. If a debug build closes, start it from the Mac again: its icon won't open it.

**If a check goes wrong**, write down its number, the time with seconds, the words on the screen, and who could hear whom. Take a screenshot. Never write down phone numbers, codes or email addresses. Then go on, unless it says stop.

## Part 1. Works now, with the app open

| # | Do this | What should happen | If not, also write down |
|---|---|---|---|
| 1 | **Sign in.** Type your work email, tap "Email me a sign-in link", then type the 6-digit code. Allow the microphone, and the local network if asked. | Within 10 seconds the Keypad shows "Available". You aren't asked about notifications. | Did the app close by itself? Does it say "Offline"? **Stop.** |
| 2 | **Hear yourself.** Dial `*43` and speak, with the phone at your ear. | You hear your own voice. The screen says ENCRYPTED. The call ends by itself after 60 seconds. | No sound, or the start cut off? Did it end at once? **Stop.** |
| 3 | **Ring out.** Call the helper and hang up. Call again, and the helper hangs up. | You hear each other at once. Both phones show each call has ended. | Which way was silent? Which phone still showed a call? |
| 4 | **Ring in.** The helper calls three times. Answer in our screen, then from the iPhone's own banner. Decline the third. | One ring sound, not two. Sound both ways, however you answer. | How you answered, and the wait before any sound. |
| 5 | **Leave the app in a call.** Go to the Home Screen for 20 seconds. Press the side button once, wait 20 seconds, wake the phone. Mute, unmute and end the call on the iPhone's call screen. | The sound never stops. Mute works. The call ends for both of you. | When the sound stopped. |
| 6 | **Buttons in a call.** Mute, Speaker on and off, Hold for 10 seconds, Keypad and a few digits. | Each does what it says. Sound comes back after Hold. | Which button. Always note what the helper heard during Hold. |
| 7 | **Face ID.** In Me, turn on "Unlock with Face ID". Go to the Home Screen, come back and tap Unlock. Leave and come back again, and have the helper call before you unlock. | The app is covered until you unlock. The call isn't covered, and you can answer it. | What you could see before unlocking. |
| 8 | **The 000 sheet.** Lay the phone flat. Type 000 and tap the call button **once**. Look, then tap **Cancel**. | A sheet says "Emergency calls use your phone's own network", with a red button. Nothing is dialled. | If a call starts, **hang up at once, stop, and tell the lead.** Does it say this device can't make emergency calls? |
| 9 | **The Phone app.** Open the iPhone's own Phone app, then Recents. | None of today's calls is there. | Which kind of call is there. |
| 10 | **Finish.** In Me, tap "Send call logs to support", then sign out. The helper calls once more. | You get a reference: note it. After sign-out the iPhone stays quiet. | Did it ring? |

**At your ear** the screen should go dark, and come back when you lower the phone. If it stays lit, mind your cheek and write it down.

**Not a fault yet:** the app doesn't ring once you leave it.

**If the call was to the test bench** (`tool/sip_bench`), the lead runs `tool/sip_bench/bench.sh gaps` after each call. It lists every silence over 0.3 seconds in each direction and fails a call over 0.5. Note the time of any silence you hear. If the bench doesn't list it, the sound reached the Wi-Fi on time and the fault is in the phone or the Wi-Fi.

## Part 2. Waits for the push service

Wait until the lead says the platform can send to iPhones. This part needs a release build, put on from the Mac, because the iPhone must be able to start the app by itself.

| # | Do this | What should happen | If not, also write down |
|---|---|---|---|
| 11 | **Closed and locked.** Swipe the app away and lock the phone. The helper calls. Slide to answer. | It rings within 8 seconds, and shows who is calling. Sound both ways. | When the helper dialled, and when it rang. |
| 12 | **Too late.** The helper hangs up as soon as your phone lights up. | The ringing stops. Nothing stays on screen. | What stayed, and for how long. |
| 13 | **Answered elsewhere.** The helper calls. Someone answers your desk phone. | The iPhone stops within 2 seconds. | How long it kept ringing. |
| 14 | **Voicemail notice.** Turn on notifications when Recents asks. Close the app. The helper leaves a voicemail. Tap the notice. | It says only "New voicemail", and opens your voicemail. | What it said, and where it opened. |
| 15 | **Signed out from the portal.** With the app closed, the lead signs this phone out. The helper calls. | "You've been signed out" shows. The iPhone stays quiet. | Did it ring or flash? |

The rest is in the [full handset script](../mobile-ios-handset-tests.md). Give your notes to the lead. They don't go in this repo.
