# What has been proven on a real iPhone

As of 25 December 2026. The tables come from one iPhone on the cable, with development builds and calls to our own test bench on the same Wi-Fi. Different builds were used, so a result here isn't a promise about the newest one. A TestFlight build has been on an iPhone since 24 December, and calls in and out with it on our test platform had good sound on 25 December. How the hands-free tests work is in [HANDSET_UI_TESTS.md](HANDSET_UI_TESTS.md).

**"Sound" on this page means packets counted at the bench and in the app,** unless it says that a person listened.

## Proven

| What | How far |
|---|---|
| Calls out and in | Connected, with sound both ways |
| Encryption | SRTP both ways, Opus, and no unencrypted packet |
| Ringing | With the app open |
| Answer, Decline, Hold & Accept | Pressed on iOS's incoming call screen |
| The caller gives up | The ringing stops |
| Sign in, refresh, sign out | The server accepted the phone's signature each time |
| Speaker on and off | 80 switches in 5 calls with no crash, after the fix to the log service. Before it, the app crashed on the first |
| The echo call, hands-free | Passed, speaker on and off included |
| A call in the background | 60 seconds on the Home Screen |
| A second call from the same number | It rings. Before the fix the caller heard busy |
| Swap, hold, resume, mute | From our own screens |
| How a second call sounds after "Hold & Accept" | A person listened, on the earpiece and the speaker ([IOS-70](DECISIONS.md)) |

**First sound from the iPhone after the answer:** 0.2 to 0.4 s on most calls, and 0.6 s on some. On a second call it was 0.5 to 0.6 s, and is about 0.35 s since the change in [IOS-70](DECISIONS.md). Where the time goes is in [IOS-58](DECISIONS.md).

## Not proven

| What | Why not yet |
|---|---|
| Push, and ringing with the app closed or the phone locked | Needs the platform to send pushes to iPhones |
| The buttons on Apple's call screen during a call: Mute, Hold, Swap, Speaker, Keypad, End | The hands-free tests can't reach that screen. Needs a person |
| Merge on iOS's screen | The same |
| How held, merged and transferred calls sound | Needs a person to listen, at both ends |
| Bluetooth | Not tried |
| A mobile call during ours | Not tried |
| CarPlay | Not tried |
| Wi-Fi to mobile data and back, in a call and between calls | Needs a person, and a platform the phone can reach over mobile data (C17, C18) |
| A Focus, such as Do Not Disturb | Not tried |

What a person should do for each is in the [first hour with a phone](FIRST_PHONE_SESSION.md) and the [full handset script](../mobile-ios-handset-tests.md).

When a check passes or fails on an iPhone, change its row here. Leave out addresses, names, phone numbers and device ids.
