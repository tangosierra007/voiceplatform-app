"""FreeSWITCH: finding the pinned build, writing its configuration, running it
and talking to it over its event socket."""

import asyncio
import hashlib
import json
import os
import re
import secrets
import shlex
import shutil
import signal
import subprocess
import sys
import uuid
from pathlib import Path
from xml.sax.saxutils import quoteattr

from .calls import DOMAIN

HERE = Path(__file__).resolve().parent.parent


def rtp_ports(sip_port: int) -> tuple[int, int]:
    """The usual ports for the usual bench; a bench on another port gets its
    own, so two can run side by side. `sip_port` is FreeSWITCH's."""
    start = 16384 if sip_port == 5071 else (sip_port + 90) // 2 * 2
    return start, start + 98


class EngineError(Exception):
    pass


# Finding it

def candidates() -> list[Path]:
    """Folders that hold bin/freeswitch, lib/freeswitch/mod and share/freeswitch."""
    chosen = os.environ.get("VP_SIP_BENCH_FREESWITCH")
    if chosen:
        base = Path(chosen).expanduser().absolute()
        return [base, base / "opt/freeswitch"]
    # On a Mac, a copy of the bench's own, apart from Homebrew.
    prefixes = [Path.home() / "dev/freeswitch"] if sys.platform == "darwin" else []
    prefixes += [Path(p) for p in (os.environ.get("HOMEBREW_PREFIX"), "/opt/homebrew", "/usr/local",
                                   "/home/linuxbrew/.linuxbrew") if p]
    return [p / "opt/freeswitch" for p in prefixes]


def start_command(home: Path) -> list[str]:
    """What to run; the folder options are always added after it."""
    chosen = os.environ.get("VP_SIP_BENCH_COMMAND")
    return shlex.split(chosen) if chosen else [str(home / "bin/freeswitch")]


