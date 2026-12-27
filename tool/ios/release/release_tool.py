#!/usr/bin/env python3
"""The checks and file reading behind device.sh and testflight.sh.

Standard library only, and written for the Python 3.9 that comes with Xcode.
Every command prints plain words and ends with 1 when a check fails. Nothing here
prints a Team ID, a key's details or a phone's identifier.
"""
import argparse
import base64
import datetime
import hashlib
import json
import os
import plistlib
import re
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

BUNDLE_ID = "au.com.voiceplatform.app"
# Package.swift may pin these, and the app may hold them, only by mistake (IOS-7).
UNWANTED = re.compile(r"amr|codec2|h26[45]|tester", re.I)
# Nothing links it, so it looks removable. Without it the app would crash as it
# first registers (docs/ios/SDK_AUDIT.md).
REQUIRED_FRAMEWORK = "bctoolbox-ios"
RELEASE_DEFINES = {"VP_API_BASE", "VP_ENV", "SENTRY_DSN"}
# Only for a build that stays inside the company: it keeps the test error in Me
# (lib/diagnostics/diagnostics.dart), which App Review could call a hidden feature.
INTERNAL_DEFINE = "VP_INTERNAL"
# The page the app links to (lib/widgets/privacy_link.dart).
PRIVACY_POLICY = "https://tangosierra007.github.io/voiceplatform-app/privacy/"
# A plain host name: no user name or password, and no <placeholder> from the docs.
SERVER = re.compile(r"https://[A-Za-z0-9.-]+(:\d+)?(/\S*)?/app/v1")
VERSION = re.compile(r"\d+\.\d+\.\d+")
BUILD = re.compile(r"(\d{4})\.([1-9]\d?)\.(\d{1,3})")


class Refused(Exception):
    """A check failed. The text says what, and what to do."""


def load_plist(path):
    with open(path, "rb") as f:
        return plistlib.load(f)


# ---- Running a command, with a cleaned log

