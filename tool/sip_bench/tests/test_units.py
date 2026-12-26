"""The parts of the bench that need no server: python3 -m unittest discover -s tool/sip_bench/tests"""

import sys
import types
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

from sipbench import sdp  # noqa: E402
from sipbench.calls import NUMBERS, short_code  # noqa: E402
from sipbench.emergency import emergency_in_uris, emergency_number_in  # noqa: E402
from sipbench.relay import Link  # noqa: E402
from sipbench.phone import PhoneError, PhoneMode, lan_address  # noqa: E402
from sipbench.scrub import scrub  # noqa: E402
from sipbench.sip import Message  # noqa: E402
from urllib.parse import quote  # noqa: E402

TABLE = HERE.parents[2] / "packages/vp_linphone/test/fixtures/emergency_numbers.txt"

OFFER = "\r\n".join([
    "v=0", "o=- 1 1 IN IP4 192.0.2.7", "s=-", "c=IN IP4 192.0.2.7", "t=0 0",
    "m=audio 7078 RTP/SAVP 96 8 101", "a=rtpmap:96 opus/48000/2", "a=fmtp:96 useinbandfec=1",
    "a=rtpmap:101 telephone-event/8000",
    "a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:QUJD", "a=crypto:2 AES_CM_128_HMAC_SHA1_32 inline:REVG", ""])
OTHER = "\r\n".join([
    "v=0", "o=- 2 2 IN IP4 127.0.0.1", "s=-", "c=IN IP4 127.0.0.1", "t=0 0", "m=audio 16400 RTP/SAVP 8 101",
    "a=rtpmap:8 PCMA/8000", "a=crypto:5 AES_CM_128_HMAC_SHA1_32 inline:R0hJ", ""])


def rows():
    for line in TABLE.read_text(encoding="utf-8").split("\n"):
        kind, tab, number = line.partition("\t")
        if tab and kind in ("E", "N"):
            yield kind == "E", number


class Emergency(unittest.TestCase):
    def test_the_shared_table(self):
        table = list(rows())
        self.assertGreater(len(table), 300)
        for emergency, number in table:
            self.assertEqual(emergency_number_in(number) is not None, emergency, repr(number))

    def test_every_form_inside_a_uri(self):
        for emergency, number in rows():
            for escaped in {quote(number, safe=""), quote(number, safe="+*")}:
                for uri in (f"<sip:{escaped}@bench.voiceplatform.test;user=phone>", f"tel:{escaped}"):
                    if number and not any(c.isalpha() for c in number):
                        self.assertEqual(emergency_in_uris(uri) is not None, emergency, uri)

    def test_other_ways_to_write_one(self):
        for uri in ("sip:000", "sip:112;transport=tls", "sip:106:5061", "sips:000@x", "tel:000;phone-context=+61",
                    "tel:00;phone-context=+61", "urn:service:sos", "urn:service:sos.fire",
                    "<sip:000@x?Replaces=a%3Bto-tag%3D1>", "sip:000;x=1@x"):
            self.assertIsNotNone(emergency_in_uris(uri), uri)

    def test_the_benchs_own_addresses_are_not(self):
        for uri in ("sip:app1@bench.voiceplatform.test", "sip:127.0.0.1:5061;transport=tls", "sip:app112@x",
                    "sip:mod_sofia@127.0.0.1:5071", *(f"sip:{n}@x" for n in NUMBERS)):
            self.assertIsNone(emergency_in_uris(uri), uri)


