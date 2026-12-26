# Screenshots (plan)

Sizes are from Apple's [screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/), read on 22 December 2026. Not needed for internal testing.

## Sizes to make

| Set | Pixels, portrait | Needed? | Make it on |
|---|---|---|---|
| iPhone, medium | 1206 x 2622 (or 1179 x 2556) | **Required** | iPhone 18 Pro simulator |
| iPhone, large | 1320 x 2868 (or 1290 x 2796, 1260 x 2736) | Required, unless a 1284 x 2778 or 1242 x 2688 set is given | iPhone 18 Pro Max simulator |
| iPhone Duo, outer and inner | 1398 x 2034 and 2007 x 2853 | **Required from April 2027** for an app built with the iOS 27.1 SDK or later. Ours is built with Xcode 27 | iPhone Duo simulator |

- 1 to 10 for each size, as PNG or JPEG, with no transparency.
- Apple scales down for smaller phones.
- **No iPad set.** The app is for iPhone only ([IOS-27](../../ios/DECISIONS.md)), so none is needed.
- The app's wide layout already suits the Duo's inner display.

**The golden images can't be uploaded.** They're 780 x 1688, which matches no accepted size, and have no status bar. An iPhone 13 doesn't make a required size either. Use the simulator with the mock server.

## Screens, in order

The first few matter most, because they show in search results.

| # | Screen | Golden to match | Caption |
|---|---|---|---|
| 1 | In a call | `in_call_light` | Your work calls, on your mobile |
| 2 | Keypad, with the number to show | `keypad_light` | Call from your business number |
| 3 | Recents | `recents_light` | See who rang and who answered |
| 4 | Contacts, with status | `contacts_light` | Know who's free before you transfer |
| 5 | Transfer | `transfer_light` | Talk first, or send it straight through |
| 6 | Voicemail, dark | `voicemail_dark` | Play voicemail and call back |
| 7 | Messages | `messages_light` | Text from your workplace's mobile line |
| 8 | Me | `me_light` | Choose where your calls go |

**For the Duo's inner display:** Recents with a call open beside it, Contacts, and Messages (`recents_wide`, `contacts_wide`, `messages_wide`).

**Leave out:**
- Sign-in, update and error screens. Apple wants the app in use, not a login page (2.3.3).
- The Basic plan screen.
- The emergency sheet.
- Our own incoming call screen, unless it matches what people see. On a locked iPhone they see Apple's.

## Fix the sample data first

Found in the golden images and `tool/mock_server/fixtures.dart`:

| Screen | Problem | Change |
|---|---|---|
| Me | Shows "This Pixel 8, Windows PC". Other phones' names aren't allowed (2.3.10) | "This iPhone" and a desk phone |
| Thread | Names a Yealink model, another company's product | "Same model as your current ones?" |
| Thread | Shows a price. Metadata shouldn't include prices (2.3.7) | Take the price out. This plan uses the Messages list, not the thread |
| Messages list | Has the "WhatsApp, coming later" card: another app's name, and a feature that isn't there | Take the picture without it. If the card is still in the app, leave Messages out |
| Messages list | One row says "Sent a picture message (not shown yet)" | Use a plain text message |

These fixtures drive the golden tests, so use separate store data rather than changing them.

## Rules for every picture

- Demo Co, made-up people, and ACMA's fictional numbers only. No 13 number, not even the test one.
- Real screens from the build under review, with nothing drawn on that the app doesn't do.
- 9:41, full signal and full battery, set with `xcrun simctl status_bar`.
- No Android screens, Play badge or other phone in the picture.
- Captions in plain Australian English, large enough to read in search results.
- Before upload: a second person reads every name, number and word at full size.
