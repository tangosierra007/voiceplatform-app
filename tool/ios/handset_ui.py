#!/usr/bin/env python3
"""The Mac's half of the iPhone UI tests. tool/ios/handset_ui.sh calls it; see there.

  tests [name or number]...        print "name method" for each test asked for
  locked <lock.json>               print locked, unlocked or unknown
  value <ready.json> <key>
  quiet <products folder>          no screenshots by Xcode; print the .xctestrun's path
  now                              print the time, as the bench writes it
  conduct <test> <ready.json> <since> [--voice]   ring once the app has registered
  collect <test> <ready.json> <folder>    the bench's facts, then end what is still up
  attachments <exported> <folder>  keep the test's own times and picture
  call-logs <events.txt>           print the names of the app's call logs
  report <folder> <about> <test>...  write report.md; exit 1 unless every test passed

Python 3.9, which comes with Xcode's command line tools, is enough.
"""
import gzip
import json
import plistlib
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from call_tests_report import native  # noqa: E402

# Test: its method in HandsetCallTests.swift, and what it is, for the report.
TESTS = {
    "echo": ("testEcho", "First questions from iOS, then the echo for 40 s with two speaker switches"),
    "answer": ("testAnswer", "Answered on Apple's screen, ended through iOS"),
    "decline": ("testDecline", "Declined on Apple's screen"),
    "cancel": ("testCancelled", "The caller gives up first"),
    "mute": ("testMuteAndHold", "Mute and hold, through iOS and in the app"),
    "two": ("testTwoCalls", "Two calls: hold and answer, swap, end"),
    "background": ("testBackground", "60 s in the background"),
}

# How fast a second call is answered (IOS-70). Only when asked for.
EVERY = {**TESTS, "timing": ("testTiming", "A second call answered ten times, and how fast")}
ANSWERS = 10  # HandsetCallTests.swift has the same
FIRST_SOUND = 0.8  # seconds, for a second call (IOS-58, IOS-70)
NO_VOICE = -85     # dBFS. Packets with nothing at all in them measure -90

# The only number the app may have called: the same list as Safety.swift's.
NUMBERS = {"720"}
# As Safety.swift knows them. `after` ends the call even if the phone never does.
NAMES = ("VP Bench A", "VP Bench B")
RINGS = {
    "answer": [{"after": 60}],
    "decline": [{"after": 60}],
    "cancel": [{"script": "cancel", "after": 8}],
    "mute": [{"after": 300}],
    "two": [{"after": 180}, {"after": 120}],
    # The last caller hangs up while the phone is still changing over.
    "timing": [{"after": 600}] + [{"after": 60}] * ANSWERS + [{"script": "hangup", "after": 0.2}],
}
# These use the same way back as Apple's buttons, not the buttons themselves.
THROUGH_IOS = ("answer", "mute", "two", "timing")
PACKETS = 50  # a second, for every codec the app offers


class Bench:
    """The bench's control API (tool/sip_bench/README.md)."""

    def __init__(self, ready):
        self.url = json.loads(Path(ready).read_text())["controlUrl"]
        # Never through a proxy: this is loopback.
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def __call__(self, method, path, body=None, timeout=30):
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(self.url + path, method=method, data=data)
        try:
            with self.opener.open(request, timeout=timeout) as answer:
                return json.load(answer)
        except urllib.error.HTTPError as e:
            raise RuntimeError(json.load(e).get("error", str(e))) from None

    def until(self, what, seconds, look):
        limit = time.monotonic() + seconds
        while time.monotonic() < limit:
            if look(self("GET", "/health")):
                return
            time.sleep(0.5)
        raise RuntimeError(f"waited {seconds} s for {what}")


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


def tests(names):
    keys = list(TESTS)
    chosen = []
    for name in names or keys:
        key = keys[int(name) - 1] if name in [str(i + 1) for i in range(len(keys))] else name
        if key not in EVERY:
            sys.exit(f"no test called {name}. There are: {', '.join(keys)}, or 1 to {len(keys)}, and timing")
        chosen.append(key)
    # Always in this order: the questions of a fresh install come in the first.
    for key in [k for k in EVERY if k in chosen]:
        print(key, EVERY[key][0])


