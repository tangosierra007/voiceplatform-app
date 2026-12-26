# SIP test bench

A SIP server on this computer's loopback, so the app can register and make real encrypted calls in the iPhone simulator with no lab network. It has no route to any carrier or any other network, and nothing listens outside `127.0.0.1`. The one exception is the supervised phone test below, which you have to ask for.

## How it works

```
app (simulator) --TLS 5061--> relay (Python, standard library) --TLS 5071--> FreeSWITCH
       \--------SRTP, UDP---------/                 \----SRTP, UDP 16384-16483----/
```

- **FreeSWITCH** does the SIP and media: digest auth, registrar, SRTP, codecs, hold, transfer. It is the platform's own media server, there is a ready-made build for Apple silicon, and it starts and stops as one process. Docker isn't needed.
- **The relay** passes the app's SIP through. It keeps the scrubbed trace, refuses emergency numbers before FreeSWITCH sees them, and makes the faults a healthy server never makes (a re-INVITE that drops SRTP, a late offer, a plain RTP answer). It also carries the media, still encrypted, and times it (see Gaps in the sound). It needs Python 3.11 or later and `openssl`, nothing else.

## Start and stop

```
tool/sip_bench/bench.sh up               # in the background; returns when ready
tool/sip_bench/bench.sh up --foreground  # stays in front, stops cleanly on SIGTERM or Ctrl-C
tool/sip_bench/bench.sh status           # signs in once itself, then registrations, calls, failures
tool/sip_bench/bench.sh trace            # the scrubbed SIP; --follow, --json
tool/sip_bench/bench.sh calls            # every call's facts as JSON
tool/sip_bench/bench.sh gaps             # silences in the last answered call, in plain words
tool/sip_bench/bench.sh down             # exits 3 if an emergency number reached the bench
tool/sip_bench/bench.sh down --wipe      # also deletes the certificates and logs
```

`up` and `status` do what an app does: a TLS connection checked against the bench's CA and the name `localhost`, then a REGISTER with digest. An open port alone isn't taken as working. `status` exits 0 when all is well, 1 after a failure and 3 after an emergency number.

### Where FreeSWITCH is

The bench never installs anything. It looks for a folder with `bin/freeswitch`, `lib/freeswitch/mod` and `share/freeswitch` in it:

1. `VP_SIP_BENCH_FREESWITCH`, if set: that folder, or `opt/freeswitch` inside it;
2. on macOS, `~/dev/freeswitch/opt/freeswitch`, a copy of the bench's own, kept apart from Homebrew;
3. `opt/freeswitch` in Homebrew's usual folders. Don't run `brew install freeswitch` on a Mac whose Homebrew is used for other work: it upgrades packages that work depends on.

`VP_SIP_BENCH_COMMAND` replaces the program itself (the folder options are added after it). The bench passes FreeSWITCH every folder and one configuration file of its own, and loads only the modules it uses, so nothing in FreeSWITCH's own `etc` is read or changed.

`engine.lock.json` pins the version and the SHA-256 of Homebrew's packages. `up` refuses another version unless you add `--any-engine`. `status` says whether the package's digest was checked too, or only the version, as with a copy unpacked by hand.

### Ready

When it is ready it writes `run/ready.json` (removed on stop) and, with `--foreground`, prints the same JSON on one line after `BENCH READY `:

```json
{
  "version": 1,
  "pid": 4242,
  "sipHost": "localhost",
  "sipTlsPort": 5061,
  "outboundProxy": "sip:localhost:5061;transport=tls",
  "sipDomain": "bench.voiceplatform.test",
  "controlUrl": "http://127.0.0.1:5069",
  "controlPort": 5069,
  "caFile": "/.../tool/sip_bench/run/ca.pem",
  "usersFile": "/.../tool/sip_bench/run/users.json",
  "traceFile": "/.../tool/sip_bench/run/trace.log",
  "phone": null
}
```

The server certificate and its throwaway CA are made at the first `up` and last 90 days, so the app doesn't need a new build each time. The CA's key is deleted as soon as it has signed. `down --wipe` means a new CA at the next `up`, and a new app build.

