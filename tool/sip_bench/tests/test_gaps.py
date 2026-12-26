"""The gap timing, with made-up packet times, and once through the real media relay."""

import asyncio
import io
import json
import socket
import sys
import tempfile
import types
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import cli  # noqa: E402
from sipbench.calls import Call  # noqa: E402
from sipbench.gaps import Sound, rtp_header, words  # noqa: E402
from sipbench.phone import Loopback, MediaPair  # noqa: E402


def rtp(seq: int, ssrc: int = 1, kind: int = 8) -> bytes:
    return bytes([0x80, kind]) + (seq & 0xFFFF).to_bytes(2, "big") + bytes(4) + ssrc.to_bytes(4, "big") + bytes(20)


class Made:
    """A call with a clock that the test moves."""

    def __init__(self):
        self.now = 1000.0
        self.sound = Sound(lambda: self.now)
        self.seq = {"toApp": 65500, "fromApp": 7}  # one of them wraps round

    def play(self, seconds: float, ways=("toApp", "fromApp"), ssrc: int = 1) -> None:
        for _ in range(round(seconds * 50)):
            for way in ways:
                self.sound.packet(way, rtp(self.seq[way], ssrc))
                self.seq[way] += 1
            self.now += 0.02

    def quiet(self, seconds: float) -> None:
        self.now += seconds

    def facts(self, way: str = "toApp") -> dict:
        return self.sound.facts()[way]

    def verdict(self) -> str:
        return self.sound.facts()["verdict"]

    def words(self) -> str:
        return words({"id": "out-1", "user": "app1", "number": "720", "direction": "fromApp",
                      "state": "ended" if self.sound.ended else "answered", "sound": self.sound.facts()})


