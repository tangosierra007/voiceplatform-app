# App Store listing (draft)

Adapted from the [Play listing](../listing.md). Nothing is uploaded. Limits are from Apple's [app information](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information/) and [version information](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/) pages. The counts were made by a script that reads the marked blocks on this page.

## Fields

| Field | Value |
|---|---|
| Bundle ID | `au.com.voiceplatform.app` |
| Devices | iPhone only ([IOS-27](../../ios/DECISIONS.md)). An iPad can still install it, in a phone-sized frame |
| Mac and Apple Vision Pro | **Turn both off.** See Availability |
| Primary language | English (Australia) |
| Category | Business. Second category: Productivity |
| Price | Free, no in-app purchases |
| Availability | Australia |
| Privacy policy URL | https://tangosierra007.github.io/voiceplatform-app/privacy/ |
| Support URL | **Needed.** See below |
| Marketing URL | Optional. Leave empty until the website has an app page |
| Copyright | As in the repo's NOTICE file |
| Content rights | No third-party content |
| Version release | Manual |

## Name (30 characters at most)

```text name
VoicePlatform
```

## Subtitle (30 characters at most)

```text subtitle
Your work phone on your mobile
```

## Promotional text (170 characters at most)

This can change at any time without a new version.

```text promotional
Make and take calls on your business number, wherever you are. You need a VoicePlatform account from your workplace to sign in.
```

## Keywords (100 bytes at most)

Apple already searches the app and company names, and doesn't allow other apps' or companies' names. The words in the subtitle aren't repeated.

```text keywords
business,voip,calls,softphone,pbx,extension,voicemail,desk,transfer,sms,office,dialler,colleagues
```

## Description (4,000 characters at most)

Plain text only: the App Store shows no bold or bullets of its own.

```text description
VoicePlatform puts your work phone on your mobile. Make and take calls on your business number, wherever you are, and your desk phone keeps working as it does today.

You need a VoicePlatform account from your workplace to sign in. Your administrator sets it up. There is nothing to buy in the app.

CALLS
- Calls ring your desk phone and the app together. Answer on whichever is closer.
- Answer from the lock screen, like any other call.
- Choose which of your work numbers people see when you call out.
- Transfer a call to a colleague, talk to them first if you like, or add a third person.
- Mute, keypad, speaker and hold.
- Calls are always encrypted between your phone and VoicePlatform. The app ends a call that isn't.

VOICEMAIL AND CALL HISTORY
- Play voicemail in the app, call back, and mark it heard. Your desk phone's message light goes off too.
- Record your voicemail greetings in the app.
- See who rang, who answered, and whether a missed caller has been called back.

COLLEAGUES
- See who is free, on a call or busy before you transfer.
- Search colleagues, shared contacts and your phone's own contacts. Your phone contacts stay on your phone.

TEXTS
- Send and read texts on your workplace's mobile lines, if it has them.

YOUR STATUS
- Set Do not disturb or Away, and see where your calls go when you don't answer.
- If you're allowed, open or close the office for the day.

EMERGENCY CALLS
Calls to 000, 112 and 106 are handed to your iPhone's own Phone app and never go through VoicePlatform. If your phone can't make mobile calls, use another phone.

PRIVACY
The app collects only what it needs to work, such as your work email to sign you in, your call records, and your phone's model and app version to manage your devices. Crash reports are cleaned on your phone before they're sent to servers we run ourselves. There are no ads and no tracking. The app never reads your location, and your phone's address book never leaves your phone. The privacy policy lists everything.

OPEN SOURCE
The source code is public at github.com/tangosierra007/voiceplatform-app.
```

Every line must be true of the build that goes to review. The lock screen and adding a person passed on an iPhone in December. Transfer still needs its handset test. Bluetooth and car audio are left out until somebody has tried them on an iPhone, and can come back with a later version.

## Support URL

Apple needs a page with real contact details, not just an email link. It goes beside the privacy page, with:
- "If your phone service isn't working, call your provider or your administrator first."
- support@voiceplatform.com.au.
- How to send call logs from Me, and a link to the policy's "How to request deletion of your data".
- "In an emergency, use your phone's own dialler."

## Age rating

Answers for Apple's [questionnaire](https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions/).

| Question | Answer | Why |
|---|---|---|
| Parental controls, age assurance | No | None |
| Unrestricted web access | No | No browser in the app |
| User-generated content | No | Apple means content spread widely. Texts are private |
| Social media | No | |
| **Messaging and chat** | **Yes** | People text and talk to each other through the app |
| Shared location | No | |
| Advertising | No | |
| Profanity, horror, alcohol, tobacco, drugs, dating | None | |
| Medical information, health topics | None | |
| Suggestive themes, sexual content, nudity | None | |
| Violence, weapons | None | |
| Gambling, simulated gambling, contests, loot boxes | None | |
| Age category and override | Not applicable | |

**Expected result: 4+.** Apple's table lists messaging and chat under 4+.

The Play form's "18 and over" is a target audience, which Apple doesn't ask for. An 18+ override isn't needed.

## Availability

**Australia.** The App Store goes by the country of a person's Apple account, so someone with an overseas account can't get the app.

**Turn off Mac and Apple Vision Pro.** Apple offers an iPhone app on [Macs with Apple silicon](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/manage-availability-of-iphone-and-ipad-apps-on-macs-with-apple-silicon/) and on [Vision Pro](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/manage-availability-of-iphone-and-ipad-apps-on-apple-vision-pro/) unless we untick it, under Pricing and Availability. We've tested neither.
