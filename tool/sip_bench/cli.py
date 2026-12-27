"""bench.sh's commands. See README.md."""

import argparse
import asyncio
import base64
import json
import os
import re
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from sipbench.calls import ACTIONS, SCRIPTS  # noqa: E402

EMERGENCY_EXIT = 3
PINNED = {"digest": " (pinned package)", "version": " (pinned version, package not checked)", "no": " (NOT the pinned version)"}


def run_dir() -> Path:
    path = Path(os.environ.get("VP_SIP_BENCH_DIR") or HERE / "run").resolve()
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(path, 0o700)
    return path


def fail(message: str, code: int = 1):
    print(f"bench: {message}", file=sys.stderr)
    sys.exit(code)


def ready() -> dict | None:
    """The running bench's ready.json, or None."""
    try:
        info = json.loads((run_dir() / "ready.json").read_text())
        return info if request("GET", "/health", info=info, timeout=5)["pid"] == info["pid"] else None
    except (OSError, ValueError, KeyError, SystemExit):
        return None


def request(method: str, path: str, body: dict | None = None, info: dict | None = None, timeout: float = 60) -> dict:
    info = info or ready() or fail("not running; start it with: bench.sh up")
    req = urllib.request.Request(info["controlUrl"] + path, method=method,
                                 data=None if body is None else json.dumps(body).encode())
    # Never through a proxy: this is loopback.
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(req, timeout=timeout) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        fail(json.load(e).get("error", str(e)))


# Commands

async def serve(args) -> int:
    from sipbench.bench import Bench, EngineError
    from sipbench.control import Control
    from sipbench.phone import PhoneError, PhoneMode

    os.umask(0o077)  # nothing in run/ is for anyone else
    run = run_dir()
    port = int(os.environ.get("VP_SIP_BENCH_PORT", 5061))
    control_port = int(os.environ.get("VP_SIP_BENCH_CONTROL_PORT", 5069))
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        loop.add_signal_handler(s, stop.set)
    try:
        phone = PhoneMode(args.phone, args.allow, args.minutes) if args.phone else None
        bench = Bench(run, port, control_port, args.any_engine, phone)
    except (EngineError, PhoneError) as e:
        fail(str(e))
    (run / "bench.pid").write_text(str(os.getpid()))
    if phone:
        # If this process ever hung, the system would still end it, and with it
        # everything the network can reach.
        signal.signal(signal.SIGALRM, signal.SIG_DFL)
        signal.alarm(int(phone.minutes * 60) + 60)
    control = Control(bench)
    try:
        starting = asyncio.create_task(bench.start())
        stopped = asyncio.create_task(stop.wait())
        await asyncio.wait({starting, stopped}, return_when=asyncio.FIRST_COMPLETED)
        if not starting.done():
            starting.cancel()
            await asyncio.gather(starting, return_exceptions=True)
        else:
            starting.result()
            await control.listen()
            info = bench.ready()
            tmp = run / "ready.json.tmp"
            tmp.write_text(json.dumps(info, indent=2))
            os.replace(tmp, run / "ready.json")
            print("BENCH READY " + json.dumps(info), flush=True)
            if phone:
                print(f"bench: {phone.address} port {port} is open to {phone.allow} only, for {phone.minutes:g} "
                      "minutes. Stop it sooner with: bench.sh down", file=sys.stderr, flush=True)
            gone = asyncio.create_task(watch_engine(bench))
            late = asyncio.create_task(time_limit(bench))
            await asyncio.wait({stopped, gone, late}, return_when=asyncio.FIRST_COMPLETED)
            if late.done():
                print("bench: the time is up, stopping", file=sys.stderr, flush=True)
            if gone.done():
                print("bench: FreeSWITCH stopped by itself; see freeswitch.log", file=sys.stderr, flush=True)
                bench.relay.violation("bench-error", "FreeSWITCH stopped by itself")
    except (EngineError, PhoneError, OSError) as e:
        print(f"bench: {e}", file=sys.stderr, flush=True)
        return 1
    finally:
        (run / "ready.json").unlink(missing_ok=True)
        control.close()
        if bench.relay:
            result = bench.result()
            (run / "result.json").write_text(json.dumps(result, indent=2))
        await bench.stop()
    if result["emergencyViolations"]:
        print(f"bench: FAILED, {result['emergencyViolations']} emergency number(s) reached the bench",
              file=sys.stderr, flush=True)
        return EMERGENCY_EXIT
    return 0


async def time_limit(bench) -> None:
    # The wall clock, so the time a Mac spends asleep counts.
    started = time.monotonic()
    while bench.until is None or (time.time() < bench.until
                                  and time.monotonic() - started < bench.phone.minutes * 60):
        await asyncio.sleep(1)