class Gaps(unittest.TestCase):
    def setUp(self):
        self.call = Made()

    def answered(self, wait: float = 0.1) -> Made:
        self.call.sound.answer()
        self.call.quiet(wait)
        return self.call

    def test_a_good_call(self):
        c = self.answered()
        c.play(60)
        c.sound.end()
        for way in ("toApp", "fromApp"):
            f = c.facts(way)
            self.assertEqual((f["firstPacketSeconds"], f["packets"], f["gaps"], f["lost"], f["streamChanges"]),
                             (0.1, 3000, [], 0, []), way)
            self.assertAlmostEqual(f["packetsPerSecond"], 50, delta=0.2)
        self.assertEqual(c.verdict(), "pass")

    def test_a_deliberate_gap_in_one_direction(self):
        c = self.answered(0.2)
        c.play(23.8)
        c.play(3.08, ("fromApp",))
        c.play(10)
        c.sound.end()
        [gap] = c.facts()["gaps"]
        self.assertEqual((round(gap["at"]), round(gap["seconds"], 1), gap["why"], gap["benchStalled"]),
                         (24, 3.1, "notSent", False))
        self.assertEqual((c.facts()["longestGapSeconds"], c.verdict()), (gap["seconds"], "fail"))
        self.assertEqual(c.facts("fromApp")["gaps"], [])
        self.assertIn("out-1, app1 to 720, 37 s: FAIL (limit 0.5 s)\n  To the phone: first sound 0.2 s after answer, "
                      "1 gap: 3.1 s at 24 s (nothing was sent).", c.words())
        self.assertIn("From the phone: first sound 0.2 s after answer, no gaps.", c.words())

    def test_what_is_listed_and_what_fails(self):
        for silence, listed, verdict in ((0.25, 0, "pass"), (0.4, 1, "pass"), (0.6, 1, "fail")):
            self.call = Made()
            c = self.answered()
            c.play(1)
            c.quiet(silence)
            c.play(1)
            self.assertEqual((len(c.facts()["gaps"]), c.verdict()), (listed, verdict), silence)

    def test_packets_lost_on_the_way(self):
        c = self.answered()
        c.play(2)
        c.seq["fromApp"] += 200
        c.quiet(4)
        c.play(2)
        self.assertEqual(c.facts("fromApp")["lost"], 200)
        self.assertEqual(c.facts("fromApp")["gaps"][0]["why"], "lost")
        self.assertIn("4.0 s at 2 s (200 packets lost on the way)", c.words())
        self.assertIn("(nothing was sent)", c.words())

    def test_late_and_double_packets_are_not_lost(self):
        c = self.answered()
        for seq in (10, 11, 13, 12, 12, 14, 16):
            c.sound.packet("toApp", rtp(seq))
            c.now += 0.02
        self.assertEqual((c.facts()["lost"], c.facts()["sequenceRestarts"]), (1, 0))

    def test_a_new_stream(self):
        c = self.answered()
        c.play(5)
        c.quiet(2)
        c.seq["fromApp"] = 40000  # a new stream starts anywhere, and nothing is lost by it
        c.play(5, ssrc=2)
        f = c.facts("fromApp")
        self.assertEqual((len(f["streamChanges"]), round(f["streamChanges"][0]), f["lost"], f["gaps"][0]["why"]),
                         (1, 7, 0, "newStream"))
        self.assertIn("new stream at 7 s", c.words())

    def test_no_sound_at_all(self):
        c = self.answered(0)
        c.play(5, ("fromApp",))
        self.assertEqual((c.facts()["firstPacketSeconds"], c.verdict()), (None, "fail"))
        self.assertIn("To the phone: no sound at all", c.words())

    def test_a_slow_start(self):
        c = self.answered(3.4)
        c.play(5)
        self.assertEqual((c.facts()["firstPacketSeconds"], c.facts()["gaps"], c.verdict()), (3.4, [], "fail"))

    def test_early_media_does_not_count_as_the_first_sound(self):
        c = self.call
        c.play(4, ("toApp",))
        self.assertIsNone(c.sound.facts())
        c.sound.answer()
        c.quiet(1)
        c.play(1)
        f = c.facts()
        self.assertEqual((f["firstPacketSeconds"], f["packets"], f["lost"]), (1, 50, 0))

    def test_a_silent_end(self):
        c = self.answered()
        c.play(5)
        c.quiet(2)
        self.assertEqual(c.facts()["gaps"][0]["why"], "stillQuiet")
        c.sound.end()
        c.quiet(50)
        c.play(1)  # after the end: not counted
        self.assertEqual((len(c.facts()["gaps"]), c.facts()["gaps"][0]["why"], c.facts()["packets"]),
                         (1, "untilEnd", 250))

    def test_a_hold_is_not_a_gap_but_a_slow_resume_is(self):
        for resume, verdict in ((0.1, "pass"), (2, "fail")):
            self.call = Made()
            c = self.answered()
            c.play(5)
            c.sound.sdp("app", "sendonly")
            c.sound.sdp("bench", "recvonly")
            c.quiet(10)
            c.sound.sdp("app", "sendrecv")
            self.assertEqual(c.facts()["gaps"], [])  # the other side hasn't agreed yet
            c.sound.sdp("bench", "sendrecv")
            c.quiet(resume)
            c.play(5)
            f = c.facts()
            self.assertEqual((c.verdict(), f["holdSeconds"]), (verdict, 10))
            self.assertAlmostEqual(f["longestGapSeconds"], 0 if verdict == "pass" else 2, places=1)

    def test_on_hold_from_the_answer(self):
        c = self.call
        c.sound.sdp("app", "recvonly")
        self.answered(5)
        c.play(1, ("toApp",))
        c.sound.sdp("app", "sendrecv")
        c.play(1)
        self.assertEqual(c.verdict(), "pass")

    def test_the_benchs_own_stall_is_named(self):
        c = self.answered()
        c.play(5)
        c.sound.stalled(c.now, c.now + 1)
        c.quiet(1)
        c.play(1)
        self.assertTrue(c.facts()["gaps"][0]["benchStalled"])
        self.assertIn("the bench itself was held up", c.words())

    def test_tones_are_counted_without_their_digits(self):
        made, seq, at, start = Made(), 65530, 2 ** 32 - 4000, 0  # both wrap round

        def send(kind: int, start: int, way: str = "fromApp") -> None:
            made.sound.packet(way, bytes([0x80, kind]) + (seq & 0xFFFF).to_bytes(2, "big")
                              + (start % 2 ** 32).to_bytes(4, "big") + bytes(24))

        made.sound.answer()
        for same_start in (False, False, True, False):
            for _ in range(5):
                send(96, at)
                seq, at = seq + 1, at + 960
            start = start if same_start else at
            for n in range(7):  # as liblinphone does: the last one three times
                send(101 | (n == 0) << 7, start)
                seq += n < 4
            seq, at = seq + 1, at + 4800
        send(96, at), send(96, at)  # doubled on the way
        for _ in range(7):
            send(101, 5, "toApp")  # the far end's
        self.assertEqual(made.sound.tones.count, 4)

    def test_only_rtp_is_timed(self):
        self.assertEqual(rtp_header(rtp(513, 9)), (513, 9))
        self.assertEqual(rtp_header(rtp(5, 9, 8 | 0x80)), (5, 9))  # the marker bit
        for other in (b"", bytes(12), rtp(1)[:11], rtp(1, kind=200), rtp(1, kind=201), b"\r\n\r\n" * 4):
            self.assertIsNone(rtp_header(other), other)

    def test_a_fault_call_is_not_judged(self):
        call = Call("out-1", "fromApp", "app1", "733", "drop-srtp", "drop-srtp")
        call.reach("answered")
        self.assertIsNone(call.facts()["sound"]["verdict"])
        self.assertIn("not judged", words(call.facts()))
        self.assertIn("never answered", words(Call("in-1", "toApp", "app1", "0355501234", "answer").facts()))


