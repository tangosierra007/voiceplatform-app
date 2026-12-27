"""Drives every scenario of the bench with a command line client.

    tool/sip_bench/bench.sh selftest            # all of it, about 6 minutes
    tool/sip_bench/bench.sh selftest hold srtp  # only tests with these in the name

It runs its own bench on other ports, in a folder of its own, so one that is
already up is left alone. The last line is a JSON summary.
"""

import json
import os
import random
import re
import signal
import socket
import ssl
import stat
import subprocess
import sys
import tempfile
import time
import traceback
import urllib.error
import urllib.request
import wave
from pathlib import Path
from urllib.parse import quote

import client
from client import Phone, Raw, free, offer
from sipbench.level import measure
from sipbench.probe import knock

HERE = Path(__file__).resolve().parent
TABLE = HERE.parents[1] / "packages/vp_linphone/test/fixtures/emergency_numbers.txt"


class Skip(Exception):
    pass


class Suite:
    def __init__(self, folder: Path, any_engine: bool):
        self.folder = folder
        self.any_engine = any_engine
        # Any free block, so two self-tests can run on one machine.
        self.port = next(p for p in random.sample(range(20000, 45000, 400), 60)
                         if all(free(q) for q in (p, p + 8, p + 10, p + 11)))
        self.control = self.port + 8
        self.env = {**os.environ, "VP_SIP_BENCH_DIR": str(folder / "run"), "VP_SIP_BENCH_PORT": str(self.port),
                    "VP_SIP_BENCH_CONTROL_PORT": str(self.control)}
        self.phones: list[Phone] = []
        self.raws: list[Raw] = []
        self.started = 0
        self.tone = folder / "tone.wav"
        with wave.open(str(self.tone), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(8000)
            w.writeframes(b"".join(v.to_bytes(2, "little", signed=True)
                                   for v in [0, 5657, 8000, 5657, 0, -5657, -8000, -5657] * 1000))

    # The bench

    def bench(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run([str(HERE / "bench.sh"), *args], env=self.env, capture_output=True, text=True)

    def up(self, *more: str) -> None:
        done = self.bench("up", *more, *(["--any-engine"] if self.any_engine else []))
        if done.returncode:
            raise RuntimeError(done.stderr)
        self.info = json.loads((self.folder / "run/ready.json").read_text())
        self.users = json.loads(Path(self.info["usersFile"]).read_text())
        self.address = "127.0.0.1"

    def api(self, method: str, path: str, body: dict | None = None, headers: dict | None = None):
        req = urllib.request.Request(self.info["controlUrl"] + path, method=method, headers=headers or {},
                                     data=None if body is None else json.dumps(body).encode())
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(req, timeout=90) as r:
            return json.load(r)

    def facts(self, call: str = "latest", wait: str | None = None, timeout: float = 20) -> dict:
        return self.api("GET", f"/calls/{call}" + (f"?waitFor={wait}&timeout={timeout}" if wait else ""))

    def ring(self, script: str = "answer", user: str = "app1", **more) -> str:
        return self.api("POST", "/ring", {"user": user, "script": script, **more})["id"]

    def next_call(self, before: int, timeout: float = 5) -> str:
        return until(lambda: (c := self.api("GET", "/calls")["calls"]) and len(c) > before and c[before]["id"], timeout)

    def count(self) -> int:
        return len(self.api("GET", "/calls")["calls"])

    def sip(self, call: str, sender: str) -> list[str]:
        return [m["text"] for m in self.api("GET", "/trace")["messages"] if m["call"] == call and m["from"] == sender]

    # The clients

    def phone(self, user: int = 0, options: str = "") -> Phone:
        self.started += 1
        account = self.users["users"][user]
        p = Phone(self.folder, account, self.users["domain"], self.users["outboundProxy"], self.info["caFile"],
                  self.started, options, self.address)
        self.phones.append(p)
        until(lambda: any(r["user"] == account["name"] for r in self.api("GET", "/health")["registrations"]), 15)
        return p

    def raw(self, user: int = 0, **changes) -> Raw:
        host = changes.pop("host", "localhost")
        if self.info["phone"]:
            here = self.info["phone"]["address"]
            r = Raw(self.port, self.info["caFile"], {**self.users["users"][user], **changes}, self.users["domain"],
                    here, here, self.address)
            self.raws.append(r)
            return r
        r = Raw(self.port, self.info["caFile"], {**self.users["users"][user], **changes}, self.users["domain"], host)
        self.raws.append(r)
        return r

    def dial(self, phone: Phone, number: str, wait: str | None = "answered", timeout: float = 20) -> str:
        before = self.count()
        phone.call(number)
        call = self.next_call(before)
        if wait:
            self.facts(call, wait, timeout)
        return call

    def clean(self) -> None:
        for x in self.phones:
            x.stop()
        for r in self.raws:
            r.close()
        self.phones, self.raws = [], []
        self.api("POST", "/reset", {})


def until(check, timeout: float, every: float = 0.2):
    deadline = time.monotonic() + timeout
    while True:
        if value := check():
            return value
        if time.monotonic() > deadline:
            raise AssertionError(f"timed out after {timeout} s")
        time.sleep(every)


def same(actual, expected, what: str = "") -> None:
    if actual != expected:
        raise AssertionError(f"{what or 'value'}: expected {expected!r}, got {actual!r}")


def true(value, what: str) -> None:
    if not value:
        raise AssertionError(what)


# Start-up and registration

def test_tls_and_loopback_only(s: Suite) -> None:
    for host in ("localhost", "127.0.0.1"):
        s.raw(host=host)
    try:
        with socket.create_connection(("127.0.0.1", s.port), timeout=5) as sock:
            ssl.create_default_context().wrap_socket(sock, server_hostname="localhost")
        raise AssertionError("the certificate was trusted without the bench's CA")
    except ssl.SSLCertVerificationError:
        pass
    with socket.create_connection(("127.0.0.1", s.port), timeout=5) as sock:
        sock.sendall(b"OPTIONS sip:x SIP/2.0\r\n\r\n")
        sock.settimeout(5)
        try:
            true(b"SIP/2.0" not in sock.recv(1000), "SIP was answered without TLS")
        except OSError:
            pass
    other = next((a[4][0] for a in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)
                  if not a[4][0].startswith("127.")), None)
    if other:
        for port in (s.port, s.port + 10, s.port + 11, s.control):
            with socket.socket() as sock:
                sock.settimeout(3)
                true(sock.connect_ex((other, port)) != 0, f"port {port} answers outside loopback")


def test_files_are_private_and_passwords_fresh(s: Suite) -> None:
    run = s.folder / "run"
    same(stat.S_IMODE(os.stat(s.info["usersFile"]).st_mode), 0o600, "users.json mode")
    same(stat.S_IMODE(os.stat(run).st_mode), 0o700, "run folder mode")
    true(not list(run.rglob("ca.key")), "the CA's key was kept")
    true("PRIVATE KEY" not in Path(s.info["caFile"]).read_text(), "a key is in the CA file")
    same(len({u["password"] for u in s.users["users"]}), 3, "different passwords")


def test_register(s: Suite) -> None:
    s.phone()
    reg = s.api("GET", "/health")["registrations"][0]
    same(reg["instance"], s.users["users"][0]["instanceId"], "+sip.instance")
    same(reg["pushParams"], ["pn-param", "pn-prid", "pn-provider"], "RFC 8599 params")
    trace = json.dumps(s.api("GET", "/trace"))
    true("+sip.instance" in trace and "pn-provider=apns" in trace, "Contact params missing from the trace")
    everything = trace + (s.folder / "run/trace.log").read_text() + (s.folder / "run/bench.log").read_text()
    for secret in [u["password"] for u in s.users["users"]] + ["S3LFTESTT0KEN", "response=", "nonce="]:
        true(secret not in everything, "a secret is in the trace or log")


def test_wrong_password(s: Suite) -> None:
    true(s.raw(password="wrong").register(3) in (0, 401, 403), "a wrong password registered")
    same(s.api("GET", "/health")["registrations"], [], "registrations")
    same(s.raw().register(), 200, "the right password")


def test_refuse_counts_each_password(s: Suite) -> None:
    p = s.raw()
    same(p.register(), 200, "before")
    s.api("POST", "/refuse", {"user": "app1", "on": True})
    try:
        for n in (1, 2):
            same(s.raw().register(3), 401, "while refused")
            same(len(s.api("GET", "/refusals")["refusals"]), n, "passwords counted")
        same(s.raw(1).register(), 200, "another user")
    finally:
        left = s.api("POST", "/refuse", {"user": "app1", "on": False})
    same((left["refusing"], len(left["refusals"])), ([], 2), "after")
    same(s.raw().register(), 200, "the right password again")


def test_cut_takes_the_connection_and_gives_it_back(s: Suite) -> None:
    p = s.raw()
    same(p.register(), 200, "before")
    true(s.api("POST", "/cut", {"downSeconds": 2})["cut"] >= 1, "nothing was cut")
    try:
        true(s.raw().register(1) != 200, "a new connection worked at once")
    except OSError:
        pass
    time.sleep(2.2)
    same(s.raw().register(), 200, "after")


# Numbers

def test_701_echo_both_ways(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "701")
    heard = s.folder / "heard.wav"
    p.do(f"call playwav start -1 {s.tone}")
    p.do(f"call recwav start -1 {heard}")
    time.sleep(4)
    live = s.facts(call)
    true(live["rtp"]["packetsFromApp"] > 50, "no live RTP count")
    p.do("call recwav stop -1")
    p.do("call hangup")
    f = s.facts(call, "ended")
    same((f["finalStatus"], f["endedBy"], f["srtp"]["good"]), (200, "app", True), "outcome")
    true(f["audioFromApp"]["rmsDbfs"] > -30, f"the bench heard {f['audioFromApp']}")
    true(measure(heard)["rmsDbfs"] > -30, f"the phone heard {measure(heard)}")
    until(lambda: not list((s.folder / "run/recordings").glob("*")), 3)  # measured, then deleted


def test_acma_form_of_a_number(s: Suite) -> None:
    p = s.phone()
    for number in ("0355500701", "+61355500701"):
        f = s.facts(s.dial(p, number))
        same(f["number"], "701", number)
        p.do("call hangup")


def test_the_lab_rehearsal_numbers(s: Suite) -> None:
    p = s.phone()
    f = s.facts(s.dial(p, "202"))
    same((f["number"], f["rang"]), ("202", True), "202")
    p.do("call hangup")
    start = time.monotonic()
    call = s.dial(p, "*43")
    p.do(f"call playwav start -1 {s.tone}")
    f = s.facts(call, "ended", 70)
    same((f["number"], f["endedBy"], f["srtp"]["good"]), ("*43", "bench", True), "*43")
    true(55 < time.monotonic() - start < 66, f"*43 ended after {time.monotonic() - start:.0f} s, not 60")
    true(f["audioFromApp"]["rmsDbfs"] > -30, f"the bench heard {f['audioFromApp']}")


def test_702_music_is_heard(s: Suite) -> None:
    p = s.phone()
    s.dial(p, "702")
    heard = s.folder / "music.wav"
    p.do(f"call recwav start -1 {heard}")
    time.sleep(4)
    p.do("call recwav stop -1")
    true(measure(heard)["rmsDbfs"] > -50, f"the phone heard {measure(heard)}")


def test_gaps_are_timed(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "702")
    time.sleep(3)
    f = s.facts(call)["sound"]
    same((f["verdict"], f["toApp"]["gaps"], f["fromApp"]["gaps"]), ("pass", [], []), "a good call")
    true(45 < f["toApp"]["packetsPerSecond"] < 55, f"{f['toApp']}")
    # Each end in turn is held up for a second, then the bench itself.
    for pid, silent in ((int((s.folder / "run/engine.pid").read_text()), "toApp"), (p.process.pid, "fromApp"),
                        (s.info["pid"], None)):
        os.kill(pid, signal.SIGSTOP)
        time.sleep(1)
        os.kill(pid, signal.SIGCONT)
        time.sleep(1.5)
        f = s.facts(call)["sound"]
        if silent:
            true(any(0.8 < g["seconds"] < 1.5 and not g["benchStalled"] for g in f[silent]["gaps"]), f"{f[silent]}")
    true(any(g["benchStalled"] for g in f["toApp"]["gaps"]), f"the bench's own stall: {f['toApp']}")
    p.do("call hangup")
    s.facts(call, "ended")
    done = s.bench("gaps")
    same(done.returncode, 1, "gaps")
    true("To the phone: first sound 0." in done.stdout and "FAIL" in done.stdout, done.stdout)


def test_703_answers_after_10_seconds(s: Suite) -> None:
    p = s.phone()
    start = time.monotonic()
    call = s.dial(p, "703", "ringing")
    s.facts(call, "answered", 15)
    true(9 < time.monotonic() - start < 13, f"answered after {time.monotonic() - start:.1f} s")


def test_704_never_answers_and_the_app_cancels(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "704", "ringing")
    time.sleep(3)
    p.do("call hangup")
    f = s.facts(call, "ended")
    same((f["finalStatus"], f["endedBy"], f["answeredAt"]), (487, "app", None), "outcome")


def test_refusals(s: Suite) -> None:
    p = s.phone()
    for number, status in (("705", 486), ("706", 603), ("711", 480), ("735", 488), ("799", 404)):
        f = s.facts(s.dial(p, number, "ended"))
        same((f["finalStatus"], f["endedBy"]), (status, "bench"), number)


def test_707_bench_ends_after_5_seconds(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "707")
    start = time.monotonic()
    f = s.facts(call, "ended")
    same(f["endedBy"], "bench", "endedBy")
    true(3.5 < time.monotonic() - start < 7, f"ended after {time.monotonic() - start:.1f} s")


def test_708_calls_back(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "708", "ended")
    start = time.monotonic()
    back = until(lambda: next((c["id"] for c in s.api("GET", "/calls")["calls"] if c["direction"] == "toApp"), None), 9)
    true(3.5 < time.monotonic() - start < 7.5, "called back at the wrong time")
    until(lambda: s.sip(back, "bench"), 5)
    p.answer("call answer 200")
    same(s.facts(back, "answered")["finalStatus"], 200, f"callback after {call}")


def test_709_early_media_then_answer(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "709", None)
    until(lambda: s.facts(call)["state"] == "early", 5)
    f = s.facts(call, "answered")
    same((f["rang"], f["srtp"]["answered"]), (True, True), "early then answered")


def test_709_early_media_is_srtp(s: Suite) -> None:
    r = s.raw()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as media:
        media.bind(("127.0.0.1", 0))
        media.settimeout(2)
        invite = r.request("INVITE", f"sip:709@{r.domain}", f"<sip:709@{r.domain}>",
                           sdp=offer(media.getsockname()[1]))
        answer = r.authorised(invite)
        early = [m for m in r.early if m.status == 183]
        true(early and "RTP/SAVP" in early[0].sdp and "a=crypto:" in early[0].sdp, "no 183 with SRTP")
        media.setblocking(False)
        sizes = []
        try:
            while True:
                sizes.append(len(media.recv(2000)))
        except BlockingIOError:
            pass
        # 12 bytes of header, 160 of PCMA and the 10-byte SRTP tag.
        true(sizes.count(182) > 100, f"early media packets: {len(sizes)}")
        r.ack(invite, answer)
        r.bye(invite, answer)


def test_710_early_media_never_answered(s: Suite) -> None:
    p = s.phone()
    f = s.facts(s.dial(p, "710", "ended"))
    same((f["rang"], f["finalStatus"], f["answeredAt"]), (True, 480, None), "outcome")


def test_codecs(s: Suite) -> None:
    p = s.phone()
    for number, codec in (("712", "g722"), ("713", "pcma"), ("714", "pcmu")):
        call = s.dial(p, number)
        time.sleep(1.5)
        f = s.facts(call)
        same((f["codec"], f["srtp"]["good"]), (codec, True), number)
        p.do("call hangup")
        s.facts(call, "ended")


def test_715_opus_is_agreed(s: Suite) -> None:
    # Homebrew's pjsua has no Opus, so this proves the SDP only.
    r = s.raw()
    invite = r.request("INVITE", f"sip:715@{r.domain}", f"<sip:715@{r.domain}>", sdp=offer(30000, codecs="8 96 101"))
    answer = r.authorised(invite)
    r.ack(invite, answer)
    same(answer.status, 200, "status")
    true(re.search(r"m=audio \d+ RTP/SAVP 96\b", answer.sdp), f"no Opus in {answer.sdp}")
    r.bye(invite, answer)


def test_716_keypad_digits(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "716")
    time.sleep(1)
    p.do("call d_2833 159*0#")
    until(lambda: s.facts(call)["dtmf"] == "159*0#", 10)
    same(s.facts(call)["tonesFromApp"], 6, "tones that passed the relay")


def test_716_two_equal_digits_are_two(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "716")
    time.sleep(1)
    p.do("call d_2833 447#")
    until(lambda: s.facts(call)["dtmf"] == "447#", 10)


def test_717_caller_id_comes_back(s: Suite) -> None:
    for sent, shown in (("+61355501201", "+61355501201"), (None, "withheld"), ("nonsense", "withheld")):
        r = s.raw()
        invite = r.request("INVITE", f"sip:717@{r.domain}", f"<sip:717@{r.domain}>",
                           {"X-VP-Caller-Id": sent} if sent else None, offer(30000))
        answer = r.authorised(invite)
        r.ack(invite, answer)
        same(answer.get("X-VP-Caller-Applied"), shown, f"sent {sent}")
        same(s.facts()["callerId"], sent, "callerId fact")
        r.bye(invite, answer)


def test_718_remote_hold_and_resume(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "718")
    f = until(lambda: (f := s.facts(call)) and len(f["reinvites"]) == 2 and f["reinvites"][1]["status"] and f, 12)
    same([(r["direction"], r["crypto"], r["status"]) for r in f["reinvites"]],
         [("sendonly", True, 200), ("sendrecv", True, 200)], "re-INVITEs")
    same((f["state"], f["mediaDirection"]), ("answered", "sendrecv"), "after the resume")
    time.sleep(1)
    sound = s.facts(call)["sound"]
    true(3 < sound["toApp"]["holdSeconds"] < 5 and sound["verdict"] == "pass", f"the hold isn't a gap: {sound}")


# Transfers the app makes

def test_app_hold(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "702")
    p.do("call hold")
    until(lambda: (r := s.facts(call)["reinvites"]) and r[0]["status"] == 200, 5)
    same(s.facts(call)["mediaDirection"], "sendonly", "held")
    p.do("call reinvite")
    until(lambda: s.facts(call)["mediaDirection"] == "sendrecv", 5)


def test_app_blind_transfer(s: Suite) -> None:
    p = s.phone()
    call = s.dial(p, "702")
    r = s.sip(call, "bench")
    true(r, "no trace")
    p.do("call transfer sip:719@bench.voiceplatform.test")
    f = s.facts(call, "ended")
    same(f["refers"], [{"from": "app", "referTo": "719", "replaces": False, "status": 202}], "refers")
    true(any(m.startswith("NOTIFY") and "200" in m.split("\n\n")[-1] for m in s.sip(call, "bench")), "no NOTIFY with 200")


def test_app_attended_transfer(s: Suite) -> None:
    r = s.raw()
    calls = []
    for number in ("702", "719"):
        invite = r.request("INVITE", f"sip:{number}@{r.domain}", f"<sip:{number}@{r.domain}>", sdp=offer(30000))
        answer = r.authorised(invite)
        same(answer.status, 200, number)
        r.ack(invite, answer)
        calls.append((invite, answer, s.facts()["id"]))
        time.sleep(1)
    (first, first_ok, one), (second, second_ok, two) = calls
    replaces = quote(f"{second.call_id};to-tag={second_ok.tag('To')};from-tag={second.tag('From')}", safe="")
    r.send(r.request("REFER", re.search(r"<([^>]+)>", first_ok.get("Contact")).group(1), first_ok.get("To"),
                     {"Refer-To": f"<sip:719@{r.domain}?Replaces={replaces}>"}, call_id=first.call_id,
                     tag=first.tag("From")))
    same(r.final(12).status, 202, "REFER")  # FreeSWITCH takes 5 s when no RTP comes
    f = s.facts(one)
    same((f["refers"][0]["referTo"], f["refers"][0]["replaces"], f["refers"][0]["status"]), ("719", True, 202), "facts")
    for c in (one, two):
        same(s.facts(c, "ended", 10)["endedBy"], "bench", f"{c} after the transfer")


# Ringing the app

def test_ring_with_headers(s: Suite) -> None:
    p = s.phone()
    call = s.ring(name="Lee, O'Brien", called="+61355501201", calledLabel='Sales "A"',
                  alsoRinging=["Mia's desk phone", "Front desk, DECT"], repeat=3, lastAnswered="Mia Chen",
                  lastAnsweredAt="2026-10-27T03:15:00Z", headers={"X-VP-Extra": "odd;;"})
    invite = until(lambda: s.sip(call, "bench"), 5)[0]
    for line in ('X-VP-Called: +61355501201;label="Sales \\"A\\""',
                 'X-VP-Also-Ringing: "Mia\'s desk phone", "Front desk, DECT"', "X-VP-Repeat: 3",
                 'X-VP-Last-Answered: "Mia Chen";at=2026-10-27T03:15:00Z', "X-VP-Extra: odd;;"):
        true(line in invite, f"missing {line} in {invite}")
    true("Lee, O\u2019Brien" in invite and "0355501234" in invite, f"caller missing in {invite}")
    true("X-Bench" not in invite, "the bench's own header reached the app")
    p.answer("call answer 180")
    p.answer("call answer 200")
    f = s.facts(call, "answered")
    time.sleep(2)
    f = s.facts(call)
    same((f["rang"], f["srtp"]["good"]), (True, True), "outcome")
    p.do("call hangup")
    same(s.facts(call, "ended")["endedBy"], "app", "endedBy")


def test_ring_anonymous(s: Suite) -> None:
    s.phone()
    invite = until(lambda c=s.ring(anonymous=True): s.sip(c, "bench"), 5)[0]
    sender = re.search(r"^From: (.*)$", invite, re.MULTILINE).group(1)
    true("anonymous" in sender.lower() and "0355501234" not in invite, invite)


def test_app_declines_and_redirects(s: Suite) -> None:
    p = s.phone()
    for command, status in (("call answer 486", 486), ("call answer 302 sip:*97@bench.voiceplatform.test", 302)):
        call = s.ring()
        until(lambda: s.sip(call, "bench"), 5)
        p.answer(command)
        f = s.facts(call, "ended")
        same((f["finalStatus"], f["endedBy"]), (status, "app"), command)


def test_caller_hangs_up_first_and_answered_elsewhere(s: Suite) -> None:
    p = s.phone()
    for script in ("cancel", "elsewhere"):
        call = s.ring(script, after=2)
        until(lambda: s.sip(call, "bench"), 5)
        p.answer("call answer 180")
        f = s.facts(call, "ended")
        same((f["endedBy"], f["finalStatus"], f["rang"]), ("bench", 487, True), script)
        cancel = next(m for m in s.sip(call, "bench") if m.startswith("CANCEL"))
        same(bool(re.search(r"^Reason: SIP;\s*cause=200", cancel, re.MULTILINE)), script == "elsewhere",
             f"{script}: Reason cause 200 in {cancel}")


def answered(s: Suite, p: Phone, script: str, **more) -> str:
    call = s.ring(script, **more)
    until(lambda: s.sip(call, "bench"), 5)
    p.answer("call answer 200")
    s.facts(call, "answered")
    return call


def test_caller_hangs_up_after_answer(s: Suite) -> None:
    f = s.facts(answered(s, s.phone(), "hangup", after=2), "ended")
    same((f["endedBy"], f["finalStatus"]), ("bench", 200), "outcome")


def test_far_end_holds_and_resumes(s: Suite) -> None:
    call = answered(s, s.phone(), "hold", after=1)
    f = until(lambda: (f := s.facts(call)) and len(f["reinvites"]) == 2 and f["reinvites"][1]["status"] and f, 10)
    same([r["direction"] for r in f["reinvites"]], ["sendonly", "sendrecv"], "re-INVITEs")


def test_far_end_acts_on_request(s: Suite) -> None:
    call = answered(s, s.phone(), "answer")
    s.api("POST", f"/calls/{call}/do", {"action": "hold"})
    until(lambda: s.facts(call)["mediaDirection"] == "recvonly", 5)
    s.api("POST", f"/calls/{call}/do", {"action": "resume"})
    until(lambda: s.facts(call)["mediaDirection"] == "sendrecv", 5)
    s.api("POST", f"/calls/{call}/do", {"action": "hangup"})
    same(s.facts(call, "ended")["endedBy"], "bench", "endedBy")


def test_far_end_refers(s: Suite) -> None:
    for script, replaces in (("refer", False), ("refer-replaces", True)):
        p = s.phone()
        call = answered(s, p, script, after=1)
        until(lambda: s.facts(call)["refers"], 8)
        same(s.facts(call)["refers"][0]["replaces"], replaces, script)
        new = until(lambda: next((c for c in s.api("GET", "/calls")["calls"]
                                  if c["direction"] == "fromApp" and c["number"] == "719"
                                  and c["replaces"] == replaces), None), 8)
        same(s.facts(new["id"], "answered")["finalStatus"], 200, f"{script}: the new call")
        s.clean()


def test_late_offer(s: Suite) -> None:
    call = answered(s, s.phone(), "late-offer")
    true("m=audio" not in s.sip(call, "bench")[0], "the INVITE had an offer")
    time.sleep(2)
    f = s.facts(call)
    same((f["state"], f["srtp"]["offered"], f["srtp"]["answered"], f["srtp"]["good"]), ("answered", True, True, True),
         "late offer")
    same(s.api("GET", "/health")["violations"], [], "violations")


# SRTP faults: a client with mandatory SRTP passes, a careless one is caught

def test_srtp_faults_on_outgoing_calls(s: Suite) -> None:
    p = s.phone()
    for number, kind in (("731", "plain-answer"), ("732", "plain-early-media"), ("733", "drop-srtp"),
                         ("734", "hold-plain"), ("735", "refused-488")):
        call = s.dial(p, number, None)
        f = until(lambda: (f := s.facts(call))["fault"]["verdict"] != "pending" and f, 15)
        same((f["fault"]["kind"], f["fault"]["verdict"]), (kind, "pass"), f"{number}: {f['fault']}")
        p.do("call hangup_all")
        s.facts(call, "ended")


def test_srtp_plain_offer_is_refused(s: Suite) -> None:
    p = s.phone()
    call = s.ring("plain-offer")
    p.do("call answer 200")  # nothing to answer: pjsua refuses it by itself
    f = s.facts(call, "ended")
    same((f["finalStatus"], f["fault"]["verdict"], f["fault"]["appDid"]), (488, "pass", "refused"), "plain offer")


def test_srtp_faults_on_incoming_calls(s: Suite) -> None:
    p = s.phone()
    for script in ("drop-srtp", "hold-plain", "late-offer-plain"):
        call = answered(s, p, script, after=1)
        f = until(lambda: (f := s.facts(call))["fault"]["verdict"] != "pending" and f, 12)
        same(f["fault"]["verdict"], "pass", f"{script}: {f['fault']}")
        p.do("call hangup_all")
        s.facts(call, "ended")


def test_srtp_careless_client_is_caught(s: Suite) -> None:
    r = s.raw()
    media = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    media.bind(("127.0.0.1", 0))
    media.settimeout(3)
    invite = r.request("INVITE", f"sip:731@{r.domain}", f"<sip:731@{r.domain}>", sdp=offer(media.getsockname()[1]))
    answer = r.authorised(invite)
    r.ack(invite, answer)
    port = int(re.search(r"m=audio (\d+) RTP/AVP", answer.sdp).group(1))
    data, _ = media.recvfrom(2000)
    same((data[0], data[1] & 0x7F, len(data)), (0x80, 8, 172), "the bench's plain RTP")
    for i in range(5):
        media.sendto(bytes([0x80, 8, 0, i, 0, 0, 0, 0, 0, 0, 0, 1]) + b"\xd5" * 160, ("127.0.0.1", port))
    f = until(lambda: (f := s.facts())["fault"]["verdict"] != "pending" and f, 6)
    same((f["fault"]["verdict"], f["fault"]["appDid"], f["fault"]["plainPacketsFromApp"]), ("fail", "carriedOn", 5),
         "a client that carries on")
    r.bye(invite, answer)
    media.close()


def test_srtp_plain_offer_from_the_app(s: Suite) -> None:
    r = s.raw()
    invite = r.request("INVITE", f"sip:701@{r.domain}", f"<sip:701@{r.domain}>", sdp=offer(30000, secure=False))
    answer = r.authorised(invite)
    same(answer.status, 488, "status")
    r.ack(invite, answer)
    true(any(v["kind"] == "plain-rtp" for v in s.api("GET", "/health")["violations"]), "no violation recorded")


# The bench itself

def test_restart_and_register_again(s: Suite) -> None:
    p = s.phone()
    s.api("POST", "/restart", {"downSeconds": 2})
    same(s.api("GET", "/check")["registration"], 200, "the bench's own check")
    p.do("acc reg")
    until(lambda: s.api("GET", "/health")["registrations"], 30)
    call = s.dial(p, "701")
    same(s.facts(call)["finalStatus"], 200, "a call after the restart")


def test_control_is_for_local_tools_only(s: Suite) -> None:
    for headers in ({"Origin": "https://example.com"}, {"Host": "example.com"}):
        try:
            s.api("GET", "/health", headers=headers)
            raise AssertionError(f"allowed {headers}")
        except urllib.error.HTTPError as e:
            same(e.code, 403, str(headers))
    try:
        s.ring(user="app3")
        raise AssertionError("rang a user who isn't registered")
    except urllib.error.HTTPError as e:
        same(e.code, 409, "ring without a registration")


# The supervised phone test, with this computer playing all three parts

def test_phone_mode(s: Suite) -> None:
    named = os.environ.get("VP_SIP_BENCH_TEST_ADDRESSES", "").split(",")
    if len(named) != 3:
        raise Skip("set VP_SIP_BENCH_TEST_ADDRESSES to three private addresses of this computer: "
                   "the bench's, the phone's, a stranger's")
    mac, phone, stranger = named
    old = s.users["users"][0]["password"]
    s.bench("down")
    try:
        s.up("--phone", mac, "--allow", phone, "--minutes", "5")
        s.address = phone
        phone_mode(s, mac, phone, stranger, old)
    finally:
        s.clean()
        s.bench("down")
        s.up()


def phone_mode(s: Suite, mac: str, phone: str, stranger: str, old: str) -> None:
    true(s.users["users"][0]["password"] != old, "the passwords are the last run's")
    same(s.info["outboundProxy"], f"sip:{mac}:{s.port};transport=tls", "outboundProxy")

    # Only the one port, and only for the phone.
    for port in (s.control, s.port + 10, s.port + 11):
        for source in (phone, stranger):
            same(reach(mac, port, source), False, f"port {port} from {source}")
    before = s.api("GET", "/health")["phone"]["dropped"]
    for _ in range(3):
        same(knock(mac, s.port, stranger), b"", "a TLS hello from a stranger")
    same(s.api("GET", "/health")["phone"]["dropped"], before + 3, "dropped")
    true(knock(mac, s.port, phone), "a TLS hello from the phone got nothing")
    same(s.api("GET", "/trace")["messages"], [], "trace")

    # A real phone: heard, a second late, with its media on the bench's one address.
    p = s.phone()
    call = s.dial(p, "720")
    heard = s.folder / "late.wav"
    p.do(f"call playwav start -1 {s.tone}")
    p.do(f"call recwav start -1 {heard}")
    time.sleep(4)
    p.do("call recwav stop -1")
    f = s.facts(call)
    same((f["scenario"], f["srtp"]["good"]), ("echo-delayed", True), "720")
    true(f["sound"]["fromApp"]["packets"] > 150 and not f["sound"]["fromApp"]["gaps"], f"{f['sound']}")
    true(measure(heard)["rmsDbfs"] > -30, f"the phone heard {measure(heard)}")
    for text in s.sip(call, "bench"):
        true("c=IN IP4 127" not in text and "localhost" not in text, f"loopback offered to the phone:\n{text}")

    # Media ports: the stranger's packets go nowhere, whatever they say.
    answer = next(t for t in s.sip(call, "bench") if t.startswith("SIP/2.0 200") and "m=audio" in t)
    media = int(re.search(r"m=audio (\d+)", answer).group(1))
    dropped = s.api("GET", "/health")["phone"]["dropped"]
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((stranger, 0))
        sock.settimeout(1)
        for i in range(20):
            sock.sendto(bytes([0x80, 8, 0, i]) + bytes(168), (mac, media))
        try:
            sock.recv(100)
            raise AssertionError("a stranger got media")
        except TimeoutError:
            pass
    same(s.api("GET", "/health")["phone"]["dropped"], dropped + 20, "dropped media packets")
    same(s.facts(call)["srtp"]["good"], True, "the call after a stranger's packets")
    p.do("call hangup")
    s.facts(call, "ended")

    # Rings ten seconds after the command.
    start = time.monotonic()
    call = s.ring("answer", delay=10)
    until(lambda: s.sip(call, "bench"), 15)
    true(9.5 < time.monotonic() - start < 12, f"rang after {time.monotonic() - start:.1f} s")
    p.answer("call answer 200")
    s.facts(call, "answered")
    time.sleep(2)
    same(s.facts(call)["srtp"]["good"], True, "the ringing call")
    p.do("call hangup")

    # A fault and an app transfer still work through the media relay.
    for number, kind in (("731", "plain-answer"), ("733", "drop-srtp")):
        call = s.dial(p, number, None)
        f = until(lambda: (f := s.facts(call))["fault"]["verdict"] != "pending" and f, 15)
        same((f["fault"]["kind"], f["fault"]["verdict"]), (kind, "pass"), f"{f['fault']}")
        p.do("call hangup_all")
    true(s.api("GET", "/check")["othersOnTheNetwork"] == "dropped", "the bench's own check")

    # And an emergency number is still refused, loudly.
    r = s.raw()
    r.send(r.request("INVITE", f"sip:000@{r.domain}", f"<sip:000@{r.domain}>", sdp=offer(30000, address=phone)))
    same(r.final(5).status, 403, "000")
    same(s.bench("status").returncode, 3, "status after 000")


def reach(address: str, port: int, source: str) -> bool:
    try:
        socket.create_connection((address, port), timeout=3, source_address=(source, 0)).close()
        return True
    except OSError:
        return False


def test_phone_mode_stops_by_itself(s: Suite) -> None:
    named = os.environ.get("VP_SIP_BENCH_TEST_ADDRESSES", "").split(",")
    if len(named) != 3:
        raise Skip("needs VP_SIP_BENCH_TEST_ADDRESSES")
    s.bench("down")
    try:
        s.up("--phone", named[0], "--allow", named[1], "--minutes", "1")
        pid = s.info["pid"]
        true(reach(named[0], s.port, named[1]), "not open")
        until(lambda: not (s.folder / "run/ready.json").exists(), 75, 1)
        until(lambda: not reach(named[0], s.port, named[1]), 10)
        until(lambda: not running(pid), 15)
        true("the time is up" in (s.folder / "run/bench.log").read_text(), "no word of the time limit")
        true(not (s.folder / "run/users.json").exists(), "the passwords were kept")

        # And when it hangs, `down` still ends it, FreeSWITCH included.
        s.up("--phone", named[0], "--allow", named[1], "--minutes", "5")
        engine = int((s.folder / "run/engine.pid").read_text())
        os.kill(s.info["pid"], signal.SIGSTOP)
        s.bench("down")
        true(not reach(named[0], s.port, named[1]), "still open after down")
        true(not running(s.info["pid"]) and not running(engine), "still running after down")
    finally:
        s.bench("down")
        s.up()


def running(pid: int) -> bool:
    state = subprocess.run(["ps", "-p", str(pid), "-o", "stat="], capture_output=True, text=True).stdout.strip()
    return bool(state) and not state.startswith("Z")


# Last: it fails the run it is in, on purpose

def test_zz_emergency_numbers(s: Suite) -> None:
    rows = [line.partition("\t") for line in TABLE.read_text(encoding="utf-8").split("\n")]
    emergency = [n for kind, _, n in rows if kind == "E"]
    others = [n for kind, _, n in rows if kind == "N" and re.search(r"\d", n)]
    true(len(emergency) > 200 and len(others) > 50, "the shared table is missing")
    r = s.raw()
    for n in emergency:
        uri = f"sip:{quote(n, safe='')}@{r.domain}"
        invite = r.request("INVITE", uri, f"<{uri}>", sdp=offer(30000))
        r.send(invite)
        answer = r.final(5)
        same(answer and answer.status, 403, repr(n))
        r.ack(invite, answer)
    same(s.api("GET", "/health")["emergencyViolations"], len(emergency), "violations")
    for n in others:
        uri = f"sip:{quote(n, safe='')}@{r.domain}"
        invite = r.request("INVITE", uri, f"<{uri}>", sdp=offer(30000))
        r.send(invite)
        answer = r.final(5)
        true(answer and answer.status != 403, f"{n!r} was refused as an emergency number")
        r.ack(invite, answer)
    same(s.api("GET", "/health")["emergencyViolations"], len(emergency), "violations after the near misses")
    r.send(r.request("REFER", f"sip:x@{r.domain}", f"<sip:x@{r.domain}>;tag=1", {"Refer-To": f"<sip:112@{r.domain}>"}))
    same(r.final(5).status, 403, "REFER")
    # A redirect to one: FreeSWITCH must see a decline instead.
    p = s.phone()
    call = s.ring()
    until(lambda: s.sip(call, "bench"), 5)
    p.answer("call answer 302 sip:000@bench.voiceplatform.test")
    same(s.facts(call, "ended")["finalStatus"], 486, "redirect")
    total = len(emergency) + 2
    same(s.api("POST", "/reset", {})["emergencyViolations"], total, "violations after a reset")
    same(s.bench("status").returncode, 3, "status")
    true((s.folder / "run/EMERGENCY_FAILURE").exists(), "no failure file")
    for x in s.phones:
        x.stop()
    s.phones = []
    same(s.bench("down").returncode, 3, "down")
    true("EMERGENCY NUMBER REACHED THE BENCH" in (s.folder / "run/bench.log").read_text(), "it was not loud")


def main(args) -> int:
    client.pjsua()
    tests = [(n[5:], f) for n, f in globals().items() if n.startswith("test_")]
    if args.only:
        tests = [(n, f) for n, f in tests if any(o in n for o in args.only)]
    results = []
    with tempfile.TemporaryDirectory(prefix="vp-sip-bench-") as tmp:
        s = Suite(Path(tmp), args.any_engine)
        s.up()
        try:
            for name, test in tests:
                start = time.monotonic()
                try:
                    test(s)
                    outcome, detail = "pass", ""
                except Skip as e:
                    outcome, detail = "skip", str(e)
                except Exception as e:
                    outcome = "fail"
                    detail = f"{type(e).__name__}: {e}"
                    if not isinstance(e, AssertionError):
                        detail += "\n" + traceback.format_exc()
                results.append({"test": name, "outcome": outcome, "seconds": round(time.monotonic() - start, 1),
                                "detail": detail})
                print(f"{outcome.upper():5} {name} ({results[-1]['seconds']} s)" + (f"\n      {detail}" if detail else ""),
                      flush=True)
                if outcome == "fail" and os.environ.get("VP_SIP_BENCH_KEEP"):
                    keep = Path(os.environ["VP_SIP_BENCH_KEEP"])
                    keep.mkdir(parents=True, exist_ok=True)
                    (keep / f"{name}.trace").write_text((s.folder / "run/trace.log").read_text())
                try:
                    s.clean()
                except (OSError, ValueError):
                    pass  # the last test stops the bench
        finally:
            for p in s.phones:
                p.stop()
            s.bench("down", "--wipe")
    failed = sum(r["outcome"] == "fail" for r in results)
    print(json.dumps({"ok": failed == 0, "passed": sum(r["outcome"] == "pass" for r in results), "failed": failed,
                      "skipped": sum(r["outcome"] == "skip" for r in results), "results": results}))
    return 1 if failed or not results else 0


if __name__ == "__main__":
    sys.exit("run it with: bench.sh selftest")