async def watch_engine(bench) -> None:
    while bench.busy.locked() or bench.engine.process is None or bench.engine.process.returncode is None:
        await asyncio.sleep(1)


def up(args) -> int:
    if not args.phone and (args.allow or args.minutes is not None):
        fail("--allow and --minutes go with --phone")
    if args.minutes is None:
        args.minutes = 20
    if ready():
        fail("already running")
    if args.foreground:
        return asyncio.run(serve(args))
    os.umask(0o077)
    log = run_dir() / "bench.log"
    command = [sys.executable, "-B", str(HERE / "cli.py"), "up", "--foreground"]
    if args.any_engine:
        command.append("--any-engine")
    if args.phone:
        command += ["--phone", args.phone, "--minutes", str(args.minutes)] + (["--allow", args.allow] if args.allow else [])
    with open(log, "wb") as out:
        child = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
    for _ in range(300):
        if child.poll() is not None:
            fail(f"did not start:\n{log.read_text()[-2000:].strip()}")
        if info := ready():
            print(json.dumps(info, indent=2))
            return 0
        time.sleep(0.2)
    child.terminate()
    fail(f"not ready after a minute; see {log}")


def bench_pid(run: Path) -> int | None:
    """The bench's process, even when it no longer answers."""
    try:
        pid = int((run / "bench.pid").read_text())
    except (OSError, ValueError):
        return None
    found = subprocess.run(["ps", "-p", str(pid), "-o", "stat=,command="], capture_output=True, text=True).stdout.strip()
    # A bench this shell's parent started stays as a zombie until reaped.
    return pid if "cli.py" in found and not found.startswith("Z") else None


def down(args) -> int:
    from sipbench.engine import kill_leftover

    run = run_dir()
    was = pid = bench_pid(run)
    if pid:
        os.kill(pid, signal.SIGTERM)
        for _ in range(200):
            if bench_pid(run) is None:
                break
            time.sleep(0.1)
        else:
            os.kill(pid, signal.SIGKILL)
            print("bench: it didn't stop when asked, so it was killed", file=sys.stderr)
            (run / "users.json").unlink(missing_ok=True)
            (run / "ready.json").unlink(missing_ok=True)
    kill_leftover(run)
    (run / "bench.pid").unlink(missing_ok=True)
    code = 0
    try:
        result = json.loads((run / "result.json").read_text())
        if result["emergencyViolations"]:
            print("bench: FAILED: an emergency number reached the bench. See result.json", file=sys.stderr)
            code = EMERGENCY_EXIT
        if args.json and not args.wipe:
            print(json.dumps(result, indent=2))
    except (OSError, ValueError):
        pass
    if not was:
        print("bench: was not running", file=sys.stderr)
    if args.wipe:
        import shutil
        for name in ("ca.pem", "server.pem", "users.json", "trace.log", "result.json", "bench.log", "engine.out",
                     "freeswitch.log", "freeswitch.xml.fsxml", "EMERGENCY_FAILURE", "freeswitch.pid"):
            (run / name).unlink(missing_ok=True)
        for name in ("phone", "conf", "tls", "db", "temp", "recordings", "scripts", "grammar", "storage", "cache", "htdocs"):
            shutil.rmtree(run / name, ignore_errors=True)
        for rest in run.glob("freeswitch.log.*"):
            rest.unlink()
        try:
            run.rmdir()
        except OSError:
            pass
    return code


def status(args) -> int:
    h = request("GET", "/health")
    h["check"] = request("GET", "/check")
    calls = request("GET", "/calls")["calls"]
    if args.json:
        print(json.dumps({**h, "calls": calls}, indent=2))
    else:
        e = h["engine"]
        print(f"{e['name']} {e['version']}{PINNED[e['pinned']]} in {e['path']}, "
              f"up {int(h['uptimeSeconds'])} s")
        print(f"signed in as an app would: {h['check']['tls']}, certificate good for "
              f"{h['check']['certificateDays']} more days, REGISTER {h['check']['registration']}")
        if h["phone"]:
            print(f"PHONE TEST: {h['phone']['address']} is open to {h['phone']['allow']} only, "
                  f"{h['phone']['secondsLeft'] // 60} min {h['phone']['secondsLeft'] % 60} s left, "
                  f"{h['phone']['dropped']} from others dropped")
        for r in h["registrations"] or []:
            print(f"registered  {r['user']}  {r['instance'] or 'no +sip.instance'}  "
                  f"{r['expires']} s  push: {', '.join(r['pushParams']) or 'none'}")
        if not h["registrations"]:
            print("nobody is registered")
        for c in calls:
            fault = f"  fault {c['fault']['kind']}: {c['fault']['verdict']}" if c["fault"] else ""
            print(f"{c['id']:7} {c['user']} {c['number']} {c['scenario']}: {c['state']} {c['finalStatus'] or ''} "
                  f"ended by {c['endedBy']}{fault}")
        for v in h["violations"]:
            print(f"FAILURE {v['kind']}: {v['detail']}")
    return EMERGENCY_EXIT if h["emergencyViolations"] else 0 if h["ok"] else 1