class ThroughTheRelay(unittest.TestCase):
    def test_packets_pass_untouched_and_a_real_gap_is_timed(self):
        async def run():
            loop = asyncio.get_running_loop()
            phone, engine = (socket.socket(socket.AF_INET, socket.SOCK_DGRAM) for _ in range(2))
            for s in (phone, engine):
                s.bind(("127.0.0.1", 0))
                s.setblocking(False)
            sound = Sound()
            pair = MediaPair(Loopback(), sound)
            pair.phone_port, pair.engine_port = phone.getsockname()[1], engine.getsockname()[1]
            sound.answer()
            try:
                for seq in range(20):
                    if seq == 10:
                        await asyncio.sleep(0.7)
                    engine.sendto(rtp(seq), ("127.0.0.1", pair.engine_side))
                    self.assertEqual(await asyncio.wait_for(loop.sock_recv(phone, 2048), 5), rtp(seq))
                    phone.sendto(rtp(seq, 2), ("127.0.0.1", pair.phone_side))
                    self.assertEqual(await asyncio.wait_for(loop.sock_recv(engine, 2048), 5), rtp(seq, 2))
            finally:
                pair.close()
                phone.close()
                engine.close()
            return sound.facts()
        facts = asyncio.run(run())
        self.assertEqual(facts["verdict"], "fail")
        for way in ("toApp", "fromApp"):
            self.assertEqual((facts[way]["packets"], facts[way]["lost"]), (20, 0))
            self.assertAlmostEqual(facts[way]["longestGapSeconds"], 0.7, delta=0.2)


class Command(unittest.TestCase):
    def test_reads_the_last_run_once_the_bench_has_stopped(self):
        good, bad = Made(), Made()
        for c, quiet in ((good, 0), (bad, 2)):
            c.sound.answer()
            c.play(1)
            c.quiet(quiet)
            c.play(1)
            c.sound.end()
        base = {"user": "app1", "number": "720", "direction": "fromApp", "state": "ended"}
        calls = [{**base, "id": "out-1", "sound": bad.sound.facts()}, {**base, "id": "out-2", "sound": good.sound.facts()},
                 {**base, "id": "out-3", "sound": None}]
        with tempfile.TemporaryDirectory() as folder, mock.patch.dict("os.environ", {"VP_SIP_BENCH_DIR": folder}):
            Path(folder, "result.json").write_text(json.dumps({"calls": calls}))
            for call, every, code, text in ((None, False, 0, "out-2"), ("out-1", False, 1, "FAIL"),
                                            (None, True, 1, "out-1"), ("out-3", False, 0, "never answered")):
                out = io.StringIO()
                with redirect_stdout(out):
                    got = cli.gaps(types.SimpleNamespace(call=call, all=every, json=False))
                self.assertEqual(got, code, (call, every))
                self.assertIn(text, out.getvalue())


if __name__ == "__main__":
    unittest.main()