def find(any_engine: bool = False) -> dict:
    """The installed FreeSWITCH, checked against engine.lock.json.

    `pinned` says how far the check got. "digest": Homebrew poured the pinned
    package (it checks a package's SHA-256 before unpacking it, and records it
    in the bill of materials beside the files). "version": the version is the
    pinned one but nothing beside the files says which package it came from,
    as with a copy unpacked by hand.
    """
    lock = json.loads((HERE / "engine.lock.json").read_text())
    home = next((p for p in candidates() if (p / "bin/freeswitch").exists()), None)
    if home is None:
        raise EngineError("FreeSWITCH was not found. Set VP_SIP_BENCH_FREESWITCH to its folder "
                          "(the one with bin/freeswitch in it); see README.md")
    try:
        done = subprocess.run([*start_command(home), "-version"], capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise EngineError(f"FreeSWITCH would not run: {e}") from None
    m = re.search(r"version: (\d+\.\d+\.\d+)", done.stdout)
    if not m:
        raise EngineError(f"FreeSWITCH would not run: {(done.stderr or done.stdout).strip()[-300:]}")
    version, pinned, problem = m.group(1), "version", None
    if version != lock["version"]:
        pinned = "no"
        problem = f"FreeSWITCH {version} is installed; the bench is pinned to {lock['version']}"
    elif (home / "sbom.spdx.json").exists() and (home / "INSTALL_RECEIPT.json").exists():
        poured = json.loads((home / "INSTALL_RECEIPT.json").read_text()).get("poured_from_bottle")
        digests = set(re.findall(r"\b[0-9a-f]{64}\b", (home / "sbom.spdx.json").read_text()))
        if poured and digests & set(lock["bottles"].values()):
            pinned = "digest"
    if problem and not any_engine:
        raise EngineError(problem + ". Update engine.lock.json after a passing self-test, or add --any-engine")
    return {"name": "FreeSWITCH", "version": version, "path": str(home), "pinned": pinned}


# Certificates

def ensure_certificates(run: Path, address: str | None = None) -> None:
    """A throwaway CA and one server certificate, made once per run folder.
    The CA's key is deleted straight after it signs, so nothing else can ever
    be signed by a CA the app was built to trust. `address` is this computer's
    own for a phone test, as well as the usual names."""
    run.mkdir(mode=0o700, exist_ok=True)
    ca, server = run / "ca.pem", run / "server.pem"
    if ca.exists() and server.exists() and _valid(server, address):
        return
    openssl = shutil.which("openssl")
    if not openssl:
        raise EngineError("openssl is not on the PATH")
    tmp = run / "certs.tmp"
    shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir(mode=0o700)
    try:
        (tmp / "ca.cnf").write_text(
            "[req]\ndistinguished_name=dn\nx509_extensions=v3\nprompt=no\n[dn]\nCN=SIP bench throwaway CA "
            + secrets.token_hex(4) + "\n[v3]\nbasicConstraints=critical,CA:TRUE,pathlen:0\n"
            "keyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n")
        (tmp / "server.cnf").write_text(
            "[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=localhost\n[v3]\nbasicConstraints=critical,CA:FALSE\n"
            "keyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth,clientAuth\n"
            "subjectAltName=DNS:localhost,IP:127.0.0.1"
            # As a name too: some TLS libraries only ever compare names.
            + (f",IP:{address},DNS:{address}" if address else "") + "\nauthorityKeyIdentifier=keyid\n")

        def ssl(*args: str) -> None:
            done = subprocess.run([openssl, *args], cwd=tmp, capture_output=True, text=True)
            if done.returncode:
                raise EngineError(f"openssl {args[0]} failed: {done.stderr.strip()[-300:]}")

        ssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "90", "-config", "ca.cnf",
            "-keyout", "ca.key", "-out", "ca.pem")
        ssl("req", "-newkey", "rsa:2048", "-nodes", "-sha256", "-config", "server.cnf",
            "-keyout", "server.key", "-out", "server.csr")
        ssl("x509", "-req", "-in", "server.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-set_serial",
            str(int.from_bytes(secrets.token_bytes(8), "big")), "-sha256", "-days", "90",
            "-extfile", "server.cnf", "-extensions", "v3", "-out", "server.crt")
        (tmp / "both.pem").write_text((tmp / "server.crt").read_text() + (tmp / "server.key").read_text())
        for name in ("both.pem", "ca.pem"):
            os.chmod(tmp / name, 0o600)
        os.replace(tmp / "both.pem", server)
        os.replace(tmp / "ca.pem", ca)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def _valid(cert: Path, address: str | None) -> bool:
    """Good for at least two more days, and for this computer's address."""
    if subprocess.run(["openssl", "x509", "-checkend", "172800", "-noout", "-in", str(cert)],
                      capture_output=True).returncode:
        return False
    text = subprocess.run(["openssl", "x509", "-text", "-noout", "-in", str(cert)], capture_output=True, text=True).stdout
    return address is None or re.search(rf"IP Address:{re.escape(address)}\b(?!\.)", text) is not None


# Configuration

def _params(values: dict) -> str:
    return "\n".join(f"<param name={quoteattr(k)} value={quoteattr(str(v))}/>" for k, v in values.items())


def _user(name: str, password: str) -> str:
    a1 = hashlib.md5(f"{name}:{DOMAIN}:{password}".encode()).hexdigest()
    return (f'<user id="{name}"><params><param name="a1-hash" value="{a1}"/></params>'
            f'<variables><variable name="user_context" value="app"/></variables></user>')


def _extension(code: str, actions: list[tuple[str, str]], extra: str = "") -> str:
    body = "\n".join(f"<action application={quoteattr(a)} data={quoteattr(d)}/>" for a, d in actions)
    return (f'<extension name="{code}"><condition field="destination_number" expression="^{extra}{re.escape(code)}$">\n'
            f"{body}\n</condition></extension>")


