# VoicePlatform app privacy policy

<!--
FOR TJ'S APPROVAL (task 3346, 22 Dec 2026). Not published yet: the public page (gh-pages, privacy/index.html) still shows the 4 November text until TJ approves this and it is published.
What changed: rows for the account you sign in with, the mobile and forwarding numbers, and the numbers you call or text (Play Data safety: User IDs, Phone number, Contacts); the contacts wording; a keeping period for the mobile and forwarding numbers; and a new "How to request deletion of your data" section, which the Play data-deletion link (this page) must show.
New promises for TJ to check: we check a deletion request with the workplace before deleting; we tell the person by email when it's done; the "Delete my data" subject line; texts, call history and call recordings on the workplace's lines are the workplace's to delete early.
Task 3454 (23 Dec): the default keeping periods for call recordings, voicemail messages and texts now match the platform's (decisions 130, 280 and 316, TJ's); the device key, the voicemail PIN and the audit record of account actions are added.
When publishing: replace the date placeholder below with the publishing date, and delete this comment.
-->

Last updated: [date TJ approves this update]

This policy covers the VoicePlatform app for Android (package `au.com.voiceplatform.app`), published by VoicePlatform ("we"). It explains what the app collects, why, how long it's kept, and what the app never collects. Your workplace's VoicePlatform account (calls, voicemail, call history, texts) is run for your workplace under its agreement with its phone provider; ask your administrator about that account.

## What the app collects