The server certificate is valid for `localhost` and `127.0.0.1`. Set `VP_SIP_BENCH_DIR` to keep `run/` somewhere else, and `VP_SIP_BENCH_PORT` or `VP_SIP_BENCH_CONTROL_PORT` to move a port. The bench also uses the ports 10 and 11 above the SIP one, and for sound ports from 20000 to 39999: the app's own come from 49152 up.

## Build the app to trust it

Debug builds only; release and profile builds ignore it.

```
flutter run -d <simulator> --dart-define=VP_ENGINE=linphone "$(tool/sip_bench/bench.sh ca-define)"
```

`ca-define` prints `--dart-define=VP_TEST_CA_B64=<base64 of run/ca.pem>`. It holds a certificate only, never a key. By hand on macOS it is `base64 -i tool/sip_bench/run/ca.pem` (there is no `-w0` there). On iOS, `tool/ios/debug_info_plist.sh` puts the define in the debug app's Info.plist and `LinphoneEngine.swift` adds it to liblinphone's own roots.

The app must register with the `outboundProxy` and `domain` from `users.json`.

## A real iPhone, for one supervised test

For a short test with someone watching. The Mac and the iPhone must be on the same Wi-Fi.

```
# 1. The Mac's address: ipconfig getifaddr en0   (en1 for Wi-Fi on a Mac mini)
#    The iPhone's: Settings, Wi-Fi, the (i) beside the network, IP Address
# 2. Build the app to trust this test's own CA. Nothing is opened yet.
tool/sip_bench/bench.sh ca-define --phone <Mac address>
# 3. Open it
tool/sip_bench/bench.sh up --phone <Mac address> --allow <iPhone address> --minutes 20
tool/sip_bench/bench.sh status
# 4. On the phone: dial 720, say something, hear it back a second later
tool/sip_bench/bench.sh ring app1 --delay 10
# 5. After each call: was there a silence, and on which side?
tool/sip_bench/bench.sh gaps
# 6. Close it. "gaps --all" still works afterwards, until the next "up"
tool/sip_bench/bench.sh down
```

- **Never dial an emergency number in this test.** The app hands those to the phone's own dialler, and on a real iPhone that is a real call.
- The bench opens the SIP TLS port, and the media ports of a call that is up, on that one address of the Mac. Only the iPhone's address gets an answer: any other is cut off before TLS or SIP is read, and its media packets are thrown away. A port scan can still see that the TLS port exists.
- FreeSWITCH and the control API stay on `127.0.0.1`. The relay carries the media, still encrypted. It keeps its loopback port too, for the bench's own check.
- Both addresses must be private ones (`10.x`, `172.16.x` to `172.31.x`, `192.168.x`). Without `--allow` it refuses to start.
- It stops by itself after `--minutes` (20 unless you say, 60 at most), counting any time the Mac sleeps. `down` stops it sooner, even if it has hung.
- The passwords are new, as at every `up`. The CA is the phone test's own (`run/phone/`), so the simulator build doesn't trust it and the other way round. It is made again if the Mac's address changes, and then the app needs a new build.
- The iPhone asks to allow the app to use the local network, and the Mac may ask to let Python accept connections. Both are needed.

## App users

`run/users.json` is made afresh at every `up`, readable by its owner only (0600). The passwords are random, are never printed and are not in the control API, the trace or the ready file. Field names match `SipAccount`:

```json
{
  "domain": "bench.voiceplatform.test",
  "outboundProxy": "sip:localhost:5061;transport=tls",
  "users": [
    {"name": "app1", "authUsername": "app1", "password": "...", "displayName": "Mia Chen",
     "instanceId": "urn:uuid:...", "expiresSeconds": 3600}
  ]
}
```

There are three: `app1`, `app2`, `app3`.

## Numbers to dial

Every short code also answers as the ACMA fictional number `(03) 5550 0` and the code: 701 is also `(03) 5550 0701` and `+61 3 5550 0701`. Any other number gets 404.