def locked(path):
    """`devicectl device info lockState`. Only a clear answer counts."""
    try:
        state = json.loads(Path(path).read_text())["result"].get("passcodeRequired")
    except (OSError, ValueError, KeyError, AttributeError):
        state = None
    print({True: "locked", False: "unlocked"}.get(state, "unknown"))


def quiet(products):
    """Xcode's own screenshots and recordings show the whole screen of somebody's
    phone, so they are off here too, whatever the scheme became."""
    found = sorted(Path(products).glob("*.xctestrun"))
    if len(found) != 1:
        sys.exit(f"expected one .xctestrun file in {products}, found {len(found)}")
    data = plistlib.loads(found[0].read_bytes())
    targets = [t for c in data.get("TestConfigurations", []) for t in c.get("TestTargets", [])]
    targets += [v for v in data.values() if isinstance(v, dict) and "TestBundlePath" in v]
    if not targets:
        sys.exit(f"no test target in {found[0]}")
    for t in targets:
        t["SystemAttachmentLifetime"] = "keepNever"
        t["UserAttachmentLifetime"] = "keepAlways"
        t["PreferredScreenCaptureFormat"] = "screenshots"
    found[0].write_bytes(plistlib.dumps(data))
    print(found[0])


def conduct(key, ready, since, voice):
    bench = Bench(ready)

    def say(what):
        print(now(), what, flush=True)

    # The app registers when the test opens it: that is the sign to go on.
    bench.until("the app to register", 180, lambda h: any(
        r["user"] == "app1" and r["at"] >= since for r in h["registrations"] or []))
    say("the app registered")
    if key not in RINGS:
        if voice:
            bench.until("a call", 120, lambda h: h["activeCalls"])
            speak()
        return
    # Questions from iOS come first, and the test waits a moment for late ones.
    time.sleep(5)
    if key == "timing":
        return conduct_timing(bench, RINGS[key], say, voice)
    for name, ring in zip(NAMES, RINGS[key]):
        call = bench("POST", "/ring", {"user": "app1", "name": name, **ring})["id"]
        say(f"{call} rings: {name}")
        if key in ("decline", "cancel"):
            return
        bench("GET", f"/calls/{call}?waitFor=answered&timeout=60", timeout=70)
        say(f"{call} answered")
        if voice:
            speak()
        time.sleep(8)


def conduct_timing(bench, rings, say, voice):
    first = bench("POST", "/ring", {"user": "app1", "name": NAMES[0], **rings[0]})["id"]
    say(f"{first} rings: {NAMES[0]}")
    bench("GET", f"/calls/{first}?waitFor=answered&timeout=60", timeout=70)
    for ring in rings[1:]:
        # The first has to be live again: only then does the next answer hold it.
        limit = time.monotonic() + 60
        while bench("GET", f"/calls/{first}")["mediaDirection"] != "sendrecv":
            if time.monotonic() > limit:
                raise RuntimeError("the first call didn't come back from hold")
            time.sleep(0.5)
        time.sleep(8)
        call = bench("POST", "/ring", {"user": "app1", "name": NAMES[1], **ring})["id"]
        say(f"{call} rings: {NAMES[1]}")
        bench("GET", f"/calls/{call}?waitFor=answered&timeout=60", timeout=70)
        say(f"{call} answered")
        if voice and "script" not in ring:
            speak()
        bench("GET", f"/calls/{call}?waitFor=ended&timeout=90", timeout=100)


def speak():
    """Something for the phone's microphone. About 10 seconds, out loud."""
    subprocess.run(["say", "-r", "150", "This is a test call. One, two, three, four, five, six, seven, eight, nine, ten. "
                    "The quick brown fox jumps over the lazy dog."], timeout=30, check=False)


def collect(key, ready, folder):
    bench = Bench(ready)
    out = {"calls": [], "stillUp": []}
    try:
        health = bench("GET", "/health")
        out["calls"] = bench("GET", "/calls")["calls"]
        out["stillUp"] = [c["id"] for c in out["calls"] if c["state"] != "ended"]
        out["emergencies"] = health["emergencyViolations"]
        out["violations"] = health["violations"]
    except (OSError, RuntimeError, ValueError, KeyError) as e:
        out["error"] = f"{type(e).__name__}: {e}"
    (Path(folder) / "bench.json").write_text(json.dumps(out, indent=2))
    # Ends every call and clears the list for the next test.
    bench("POST", "/reset", {})


