"""Silences in a call's sound, from when its RTP packets passed the relay.

Only the packet's time, its sequence number and its stream (SSRC) are looked
at. SRTP leaves those readable, so this needs no keys, and nothing of the
sound is kept.
"""

import time

GAP = 0.3    # a silence longer than this is listed
LIMIT = 0.5  # and one longer than this fails the call
STALL = 0.2  # the bench itself was held up for longer than this


def rtp_header(data: bytes) -> tuple[int, int] | None:
    """Sequence number and SSRC; None if it isn't RTP (RTCP's types 200 to 204 read as 72 to 76)."""
    if len(data) < 12 or data[0] >> 6 != 2 or 72 <= data[1] & 0x7F <= 76:
        return None
    return int.from_bytes(data[2:4], "big"), int.from_bytes(data[8:12], "big")


class Way:
    """One direction of one call. Every time is in seconds since the answer."""

    def __init__(self):
        self.first: float | None = None
        self.wait = 0.0                  # for the first packet, unless a hold came before it
        self.packets = 0
        self.gaps: list[dict] = []
        self.streams: list[float] = []   # when each new SSRC took over
        self.lost = 0
        self.restarts = 0
        self._ssrc: int | None = None
        self._high = 0
        self._missing: set[int] = set()
        # Since when nothing has come; None while the call is on hold, when
        # silence is allowed.
        self._quiet: float | None = 0.0
        self._judged = [0, 0.0, 0.0]     # packets, seconds, and since when

    def packet(self, t: float, seq: int, ssrc: int) -> None:
        why, lost = self._order(t, seq, ssrc)
        if t < 0:
            return  # early media, before the answer
        self.packets += 1
        if self._quiet is not None:
            # The wait for the very first packet is told on its own.
            if self._waiting_for_first():
                self.wait = t
            elif t - self._quiet > GAP:
                self.gaps.append({"at": self._quiet, "seconds": t - self._quiet, "why": why, "lost": lost})
            self._quiet = t
            self._judged[0] += 1
        if self.first is None:
            self.first = t

    def _waiting_for_first(self) -> bool:
        return self.first is None and self._quiet == 0.0

    def _order(self, t: float, seq: int, ssrc: int) -> tuple[str, int]:
        """What the numbering says about the time before this packet."""
        if ssrc != self._ssrc:
            if self._ssrc is not None and t >= 0:
                self.streams.append(t)
            new = self._ssrc is not None
            self._ssrc, self._high = ssrc, seq
            self._missing.clear()
            return ("newStream" if new else "notSent"), 0
        step = (seq - self._high) & 0xFFFF
        if 0 < step < 3000:
            skipped = [(self._high + i) & 0xFFFF for i in range(1, step)]
            self._high = seq
            if len(self._missing) > 5000:
                self._missing.clear()
            if t >= 0:
                self._missing.update(skipped)
                self.lost += len(skipped)
            return ("lost" if skipped else "notSent"), len(skipped)
        if step == 0 or step > 0xFFFF - 1000:  # twice, or only late
            if seq in self._missing:
                self._missing.remove(seq)
                self.lost -= 1
            return "late", 0
        self._high = seq
        self._missing.clear()
        self.restarts += 1
        return "newStream", 0

    def expect(self, sound: bool, t: float) -> None:
        """Goes on hold, or comes back: the silence then counts from here."""
        if t < 0 or sound == (self._quiet is not None):
            return
        if sound:
            self._quiet = self._judged[2] = t
        else:
            if t - self._quiet > GAP:
                self.gaps.append({"at": self._quiet, "seconds": t - self._quiet, "why": "untilHold", "lost": 0})
            self._judged[1] += t - self._judged[2]
            self._quiet = None

    def facts(self, t: float, ended: bool, stalls: list[tuple[float, float]]) -> dict:
        gaps = list(self.gaps)
        seconds = self._judged[1]
        if self._quiet is not None:
            seconds += t - self._judged[2]
            if t - self._quiet > GAP and not self._waiting_for_first():
                gaps.append({"at": self._quiet, "seconds": t - self._quiet,
                             "why": "untilEnd" if ended else "stillQuiet", "lost": 0})
        wait = t if self._waiting_for_first() else self.wait
        return {
            "firstPacketSeconds": _round(self.first), "packets": self.packets,
            "packetsPerSecond": round(self._judged[0] / seconds, 1) if seconds > 0 else None,
            "gaps": [{**g, "at": _round(g["at"]), "seconds": _round(g["seconds"]),
                      "benchStalled": _covered(g["at"], g["at"] + g["seconds"], stalls)} for g in gaps],
            "longestGapSeconds": _round(max((g["seconds"] for g in gaps), default=0.0)),
            "streamChanges": [_round(s) for s in self.streams], "sequenceRestarts": self.restarts,
            "lost": self.lost, "holdSeconds": _round(max(0.0, t - seconds)),
            "ok": wait <= LIMIT and all(g["seconds"] <= LIMIT for g in gaps),
        }


def _round(seconds: float | None) -> float | None:
    return None if seconds is None else round(seconds, 2)