def write_config(run: Path, share: Path, port: int, event_port: int, event_password: str,
                 passwords: dict[str, str], certs: Path) -> Path:
    """One freeswitch.xml. There is no gateway and no outbound route in it: a
    number that isn't in the dial plan has nowhere to go."""
    conf = run / "conf"
    conf.mkdir(mode=0o700, exist_ok=True)
    tls = run / "tls"
    tls.mkdir(mode=0o700, exist_ok=True)
    shutil.copy(certs / "server.pem", tls / "agent.pem")
    shutil.copy(certs / "ca.pem", tls / "cafile.pem")
    os.chmod(tls / "agent.pem", 0o600)

    music = next(iter(sorted((share / "sounds/music/16000").glob("*.wav"))), None)
    music_play = str(music) if music else "tone_stream://%(400,100,523);%(400,100,659);%(400,600,784);loops=-1"
    tone = "tone_stream://%(1000,0,1004);loops=-1"
    ringback = "tone_stream://%(400,200,400,450);%(400,2000,400,450);loops=-1"

    # Answered numbers are bridged to a second leg that plays or echoes, so the
    # app's leg is in a bridge and can be transferred like a real call.
    def far(what: str) -> list[tuple[str, str]]:
        return [("answer", ""), ("bridge", f"loopback/{what}/far")]

    def only(codec: str) -> list[tuple[str, str]]:
        return [("set", f"absolute_codec_string={codec}")] + far("echo")

    app = [
        _extension("701", far("echo")),
        _extension("702", far("music")),
        _extension("703", [("ring_ready", ""), ("sleep", "10000"), *far("music")]),
        _extension("704", [("ring_ready", ""), ("sleep", "180000"), ("hangup", "NO_ANSWER")]),
        _extension("705", [("hangup", "USER_BUSY")]),
        _extension("706", [("respond", "603 Decline")]),
        _extension("707", [("sched_hangup", "+5 NORMAL_CLEARING"), *far("music")]),
        _extension("708", [("sched_hangup", "+1 NORMAL_CLEARING"), *far("tone")]),
        _extension("709", [("pre_answer", ""), ("playback", "tone_stream://%(400,200,400,450);%(400,2000,400,450);loops=1"),
                           ("sleep", "1000"), *far("music")]),
        _extension("710", [("pre_answer", ""), ("sched_hangup", "+10 NO_ANSWER"), ("playback", ringback)]),
        _extension("711", [("ring_ready", ""), ("sleep", "5000"), ("respond", "480 Temporarily Unavailable")]),
        _extension("712", only("G722")),
        _extension("713", only("PCMA")),
        _extension("714", only("PCMU")),
        _extension("715", only("OPUS")),
        _extension("716", far("silence")),
        _extension("717", far("music")),
        _extension("718", far("music")),
        _extension("719", far("tone")),
        _extension("720", far("echo-late")),
        _extension("731", [("set", "absolute_codec_string=PCMA"), *far("music")]),
        _extension("732", [("set", "absolute_codec_string=PCMA"), ("pre_answer", ""),
                           ("sched_hangup", "+15 NO_ANSWER"), ("playback", ringback)]),
        _extension("733", [("set", "absolute_codec_string=PCMA"), *far("music")]),
        _extension("734", [("set", "absolute_codec_string=PCMA"), *far("music")]),
        _extension("735", [("respond", "488 Not Acceptable Here")]),
        _extension("736", [("redirect", f"sip:719@{DOMAIN}")]),
        _extension("*43", [("sched_hangup", "+60 NORMAL_CLEARING"), *far("echo")]),
        _extension("202", [("ring_ready", ""), ("sleep", "3000"), *far("music")]),
        '<extension name="unknown"><condition field="destination_number" expression="^.*$">'
        '<action application="respond" data="404 Not Found"/></condition></extension>',
    ]
    legs = [
        _extension("echo", [("answer", ""), ("echo", "")]),
        _extension("echo-late", [("answer", ""), ("delay_echo", "1000")]),
        _extension("music", [("answer", ""), ("endless_playback", music_play)]),
        _extension("tone", [("answer", ""), ("endless_playback", tone)]),
        _extension("silence", [("answer", ""), ("endless_playback", "silence_stream://-1")]),
        # A transferred leg looks its new number up here.
        *[_extension(c, [("answer", ""), ("endless_playback", tone)]) for c in ("702", "719")],
        _extension("701", [("answer", ""), ("echo", "")]),
    ]
    profile = {
        "sip-ip": "127.0.0.1", "rtp-ip": "127.0.0.1",
        "tls": "true", "tls-only": "true", "tls-sip-port": port, "tls-bind-params": "transport=tls",
        "tls-cert-dir": tls, "tls-version": "tlsv1.2,tlsv1.3", "tls-verify-policy": "none",
        "context": "app", "dialplan": "XML", "codec-prefs": "$${codecs}",
        "inbound-codec-prefs": "$${codecs}", "outbound-codec-prefs": "$${codecs}",
        "inbound-codec-negotiation": "generous", "inbound-late-negotiation": "true",
        "auth-calls": "true", "accept-blind-reg": "false", "accept-blind-auth": "false",
        "inbound-reg-force-matching-username": "true", "force-register-domain": DOMAIN,
        "force-subscription-domain": DOMAIN, "force-register-db-domain": DOMAIN, "challenge-realm": DOMAIN,
        "dtmf-type": "rfc2833", "rfc2833-pt": 101,
        # Its own clock: otherwise it sends only as fast as the app does, and
        # early media would stall, as the app sends nothing before the answer.
        "rtp-timer-name": "soft", "liberal-dtmf": "false", "manage-presence": "false",
        "aggressive-nat-detection": "true",
        "enable-timer": "false", "log-auth-failures": "false", "user-agent-string": "vp-sip-bench",
        "sip-trace": "no", "disable-register": "false",
    }
    xml = f"""<?xml version="1.0"?>
<document type="freeswitch/xml">
<X-PRE-PROCESS cmd="set" data="codecs=OPUS,G722,PCMA,PCMU"/>
<X-PRE-PROCESS cmd="set" data="domain={DOMAIN}"/>
<X-PRE-PROCESS cmd="set" data="rtp_secure_media=mandatory:AES_CM_128_HMAC_SHA1_80:AES_CM_128_HMAC_SHA1_32"/>
<X-PRE-PROCESS cmd="set" data="rtp_secure_media_inbound=mandatory:AES_CM_128_HMAC_SHA1_80:AES_CM_128_HMAC_SHA1_32"/>
<X-PRE-PROCESS cmd="set" data="rtp_secure_media_outbound=mandatory:AES_CM_128_HMAC_SHA1_80:AES_CM_128_HMAC_SHA1_32"/>
<section name="configuration">
<configuration name="switch.conf"><settings>{_params({
    "loglevel": "warning", "max-sessions": 1000, "sessions-per-second": 500, "rtp-start-port": rtp_ports(port)[0],
    "rtp-end-port": rtp_ports(port)[1], "rtp-enable-zrtp": "false", "colorize-console": "false"})}</settings></configuration>
<configuration name="modules.conf"><modules>
{"".join(f'<load module="{m}"/>' for m in MODULES)}
</modules></configuration>
<configuration name="logfile.conf"><settings><param name="rotate-on-hup" value="false"/></settings><profiles>
<profile name="default"><settings><param name="logfile" value={quoteattr(str(run / "freeswitch.log"))}/>
<param name="rollover" value="5242880"/><param name="maximum-rotate" value="1"/></settings>
<mappings><map name="all" value="warning,err,crit,alert"/></mappings></profile></profiles></configuration>
<configuration name="event_socket.conf"><settings>{_params({
    "nat-map": "false", "listen-ip": "127.0.0.1", "listen-port": event_port, "password": event_password,
    "apply-inbound-acl": "loopback.bench"})}</settings></configuration>
<configuration name="acl.conf"><network-lists><list name="loopback.bench" default="deny">
<node type="allow" cidr="127.0.0.0/8"/></list></network-lists></configuration>
<configuration name="loopback.conf"><settings/></configuration>
<configuration name="spandsp.conf"><modem-settings/><fax-settings/><descriptors/></configuration>
<configuration name="timezones.conf"><timezones/></configuration>
<configuration name="post_load_modules.conf"><modules/></configuration>
<configuration name="post_load_switch.conf"><settings/></configuration>
<configuration name="ivr.conf"><menus/></configuration>
<configuration name="opus.conf"><settings>{_params({"use-vbr": 1, "complexity": 5, "maxplaybackrate": 48000})}</settings></configuration>
<configuration name="sofia.conf"><global_settings>{_params({"log-level": 0, "auto-restart": "false"})}</global_settings>
<profiles><profile name="bench"><settings>{_params(profile)}</settings></profile></profiles></configuration>
</section>
<section name="directory"><domain name="{DOMAIN}"><params>
<param name="dial-string" value="${{sofia_contact(*/${{dialed_user}}@${{dialed_domain}})}}"/></params>
<groups><group name="all"><users>
{"".join(_user(n, p) for n, p in passwords.items())}
</users></group></groups></domain></section>
<section name="dialplan">
<context name="app">{"".join(app)}</context>
<context name="far">{"".join(legs)}</context>
</section>
</document>
"""
    path = conf / "freeswitch.xml"
    path.touch(mode=0o600)
    os.chmod(path, 0o600)
    path.write_text(xml)
    return conf


