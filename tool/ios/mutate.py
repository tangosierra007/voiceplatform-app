#!/usr/bin/env python3
"""Puts small faults into VpCore one at a time and checks that a test notices.

    tool/ios/mutate.py                    every fault in mutations.py
    tool/ios/mutate.py emergency-         only those whose name starts so
    tool/ios/mutate.py --again survived   those with that result last time
    tool/ios/mutate.py --check            only that each fault still fits the source
    tool/ios/mutate.py --report           print the results so far

The faults go into a copy of the package, never into this checkout, so an
interrupted run leaves nothing to restore. Results are kept in the work folder
(--work) and a fault already tried is skipped; --fresh forgets them. The copy's
tests are taken from the checkout at the start of each run, so after adding a
test, run the survivors again with --again survived.

Builds are kept short. In the copy VpCore is a shared
library, and the tests are built against it once. A fault changes only the inside
of a function or a constant's value, so only its own file is compiled again and the
library linked: about two seconds. A fault that changes a declaration would need
the tests built again: don't add one.

Each fault is judged by the tests of its own area first (AREAS in mutations.py),
and by every other one if those notice nothing, the slow ones last.

A crash or a hang counts as noticed. A fault that doesn't compile is "invalid":
it proves nothing, so fix its text.

Linux only, with a Swift toolchain on the PATH. Every build and test run holds the shared
lock (--lock), which is let go every few minutes for anything else that waits for it.
"""
import argparse
import fcntl
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.dont_write_bytecode = True
from mutations import AREAS, MUTATIONS  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
PLUGIN = Path("packages/vp_linphone")
PACKAGE = PLUGIN / "ios/vp_linphone"
CORE = PACKAGE / "Sources/VpCore"
# The copy's own packages. The library is one of its own, as SwiftPM links a
# target of the same package into the tests.
CORE_PACKAGE = """// swift-tools-version: 5.9
import PackageDescription
let package = Package(
  name: "core",
  products: [.library(name: "VpCore", type: .dynamic, targets: ["VpCore"])],
  targets: [.target(name: "VpCore")])
"""
TEST_PACKAGE = """// swift-tools-version: 5.9
import PackageDescription
let package = Package(
  name: "vp_linphone",
  dependencies: [.package(path: "core")],
  targets: [.testTarget(name: "VpCoreTests", dependencies: [.product(name: "VpCore", package: "core")])])
"""
# Every order of events, and long hostile input: half a minute, the others three seconds.
SLOW = "Model|Fuzz|Speed"
# Seconds. A turn plus the longest build stays under 10 minutes, so that others
# who use the lock don't wait long.
BUILD_LIMIT = 300
TEST_LIMIT = 120
LOCK_TURN = 240
LOCK_PAUSE = 5
LOCK_WAIT = 900


def misfits():
    """Faults whose text isn't in the source exactly once, or that change nothing."""
    problems = []
    names = set()
    for m in MUTATIONS:
        found = (ROOT / CORE / m.file).read_text(encoding="utf-8").count(m.old)
        if found != 1:
            problems.append(f"{m.name}: text found {found} times in {m.file}")
        if m.old == m.new:
            problems.append(f"{m.name}: changes nothing")
        if m.name in names:
            problems.append(f"{m.name}: name used twice")
        if m.name.split("-")[0] not in AREAS:
            problems.append(f"{m.name}: no such area")
        names.add(m.name)
    return problems


def make_copy(tree, leave_out=None):
    """What the tests read, laid out as in the repo. Unchanged files keep their
    times, so only what changed is built again."""
    for part in [PACKAGE / "Sources", PACKAGE / "Tests", PLUGIN / "test", Path("ios/Runner"),
                 Path("ios/Runner.xcodeproj"), Path("docs/ios"),
                 Path("lib")]:
        source, target = ROOT / part, tree / part
        wanted = set()
        for file in [p for p in source.rglob("*") if p.is_file() and not (leave_out and p.match(leave_out))]:
            to = target / file.relative_to(source)
            wanted.add(to)
            if not to.exists() or to.read_bytes() != file.read_bytes():
                to.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(file, to)
        for old in [p for p in target.rglob("*") if p.is_file() and p not in wanted]:
            old.unlink()
    package = tree / PACKAGE
    (package / "core/Sources").mkdir(parents=True, exist_ok=True)
    link = package / "core/Sources/VpCore"
    if not link.is_symlink():
        link.symlink_to(tree / CORE)
    for file, text in [(package / "Package.swift", TEST_PACKAGE), (package / "core/Package.swift", CORE_PACKAGE)]:
        if not file.exists() or file.read_text() != text:
            file.write_text(text)


