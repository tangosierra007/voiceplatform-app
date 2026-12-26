#!/usr/bin/env python3
"""The results of tool/ios/call_tests.sh as one table, and its search for secrets.

  call_tests_report.py table <folder> <suite>...   exit 1 unless every test passed
  call_tests_report.py secrets <users.json> <folder>...   exit 1 if a password is in a file

Python 3.9, which comes with Xcode's command line tools, is enough.
"""
import base64
import hashlib
import json
import re
import sys
from pathlib import Path

XCTEST = re.compile(r"Test Case '-\[(?:\S+\.)?(\S+) (\w+)\]' (passed|failed|skipped) \(([\d.]+) seconds\)")


def native(log):
    """XCTest's own lines in xcodebuild's output."""
    if not log.is_file():
        return []
    return [(f"{m[1]} {m[2]}", {"passed": "PASS", "failed": "FAIL", "skipped": "SKIP"}[m[3]], float(m[4]), "")
            for m in XCTEST.finditer(log.read_text(errors="replace"))]


def dart(events):
    """Dart's JSON reporter, one event a line (dart.dev/go/test-docs/json_reporter.md)."""
    if not events.is_file():
        return []
    started, errors, rows = {}, {}, []
    for line in events.read_text(errors="replace").splitlines():
        try:
            e = json.loads(line)
        except ValueError:
            continue  # The last line, when the run was cut short.
        kind = e.get("type") if isinstance(e, dict) else None
        if kind == "testStart":
            started[e["test"]["id"]] = (e["test"], e["time"])
        elif kind == "error":
            errors.setdefault(e["testID"], e["error"])
        elif kind == "testDone" and e["testID"] in started:
            test, at = started.pop(e["testID"])
            failed = e["result"] != "success"
            # Hidden: loading a suite and setUpAll, which only matter when they fail.
            if e.get("hidden") and not failed:
                continue
            why = errors.get(e["testID"], "")
            if e.get("skipped"):
                reason = test.get("metadata", {}).get("skipReason") or ""
                phone = reason.startswith("PHONE: ")
                rows.append((test["name"], "PHONE" if phone else "SKIP", 0.0, reason[7:] if phone else reason))
            else:
                rows.append((test["name"], "FAIL" if failed else "PASS", (e["time"] - at) / 1000, why))
    # Started and never finished: the app crashed or was stopped.
    for test, _ in started.values():
        if not test["name"].startswith("loading "):
            rows.append((test["name"], "FAIL", 0.0, "never finished"))
    return rows


def table(folder, suites):
    count = {}
    for suite in suites:
        rows = native(folder / "native.log") if suite == "native" else dart(folder / f"{suite}.json")
        ran = [r for r in rows if r[1] != "PHONE"]
        if not ran:
            rows.append(("the whole suite", "FAIL", 0.0, f"gave no results: see {folder / suite}.log"))
        print(f"\n{suite}")
        for name, result, seconds, why in rows:
            count[result] = count.get(result, 0) + 1
            print(f"  {result:<5}  {f'{seconds:.1f} s' if seconds else '':>7}  {name}")
            if why:
                lines = [w for w in why.splitlines() if w.strip()]
                for w in lines[:6] if result == "FAIL" else lines[:1]:
                    print(f"                    {w.strip()[:150]}")
    print(f"\n{count.get('PASS', 0)} passed, {count.get('FAIL', 0)} failed, {count.get('SKIP', 0)} skipped, "
          f"{count.get('PHONE', 0)} left for a phone")
    return 1 if count.get("FAIL") or count.get("SKIP") else 0


def forms(password, user, domain):
    """As the app's own scan (container_scan.dart), for what the Mac can see."""
    secret = password.encode()
    yield secret
    yield password.encode("utf-16-le")
    yield password.encode("utf-16-be")
    yield hashlib.md5(f"{user}:{domain}:{password}".encode()).hexdigest().encode()
    for before in range(3):
        text = base64.b64encode(b"\0" * before + secret)
        yield text[before + 1 if before else 0:(before + len(secret)) * 8 // 6]


def secrets(users, folders):
    data = json.loads(Path(users).read_text())
    needles = [f for u in data["users"] for f in forms(u["password"], u["authUsername"], data["domain"])]
    found = files = 0
    for folder in folders:
        for path in Path(folder).rglob("*"):
            # The reader's own list, if the bench keeps its folder here.
            if path.is_symlink() or not path.is_file() or path.name == Path(users).name:
                continue
            files += 1
            content = path.read_bytes()
            if any(n in content for n in needles):
                found += 1
                print(f"FAIL  a password is in {path}")
    print(f"{files} files searched for the test passwords: " + (f"{found} hold one" if found else "none holds one"))
    return 1 if found or not files else 0


if __name__ == "__main__":
    command, args = sys.argv[1], sys.argv[2:]
    sys.exit(table(Path(args[0]), args[1:]) if command == "table" else secrets(args[0], args[1:]))
