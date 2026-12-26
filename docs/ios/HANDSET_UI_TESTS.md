# Calls on a real iPhone, with nobody touching it

UI tests that make real calls between an iPhone on the cable and the test bench on this Mac (`tool/sip_bench`). They press the buttons themselves, also Apple's Accept and Decline.

```
tool/ios/handset_ui.sh --check          # the tools and the phone; changes nothing
tool/ios/handset_ui.sh echo             # test 1
tool/ios/handset_ui.sh                  # all seven, about 20 minutes
tool/ios/handset_ui.sh --no-build two   # again, without building
```

| # | Name | What it does |
|---|---|---|
| 1 | `echo` | Fresh install. Allows iOS's questions and writes them down. Calls 720 for 40 s, speaker on at 10 s, off at 25 s |
| 2 | `answer` | Rung with the app open. Answered on Apple's banner, 10 s, ended through iOS |
| 3 | `decline` | Declined on Apple's screen |
| 4 | `cancel` | The caller gives up after 8 s |
| 5 | `mute` | Mute and hold, through iOS and in the app in turn. Each must follow the other |
| 6 | `two` | A second call: hold and answer on Apple's banner, swap through iOS and back in the app, end one each way |
| 7 | `background` | 60 s on the Home Screen with a call up |

`timing` runs only when asked for, and takes about 6 minutes: `tool/ios/handset_ui.sh --voice timing`. It measures the first sound of a second call (IOS-70).

- One call stays up. A second is answered with "Hold & Accept" and ended, ten times. The ninth is also swapped, and the tenth comes while the first is on the speaker. An eleventh caller hangs up 0.2 s after the answer.
- **It fails** when a first sound takes over 0.8 s, when there is none, or when the microphone sends only silence.
- **The table in the report** also has what doesn't fail it. "Told early" should be 11 and "Unit made twice" 0. "Put right" above 0 means that `EngineEarlyClose` had to go back to the old way: look in the app's log for `early close:`.

## Why Apple's in-call buttons aren't pressed

While a call rings, the tests press Apple's own Accept and Decline. Once it is answered, no test can get Apple's call screen in front:

- **iOS opens our app instead.** Apple's engineers say this is the default when a call is accepted from the banner, with no way to prevent it ([forum](https://developer.apple.com/forums/thread/810724)), and that CallKit shows no call screen while the app is in front, by design ([forum](https://developer.apple.com/forums/thread/844750)). Seen on our iPhone too: the screen's buttons exist but can't be tapped.
- **Opening the banner first**, or full screen in the Phone settings, only changes how it rings.
- **The way back from the Home Screen** was tried on the iPhone and failed. It has no Dynamic Island. We found nothing that makes Control Centre a dependable way, and it is outside what the tests may touch.
- **Answering on the lock screen** does show it, but is ruled out. A test can lock the phone only with a private call (`pressLockButton`). That would be acceptable in a test, never in an app. But nothing can type the passcode, so every later test would wait for the owner.

So `CallKitActions.swift`, in the test app only, asks iOS for the same actions with `CXCallController`: mute, hold, swap and end. iOS performs them through our `CXProvider` whoever asked ([WWDC 2016](https://developer.apple.com/videos/play/wwdc2016/230/)), and the plugin doesn't know of the request, so it takes it for a press on Apple's screen.

**What that doesn't prove, for a person to check once on a locked phone:**
- Apple's Mute, Hold, Swap and End buttons are there, and enabled.
- Apple's Mute lights up when ours is used. iOS tells an app whether a call is on hold, which the tests compare, but not whether it shows it as muted.

## Before the first run

- **The iPhone:** unlocked, Auto-Lock on Never, Developer Mode on, on the same Wi-Fi as the Mac.
- **Enable UI Automation** (Settings, Developer) must be on, or iOS may ask for the passcode the first time. Only the phone's owner does either.
- **Signing:** as for the app (`ios/README.md`). The tests have a runner app with its own ID. If the build finds no profile for it, `--allow-signing` lets Xcode make one at Apple.
- The Mac may ask to let Python accept connections.

## What the tests may touch

It is somebody's own phone, so the limits are in the code (`Safety.swift`, `Phone.swift`), and `test/ios_project_test.dart` checks them.

- **Dialling:** 720 only, checked before every dial in the test and again in the app, which refuses emergency numbers first and any account that isn't the bench's. There is no way to type a number and no link is opened.
- **Three places:** our test app, iOS's questions about it, and the ringing call. `background` goes to the Home Screen and touches nothing there.
- **Through iOS:** mute, hold and end, for the test app's own calls only. It never makes or answers a call that way.
- **A private call or message:** a call is answered or declined only under the bench's caller name (`VP Bench A` or `B`). Any other call or question is left alone, its words aren't written down, and the run stops.
- **Pictures:** after a failure, one of our app, and only when nothing lies on top. Xcode's own screenshots, recordings and phone diagnostics are off.
- **The end:** each test ends its calls. If it can't, it closes the app, and the bench ends what is left. The bench closes with the script, also after a failure, and by itself after at most an hour.

## Results

`build/handset_ui/<time>/report.md`, with a folder for each test: Xcode's log, the bench's facts, the app's events and its own scrubbed call log. The script searches them all for the bench's password. The logs have the phone's ID and local addresses, so they stay on the Mac. What has passed so far is in [HANDSET_RESULTS.md](HANDSET_RESULTS.md).

- **CALL FAILED** means the app or the call did something wrong. **test failed** means the test couldn't press or see something; what the bench saw of its calls is listed, so you can tell they were fine. **stopped** means something on the phone nobody planned for.
- **A pass needs both halves:** what the phone showed, and what the bench saw (who ended it, SRTP, packets both ways, hold).
- **Gaps** come from `bench.sh gaps` and from the app's call log. A bench without that command gives packet counts only.
- **Sound means packets.** No test hears what the phone plays, and nobody speaks unless you add `--voice`, which uses the Mac's loudspeaker.

## When a button isn't found

Apple's words differ between iOS versions. The report lists the buttons Apple's screen had; add the new words to `CallButton` in `Safety.swift`. Never add one that ends another call to answer, or one that leads to another app.