MODULES = ["mod_logfile", "mod_event_socket", "mod_commands", "mod_dptools", "mod_dialplan_xml", "mod_loopback",
           "mod_sofia", "mod_opus", "mod_spandsp", "mod_sndfile", "mod_tone_stream"]


# Running it

class Engine:
    def __init__(self, run: Path, info: dict, port: int, event_port: int, certs: Path):
        self.certs = certs
        self.run = run
        self.info = info
        self.port = port
        self.event_port = event_port
        self.password = secrets.token_urlsafe(24)
        self.process: asyncio.subprocess.Process | None = None
        self.events: "EventSocket | None" = None

    async def start(self, passwords: dict[str, str], on_event) -> None:
        keg = Path(self.info["path"])
        conf = write_config(self.run, keg / "share/freeswitch", self.port, self.event_port, self.password, passwords,
                            self.certs)
        # Every folder is given: the built-in defaults belong to whoever built it.
        folders = {f"-{n}": self.run / n for n in ("db", "temp", "recordings", "scripts", "grammar", "storage",
                                                   "cache", "htdocs")}
        for folder in folders.values():
            folder.mkdir(mode=0o700, exist_ok=True)
        # On macOS the timer and G.711 come from its own library, which it opens
        # in the lib folder under -base. Without them every call gets 503.
        folders |= {"-base": keg, "-conf": conf, "-log": self.run, "-run": self.run, "-certs": self.run / "tls",
                    "-mod": keg / "lib/freeswitch/mod", "-sounds": keg / "share/freeswitch/sounds"}
        env = {k: v for k, v in os.environ.items() if k in ("PATH", "HOME", "LANG", "TMPDIR")}
        out = open(self.run / "engine.out", "wb")
        self.process = await asyncio.create_subprocess_exec(
            *start_command(keg), "-nf", "-nc", "-nonat", "-nonatmap", "-np",
            *(str(x) for pair in folders.items() for x in pair),
            stdin=asyncio.subprocess.DEVNULL, stdout=out, stderr=out, env=env, start_new_session=True)
        out.close()
        (self.run / "engine.pid").write_text(str(self.process.pid))
        for _ in range(150):
            if self.process.returncode is not None:
                raise EngineError(f"FreeSWITCH stopped at start-up; see {self.run / 'engine.out'}")
            try:
                self.events = await EventSocket.connect(self.event_port, self.password, on_event)
                if "RUNNING" in await self.events.api("sofia status"):
                    return
                await self.events.close()
            except (OSError, EOFError):
                pass
            await asyncio.sleep(0.2)
        raise EngineError(f"FreeSWITCH was not ready after 30 seconds; see {self.run / 'freeswitch.log'}")

    async def stop(self) -> None:
        if self.events:
            await self.events.close()
            self.events = None
        p, self.process = self.process, None
        if p and p.returncode is None:
            p.send_signal(signal.SIGTERM)
            try:
                await asyncio.wait_for(p.wait(), 8)
            except TimeoutError:
                p.kill()
                await p.wait()
        (self.run / "engine.pid").unlink(missing_ok=True)

    async def api(self, command: str) -> str:
        if not self.events:
            raise EngineError("FreeSWITCH is not running")
        return await self.events.api(command)