class Scrub(unittest.TestCase):
    def test_secrets_go_and_the_rest_stays(self):
        text = scrub("\n".join([
            "REGISTER sip:bench.voiceplatform.test SIP/2.0",
            'Authorization: Digest username="app1", nonce="n0nce", response="deadbeef"',
            "Proxy-Authorization: Digest response=cafe", 'WWW-Authenticate: Digest nonce="abc123"',
            "Contact: <sip:app1@127.0.0.1:50000;pn-provider=apns;pn-prid=SECRETTOKEN;pn-param=TEAM.app>;"
            '+sip.instance="<urn:uuid:1>"',
            "a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:KEYKEYKEY|2^20"]))
        for secret in ("n0nce", "deadbeef", "cafe", "abc123", "SECRETTOKEN", "TEAM", "KEYKEYKEY"):
            self.assertNotIn(secret, text)
        for kept in ("pn-provider=apns", "pn-prid=", "+sip.instance", "AES_CM_128_HMAC_SHA1_80"):
            self.assertIn(kept, text)

    def test_only_fictional_numbers_stay(self):
        self.assertIn("0355500701", scrub("INVITE sip:0355500701@x SIP/2.0"))
        self.assertIn("+61355501201", scrub("X-VP-Called: +61355501201"))
        self.assertEqual(scrub("INVITE sip:12345678901@x SIP/2.0"), "INVITE sip:[number]@x SIP/2.0")


class Sdp(unittest.TestCase):
    def test_reads_srtp(self):
        a = sdp.Audio(OFFER)
        self.assertTrue(a.srtp)
        self.assertFalse(a.plain)

    def test_the_fault_is_really_plain(self):
        plain = sdp.make_plain(OFFER, 4000)
        a = sdp.Audio(plain)
        self.assertTrue(a.plain)
        self.assertEqual((a.port, a.proto), (4000, "RTP/AVP"))
        self.assertNotIn("inline:", plain)
        self.assertTrue(sdp.Audio(sdp.make_secure(plain, [])).srtp)

    def test_a_late_offers_two_answers(self):
        for mine, theirs, tag in ((OFFER, OTHER, "5"), (OTHER, OFFER, "2")):
            a = sdp.Audio(sdp.answer_from(mine, theirs))
            self.assertEqual(a.payloads, ["8"])
            self.assertEqual(a.cryptos, [(tag, "AES_CM_128_HMAC_SHA1_32")])


class Sip(unittest.TestCase):
    def test_round_trip_with_compact_and_folded_headers(self):
        m = Message.parse(b"INVITE sip:701@x SIP/2.0\r\nv: SIP/2.0/TLS a;branch=1\r\nf: <sip:a@x>;tag=1\r\n"
                          b"t: <sip:701@x>\r\ni: abc\r\nCSeq: 2 INVITE\r\nSubject: one\r\n two", b"")
        self.assertEqual((m.method, m.call_id, m.cseq, m.tag("From"), m.tag("To")), ("INVITE", "abc", 2, "1", None))
        self.assertEqual(m.get("Subject"), "one two")
        self.assertEqual(m.reply(403, "No", "zz").tag("To"), "zz")

    def test_short_codes(self):
        for n in ("701", "0355500701", "+61355500701", "03 5550 0701", "0011613 5550 0701"):
            self.assertEqual(short_code(n), "701", n)
        self.assertEqual(short_code("0355501701"), "0355501701")


def link_for(here: str) -> Link:
    """The relay's connection for an app that knows it as `here`, with no sockets."""
    link = Link.__new__(Link)
    link.relay = types.SimpleNamespace(port=5061, engine_port=5071, engine_host="127.0.0.1")
    link.here, link.seen_as = here, "127.0.0.1:50001"
    link.app_peer, link.app_contact = ("127.0.0.1", 50002), "127.0.0.1:50002"
    return link


