"""A mirror of the contract's emergencyNumberIn() (packages/call_engine), as
in Kotlin and Swift. tests/test_units.py checks it against the shared
table, packages/vp_linphone/test/fixtures/emergency_numbers.txt.

The app must never send one of these anywhere. The bench uses this rule only
to refuse and report one that got out.
"""

import re
from urllib.parse import unquote

_PREFIX = re.compile(r"^(?:[#*]31#|183[12])")


def emergency_number_in(dialled: str) -> str | None:
    rest = re.sub(r"[^0-9+*#]", "", dialled)
    while _PREFIX.match(rest):
        rest = _PREFIX.sub("", rest, count=1)
    digits = re.sub(r"[^0-9]", "", rest)
    international = rest.startswith("+")
    for idd in ("0011", "00"):
        if digits.startswith(idd + "61"):
            digits = digits[len(idd):]
            international = True
            break
    if digits.startswith("61"):
        digits = digits[2:]
        if international and digits == "00":
            digits = "000"
    if len(digits) == 4 and digits.startswith("0"):
        digits = digits[1:]
    return digits if digits in ("000", "112", "106") else None


_URI = re.compile(r"\b(sips?|tel|urn:service):([^\s<>\"]*)", re.IGNORECASE)


def emergency_in_uris(text: str) -> str | None:
    """The emergency number any SIP or tel URI in `text` would dial.

    Looks at the user part, a host with no user (`sip:000`), a tel number with
    its phone-context, and the RFC 5031 emergency service names.
    """
    for scheme, rest in _URI.findall(text):
        if scheme.lower() == "urn:service":
            if rest.lower().startswith("sos"):
                return "sos"
            continue
        rest = unquote(rest)
        # A "#31#" prefix can hold no "@", so the first one ends the user part.
        user, at, host = rest.partition("@")
        if not at:
            user = rest.partition("?")[0]
            if scheme.lower().startswith("sip"):
                user = re.sub(r":\d+(?=;|$)", "", user, count=1)
        number, *params = user.split(";")
        candidates = [number]
        for p in params:
            name, _, value = p.partition("=")
            if name.lower() == "phone-context" and value.startswith("+"):
                candidates.append(value + number)
        # A host name such as "10.0.6.1" is not a dialled number.
        if not at and "." in number:
            continue
        for c in candidates:
            # Letters mean a user name ("app112"), not a number.
            if re.search(r"[A-Za-z]", c):
                continue
            hit = emergency_number_in(c)
            if hit:
                return hit
    return None