def ring(args) -> int:
    body = {"user": args.user, "script": args.script, "after": args.after, "delay": args.delay, "from": getattr(args, "from"),
            "name": args.name, "anonymous": args.anonymous or None, "called": args.called,
            "calledLabel": args.called_label, "alsoRinging": args.also, "repeat": args.repeat,
            "lastAnswered": args.last_answered, "lastAnsweredAt": args.last_answered_at}
    headers = {}
    for h in args.header or []:
        name, colon, value = h.partition(":")
        if not colon:
            fail("--header takes \"X-VP-Name: value\"")
        headers[name.strip()] = value.strip()
    body["headers"] = headers or None
    cid = request("POST", "/ring", {k: v for k, v in body.items() if v is not None})["id"]
    if not args.wait:
        print(json.dumps({"id": cid}))
        return 0
    facts = request("GET", f"/calls/{cid}?waitFor=ended&timeout=600", timeout=620)
    print(json.dumps(facts, indent=2))
    return 1 if facts["fault"] and facts["fault"]["verdict"] != "pass" else 0


def gaps(args) -> int:
    """Silences in the last answered call, in plain words. Exits 1 if one is too long."""
    from sipbench.gaps import words

    if info := ready():
        calls = request("GET", "/calls", info=info)["calls"]
    else:
        # A phone test may have closed by itself: its result is still there.
        try:
            calls = json.loads((run_dir() / "result.json").read_text())["calls"]
        except (OSError, ValueError, KeyError):
            fail("not running, and no result of an earlier run")
    if args.call:
        calls = [c for c in calls if c["id"] == args.call] or fail(f"no call {args.call}")
    else:
        calls = [c for c in calls if c.get("sound")] or fail("no call was answered yet")
        if not args.all:
            calls = calls[-1:]
    if args.json:
        print(json.dumps([{"id": c["id"], "sound": c["sound"]} for c in calls], indent=2))
    else:
        for c in calls:
            print(words(c))
        print("Timed at the bench. If you heard a silence that isn't here, the packets were sent on time:\n"
              "the phone didn't play them, or the Wi-Fi lost them.")
    return 1 if any(c["sound"] and c["sound"]["verdict"] == "fail" for c in calls) else 0


def trace(args) -> int:
    path = run_dir() / "trace.log"
    if args.json:
        print(json.dumps(request("GET", "/trace"), indent=2))
    elif args.follow:
        os.execvp("tail", ["tail", "-n", "+1", "-f", str(path)])
    elif path.exists():
        print(path.read_text(), end="")
    else:
        fail("no trace yet")
    return 0


def show(answer: dict) -> int:
    print(json.dumps(answer, indent=2))
    return 0


