#!/usr/bin/env python3
"""Tests handset_ui.sh and handset_ui.py anywhere, with stand-ins for Xcode, the
iPhone and the bench: python3 tool/ios/handset_ui_test.py

They show what the script does and in which order. Only a Mac with an iPhone can
show that Xcode and iOS do what the stand-ins do.
"""
import gzip
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
UI_TESTS = REPO / "packages/vp_linphone/example/ios/HandsetUITests"
sys.dont_write_bytecode = True
sys.path.insert(0, str(REPO / "tool/ios"))
import handset_ui  # noqa: E402

PASSWORD = "planted-password-1"
BUNDLE = "au.com.voiceplatform.vp-linphone-example"

# The bench's control API, as tool/sip_bench/README.md has it, and /fake/... for
# what a phone would do to it.
FAKE_BENCH = r'''
import json, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from datetime import datetime, timezone
from pathlib import Path
run, log = Path(sys.argv[1]), Path(sys.argv[2])
calls, registrations = [], []
now = lambda: datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
def new(direction, number):
    c = {"id": f"c-{len(calls) + 1}", "direction": direction, "user": "app1", "number": number, "state": "ringing",
         "rang": True, "answeredAt": None, "endedAt": None, "finalStatus": None, "endedBy": None,
         "srtp": {"good": True}, "rtp": {"packetsFromApp": 0, "packetsToApp": 0}, "reinvites": []}
    calls.append(c)
    return c
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, body, status=200):
        data = json.dumps(body).encode()
        self.send_response(status); self.send_header("Content-Length", str(len(data))); self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        if self.path == "/health":
            return self.answer({"registrations": registrations, "emergencyViolations": 0, "violations": [],
                                "activeCalls": sum(c["state"] != "ended" for c in calls)})
        if self.path == "/calls": return self.answer({"calls": calls})
        c = next(c for c in calls if c["id"] == self.path.split("/")[2].split("?")[0])
        for _ in range(100):
            if c["answeredAt"]: return self.answer(c)
            time.sleep(0.05)
        self.answer({"error": f"{c['id']} is {c['state']}, not answered"}, 408)
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        with open(log, "a") as f: f.write(f"bench POST {self.path} {json.dumps(body, sort_keys=True)}\n")
        if self.path == "/ring": return self.answer({"id": new("toApp", "0355501234")["id"]})
        if self.path == "/reset": calls.clear()
        if self.path == "/fake/register": registrations[:] = [{"user": "app1", "at": now()}]
        if self.path == "/fake/dial": new("fromApp", body["number"])
        if self.path == "/fake/set": calls[body["call"]].update(body["with"])
        self.answer({})
server = ThreadingHTTPServer(("127.0.0.1", 0), H)
(run / "ready.json").write_text(json.dumps({"controlUrl": f"http://127.0.0.1:{server.server_port}",
    "usersFile": str(run / "users.json"), "traceFile": str(run / "trace.log")}))
server.serve_forever()
'''

BENCH_SH = '''#!/bin/bash
echo "bench.sh $*" >>"$FAKE/calls"
run=$(cd "$(dirname "$0")" && pwd)/run
case "$1" in
  ca-define) echo --dart-define=VP_TEST_CA_B64=Q0E= ;;
  up)
    mkdir -p "$run"; echo trace >"$run/trace.log"
    echo '{"domain": "bench.voiceplatform.test", "users": [{"authUsername": "app1", "password": "%s"}]}' >"$run/users.json"
    python3 "$FAKE/bench.py" "$run" "$FAKE/calls" >/dev/null 2>&1 & echo $! >"$run/pid"
    for _ in $(seq 100); do [ -s "$run/ready.json" ] && exit 0; sleep 0.05; done; exit 1 ;;
  gaps) [ "$2" = --help ] || echo "c-1, no gaps" ;;
  down) kill "$(cat "$run/pid")"; rm -f "$run/ready.json"; exit "$(cat "$FAKE/down" 2>/dev/null || echo 0)" ;;
esac
''' % PASSWORD

