"""Reading and editing the audio part of an SDP body."""

import base64
import re
import secrets

DIRECTIONS = ("sendrecv", "sendonly", "recvonly", "inactive")


def _lines(sdp: str) -> list[str]:
    return [line for line in re.split(r"\r?\n", sdp) if line]


def _join(lines: list[str]) -> str:
    return "\r\n".join(lines) + "\r\n"


def _audio(lines: list[str]) -> tuple[int, int]:
    """The audio section as a range of lines; (0, 0) without one."""
    start = next((i for i, s in enumerate(lines) if s.startswith("m=audio ")), None)
    if start is None:
        return 0, 0
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("m=")), len(lines))
    return start, end


class Audio:
    """What the audio section says."""

    def __init__(self, sdp: str):
        lines = _lines(sdp)
        start, end = _audio(lines)
        section = lines[start:end]
        m = section[0].split(" ") if section else ["m=audio", "0", ""]
        self.present = bool(section)
        self.port = int(m[1].split("/")[0])
        self.proto = m[2]
        self.payloads = m[3:]
        self.cryptos = [(c.group(1), c.group(2)) for s in section
                        if (c := re.match(r"a=crypto:(\d+) (\S+) ", s))]
        session = lines[:start] if section else lines
        self.direction = next((s[2:] for part in (section, session) for s in part if s[2:] in DIRECTIONS), "sendrecv")

    @property
    def srtp(self) -> bool:
        """Offers or agrees SRTP only: an SAVP profile with keys in it."""
        return self.present and "SAVP" in self.proto and bool(self.cryptos)

    @property
    def plain(self) -> bool:
        """Would carry RTP without crypto."""
        return self.present and self.port != 0 and not self.srtp


def set_host(sdp: str, host: str = "127.0.0.1") -> str:
    """Every address becomes loopback: the app may write its Wi-Fi address,
    which a socket bound to 127.0.0.1 can't send to on macOS."""
    return _join([f"c=IN IP4 {host}" if s.startswith("c=") else s for s in _lines(sdp)])


def set_media(sdp: str, host: str, port: int) -> str:
    """The same media at another address, for the phone test's media relay."""
    lines = _lines(set_host(sdp, host))
    start, end = _audio(lines)
    for i in range(start, end):
        if i == start:
            m = lines[i].split(" ")
            if m[1] != "0":
                m[1] = str(port)
            lines[i] = " ".join(m)
        elif lines[i].startswith("a=rtcp:"):
            lines[i] = f"a=rtcp:{port + 1} IN IP4 {host}"
    # Other ways in that the relay doesn't carry.
    return _join([s for s in lines if not s.startswith(("a=candidate:", "a=rtcp-mux"))])


def make_plain(sdp: str, port: int | None = None) -> str:
    """The fault: the same media with SRTP taken out."""
    lines = _lines(sdp)
    start, end = _audio(lines)
    out = []
    for i, s in enumerate(lines):
        if start <= i < end:
            if s.startswith("a=crypto:") or s.startswith("a=rtcp:"):
                continue
            if i == start:
                m = s.split(" ")
                m[2] = "RTP/AVP"
                if port:
                    m[1] = str(port)
                s = " ".join(m)
        out.append(s)
    return _join(out)


def crypto_lines(sdp: str) -> list[str]:
    lines = _lines(sdp)
    start, end = _audio(lines)
    return [s for s in lines[start:end] if s.startswith("a=crypto:")]


def make_secure(sdp: str, crypto: list[str]) -> str:
    """Undo a fault for FreeSWITCH's eyes only, so it stays in the call and any
    BYE is the app's own. Keys are made up when the app never gave any."""
    if not crypto:
        key = base64.b64encode(secrets.token_bytes(30)).decode()
        crypto = [f"a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:{key}"]
    lines = _lines(make_plain(sdp))
    start, _ = _audio(lines)
    m = lines[start].split(" ")
    m[2] = "RTP/SAVP"
    return _join(lines[:start] + [" ".join(m)] + crypto[:1] + lines[start + 1:])


def answer_from(sdp: str, other: str) -> str:
    """Turn the offer `sdp` into an answer to the offer `other`: its first
    static codec both have, and one key under the other side's tag. Used for a
    late offer, where each side has made an offer."""
    lines = _lines(sdp)
    start, end = _audio(lines)
    mine, theirs = Audio(sdp), Audio(other)
    payload = next((p for p in theirs.payloads if p in mine.payloads and int(p) < 96), None)
    if payload is None:
        raise ValueError("no static codec in common")
    suites = {suite: tag for tag, suite in reversed(theirs.cryptos)}
    crypto = next((s for s in crypto_lines(sdp) if s.split(" ")[1] in suites), None)
    if crypto is None:
        raise ValueError("no SRTP suite in common")
    suite = crypto.split(" ")[1]
    crypto = re.sub(r"^a=crypto:\d+", f"a=crypto:{suites[suite]}", crypto)
    m = lines[start].split(" ")[:3] + [payload]
    kept = [s for s in lines[start + 1:end] if not s.startswith("a=crypto:")
            and not (re.match(r"a=(rtpmap|fmtp|rtcp-fb):", s) and not re.match(rf"a=\S+?:{payload} ", s))]
    return _join(lines[:start] + [" ".join(m)] + kept + [crypto] + lines[end:])
