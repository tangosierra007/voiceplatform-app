# App Privacy answers (draft)

What to enter in App Store Connect, under App Privacy. It follows [data-safety.md](../data-safety.md), the app's code on 23 December 2026 and Apple's [App privacy details](https://developer.apple.com/app-store/app-privacy-details/).

- **When it's needed:** for the App Store listing. Apple's TestFlight pages don't list it as a step.
- **Keep three things the same:** these answers, `ios/Runner/PrivacyInfo.xcprivacy` in the app project, and the privacy policy.

## The first questions

| Question | Answer |
|---|---|
| Do you or your third-party partners collect data from this app? | **Yes** |
| Is any of it used to track people? | **No**, for every type. There are no ads, no analytics and no data brokers |
| Privacy policy URL | https://tangosierra007.github.io/voiceplatform-app/privacy/ |
| Privacy choices URL (optional) | Leave empty |

Apple counts data as collected when it leaves the phone and is kept for longer than it takes to serve the request. Data that stays on the phone isn't collected.

## Data types to select

The only purpose for every row is **App Functionality**. No row is used for tracking.

| Apple's type | What it is in our app | Linked to the person |
|---|---|---|
| Contact Info: **Email Address** | The work email typed at sign-in | Yes |
| Contact Info: **Phone Number** | A mobile or forwarding number typed in Me, When I don't answer | Yes |
| User Content: **Emails or Text Messages** | Texts sent and read on the workplace's mobile lines | Yes |
| User Content: **Audio Data** | Voicemail greetings recorded in the app. Live call audio passes through and the app doesn't record it | Yes |
| Identifiers: **User ID** | The account and calling identity the app signs in with, kept with sign-in and call records | Yes |
| Identifiers: **Device ID** | Apple's push tokens, our device id, and the phone's public sign-in key | Yes |
| Usage Data: **Other Usage Data** | Call records: numbers called and calling, times and lengths. Also which voicemails, missed calls and texts have been seen | Yes |
| Diagnostics: **Crash Data** | Error reports, cleaned on the phone, sent to a server we run | **No**, once the check below passes |
| Diagnostics: **Other Diagnostic Data** | Phone model and app version. The last call's log, only when the person taps Send call logs to support, with any licence refusal from the last 7 days. The log includes requests to the platform that failed, sign-in included: kind of request, time, how long it took and how it failed. Nothing typed, sent or received | Yes |
| Other Data: **Other Data Types** | IP address, status (available, do not disturb, away) and call handling settings | Yes |

### The three rows that were new on 22 December

- **Phone Number.** Apple says to name the specific type when the app asks for it in a field. Me asks for a mobile to ring and a number to forward to, and both are saved on the platform. The Play form has declared it since 22 December.
- **User ID.** Apple's definition covers an assigned account ID. The app sends one with its requests and calls, and records are kept under it. The Play form has it too.
- **Other Usage Data.** Apple's definition is any other data about activity in the app. Call records are kept. The Play form puts the same call history under Contacts.

`PrivacyInfo.xcprivacy` declares the same ten types as the table above, with the same answers. If one changes, change it there too.

**The voicemail PIN isn't declared.** No screen in the iPhone app asks for one. The Play form lists no type for it either: it calls the PIN a credential. When an iPhone screen asks for one, decide then whether it belongs under Other Data Types.

### Check before answering "not linked" for crash data

- **What the code does:** it removes the user (Apple's side puts its installation ID there), the server's and the phone's own names, and what stands for one copy of the app: `device_app_hash`, start times, exact storage, and the folder names in file paths. A test sends a report with all of it through the real pipeline.
- **Apple's side** sends nothing of its own. Every source of events and sessions there is off, and it passes our finished reports on as they are (read in sentry-cocoa 9.37.1).
- **The check that is left:** read the first test error an iPhone sends (handset item 12), and look for anything that stands for one phone.

## Data types to leave out

| Apple's type | Why |
|---|---|
| **Contacts** | Apple means the address book, which is read on the phone only and never sent. The Play form says Yes here, because Google counts call history as Contacts. Ours is under Other Usage Data. If someone calls or texts a contact, that number goes to the platform like any other, but not the name |
| Name, Physical Address, Other User Contact Info | The app doesn't ask for them. The person's name comes from the workplace's account |
| Precise and Coarse Location | Never read. The IP address isn't used to work out a place |
| Photos or Videos | The camera reads a sign-in QR code. The image stays on the phone |
| Customer Support | Call logs for support are under Other Diagnostic Data, so they aren't listed twice |
| Other User Content | The only free text people send is a text message, already listed |
| Search History | Searches in Contacts run on the phone |
| Browsing History, Advertising Data, Purchases, Financial Info | None |
| Product Interaction, Performance Data | No analytics, and performance reporting is off |
| Sensitive Info, Health and Fitness, Body, Surroundings | None. iOS does the Face ID check, and the app only gets yes or no |

## How Google's categories map to Apple's

| Play data safety form | Apple | Note |
|---|---|---|
| Email address | Email Address | Same |
| User IDs | User ID | Same |
| Phone number (mobile and forwarding numbers) | Phone Number | Same |
| Contacts (call history only) | Other Usage Data | Apple's Contacts is the address book, which never leaves the phone |
| Device or other IDs: push token, device id, device key | Device ID | The push tokens are Apple's, not Google's |
| Device or other IDs: IP address | Other Data Types | Apple says to declare an IP address by how it's used, and names location, device ID and diagnostics as examples. Ours connects calls and limits sign-in attempts. Device ID is declared with the same answers, so the label is right under either reading |
| Crash logs | Crash Data | Same |
| Diagnostics | Other Diagnostic Data | Same |
| Other in-app messages | Emails or Text Messages | Apple's type covers sender, recipient and contents |
| Voice or sound recordings | Audio Data | Same |
| Purposes: account management, fraud prevention | App Functionality | Apple's purpose includes signing in, security, preventing fraud and support |
| Purpose: Analytics, for crash logs and diagnostics | App Functionality | Apple puts fixing crashes here. Its Analytics means studying what people do, and we don't |
| Encrypted in transit | No such question | |
| Deletion on request | No such question | It belongs in the privacy policy |
| Optional or required | No such question | Apple's "optional disclosure" is narrow, and nothing here meets all of it |
| Shared with third parties | Partners' collection counts as ours | Apple delivers push. An email service delivers sign-in emails |

## The privacy policy

The policy must be easy to reach inside the app. The iPhone sign-in screen and Me both link to it (`PrivacyPolicyLink`).