| Code | What happens |
|---|---|
| 701 | Echo: you hear yourself |
| 702 | Music |
| 703 | Rings, answers after 10 seconds |
| 704 | Rings and is never answered (the app gives up) |
| 705 | Busy (486) |
| 706 | Declined (603) |
| 707 | Answers, ends the call after 5 seconds |
| 708 | Answers and ends, then calls the app back in 5 seconds |
| 709 | Early media (183 with SRTP) for 4 seconds, then answers |
| 710 | Early media, then no answer (480 after 10 seconds) |
| 711 | No answer: rings 5 seconds, then 480 |
| 712 | Echo, G.722 only |
| 713 | Echo, PCMA only |
| 714 | Echo, PCMU only |
| 715 | Echo, Opus only |
| 716 | Collects keypad digits (RFC 4733), listed in the call's `dtmf` |
| 717 | Answers with `X-VP-Caller-Applied` set to the call's `X-VP-Caller-Id`, or `withheld` without one |
| 718 | Answers, puts you on hold after 3 seconds, resumes after 4 more |
| 719 | Transfer target: a steady tone |
| 720 | Say something and hear it back one second later |

Faults. The app must end or refuse every one of these:

| Code | What happens |
|---|---|
| 731 | 200 with plain RTP |
| 732 | 183 with plain RTP |
| 733 | Good SRTP, then after 3 seconds a re-INVITE without crypto |
| 734 | Good SRTP, then after 3 seconds a remote hold without crypto |
| 735 | The far end refuses the offer (488) |
| 736 | The far end sends the call on to 719 (302). The app must end it and call nobody |

## Ring the app

```
bench.sh ring app1                              # rings, plays music once answered
bench.sh ring app1 --script cancel --after 3    # caller hangs up before answer
bench.sh ring app1 --called +61355501201 --called-label "Sales group" \
   --also "Mia's desk phone" --also "Front desk DECT" --repeat 3 \
   --last-answered "Mia Chen" --last-answered-at 2026-10-27T03:15:00Z
bench.sh ring app1 --wait                       # waits for the end, prints the call's facts as JSON
```

`--from`, `--name` and `--anonymous` set the caller. `--header "X-VP-Repeat: abc"` sends a raw X-VP-* header, for malformed ones. `--after` is when the script acts, in seconds. `--delay 10` waits 10 seconds before it rings at all, time to put the phone down or lock it.

| Script | What the caller does |
|---|---|
| `answer` | Waits 30 seconds for an answer, plays music, ends the call `--after` seconds later (default 30) |
| `cancel` | Hangs up before answer, after `--after` seconds (default 3) |
| `elsewhere` | Another phone answers: CANCEL with `Reason: SIP;cause=200` |
| `hangup` | Ends the call `--after` seconds after the answer (default 3) |
| `hold` | Holds, then resumes 4 seconds later |
| `refer` | Sends REFER to 719 |
| `refer-replaces` | Sends REFER with Replaces, naming another call on the bench |
| `late-offer` | INVITE without SDP, SRTP answer in the ACK |
| `plain-offer` | Fault: the INVITE offers plain RTP. The app must refuse it (488) and not ring |
| `late-offer-plain` | Fault: INVITE without SDP, plain RTP answer in the ACK |
| `drop-srtp` | Fault: a re-INVITE without crypto |
| `hold-plain` | Fault: a remote hold without crypto |

## Gaps in the sound

`bench.sh gaps` tells the last answered call. `gaps out-2` tells one call, `--all` every answered call, `--json` the numbers. It exits 1 if a call fails.

```
out-1, app1 to 720, 42 s: FAIL (limit 0.5 s)
  To the phone: first sound 0.2 s after answer, 1 gap: 3.1 s at 24 s (nothing was sent). 46 packets a second, none lost.
  From the phone: first sound 0.1 s after answer, no gaps. 50 packets a second, none lost.
```

- A call fails when the first sound, or any gap, takes more than 0.5 seconds. Gaps over 0.3 seconds are listed. Times count from the answer (the 200 OK).
- "Nothing was sent" means the packet numbers carry on after the gap, so the sender stopped. "Packets lost on the way" means it kept sending. "New stream" means the sender started its media again (a new SSRC).
- **"Sound" here means packets passing the bench.** It can't tell silence from speech, or see what the phone plays. If you hear a silence that isn't listed, look inside the phone or at the Wi-Fi.
- While either side has the call on hold nothing is judged. A slow return from hold is a gap. Fault calls aren't judged.
- "The bench itself was held up" means this computer was too busy, so that gap isn't the app's.
- Only each packet's time, number and SSRC are read, which SRTP leaves in the clear. The relay has no keys, and none of the sound is kept for this.

