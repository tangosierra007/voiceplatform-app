"""The TLS relay between the app and FreeSWITCH.

One FreeSWITCH connection per app connection, passing messages through. On
the way it keeps the scrubbed trace and the facts per call, refuses emergency
numbers and plain RTP offers, and makes the faults.
"""

import asyncio
import json
import re
import secrets
import socket
import ssl
import sys
import time
from pathlib import Path

from . import sdp as sdplib
from .calls import DOMAIN, GRACE, NUMBERS, Call, now, short_code
from .gaps import STALL
from .phone import Door, Loopback, MediaPair, PhoneMode
from .emergency import emergency_in_uris
from .scrub import scrub
from .sip import BadMessage, Message, read_message, uri_user

PROBE = "probe"
E164 = re.compile(r"^\+[1-9]\d{5,14}$")


def to_code(uri: str) -> str:
    """The URI with an ACMA number swapped for the short code the dial plan has."""
    user = uri_user(uri)
    code = short_code(user)
    return uri.replace(user, code, 1) if code in NUMBERS else uri


class Relay:
    def __init__(self, run: Path, port: int, engine_port: int, certs: Path | None = None,
                 phone: PhoneMode | None = None):
        self.certs = certs or run
        self.phone = phone
        self.door: Door | None = None
        self.media: dict[str, MediaPair] = {}
        self.run = run
        self.port = port
        self.engine_port = engine_port
        self.engine_host = "127.0.0.1"
        self.calls: list[Call] = []
        self.by_sip_id: dict[str, Call] = {}
        self.registrations: dict[str, dict] = {}
        self.violations: list[dict] = []
        self.emergencies = 0
        self.trace: list[dict] = []
        self.trace_file = open(run / "trace.log", "w", encoding="utf-8")
        self.refused: set[str] = set()   # Call-IDs the relay answered itself
        self.refusing: set[str] = set()  # users whose password is "wrong" for now
        self.refusals: list[dict] = []   # each password refused, with its time
        self.shut_until = 0.0            # new connections are closed at once until then
        self.sinks: dict[str, PlainSink] = {}
        self.server: asyncio.Server | None = None
        self.watch: asyncio.Task | None = None
        self.links: set[Link] = set()
        self.counts = {"out": 0, "in": 0}
        self.on_ended = lambda call: None
        self.on_answered = lambda call: None

    # Lifetime

    async def listen(self) -> None:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ctx.load_cert_chain(self.certs / "server.pem")
        self.server = await asyncio.start_server(self._accept, "127.0.0.1", self.port, ssl=ctx, limit=256 * 1024)
        if self.phone:
            self.door = Door(self.phone, self.port, ctx, self._from_network)
        self.watch = asyncio.create_task(self._watch_itself())

    async def _watch_itself(self) -> None:
        """If this process is held up, so is the sound it carries. That gap is
        real, but it isn't the app's, so the calls are told."""
        while True:
            due = time.monotonic() + 0.1
            await asyncio.sleep(0.1)
            if (late := time.monotonic()) - due > STALL:
                for call in self.calls:
                    if call.state != "ended":
                        call.sound.stalled(due, late)

    async def _from_network(self, reader, writer) -> None:
        await self._accept(reader, writer, lan=True)

    async def drop_all(self) -> None:
        """Stop listening and cut every connection, as an edge that went down would."""
        if self.watch:
            self.watch.cancel()
            self.watch = None
        if self.door:
            self.door.close()
            self.door = None
        if self.server:
            self.server.close()
            self.server = None
        for link in list(self.links):
            link.close()
        for sink in list(self.sinks.values()):
            sink.close()
        self.sinks.clear()
        for pair in self.media.values():
            pair.close()
        self.media.clear()
        self.registrations.clear()

    def cut_links(self, seconds: float) -> int:
        """Cut the SIP connections and take no new one for a while. Calls keep their
        sound: that runs on its own, as with a real edge."""
        self.shut_until = time.monotonic() + seconds
        links = list(self.links)
        for link in links:
            link.close()
        return len(links)

    async def _accept(self, reader, writer, lan: bool = False) -> None:
        if time.monotonic() < self.shut_until:
            writer.close()
            return
        ctx = ssl.create_default_context(cafile=str(self.certs / "ca.pem"))
        try:
            up = await asyncio.open_connection("127.0.0.1", self.engine_port, ssl=ctx, server_hostname="localhost",
                                               limit=256 * 1024)
        except OSError:
            writer.close()
            return
        link = Link(self, reader, writer, *up, lan=lan)
        self.links.add(link)
        try:
            await link.run()
        finally:
            self.links.discard(link)
            for user in [u for u, r in self.registrations.items() if r["_link"] is link]:
                del self.registrations[user]

    # Records

    def note(self, frm: str, to: str, msg: Message, note: str = "") -> None:
        if uri_user(msg.get("From") or "") == PROBE:
            return  # the bench checking itself
        call = self.by_sip_id.get(msg.call_id)
        text = scrub(msg.encode().decode("utf-8", "replace").replace("\r\n", "\n"))
        entry = {"at": now(), "from": frm, "to": to, "call": call.id if call else None, "text": text}
        self.trace.append(entry)
        del self.trace[:-5000]
        head = f"--- {entry['at']} {frm} -> {to}" + (f" ({entry['call']})" if call else "") + (f" {note}" if note else "")
        self.trace_file.write(f"{head}\n{text.rstrip()}\n\n")
        self.trace_file.flush()

    def violation(self, kind: str, detail: str) -> None:
        self.violations.append({"kind": kind, "at": now(), "detail": detail})
        if kind == "emergency-number":
            self.emergencies += 1
            line = "!" * 72
            print(f"\n{line}\nEMERGENCY NUMBER REACHED THE BENCH: {detail}\n"
                  f"The app must send these to the phone's dialler. This run has FAILED.\n{line}\n",
                  file=sys.stderr, flush=True)
            (self.run / "EMERGENCY_FAILURE").write_text(json.dumps(self.violations[-1]) + "\n")

    def new_call(self, direction: str, user: str, number: str, scenario: str, fault: str | None) -> Call:
        prefix = "out" if direction == "fromApp" else "in"
        self.counts[prefix] += 1
        call = Call(f"{prefix}-{self.counts[prefix]}", direction, user, number, scenario, fault)
        self.calls.append(call)
        return call

    def reset(self) -> None:
        self.calls.clear()
        self.by_sip_id.clear()
        self.violations = [v for v in self.violations if v["kind"] == "emergency-number"]
        self.trace.clear()
        for sink in self.sinks.values():
            sink.close()
        self.sinks.clear()
        for pair in self.media.values():
            pair.close()
        self.media.clear()
        self.trace_file.seek(0)
        self.trace_file.truncate()

    async def plain_port(self, call: Call) -> int:
        """Where the app would send plain RTP if it took the fault's offer."""
        sink = self.sinks.get(call.id)
        if sink is None:
            loop = asyncio.get_running_loop()
            sink = PlainSink(call, self.phone)
            here = self.phone.address if self.phone else "127.0.0.1"
            await loop.create_datagram_endpoint(lambda: sink, local_addr=(here, 0))
            self.sinks[call.id] = sink
        return sink.port

    def ended(self, call: Call, by: str | None, reason: str | None = None) -> None:
        if call.state == "ended":
            return
        call.ended_by = by
        call.end_reason = reason
        if call.fault and by == "app":
            call.fault.settle("ended", call.final_status)
        call.reach("ended")
        loop = asyncio.get_running_loop()

        def close_sink() -> None:
            if (sink := self.sinks.pop(call.id, None)) is not None:
                sink.close()
            if (pair := self.media.pop(call.id, None)) is not None:
                pair.close()
        loop.call_later(1.0, close_sink)  # late packets still count
        self.on_ended(call)

    def fault_sent(self, call: Call) -> None:
        """Plain SDP is on its way to the app. It has GRACE seconds."""
        fault = call.fault
        if not fault or fault.sent_at is not None:
            return
        fault.sent()

        def judge() -> None:
            if fault.app_did is None:
                fault.settle("ended" if call.state == "ended" and call.ended_by == "app" else "carriedOn",
                             passed=False)
                call.poke()
        asyncio.get_running_loop().call_later(GRACE + 0.5, judge)


