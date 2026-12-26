"""The bench: FreeSWITCH, the relay and the scripts that act as the far end."""

import asyncio
import json
import os
import re
import secrets
import shutil
import socket
import time
from pathlib import Path
from urllib.parse import quote

from .calls import ACTIONS, DOMAIN, SCRIPTS, USERS, Call, Fault
from .engine import Engine, EngineError, ensure_certificates, find, kill_leftover, new_uuid
from .level import measure
from .phone import PhoneMode
from .probe import knock, probe
from .relay import PROBE, Relay

RING_FIELDS = {"again", "ownContact", "user", "script", "after", "from", "name", "anonymous", "called", "calledLabel", "alsoRinging",
               "repeat", "lastAnswered", "lastAnsweredAt", "headers", "delay"}
NUMBER = re.compile(r"^\+?[0-9]{1,15}$")


class RequestError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status


def quoted(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


class Bench:
    def __init__(self, run: Path, port: int, control_port: int, any_engine: bool = False,
                 phone: PhoneMode | None = None):
        self.phone = phone
        # A phone test has its own CA, so nothing else ever trusts it.
        self.certs = run / "phone" if phone else run
        self.until = time.time() + phone.minutes * 60 if phone else None
        self.run = run
        self.port = port
        self.control_port = control_port
        self.engine_port = port + 10
        self.event_port = port + 11
        self.info = find(any_engine)
        self.engine = Engine(run, self.info, self.engine_port, self.event_port, self.certs)
        self.relay: Relay | None = None
        self.passwords: dict[str, str] = {}
        self.started = time.monotonic()
        self.tasks: set[asyncio.Task] = set()
        self.jobs: dict[str, asyncio.Future] = {}
        self.busy = asyncio.Lock()

    # Start and stop

    async def start(self) -> None:
        for p in (self.port, self.control_port, self.engine_port, self.event_port):
            with socket.socket() as probe_socket:
                probe_socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                try:
                    probe_socket.bind(("127.0.0.1", p))
                except OSError:
                    raise EngineError(f"port {p} is in use; another bench may be running "
                                      "(VP_SIP_BENCH_PORT moves this one)") from None
        ensure_certificates(self.certs, self.phone.address if self.phone else None)
        for stale in ("EMERGENCY_FAILURE", "result.json", "ready.json"):
            (self.run / stale).unlink(missing_ok=True)
        kill_leftover(self.run)
        shutil.rmtree(self.run / "db", ignore_errors=True)
        shutil.rmtree(self.run / "recordings", ignore_errors=True)
        self.passwords = {name: secrets.token_urlsafe(24) for name, _ in USERS}
        self.passwords["far1"] = secrets.token_urlsafe(24)
        self.passwords[PROBE] = secrets.token_urlsafe(24)
        self._write_users()
        self.relay = Relay(self.run, self.port, self.engine_port, self.certs, self.phone)
        self.relay.on_ended = self._ended
        self.relay.on_answered = self._answered
        await self.engine.start(self.passwords, self._event)
        await self.relay.listen()
        await self.check()

    async def check(self) -> dict:
        """Signs in as an app would: TLS checked against the CA and the name,
        then a REGISTER with digest. An open port alone proves neither."""
        found = await asyncio.to_thread(probe, self.port, str(self.certs / "ca.pem"), DOMAIN, self.passwords[PROBE])
        if found["registration"] != 200:
            raise EngineError(f"the bench's own registration got {found['registration']}")
        if self.phone:
            # From this computer, which is not the phone, so it must be cut off.
            if await asyncio.to_thread(knock, self.phone.address, self.port):
                raise EngineError(f"{self.phone.address} answered something that isn't the phone")
            found["othersOnTheNetwork"] = "dropped"
        return found

    async def stop(self) -> None:
        for t in list(self.tasks):
            t.cancel()
        if self.relay:
            await self.relay.drop_all()
        await self.engine.stop()
        shutil.rmtree(self.run / "recordings", ignore_errors=True)
        shutil.rmtree(self.run / "conf", ignore_errors=True)
        for secret in ("users.json", "freeswitch.xml.fsxml"):
            (self.run / secret).unlink(missing_ok=True)

    def _write_users(self) -> None:
        path = self.run / "users.json"
        path.unlink(missing_ok=True)
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump({"domain": DOMAIN, "outboundProxy": self.proxy, "users": [
                {"name": name, "authUsername": name, "password": self.passwords[name], "displayName": display,
                 "instanceId": f"urn:uuid:{new_uuid()}", "expiresSeconds": 3600} for name, display in USERS]},
                f, indent=2)

    @property
    def proxy(self) -> str:
        return f"sip:{self.host}:{self.port};transport=tls"

    @property
    def host(self) -> str:
        return self.phone.address if self.phone else "localhost"

    def ready(self) -> dict:
        return {"version": 1, "pid": os.getpid(), "sipHost": self.host, "sipTlsPort": self.port,
                "outboundProxy": self.proxy, "sipDomain": DOMAIN,
                "controlUrl": f"http://127.0.0.1:{self.control_port}", "controlPort": self.control_port,
                "caFile": str(self.certs / "ca.pem"), "usersFile": str(self.run / "users.json"),
                "traceFile": str(self.run / "trace.log"), "phone": self.phone_facts()}

    def phone_facts(self) -> dict | None:
        if not self.phone:
            return None
        return {"address": self.phone.address, "allow": self.phone.allow,
                "secondsLeft": max(0, round(self.until - time.time())), "dropped": self.phone.dropped}

    def result(self) -> dict:
        r = self.relay
        return {"ok": not (r.violations or r.emergencies), "emergencyViolations": r.emergencies,
                "violations": r.violations, "calls": [c.facts() for c in r.calls]}

    def spawn(self, work) -> None:
        task = asyncio.create_task(work)
        self.tasks.add(task)

        def done(t: asyncio.Task) -> None:
            self.tasks.discard(t)
            if not t.cancelled() and t.exception():
                self.relay.violation("bench-error", f"a script failed: {t.exception()!r}")
        task.add_done_callback(done)

    # FreeSWITCH's events

    def _event(self, e: dict) -> None:
        kind = e.get("Event-Name")
        if kind == "LOG":
            if "unprotect" in e.get("text", ""):
                for c in self.relay.calls:
                    if c.uuid and c.uuid == e.get("uuid"):
                        c.decrypt_errors += 1
            return
        if kind == "BACKGROUND_JOB":
            job = self.jobs.pop(e.get("Job-UUID", ""), None)
            if job and not job.done():
                job.set_result(e.get("_body", "").strip())
            return
        uuid = e.get("Unique-ID", "")
        call = next((c for c in self.relay.calls if c.uuid == uuid), None)
        if call is None:
            call = self.relay.by_sip_id.get(e.get("variable_sip_call_id", ""))
            if call is None:
                return
            call.uuid = uuid
        if kind == "CHANNEL_ANSWER":
            self.spawn(self._record(call))
        elif kind == "DTMF":
            call.dtmf += e.get("DTMF-Digit", "")
            call.poke()
        elif kind == "CHANNEL_HANGUP_COMPLETE":
            self._media(call, lambda name: e.get(f"variable_{name}"))
            self.spawn(self._level(call))
            if call.state != "ended":
                self.relay.ended(call, "bench", e.get("Hangup-Cause"))

    def _recording(self, call: Call) -> Path:
        return self.run / "recordings" / f"{call.id}.wav"

    async def _level(self, call: Call) -> None:
        """How loud the app was, then the recording goes."""
        path = self._recording(call)
        try:
            # In a thread: a long recording takes a second to measure, and the
            # sound of a call that is still up would stop for that long.
            call.audio = await asyncio.to_thread(measure, path) or call.audio
        finally:
            path.unlink(missing_ok=True)
            # FreeSWITCH may still be closing it, and could make it again.
            asyncio.get_running_loop().call_later(1.0, lambda: path.unlink(missing_ok=True))
            call.media_done.set()

    async def _record(self, call: Call) -> None:
        await self.engine.api(f"uuid_setvar_multi {call.uuid} "
                              "RECORD_READ_ONLY=true;enable_file_write_buffering=false")
        await self.engine.api(f"uuid_record {call.uuid} start {self._recording(call)} 600")

    def _media(self, call: Call, get) -> None:
        def number(name: str) -> int:
            v = get(name) or ""
            return int(v) if v.isdigit() else 0
        call.packets = [number("rtp_audio_in_media_packet_count"), number("rtp_audio_out_media_packet_count")]
        call.codec = (get("rtp_use_codec_name") or get("read_codec") or "").lower() or call.codec

    async def refresh(self, call: Call) -> None:
        """RTP counts for a call that is still up; the final ones once it ends."""
        if call.state == "ended":
            if call.uuid and not call.media_done.is_set():
                try:
                    await asyncio.wait_for(call.media_done.wait(), 3)
                except TimeoutError:
                    pass
            return
        if not call.uuid or call.answered_at is None:
            return
        await self.engine.api(f"uuid_set_media_stats {call.uuid}")
        values = {}
        for name in ("rtp_audio_in_media_packet_count", "rtp_audio_out_media_packet_count", "rtp_use_codec_name",
                     "read_codec"):
            v = await self.engine.api(f"uuid_getvar {call.uuid} {name}")
            values[name] = None if v.startswith(("_undef_", "-ERR")) else v
        self._media(call, values.get)
        call.audio = await asyncio.to_thread(measure, self._recording(call)) or call.audio

    # The far end

    def _answered(self, call: Call) -> None:
        if call.direction == "fromApp" and call.scenario in ("remote-hold", "drop-srtp", "hold-plain"):
            self.spawn(self._later(call))

    async def _later(self, call: Call) -> None:
        await asyncio.sleep(3)
        if call.scenario == "remote-hold":
            await self.act(call, "hold")
            await asyncio.sleep(4)
            await self.act(call, "resume")
        else:
            await self.act(call, call.scenario)

    def _ended(self, call: Call) -> None:
        if call.scenario == "calls-back" and call.answered_at:
            self.spawn(self._call_back(call.user))

    async def _call_back(self, user: str) -> None:
        await asyncio.sleep(5)
        await self.ring({"user": user, "name": "Bench callback", "from": "0355500708"})

    async def ring(self, want: dict) -> Call:
        """Starts an incoming call. The relay adds the X-VP-* headers and any fault."""
        unknown = set(want) - RING_FIELDS
        if unknown:
            raise RequestError(400, f"unknown field: {', '.join(sorted(unknown))}")
        user, script = want.get("user"), want.get("script", "answer")
        if user not in dict(USERS):
            raise RequestError(400, "user must be app1, app2 or app3")
        if script not in SCRIPTS:
            raise RequestError(400, f"script must be one of: {', '.join(SCRIPTS)}")
        delay = want.get("delay", 0)
        if not isinstance(delay, (int, float)) or not 0 <= delay <= 120:
            raise RequestError(400, "delay must be 0 to 120 seconds")
        if user not in self.relay.registrations:
            raise RequestError(409, f"{user} is not registered")
        caller = want.get("from", "0355501234")
        name = want.get("name", "Dr Lee's rooms")
        if not isinstance(caller, str) or not NUMBER.match(caller):
            raise RequestError(400, "from must be a number, for example 0355501234")
        # These end FreeSWITCH's variable list or start one of its expansions.
        name = re.sub(r"[\x00-\x1f\x7f\"\\{}\[\]<>$^]", "", str(name)).replace("'", "\u2019")[:80]
        after = want.get("after", 30 if script == "answer" else 3)
        if not isinstance(after, (int, float)) or not 0 <= after <= 600:
            raise RequestError(400, "after must be 0 to 600 seconds")
        headers = self._headers(want)
        again = want.get("again")
        if again is not None and (not isinstance(again, (int, float)) or not 0 <= again <= 20):
            raise RequestError(400, "again must be 0 to 20 seconds")

        call = self.relay.new_call("toApp", user, caller, script, SCRIPTS[script])
        call.uuid = new_uuid()
        call.headers = headers
        call.again = again
        call.own_contact = want.get("ownContact") is True
        # "^^|" makes "|" the separator, so names may hold commas.
        values = [f"origination_uuid={call.uuid}", f"sip_h_X-Bench-Id={call.id}", "originate_timeout=30",
                  "ignore_early_media=true"]
        if want.get("anonymous"):
            values.append("sip_from_uri=sip:anonymous@anonymous.invalid")
            call.number = caller = "anonymous"
            name = "Anonymous"
            headers["Privacy"] = "id"
        values += [f"origination_caller_id_number={caller}", f"origination_caller_id_name='{name.replace('|', '')}'"]
        if SCRIPTS[script] or script == "late-offer":
            values.append("absolute_codec_string=PCMA")
        self.spawn(self._originate(call, delay, "{^^|" + "|".join(values) + "}"
                                   f"user/{user}@{DOMAIN} &bridge(loopback/music/far)"))
        self.spawn(self._script(call, script, after, delay))
        return call

    def _headers(self, want: dict) -> dict[str, str]:
        out: dict[str, str] = {}
        if want.get("called") or want.get("calledLabel"):
            out["X-VP-Called"] = want.get("called") or ""
            if want.get("calledLabel"):
                out["X-VP-Called"] += f";label={quoted(want['calledLabel'])}"
        if want.get("alsoRinging"):
            out["X-VP-Also-Ringing"] = ", ".join(quoted(n) for n in want["alsoRinging"])
        if want.get("repeat") is not None:
            out["X-VP-Repeat"] = str(want["repeat"])
        if want.get("lastAnswered"):
            out["X-VP-Last-Answered"] = quoted(want["lastAnswered"])
            if want.get("lastAnsweredAt"):
                out["X-VP-Last-Answered"] += f";at={want['lastAnsweredAt']}"
        for name, value in (want.get("headers") or {}).items():
            if not re.match(r"^X-VP-[A-Za-z0-9-]+$", name):
                raise RequestError(400, "headers may only be X-VP-* ones")
            out[name] = str(value)
        if any(re.search(r"[\r\n\x00]", v) for v in out.values()):
            raise RequestError(400, "a header value has a line break in it")
        return out

    async def _originate(self, call: Call, delay: float, command: str) -> None:
        await asyncio.sleep(delay)
        job = new_uuid()
        self.jobs[job] = asyncio.get_running_loop().create_future()
        await self.engine.events.background("originate " + command, job)
        result = await self.jobs[job] if job in self.jobs else ""
        if result.startswith("-ERR") and not call.sip_id:
            call.media_done.set()
            self.relay.ended(call, "bench", f"never sent: {result[5:]}")

    async def _script(self, call: Call, script: str, after: float, delay: float) -> None:
        await asyncio.sleep(delay)
        if script in ("cancel", "elsewhere"):
            await call.wait_for("ringing", 30)
            await asyncio.sleep(after)
            if call.state != "ended":
                cause = "LOSE_RACE" if script == "elsewhere" else "ORIGINATOR_CANCEL"
                await self.engine.api(f"uuid_kill {call.uuid} {cause}")
            return
        if not await call.wait_for("answered", 40):
            return
        if script in ("answer", "hangup"):
            await asyncio.sleep(after)
            return await self.act(call, "hangup")
        if script in ACTIONS:
            await asyncio.sleep(after)
            await self.act(call, script)
            if script == "hold":
                await asyncio.sleep(4)
                await self.act(call, "resume")
        # Time for the app to react, and for a tester to listen.
        await asyncio.sleep(10)
        await self.act(call, "hangup")

    async def act(self, call: Call, action: str) -> None:
        if action not in ACTIONS:
            raise RequestError(400, f"action must be one of: {', '.join(ACTIONS)}")
        if call.state == "ended" or not call.uuid:
            return
        if call.state != "answered" and action != "hangup":
            raise RequestError(409, f"{call.id} is not answered")
        if action in ("drop-srtp", "hold-plain"):
            call.fault = call.fault or Fault(action)
            call.pending_fault = action
        commands = {
            "hold": f"uuid_hold {call.uuid}", "hold-plain": f"uuid_hold {call.uuid}",
            "resume": f"uuid_hold off {call.uuid}", "drop-srtp": f"uuid_media_reneg {call.uuid}",
            "hangup": f"uuid_kill {call.uuid} NORMAL_CLEARING",
            "refer": f"uuid_deflect {call.uuid} sip:719@{DOMAIN}",
        }
        command = commands.get(action) or await self._replaces_command(call)
        # Right after the answer FreeSWITCH refuses until it has the ACK.
        for _ in range(10):
            answer = await self.engine.api(command)
            if not answer.startswith("-ERR") or call.state == "ended":
                return
            await asyncio.sleep(0.2)
        if call.state != "ended":
            raise RequestError(502, f"FreeSWITCH refused {action}: {answer[5:]}")

    async def _replaces_command(self, call: Call) -> str:
        """Sets up a second call on the bench and names it in the Refer-To."""
        leg = new_uuid()
        dial = (f"{{origination_uuid={leg},sip_auth_username=far1,sip_auth_password={self.passwords['far1']},"
                f"sip_from_uri=sip:far1@{DOMAIN}}}sofia/bench/719@127.0.0.1:{self.engine_port};transport=tls &park")
        answer = await self.engine.api("originate " + dial)
        if not answer.startswith("+OK"):
            raise RequestError(502, f"the second call failed: {answer}")
        call_id, to_tag, from_tag = [await self.engine.api(f"uuid_getvar {leg} {v}")
                                     for v in ("sip_call_id", "sip_to_tag", "sip_from_tag")]
        replaces = quote(f"{call_id};to-tag={to_tag};from-tag={from_tag}", safe="")
        return f"uuid_deflect {call.uuid} sip:719@{DOMAIN}?Replaces={replaces}"

    # Whole-bench commands

    async def reset(self) -> None:
        async with self.busy:
            for t in list(self.tasks):
                t.cancel()
            await self.engine.api("hupall NORMAL_CLEARING")
            for _ in range(50):
                if (await self.engine.api("show channels count")).startswith("0 "):
                    break
                await asyncio.sleep(0.1)
            await asyncio.sleep(0.2)  # the app's answers to the BYEs
            self.relay.reset()

    async def restart(self, down: float) -> None:
        async with self.busy:
            for t in list(self.tasks):
                t.cancel()
            await self.relay.drop_all()
            await self.engine.stop()
            for c in self.relay.calls:
                c.media_done.set()
                self.relay.ended(c, "bench", "restart")
            await asyncio.sleep(down)
            self.engine = Engine(self.run, self.info, self.engine_port, self.event_port, self.certs)
            await self.engine.start(self.passwords, self._event)
            await self.relay.listen()
            await self.check()

    def health(self) -> dict:
        r = self.relay
        return {"ok": r.emergencies == 0 and not r.violations, "pid": os.getpid(),
                "engine": {k: self.info[k] for k in ("name", "version", "pinned", "path")},
                "uptimeSeconds": round(time.monotonic() - self.started),
                "registrations": [{k: v for k, v in x.items() if not k.startswith("_")}
                                  for x in r.registrations.values()],
                "activeCalls": sum(c.state != "ended" for c in r.calls),
                "emergencyViolations": r.emergencies, "violations": r.violations, "phone": self.phone_facts()}


__all__ = ["Bench", "EngineError", "RequestError"]
