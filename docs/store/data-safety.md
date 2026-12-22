# Play data safety form (answers as entered in Play Console)

Draft for task 5.4, following spec 22 (Play data safety) and `privacy-policy.md`.

Brought into line on 22 Dec 2026 with the form as filled in Play Console that evening and submitted with TJ's approval:
- TJ's answers of 20:55: Phone number, User IDs and Contacts are now declared (collected, not shared).
- Three choices made while filling in the form: no account creation in the app, the privacy policy page as the data-deletion link, and Analytics added as a purpose for Crash logs and Diagnostics.

Checked again against what planning entered in Play Console, finished at 22:15 on 22 Dec:
- Contacts: collected, required.
- Device or other IDs: Fraud prevention, security and compliance is a purpose.

Nothing goes to Google's review until it is sent from Publishing overview. The other App content answers are in `declarations.md`.

## Overview questions

| Question | Answer |
| --- | --- |
| Does the app collect or share any of the required user data types? | Yes |
| Is all user data collected by the app encrypted in transit? | **Yes.** Call audio always uses SRTP: it is mandatory on every app call (APP13), and the app refuses or ends a call that would carry plain RTP. SIP signalling uses TLS; the API and GlitchTip use HTTPS. |
| Account creation | **"My app does not allow users to create an account".** Accounts come through the user's employment: the workplace's administrator creates them (enterprise accounts), and there is no sign-up in the app (`reviewer-notes.md`). |
| Do you provide a way for users to request that their data is deleted? | **Yes.** Users ask their workplace's administrator, their phone provider or VoicePlatform support, and the data is deleted within 30 days. The steps are in the privacy policy, under "How to request deletion of your data". |
| Data deletion link | **The privacy policy page:** the published copy of `privacy-policy.md` (its link is in `listing.md`). Google expects the page this link opens to show the deletion steps. So the published page must carry the "How to request deletion of your data" section before the form goes to review. |

## Data types

"Collected" means it leaves the phone. Nothing is "shared" in Play's sense: GlitchTip is self-hosted, and FCM and the email delivery service are service providers acting for us.

| Category | Data type | Collected | Shared | Optional | Purposes | Processed ephemerally |
| --- | --- | --- | --- | --- | --- | --- |
| Personal info | Email address | Yes | No | No (needed to sign in) | App functionality, Account management | No |
| Personal info | User IDs (the account's sign-in token on every request; the server's device id on sign-in refresh) | Yes | No | No | App functionality, Account management | No |
| Personal info | Phone number (the mobile and forwarding numbers on "When I don't answer", only if the user fills them in) | Yes | No | Yes (sent only if the user fills them in; a blank field clears it) | App functionality | No |
| Personal info | Name, address, other | No | | | | |
| Device or other IDs | Device or other IDs (FCM push token, device id) | Yes | No | No | App functionality (incoming calls), Fraud prevention, security and compliance | No |
| Device or other IDs | IP address (stored with sign-in requests and call records) | Yes | No | No | App functionality (connecting calls), Fraud prevention, security and compliance (limiting repeated sign-in attempts) | No |
| App info and performance | Crash logs | Yes | No | No (users can't turn it off; scrubbed on the device) | App functionality (fixing faults), Analytics (see the note below) | No |
| App info and performance | Diagnostics (device model, app version; call logs only when the user taps Send) | Yes | No | Device model and version: No. Call logs: Yes | App functionality, Analytics (see the note below), Account management (device list) | No |
| App info and performance | Other app performance data | No | | | | |
| Messages | Other in-app messages (SMS the user sends and reads on the workplace's lines) | Yes | No | Yes (only with an SMS line) | App functionality | No |
| Messages | Emails, SMS or MMS from the phone | No | | | | |
| Audio | Voice or sound recordings (voicemail greetings the user records, and call audio) | Yes | No | No | App functionality | No (greetings are stored). Note: call audio is processed in transit only; it passes through our servers to the other party, isn't end-to-end encrypted, and isn't stored by the app. |
| Contacts | Contacts (call history: each number the user calls or texts, kept with its time and duration in call history and message threads) | Yes | No | No | App functionality | No. The phone's address book itself is read on the device only and never sent (APP12). |
| Location | Approximate or precise | No | | | | |
| Photos and videos | Photos | No (QR scan stays on the device) | | | | |
| Financial info, Health and fitness, Calendar, Web browsing, Files and docs | All | No | | | | |
| App activity | App interactions, search history, installed apps, other actions | No | | | | |

Notes:
- **Phone number:** "When I don't answer" in Me sends the user's mobile and forwarding numbers to the platform, which keeps them. A blank field is sent as empty and clears the number.
- **User IDs:** every request carries the account's sign-in token, and sign-in refresh sends the server's device id. Both tie the user to their account.
- **Contacts:** Play's Contacts type includes call history. The address book never leaves the phone, but every number the user calls or texts reaches the platform and is kept in call history (number, time, duration) and message threads. This was TJ's choice, made on 22 Dec.
- **Analytics (Crash logs and Diagnostics):** added while filling in the form, because Google's definition of Analytics includes diagnosing crashes. Here it means finding and fixing faults only. The app has no analytics library, no ads and no tracking.

## Security practices section

- Data is encrypted in transit: Yes (call audio SRTP, mandatory, APP13; signalling TLS; API and GlitchTip HTTPS).
- Users can request that their data be deleted: Yes (the link is the privacy policy page, above).
- Independent security review: No.
- Committed to the Play Families policy: Not applicable (not for children).