def _covered(start: float, end: float, stalls: list[tuple[float, float]]) -> bool:
    """The bench was held up for at least half of this time."""
    return sum(max(0.0, min(end, b) - max(start, a)) for a, b in stalls) >= (end - start) / 2


class Tones:
    """The keypad tones the app has sent (RFC 4733), counted without the keys.

    A tone's packets share one RTP timestamp, its start, and the first has the
    marker bit; every packet of sound has a timestamp of its own. The digit is
    encrypted, so only the number of tones is known here. FreeSWITCH says the
    digits in `dtmf`: fewer there than here means that they left the app and
    FreeSWITCH lost them.
    """

    def __init__(self):
        self.count = 0
        self._start = b""
        self._packets = 0

    def packet(self, data: bytes) -> None:
        first = data[1] >> 7
        self._packets = self._packets + 1 if data[4:8] == self._start and not first else 1
        self._start = data[4:8]
        self.count += self._packets == 3


class Sound:
    """Both directions of one call."""

    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.ways = {"toApp": Way(), "fromApp": Way()}
        self.directions = {"app": "sendrecv", "bench": "sendrecv"}
        self.answered: float | None = None
        self.ended: float | None = None
        self.tones = Tones()  # the app's
        self.stalls: list[tuple[float, float]] = []

    def _since(self) -> float:
        """Below 0 before the answer."""
        return -1.0 if self.answered is None else self.clock() - self.answered

    def packet(self, way: str, data: bytes) -> None:
        if self.ended is None and (head := rtp_header(data)):
            self.ways[way].packet(self._since(), *head)
            if way == "fromApp":
                self.tones.packet(data)

    def answer(self) -> None:
        if self.answered is None:
            self.answered = self.clock()
            self._expect(0.0)

    def end(self) -> None:
        if self.ended is None:
            self.ended = self.clock()

    def sdp(self, side: str, direction: str) -> None:
        """What one side's SDP says. Only a call both ways open must have sound."""
        self.directions[side] = direction
        self._expect(self._since())

    def _expect(self, t: float) -> None:
        for way in self.ways.values():
            way.expect(set(self.directions.values()) == {"sendrecv"}, t)

    def stalled(self, start: float, end: float) -> None:
        self.stalls.append((start, end))

    def facts(self, judged: bool = True) -> dict | None:
        """None for a call that was never answered. A fault call isn't judged."""
        if self.answered is None:
            return None
        t = (self.ended if self.ended is not None else self.clock()) - self.answered
        stalls = [(a - self.answered, b - self.answered) for a, b in self.stalls]
        ways = {name: way.facts(t, self.ended is not None, stalls) for name, way in self.ways.items()}
        good = all(w.pop("ok") for w in ways.values())
        return {"seconds": _round(t), "limitSeconds": LIMIT,
                "verdict": ("pass" if good else "fail") if judged else None, **ways}


# In plain words

WHY = {"notSent": "nothing was sent", "lost": "{lost} packets lost on the way", "newStream": "then a new stream",
       "untilHold": "until a hold", "untilEnd": "until the end of the call", "stillQuiet": "and still quiet"}


def words(call: dict) -> str:
    """One call's facts, for a person."""
    sound = call["sound"]
    way = "to" if call["direction"] == "fromApp" else "rung by"
    head = f"{call['id']}, {call['user']} {way} {call['number']}"
    if sound is None:
        return f"{head}: never answered, so there is no sound to check"
    verdict = {"pass": "PASS", "fail": "FAIL", None: "not judged, a fault call"}[sound["verdict"]]
    up = "" if call["state"] == "ended" else " so far"
    return "\n".join([
        f"{head}, {sound['seconds']:.0f} s{up}: {verdict} (limit {sound['limitSeconds']} s)",
        "  To the phone: " + _way(sound["toApp"]), "  From the phone: " + _way(sound["fromApp"])])


def _way(w: dict) -> str:
    if w["firstPacketSeconds"] is None:
        return "no sound at all"
    gaps = [f"{g['seconds']:.1f} s at {g['at']:.0f} s" + _why(g) for g in w["gaps"]]
    count = f"{len(gaps)} gap{'s' * (len(gaps) != 1)}: {', '.join(gaps)}" if gaps else "no gaps"
    more = [f"{w['packetsPerSecond'] or 0:.0f} packets a second", f"{w['lost'] or 'none'} lost"]
    if w["streamChanges"]:
        more.append("new stream at " + ", ".join(f"{s:.0f} s" for s in w["streamChanges"]))
    if w["holdSeconds"]:
        more.append(f"{w['holdSeconds']:.0f} s on hold not counted")
    return f"first sound {w['firstPacketSeconds']:.1f} s after answer, {count}. {', '.join(more).capitalize()}."


def _why(gap: dict) -> str:
    why = [WHY[gap["why"]].format(lost=gap["lost"])] if gap["why"] in WHY else []
    if gap["benchStalled"]:
        why.append("the bench itself was held up")
    return f" ({', '.join(why)})" if why else ""
