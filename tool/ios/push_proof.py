#!/usr/bin/env python3
"""The push proof on a real iPhone: does iOS count a cancel push as reported?

    tool/ios/push_proof.py plan --at 14:00            # what the platform sends, and when
    tool/ios/push_proof.py start                      # phone unlocked, on the cable
    tool/ios/push_proof.py run --at 14:00             # phone locked: 25 minutes, nobody touches it
    tool/ios/push_proof.py run --at 14:40 front       # one that needs hands
    tool/ios/push_proof.py collect                    # record, crash logs, report

What each block needs is beside it in BLOCKS below. Build and install first:
tool/ios/release/device.sh --mode push-proof.

It sends no push, signs nobody in, dials nothing and has no key. The pushes come from
the platform's gateway, at the times that `plan` prints. A token shows only as its
last 4 characters. Results: build/push_proof/<time>, never in git.

`start --mode fresh` runs it all with the fallback. Exit code of collect: 0 proven,
1 iOS counted a report as failed, 2 not proven either way.
"""
import argparse
import datetime
import json
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "build/push_proof"
BUNDLE = "au.com.voiceplatform.app"
MODES = ("own", "fresh", "always-fresh")
ALREADY = 2  # callUUIDAlreadyExists

PAIR = ((0, "call"), (2, "cancel"))
# name: (needs hands, times, seconds apart, pushes, app closed by this script first, what to do or know)
BLOCKS = {
    "background": (False, 10, 30, PAIR, False, "locked, the app in the background"),
    "closed": (False, 10, 30, PAIR, True, "locked, the app closed before each pair"),
    "lone": (False, 3, 30, ((0, "cancel of an unknown call"),), True, "locked, the app closed, a cancel alone"),
    "twice": (False, 5, 30, PAIR + ((3, "same cancel again"),), False, "locked, each cancel sent twice"),
    "ringing": (False, 6, 60, ((0, "RING the phone, a real call"), (12, "cancel"), (20, "hang up the real call")),
                False, "locked, the INVITE is here, nobody answers"),
    "canary": (False, 1, 30, ((0, "call"),), False, "no cancel: do pushes still come?"),
    "control": (False, 1, 60, ((0, "call"),), True, "left unreported on purpose: iOS must end the app"),
    "front": (True, 3, 30, PAIR, False, "unlocked, our app open in front"),
    "swiped": (True, 3, 60, PAIR, False, "swipe the app away before each pair, then lock the phone"),
    "restart": (True, 3, 30, PAIR, False, "phone restarted and not unlocked since"),
    "answered": (True, 1, 90, ((0, "RING the phone, a real call"),
                               *((20 + 5 * n, "cancel, the same each time") for n in range(10)),
                               (75, "hang up the real call")),
                 False, "answer by hand within 10 s, and listen: the call must go on"),
    "two": (True, 2, 60, ((0, "call"), (2, "cancel")), False, "talk on another real call all the while"),
}
HANDS_FREE = ("background", "canary", "closed", "canary", "lone", "canary", "twice", "canary", "ringing", "canary",
              "control", "canary")
# Where CallKit refuses the cancel's report while the call only rings: the question.
DECIDE = ("background", "closed", "twice", "ringing")
ENOUGH = 20
MARKS = ("never posted an incoming call", "baadca11", str(0xBAADCA11))


class Stop(Exception):
    pass


def slots(blocks, start):
    """[(block, number, when, pushes)] in order. `start` is a datetime."""
    out, when = [], start
    for block in blocks:
        _, times, apart, pushes, _, _ = BLOCKS[block]
        for n in range(1, times + 1):
            out.append((block, n, when, pushes))
            when += datetime.timedelta(seconds=apart)
    return out


def plan(blocks, start):
    lines = [f"{start:%a %d %b %Y}, this Mac's time ({start:%Z}). Seconds matter: +2 is 2 s after the call's push.",
             "A cancel has the pushId of the call above it. Sandbox APNs, 10 s expiry, as in the contract.", ""]
    last = None
    for block, n, when, pushes in slots(blocks, start):
        if n == 1 or block != last:
            lines.append(f"{block}: {BLOCKS[block][5]}")
        last = block
        steps = "; ".join(f"+{s} {what}" for s, what in pushes) if len(pushes) < 6 else (
            f"+0 {pushes[0][1]}; +{pushes[1][0]} to +{pushes[-2][0]}, every 5 s, {pushes[1][1]}; "
            f"+{pushes[-1][0]} {pushes[-1][1]}")
        lines.append(f"  {when:%H:%M:%S}  {steps}")
    return "\n".join(lines)