| What | Why | Where it goes |
| --- | --- | --- |
| Your work email address | To sign you in. You type it, or scan a sign-in code from the portal. | VoicePlatform's servers, and the email service that delivers your sign-in email. |
| The account you sign in with | To keep you signed in, and to tie your calls, texts, greetings and devices to your workplace's account. The app sends a sign-in token with each request, and a device identifier when it renews your sign-in. At sign-in it also sends the public half of a key it keeps in your phone's secure storage, so only your phone can renew your sign-in. | VoicePlatform's servers. |
| Mobile and forwarding numbers you enter | Only if you fill them in under "When I don't answer" in Me, so calls you don't answer can ring your mobile or go to another number. Clearing a field removes the number. | VoicePlatform's servers, with your workplace's account. |
| Numbers you call or text, and numbers that call or text you | To connect your calls and texts. Each number is kept in your call history (with the time and length of the call) and in your message threads, which you can see in the app. | Your workplace's account on VoicePlatform, and the phone carriers that connect calls and texts outside your workplace. |
| Your status, caller ID and call handling choices, and what you've seen or deleted | So colleagues see your status (Available, Do not disturb or Away), your calls show the caller ID you pick, calls ring the way you set under "When I don't answer" and any office hours you may change, and missed calls, voicemail and texts stay marked as seen, read or deleted on all your devices. | Your workplace's account on VoicePlatform. Colleagues in your workplace can see your status. |
| Your phone's model and the app version | To show your signed-in devices in the app and the portal, and to tell you when an update is needed. | VoicePlatform's servers. |
| Your phone's internet (IP) address | To connect your calls, and to limit repeated sign-in attempts. | VoicePlatform's servers, where it's kept with your sign-in requests for a short time, with your call records, and in our record of account actions such as signing in. Our phone system also keeps it while your phone is registered to take calls. |
| A push token from Google Firebase Cloud Messaging | To wake the app when a call or text comes in. Push messages carry no names, numbers or message text. | VoicePlatform's servers and Google, which delivers the push. |
| Crash and error reports | To find and fix faults. Each report is cleaned on your phone before it's sent: passwords, sign-in codes, tokens, email addresses, phone numbers and anything from your phone's contacts are removed. Short numbers such as internal extensions, internet addresses in error messages, and names that aren't in your phone's contacts (such as colleagues' names) can remain. A report also carries technical details such as your phone's model, its Android version and the app version. No screenshots are included and no IP address is attached. | A crash reporting server we run ourselves (GlitchTip), not a third-party service. |
| Call logs you choose to send | Only when you tap "Send call logs to support". The log of your last call is cleaned on your phone the same way, then cleaned again on our servers. The log also carries any licence refusals from the last 7 days: the time, the refusal code and the app version, nothing else. | VoicePlatform's servers, seen by platform and reseller support for your workplace. |
| Voicemail greetings you record | So callers hear your greeting. | Your workplace's voicemail on VoicePlatform. |
| A voicemail PIN, if you change it in the app | To protect your voicemail box. | Your workplace's voicemail on VoicePlatform, stored as a hash, never as the PIN itself. |
| Texts you send and read | To send and show texts on your workplace's mobile line. | Your workplace's account on VoicePlatform, like texts sent from the portal. |
| Your voice during a call | To carry the call to the other person. | Passes through VoicePlatform's servers while the call is in progress. It isn't end-to-end encrypted, and the app doesn't record or store it. |

## What the app never collects

- Your phone's address book. The app reads your contacts on your phone, only after you allow it, to show names. They are never sent to us, to crash reports, to call logs or to push messages. If you call or text someone in your contacts, their number is kept in your call history like any other number you call or text (see "Numbers you call or text" above), but their name and the rest of your contacts stay on your phone.
- Your location.
- Recordings of your calls. The app doesn't record calls. If your workplace records calls, that happens on its phone system, not in the app. If your account allows it, you can play your own recordings in the app; they aren't saved on your phone.
- The content of messages, other than the texts you send and read through your workplace's SMS service.
- Photos. The camera is used only to scan a sign-in code, and the image stays on your phone.
- Advertising identifiers. There are no ads and no analytics or tracking.

## Permissions

The app asks for the microphone once after you sign in, so your first call has sound, and again when a call starts or you record a voicemail greeting if you didn't allow it then. It asks for the camera when you tap to scan a sign-in code, and for your contacts when you first open the phone contacts tab. Refusing any of them leaves the rest of the app working. It also uses notifications, Bluetooth for headsets and car audio, and Android's calling service to show incoming calls. After your phone restarts or the app updates, it briefly connects to VoicePlatform so calls keep reaching you.

You can choose to unlock the app with your fingerprint, face or screen lock. It's off by default. Android does that check, and the app never sees your fingerprint or face.

## Sharing

We don't sell your data or share it for advertising. Google delivers push messages, and an email service delivers sign-in emails. Calls and texts to people outside your workplace pass through the phone carriers that connect them. Your workplace's administrators and its phone provider can see your workplace's account. Nothing else is shared with third parties, except where the law requires it.

## How long we keep it

- Call and billing records: up to 10 years.
- Call recordings, if your workplace records calls: 365 days by default. Your workplace can choose a different period.
- Voicemail messages: 60 days by default. Your workplace can choose a different period.
- Texts: 365 days by default. Your workplace can choose a different period.
- Our record of account actions, such as signing in: 2 years, then archived for 7 years.
- Crash reports: 90 days.
- Call logs you send to support: 30 days.
- Mobile and forwarding numbers you enter: until you clear them, or your account is deleted.
- Your phone's contacts: we keep none, because they never leave your phone.

## Security

Everything the app sends travels encrypted. Sign-in, data and call setup use TLS, and your voice uses SRTP. The app refuses a call offered without it, and ends any call whose sound isn't encrypted this way.

When you sign out, or an administrator signs your phone out, the app deletes your sign-in details, its settings, its call logs and any crash reports still waiting to be sent. Two things can stay on the phone: the calling library's own list of recent calls (the numbers, times and lengths), until the app is updated with a fix for this or removed; and, if your workplace's licence refused the app, a note of that refusal (the time, the refusal code and the app version) for up to 7 days.

## Your choices

- You can sign out at any time in Me. Your administrator can also sign your phone out from the portal.
- You can clear your mobile and forwarding numbers in Me, under "When I don't answer", and delete your voicemail greetings in the app.
- To ask about data held for your account, or to have it deleted, follow the steps below.

## How to request deletion of your data

Your VoicePlatform account is set up by your workplace, so there's no delete button in the app. To have your data deleted:

1. **Ask one of these,** whichever is easiest for you:
   - your workplace's administrator for VoicePlatform, who passes the request to us;
   - your phone provider (the business that supplies your workplace's phone service);
   - VoicePlatform support, by email to the address under "Contact" below, with the subject "Delete my data".
2. **Tell us who you are.** Give your name, your work email address (the one you sign in with) and your workplace's name. If you email us, send it from that work email address if you can. We check the request with your workplace before we delete anything, so no one else can delete your data.
3. **We delete it within 30 days of your request.** That covers:
   - your sign-in details, your signed-in devices and their push tokens;
   - the mobile and forwarding numbers you entered;
   - your voicemail greetings and voicemail messages;
   - call logs you sent to support.

   Your account is closed, so you can no longer sign in to the app.
4. **We tell you when it's done,** by email to the address you sign in with, or through whoever passed on your request.

**What we keep:**
- Call and billing records, for up to the 10 years listed under "How long we keep it".
- Texts, call history and call recordings on your workplace's lines belong to your workplace's account. Your workplace decides whether they're deleted early; otherwise they go at the end of the periods listed above.
- Anything else the law requires us to keep.
- Crash reports carry no account details, so we can't find them by account. They're deleted after 90 days.
- Copies of deleted data can stay in our backups for a limited time.

## Children

The app is for workplace accounts and is not meant for children.

## Changes

We'll update this page when the app changes what it collects, and change the date at the top.

## Contact

VoicePlatform, support@voiceplatform.com.au, 574 Plummer Street, Port Melbourne VIC 3207.

## Complaints

If you have a complaint about how we handle your information, contact us first at support@voiceplatform.com.au. If it isn't resolved, you can complain to the Office of the Australian Information Commissioner at oaic.gov.au.

Questions about your account, or about data your provider holds, are best sent to your provider.