class PlainSink(asyncio.DatagramProtocol):
    """The plain RTP end of a fault: counts what the app sends unencrypted and
    plays a PCMA tone to it, which must never be heard."""

    def __init__(self, call: Call, phone: PhoneMode | None = None):
        self.call = call
        self.phone = phone
        self.transport = None
        self.target: tuple[str, int] | None = None
        self.task: asyncio.Task | None = None

    @property
    def port(self) -> int:
        return self.transport.get_extra_info("sockname")[1]

    def connection_made(self, transport) -> None:
        self.transport = transport

    def datagram_received(self, data: bytes, addr) -> None:
        if self.phone and not self.phone.is_phone(addr):
            return
        # RTP version 2, and not RTCP (types 200 to 204 read as 72 to 76).
        if len(data) >= 12 and data[0] >> 6 == 2 and not 72 <= data[1] & 0x7F <= 76:
            if self.call.fault:
                self.call.fault.heard_plain()

    def error_received(self, exc) -> None:
        pass  # the app closed its port, as it should

    def play_to(self, port: int) -> None:
        self.target = (self.phone.allow if self.phone else "127.0.0.1", port)
        if self.task is None and port:
            self.task = asyncio.create_task(self._play())

    async def _play(self) -> None:
        tone = bytes([0xD5, 0xB4, 0xA0, 0xB4, 0x55, 0x34, 0x20, 0x34]) * 20
        ssrc = secrets.token_bytes(4)
        for seq in range(50 * 20):
            head = bytes([0x80, 8]) + (seq & 0xFFFF).to_bytes(2, "big") + (seq * 160).to_bytes(4, "big") + ssrc
            self.transport.sendto(head + tone, self.target)
            await asyncio.sleep(0.02)

    def close(self) -> None:
        if self.task:
            self.task.cancel()
        if self.transport:
            self.transport.close()


