#!/usr/bin/env python3
"""Tests push_proof.py with a made-up iPhone and clock: python3 tool/ios/push_proof_test.py

What the real devicectl answers only a Mac with a phone can show.
"""
import contextlib
import datetime
import os
import io
import json
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import push_proof as p

START = datetime.datetime(2026, 12, 24, 14, 0, tzinfo=datetime.timezone(datetime.timedelta(hours=11)))


class FakePhone:
    """An iPhone, and the platform that sends it the plan's pushes on time."""

    def __init__(self, blocks, start, kills=(), drops=(), lets_control_live=False, unreported=(), dies=()):
        self.now = start.timestamp() - 60
        self.lines, self.logs, self.mode = [], [], "own"
        self.kills, self.drops, self.unreported, self.dies = set(kills), set(drops), set(unreported), set(dies)
        self.lets_control_live, self.running, self.run, self.count = lets_control_live, False, 0, 0
        self.is_locked = True
        self.due = [(when.timestamp() + s, block, n, what) for block, n, when, pushes in p.slots(blocks, start)
                    for s, what in pushes]

    # the clock
    def time(self):
        return self.now

    def sleep(self, seconds):
        end = self.now + seconds
        while self.due and self.due[0][0] <= end:
            self.now, block, n, what = self.due.pop(0)
            self.push(block, n, what)
        self.now = max(self.now, end)

    def add(self, event, **values):
        at = datetime.datetime.fromtimestamp(self.now, datetime.timezone.utc)
        self.lines.append({"event": event, "run": f"r{self.run}", "at": f"{at:%Y-%m-%dT%H:%M:%S.123Z}", **values})

    def launch(self):
        self.run, self.count, self.running = self.run + 1, 0, True
        self.leaves_out = self.mode == "unreported"
        self.add("launch", pid=100 + self.run, debugger=False, signedIn=True, ios="Version 27.1", build="1")

    def die(self, why):
        self.running = False
        when = datetime.datetime.fromtimestamp(self.now, START.tzinfo)
        self.logs.append((f"Runner-{len(self.logs)}.ips", '{"app_name":"Runner"}\n' + json.dumps(
            {"captureTime": f"{when:%Y-%m-%d %H:%M:%S}.1234 +1100", "termination": {"namespace": "CALLKIT", "code": why}})))

    def push(self, block, n, what):
        if (block, n) in self.drops or "real call" in what and "hang" in what:
            return
        if not self.running:
            self.launch()
        self.count += 1
        kind = "call_cancelled" if "cancel" in what else "incoming_call"
        self.add("push", push=self.count, type=kind, app="background")
        if self.leaves_out:
            self.leaves_out, self.mode = False, "own"
            self.add("control", push=self.count)
            if not self.lets_control_live:
                self.die(0xBAADCA11)
            return
        known = kind == "call_cancelled" and what == "cancel"
        code = -1 if not known or self.mode != "own" else 2
        self.add("returned", push=self.count, reported=(block, n) not in self.unreported)
        self.add("answer", push=self.count, code=code)
        if (block, n) in self.kills and known:
            self.die(0xBAADCA11)
        if (block, n) in self.dies and known:
            self.running = False

    # devicectl
    def locked(self):
        return self.is_locked

    def set_mode(self, word):
        self.mode = word
        return True

    def ctl(self, *args, answer=False):
        assert args[:2] == ("process", "launch") and "--console" not in args, args
        self.launch()
        self.add("token", last4="beef")
        return True

    def record(self, to):
        to.write_text("".join(json.dumps(x) + "\n" for x in self.lines) + '{"event": "cut o')
        return p.read_lines(to)

    def close(self, record):
        if not self.running:
            return "gone"
        self.running = False
        return "closed"

    def crash_logs(self):
        return [name for name, _ in self.logs]

    def crash_log(self, name, to):
        Path(to).write_text(dict(self.logs)[name])