def run(command, cwd, limit):
    """(exit code, or None when it hung; output). Stops the whole process group."""
    process = subprocess.Popen(
        command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    try:
        out, _ = process.communicate(timeout=limit)
        code = process.returncode
    except BaseException as stopped:
        os.killpg(process.pid, signal.SIGKILL)
        out, _ = process.communicate()
        if not isinstance(stopped, subprocess.TimeoutExpired):
            raise
        code = None
    return code, out.decode("utf-8", "replace")


def first_error(out):
    error = re.search(r"error: .*", out)
    return error.group(0) if error else "the build failed"


class Lock:
    """The shared build lock, held for a turn of several builds. The queue for it
    is long, and a turn each would mostly be waiting."""

    def __init__(self, path):
        self.file = open(path, "w")
        self.since = None

    def take(self):
        if self.since and time.monotonic() - self.since > LOCK_TURN:
            fcntl.flock(self.file, fcntl.LOCK_UN)
            self.since = None
            time.sleep(LOCK_PAUSE)  # Or we could take it again before those who wait.
        if not self.since:
            # A blocking wait joins the queue; the alarm ends it.
            signal.signal(signal.SIGALRM, lambda *_: sys.exit(f"waited {LOCK_WAIT} s for the lock"))
            signal.alarm(LOCK_WAIT)
            fcntl.flock(self.file, fcntl.LOCK_EX)
            signal.alarm(0)
            self.since = time.monotonic()


class Bench:
    def __init__(self, work, lock, leave_out):
        self.tree = work / "tree"
        self.scratch = ["--scratch-path", str(work / "build")]
        self.lock = Lock(lock)
        self.faulty = None
        self.objects = work / "objects"
        self.objects.mkdir(exist_ok=True)
        make_copy(self.tree, leave_out)
        self.package = self.tree / PACKAGE
        sources = (p.read_text(encoding="utf-8") for p in (self.package / "Tests").rglob("*.swift"))
        self.classes = sorted(c for s in sources for c in re.findall(r"class (\w+): XCTestCase\b", s))

    def build_all(self):
        """The library and the tests, by SwiftPM. None, or the first error."""
        self.lock.take()
        code, out = run(["swift", "build", "--build-tests", *self.scratch], self.package, BUILD_LIMIT)
        if code != 0:
            return first_error(out)
        _, out = run(["swift", "build", "--show-bin-path", *self.scratch], self.package, BUILD_LIMIT)
        self.products = Path(out.strip().splitlines()[-1])
        self.library = next(self.products.glob("libVpCore.so"))
        _, out = run(["swiftc", "-print-target-info"], self.package, BUILD_LIMIT)
        self.target = json.loads(out)["target"]["triple"]
        return self.build_library()

    def build_library(self, *changed):
        """The library over SwiftPM's: all of it, or only the files that changed.
        None, or the first error."""
        self.lock.take()
        sources = sorted((self.tree / CORE).glob("*.swift"))
        objects = {p: self.objects / (p.stem + ".o") for p in sources}
        changed = changed or sources
        files = [a for p in changed for a in ("-primary-file", str(p))] + [str(p) for p in sources if p not in changed]
        code, out = run(
            ["swiftc", "-frontend", "-c", "-parse-as-library", "-module-name", "VpCore", "-swift-version", "5", "-Onone",
             "-enable-testing", "-disable-objc-interop", "-target", self.target, *files,
             *(a for p in changed for a in ("-o", str(objects[p])))], self.package, BUILD_LIMIT)
        if code != 0:
            return first_error(out)
        code, out = run(
            ["swiftc", "-emit-library", "-Xlinker", "-soname=libVpCore.so", "-o", str(self.library),
             *map(str, objects.values())], self.package, BUILD_LIMIT)
        return None if code == 0 else first_error(out)

    def test(self, tests, but="^$"):
        """What noticed a fault in the library as it is now, or None."""
        # The runner itself: `swift test` takes seconds to start, this a tenth.
        self.lock.take()
        classes = [c for c in self.classes if re.search(tests, c) and not re.search(but, c)]
        if not classes:
            sys.exit(f"no test for {tests}")
        code, out = run(
            [str(self.products / "VpCoreTests-test-runner"), ",".join("VpCoreTests." + c for c in classes)],
            self.package, TEST_LIMIT)
        if code is None:
            return "hung"
        failed = sorted(set(re.findall(r"Test Case '(\S+)' failed", out)))
        if failed:
            return " ".join(failed)
        if code != 0:
            started = re.findall(r"Test Case '(\S+)' started", out)
            return "crashed in " + (started[-1] if started else "?")
        if not re.search(r"Executed [1-9]\d* tests?", out):
            sys.exit(f"no test ran for {tests}: {out[-500:]}")
        return None

    def try_fault(self, m, quick=False):
        """(result, detail)."""
        file = self.tree / CORE / m.file
        good = file.read_text(encoding="utf-8")
        try:
            file.write_text(good.replace(m.old, m.new), encoding="utf-8")
            # The last fault's file as well: its object still has that fault.
            error = self.build_library(*{file, self.faulty or file})
            if error:
                return "invalid", error
            self.faulty = file
            noticed = self.test(AREAS[area(m)], SLOW) or self.test(".", SLOW) or (not quick and self.test(SLOW))
            return "killed" if noticed else "survived", noticed or ""
        finally:
            file.write_text(good, encoding="utf-8")


def area(m):
    return m.name.split("-")[0]


def report(results):
    by_result = {}
    for m in MUTATIONS:
        by_result.setdefault(results.get(m.name, {}).get("result", "not tried"), []).append(m)
    for result in ["survived", "invalid"]:
        for m in by_result.get(result, []):
            print(f"{result}: {m.name} ({m.file}): {m.why} {results.get(m.name, {}).get('detail', '')}".rstrip())
    print(", ".join(f"{len(ms)} {result}" for result, ms in sorted(by_result.items())), f"of {len(MUTATIONS)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("names", nargs="*", help="faults to try, by the start of their name")
    parser.add_argument("--work", type=Path, default=Path("/tmp/vp-mutate"))
    parser.add_argument("--lock", type=Path, default=Path("/tmp/ios-swift.lock"))
    parser.add_argument("--minutes", type=float, default=60, help="start no new build after this long")
    parser.add_argument("--again", metavar="RESULT", help="try those with this result again")
    parser.add_argument("--leave-out", metavar="GLOB", help="test files to go without, to see what they add")
    parser.add_argument("--quick", action="store_true", help="without the slow tests, so some may only seem to survive")
    parser.add_argument("--fresh", action="store_true", help="forget earlier results")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--report", action="store_true")
    args = parser.parse_args()

    problems = misfits()
    if problems:
        sys.exit("\n".join(problems))
    if args.check:
        return print(f"{len(MUTATIONS)} faults fit the source")

    args.work.mkdir(parents=True, exist_ok=True)
    kept = args.work / "results.json"
    results = {} if args.fresh or not kept.exists() else json.loads(kept.read_text())
    if args.report:
        return report(results)

    def wanted(m):
        if args.names and not any(m.name.startswith(n) for n in args.names):
            return False
        earlier = results.get(m.name)
        # A fault whose text was changed since is a new one.
        same = earlier and earlier["old"] == m.old and earlier["new"] == m.new
        return not same or earlier["result"] == args.again

    todo = [m for m in MUTATIONS if wanted(m)]
    bench = Bench(args.work, args.lock, args.leave_out)
    # Without faults everything must pass, or a "killed" would mean nothing.
    problem = bench.build_all() or bench.test(".")
    if problem:
        sys.exit(f"the tests fail without any fault: {problem}")
    done = 0
    stop = time.monotonic() + args.minutes * 60
    for m in todo:
        if time.monotonic() > stop:
            print("out of time; run again to go on")
            break
        result, detail = bench.try_fault(m, args.quick)
        results[m.name] = {"result": result, "detail": detail, "old": m.old, "new": m.new}
        kept.write_text(json.dumps(results, indent=1))
        done += 1
        print(f"{time.strftime('%H:%M:%S')} [{done}/{len(todo)}] {result} {m.name} {detail[:140]}", flush=True)
    report(results)
    if any(results.get(m.name, {}).get("result") != "killed" and not m.harmless for m in MUTATIONS):
        sys.exit(1)


if __name__ == "__main__":
    main()
