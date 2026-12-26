# FreeSWITCH loses keypad tones as it joins two legs

Seen with 1.11.5, on calls with SRTP. A key pressed just as a call is joined is lost, or FreeSWITCH reads another digit.

**Why.** Joining two legs (`switch_ivr_multi_threaded_bridge`) sends each an audio sync, and `switch_core_media_receive_message` answers that with `rtp_flush_read_buffer`. The next read then runs `do_flush` (`src/switch_rtp.c`). It empties the socket and hands the tone packets it finds to `handle_rfc2833`, so that no tone is lost. But it takes them straight from the socket, and never calls `srtp_unprotect`, as `read_rtp_packet` does. So it reads encrypted bytes. Most mean no digit, and the tone is gone. Some spell one: then a digit arrives that nobody pressed.

**When.** Only for what waits in the socket at that moment. That is little on a quiet machine, and up to a second's worth on a busy one. The source asks for the same flush at the end of a bridge and for a hard mute. Those haven't been tried here. In a call that stayed joined, none was lost here.

**To see it:**

```sh
python3 tool/sip_bench/flush/flush.py
```

It starts a bench of its own on free loopback ports, and holds up only that bench's FreeSWITCH. Wrong digits are explained by the last column, what the encrypted bytes happen to spell. It ends with 0 only when every tone was heard, so it also checks a repair: point `VP_SIP_BENCH_FREESWITCH` at the repaired build and add `--any-engine`. It needs Python's `cryptography` package, and not `pjsua`.

**On a live server** `rtp_audio_in_flush_packet_count` in the call's variables says how many packets were flushed, and `rtp_audio_in_dtmf_packet_count` how many tone packets were read as they should be: seven for each tone from the app.