def attachments(exported, folder):
    """Only what HandsetCallTests.swift attached, by name."""
    try:
        manifest = json.loads((Path(exported) / "manifest.json").read_text())
    except (OSError, ValueError):
        return
    for test in manifest if isinstance(manifest, list) else []:
        for a in test.get("attachments", []):
            name, file = a.get("suggestedHumanReadableName", ""), Path(a.get("exportedFileName", "")).name
            for ours, kept in (("timeline", "timeline.txt"), ("our-app", "our-app.png")):
                if name.startswith(ours) and (Path(exported) / file).is_file():
                    shutil.copyfile(Path(exported) / file, Path(folder) / kept)


def call_logs(events):
    for line in Path(events).read_text(errors="replace").splitlines():
        m = re.fullmatch(r"\S+ log (call-log-\d+\.gz)", line)
        if m:
            print(m[1])


# ---- The report

def seconds(call):
    if not call["answeredAt"] or not call["endedAt"]:
        return 0.0
    at = [datetime.strptime(call[k], "%Y-%m-%dT%H:%M:%S.%fZ") for k in ("answeredAt", "endedAt")]
    return (at[1] - at[0]).total_seconds()


def sound_problems(call):
    """Both ways, all the time it was up. Only for a call that was never on hold."""
    out, wanted = [], seconds(call) * PACKETS * 0.9
    for way, count in (("from", call["rtp"]["packetsFromApp"]), ("to", call["rtp"]["packetsToApp"])):
        if count < wanted:
            out.append(f"{call['id']}: {count} packets {way} the phone in {seconds(call):.0f} s, "
                       f"about {seconds(call) * PACKETS:.0f} expected")
    return out


def bench_problems(key, bench):
    """What the bench saw, against what the test should have made: (faults, missing).

    A fault is one whatever the test did. What is missing may only be so because
    the test itself broke off."""
    calls, faults, missing = bench["calls"], [], []
    # Over in 0.2 s, so there may be nothing of its sound to judge.
    cut_short = calls[ANSWERS + 1:] if key == "timing" else []
    if bench["emergencies"]:
        faults.append("AN EMERGENCY NUMBER REACHED THE BENCH")
    faults += [f"the bench reports {v['kind']}" for v in bench["violations"]]
    dialled = {c["number"] for c in calls if c["direction"] == "fromApp"}
    if dialled - NUMBERS:
        faults.append("the app called something that isn't on the list")
    for c in calls:
        if c["answeredAt"]:
            if not c["srtp"]["good"] and c not in cut_short:
                faults.append(f"{c['id']} had no good SRTP")
            if key in ("echo", "answer", "background"):
                faults += sound_problems(c)
    if bench["stillUp"]:
        missing.append("the bench had to end a call the phone left open")
    wanted = len(RINGS.get(key, [1]))
    way = "toApp" if key in RINGS else "fromApp"
    if len(calls) != wanted or any(c["direction"] != way for c in calls):
        return faults, missing + [f"the bench saw {len(calls)} call(s), not the {wanted} of this test"]
    for c in calls:
        if key in ("decline", "cancel"):
            if c["answeredAt"]:
                missing.append("the call was answered")
            if not c["rang"]:
                faults.append("the phone never rang")
            if key == "decline" and (c["endedBy"] != "app" or c["finalStatus"] == 487):
                missing.append(f"the phone didn't decline it (status {c['finalStatus']}, ended by {c['endedBy']})")
            if key == "cancel" and c["finalStatus"] != 487:
                missing.append(f"it wasn't cancelled (status {c['finalStatus']})")
            continue
        if not c["answeredAt"]:
            missing.append(f"{c['id']} was never answered")
            continue
        if c in cut_short:
            continue
        if c["endedBy"] != "app":
            missing.append(f"{c['id']} was ended by the bench, not the phone")
        held = [r for r in c["reinvites"] if r["from"] == "app" and r["direction"] in ("sendonly", "inactive")]
        if (key in ("mute", "two") or key == "timing" and c is calls[0]) and not held:
            missing.append(f"{c['id']} was never put on hold")
    least = {"echo": 38, "answer": 9, "background": 60}.get(key, 0)
    if calls[0]["answeredAt"] and seconds(calls[0]) < least:
        missing.append(f"the call lasted {seconds(calls[0]):.0f} s, not {least}")
    return faults, missing