# ---- the phone

class Phone:
    def __init__(self, udid):
        self.udid = udid

    @staticmethod
    def pick(name):
        with tempfile.TemporaryDirectory() as folder:
            found = Path(folder) / "devices.json"
            subprocess.run(["xcrun", "devicectl", "list", "devices", "--json-output", str(found)],
                           check=False, capture_output=True)
            tool = [sys.executable, str(ROOT / "tool/ios/release/release_tool.py"), "phone", str(found)]
            got = subprocess.run([*tool, "--device", name], capture_output=True, text=True)
        if got.returncode:
            raise Stop((got.stderr or got.stdout).strip() or "no iPhone")
        return Phone(got.stdout.strip())

    def ctl(self, *args, answer=False):
        """devicectl. Its answer as JSON, or whether it worked."""
        with tempfile.TemporaryDirectory() as folder:
            out = Path(folder) / "out.json"
            command = ["xcrun", "devicectl", "device", *args, "--device", self.udid]
            if answer:
                command += ["--json-output", str(out)]
            try:
                ok = subprocess.run(command, capture_output=True, timeout=60).returncode == 0
            except subprocess.TimeoutExpired:
                ok = False
            if not answer:
                return ok
            try:
                return json.loads(out.read_text())
            except (OSError, ValueError):
                return {}

    def locked(self):
        result = self.ctl("info", "lockState", answer=True).get("result") or {}
        return result.get("passcodeRequired")

    def app_file(self, way, source, destination):
        return self.ctl("copy", way, "--domain-type", "appDataContainer", "--domain-identifier", BUNDLE,
                        "--source", str(source), "--destination", str(destination))

    def set_mode(self, word):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "push_proof_mode.txt"
            file.write_text(word)
            return self.app_file("to", file, "Documents/push_proof_mode.txt")

    def record(self, to):
        to.unlink(missing_ok=True)
        return read_lines(to) if self.app_file("from", "Documents/push_proof.jsonl", to) else []

    def close(self, record):
        """Ends the app as iOS might: closed, gone (it had ended already) or not closed."""
        pid = next((line.get("pid") for line in reversed(record) if line["event"] == "launch"), None)
        # By its number: the bench's test app is called Runner as well.
        running = {p.get("processIdentifier") for p in find(self.ctl("info", "processes", answer=True), "executable")}
        if pid in running:
            return "closed" if self.ctl("process", "terminate", "--pid", str(pid)) else "not closed"
        return "gone" if pid is not None and running else "not closed"

    def crash_logs(self):
        listing = self.ctl("info", "files", "--domain-type", "systemCrashLogs", answer=True)
        names = {s for s in strings(listing) if s.endswith(".ips") and s.rsplit("/", 1)[-1].startswith("Runner")}
        return sorted(names)

    def crash_log(self, name, to):
        return self.ctl("copy", "from", "--domain-type", "systemCrashLogs", "--source", name, "--destination", str(to))


def find(value, key):
    if isinstance(value, dict):
        if key in value:
            yield value
        for v in value.values():
            yield from find(v, key)
    elif isinstance(value, list):
        for v in value:
            yield from find(v, key)


def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, (dict, list)):
        for v in value.values() if isinstance(value, dict) else value:
            yield from strings(v)


def read_lines(path):
    lines = []
    for text in Path(path).read_text().splitlines() if Path(path).exists() else []:
        try:
            lines.append(json.loads(text))
        except ValueError:
            pass  # cut off when the app ended
    return lines