## Control API

HTTP and JSON on `127.0.0.1` only. Errors are `{"error": "..."}` with a 4xx or 5xx status.

| Request | Answer |
|---|---|
| `GET /health` | `{"ok", "pid", "engine", "uptimeSeconds", "registrations", "activeCalls", "emergencyViolations", "violations", "phone"}`. A registration is `{"user", "instance", "pushParams", "transport", "expires", "at"}` |
| `GET /check` | Signs in as an app would: `{"tls": "TLSv1.3", "certificateDays": 89, "registration": 200}` |
| `POST /reset` | Ends every call and clears the calls, trace and violations. Registrations stay. `emergencyViolations` is never cleared: it fails the whole run |
| `POST /refuse` `{"user": "app1", "on": true}` | Answers 401 to every REGISTER that brings a password, as if it had been changed, and counts them from 0. `on: false` makes the password right again |
| `GET /refusals` | Each password refused, with its time. A REGISTER without a password isn't one |
| `POST /cut` `{"downSeconds": 5}` | Cuts the SIP connections and takes no new one for that long. Calls keep their sound |
| `POST /restart` `{"downSeconds": 5}` | Drops every connection, restarts the SIP server and returns when it is up again |
| `POST /ring` | Starts an incoming call: `{"user": "app1", "script": "hold", "after": 3, "from", "name", "anonymous", "called", "calledLabel", "alsoRinging": [], "repeat", "lastAnswered", "lastAnsweredAt", "headers": {}, "delay", "again": 0.05}`. All but `user` are optional. `again` sends the same INVITE once more, that many seconds later, on a second branch, as a proxy does that finds the app registered twice. The call's facts then have `twin`: what the app answered there. `ownContact: true` gives the call a Contact of its own; without it every call of the bench has the same one. Returns `{"id": "in-1"}` straight away |
| `GET /calls` | `{"calls": [facts, ...]}` since the last reset, oldest first |
| `GET /calls/<id>` | One call's facts. `latest` works as an id |
| `GET /calls/<id>?waitFor=ended&timeout=20` | Waits for `ringing`, `answered` or `ended` first; 408 if it doesn't happen |
| `POST /calls/<id>/do` `{"action": "hold"}` | The far end acts now: `hold`, `resume`, `hangup`, `refer`, `refer-replaces`, `drop-srtp`, `hold-plain` |
| `GET /trace` | `{"messages": [{"at", "from", "to", "call", "text"}]}`: the scrubbed SIP since the last reset |

### Facts per call

```json
{
  "id": "out-1",
  "direction": "fromApp",
  "user": "app1",
  "number": "701",
  "scenario": "echo",
  "state": "ended",
  "rang": false,
  "startedAt": "2026-12-22T03:15:00.123Z",
  "answeredAt": "2026-12-22T03:15:00.400Z",
  "endedAt": "2026-12-22T03:15:08.000Z",
  "finalStatus": 200,
  "endedBy": "app",
  "endReason": null,
  "srtp": {"offered": true, "answered": true, "suite": "AES_CM_128_HMAC_SHA1_80", "good": true},
  "codec": "opus",
  "mediaDirection": "sendrecv",
  "rtp": {"packetsFromApp": 380, "packetsToApp": 379, "plainPacketsFromApp": 0},
  "audioFromApp": {"seconds": 7.6, "rmsDbfs": -31.2, "peakDbfs": -12.0},
  "sound": {"seconds": 7.6, "limitSeconds": 0.5, "verdict": "fail", "toApp": {"...": "as fromApp"},
    "fromApp": {"firstPacketSeconds": 0.06, "packets": 340, "packetsPerSecond": 44.7,
      "gaps": [{"at": 4.1, "seconds": 0.8, "why": "notSent", "lost": 0, "benchStalled": false}],
      "longestGapSeconds": 0.8, "streamChanges": [], "sequenceRestarts": 0, "lost": 0, "holdSeconds": 0.0}},
  "dtmf": "123#",
  "tonesFromApp": 4,
  "callerId": "+61355501201",
  "replaces": false,
  "refers": [{"from": "app", "referTo": "719", "replaces": false, "status": 202}],
  "reinvites": [{"from": "bench", "direction": "sendonly", "crypto": true, "status": 200}],
  "fault": null
}
```