def kill_leftover(run: Path) -> None:
    """A FreeSWITCH left behind by a bench that was killed: only one that was
    started from this run folder."""
    pid_file = run / "engine.pid"
    try:
        pid = int(pid_file.read_text())
        command = subprocess.run(["ps", "-p", str(pid), "-o", "command="], capture_output=True, text=True).stdout
        if "freeswitch" in command and str(run / "conf") in command:
            os.kill(pid, signal.SIGKILL)
    except (OSError, ValueError):
        pass
    pid_file.unlink(missing_ok=True)


class EventSocket:
    """FreeSWITCH's event socket: one command at a time, events to a callback."""

    EVENTS = "CHANNEL_CREATE CHANNEL_ANSWER CHANNEL_HANGUP_COMPLETE DTMF RECORD_STOP BACKGROUND_JOB"

    def __init__(self, reader, writer, on_event):
        self.reader, self.writer, self.on_event = reader, writer, on_event
        self.waiting: asyncio.Queue = asyncio.Queue()
        self.lock = asyncio.Lock()
        self.task: asyncio.Task | None = None

    @classmethod
    async def connect(cls, port: int, password: str, on_event) -> "EventSocket":
        reader, writer = await asyncio.open_connection("127.0.0.1", port, limit=2 ** 20)
        self = cls(reader, writer, on_event)
        await self._read()
        self.task = asyncio.create_task(self._pump())
        if "+OK" not in (await self._send(f"auth {password}"))[0].get("Reply-Text", ""):
            raise OSError("event socket refused")
        await self._send(f"event json {self.EVENTS}")
        await self._send("log 4")
        return self

    async def _read(self) -> tuple[dict, str]:
        head = {}
        while (line := (await self.reader.readline()).decode("utf-8", "replace")) != "\n":
            if not line:
                raise EOFError
            name, _, value = line.partition(":")
            head[name.strip()] = value.strip()
        body = await self.reader.readexactly(int(head.get("Content-Length", 0)))
        return head, body.decode("utf-8", "replace")

    async def _pump(self) -> None:
        try:
            while True:
                head, body = await self._read()
                kind = head.get("Content-Type")
                if kind == "text/event-json":
                    self.on_event(json.loads(body))
                elif kind == "log/data":
                    self.on_event({"Event-Name": "LOG", "text": body, "uuid": head.get("User-Data", "")})
                elif kind in ("command/reply", "api/response"):
                    self.waiting.put_nowait((head, body))
                elif kind == "text/disconnect-notice":
                    break
        except (EOFError, OSError, asyncio.IncompleteReadError):
            pass
        self.waiting.put_nowait(({"Reply-Text": "-ERR closed"}, "-ERR closed"))

    async def _send(self, command: str) -> tuple[dict, str]:
        # Shielded: a caller cancelled by a reset must still take its answer,
        # or every later command would get the one before's.
        return await asyncio.shield(asyncio.create_task(self._exchange(command)))

    async def _exchange(self, command: str) -> tuple[dict, str]:
        async with self.lock:
            self.writer.write(command.encode() + b"\n\n")
            await self.writer.drain()
            return await self.waiting.get()

    async def api(self, command: str) -> str:
        if "\n" in command or "\r" in command:
            raise ValueError("line break in a command")
        return (await self._send("api " + command))[1].strip()

    async def background(self, command: str, job: str) -> None:
        if "\n" in command or "\r" in command:
            raise ValueError("line break in a command")
        await self._send(f"bgapi {command}\nJob-UUID: {job}")

    async def close(self) -> None:
        if self.task:
            self.task.cancel()
        self.writer.close()


def new_uuid() -> str:
    return str(uuid.uuid4())
