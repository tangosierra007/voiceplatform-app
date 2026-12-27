"""A bare SIP client: the bench checks itself with it, and the self-test uses
it for what a well-behaved phone never sends."""

import hashlib
import re
import secrets
import socket
import ssl
import time

from .sip import Message


class Raw:
    """A bare SIP client on its own TLS connection."""

    def __init__(self, port: int, ca: str, account: dict, domain: str, host: str = "localhost",
                 address: str = "127.0.0.1", source: str | None = None):
        ctx = ssl.create_default_context(cafile=ca)
        self.sock = ctx.wrap_socket(socket.create_connection(
            (address, port), timeout=10, source_address=(source, 0) if source else None), server_hostname=host)
        self.local = self.sock.getsockname()
        self.account, self.domain = account, domain
        self.buffer = b""
        self.cseq = 1

    def send(self, msg: Message) -> None:
        self.sock.sendall(msg.encode())

    def receive(self, timeout: float = 10) -> Message | None:
        self.sock.settimeout(timeout)
        try:
            while b"\r\n\r\n" not in self.buffer:
                chunk = self.sock.recv(65536)
                if not chunk:
                    return None
                self.buffer += chunk
            head, _, rest = self.buffer.partition(b"\r\n\r\n")
            msg = Message.parse(head.lstrip(b"\r\n"))
            length = int(msg.get("Content-Length") or 0)
            while len(rest) < length:
                rest += self.sock.recv(65536)
        except TimeoutError:
            return None
        msg.body, self.buffer = rest[:length], rest[length:]
        return msg

    def request(self, method: str, uri: str, to: str, headers: dict | None = None, sdp: str | None = None,
                call_id: str | None = None, tag: str | None = None, cseq: int | None = None) -> Message:
        self.cseq += 1
        user = self.account["authUsername"]
        msg = Message(f"{method} {uri} SIP/2.0", [
            ("Via", f"SIP/2.0/TLS {self.local[0]}:{self.local[1]};branch=z9hG4bK{secrets.token_hex(8)};rport"),
            ("Max-Forwards", "70"), ("From", f"<sip:{user}@{self.domain}>;tag={tag or secrets.token_hex(4)}"),
            ("To", to), ("Call-ID", call_id or secrets.token_hex(12)),
            ("CSeq", f"{cseq or self.cseq} {method}"),
            ("Contact", f"<sip:{user}@{self.local[0]}:{self.local[1]};transport=tls>"),
            *(headers or {}).items()])
        msg.set_sdp(sdp)
        return msg

    def final(self, timeout: float = 15) -> Message | None:
        """The next final response; the provisional ones are in `self.early`."""
        self.early = []
        deadline = time.monotonic() + timeout
        while (left := deadline - time.monotonic()) > 0:
            msg = self.receive(left)
            if msg is None:
                return None
            if not msg.is_request and msg.status >= 200:
                return msg
            self.early.append(msg)
        return None

    def authorised(self, first: Message, timeout: float = 15) -> Message | None:
        """Sends the request, answers one digest challenge, returns the final response."""
        self.send(first)
        answer = self.final(timeout)
        if answer is None or answer.status not in (401, 407):
            return answer
        if first.method == "INVITE":
            self.ack(first, answer)
        challenge = answer.get("WWW-Authenticate") or answer.get("Proxy-Authenticate")
        get = {k.lower(): v for k, v in re.findall(r'(\w+)="?([^",]+)"?', challenge)}
        md5 = lambda s: hashlib.md5(s.encode()).hexdigest()  # noqa: E731
        user, cnonce = self.account["authUsername"], secrets.token_hex(8)
        ha1 = md5(f"{user}:{get['realm']}:{self.account['password']}")
        response = md5(f"{ha1}:{get['nonce']}:00000001:{cnonce}:auth:{md5(f'{first.method}:{first.uri}')}")
        name = "Authorization" if answer.status == 401 else "Proxy-Authorization"
        self.cseq += 1
        first.set("CSeq", f"{self.cseq} {first.method}")
        first.set("Via", f"SIP/2.0/TLS {self.local[0]}:{self.local[1]};branch=z9hG4bK{secrets.token_hex(8)};rport")
        first.set(name, f'Digest username="{user}", realm="{get["realm"]}", nonce="{get["nonce"]}", '
                        f'uri="{first.uri}", response="{response}", algorithm=MD5, cnonce="{cnonce}", qop=auth, nc=00000001')
        self.send(first)
        return self.final(timeout)

    def ack(self, invite: Message, answer: Message) -> None:
        contact = re.search(r"<([^>]+)>", answer.get("Contact") or "")
        ok = answer.status < 300
        ack = Message(f"ACK {contact.group(1) if ok and contact else invite.uri} SIP/2.0", [
            ("Via", f"SIP/2.0/TLS {self.local[0]}:{self.local[1]};branch=z9hG4bK{secrets.token_hex(8)};rport"
             if ok else invite.get("Via")),
            ("Max-Forwards", "70"), ("From", invite.get("From")), ("To", answer.get("To")),
            ("Call-ID", invite.call_id), ("CSeq", f"{invite.cseq} ACK")])
        self.send(ack)

    def bye(self, invite: Message, answer: Message) -> None:
        contact = re.search(r"<([^>]+)>", answer.get("Contact") or "").group(1)
        self.cseq += 1
        self.send(Message(f"BYE {contact} SIP/2.0", [
            ("Via", f"SIP/2.0/TLS {self.local[0]}:{self.local[1]};branch=z9hG4bK{secrets.token_hex(8)};rport"),
            ("Max-Forwards", "70"), ("From", invite.get("From")), ("To", answer.get("To")),
            ("Call-ID", invite.call_id), ("CSeq", f"{self.cseq} BYE")]))

    def register(self, timeout: float = 10, expires: int = 60) -> int:
        aor = f"sip:{self.account['authUsername']}@{self.domain}"
        msg = self.request("REGISTER", f"sip:{self.domain}", f"<{aor}>", {"Expires": str(expires)})
        answer = self.authorised(msg, timeout)
        return answer.status if answer else 0

    def close(self) -> None:
        self.sock.close()


def knock(address: str, port: int, source: str | None = None) -> bytes:
    """What a stranger gets for a TLS hello: it should be nothing."""
    incoming, outgoing = ssl.MemoryBIO(), ssl.MemoryBIO()
    hello = ssl.create_default_context().wrap_bio(incoming, outgoing, server_hostname=address)
    try:
        hello.do_handshake()
    except ssl.SSLWantReadError:
        pass
    try:
        with socket.create_connection((address, port), timeout=3, source_address=(source, 0) if source else None) as s:
            s.sendall(outgoing.read())
            return s.recv(1000)
    except OSError:
        return b""


def probe(port: int, ca: str, domain: str, password: str) -> dict:
    """Registers and unregisters the bench's own user, as an app would."""
    raw = Raw(port, ca, {"authUsername": "probe", "password": password}, domain)
    try:
        cert = raw.sock.getpeercert()
        days = int((ssl.cert_time_to_seconds(cert["notAfter"]) - time.time()) / 86400)
        return {"tls": raw.sock.version(), "certificateDays": days, "registration": raw.register(expires=0)}
    finally:
        raw.close()