- `direction` is `fromApp` or `toApp`. `state` is `ringing`, `early`, `answered` or `ended`. `endedBy` is `app`, `bench` or null.
- `rang` is true once a 180 or 183 was sent, by whichever end was called. `replaces` is true when the app's INVITE had a Replaces header.
- `finalStatus` is the last final SIP status of the INVITE (487 after a CANCEL).
- `mediaDirection` is the app's side: `sendrecv`, `sendonly`, `recvonly` or `inactive`.
- `srtp.good` is true when both sides agreed keys and packets from the app decrypted. RTP counts and audio are filled in when the call ends, and refreshed on each `GET` while it is up.
- `sound` is null until the call is answered, and its `verdict` is null on a fault call. Its times are in seconds since the answer. `why` is `notSent`, `lost`, `newStream`, `late`, `untilHold`, `untilEnd` or `stillQuiet`.
- `dtmf` is what FreeSWITCH heard. `tonesFromApp` is how many keypad tones passed the relay, whatever FreeSWITCH made of them.
- **FreeSWITCH loses keypad tones as a bridge starts.** It then throws away the packets that wait in its socket (`do_flush` in `switch_rtp.c`, 1.11.5) and reads the tones among them without decrypting them, so they are lost or, now and then, come out as a wrong digit. On a quiet computer that is the first 50 ms after the answer, on a busy one a second. A test that sends tones first waits for sound from the far end. `flush/` shows it on its own.
- `audioFromApp` is a level only. The audio is measured, then deleted.
- `fault` is set on a fault call: `{"kind": "drop-srtp", "verdict": "pass", "appDid": "refused", "status": 488, "secondsToEnd": null, "plainPacketsFromApp": 0}`. `verdict` is `pass`, `fail` or `pending`. It passes when the app refuses the plain media or ends the call within 3 seconds, and sends no plain RTP.

## Emergency numbers

000, 112 and 106, in every written form, must never leave the app. If one reaches the bench in any request (INVITE, REFER, a redirect), the bench answers 403, passes nothing on, prints `EMERGENCY NUMBER REACHED THE BENCH`, and `status`, `down` and `/health` report failure until the bench stops.

## Results for automated tests

`run/result.json` is written when the bench stops: `{"ok", "emergencyViolations", "violations", "calls"}`. A violation is an emergency number, RTP without crypto offered or answered by the app outside a fault call, or something that isn't SIP. `bench.sh ring --wait` exits 1 if a fault call's verdict isn't `pass`.

## Test the bench itself

```
python3 -m unittest discover -s tool/sip_bench/tests   # the parts that need no server
tool/sip_bench/bench.sh selftest                       # every scenario, about 5 minutes
tool/sip_bench/bench.sh selftest srtp refers           # only tests with these in the name
```

The phone test's own tests need three private addresses on this computer, for the Mac, the iPhone and a stranger, in `VP_SIP_BENCH_TEST_ADDRESSES` (comma-separated). Without them those two are skipped. On Linux: `ip addr add <address>/32 dev lo`, once for each.

The self-test needs `pjsua` (Homebrew's `pjproject`; the same warning about installing it applies). It starts its own bench on free ports in a temporary folder, drives it with pjsua and a small raw client, and ends with a line of JSON. pjsua has no Opus, so for Opus it proves the agreement and not the sound. `VP_SIP_BENCH_KEEP=<folder>` keeps the trace of each failed test.

## Privacy and limits

- The bench records the app's side of each answered call to measure its level, and deletes the recording when the call ends. In the simulator that is the Mac's microphone.
- The trace has no passwords, digest values, SRTP keys or push tokens, and hides any number that isn't one of ACMA's `5550` or `7010` ones.
- `run/` is readable by its owner only and is never committed.
- There is no push. An app that isn't running can't be rung.
- FreeSWITCH writes its own idea of this computer's address in the `o=` line of its SDP. It is never used.
