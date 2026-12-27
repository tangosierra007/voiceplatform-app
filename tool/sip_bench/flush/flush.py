#!/usr/bin/env python3
"""Shows FreeSWITCH losing keypad tones as it joins two legs. See README.md here.

    python3 tool/sip_bench/flush/flush.py [--calls 10] [--hold-up 0.8] [--any-engine]

Ends with 1 when a tone was lost or changed, with 0 when every one was heard.
"""

import argparse
import base64
import hashlib
import hmac
import os
import re
import signal
import socket
import struct
import sys
import tempfile
import threading
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

try:
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
except ImportError:
    sys.exit("flush: needs Python's cryptography package, for SRTP")

import client  # noqa: E402
import selftest  # noqa: E402

KEYS = "159*0#"
NAMES = "0123456789*#ABCD"
SOUND, TONE = 8, 101  # payload types: G.711 A-law, telephone-event
BLOCK = 160           # 20 ms


class Srtp:
    """AES_CM_128_HMAC_SHA1_80 (RFC 3711), sending only, for a short call."""

    def __init__(self, key: bytes):
        master, salt = key[:16], int.from_bytes(key[16:30], "big")

        def derive(label: int, size: int) -> bytes:
            return self._stream(master, (salt ^ label << 48) << 16, bytes(size))

        self.key, self.auth, self.salt = derive(0, 16), derive(1, 20), int.from_bytes(derive(2, 14), "big")

    @staticmethod
    def _stream(key: bytes, start: int, data: bytes) -> bytes:
        return Cipher(algorithms.AES(key), modes.CTR(start.to_bytes(16, "big"))).encryptor().update(data)

    def protect(self, head: bytes, body: bytes) -> bytes:
        seq, ssrc = int.from_bytes(head[2:4], "big"), int.from_bytes(head[8:12], "big")
        packet = head + self._stream(self.key, self.salt << 16 ^ ssrc << 64 ^ seq << 16, body)
        return packet + hmac.new(self.auth, packet + bytes(4), hashlib.sha1).digest()[:10]


class App(threading.Thread):
    """Calls 716 and sends sound, and the tones as liblinphone does: 100 ms, four
    packets and then the last one three times with one sequence number."""

    def __init__(self, suite: selftest.Suite):
        super().__init__(daemon=True)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", 0))
        self.sip = suite.raw()
        sdp = client.offer(self.sock.getsockname()[1])
        self.srtp = Srtp(base64.b64decode(re.search(r"inline:(\S+)", sdp).group(1)))
        to = f"sip:716@{self.sip.domain}"
        self.invite = self.sip.request("INVITE", to, f"<{to}>", sdp=sdp)
        self.answer = self.sip.authorised(self.invite)
        self.sip.ack(self.invite, self.answer)
        self.media = ("127.0.0.1", int(re.search(r"m=audio (\d+)", self.answer.sdp).group(1)))
        self.seq, self.at = 1000, 5000
        self.waiting: list[str] = []
        self.scrambled = ""  # the digits that the encrypted bytes happen to spell
        self.up = True

    def _send(self, kind: int, first: bool, start: int, body: bytes) -> None:
        packet = self.srtp.protect(struct.pack("!BBHII", 0x80, kind | first << 7, self.seq, start, 0x1234567), body)
        if kind == TONE and packet[12] < len(NAMES):
            self.scrambled += NAMES[packet[12]]
        self.sock.sendto(packet, self.media)

    def run(self) -> None:
        due, tone, quiet = time.monotonic(), None, 0
        while self.up:
            if tone is None and self.waiting and quiet >= 6:
                tone = (self.waiting.pop(0), self.at, 1)
            if tone:
                key, start, n = tone
                body = struct.pack("!BBH", NAMES.index(key), 10 | (n == 5) << 7, n * BLOCK)
                for _ in range(3 if n == 5 else 1):
                    self._send(TONE, n == 1, start, body)
                tone, quiet = (None, 0) if n == 5 else ((key, start, n + 1), 0)
            else:
                self._send(SOUND, False, self.at, b"\xd5" * BLOCK)
                quiet += 1
            self.seq, self.at, due = self.seq + 1, self.at + BLOCK, due + 0.02
            time.sleep(max(0.0, due - time.monotonic()))

    def hang_up(self) -> None:
        self.up = False
        self.join()
        self.sip.bye(self.invite, self.answer)
        self.sock.close()


def hold_up(engine: int, seconds: float) -> None:
    """This bench's own FreeSWITCH gets no processor time, as on a busy computer."""
    os.kill(engine, signal.SIGSTOP)
    try:
        time.sleep(seconds)
    finally:
        os.kill(engine, signal.SIGCONT)


def call(suite: selftest.Suite, wait: float, held: float) -> bool:
    engine = int((suite.folder / "run/engine.pid").read_text())
    app = App(suite)
    app.start()
    time.sleep(wait)
    app.waiting += KEYS
    if held:
        hold_up(engine, held)
    limit = time.monotonic() + 5
    while (facts := suite.facts())["dtmf"] != KEYS and time.monotonic() < limit:
        time.sleep(0.2)
    app.hang_up()
    heard = facts["dtmf"]
    print(f"  sent {KEYS}, {facts['tonesFromApp']} tones passed the relay, FreeSWITCH heard {heard or 'none'}"
          + ("" if heard == KEYS else f"  <-- the encrypted bytes spell: {app.scrambled or 'nothing'}"), flush=True)
    return heard == KEYS


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--calls", type=int, default=5, help="for each case")
    p.add_argument("--hold-up", type=float, default=0.8, help="seconds that FreeSWITCH is held up")
    p.add_argument("--any-engine", action="store_true", help="another version than the pinned one")
    args = p.parse_args()
    good = True
    with tempfile.TemporaryDirectory(prefix="vp-sip-bench-") as tmp:
        suite = selftest.Suite(Path(tmp), args.any_engine)
        suite.up()
        try:
            for what, wait, held in (("Keys at the answer", 0, 0), ("Keys at the answer, FreeSWITCH held up", 0, args.hold_up),
                                     ("Keys 1 s after the answer, FreeSWITCH held up", 1, args.hold_up)):
                print(what, flush=True)
                for _ in range(args.calls):
                    good = call(suite, wait, held) and good
        finally:
            suite.clean()
            suite.bench("down", "--wipe")
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main())
