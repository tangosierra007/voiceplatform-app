"""The other end for the self-test: pjsua from Homebrew's pjproject, and a raw
client for what a well-behaved phone never sends."""

import base64
import os
import random
import secrets
import shutil
import socket
import subprocess
import time
from pathlib import Path

from sipbench.probe import Raw  # noqa: F401


def free(port: int, kind: int = socket.SOCK_STREAM) -> bool:
    with socket.socket(socket.AF_INET, kind) as s:
        try:
            s.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


def pick(ports: range, kind: int) -> int:
    return next(p for p in random.sample(ports, 200) if free(p, kind))


class Phone:
    """One pjsua, registered over TLS, SRTP mandatory, no sound device."""

    def __init__(self, folder: Path, account: dict, domain: str, proxy: str, ca: str, number: int,
                 options: str = "", address: str = "127.0.0.1"):
        self.name = account["name"]
        self.folder = folder
        self.log = folder / f"{self.name}-{number}.log"
        self.port = pick(range(46000, 48000), socket.SOCK_STREAM)
        config = folder / f"{self.name}-{number}.cfg"
        fd = os.open(config, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(f"""--id sip:{account['authUsername']}@{domain}
--registrar sip:{domain}
--proxy {proxy};lr
--realm *
--username {account['authUsername']}
--password {account['password']}
--reg-timeout 60
--rereg-delay 2
--use-tls
--no-udp
--no-tcp
--tls-ca-file {ca}
--tls-verify-server
--use-srtp 2
--srtp-secure 0
--null-audio
--no-vad
--no-tones
--ec-tail 0
--dis-codec speex
--dis-codec GSM
--dis-codec iLBC
--bound-addr {address}
--ip-addr {address}
--local-port 0
--rtp-port {pick(range(48000, 58000, 40), socket.SOCK_DGRAM)}
--instance-id "<{account['instanceId']}>"
--reg-contact-uri-params ;pn-provider=apns;pn-prid=S3LFTESTT0KEN;pn-param=TEAMID.app
--log-file {self.log}
--log-level 4
--app-log-level 0
--use-cli
--cli-telnet-port {self.port}
--no-cli-console
{options}
""")
        self.out = open(folder / f"{self.name}-{number}.out", "wb")
        self.process = subprocess.Popen([pjsua(), "--config-file", str(config)], stdin=subprocess.DEVNULL,
                                        stdout=self.out, stderr=self.out)
        for _ in range(50):
            try:
                self.cli = socket.create_connection(("127.0.0.1", self.port), timeout=5)
                break
            except OSError:
                time.sleep(0.2)
        else:
            raise RuntimeError(f"pjsua did not start; see {self.log}")
        self._read()
        config.unlink()

    def _read(self) -> str:
        data = b""
        self.cli.settimeout(3)
        try:
            while not data.endswith(b"vm> "):
                chunk = self.cli.recv(65536)
                if not chunk:
                    break
                data += chunk
        except TimeoutError:
            pass
        return data.decode("latin-1")

    def do(self, command: str) -> str:
        self.cli.sendall(command.encode() + b"\r\n")
        return self._read()

    def answer(self, command: str) -> None:
        """An answer command, once the phone has seen the call the bench has sent."""
        for _ in range(25):
            if "No pending" not in self.do(command):
                return
            time.sleep(0.2)
        raise AssertionError("the phone never got the call")

    def call(self, number: str, domain: str = "bench.voiceplatform.test") -> None:
        self.do(f"call new sip:{number}@{domain}")

    def stop(self) -> None:
        self.cli.close()
        self.process.terminate()
        try:
            self.process.wait(8)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.out.close()


def pjsua() -> str:
    for p in (shutil.which("pjsua"), "/opt/homebrew/bin/pjsua", "/usr/local/bin/pjsua",
              "/home/linuxbrew/.linuxbrew/bin/pjsua"):
        if p and Path(p).exists():
            return p
    raise RuntimeError("the self-test needs pjsua: brew install pjproject")


def offer(port: int, secure: bool = True, codecs: str = "8 101", address: str = "127.0.0.1") -> str:
    key = base64.b64encode(secrets.token_bytes(30)).decode()
    lines = ["v=0", f"o=- 1 1 IN IP4 {address}", "s=-", f"c=IN IP4 {address}", "t=0 0",
             f"m=audio {port} RTP/{'SAVP' if secure else 'AVP'} {codecs}", "a=rtpmap:8 PCMA/8000",
             "a=rtpmap:96 opus/48000/2", "a=rtpmap:101 telephone-event/8000"]
    if secure:
        lines.append(f"a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:{key}")
    return "\r\n".join(lines) + "\r\n"
