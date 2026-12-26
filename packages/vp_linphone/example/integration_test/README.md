# Call tests on iOS

These drive the real `VpLinphoneEngine` through the `CallEngine` contract, against the SIP server in `tool/sip_bench`. Nothing in them reaches a carrier.

```
brew install freeswitch                   # once; see tool/sip_bench/README.md
tool/ios/call_tests.sh                    # everything, in a simulator of its own
tool/ios/call_tests.sh --first            # the short set to get working first
tool/ios/call_tests.sh native safety      # some suites
```

| Suite | What it shows |
|---|---|
| `native` | XCTest, no server: the plugin registers, and the Core has the exact policy |
| `registration` | Sign-in to the bench, wrong password, sign-out, server restart |
| `outgoing`, `incoming`, `two_calls` | Calls: audio by packet count, hold, tones, transfer, merge, end reasons, headers, codecs |
| `safety` | Media that isn't SRTP, and emergency numbers |
| `storage` | No credential on disk or in the exported log |

## How it is put together

- `support/bench.dart` has everything the tests know about the bench.
- `ios/Runner/EngineAccess.swift` has everything they know about the plugin's insides: liblinphone's packet counts, and the Core for the policy tests.
- `ios/Runner/SimulatedCallKit.swift` stands in for CallKit in the simulator. The engine opens audio only when CallKit says so, and nobody can press the system call screen there. The real `CallCoordinator` still makes every decision.
- The bench's password is read from its owner-only file at run time. It is never in a define, the app or a log.

## What this can't show

Tests marked PHONE are listed in the results as left for a phone, with their item in [the handset script](../../../../docs/mobile-ios-handset-tests.md): the real CallKit and lock screen, VoIP push, Bluetooth, CarPlay, a mobile call at the same time, suspension, and how it sounds.

These suites run in a simulator only. Calls on a real iPhone, with nobody touching it, are the UI tests in `ios/HandsetUITests`: see [HANDSET_UI_TESTS.md](../../../../docs/ios/HANDSET_UI_TESTS.md).
