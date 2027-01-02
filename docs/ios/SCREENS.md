# iPhone screens: what is wrong before we have a handset

Found on 22 December 2026 by widget tests with the platform set to iOS (`test/ios_layout/`). Nothing here has been seen on an iPhone or in the simulator.

The listed faults are the ones the tests still allow. The rest are under [Fixed](#fixed).

## Faults, worst first

The number is a label, not a rank. "All" means every size drawn. SE is the iPhone SE (3rd gen), Duo is Apple's folding iPhone.

| # | Fault | Screens | Size and text | Where to fix it |
|---|---|---|---|---|
| S16 | A tap on the status bar doesn't scroll to the top | Recents, Colleagues, Me, When I don't answer | SE at 200% (the only size tried) | Lists with their own controller, or no `Scaffold` they belong to |
| S15 | The tab bar runs under a side inset | Every tab | Duo closed. **Uses a guessed inset**, see below | `vp_tab_bar.dart`: add the side insets |

Leaving Transfer by a swipe, or by Back on Android, takes the caller off hold as Cancel does. It doesn't when Transfer closes for a call to a colleague first or for another call ringing.

## Fixed

| # | Was | Now |
|---|---|---|
| S01 | Swipe back did nothing on a pushed page | iPhone has the system's own page. Call screens don't swipe. Android's pages still open with no animation |
| S02 | VoiceOver and TalkBack read and pressed the app behind the unlock screen | Only the logo and Unlock are there, on both. A call that rings uncovers the call screen |
| S05 | Banners a letter or two a line at large text | The buttons go under the words |
| S08 | No way to put the keyboard away | iPhone: a tap beside the field, or a scroll. Send keeps it up |
| S10 | Swipe back did nothing on a call's or contact's own page | The page follows the finger over the list |
| S11 | A field lost its name once typed in; the scanner's button had none | Both named |
| S12, Check your email | Back 24 x 27, Send again 20 high | Back is 48 x 48. Send again has a line of its own once the wait is over, 44 high (48 on Android). The countdown stays where the artboard has it: it isn't a button |
| S17 | Sheets and dialogs with no heading for VoiceOver | Each title is one |
| S14 | Stretched on an open folding iPhone | Centred at phone width, iPhone only |
| S03 | Call controls and keys below the fold | On a short screen the gaps, the avatar and the keys give up height together (`VpFitColumn`), so all of them show at 100%. Hang up and Call are pinned below the part that scrolls, so nothing moves them |
| S04 | The caller's name below the fold at 200% | Name, Decline, To voicemail and Answer all show |
| S06 | Choices cut off the bottom of a sheet | Each sheet grows to the status bar, then scrolls |
| S07 | Dark status bar text on the ink screens | Light in both themes |
| S09 | State changes not read out | Calling, Ringing, Connected, On hold and Held by them are each said once. Opening the keypad or a sheet, or coming back to the call, doesn't repeat them |
| S12, calls only | Swap 39 high, Back to call 42 | Both 48 |
| S13, call screens, Basic licence and the Emergency and Microphone sheets | Words broken, tones cut | A word too wide for the screen shrinks. Tones stay on one line, which shrinks |
| S18 | Transfer overflowed with the keyboard up at 200% | The sheet scrolls. At large text its two buttons are one above the other |
| S19 | The picked row in the status, caller ID and audio sheets in the button orange, 2.98:1 in light mode | The darker orange for text, over 4.5:1 |
| S20 | Each choice under Do not disturb and Office hours read twice, and a caller's initials before the name | Each read once. The initials aren't read |
| S21 | Headings broken inside a word: "Turn on notifications?", "New message", "Update to keep calling" | A word too wide for the screen shrinks |
| S22 | With the camera off, Open Settings on the QR page 2 points into the home indicator, and under a side inset | Clear of both |
| S13, the rest | Words broken in the middle; the sign-out question cut | Names and titles shrink to a word too wide for their row, rows put the time under the name above 200%, and a question scrolls over its answers |
| S23 | A conversation, the QR scanner's message, Record greeting and Contacts in a low window ran off the screen at large text | Each scrolls or shrinks. The torch button is no longer under the message |
| S24 | Do not disturb, Office hours and Record greeting kept the light sheet when the phone went dark, 1.12:1 | They change with it |
| S25 | "Dark mode" read twice | Once |
| New | "Call 000 now" below the fold of the Emergency sheet on an iPhone SE at 200% | The button stays in view and only the words above it scroll |

At 200% on an iPhone SE some call controls still need a scroll. Hang up doesn't.

## Screen by screen, worst first

| Screen | Fails | Nothing found wrong in |
|---|---|---|
| Unlock | None | Overflow, tap targets |
| Transfer | None | Overflow, labels |
| In call, its keypad, two calls | None | Overflow, order for VoiceOver, blocked from swipe back |
| In call, answered and not here yet, and the note when it never came (IOS-75) | None | Everything drawn |
| Keypad | S15 | Labels, status bar, dark theme |
| Incoming | None | Overflow, tap targets, order for VoiceOver |
| Do not disturb, Office hours, Record greeting sheets | None | Labels |
| Check your email | None | Overflow, tap targets, field clear of the keyboard |
| Conversation, New message | None | Overflow, field and Send clear of the keyboard |
| When I don't answer | S16 | Overflow, Save clear of the keyboard |
| Colleagues, Teams, Phone contacts and their pages | S15, S16 | Overflow, labels |
| Recents, Voicemail, Call details | S15, S16 | Overflow, labels |
| Greeting, Recordings, Signed-in devices | S15 | Overflow, labels |
| Scan the QR code, and with the camera off | None left | Status bar, clear of the home indicator. The camera itself can't run in a test |
| Sign out, Delete voicemail | none | Overflow |
| Me | S15, S16 | Overflow, labels |
| Emergency, Microphone, Basic licence | None | Overflow, tap targets |
| Sign in, Signed out, Update and its words for updating by hand | None | Everything else |
| Turn on notifications, Microphone after a lost answer, "The app couldn't finish opening" | None | Everything drawn |
| Status sheet, Caller ID sheet, Open source licences | None on a phone | Everything drawn |

## What was drawn

| Device | Points | Safe area |
|---|---|---|
| iPhone SE (3rd gen) | 375 x 667 | Top 20 |
| iPhone 13 | 390 x 844 | [Top 47, bottom 34](https://useyourloaf.com/blog/iphone-13-screen-sizes/) |
| iPhone 16 Pro | 402 x 874 | [Top 62, bottom 34](https://useyourloaf.com/blog/iphone-16-screen-sizes/) |
| iPhone 16 Pro Max | 440 x 956 | The same |
| iPhone Duo closed | 466 x 678 | Guessed |
| iPhone Duo open | 669 x 951 | Guessed |

The iPhone Duo's sizes come from the pixels in Apple's [screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications), at 3x. Apple gives no safe area figures for it, only that the status bar and camera [sit at the side](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo). The tests use 60 points there as a stand-in.

**iPads were drawn in the first run only** (820 x 1180, both ways up). The app is now for iPhone only ([IOS-27](DECISIONS.md)), so an open iPhone Duo stands for every wide size. An iPad shows the app in a phone-sized frame, about as small as the iPhone SE.

Keyboard heights are estimates: Apple publishes none.

## Not covered

- **Artboards:** only the wide layout rule was checked (S14). Colours and spacing weren't compared again on iOS sizes.
- **Partly folded iPhone Duo:** the fold itself isn't tested.
- **Wording of iOS permission prompts:** it lives in `Info.plist`, not on a screen.

## Running the tests

- `flutter test test/ios_layout/behaviour_test.dart`: gestures, keyboard, status bar, VoiceOver.
- `flutter test test/ios_layout/layout_test.dart`: every screen at seven combinations of size, text and theme. Tagged `ios-layout`, because it takes minutes. Add `--dart-define=IOS_FULL=true` for every combination.
- `flutter test test/every_screen`: every screen and sheet on both platforms, scrolled from top to end at text up to 310% (200% on Android), narrow, split, sideways and with the keyboard up: what can't be reached, overlaps, is cut or broken, has no name, is read twice or is too faint. `--dart-define=EVERY=true` for every window, `--dart-define=LIST=true` to list the findings and not fail. What is left and why is in its `known.dart`.
- Known faults are in `known_faults.dart`. A new one fails the run. A fixed one prints a line asking for its entry to be removed.