XCRUN = '''#!/bin/bash
echo "xcrun $*" >>"$FAKE/calls"
json= source= destination= prev=
for a in "$@"; do
  case "$prev" in --json-output) json=$a ;; --source) source=$a ;; --destination) destination=$a ;; --output-path) destination=$a ;; esac
  prev=$a
done
case "$*" in
  'devicectl list devices'*) echo '{}' >"$json" ;;
  *lockState*) cp "$FAKE/lock.json" "$json" ;;
  *'copy to'*) cp "$source" "$FAKE/phone/${destination##*/}" ;;
  *'copy from'*) cp "$FAKE/phone/${source##*/}" "$destination" ;;
  xcresulttool*) cp -R "$FAKE/attachments" "$destination" ;;
esac
'''

XCODEBUILD = '''#!/bin/bash
echo "xcodebuild $*" >>"$FAKE/calls"
case "$1" in
  -help) echo "  -collect-test-diagnostics on-failure|never" ;;
  build-for-testing)
    [ ! -e "$FAKE/no-build" ] || { echo "error: no profile for the runner"; exit 65; }
    while [ $# -gt 0 ]; do [ "$1" != -derivedDataPath ] || derived=$2; shift; done
    mkdir -p "$derived/Build/Products/Debug-iphoneos/Runner.app"
    touch "$derived/Build/Products/Debug-iphoneos/Runner.app/Info.plist"
    cp "$FAKE/testrun" "$derived/Build/Products/HandsetUITests_iphoneos.xctestrun" ;;
  test-without-building) exec python3 "$FAKE/phone.py" "$@" ;;
esac
'''

# A phone that does what each test wants of it, unless told otherwise.
PHONE = r'''
import json, os, re, sys, time, urllib.request
from pathlib import Path
fake = Path(os.environ["FAKE"])
method = next(a for a in sys.argv if "only-testing" in a).rsplit("/", 1)[1]
url = json.loads(next(fake.parent.rglob("ready.json")).read_text())["controlUrl"]
def ask(path, body=None):
    data = None if body is None else json.dumps(body).encode()
    return json.load(urllib.request.build_opener(urllib.request.ProxyHandler({})).open(url + path, data))
def change(**what): ask("/fake/set", {"call": -1, "with": what})
def result(word): print(f"Test Case '-[HandsetUITests.HandsetCallTests {method}]' {word} (12.345 seconds).", flush=True)
def fail(why): print(f"/x/HandsetCallTests.swift:9: error: -[HandsetUITests.HandsetCallTests {method}] : failed - {why}")
mode = (fake / "mode").read_text().strip() if (fake / "mode").exists() else ""
print("2026-12-22T10:00:00.000Z VPT x")
if mode == "automation": sys.exit("Timed out while enabling automation mode.")
if mode == "hang": time.sleep(600)
if mode == "stop": fail("STOP: a message that isn't one of our app's questions is on the screen"); result("failed"); sys.exit(65)
if mode == "xctest": print(f"/x/Phone.swift:9: error: -[HandsetUITests.HandsetCallTests {method}] : Failed to tap Button: not hittable")
if mode in ("test", "call"):
    ask("/fake/register", {})
    while not ask("/calls")["calls"]: time.sleep(0.05)
    change(answeredAt="2026-12-22T10:00:00.000Z", endedAt="2026-12-22T10:00:04.000Z", endedBy="app", state="ended",
           finalStatus=200, rtp={"packetsFromApp": 200, "packetsToApp": 200})
    time.sleep(0.2)
    fail("TEST: \"iOS end\" can't be tapped in the app" if mode == "test" else "CALL: the call didn't last")
    result("failed"); sys.exit(65)
if mode == "leak": print((fake / "phone/bench-user.json").read_text())
ask("/fake/register", {})
up = {"answeredAt": "2026-12-22T10:00:00.000Z", "endedAt": "2026-12-22T10:01:10.000Z", "endedBy": "app", "state": "ended",
      "finalStatus": 200, "rtp": {"packetsFromApp": 3500, "packetsToApp": 3490}}
if method in ("testEcho", "testBackground"):
    ask("/fake/dial", {"number": "720"})
else:
    for _ in range(400):
        if ask("/calls")["calls"]: break
        time.sleep(0.05)
    else: sys.exit("never rang")
if method == "testDecline": up = {"state": "ended", "endedBy": "app", "finalStatus": 486}
if method == "testCancelled": up = {"state": "ended", "endedBy": "bench", "finalStatus": 487}
if mode == "open": up = {"answeredAt": up["answeredAt"], "state": "answered"}
change(**up)
time.sleep(0.2)
result("passed")
'''


