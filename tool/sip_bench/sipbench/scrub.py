"""Takes secrets out of SIP before it reaches the trace: digest values, SDES
keys, push tokens and any number that is not one of ACMA's fictional ones."""

import re

_AUTH = re.compile(r"^((?:proxy-)?(?:authorization|authenticate)|www-authenticate|authentication-info)\s*:.*$",
                   re.IGNORECASE | re.MULTILINE)
_KEY = re.compile(r"(inline:)[^\s\r\n]+")
_TOKEN = re.compile(r"(pn-(?:prid|tok|param)=)[^;>\s\"]+", re.IGNORECASE)
_USER = re.compile(r"((?:sips?|tel):)([^@;>\s]+)", re.IGNORECASE)
_VP = re.compile(r"^(X-VP-(?:Called|Caller-Id|Caller-Applied)\s*:)(.*)$", re.IGNORECASE | re.MULTILINE)
_RUN = re.compile(r"\+?\d(?:[\s().-]?\d){7,}")
_ACMA = re.compile(r"^(?:(?:\+|0011|00)?61|0)[2378](?:5550|7010)\d{4}$")


def _number(m: re.Match) -> str:
    digits = re.sub(r"[^\d+]", "", m.group(0))
    return m.group(0) if _ACMA.match(digits) else "[number]"


def scrub(text: str) -> str:
    text = _AUTH.sub(lambda m: f"{m.group(1)}: [scrubbed]", text)
    text = _KEY.sub(r"\1[scrubbed]", text)
    text = _TOKEN.sub(r"\1[scrubbed]", text)
    text = _USER.sub(lambda m: m.group(1) + _RUN.sub(_number, m.group(2)), text)
    return _VP.sub(lambda m: m.group(1) + _RUN.sub(_number, m.group(2)), text)