class PushProofTest(unittest.TestCase):
    def proof(self, blocks=p.HANDS_FREE, mode="own", **phone):
        self.folder = Path(tempfile.mkdtemp())
        self.phone = FakePhone(blocks, START, **phone)
        session = p.Session(self.folder, self.phone, self.phone)
        self.phone.is_locked = False
        session.start(mode)
        self.phone.is_locked = True
        with contextlib.redirect_stdout(io.StringIO()):
            session.run(blocks, START, say=lambda _: None)
            code = session.collect()
        return code, (self.folder / "report.md").read_text()

    def test_a_clean_run_passes(self):
        code, text = self.proof()
        self.assertEqual(code, 0, text)
        self.assertIn("refused as already there: 31.", text)

    def test_the_fallback_passes_too(self):
        code, text = self.proof(mode="fresh")
        self.assertEqual(code, 0, text)

    def test_one_kill_fails_it(self):
        code, text = self.proof(kills=[("background", 4)])
        self.assertEqual(code, 1, text)
        self.assertIn("ended the app 1 time(s) for a push", text)

    def test_our_own_fault_fails_it(self):
        code, text = self.proof(unreported=[("twice", 2)])
        self.assertEqual(code, 1, text)
        self.assertIn("a fault of ours", text)

    def test_without_a_working_control_nothing_is_proven(self):
        code, text = self.proof(lets_control_live=True)
        self.assertEqual(code, 2, text)
        self.assertIn("may not have been checking", text)
        code, text = self.proof(blocks=[b for b in p.HANDS_FREE if b != "control"])
        self.assertEqual(code, 2, text)

    def test_an_end_without_a_reason_is_not_a_pass(self):
        for block in ("background", "closed", "ringing"):
            code, text = self.proof(dies=[(block, 3)])
            self.assertEqual(code, 2, text)

    def test_missing_pushes_are_not_a_pass(self):
        code, text = self.proof(drops=[("closed", n) for n in range(6, 11)])
        self.assertEqual(code, 2, text)
        self.assertIn("closed 6: 1 incoming_call, 1 call_cancelled", text)
        code, text = self.proof(drops=[("canary", 1)])
        self.assertIn("may have stopped our pushes", text)

    def test_a_swipe_by_hand_is_expected(self):
        _, text = self.proof(blocks=["swiped"], dies=[("swiped", 1), ("swiped", 2)])
        self.assertNotIn("don't know why", text)

    def test_the_next_days_canary_joins_the_same_report(self):
        self.proof()
        tomorrow = START + datetime.timedelta(days=1)
        self.phone.due = [(tomorrow.timestamp(), "canary", 1, "call")]
        self.phone.now, self.phone.running = tomorrow.timestamp() - 60, False
        session = p.Session(self.folder, self.phone, self.phone)
        with contextlib.redirect_stdout(io.StringIO()):
            session.run(["canary"], tomorrow, say=lambda _: None)
            self.assertEqual(session.collect(), 0, (self.folder / "report.md").read_text())
            self.phone.due, self.phone.now = [], tomorrow.timestamp() + 100
            session.run(["canary"], tomorrow + datetime.timedelta(minutes=5), say=lambda _: None)
            self.assertEqual(session.collect(), 2, "it didn't come")

    def test_it_refuses_a_wrong_start(self):
        phone = FakePhone(["canary"], START)
        session = p.Session(Path(tempfile.mkdtemp()), phone, phone)
        with self.assertRaisesRegex(p.Stop, "unlock"):
            session.start("own")
        phone.is_locked = False
        with self.assertRaisesRegex(p.Stop, "lock the iPhone first"):
            session.run(["canary"], START)
        real = phone.launch
        for key, value, why in (("debugger", True, "debugger"), ("signedIn", False, "never signs in")):
            def launch():
                real()
                phone.lines[-1][key] = value
            phone.launch = launch
            with self.assertRaisesRegex(p.Stop, why):
                session.start("own")

    def test_the_plan_never_overlaps(self):
        for block, (_, _, apart, pushes, closes, _) in p.BLOCKS.items():
            self.assertLessEqual(pushes[-1][0] + (10 + 9 if closes else 9), apart, block)

    def test_the_commands_to_devicectl(self):
        folder = Path(tempfile.mkdtemp())
        answers = {"processes": {"result": {"runningProcesses": [
                       {"executable": "file:///x/Runner.app/Runner", "processIdentifier": 107}]}},
                   "files": {"result": {"files": [{"name": "Runner-1.ips"}, {"name": "Other-1.ips"}]}},
                   "lockState": {"result": {"passcodeRequired": True}}}
        (folder / "answers").write_text(json.dumps(answers))
        (folder / "xcrun").write_text(f"""#!{sys.executable}
import json, sys
a, here = sys.argv[1:], {str(folder)!r}
open(here + "/calls", "a").write(" ".join(a) + "\\n")
if "--json-output" in a:
    open(a[a.index("--json-output") + 1], "w").write(json.dumps(json.load(open(here + "/answers"))[a[3]]))
sys.exit("terminate" in a and "107" not in a)
""")
        (folder / "xcrun").chmod(0o755)
        with unittest.mock.patch.dict(os.environ, {"PATH": f"{folder}:{os.environ['PATH']}"}):
            phone = p.Phone("U1")
            self.assertTrue(phone.locked())
            self.assertEqual(phone.crash_logs(), ["Runner-1.ips"])
            self.assertEqual(phone.close([{"event": "launch", "pid": 107}]), "closed")
            self.assertEqual(phone.close([{"event": "launch", "pid": 5}]), "gone")
            self.assertEqual(phone.close([]), "not closed")
            self.assertTrue(phone.set_mode("off"))
        calls = (folder / "calls").read_text()
        self.assertIn("devicectl device process terminate --pid 107 --device U1", calls)
        self.assertNotIn("--console", calls)

    def test_an_unreadable_crash_log_is_still_read(self):
        file = Path(tempfile.mkdtemp()) / "Runner-x.ips"
        file.write_text("{}\nnot json: Killing app because it never posted an incoming call to the system")
        self.assertTrue(p.crash(file)["push"])


if __name__ == "__main__":
    unittest.main()