def in_words(call):
    """One call at the bench, so a failed test still shows how its call was."""
    if not call["answeredAt"]:
        return f"{call['id']}: {'rang, ' if call['rang'] else ''}not answered, status {call['finalStatus']}, ended by {call['endedBy']}"
    return (f"{call['id']}: up for {seconds(call):.0f} s, {'good' if call['srtp']['good'] else 'NO GOOD'} SRTP, "
            f"{call['rtp']['packetsFromApp']} packets from the phone and {call['rtp']['packetsToApp']} to it, "
            f"ended by {call['endedBy']}")


# ---- How fast a second call is answered

def median(numbers):
    numbers = sorted(numbers)
    half = len(numbers) // 2
    return numbers[half] if len(numbers) % 2 else (numbers[half - 1] + numbers[half]) / 2


def app_log(folder):
    """Every line of the app's logs once. Each call's end gives a longer copy."""
    seen = {}
    for path in sorted(folder.glob("call-log-*.gz")):
        try:
            seen.update(dict.fromkeys(gzip.decompress(path.read_bytes()).decode("utf-8", "replace").splitlines()))
        except (OSError, EOFError):
            continue
    return list(seen)


def taps_to_sound(log):
    """Seconds from each answer on iOS's screen while another call was up, to the
    first packet out. By the app's own clock, so good to 0.05 s."""
    out, tapped, held = [], None, False
    for line in log:
        at = re.search(r"\b(\d\d):(\d\d):(\d\d\.\d{3})Z ", line)
        if not at:
            continue
        now_ = int(at[1]) * 3600 + int(at[2]) * 60 + float(at[3])
        if re.search(r"call \S+ pausing$", line):
            held = True
        elif "answered on iOS's screen" in line:
            tapped = now_ if held else None
        elif re.search(r"call \S+ (resuming|end)$", line):
            # Over before its first packet: the next one is another call's.
            tapped, held = None, False
        elif tapped is not None and "first audio packet sent" in line:
            out.append((now_ - tapped) % 86400)
            tapped, held = None, False
    return out


def timing_facts(folder):
    """What the run measured: None when no answer was."""
    try:
        calls = json.loads((folder / "bench.json").read_text())["calls"]
    except (OSError, ValueError, KeyError):
        return None
    answers = [c for c in calls[1:ANSWERS + 1] if c["answeredAt"] and c.get("sound")]
    if not answers:
        return None
    log = app_log(folder)
    count = lambda words: sum(words in w for w in log)
    first = [c["sound"]["fromApp"]["firstPacketSeconds"] for c in answers]
    back = [g["seconds"] for way in ("fromApp", "toApp") for g in (calls[0].get("sound") or {}).get(way, {}).get("gaps", [])
            if not g.get("benchStalled")]
    taps = taps_to_sound(log)
    return {
        "answers": len(answers), "sounds": sorted(s for s in first if s is not None),
        "silent": sum(s is None for s in first) + sum(c["sound"]["toApp"]["firstPacketSeconds"] is None for c in answers),
        "taps": median(taps) if taps else None,
        # EngineEarlyClose.swift: how often it was used, and had to put something right.
        "early": count("early close: liblinphone hears"),
        "rescues": count("early close: iOS didn't close") + count("early close: iOS opened the audio session late")
        + count("early close: no sound has gone out") + count("Stalled AudioUnit"),
        "twice": count("marked as zombified"),
        "gap": max(back, default=0.0),
        "level": min((c["audioFromApp"]["rmsDbfs"] for c in answers if c.get("audioFromApp")), default=None),
    }


def timing_faults(row):
    """What the app did wrong, and what is missing."""
    if row is None:
        return [], ["no answer was measured"]
    faults = []
    if row["silent"]:
        faults.append(f"no sound {row['silent']} time(s)")
    if row["level"] is not None and row["level"] < NO_VOICE:
        faults.append(f"a silent microphone ({row['level']} dB)")
    late = [s for s in row["sounds"] if s > FIRST_SOUND]
    if late:
        faults.append(f"the first sound of a second call took over {FIRST_SOUND} s {len(late)} time(s), up to {late[-1]:.2f} s")
    return faults, [f"only {row['answers']} of {ANSWERS} answers were measured"] if row["answers"] < ANSWERS else []


