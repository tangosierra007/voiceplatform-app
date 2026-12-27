"""Just enough SIP to frame, read and edit messages on a TLS connection."""

import re

_COMPACT = {
    "v": "via", "f": "from", "t": "to", "i": "call-id", "m": "contact", "l": "content-length",
    "c": "content-type", "k": "supported", "s": "subject", "r": "refer-to", "b": "referred-by",
    "e": "content-encoding", "o": "event", "u": "allow-events",
}
MAX_HEAD = 64 * 1024
MAX_BODY = 256 * 1024


class BadMessage(Exception):
    pass


class Message:
    def __init__(self, start: str, headers: list[tuple[str, str]], body: bytes = b""):
        self.start = start
        self.headers = headers
        self.body = body

    @classmethod
    def parse(cls, head: bytes, body: bytes = b"") -> "Message":
        lines = head.decode("utf-8", "surrogateescape").split("\r\n")
        headers: list[tuple[str, str]] = []
        for line in lines[1:]:
            if line[:1] in (" ", "\t") and headers:
                name, value = headers[-1]
                headers[-1] = (name, value + " " + line.strip())
                continue
            name, colon, value = line.partition(":")
            if not colon:
                raise BadMessage(f"header without a colon after {lines[0][:40]!r}")
            headers.append((name.strip(), value.strip()))
        if "SIP/2.0" not in lines[0]:
            raise BadMessage("not SIP")
        return cls(lines[0], headers, body)

    def encode(self) -> bytes:
        self.set("Content-Length", str(len(self.body)))
        head = "\r\n".join([self.start] + [f"{n}: {v}" for n, v in self.headers]) + "\r\n\r\n"
        return head.encode("utf-8", "surrogateescape") + self.body

    # Headers

    @staticmethod
    def _key(name: str) -> str:
        n = name.lower()
        return _COMPACT.get(n, n)

    def get(self, name: str) -> str | None:
        k = self._key(name)
        return next((v for n, v in self.headers if self._key(n) == k), None)

    def all(self, name: str) -> list[str]:
        k = self._key(name)
        return [v for n, v in self.headers if self._key(n) == k]

    def set(self, name: str, value: str) -> None:
        k = self._key(name)
        for i, (n, _) in enumerate(self.headers):
            if self._key(n) == k:
                self.headers[i] = (n, value)
                self.headers[i + 1:] = [h for h in self.headers[i + 1:] if self._key(h[0]) != k]
                return
        self.headers.append((name, value))

    def add(self, name: str, value: str) -> None:
        self.headers.append((name, value))

    def remove(self, name: str) -> None:
        k = self._key(name)
        self.headers = [h for h in self.headers if self._key(h[0]) != k]

    def edit(self, names: tuple[str, ...], fn) -> None:
        keys = {self._key(n) for n in names}
        self.headers = [(n, fn(v) if self._key(n) in keys else v) for n, v in self.headers]

    # Parts

    @property
    def is_request(self) -> bool:
        return not self.start.startswith("SIP/2.0")

    @property
    def method(self) -> str:
        """The request's method, or the one a response answers."""
        if self.is_request:
            return self.start.split(" ", 1)[0].upper()
        return (self.get("CSeq") or "").split(" ")[-1].upper()

    @property
    def uri(self) -> str:
        parts = self.start.split(" ")
        return parts[1] if self.is_request and len(parts) > 2 else ""

    @uri.setter
    def uri(self, value: str) -> None:
        parts = self.start.split(" ")
        parts[1] = value
        self.start = " ".join(parts)

    @property
    def status(self) -> int:
        return 0 if self.is_request else int(self.start.split(" ")[1])

    @property
    def call_id(self) -> str:
        return self.get("Call-ID") or ""

    @property
    def cseq(self) -> int:
        return int((self.get("CSeq") or "0").split(" ")[0])

    def tag(self, name: str) -> str | None:
        m = re.search(r";\s*tag=([^;>\s]+)", (self.get(name) or "").rpartition(">")[2] or self.get(name) or "")
        return m.group(1) if m else None

    @property
    def sdp(self) -> str | None:
        if not self.body or "sdp" not in (self.get("Content-Type") or "").lower():
            return None
        return self.body.decode("utf-8", "replace")

    def set_sdp(self, sdp: str | None) -> None:
        if sdp is None:
            self.body = b""
            self.remove("Content-Type")
            self.remove("Content-Disposition")
        else:
            self.body = sdp.encode()
            self.set("Content-Type", "application/sdp")

    def reply(self, status: int, reason: str, tag: str) -> "Message":
        """A response this side makes for the request."""
        headers = [("Via", v) for v in self.all("Via")]
        to = self.get("To") or ""
        if not self.tag("To"):
            to += f";tag={tag}"
        headers += [("From", self.get("From") or ""), ("To", to), ("Call-ID", self.call_id),
                    ("CSeq", self.get("CSeq") or "")]
        return Message(f"SIP/2.0 {status} {reason}", headers)


def uri_user(value: str) -> str:
    """The user part of the first SIP or tel URI in a header value, or ''."""
    m = re.search(r"\bsips?:([^@;>\s]+)@|\btel:([^;>\s]+)", value, re.IGNORECASE)
    return (m.group(1) or m.group(2)) if m else ""


async def read_message(reader, on_keepalive=None) -> Message | None:
    """The next message, or None at the end of the stream. Skips keepalives
    (RFC 5626 CRLFs); calls `on_keepalive` for each ping."""
    head = b""
    while True:
        line = await reader.readline()
        if not line:
            return None
        if not head and line in (b"\r\n", b"\n"):
            if on_keepalive and await reader.readexactly(2) == b"\r\n":
                on_keepalive()
            continue
        if line in (b"\r\n", b"\n"):
            break
        head += line
        if len(head) > MAX_HEAD:
            raise BadMessage("headers too long")
    msg = Message.parse(head.rstrip(b"\r\n").replace(b"\r\n", b"\n").replace(b"\n", b"\r\n"))
    try:
        length = int(msg.get("Content-Length") or "0")
    except ValueError:
        raise BadMessage("bad Content-Length") from None
    if not 0 <= length <= MAX_BODY:
        raise BadMessage("bad Content-Length")
    if length:
        msg.body = await reader.readexactly(length)
    return msg