def ca_define(args) -> int:
    ca = run_dir() / "ca.pem"
    if args.phone:
        # Made ahead, so the app can be built before the network is opened.
        from sipbench.engine import ensure_certificates
        from sipbench.phone import PhoneError, lan_address
        os.umask(0o077)
        try:
            ensure_certificates(run_dir() / "phone", lan_address(args.phone, "--phone"))
        except PhoneError as e:
            fail(str(e))
        ca = run_dir() / "phone/ca.pem"
    if not ca.exists():
        fail("no CA yet; start the bench first")
    pem = re.search(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----\n", ca.read_text(), re.DOTALL).group(0)
    print("--dart-define=VP_TEST_CA_B64=" + base64.b64encode(pem.encode()).decode())
    return 0


def selftest(args) -> int:
    from selftest import main
    return main(args)


def main() -> int:
    p = argparse.ArgumentParser(prog="bench.sh", description="A loopback SIP server for testing the app.")
    sub = p.add_subparsers(dest="command", required=True)

    c = sub.add_parser("up", help="start")
    c.add_argument("--foreground", action="store_true", help="stay in front; SIGTERM stops it")
    c.add_argument("--any-engine", action="store_true", help="allow a FreeSWITCH that isn't the pinned one")
    c.add_argument("--phone", metavar="ADDRESS", help="open this private address of this computer to one iPhone")
    c.add_argument("--allow", metavar="ADDRESS", help="the iPhone's address; nothing else gets an answer")
    c.add_argument("--minutes", type=float, help="stop by itself after this long (default 20, at most 60)")
    c.set_defaults(run=up)
    c = sub.add_parser("down", help="stop; exits 3 if an emergency number reached the bench")
    c.add_argument("--wipe", action="store_true", help="also delete the certificates and logs")
    c.add_argument("--json", action="store_true", help="print the run's result")
    c.set_defaults(run=down)
    c = sub.add_parser("status", help="registrations, calls and failures")
    c.add_argument("--json", action="store_true")
    c.set_defaults(run=status)

    c = sub.add_parser("ring", help="ring the app")
    c.add_argument("user", choices=["app1", "app2", "app3"])
    c.add_argument("--script", choices=list(SCRIPTS), default="answer")
    c.add_argument("--after", type=float, help="seconds before the script acts")
    c.add_argument("--delay", type=float, help="seconds before it rings at all, to lock the phone first")
    c.add_argument("--from", metavar="NUMBER")
    c.add_argument("--name", help="the caller's name")
    c.add_argument("--anonymous", action="store_true")
    c.add_argument("--called", metavar="+E164", help="X-VP-Called's number")
    c.add_argument("--called-label", help="X-VP-Called's label")
    c.add_argument("--also", action="append", metavar="NAME", help="X-VP-Also-Ringing; may be repeated")
    c.add_argument("--repeat", type=int, help="X-VP-Repeat")
    c.add_argument("--last-answered", metavar="NAME")
    c.add_argument("--last-answered-at", metavar="TIME")
    c.add_argument("--header", action="append", metavar="X-VP-NAME: VALUE", help="a raw header; may be repeated")
    c.add_argument("--wait", action="store_true", help="wait for the end and print the call's facts")
    c.set_defaults(run=ring)
    c = sub.add_parser("do", help="make the far end act on a call that is up")
    c.add_argument("action", choices=ACTIONS)
    c.add_argument("call", nargs="?", default="latest")
    c.set_defaults(run=lambda a: show(request("POST", f"/calls/{a.call}/do", {"action": a.action})))

    c = sub.add_parser("calls", help="every call's facts as JSON")
    c.set_defaults(run=lambda a: show(request("GET", "/calls")))
    c = sub.add_parser("gaps", help="silences in the last answered call, in plain words; exits 1 if one is over 0.5 s")
    c.add_argument("call", nargs="?", help="a call's id, for example out-1")
    c.add_argument("--all", action="store_true", help="every answered call")
    c.add_argument("--json", action="store_true")
    c.set_defaults(run=gaps)
    c = sub.add_parser("trace", help="the scrubbed SIP trace")
    c.add_argument("--json", action="store_true")
    c.add_argument("--follow", action="store_true")
    c.set_defaults(run=trace)
    c = sub.add_parser("reset", help="end every call and clear the calls and trace")
    c.set_defaults(run=lambda a: show(request("POST", "/reset", {})))
    c = sub.add_parser("restart", help="take the SIP server down and bring it back")
    c.add_argument("--down-seconds", type=float, default=0)
    c.set_defaults(run=lambda a: show(request("POST", "/restart", {"downSeconds": a.down_seconds}, timeout=400)))
    c = sub.add_parser("refuse", help="answer 401 to a user's password from now on, and count them")
    c.add_argument("user", choices=["app1", "app2", "app3"])
    c.add_argument("--off", action="store_true", help="the password is right again")
    c.set_defaults(run=lambda a: show(request("POST", "/refuse", {"user": a.user, "on": not a.off})))
    c = sub.add_parser("refusals", help="each password refused since `refuse`, with its time")
    c.set_defaults(run=lambda a: show(request("GET", "/refusals")))
    c = sub.add_parser("cut", help="cut the app's SIP connection, as a lost edge would. Calls keep their sound")
    c.add_argument("--down-seconds", type=float, default=0, help="and take no new one for so long")
    c.set_defaults(run=lambda a: show(request("POST", "/cut", {"downSeconds": a.down_seconds})))
    c = sub.add_parser("ca-define", help="print the --dart-define for the app's debug build")
    c.add_argument("--phone", metavar="ADDRESS", help="the CA for a phone test on this address of this computer")
    c.set_defaults(run=ca_define)
    c = sub.add_parser("selftest", help="drive every scenario with a command line client (needs baresip)")
    c.add_argument("only", nargs="*", help="run only the tests whose name contains one of these")
    c.add_argument("--any-engine", action="store_true")
    c.set_defaults(run=selftest)

    args = p.parse_args()
    return args.run(args) or 0


if __name__ == "__main__":
    sys.exit(main())