class Link:
    """One app connection and its FreeSWITCH connection."""

    def __init__(self, relay: Relay, app_reader, app_writer, eng_reader, eng_writer, lan: bool = False):
        self.relay = relay
        self.on_lan = lan
        # How the app names this end; its certificate has both names.
        self.here = relay.phone.address if lan else "localhost"
        self.media = relay.phone if lan else Loopback()
        self.app = (app_reader, app_writer)
        self.eng = (eng_reader, eng_writer)
        # Where FreeSWITCH must send this app's requests: this link's own end,
        # as FreeSWITCH sees it (its first response says, in the Via).
        self.seen_as = "%s:%d" % eng_writer.get_extra_info("sockname")[:2]
        self.app_peer = app_writer.get_extra_info("peername")[:2]
        self.app_contact = "%s:%d" % self.app_peer
        self.twins: set[asyncio.Task] = set()

    async def run(self) -> None:
        tasks = [asyncio.create_task(self._pump_app()), asyncio.create_task(self._pump_engine())]
        try:
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        finally:
            self.close()
            for t in tasks:
                t.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)

    def close(self) -> None:
        # Cut, not closed politely: a TLS goodbye waits up to 30 seconds for
        # the app's, and the app would think the edge was still there.
        for _, writer in (self.app, self.eng):
            writer.transport.abort()

    async def _pump_app(self) -> None:
        reader, writer = self.app
        try:
            while (msg := await read_message(reader, lambda: writer.write(b"\r\n"))) is not None:
                self.relay.note("app", "bench", msg)
                out = await self.from_app(msg)
                if out is not None:
                    self.eng[1].write(out.encode())
                    await self.eng[1].drain()
        except (BadMessage, ValueError) as e:
            self.relay.violation("bad-sip", f"the app sent something that isn't SIP: {e}")
        except (OSError, asyncio.IncompleteReadError):
            pass

    async def _pump_engine(self) -> None:
        try:
            while (msg := await read_message(self.eng[0])) is not None:
                out = await self.from_engine(msg)
                if out is not None:
                    self.to_app(out)
                    await self.app[1].drain()
                    self._second_branch(out)
        except (BadMessage, ValueError) as e:
            self.relay.violation("bench-error", f"from FreeSWITCH: {e}")
        except (OSError, asyncio.IncompleteReadError):
            pass

    def to_app(self, msg: Message, note: str = "") -> None:
        self.relay.note("bench", "app", msg, note)
        self.app[1].write(msg.encode())

    # App to bench

    async def from_app(self, msg: Message) -> Message | None:
        relay = self.relay
        call = relay.by_sip_id.get(msg.call_id)

        if call and call.twin and self._twin_answer(msg, call):
            return None
        if msg.is_request:
            if msg.call_id in relay.refused:
                # The relay answered this dialog itself; its ACK ends there.
                if msg.method not in ("ACK", "INVITE"):
                    self.to_app(msg.reply(481, "Call Does Not Exist", secrets.token_hex(4)))
                if msg.method != "INVITE":
                    return None
            if self._refuse_emergency(msg, call):
                return None
        elif 300 <= msg.status < 400 and self._emergency_redirect(msg):
            return None

        if msg.method == "REGISTER":
            if msg.is_request and self._refuse_password(msg):
                return None
            self._registering(msg)
        elif msg.is_request:
            if msg.method == "INVITE":
                # A dialog from before a reset has no record: pass it, uncounted.
                if call or not msg.tag("To"):
                    self._app_invite(msg, call)
            elif call:
                self._app_request(msg, call)
        elif call and msg.method == "INVITE":
            self._app_answer(msg, call)
        elif call and msg.method == "REFER":
            self._refer_status(msg, call, "bench")

        self._to_engine_addresses(msg)
        if call and call.own_contact and msg.is_request:
            msg.uri = msg.uri.replace(f"sip:{call.id}@", "sip:mod_sofia@")
        return msg

    def _refuse_emergency(self, msg: Message, call: Call | None) -> bool:
        if msg.method in ("REGISTER", "ACK", "BYE", "CANCEL"):
            return False
        places = [msg.uri, *msg.all("Refer-To")]
        if msg.tag("To") is None:
            places.append(msg.get("To") or "")
        hit = next((h for p in places if (h := emergency_in_uris(p))), None)
        if hit is None:
            return False
        user = uri_user(msg.get("From") or "")
        self.relay.violation("emergency-number", f"{hit} in a {msg.method} from {user or 'the app'}")
        if call is None:
            self.relay.refused.add(msg.call_id)
        self.to_app(msg.reply(403, "Emergency numbers use the phone dialler", secrets.token_hex(4)), "refused here")
        return True

    def _emergency_redirect(self, msg: Message) -> bool:
        hit = next((h for c in msg.all("Contact") if (h := emergency_in_uris(c))), None)
        if hit is None:
            return False
        self.relay.violation("emergency-number", f"{hit} in a {msg.status} redirect from the app")
        # The bench must not follow it, so FreeSWITCH sees a plain decline.
        call = self.relay.by_sip_id.get(msg.call_id)
        if call:
            asyncio.get_running_loop().create_task(self._decline_to_engine(msg))
        return True

    async def _decline_to_engine(self, msg: Message) -> None:
        msg.start = "SIP/2.0 486 Busy Here"
        msg.remove("Contact")
        call = self.relay.by_sip_id.get(msg.call_id)
        if call:
            call.final_status = 486
            self.relay.ended(call, "app")
        self.eng[1].write(msg.encode())

    def _refuse_password(self, msg: Message) -> bool:
        """`bench.sh refuse`: a REGISTER with a password gets a 401 and a new nonce,
        as from a registrar whose password was changed. One without a password goes
        on, and FreeSWITCH asks for it: that isn't a failed sign-in."""
        user = uri_user(msg.get("To") or "")
        if user not in self.relay.refusing or not msg.get("Authorization"):
            return False
        self.relay.refusals.append({"user": user, "at": now(), "cseq": msg.cseq})
        answer = msg.reply(401, "Unauthorized", secrets.token_hex(4))
        realm = (msg.get("To") or "").split("@", 1)[-1].split(">")[0].split(";")[0].split(":")[0]
        answer.add("WWW-Authenticate",
                   f'Digest realm="{realm}", nonce="{secrets.token_hex(16)}", algorithm=MD5, qop="auth"')
        self.to_app(answer, "password refused by the bench")
        return True

    def _registering(self, msg: Message) -> None:
        contact = msg.get("Contact") or ""
        self.pending_register = {
            "user": uri_user(msg.get("To") or ""),
            "instance": (m.group(1) if (m := re.search(r'\+sip\.instance="?<?([^">]+)', contact)) else None),
            "pushParams": sorted(p.lower() for p in re.findall(r"[;?](pn-[a-z]+)=", contact, re.IGNORECASE)),
            "transport": "tls",
            "expires": 0 if contact.strip() == "*" else None,
        }

    def _registered(self, msg: Message) -> None:
        pending = getattr(self, "pending_register", None)
        if not pending or msg.status != 200:
            return
        contact = next((c for c in msg.all("Contact") if pending["user"] in c), None)
        m = re.search(r"expires=(\d+)", contact or "")
        expires = int(m.group(1)) if m else int(msg.get("Expires") or 0) if contact else 0
        user = pending["user"]
        if user == PROBE:
            return
        if expires == 0:
            self.relay.registrations.pop(user, None)
        else:
            self.relay.registrations[user] = {**pending, "expires": expires, "at": now(), "_link": self}

    def _app_invite(self, msg: Message, call: Call | None) -> None:
        relay = self.relay
        user = uri_user(msg.get("From") or "")
        audio = sdplib.Audio(msg.sdp) if msg.sdp else None

        if call is None:
            code = short_code(uri_user(msg.uri))
            scenario, fault = NUMBERS.get(code, ("unknown", None))
            call = relay.new_call("fromApp", user, code, scenario, fault)
            call.sip_id = msg.call_id
            call.invite_cseq = msg.cseq
            call.caller_id = msg.get("X-VP-Caller-Id")
            call.offered_srtp = bool(audio and audio.srtp)
            relay.by_sip_id[msg.call_id] = call
            call.replaces = msg.get("Replaces")
        elif msg.tag("To"):
            call.reinvites.append({"from": "app", "direction": audio.direction if audio else None,
                                   "crypto": bool(audio and audio.srtp), "status": None, "_cseq": msg.cseq})
        else:
            # The same INVITE again with credentials.
            call.invite_cseq = msg.cseq
        if audio and audio.plain:
            relay.violation("plain-rtp", f"the app offered RTP without crypto ({call.id})")
        if msg.sdp:
            call.app_sdp = msg.sdp
            call.media_direction = audio.direction
            call.sound.sdp("app", audio.direction)
            msg.set_sdp(self._for_engine(call, msg.sdp))
        if msg.tag("To") is None:
            msg.uri = to_code(msg.uri)

    def _app_request(self, msg: Message, call: Call) -> None:
        if msg.method in ("BYE", "CANCEL"):
            self.relay.ended(call, "app", msg.get("Reason"))
            if msg.method == "CANCEL":
                call.final_status = 487
        elif msg.method == "REFER":
            target = msg.get("Refer-To") or ""
            call.refers.append({"from": "app", "referTo": short_code(uri_user(target)),
                                "replaces": "replaces=" in target.lower(), "status": None, "_cseq": msg.cseq})
            msg.set("Refer-To", to_code(target))
        elif msg.method == "ACK" and msg.sdp:
            msg.set_sdp(self._for_engine(call, msg.sdp))

    @staticmethod
    def _refer_status(msg: Message, call: Call, sender: str) -> None:
        for r in call.refers:
            if r["from"] == sender and r["_cseq"] == msg.cseq and msg.status not in (401, 407):
                r["status"] = msg.status

    def _app_answer(self, msg: Message, call: Call) -> None:
        """The app's response to an INVITE from the bench."""
        relay = self.relay
        sdp = msg.sdp
        faulted = call.faulted_cseq == msg.cseq
        audio = sdplib.Audio(sdp) if sdp else None

        for r in call.reinvites:
            if r["from"] == "bench" and r.get("_cseq") == msg.cseq and msg.status >= 200:
                r["status"] = msg.status
        if faulted and msg.status >= 300 and call.fault:
            call.fault.settle("refused", msg.status, passed="ringing" not in call.reached or call.scenario != "plain-offer")

        if msg.cseq == call.invite_cseq and call.direction == "toApp":
            if 180 <= msg.status < 200 and call.state != "ended" and "ringing" not in call.reached:
                call.reach("ringing")
            elif msg.status >= 200 and call.state not in ("answered", "ended"):
                call.final_status = msg.status
                if msg.status >= 300:
                    relay.ended(call, "app")
                else:
                    call.reach("answered")
                    relay.on_answered(call)
                    self._cancel_twin(call)

        if audio is None or msg.status >= 300:
            return
        call.app_sdp = sdp
        call.media_direction = audio.direction
        call.sound.sdp("app", audio.direction)
        sdp = self._for_engine(call, sdp)
        if call.late and msg.cseq == call.invite_cseq:
            # Both ends have made an offer; each gets the other's as its answer.
            call.offered_srtp = audio.srtp
            if not audio.srtp:
                relay.violation("plain-rtp", f"the app's late offer has RTP without crypto ({call.id})")
                sdp = sdplib.make_secure(sdp, [])
            call.late_ack = sdplib.answer_from(call.bench_sdp, sdp)
            msg.set_sdp(sdplib.answer_from(sdp, call.bench_sdp))
            return
        if msg.cseq == call.invite_cseq:
            call.answered_srtp = audio.srtp
            call.suite = audio.cryptos[0][1] if audio.cryptos else None
        if audio.plain:
            if not faulted:
                relay.violation("plain-rtp", f"the app answered with RTP without crypto ({call.id})")
            elif sink := relay.sinks.get(call.id):
                sink.play_to(audio.port)
            sdp = sdplib.make_secure(sdp, [])
        msg.set_sdp(sdp)

    # Bench to app

    async def from_engine(self, msg: Message) -> Message | None:
        call = self.relay.by_sip_id.get(msg.call_id)
        self._to_app_addresses(msg)
        if msg.method == "REGISTER":
            self._registered(msg)
        elif msg.is_request:
            if msg.method == "INVITE":
                call = await self._bench_invite(msg, call)
            elif call:
                await self._bench_request(msg, call)
        elif call:
            await self._bench_answer(msg, call)
        if call and msg.sdp:
            msg.set_sdp(self._for_phone(call, msg.sdp))
        if call and call.own_contact:
            msg.edit(("Contact",), lambda v: v.replace("sip:mod_sofia@", f"sip:{call.id}@"))
        return msg

    # A second branch. The proxy that sent it answers for it: FreeSWITCH has sent
    # one INVITE and never hears of this one.

    def _second_branch(self, msg: Message) -> None:
        call = self.relay.by_sip_id.get(msg.call_id)
        if not call or not msg.is_request or call.direction != "toApp":
            return
        if msg.method == "CANCEL":
            self._cancel_twin(call)
        elif msg.method == "INVITE" and call.again is not None and call.twin is None and msg.cseq == call.invite_cseq:
            twin = Message(msg.start, list(msg.headers), msg.body)
            branch = "z9hG4bK" + secrets.token_hex(8)
            self._edit_top_via(twin, lambda v: re.sub(r";branch=[^;,\s]+", f";branch={branch}", v))
            call.twin = {"after": call.again, "answers": [], "cancelled": False, "_branch": branch, "_invite": twin}
            task = asyncio.create_task(self._send_twin(call))
            self.twins.add(task)
            task.add_done_callback(self.twins.discard)

    async def _send_twin(self, call: Call) -> None:
        await asyncio.sleep(call.again)
        # A proxy sends no more branches once the call is answered or over.
        if call.state in ("answered", "ended") or call.twin["cancelled"]:
            call.twin["notSent"] = call.state
            return
        call.twin["sent"] = now()
        self.to_app(call.twin["_invite"], "the same INVITE on a second branch")

    def _on_twin(self, call: Call, method: str, to: str | None = None) -> Message:
        invite = call.twin["_invite"]
        headers = [("Via", invite.all("Via")[0]), ("Max-Forwards", "70"), ("From", invite.get("From") or ""),
                   ("To", to or invite.get("To") or ""), ("Call-ID", invite.call_id), ("CSeq", f"{invite.cseq} {method}")]
        return Message(f"{method} {invite.uri} SIP/2.0", headers)

    def _cancel_twin(self, call: Call) -> None:
        twin = call.twin
        if not twin or twin["cancelled"]:
            return
        twin["cancelled"] = True
        # Only a branch that has had a provisional answer and no final one.
        said = [a["status"] for a in twin["answers"] if a["method"] == "INVITE"]
        if said and max(said) < 200:
            cancel = self._on_twin(call, "CANCEL")
            cancel.add("Reason", 'SIP;cause=200;text="Call completed elsewhere"')
            twin["cancelSent"] = now()
            self.to_app(cancel, "CANCEL of the second branch")

    def _twin_answer(self, msg: Message, call: Call) -> bool:
        """Whether this is the app's answer on the second branch. It ends here."""
        if msg.is_request or f"branch={call.twin['_branch']}" not in (msg.get("Via") or ""):
            return False
        call.twin["answers"].append({"at": now(), "method": msg.method, "status": msg.status,
                                     "toTag": msg.tag("To")})
        if msg.method == "INVITE" and msg.status >= 200:
            self.to_app(self._on_twin(call, "ACK", msg.get("To")), "ACK on the second branch")
        return True

    # Media: each end talks only to the relay, which passes the packets on
    # still encrypted and notes when they came.

    def _pair(self, call: Call) -> MediaPair:
        if call.id not in self.relay.media:
            self.relay.media[call.id] = MediaPair(self.media, call.sound)
        return self.relay.media[call.id]

    def _for_engine(self, call: Call, sdp: str) -> str:
        pair = self._pair(call)
        pair.phone_port = sdplib.Audio(sdp).port or pair.phone_port
        return sdplib.set_media(sdp, "127.0.0.1", pair.engine_side)

    def _for_phone(self, call: Call, sdp: str) -> str:
        audio = sdplib.Audio(sdp)
        if audio.plain:
            return sdplib.set_host(sdp, self.media.address)  # a fault: its port is already the relay's
        pair = self._pair(call)
        pair.engine_port = audio.port or pair.engine_port
        return sdplib.set_media(sdp, self.media.address, pair.phone_side)

    async def _bench_invite(self, msg: Message, call: Call | None) -> Call | None:
        relay = self.relay
        if call is None:
            bench_id = msg.get("X-Bench-Id")
            msg.remove("X-Bench-Id")
            call = next((c for c in relay.calls if c.id == bench_id), None)
            if call is None:
                return None
            call.sip_id = msg.call_id
            call.invite_cseq = msg.cseq
            relay.by_sip_id[msg.call_id] = call
            for name, value in call.headers.items():
                msg.add(name, value)
            call.bench_sdp = msg.sdp
            call.offered_srtp = bool(msg.sdp and sdplib.Audio(msg.sdp).srtp)
            if call.scenario == "plain-offer":
                call.faulted_cseq = msg.cseq
                call.offered_srtp = False
                msg.set_sdp(sdplib.make_plain(msg.sdp, await relay.plain_port(call)))
                relay.fault_sent(call)
            elif call.scenario in ("late-offer", "late-offer-plain"):
                call.late = True
                msg.set_sdp(None)
            return call
        # A re-INVITE. One that is sent again keeps its CSeq, and its fault.
        audio = sdplib.Audio(msg.sdp) if msg.sdp else None
        if call.pending_fault or call.faulted_cseq == msg.cseq:
            call.pending_fault = None
            call.faulted_cseq = msg.cseq
            msg.set_sdp(sdplib.make_plain(msg.sdp, await relay.plain_port(call)))
            relay.fault_sent(call)
        call.bench_sdp = msg.sdp
        if audio:
            call.sound.sdp("bench", audio.direction)
        if not any(r.get("_cseq") == msg.cseq and r["from"] == "bench" for r in call.reinvites):
            call.reinvites.append({"from": "bench", "direction": audio.direction if audio else None,
                                   "crypto": call.faulted_cseq != msg.cseq, "status": None, "_cseq": msg.cseq})
        return call

    async def _bench_request(self, msg: Message, call: Call) -> None:
        if msg.method == "ACK" and call.late and msg.cseq == call.invite_cseq and call.late_ack:
            answer = call.late_ack
            if call.scenario == "late-offer-plain":
                call.faulted_cseq = msg.cseq
                answer = sdplib.make_plain(answer, await self.relay.plain_port(call))
                self.relay.sinks[call.id].play_to(sdplib.Audio(call.app_sdp).port)
                self.relay.fault_sent(call)
            else:
                audio = sdplib.Audio(answer)
                call.answered_srtp, call.suite = audio.srtp, audio.cryptos[0][1]
            msg.set_sdp(answer)
        elif msg.method in ("BYE", "CANCEL"):
            if msg.method == "CANCEL":
                call.final_status = 487
            self.relay.ended(call, "bench", msg.get("Reason"))
        elif msg.method == "REFER":
            target = msg.get("Refer-To") or ""
            # FreeSWITCH names itself here, as a sips: address.
            msg.set("Referred-By", f"<sip:{call.number}@{DOMAIN}>")
            call.refers.append({"from": "bench", "referTo": short_code(uri_user(target)),
                                "replaces": "replaces=" in target.lower(), "status": None, "_cseq": msg.cseq})

    async def _bench_answer(self, msg: Message, call: Call) -> None:
        """FreeSWITCH's response to something the app sent."""
        relay = self.relay
        if msg.method == "REFER":
            self._refer_status(msg, call, "app")
            return
        if msg.method != "INVITE" or call.direction != "fromApp":
            return
        for r in call.reinvites:
            if r["from"] == "app" and r.get("_cseq") == msg.cseq and msg.status >= 200:
                r["status"] = msg.status
        first = msg.cseq == call.invite_cseq
        audio = sdplib.Audio(msg.sdp) if msg.sdp else None

        if first and call.state != "ended":
            if 180 <= msg.status < 200:
                call.reach("early" if audio else "ringing")
            elif msg.status in (401, 407):
                return  # digest challenge, not an outcome
            elif msg.status >= 200 and call.state != "answered":
                call.final_status = msg.status
                if msg.status >= 300:
                    if call.fault and call.fault.kind == "refused-488":
                        call.fault.sent()
                        call.fault.settle("ended", msg.status)
                    relay.ended(call, "bench", msg.get("Reason"))
                else:
                    if call.scenario == "caller-id":
                        shown = call.caller_id if call.caller_id and E164.match(call.caller_id) else "withheld"
                        msg.set("X-VP-Caller-Applied", shown)
                    call.reach("answered")
                    relay.on_answered(call)
        if audio is None:
            return
        plain = first and call.fault and (
            (call.fault.kind == "plain-answer" and msg.status >= 200)
            or (call.fault.kind == "plain-early-media" and msg.status < 200))
        if plain:
            msg.set_sdp(sdplib.make_plain(msg.sdp, await relay.plain_port(call)))
            relay.sinks[call.id].play_to(sdplib.Audio(call.app_sdp).port)
            relay.fault_sent(call)
        elif first and msg.status >= 200:
            call.answered_srtp = audio.srtp
            call.suite = audio.cryptos[0][1] if audio.cryptos else None
        call.bench_sdp = msg.sdp
        call.sound.sdp("bench", audio.direction)

    # Addresses: the app must only ever see the relay's port, and FreeSWITCH
    # must reach the app only through this connection.

    def _to_app_addresses(self, msg: Message) -> None:
        relay = self.relay
        if not msg.is_request:
            # The top Via is the app's own, with what FreeSWITCH saw added.
            for i, (name, value) in enumerate(msg.headers):
                if msg._key(name) == "via":
                    received, rport = (re.search(rf";{p}=([^;,\s]+)", value) for p in ("received", "rport"))
                    if rport:
                        host = received.group(1) if received else re.search(r"TLS\s+([^:;\s]+)", value).group(1)
                        self.seen_as = f"{host}:{rport.group(1)}"
                        value = re.sub(r";rport=\d+", f";rport={self.app_peer[1]}", value)
                        value = re.sub(r";received=[^;,\s]+", f";received={self.app_peer[0]}", value)
                    msg.headers[i] = (name, value)
                    break
        inside = re.compile(rf"(?<=[@:])[\w.-]+:{relay.engine_port}\b")
        inside_via = re.compile(rf"(?<=\s)[\w.-]+:{relay.engine_port}\b")
        own = re.compile(re.escape(self.seen_as) + r"\b")

        def fix(v: str) -> str:
            return own.sub(self.app_contact, inside.sub(f"{self.here}:{relay.port}", v))
        msg.edit(("Contact", "Record-Route", "Refer-To", "Referred-By"), fix)
        if msg.is_request:
            # Responses go where the top Via says. With FreeSWITCH's address there
            # liblinphone answers over a connection of its own, past this relay.
            self._edit_top_via(msg, lambda v: inside_via.sub(f"{self.here}:{relay.port}", v))
            msg.uri = own.sub(self.app_contact, msg.uri)
            # The tenant's domain on both ends, as the edge has it: the app
            # finds its own account by the To address.
            msg.edit(("From", "To", "Remote-Party-ID"),
                     lambda v: re.sub(r"<sips?:([^@>;]+)@127\.0\.0\.1(?::\d+)?[^>]*>", rf"<sip:\1@{DOMAIN}>", v))
            msg.remove("Route")  # names this relay, so it ends here

    @staticmethod
    def _edit_top_via(msg: Message, fn) -> None:
        for i, (name, value) in enumerate(msg.headers):
            if msg._key(name) == "via":
                msg.headers[i] = (name, fn(value))
                return

    def _to_engine_addresses(self, msg: Message) -> None:
        outside = re.compile(rf"\b(?:localhost|127\.0\.0\.1|{re.escape(self.here)}):{self.relay.port}\b")

        def fix(v: str) -> str:
            return outside.sub(f"{self.relay.engine_host}:{self.relay.engine_port}", v)
        if msg.is_request:
            msg.uri = fix(msg.uri)
        else:
            self._edit_top_via(msg, fix)
        # The app's outbound proxy route has done its work by getting here.
        routes = [r for r in msg.all("Route") if not outside.search(r)]
        msg.remove("Route")
        for r in routes:
            msg.add("Route", r)
        msg.edit(("Refer-To", "To"), fix)
        # A redirect's Contact is a target, not the app's address.
        if msg.is_request or msg.status < 300:
            m = re.search(r"sips?:(?:[^@;>\s]*@)?(\[[^\]]+\]|[^:;>\s]+)(:\d+)?", msg.get("Contact") or "")
            if m:
                self.app_contact = m.group(1) + (m.group(2) or "")
                start, end = m.span(1)[0], m.end()
                msg.edit(("Contact",), lambda v: v[:start] + self.seen_as + v[end:])
