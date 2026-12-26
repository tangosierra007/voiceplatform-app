"""The numbers to dial, the incoming scripts, and the facts kept per call."""

import asyncio
import re
import time
from datetime import datetime, timezone

from .gaps import Sound

DOMAIN = "bench.voiceplatform.test"
USERS = [("app1", "Mia Chen"), ("app2", "Noah Reid"), ("app3", "Priya Nair")]

# code: (scenario, fault or None)
NUMBERS = {
    "701": ("echo", None), "702": ("music", None), "703": ("delayed-answer", None),
    "704": ("never-answers", None), "705": ("busy", None), "706": ("declines", None),
    "707": ("ends-after-5s", None), "708": ("calls-back", None), "709": ("early-media", None),
    "710": ("early-media-no-answer", None), "711": ("no-answer", None), "712": ("echo-g722", None),
    "713": ("echo-pcma", None), "714": ("echo-pcmu", None), "715": ("echo-opus", None),
    "716": ("dtmf", None), "717": ("caller-id", None), "718": ("remote-hold", None),
    "719": ("transfer-target", None), "720": ("echo-delayed", None),
    "731": ("plain-answer", "plain-answer"), "732": ("plain-early-media", "plain-early-media"),
    "733": ("drop-srtp", "drop-srtp"), "734": ("hold-plain", "hold-plain"),
    "735": ("refused-488", "refused-488"), "736": ("redirects", None),
    # The platform's own echo test and an extension, for a rehearsal of a lab
    # session.
    "*43": ("echo-60s", None), "202": ("music", None),
}

# script: fault or None
SCRIPTS = {
    "answer": None, "cancel": None, "elsewhere": None, "hangup": None, "hold": None, "refer": None,
    "refer-replaces": None, "late-offer": None, "plain-offer": "plain-offer",
    "late-offer-plain": "late-offer-plain", "drop-srtp": "drop-srtp", "hold-plain": "hold-plain",
}
ACTIONS = ("hold", "resume", "hangup", "refer", "refer-replaces", "drop-srtp", "hold-plain")

GRACE = 3.0  # seconds the app has to end a call whose media went plain


def short_code(user: str) -> str:
    """The bench's code for a dialled number; the number itself if it has none."""
    digits = re.sub(r"[\s().-]", "", user)
    m = re.match(r"^(?:(?:\+|0011|00)?61|0)?355500(7\d\d)$", digits)
    return m.group(1) if m else digits


def now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