def timing_table(out, keys):
    row = timing_facts(out / "timing") if "timing" in keys else None
    if row is None:
        return []
    say = lambda s: "?" if s is None else f"{s:.2f} s"
    sounds = row["sounds"]
    return ["", "## The first sound of a second call", "",
            f"| Answers | First sound, middle | Slowest (limit {FIRST_SOUND} s) | From the tap, middle | Told early | Put right | "
            "Unit made twice | Quietest microphone | First call back, longest gap |",
            "|---|---|---|---|---|---|---|---|---|",
            f"| {row['answers']} | {say(median(sounds) if sounds else None)} | {say(sounds[-1] if sounds else None)} | "
            f"{say(row['taps'])} | {row['early']} | {row['rescues']} | {row['twice']} | "
            f"{'?' if row['level'] is None else str(row['level']) + ' dB'} | {say(row['gap']) if row['gap'] else 'none over 0.3 s'} |",
            "", "From the caller's side: the answer (200 OK) to the first packet, at the bench. \"From the tap\" is by the "
            "app's own log. On 23 December 2026 it was 0.35 s, and 0.55 s before IOS-70.", ""]


def lines(path):
    return path.read_text(errors="replace").splitlines() if path.is_file() else []


def app_sound(folder):
    """The engine's own lines about the sound, from its scrubbed call logs."""
    out = []
    for path in sorted(folder.glob("call-log-*.gz")):
        try:
            text = gzip.decompress(path.read_bytes()).decode("utf-8", "replace")
        except (OSError, EOFError):
            out.append(f"{path.name} can't be read")
            continue
        path.with_suffix(".log").write_text(text)  # also for the search for passwords
        out += [w for w in text.splitlines() if re.search(r"audio (gap|session|stream|route)|first (audio|sound)", w)]
    return out[:60]


def one(folder, key):
    """One test: (result, seconds, problems, the bench's calls in words).

    A result is pass, CALL FAILED (the app or the call did something wrong), test
    failed (the test couldn't press or see something; the calls are as they are)
    or stopped (something on the phone nobody planned for)."""
    method, _ = EVERY[key]
    log = folder / "xcodebuild.log"
    text = "\n".join(lines(log))
    row = next((r for r in native(log) if r[0].endswith(" " + method)), None)
    call, test, stopped = [], [], []
    for m in dict.fromkeys(w.strip() for w in re.findall(r"error: -\[\S+ " + method + r"\] : (?:failed - )?(.+)", text)):
        # XCTest's own complaints have no word in front: they are about buttons.
        kind, _, why = m.partition(": ")
        {"CALL": call, "TEST": test, "STOP": stopped}.get(kind, test).append(why if kind in ("CALL", "TEST", "STOP") else m)
    if row is None:
        test.append("Xcode gave no result: see xcodebuild.log")
        if "enabling automation mode" in text:
            test.append('the iPhone hasn\'t allowed UI tests: Settings, Developer, "Enable UI Automation", '
                        "which only its owner can turn on")
    elif row[1] != "PASS" and not call + test + stopped:
        test.append("failed: see xcodebuild.log")
    calls, missing = [], []
    try:
        bench = json.loads((folder / "bench.json").read_text())
        if "error" in bench:
            test.append(f"the bench gave no facts: {bench['error']}")
        else:
            faults, missing = bench_problems(key, bench)
            call += faults
            calls = [in_words(c) for c in bench["calls"]]
            if key == "timing":
                late, few = timing_faults(timing_facts(folder))
                call += late
                missing += few
    except (OSError, ValueError, KeyError) as e:
        test.append(f"no facts from the bench ({type(e).__name__})")
    missing += [w.split(" ", 1)[1] for w in lines(folder / "conduct.log") if " could not ring: " in w]
    # A test that broke off leaves its call unfinished: that is no fault of the call.
    if test or stopped:
        test += [f"so {m}" for m in missing]
    else:
        call += missing
    result = "stopped" if stopped else "CALL FAILED" if call else "test failed" if test else "pass"
    problems = stopped + [f"Call: {w}" for w in call] + [f"Test: {w}" for w in test]
    return result, row[2] if row else 0, problems, calls