def stamp(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


# ---- the run

class Session:
    def __init__(self, folder, phone, clock=time):
        self.folder, self.phone, self.clock = folder, phone, clock

    def note(self, event, **values):
        line = {"event": event, "at": self.clock.time(), **values}
        with open(self.folder / "mac.jsonl", "a") as f:
            f.write(json.dumps(line) + "\n")

    def start(self, mode):
        if self.phone.locked():
            raise Stop("unlock the iPhone first: only an unlocked one can be told to open an app")
        known = self.phone.crash_logs()
        if not self.phone.set_mode(mode):
            raise Stop("the mode file can't be put on the iPhone: is the push-proof build installed?")
        asked = self.clock.time()
        # No --console and no debugger: with one, iOS doesn't end an app for this.
        if not self.phone.ctl("process", "launch", "--terminate-existing", BUNDLE):
            raise Stop("the app didn't start")
        launch = token = None
        for _ in range(10):
            self.clock.sleep(2)
            lines = self.phone.record(self.folder / "phone.jsonl")
            launch = next((x for x in reversed(lines) if x["event"] == "launch"), None)
            token = next((x["last4"] for x in reversed(lines) if x["event"] == "token" and x["run"] == launch["run"]), None)
            if launch and token and abs(stamp(launch["at"]) - asked) <= 8:
                break
        if not launch:
            raise Stop("no record from the app: is the push-proof build installed?")
        if abs(stamp(launch["at"]) - asked) > 8:
            raise Stop("no new record from the app, or the iPhone's clock isn't this Mac's: "
                       "turn Set Automatically on, on both")
        if launch["debugger"]:
            raise Stop("a debugger is attached, and then iOS doesn't check: quit Xcode's run and start again")
        if not launch["signedIn"]:
            raise Stop("nobody is signed in on the iPhone. This script never signs in: see the doc, section 3")
        if not token:
            raise Stop("iOS gave the app no VoIP token, so no push can come: start again")
        self.note("start", mode=mode, ios=launch["ios"], build=launch["build"], known=known)
        return launch, token

    def until(self, when):
        while self.clock.time() < when:
            self.clock.sleep(min(1, max(0.01, when - self.clock.time())))

    def run(self, blocks, start, say=print):
        hands = any(BLOCKS[b][0] for b in blocks)
        if not hands and self.phone.locked() is False:
            raise Stop("lock the iPhone first, and leave it on the cable")
        timetable = slots(blocks, start)
        if timetable[0][2].timestamp() - self.clock.time() < 20:
            raise Stop("that is less than 20 seconds from now")
        for block, n, when, _ in timetable:
            at = when.timestamp()
            # Closed 10 s before its push, and after the last pair's 7 s check.
            if BLOCKS[block][4]:
                self.until(at - 10)
                if block == "control" and not self.phone.set_mode("unreported"):
                    self.note("trouble", what="the control's mode file wasn't copied")
                closed = self.phone.close(self.phone.record(self.folder / "phone.jsonl"))
                self.note(closed, block=block, n=n)
            self.until(at)
            say(f"{when:%H:%M:%S}  {block} {n}")
            self.note("slot", block=block, n=n, slot=at)
        last = timetable[-1]
        self.until(last[2].timestamp() + BLOCKS[last[0]][2])
        self.note("end")

    def collect(self):
        self.phone.record(self.folder / "phone.jsonl")
        mac = read_lines(self.folder / "mac.jsonl")
        known = next((set(x["known"]) for x in reversed(mac) if x["event"] == "start"), set())
        for name in self.phone.crash_logs():
            if name not in known:
                self.phone.crash_log(name, self.folder / name.rsplit("/", 1)[-1])
        return report(self.folder)


# ---- the report

def crash(path):
    """When and why, and whether it is iOS's check of VoIP pushes. Nothing else of it is shown."""
    text = Path(path).read_text(errors="replace")
    try:
        body = json.loads(text.split("\n", 1)[1])
    except (ValueError, IndexError):
        body = {}
    end = body.get("termination") or {}
    when = str(body.get("captureTime", ""))
    try:  # 2026-12-23 14:03:09.1234 +1100
        moment = datetime.datetime.strptime(when[:19] + when[-6:], "%Y-%m-%d %H:%M:%S %z").timestamp()
    except ValueError:
        moment = Path(path).stat().st_mtime
    why = f"{end.get('namespace', '?')} {end.get('code', '?')} {(body.get('exception') or {}).get('type', '')}".strip()
    return {"at": moment, "why": why, "push": any(m in text.lower() for m in MARKS), "file": Path(path).name}


def analyse(mac, phone, crashes):
    """What happened in each slot, and the verdict. Pure, for the tests."""
    for line in phone:
        line["t"] = stamp(line["at"])
    phone = sorted(phone, key=lambda x: x["t"])
    marks = [x for x in mac if x["event"] == "slot"]
    ends = [min(m["slot"] + BLOCKS[m["block"]][2], e)
            for m, e in zip(marks, [x["slot"] for x in marks[1:]] + [float("inf")])]
    closed = [x["at"] for x in mac if x["event"] == "closed"]
    rows, refused, missing, unreported, ended = [], 0, [], [], []
    control = None

    # Starts of the app that nobody here caused.
    runs, last_seen = {}, None
    for line in phone:
        if line["run"] not in runs:
            runs[line["run"]] = line["t"]
            if last_seen is not None and not any(last_seen - 3 < c < line["t"] + 3 for c in closed):
                ended.append((last_seen, line["t"]))
        last_seen = line["t"]

    def in_the_run(a, b):
        """The app ended while a run went on, not in the hours between two runs, and no hand did it."""
        i = next((i for i, (m, e) in enumerate(zip(marks, ends)) if m["slot"] - 3 <= b < e - 3), None)
        if i is None or marks[i]["block"] in ("swiped", "restart"):
            return False
        return a >= marks[i]["slot"] - 3 or (i > 0 and marks[i]["slot"] - ends[i - 1] < 5)

    # `start` opens the app again itself.
    started = [x["at"] for x in mac if x["event"] == "start"]
    ended = [(a, b) for a, b in ended if in_the_run(a, b) and not any(a - 3 < s < b + 3 for s in started)]

    for m, e in zip(marks, ends):
        here = [x for x in phone if m["slot"] - 3 <= x["t"] < e - 3]
        pushes = BLOCKS[m["block"]][3]
        want = {"incoming_call": sum(w == "call" for _, w in pushes),
                "call_cancelled": sum("cancel" in w for _, w in pushes)}
        came = [x for x in here if x["event"] == "push"]
        got = {kind: sum(x["type"] == kind for x in came) for kind in want}
        short = [f"{want[k] - got[k]} {k}" for k in want if got[k] < want[k]]
        if short:
            missing.append((m["block"], m["n"], ", ".join(short)))
        cancels = {(x["run"], x["push"]) for x in came if x["type"] == "call_cancelled"}
        answers = [x for x in here if x["event"] == "answer" and (x["run"], x.get("push")) in cancels]
        if m["block"] in DECIDE:
            refused += sum(x["code"] == ALREADY for x in answers)
        if m["block"] == "control":
            control = m["slot"], any(x["event"] == "control" for x in here)
        else:
            unreported += [(m["block"], m["n"]) for x in here if x["event"] == "returned" and not x["reported"]]
        rows.append((m["block"], m["n"], got, [x["code"] for x in answers],
                     "/".join(sorted({x.get("app", "?") for x in came})), short))

    # The control's own end: its crash log, and a new start in the canary after it.
    def of_control(t):
        return control is not None and control[1] and control[0] - 3 < t < control[0] + 60
    checks = [c for c in crashes if c["push"]]
    kills = [c for c in checks if not of_control(c["at"])] + [c for c in checks if of_control(c["at"])][1:]
    others = [c for c in crashes if not c["push"]]
    checked = any(of_control(c["at"]) for c in checks)
    strange = [x for x in ended if not of_control(x[0])]
    canaries = [r for r in rows if r[0] == "canary"]
    mode = next((x["mode"] for x in reversed(mac) if x["event"] == "start"), "own")
    decided = [r for r in rows if r[0] in DECIDE]

    reasons = []
    if unreported:
        reasons.append(f"our app returned from {len(unreported)} push(es) without a report: a fault of ours")
    if kills:
        reasons.append(f"iOS ended the app {len(kills)} time(s) for a push it says wasn't reported")
    if reasons:
        verdict = "FAIL"
    else:
        if mode == "own" and refused < ENOUGH:
            reasons.append(f"only {refused} cancels were refused as already there: {ENOUGH} are needed")
        if mode != "own" and sum(len(r[3]) for r in decided) < ENOUGH:
            reasons.append(f"fewer than {ENOUGH} cancels were reported")
        if any(r[5] for r in canaries):
            reasons.append("a canary didn't come: iOS may have stopped our pushes. See the doc, section 6")
        if not canaries:
            reasons.append("no canary was sent, so nothing shows that pushes still come")
        lost = [m for m in missing if m[0] != "canary"]
        if lost:
            reasons.append("pushes that didn't come: " + "; ".join(f"{b} {n}: {w}" for b, n, w in lost))
        if strange:
            reasons.append(f"the app ended {len(strange)} time(s) and we don't know why")
        if others:
            reasons.append(f"{len(others)} crash log(s) with another reason")
        if control is None or not control[1]:
            reasons.append("the control push didn't run")
        elif not checked:
            reasons.append("no crash log for the control push: iOS may not have been checking at all. Its log can "
                           "come late, so collect again in 10 minutes")
        verdict = "NOT PROVEN" if reasons else "PASS"
    return {"verdict": verdict, "reasons": reasons, "rows": rows, "refused": refused, "mode": mode, "strange": strange,
            "control": checked, "crashes": crashes}


def report(folder):
    mac, phone = read_lines(folder / "mac.jsonl"), read_lines(folder / "phone.jsonl")
    found = analyse(mac, phone, [crash(p) for p in sorted(folder.glob("*.ips"))])
    start = next((x for x in reversed(mac) if x["event"] == "start"), {})
    clock = lambda t: f"{datetime.datetime.fromtimestamp(t):%H:%M:%S}"
    lines = [f"# Push proof: {found['verdict']}", "",
             f"Reports: {found['mode']}. {start.get('ios', '?')}, build {start.get('build', '?')}. "
             f"Cancels refused as already there: {found['refused']}. "
             f"iOS ended the app for the control: {'yes' if found['control'] else 'no'}.", ""]
    lines += [f"- {r}" for r in found["reasons"]]
    lines += [f"- The app ended between {clock(a)} and {clock(b)}, not by this script" for a, b in found["strange"]]
    lines += [f"- {c['file']}, {clock(c['at'])}: {c['why']}{', the check of VoIP pushes' if c['push'] else ''}"
              for c in found["crashes"]]
    for x in phone:
        if x["event"] == "crash":
            lines.append(f"- MetricKit: {x['reason'] or 'no reason given'}, signal {x['signal']}")
    lines += ["", "Answer: 2 is callUUIDAlreadyExists, -1 means iOS took the report as a new call.", "",
              "| Block | # | Calls | Cancels | Answers to the cancels | App | Missing |", "|---|---|---|---|---|---|---|"]
    for block, n, got, codes, app, short in found["rows"]:
        lines.append(f"| {block} | {n} | {got['incoming_call']} | {got['call_cancelled']} | "
                     f"{', '.join(map(str, codes)) or 'none'} | {app or 'none'} | {', '.join(short) or 'no'} |")
    text = "\n".join(lines) + "\n"
    (folder / "report.md").write_text(text)
    print(text + f"\n{folder / 'report.md'}")
    return {"PASS": 0, "FAIL": 1}.get(found["verdict"], 2)


# ---- the command line

def clock_time(text):
    now = datetime.datetime.now().astimezone()
    try:
        at = datetime.datetime.strptime(text, "%H:%M")
    except ValueError:
        raise argparse.ArgumentTypeError("a time like 14:00")
    return now.replace(hour=at.hour, minute=at.minute, second=0, microsecond=0)


def current():
    pointer = OUT / "current"
    if not pointer.exists():
        raise Stop("nothing has been started: push_proof.py start")
    return OUT / pointer.read_text().strip()


def main(args=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--iphone", default="", help="which one, when several are connected")
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("plan", "run"):
        c = commands.add_parser(name)
        c.add_argument("--at", type=clock_time, required=True, help="HH:MM, today")
        c.add_argument("blocks", nargs="*", metavar="block", help=", ".join(BLOCKS))
    commands.add_parser("start").add_argument("--mode", choices=MODES, default="own")
    commands.add_parser("collect")
    commands.add_parser("off", help="the app records no more")
    a = parser.parse_args(args)
    try:
        blocks = getattr(a, "blocks", None) or HANDS_FREE
        unknown = [b for b in blocks if b not in BLOCKS]
        if unknown:
            raise Stop(f"no block {unknown[0]}. There are: {', '.join(BLOCKS)}")
        if a.command == "plan":
            print(plan(blocks, a.at))
            return 0
        phone = Phone.pick(a.iphone)
        if a.command == "off":
            if not phone.set_mode("off"):
                raise Stop("the mode file can't be put on the iPhone")
            print("Off from the app's next start.")
            return 0
        if a.command == "start":
            name = f"{datetime.datetime.now():%Y%m%d-%H%M%S}"
            folder = OUT / name
            folder.mkdir(parents=True)
            launch, token = Session(folder, phone).start(a.mode)
            (OUT / "current").write_text(name)
            print(f"Recording on {launch['ios']}, build {launch['build']}, reports: {a.mode}.")
            print(f"VoIP token ends in {token}. "
                  "Check that the platform's ends the same.")
            return 0
        session = Session(current(), phone)
        if a.command == "run":
            session.run(blocks, a.at)
            print("Done. Next: push_proof.py collect")
            return 0
        return session.collect()
    except Stop as e:
        print(f"error: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