class Script(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="handset_ui_test."))
        self.addCleanup(shutil.rmtree, self.root)
        self.fake = self.root / "fake"
        for folder in ("fake/bin", "fake/phone", "fake/attachments", "tool/ios", "tool/sip_bench",
                       "packages/vp_linphone/example"):
            (self.root / folder).mkdir(parents=True)
        for name in ("handset_ui.sh", "handset_ui.py", "call_tests_report.py"):
            shutil.copy(REPO / "tool/ios" / name, self.root / "tool/ios")
        # Not the real pauses.
        helper = self.root / "tool/ios/handset_ui.py"
        helper.write_text(re.sub(r"time\.sleep\([58]\)", "time.sleep(0.1)", helper.read_text()))
        self.put("tool/sip_bench/bench.sh", BENCH_SH)
        self.put("fake/bin/xcrun", XCRUN)
        self.put("fake/bin/xcodebuild", XCODEBUILD)
        for name, body in {"uname": "echo Darwin", "ipconfig": "echo 192.0.2.1", "plutil": "exit 0",
                           "flutter": 'echo "flutter $*" >>"$FAKE/calls"',
                           "dart": """echo "UDID='PHONE' DEVICE_NAME='iPhone 13' DEVICE_OS='26.2'" """}.items():
            self.put(f"fake/bin/{name}", f"#!/bin/bash\n{body}\n")
        self.put("fake/bench.py", FAKE_BENCH)
        self.put("fake/phone.py", PHONE)
        self.lock(False)
        (self.fake / "testrun").write_bytes(plistlib.dumps({
            "__xctestrun_metadata__": {"FormatVersion": 1}, "HandsetUITests": {"TestBundlePath": "x"}}))
        (self.fake / "phone/wifi-address.txt").write_text("192.0.2.2")
        (self.fake / "phone/events.txt").write_text("2026-12-22T10:00:00Z log call-log-7.gz\n")
        (self.fake / "phone/call-log-7.gz").write_bytes(gzip.compress(b"10:00 I audio gap to the network, about 300 ms\n"))
        (self.fake / "attachments/manifest.json").write_text(json.dumps([{"attachments": [
            {"exportedFileName": "A", "suggestedHumanReadableName": "timeline_0_A.txt"},
            {"exportedFileName": "B", "suggestedHumanReadableName": "Screenshot of the whole phone.png"}]}]))
        (self.fake / "attachments/A").write_text(
            "2026-12-22T10:00:01Z PROMPT microphone: “VP call tests” Would Like to Access the Microphone\n")
        (self.fake / "attachments/B").write_text("private")
        self.out = self.root / "out"

    def put(self, path, text):
        (self.root / path).write_text(text)
        (self.root / path).chmod(0o755)

    def lock(self, locked):
        (self.fake / "lock.json").write_text(json.dumps({"result": {"passcodeRequired": locked}}))

    def start(self, *args):
        env = {**os.environ, "PATH": f"{self.fake / 'bin'}:{os.environ['PATH']}", "FAKE": str(self.fake)}
        return subprocess.Popen(["bash", str(self.root / "tool/ios/handset_ui.sh"), "--out", str(self.out), *args],
                                env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

    def run_it(self, *args):
        p = self.start(*args)
        try:
            said, _ = p.communicate(timeout=180)
        except subprocess.TimeoutExpired:
            p.terminate()  # it closes everything it started
            said, _ = p.communicate(timeout=30)
            self.fail(f"it hung: {said}")
        return p.returncode, said

    def called(self, start):
        path = self.fake / "calls"
        return [w for w in path.read_text().splitlines() if w.startswith(start)] if path.exists() else []

    def closed(self):
        self.assertEqual(len(self.called("bench.sh down")), len(self.called("bench.sh up")))
        self.assertFalse((self.root / "tool/sip_bench/run/ready.json").exists())

    def test_all_seven_pass(self):
        code, said = self.run_it()
        self.assertEqual(self.called("bench POST /ring")[6:], [], "timing only when asked for")
        self.assertEqual(code, 1, said)  # "mute" and "two": this phone holds nothing
        for key in ("echo", "answer", "decline", "cancel", "background"):
            self.assertRegex(said, rf"\| {key} \| [^|]+ \| pass \|", said)
        self.assertIn("mute: Call: c-1 was never put on hold", said)
        self.assertEqual(self.called("bench.sh up"), ["bench.sh up --phone 192.0.2.1 --allow 192.0.2.2 --minutes 52"])
        rings = [json.loads(w.split(" ", 3)[3]) for w in self.called("bench POST /ring")]
        self.assertEqual([r["name"][-1] for r in rings], ["A", "A", "A", "A", "A", "B"])
        self.assertEqual(rings[2]["script"], "cancel")
        self.assertEqual(len(self.called("bench POST /reset")), 7)
        self.closed()

    def test_a_fresh_install_and_a_report(self):
        code, said = self.run_it("echo")
        self.assertEqual(code, 0, said)
        self.assertEqual(self.called("xcrun devicectl device uninstall"),
                         [f"xcrun devicectl device uninstall app --device PHONE {BUNDLE}"])
        report = (self.out / "report.md").read_text()
        for words in ("1 of 1 passed", "iOS asked: microphone: “VP call tests”", "c-1, no gaps", "about 300 ms",
                      "iPhone 13, iOS 26.2"):
            self.assertIn(words, report)
        # Nothing that Xcode took by itself, no account and no address.
        for path in self.out.rglob("*"):
            if path.is_file():
                self.assertNotEqual(path.read_bytes(), b"private", path)
                self.assertNotIn(PASSWORD.encode(), path.read_bytes(), path)
        self.assertNotIn("192.0.2", report)
        test = self.called("xcodebuild test-without-building")[0]
        self.assertIn("-only-testing:HandsetUITests/HandsetCallTests/testEcho -collect-test-diagnostics never", test)
        ran = plistlib.loads(next(self.root.rglob("*.xctestrun")).read_bytes())["HandsetUITests"]
        self.assertEqual(ran["SystemAttachmentLifetime"], "keepNever")
        self.closed()

    def test_without_echo_the_app_stays_installed(self):
        code, said = self.run_it("decline")
        self.assertEqual(code, 0, said)
        self.assertEqual(self.called("xcrun devicectl device uninstall"), [])

    def test_a_locked_phone_is_left_alone(self):
        self.lock(True)
        code, said = self.run_it("echo")
        self.assertEqual(code, 1)
        self.assertIn("the iPhone is locked", said)
        self.assertEqual(self.called("bench.sh") + self.called("xcodebuild build") + self.called("flutter"), [])
        self.assertEqual([w for w in self.called("xcrun") if "lockState" not in w and "list devices" not in w], [])

    def test_check_does_nothing(self):
        code, said = self.run_it("--check")
        self.assertEqual(code, 0, said)
        self.assertEqual(self.called("bench.sh") + self.called("flutter"), [])

    def test_the_unexpected_ends_the_run(self):
        for mode, words in (("stop", "isn't one of our app's questions"), ("automation", "Enable UI Automation")):
            (self.fake / "mode").write_text(mode)
            self.out = self.root / mode
            code, said = self.run_it("answer", "decline")
            self.assertEqual(code, 1)
            self.assertIn(words, said)
            self.assertIn("Stopped early: answer", said)
            self.assertRegex(said, r"\| decline \| [^|]+ \| not run")
            self.closed()

    def test_a_call_left_open_is_ended_and_fails(self):
        (self.fake / "mode").write_text("open")
        code, said = self.run_it("answer")
        self.assertEqual(code, 1)
        self.assertIn("the bench had to end a call the phone left open", said)
        self.assertRegex(said, r"\| answer \| [^|]+ \| \*\*CALL FAILED\*\*")
        self.assertEqual(len(self.called("bench POST /reset")), 1)

    def test_a_failed_test_is_told_from_a_failed_call(self):
        for mode, result, words in (("test", "test failed", "Test: so the call lasted 4 s, not 9"),
                                    ("call", "CALL FAILED", "Call: the call lasted 4 s, not 9"),
                                    ("xctest", "test failed", "Test: Failed to tap Button")):
            (self.fake / "mode").write_text(mode)
            self.out = self.root / mode
            code, said = self.run_it("answer")
            self.assertEqual(code, 1, said)
            self.assertRegex(said, rf"\| answer \| [^|]+ \| \*\*{result}\*\*")
            self.assertIn(words, said)
            report = (self.out / "report.md").read_text()
            self.assertIn("At the bench, c-1: up for", report)
            self.assertIn("Apple's own Mute, Hold, Swap and End buttons", report)

    def test_a_password_in_the_results_fails(self):
        (self.fake / "mode").write_text("leak")
        code, said = self.run_it("echo")
        self.assertEqual(code, 1)
        self.assertIn("a password is in", said)
        self.assertNotIn(PASSWORD, said)

    def test_an_emergency_number_at_the_bench_fails(self):
        (self.fake / "down").write_text("3")
        code, said = self.run_it("echo")
        self.assertEqual(code, 1)
        self.assertIn("AN EMERGENCY NUMBER REACHED THE BENCH", said)

    def test_a_failed_build_never_opens_the_bench(self):
        (self.fake / "no-build").touch()
        code, said = self.run_it("echo")
        self.assertEqual(code, 1)
        self.assertIn("no profile for the runner", said)
        self.assertEqual(self.called("bench.sh up") + self.called("xcrun devicectl device install"), [])

    def test_stopped_by_hand_the_bench_still_closes(self):
        (self.fake / "mode").write_text("hang")
        p = self.start("echo")
        limit = time.monotonic() + 60
        while not self.called("xcodebuild test-without-building"):
            self.assertLess(time.monotonic(), limit)
            time.sleep(0.1)
        p.send_signal(signal.SIGTERM)
        p.communicate(timeout=30)
        self.assertEqual(p.returncode, 143)
        self.closed()

    def test_timing_has_more_time(self):
        (self.fake / "mode").write_text("stop")
        code, said = self.run_it("timing")
        self.assertEqual(code, 1)
        self.assertEqual(self.called("bench.sh up"), ["bench.sh up --phone 192.0.2.1 --allow 192.0.2.2 --minutes 22"])
        ran = self.called("xcodebuild test-without-building")
        self.assertEqual(len(ran), 1)
        self.assertIn("/testTiming ", ran[0])
        self.assertIn("-maximum-test-execution-time-allowance 900", ran[0])
        self.closed()

    def test_a_bench_that_is_up_already_is_left_alone(self):
        (self.root / "tool/sip_bench/run").mkdir()
        (self.root / "tool/sip_bench/run/ready.json").touch()
        code, said = self.run_it("echo")
        self.assertEqual(code, 1)
        self.assertIn("already running", said)
        self.assertEqual(self.called("bench.sh"), [])


class Judging(unittest.TestCase):
    def call(self, **with_):
        return {"id": "in-1", "direction": "toApp", "number": "0355501234", "rang": True, "state": "ended",
                "answeredAt": "2026-12-22T10:00:00.000Z", "endedAt": "2026-12-22T10:00:12.000Z", "endedBy": "app",
                "finalStatus": 200, "srtp": {"good": True}, "rtp": {"packetsFromApp": 600, "packetsToApp": 600},
                "reinvites": [], **with_}

    def judge(self, key, *calls, **with_):
        faults, missing = handset_ui.bench_problems(
            key, {"calls": list(calls), "stillUp": [], "emergencies": 0, "violations": [], **with_})
        return faults + missing

    def test_an_answered_call(self):
        self.assertEqual(self.judge("answer", self.call()), [])
        for wrong, words in (({"endedBy": "bench"}, "ended by the bench"), ({"srtp": {"good": False}}, "SRTP"),
                             ({"rtp": {"packetsFromApp": 100, "packetsToApp": 600}}, "100 packets from the phone"),
                             ({"answeredAt": None}, "never answered"), ({"endedAt": "2026-12-22T10:00:03.000Z"}, "lasted 3 s")):
            self.assertIn(words, " ".join(self.judge("answer", self.call(**wrong))))
        self.assertIn("saw 0 call(s)", self.judge("answer")[0])

    def test_no_other_number_and_no_emergency(self):
        out = self.judge("echo", self.call(direction="fromApp", number="000"), emergencies=1)
        self.assertIn("AN EMERGENCY NUMBER REACHED THE BENCH", out)
        self.assertIn("the app called something that isn't on the list", out)

    def test_two_calls_are_both_held(self):
        held = [{"from": "app", "direction": "sendonly", "crypto": True, "status": 200}]
        self.assertEqual(self.judge("two", self.call(reinvites=held), self.call(reinvites=held)), [])
        self.assertIn("never put on hold", self.judge("two", self.call(reinvites=held), self.call())[0])


class Timing(unittest.TestCase):
    """How fast a second call is answered (IOS-70)."""

    USED = [f"2026 Dec 23 01:00:0{i}.000Z ENGINE early close: liblinphone hears that the audio session is closed" for i in range(10)]

    def setUp(self):
        self.out = Path(tempfile.mkdtemp(prefix="handset_timing."))
        self.addCleanup(shutil.rmtree, self.out)

    def ran(self, first, log=USED, back=(), to_app=0.05, level=-40.0):
        folder = self.out / "timing"
        folder.mkdir(exist_ok=True)
        side = lambda seconds, gaps=(): {"firstPacketSeconds": seconds, "gaps": [{"seconds": g} for g in gaps]}
        call = lambda own, gaps=(): {"answeredAt": "x", "audioFromApp": {"rmsDbfs": level},
                                     "sound": {"fromApp": side(own, gaps), "toApp": side(to_app)}}
        calls = [call(0.4, back)] + [call(s) for s in first]
        if len(first) == 10:
            calls.append(call(None))  # cut short; a test that broke off never got there
        (folder / "bench.json").write_text(json.dumps({"calls": calls}))
        # The app's log is copied at the end of each call, longer each time.
        (folder / "call-log-1.gz").write_bytes(gzip.compress("\n".join(log[:4]).encode()))
        (folder / "call-log-2.gz").write_bytes(gzip.compress("\n".join(log).encode()))
        return handset_ui.timing_faults(handset_ui.timing_facts(folder))

    def test_a_good_run_and_its_table(self):
        self.assertEqual(self.ran([0.3, 0.4] * 5), ([], []))
        self.assertIn("| 10 | 0.35 s | 0.40 s | ? | 10 | 0 | 0 | -40.0 dB | none over 0.3 s |",
                      "\n".join(handset_ui.timing_table(self.out, ["timing"])))
        self.assertEqual(handset_ui.timing_table(self.out, ["two"]), [])

    def test_the_limit(self):
        self.assertEqual(self.ran([0.35] * 9 + [0.8]), ([], []))
        faults, _ = self.ran([0.35] * 8 + [0.81, 0.95])
        self.assertEqual(faults, ["the first sound of a second call took over 0.8 s 2 time(s), up to 0.95 s"])

    def test_what_else_is_a_fault(self):
        for what, words in (({"first": [0.3] * 9 + [None]}, "no sound 1 time(s)"), ({"to_app": None}, "no sound 10 time(s)"),
                            ({"level": -90.3}, "a silent microphone (-90.3 dB)")):
            self.assertEqual(self.ran(**{"first": [0.3] * 10, **what}), ([words], []))

    def test_too_few_answers_are_missing_not_wrong(self):
        self.assertEqual(self.ran([0.3] * 8), ([], ["only 8 of 10 answers were measured"]))
        self.assertEqual(handset_ui.timing_faults(None), ([], ["no answer was measured"]))

    def test_the_limit_fails_the_test(self):
        for seconds, result in ((0.35, "pass"), (0.9, "CALL FAILED")):
            self.ran([seconds] * 10)
            folder = self.out / "timing"
            (folder / "xcodebuild.log").write_text("Test Case '-[HandsetUITests.HandsetCallTests testTiming]' passed (300.0 seconds).\n")
            kept, handset_ui.bench_problems, words, handset_ui.in_words = (
                handset_ui.bench_problems, lambda key, bench: ([], []), handset_ui.in_words, lambda call: "a call")
            try:
                got, _, problems, _ = handset_ui.one(folder, "timing")
            finally:
                handset_ui.bench_problems, handset_ui.in_words = kept, words
            self.assertEqual(got, result, problems)

    def test_what_had_to_be_put_right_is_counted(self):
        self.ran([0.3] * 10, log=self.USED + ["x ERROR early close: iOS didn't close the audio session", "y ERROR early close: no sound has gone out",
                                              "z WARNING AudioUnit was marked as zombified. Recreating it."], back=[0.7])
        row = handset_ui.timing_facts(self.out / "timing")
        self.assertEqual((row["early"], row["rescues"], row["twice"], row["gap"]), (10, 2, 1, 0.7))

    def test_from_the_tap_by_the_apps_own_clock(self):
        at = lambda s, what: f"2026 Dec 23 23:59:{s:06.3f}Z ENGINE {what}"
        log = [
            at(1, "call c1 answered on iOS's screen"), at(1.4, "first audio packet sent, 380 ms after the stream"),
            at(9, "call c1 pausing"), at(9.01, "call c2 answered on iOS's screen"), at(9.6, "call c2 connected"),
            at(9.6, "call c2 streamsRunning"), at(10.21, "first audio packet sent, 600 ms after the stream"),
            at(15, "call c1 resuming"), at(15.1, "call c1 streamsRunning"), at(15.3, "first audio packet sent, 20 ms after"),
            # Over before its first packet.
            at(20, "call c1 pausing"), at(20.1, "call c3 answered on iOS's screen"), at(20.3, "call c3 end"),
            at(22, "call c1 resuming"), at(22.3, "first audio packet sent, 20 ms after the stream"),
            at(30, "call c1 pausing"), at(59.9, "call c4 answered on iOS's screen"),
            "2026 Dec 24 00:00:00.300Z ENGINE first audio packet sent, 200 ms after the stream"]
        self.assertEqual([round(s, 2) for s in handset_ui.taps_to_sound(log)], [1.2, 0.4])

    def test_the_bench_rings_when_the_first_call_is_back(self):
        asked, direction = [], iter(["sendonly", "sendrecv"] + ["sendrecv"] * 20)

        def bench(method, path, body=None, timeout=30):
            asked.append((method, path, body))
            return {"id": f"in-{sum(m == 'POST' for m, _, _ in asked)}", "mediaDirection": next(direction) if path == "/calls/in-1" else None}
        sleep, handset_ui.time.sleep = handset_ui.time.sleep, lambda s: None
        self.addCleanup(setattr, handset_ui.time, "sleep", sleep)
        handset_ui.conduct_timing(bench, handset_ui.RINGS["timing"], lambda s: None, False)
        rings = [b for m, _, b in asked if m == "POST"]
        self.assertEqual([r["name"][-1] for r in rings], ["A"] + ["B"] * 11)
        self.assertEqual((rings[0]["after"], rings[-1]["script"], rings[-1]["after"]), (600, "hangup", 0.2))
        self.assertEqual([p for _, p, _ in asked[2:5]], ["/calls/in-1", "/calls/in-1", "/ring"])

    def test_the_benchs_half(self):
        judge = Judging()
        held = [{"from": "app", "direction": "sendonly"}]
        calls = [judge.call(id=f"in-{i}", reinvites=held) for i in range(11)]
        cut = judge.call(id="in-12", endedBy="bench", srtp={"good": False})
        self.assertEqual(judge.judge("timing", *calls, cut), [])
        self.assertIn("saw 11 call(s), not the 12", " ".join(judge.judge("timing", *calls)))
        calls[3]["srtp"] = {"good": False}
        self.assertIn("in-3 had no good SRTP", judge.judge("timing", *calls, cut))


class SameWords(unittest.TestCase):
    """What the Swift tests and the Mac's half must agree on."""

    def test_names_numbers_and_methods(self):
        safety = (UI_TESTS / "Safety.swift").read_text()
        for name in handset_ui.NAMES:
            self.assertIn(f'"{name}"', safety)
        listed = re.search(r"static let numbers: Set<String> = \[([^]]*)\]", safety)[1]
        self.assertEqual(set(re.findall(r'"(\d+)"', listed)), handset_ui.NUMBERS)
        swift = (UI_TESTS / "HandsetCallTests.swift").read_text()
        self.assertEqual(re.findall(r"func (test[A-Z]\w+)\(\)", swift), [m for m, _ in handset_ui.EVERY.values()])
        self.assertIn(f"timedAnswers = {handset_ui.ANSWERS}\n", swift)

    def test_the_apps_words_about_the_timing(self):
        rules = REPO / "packages/vp_linphone/ios/vp_linphone/Sources"
        swift = "".join(p.read_text() for folder in ("VpCore", "vp_linphone") for p in (rules / folder).glob("*.swift"))
        for words in ("early close: liblinphone hears that the", "early close: iOS didn't close", "early close: iOS opened the audio session late",
                      "early close: no sound has gone out", "answered on iOS's screen", "first audio packet \\(sides[i].first)"):
            self.assertIn(words, swift)


if __name__ == "__main__":
    unittest.main()