class Addresses(unittest.TestCase):
    def test_the_app_answers_through_the_relay(self):
        """A response goes to the address in the top Via, so that must be the relay's."""
        for here in ("localhost", "192.0.2.7"):  # on this Mac, and for a phone
            link = link_for(here)
            via = "SIP/2.0/TLS 127.0.0.1:5071;branch=z9hG4bK1"
            ask = Message("BYE sip:app1@127.0.0.1:50001 SIP/2.0", [("Via", via), ("CSeq", "1 BYE")])
            link._to_app_addresses(ask)
            self.assertEqual(ask.get("Via"), f"SIP/2.0/TLS {here}:5061;branch=z9hG4bK1")
            answer = Message("SIP/2.0 200 OK", [("Via", ask.get("Via")), ("CSeq", "1 BYE")])
            link._to_engine_addresses(answer)
            self.assertEqual(answer.get("Via"), via)

    def test_only_the_top_via_is_changed(self):
        """Every kind of request FreeSWITCH sends, the short header name too. The
        Vias below the top one, and other ports, belong to someone else."""
        for method in ("INVITE", "ACK", "BYE", "CANCEL", "REFER", "NOTIFY", "OPTIONS"):
            for name in ("Via", "v"):
                link = link_for("10.0.0.1")
                vias = ["SIP/2.0/TLS 127.0.0.1:5071;rport;branch=z9hG4bK1", "SIP/2.0/TLS 127.0.0.1:5071;branch=z9hG4bK0"]
                ask = Message(f"{method} sip:app1@127.0.0.1:50001 SIP/2.0",
                              [*((name, v) for v in vias), ("CSeq", f"1 {method}")])
                link._to_app_addresses(ask)
                self.assertEqual(ask.all("Via"), ["SIP/2.0/TLS 10.0.0.1:5061;rport;branch=z9hG4bK1", vias[1]], method)
                answer = Message("SIP/2.0 488 Not Acceptable Here",
                                 [*(("Via", v) for v in ask.all("Via")), ("CSeq", f"1 {method}")])
                link._to_engine_addresses(answer)
                self.assertEqual(answer.all("Via"), vias, method)
        other = Message("BYE sip:a@b SIP/2.0", [("Via", "SIP/2.0/TLS 127.0.0.1:50711;branch=z9hG4bK1"), ("CSeq", "1 BYE")])
        link_for("10.0.0.1")._to_app_addresses(other)
        self.assertEqual(other.get("Via"), "SIP/2.0/TLS 127.0.0.1:50711;branch=z9hG4bK1")

    def test_the_apps_own_via_comes_back_as_it_sent_it(self):
        link = link_for("localhost")
        sent = "SIP/2.0/TLS 192.168.1.20:50002;branch=z9hG4bK7;rport"
        ask = Message("INVITE sip:701@bench.voiceplatform.test SIP/2.0", [("Via", sent), ("CSeq", "1 INVITE")])
        link._to_engine_addresses(ask)
        self.assertEqual(ask.get("Via"), sent)
        answer = Message("SIP/2.0 200 OK", [
            ("Via", "SIP/2.0/TLS 192.168.1.20:50002;branch=z9hG4bK7;rport=50001;received=127.0.0.1"), ("CSeq", "1 INVITE")])
        link._to_app_addresses(answer)
        self.assertEqual(answer.get("Via"),
                         "SIP/2.0/TLS 192.168.1.20:50002;branch=z9hG4bK7;rport=50002;received=127.0.0.1")


class PhoneTest(unittest.TestCase):
    def test_only_private_single_addresses(self):
        for good in ("10.0.0.1", "172.16.0.9", "172.31.255.1", "192.168.1.20"):
            self.assertEqual(lan_address(good, "x"), good)
        for bad in ("8.8.8.8", "127.0.0.1", "0.0.0.0", "169.254.1.1", "172.32.0.1", "192.0.2.1", "100.64.0.1",
                    "224.0.0.1", "10.0.0.0/24", "localhost", "::1", "", " 10.0.0.1"):
            with self.assertRaises(PhoneError, msg=bad):
                lan_address(bad, "x")

    def test_refuses_to_open_without_knowing_the_phone(self):
        for args in (("10.0.0.1", None, 20), ("10.0.0.1", "", 20), ("10.0.0.1", "10.0.0.1", 20),
                     ("10.0.0.1", "10.0.0.2", 0), ("10.0.0.1", "10.0.0.2", 61)):
            with self.assertRaises(PhoneError, msg=str(args)):
                PhoneMode(*args)

    def test_the_phone_is_given_the_relays_media_port(self):
        a = sdp.Audio(moved := sdp.set_media(OTHER + "a=rtcp:16401 IN IP4 127.0.0.1\r\n", "10.0.0.1", 4000))
        self.assertEqual((a.port, a.srtp), (4000, True))
        self.assertIn("c=IN IP4 10.0.0.1", moved)
        self.assertIn("a=rtcp:4001 IN IP4 10.0.0.1", moved)


if __name__ == "__main__":
    unittest.main()