def report(out, keys, about):
    out = Path(out)
    results = {k: one(out / k, k) for k in keys if (out / k).is_dir()}
    body, table = [], []
    for key in keys:
        what = EVERY[key][1]
        if key not in results:
            table.append(f"| {key} | {what} | not run | |")
            continue
        result, took, problems, calls = results[key]
        table.append(f"| {key} | {what} | {result if result == 'pass' else f'**{result}**'} | {took:.0f} s |")
        body += ["", f"## {key}: {what}", ""] + [f"- **{p}**" for p in problems] + [f"- At the bench, {c}" for c in calls]
        # Without the attachment (an older Xcode), what the test printed.
        times = lines(out / key / "timeline.txt") or [
            m[1] for m in (re.search(r"VPT (.+)", w) for w in lines(out / key / "xcodebuild.log")) if m]
        prompts = [w for w in times if " PROMPT " in w]
        if key == "echo":
            body += [f"- iOS asked: {w.split(' PROMPT ')[1]}" for w in prompts] or ["- iOS asked nothing"]
        for title, text in (
                ("Sound at the bench", lines(out / key / "gaps.txt")),
                ("Sound in the app's log", app_sound(out / key)),
                ("What the test did (the phone's clock)", times),
                ("What the app noted (the phone's clock)", lines(out / key / "events.txt")),
                ("Rings (the Mac's clock)", lines(out / key / "conduct.log"))):
            if text:
                body += ["", f"{title}:", "", "```"] + text + ["```"]
        if (out / key / "our-app.png").is_file():
            body += ["", f"Picture of our app: {key}/our-app.png"]
    count = {r: sum(x[0] == r for x in results.values()) for r in ("pass", "CALL FAILED", "test failed", "stopped")}
    head = ["# iPhone UI tests", "", f"- {about}", f"- {count['pass']} of {len(keys)} passed", ""]
    if count["CALL FAILED"]:
        head += [f"**CALL FAILED** ({count['CALL FAILED']}): the app or the call did something wrong.", ""]
    if count["test failed"]:
        head += [f"**test failed** ({count['test failed']}): the test couldn't press or see something. "
                 "Its calls are listed as the bench saw them.", ""]
    head += ["| Test | What | Result | Time |", "|---|---|---|---|"] + table + timing_table(out, keys)
    note = ["", "What a pass doesn't prove:", "",
            "- **How it sounds.** Sound here is packets, at the bench and in the app. A person listens once."]
    if any(k in results for k in THROUGH_IOS):
        note += ["- **Apple's own Mute, Hold, Swap and End buttons.** On an unlocked iPhone iOS opens our app, not that "
                 "screen. The tests ask iOS for the same actions instead. The buttons, their layout, and whether "
                 "Apple's Mute lights up when ours is used are for a person (docs/ios/HANDSET_UI_TESTS.md)."]
    (out / "report.md").write_text("\n".join(head + note + body) + "\n")
    print("\n".join(head[2:]))
    for key, (_, _, problems, _) in results.items():
        for p in problems:
            print(f"{key}: {p}")
    return 0 if count["pass"] == len(keys) else 1


def main(args):
    command, rest = args[0], args[1:]
    if command == "tests":
        tests(rest)
    elif command == "locked":
        locked(*rest)
    elif command == "value":
        print(json.loads(Path(rest[0]).read_text())[rest[1]])
    elif command == "quiet":
        quiet(*rest)
    elif command == "conduct":
        try:
            conduct(rest[0], rest[1], rest[2], "--voice" in rest)
        except (OSError, RuntimeError, ValueError) as e:
            print(now(), f"could not ring: {e}", flush=True)
            return 1
    elif command == "now":
        print(now())
    elif command == "collect":
        collect(*rest)
    elif command == "attachments":
        attachments(*rest)
    elif command == "call-logs":
        call_logs(*rest)
    elif command == "report":
        return report(rest[0], rest[2:], rest[1])
    else:
        sys.exit(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:] or ["help"]))