# What Apple's tools print about whoever signs, whatever the value is.
PATTERNS = [
    (re.compile(r"((?:Apple|iPhone|iOS) (?:Development|Developer|Distribution)): [^\"\n]*?\([A-Z0-9]{10}\)"),
     r"\1: <name and team>"),
    (re.compile(r"\b[A-Z0-9]{10}(?=\.au\.com\.voiceplatform)"), "<team>"),
    (re.compile(r"((?:DEVELOPMENT_TEAM|TeamIdentifier|teamID|Team ID)\W{1,6})[A-Z0-9]{10}\b"), r"\1<team>"),
    (re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+\w"), "<email>"),
]


def cleaner(values_file):
    """Takes out the values in [values_file] (label, tab, value) and PATTERNS."""
    values = []
    if values_file and os.path.exists(values_file):
        for line in Path(values_file).read_text().splitlines():
            label, _, value = line.partition("\t")
            if value:
                values.append((value, f"<{label}>"))
    values.sort(key=lambda v: -len(v[0]))

    def clean(text):
        for value, label in values:
            text = text.replace(value, label)
        for pattern, label in PATTERNS:
            text = pattern.sub(label, text)
        return text

    return clean


def cmd_run(a):
    clean = cleaner(a.values)
    stopped = threading.Event()
    child = subprocess.Popen(a.command, cwd=a.cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    # Ctrl-C reaches the child by itself. This one stays to write the log's end.
    signal.signal(signal.SIGINT, lambda *_: stopped.set())

    def stop():
        stopped.set()
        for sig, wait in ((signal.SIGINT, 10), (signal.SIGTERM, 5), (signal.SIGKILL, 0)):
            if child.poll() is not None:
                return
            child.send_signal(sig)
            end = time.monotonic() + wait
            while child.poll() is None and time.monotonic() < end:
                time.sleep(0.1)

    timer = threading.Timer(a.seconds, stop) if a.seconds else None
    if timer:
        timer.daemon = True
        timer.start()
    os.makedirs(os.path.dirname(os.path.abspath(a.log)), exist_ok=True)
    with open(a.log, "a", encoding="utf-8") as log:
        for raw in child.stdout:
            line = clean(raw.decode("utf-8", "replace"))
            log.write(line)
            log.flush()
            sys.stdout.write(line)
            sys.stdout.flush()
    code = child.wait()
    if timer:
        timer.cancel()
    if stopped.is_set():
        return 0 if a.stop_is_fine else 130
    return code if code >= 0 else 128 - code


# ---- Before a build

def cmd_key(a):
    """The key file is where Apple's tools can use it, and nobody else can."""
    path = Path(a.path)
    if not path.is_absolute():
        raise Refused("VP_ASC_KEY_PATH must be a full path")
    if not path.is_file():
        raise Refused("there is no file at VP_ASC_KEY_PATH")
    if Path(a.root).resolve() in path.resolve().parents:
        raise Refused("the API key is inside the repo, which is public: move it out")
    if path.stat().st_mode & 0o077:
        raise Refused("other people on this Mac can read the API key: chmod 600 it")
    if path.name != f"AuthKey_{a.id}.p8":
        raise Refused("the API key's file must keep Apple's name, AuthKey_<key ID>.p8, "
                      "because altool finds it by name")


def cmd_source(a):
    root = Path(a.root)
    problems = []
    text = (root / "packages/vp_linphone/ios/vp_linphone/Package.swift").read_text()
    text = re.sub(r"//[^\n]*", "", text)
    pinned = set(re.findall(r'\(\s*"([^"]+)"\s*,\s*"[0-9a-f]{64}"\s*\)', text))
    pinned |= set(re.findall(r'binaryTarget\(\s*name:\s*"([^"]+)"', text))
    if not pinned:
        problems.append("Package.swift: no pinned frameworks found, so this check needs updating")
    problems += [f"Package.swift pins {n}, which mustn't ship (IOS-7)" for n in sorted(pinned) if UNWANTED.search(n)]
    if pinned and REQUIRED_FRAMEWORK not in pinned:
        problems.append(f"Package.swift doesn't pin {REQUIRED_FRAMEWORK}: the app would crash as it registers")
    entitlements = load_plist(root / "ios/Runner/Runner.entitlements")
    if entitlements.get("aps-environment") not in ("development", "production"):
        problems.append("Runner.entitlements has no aps-environment, so the export can't make push production")
    if any("mode=" in d for d in entitlements.get("com.apple.developer.associated-domains", [])):
        problems.append("Runner.entitlements has a developer mode link domain")
    return report(problems)


def cmd_server(a):
    """The address is never guessed, and never printed."""
    if not a.address:
        raise Refused("VP_API_BASE isn't set. The platform gives the production address: https://, ending /app/v1. "
                      "Put it in ~/.voiceplatform/ios-release.conf")
    if not SERVER.fullmatch(a.address):
        raise Refused("VP_API_BASE must be an https:// address ending /app/v1")


def dart_defines(xcconfig):
    settings = dict(re.findall(r"^(\w+)=(.*)$", Path(xcconfig).read_text(), re.M))
    pairs = [base64.b64decode(d).decode() for d in settings.get("DART_DEFINES", "").split(",") if d]
    return settings, dict(p.partition("=")[::2] for p in pairs)


def cmd_defines(a):
    """What Flutter wrote for Xcode is what a TestFlight build may hold."""
    settings, defines = dart_defines(a.xcconfig)
    problems = []
    for name in sorted(defines):
        # Flutter adds its own version numbers.
        if name == INTERNAL_DEFINE and not a.external:
            continue
        if name == INTERNAL_DEFINE:
            problems.append(f"the define {name} is for internal builds, and this one goes outside the company")
        elif name not in RELEASE_DEFINES and not name.startswith("FLUTTER_"):
            problems.append(f"the define {name} isn't allowed in a TestFlight build")
    if not SERVER.fullmatch(defines.get("VP_API_BASE", "")):
        problems.append("VP_API_BASE must be an https:// address ending /app/v1")
    if defines.get("VP_ENV") != "prod":
        problems.append("VP_ENV isn't prod")
    if (settings.get("FLUTTER_BUILD_NAME"), settings.get("FLUTTER_BUILD_NUMBER")) != (a.version, a.build):
        problems.append("Flutter's version and build number aren't the ones asked for")
    if settings.get("DART_OBFUSCATION") == "true" or settings.get("SPLIT_DEBUG_INFO"):
        problems.append("Dart is obfuscated or its symbols are split off: crash reports couldn't be read")
    return report(problems)


# ---- Build numbers: YYMM.D.N, the date in Melbourne and the day's count.
# Android's versionCode is one whole number, so the two can never be equal.

def parse_build(text):
    found = BUILD.fullmatch(text)
    if not found or not 1 <= int(found[1][2:]) <= 12 or not 1 <= int(found[2]) <= 31:
        raise Refused(f"{text} isn't a build number of ours (YYMM.D.N)")
    return tuple(int(p) for p in found.groups())


def made_folders(releases):
    for folder in Path(releases).glob("*-*"):
        version, _, build = folder.name.partition("-")
        if VERSION.fullmatch(version) and BUILD.fullmatch(build):
            yield version, folder


def made_builds(releases):
    return [parse_build(folder.name.partition("-")[2]) for _, folder in made_folders(releases)]


def cmd_next_build(a):
    today = datetime.date.fromisoformat(a.today) if a.today else melbourne_today()
    day = (today.year % 100 * 100 + today.month, today.day)
    last = max([*made_builds(a.releases), *([parse_build(a.floor)] if a.floor else [])], default=(0, 0, 0))
    if last[:2] > day:
        raise Refused(f"the last build, {'.'.join(map(str, last))}, is later than today: check the Mac's clock")
    if a.given:
        asked = parse_build(a.given)
        if a.given != ".".join(map(str, asked)) or not asked[2]:
            raise Refused(f"{a.given} isn't a build number for TestFlight: the last part counts from 1, with no zero in front")
        if asked[:2] > day:
            raise Refused(f"{a.given} is dated later than today in Melbourne")
        if asked <= last:
            raise Refused(f"{a.given} isn't higher than the last build, {'.'.join(map(str, last))}")
        print(a.given)
        return
    count = last[2] + 1 if last[:2] == day else 1
    print(f"{day[0]}.{day[1]}.{0 if a.device else count}")


def melbourne_today():
    os.environ["TZ"] = "Australia/Melbourne"
    time.tzset()
    return datetime.date.today()


def cmd_version(a):
    found = re.search(r"^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?\s*$", Path(a.pubspec).read_text(), re.M)
    if not found:
        raise Refused("pubspec.yaml's version isn't like 1.2.3")
    version = a.given or found[1]
    if not VERSION.fullmatch(version) or version != ".".join(map(str, version_parts(version))):
        raise Refused(f"{version} isn't a version like 1.2.3")
    # It may stay the same from build to build, but never fall.
    if a.releases:
        floors = [(found[1], "the one in pubspec.yaml")]
        floors += [(t[1:], f"Android's release tag {t}") for t in a.released.split() if VERSION.fullmatch(t[1:])]
        floors += [(v, "an iPhone build made here") for v, _ in made_folders(a.releases)]
        floor, where = max(floors, key=lambda f: version_parts(f[0]))
        if version_parts(version) < version_parts(floor):
            raise Refused(f"{version} is lower than {floor}, {where}. Give one that isn't: testflight.sh check <version>")
    print(version)


# ---- The platform's minimum version

def version_parts(text):
    found = re.match(r"(\d+)\.(\d+)\.(\d+)", text) if isinstance(text, str) else None
    return tuple(map(int, found.groups())) if found else None


def cmd_minimum(a):
    """What this version's testers would see, by the platform's answer to
    GET /config. It only ever warns: the platform can change the answer later."""
    try:
        config = json.loads(Path(a.json).read_text())
    except (OSError, ValueError):
        config = None
    if not isinstance(config, dict):
        config = {}
    ours = version_parts(a.version)
    minimum, recommended = (version_parts(config.get(k)) for k in ("minimumVersion", "recommendedVersion"))
    if minimum is None:
        print("WARN  The platform didn't say which version iPhones need: check it before testers get this build")
    elif ours < minimum:
        print(f"WARN  {a.version} is below the platform's minimum for iPhone, {config['minimumVersion']}: "
              "the app would show only \"Update to keep calling\"")
    elif recommended and ours < recommended:
        print(f"WARN  {a.version} is below the version the platform recommends for iPhone, "
              f"{config['recommendedVersion']}: the app would offer an update once a day")
    else:
        print(f"ok    The platform's minimum for iPhone is {config['minimumVersion']}")


# ---- The built app

def frameworks_in(app):
    return sorted(p.stem for p in (Path(app) / "Frameworks").glob("*.framework"))


def cmd_app(a):
    app, problems = Path(a.app), []
    if not (app / "Info.plist").is_file():
        raise Refused("the build made no app")
    info = load_plist(app / "Info.plist")
    wanted = {"CFBundleIdentifier": BUNDLE_ID, "CFBundleShortVersionString": a.version, "CFBundleVersion": a.build}
    for key, value in wanted.items():
        if info.get(key) != value:
            problems.append(f"{key} is {info.get(key)}, not {value}")
    if a.dial_only and info.get("VPDialOnly") != a.dial_only:
        problems.append("the app doesn't hold the VP_DIAL_ONLY list, so it could call anyone")
    frameworks = frameworks_in(app)
    problems += [f"{n}.framework is in the app and mustn't ship (IOS-7)" for n in frameworks if UNWANTED.search(n)]
    if not (app / f"Frameworks/{REQUIRED_FRAMEWORK}.framework/{REQUIRED_FRAMEWORK}").is_file():
        problems.append(f"{REQUIRED_FRAMEWORK}.framework isn't in the app: it would crash as it registers")
    if a.release:
        for key in ("VPTestCa", "VPDialOnly", "NSLocalNetworkUsageDescription", "NSBonjourServices"):
            if key in info:
                problems.append(f"Info.plist has {key}, which only a debug or profile build may have")
        if not (app / "PrivacyInfo.xcprivacy").is_file():
            problems.append("the app has no privacy manifest")
    return report(problems)


def cmd_entitlements(a):
    """The exported app is signed for Apple's production push service."""
    with open(a.file, "rb") as f:
        raw = f.read()
    if not raw.strip():
        raise Refused("the exported app has no entitlements")
    signed = plistlib.loads(raw)
    problems = []
    if signed.get("aps-environment") != "production":
        problems.append(f"the push entitlement is {signed.get('aps-environment')}, not production")
    if signed.get("get-task-allow"):
        problems.append("a debugger may attach to the app (get-task-allow), so it isn't signed for TestFlight")
    if any("mode=" in d for d in signed.get("com.apple.developer.associated-domains", [])):
        problems.append("a developer mode link domain is in the app")
    return report(problems)


def uuids(path):
    out = subprocess.run(["xcrun", "dwarfdump", "--uuid", str(path)], capture_output=True, text=True).stdout
    return set(re.findall(r"UUID: ([0-9A-F-]{36}) \(arm64\)", out))


def cmd_symbols(a):
    """Every binary of ours has its debug symbols in the archive."""
    archive, problems = Path(a.archive), []
    app = archive / "Products/Applications/Runner.app"
    have = set()
    for dsym in (archive / "dSYMs").glob("*.dSYM"):
        have |= uuids(dsym)
    for name in ["Runner", *frameworks_in(app)]:
        binary = app / name if name == "Runner" else app / f"Frameworks/{name}.framework/{name}"
        wanted = uuids(binary)
        if wanted and wanted <= have:
            continue
        if name in ("Runner", "App", "Flutter"):
            problems.append(f"no debug symbols for {name}: its crashes couldn't be read")
        else:
            print(f"  note: no debug symbols for {name}")
    return report(problems)


# ---- Exporting and uploading

def cmd_export_options(a):
    options = {
        "method": "app-store-connect",
        "destination": "upload" if a.kind == "upload" else "export",
        "signingStyle": "automatic",
        # When true, Apple can never pass this build to external testers or the App Store.
        "testFlightInternalTestingOnly": not a.external,
        # Xcode would otherwise pick its own build number, not the approved one.
        "manageAppVersionAndBuildNumber": False,
        # The symbols stay on the Mac, in the archive.
        "uploadSymbols": False,
    }
    # No teamID: Xcode uses the archive's.
    with open(a.out, "wb") as f:
        plistlib.dump(options, f)


def digest(archive):
    """Of the app in the archive. Xcode adds notes of its own beside it."""
    products = Path(archive) / "Products"
    total = hashlib.sha256()
    for path in sorted(p for p in products.rglob("*") if p.is_file() or p.is_symlink()):
        total.update(str(path.relative_to(products)).encode() + b"\0")
        content = os.readlink(path).encode() if path.is_symlink() else path.read_bytes()
        total.update(hashlib.sha256(content).digest())
    return total.hexdigest()


def write_json(path, value):
    Path(path).write_text(json.dumps(value, indent=2) + "\n")


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


def approval_line(version, build):
    return f"I approve uploading VoicePlatform {version} ({build}) to TestFlight"


def external_lines(version, build, commit):
    """What the owner confirms before a build goes to people outside the company:
    what is still missing without the line, then the line. No apostrophes: a Mac
    turns a typed one into another character."""
    return [
        ("the owner hasn't approved this build for people outside the company",
         f"I approve uploading VoicePlatform {version} ({build}) to external TestFlight, for people outside the company"),
        ("the privacy policy page isn't confirmed to cover the iPhone",
         f"I have read the published privacy policy, and it covers the iPhone app: {PRIVACY_POLICY}"),
        ("our own checklist isn't confirmed",
         "I have gone through our own checklist for copies that leave the company, and every point on it is settled"),
        ("the owner hasn't confirmed the emergency check tests",
         f"The emergency check tests passed on commit {commit}"),
        ("the export wording isn't confirmed",
         "I have read the encryption questions in App Store Connect, and I confirm our answers to them"),
    ]


def cmd_ready(a):
    ready = {
        "version": a.version, "build": a.build, "commit": a.commit, "crash_reports": a.crash_reports,
        "app_sha256": digest(Path(a.folder) / "Runner.xcarchive"), "made": now(),
    }
    lines = [approval_line(a.version, a.build)]
    if a.external:
        if a.emergency_tests != a.commit:
            raise Refused("the emergency check tests haven't passed on this commit")
        ready.update(external=True, emergency_tests=a.emergency_tests)
        lines = [line for _, line in external_lines(a.version, a.build, a.commit)]
    write_json(Path(a.folder) / "ready.json", ready)
    print("\n".join(lines))


def cmd_may_upload(a):
    if not VERSION.fullmatch(a.version):
        raise Refused(f"{a.version} isn't a version like 1.2.3")
    parse_build(a.build)
    folder = Path(a.folder)
    if not (folder / "ready.json").is_file():
        raise Refused(f"{a.version} ({a.build}) wasn't made here, or didn't pass its checks")
    if (folder / "uploaded.json").exists():
        raise Refused(f"{a.version} ({a.build}) is already uploaded")
    for version, other in made_folders(folder.parent):
        build = other.name.partition("-")[2]
        if (other / "uploaded.json").exists() and (
                parse_build(build) >= parse_build(a.build) or version_parts(version) > version_parts(a.version)):
            raise Refused(f"{version} ({build}) is uploaded already, so {a.version} ({a.build}) would go backwards: "
                          "prepare a new build")
    ready = json.loads((folder / "ready.json").read_text())
    if (ready.get("version"), ready.get("build")) != (a.version, a.build):
        raise Refused("ready.json names another build")
    # Builds made before there was an external kind don't say, and are internal.
    external = ready.get("external", False) is True
    if external != a.external:
        raise Refused(f"{a.version} ({a.build}) was made for {'external' if external else 'internal'} testing only")
    if external and (not ready.get("commit") or ready.get("emergency_tests") != ready["commit"]):
        raise Refused("the emergency check tests haven't passed on this build's commit")
    approval = folder / "approval.txt"
    if approval.is_symlink() or not approval.is_file():
        raise Refused(f"the owner hasn't approved {a.version} ({a.build}). Only the owner writes approval.txt "
                      "(docs/ios/RELEASE.md)")
    text = approval.read_text(errors="replace")
    if external:
        check_confirmations(text, external_lines(a.version, a.build, ready["commit"]))
    elif text.strip() != approval_line(a.version, a.build):
        raise Refused(f"approval.txt doesn't say exactly: {approval_line(a.version, a.build)}")
    if approval.stat().st_mtime < (folder / "ready.json").stat().st_mtime:
        raise Refused("approval.txt is older than the build, so it can't be about it")
    if digest(folder / "Runner.xcarchive") != ready.get("app_sha256"):
        raise Refused("the archive has changed since it was checked")


def check_confirmations(text, wanted):
    said = [line.strip() for line in text.splitlines() if line.strip()]
    missing = [f"  {what}. approval.txt needs: {line}" for what, line in wanted if line not in said]
    if missing:
        raise Refused("this build can't go outside the company yet:\n" + "\n".join(missing))
    # A condition written beside a confirmation could take it back.
    if len(said) != len(wanted):
        raise Refused("approval.txt says more than the lines asked for, so a person must read it")


def cmd_uploaded(a):
    write_json(Path(a.folder) / "uploaded.json", {"uploaded": now()})


# ---- The phone

def field(device, section, name):
    """Xcode 27 is moving these from their old sections into `properties`."""
    old = device.get(section, {}).get(name)
    if old is not None:
        return old
    todo = [device.get("properties", {})]
    while todo:
        here = todo.pop(0)
        if name in here and not isinstance(here[name], (dict, list)):
            return here[name]
        todo += [v for v in here.values() if isinstance(v, dict)]
    return None


def cmd_phone(a):
    """Prints the UDID, for the script only, of the one phone on a cable."""
    devices = json.loads(Path(a.json).read_text()).get("result", {}).get("devices", [])
    phones = []
    for d in devices:
        udid = field(d, "hardwareProperties", "udid")
        if field(d, "hardwareProperties", "platform") != "iOS" or not udid:
            continue
        if field(d, "connectionProperties", "transportType") != "wired":
            continue
        if a.device and a.device not in (udid, d.get("identifier"), field(d, "deviceProperties", "name")):
            continue
        phones.append((udid, d))
    if not phones:
        raise Refused("no iPhone is connected by cable" + (" with that name" if a.device else "")
                      + ": plug it in, unlock it and tap Trust")
    if len(phones) > 1:
        raise Refused("more than one iPhone is connected: name one with --device")
    udid, phone = phones[0]
    if field(phone, "connectionProperties", "pairingState") != "paired":
        raise Refused("the iPhone isn't paired with this Mac: unlock it and tap Trust")
    if field(phone, "deviceProperties", "developerModeStatus") != "enabled":
        raise Refused("Developer Mode is off: on the iPhone, Settings, Privacy & Security, Developer Mode")
    print(udid)


def report(problems):
    for problem in problems:
        print(f"  {problem}")
    return 1 if problems else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="name", required=True)

    def command(name, function, *options):
        sub = commands.add_parser(name)
        sub.set_defaults(function=function)
        for option in options:
            if option.endswith("!"):
                sub.add_argument(option[:-1], action="store_true")
            else:
                sub.add_argument(option, **({} if not option.startswith("--") else {"default": ""}))
        return sub

    run = command("run", cmd_run, "--values", "--stop-is-fine!")
    run.add_argument("--log", required=True)
    run.add_argument("--cwd")
    run.add_argument("--seconds", type=float)
    run.add_argument("command", nargs=argparse.REMAINDER)
    command("key", cmd_key, "path", "id", "root")
    command("source", cmd_source, "root")
    command("defines", cmd_defines, "xcconfig", "version", "build", "--external!")
    command("server", cmd_server, "address")
    command("next-build", cmd_next_build, "releases", "--floor", "--today", "--device!", "--given")
    command("version", cmd_version, "pubspec", "--given", "--releases", "--released")
    command("minimum", cmd_minimum, "json", "version")
    command("app", cmd_app, "app", "version", "build", "--release!", "--dial-only")
    command("entitlements", cmd_entitlements, "file")
    command("symbols", cmd_symbols, "archive")
    command("export-options", cmd_export_options, "kind", "out", "--external!")
    command("ready", cmd_ready, "folder", "version", "build", "commit", "crash_reports", "--external!", "--emergency-tests")
    command("may-upload", cmd_may_upload, "folder", "version", "build", "--external!")
    command("uploaded", cmd_uploaded, "folder")
    command("phone", cmd_phone, "json", "--device")
    a = parser.parse_args()
    if a.name == "run" and a.command[:1] == ["--"]:
        a.command = a.command[1:]
    try:
        return a.function(a) or 0
    except Refused as why:
        print(f"error: {why}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