class Call:
    """One INVITE dialog between the app and the bench."""

    def __init__(self, cid: str, direction: str, user: str, number: str, scenario: str, fault: str | None = None):
        self.id = cid
        self.direction = direction
        self.user = user
        self.number = number
        self.scenario = scenario
        self.state = "ringing"
        self.reached: set[str] = set()
        self.started_at = now()
        self.answered_at: str | None = None
        self.ended_at: str | None = None
        self.final_status: int | None = None
        self.ended_by: str | None = None
        self.end_reason: str | None = None
        self.offered_srtp = False
        self.answered_srtp = False
        self.suite: str | None = None
        self.codec: str | None = None
        self.media_direction: str | None = None
        self.packets = [0, 0]
        self.decrypt_errors = 0
        self.audio: dict | None = None
        self.sound = Sound()
        self.dtmf = ""
        self.caller_id: str | None = None
        self.replaces: str | None = None
        self.refers: list[dict] = []
        self.reinvites: list[dict] = []
        self.fault = Fault(fault) if fault else None

        # The same INVITE on a second branch, as a proxy sends it that found the
        # app registered twice: when, and all that was said on that branch.
        self.again: float | None = None
        self.twin: dict | None = None

        # A Contact of this call's own. FreeSWITCH gives all its calls the same one.
        self.own_contact = False

        # The relay's working state
        self.sip_id = ""               # Call-ID
        self.uuid: str | None = None   # FreeSWITCH's channel
        self.headers: dict[str, str] = {}
        self.invite_cseq = 0           # of the INVITE that set the call up
        self.bench_sdp: str | None = None
        self.app_sdp: str | None = None
        self.pending_fault: str | None = None
        self.faulted_cseq: int | None = None
        self.late = False
        self.late_ack: str | None = None
        self.changed = asyncio.Event()
        self.media_done = asyncio.Event()

    def reach(self, state: str) -> None:
        self.state = state
        self.reached.add(state)
        if state == "answered":
            self.answered_at = now()
            self.sound.answer()
        if state == "ended":
            self.ended_at = now()
            self.sound.end()
        self.poke()

    def poke(self) -> None:
        self.changed.set()
        self.changed = asyncio.Event()

    async def wait_for(self, state: str, timeout: float) -> bool:
        deadline = time.monotonic() + timeout
        # A call answered at once never rang, and one that ended never will.
        enough = {"ringing": {"ringing", "early", "answered"}}.get(state, {state})
        while not enough & self.reached:
            left = deadline - time.monotonic()
            if left <= 0 or self.state == "ended":
                return False
            try:
                await asyncio.wait_for(self.changed.wait(), left)
            except TimeoutError:
                pass
        return True

    def facts(self) -> dict:
        plain = self.fault.plain_packets if self.fault else 0
        return {
            "id": self.id, "direction": self.direction, "user": self.user, "number": self.number,
            "scenario": self.scenario, "state": self.state, "rang": bool({"ringing", "early"} & self.reached),
            "startedAt": self.started_at, "answeredAt": self.answered_at, "endedAt": self.ended_at,
            "finalStatus": self.final_status, "endedBy": self.ended_by, "endReason": self.end_reason,
            "srtp": {"offered": self.offered_srtp, "answered": self.answered_srtp, "suite": self.suite,
                     "good": self.offered_srtp and self.answered_srtp and self.packets[0] > 0
                     and self.decrypt_errors == 0},
            "codec": self.codec, "mediaDirection": self.media_direction,
            "rtp": {"packetsFromApp": self.packets[0], "packetsToApp": self.packets[1], "plainPacketsFromApp": plain},
            "audioFromApp": self.audio, "sound": self.sound.facts(judged=self.fault is None), "dtmf": self.dtmf,
            "tonesFromApp": self.sound.tones.count, "callerId": self.caller_id,
            "replaces": self.replaces is not None,
            "refers": [_public(r) for r in self.refers], "reinvites": [_public(r) for r in self.reinvites],
            "fault": self.fault.facts() if self.fault else None,
            **({"twin": _public(self.twin)} if self.twin else {}),
        }


def _public(record: dict) -> dict:
    return {k: v for k, v in record.items() if not k.startswith("_")}


class Fault:
    """A call the app must refuse or end, and what it did."""

    def __init__(self, kind: str):
        self.kind = kind
        self.verdict = "pending"
        self.app_did: str | None = None
        self.status: int | None = None
        self.seconds: float | None = None
        self.plain_packets = 0
        self.sent_at: float | None = None

    def sent(self) -> None:
        """The plain SDP went to the app: its time starts now."""
        if self.sent_at is None:
            self.sent_at = time.monotonic()

    def settle(self, did: str, status: int | None = None, passed: bool = True) -> None:
        if self.app_did is not None:
            return
        self.app_did = did
        self.status = status
        if did == "ended" and self.sent_at is not None:
            self.seconds = round(time.monotonic() - self.sent_at, 2)
            passed = passed and self.seconds <= GRACE
        self.verdict = "pass" if passed and self.plain_packets == 0 else "fail"

    def heard_plain(self) -> None:
        self.plain_packets += 1
        if self.verdict == "pass":
            self.verdict = "fail"

    def facts(self) -> dict:
        return {"kind": self.kind, "verdict": self.verdict, "appDid": self.app_did, "status": self.status,
                "secondsToEnd": self.seconds, "plainPacketsFromApp": self.plain_packets}
