"""Made-up Apple and Flutter tools for release_test.py, which puts a command for
each on the PATH: fake_tools.py <tool> <arguments>. FAKE (JSON) says what goes wrong.
"""
import base64
import json
import os
import plistlib
import re
import subprocess
import sys
import time
import zipfile
from pathlib import Path

TEAM = "ABCDE12345"
UDID = "00001234-0001234A3C03401E"
FRAMEWORKS = ["App", "Flutter", "bctoolbox", "bctoolbox-ios", "linphone"]


def make_app(app, config):
    settings = dict(re.findall(r"^(\w+)=(.*)$", Path("Flutter/Generated.xcconfig").read_text(), re.M))
    for name in config.get("frameworks", FRAMEWORKS):
        folder = app / f"Frameworks/{name}.framework"
        folder.mkdir(parents=True)
        (folder / name).write_text(name)
    (app / "Runner").write_text("Runner")
    (app / "PrivacyInfo.xcprivacy").write_text("x")
    with open(app / "Info.plist", "wb") as f:
        plistlib.dump({"CFBundleIdentifier": "au.com.voiceplatform.app",
                       "CFBundleShortVersionString": settings["FLUTTER_BUILD_NAME"],
                       "CFBundleVersion": settings["FLUTTER_BUILD_NUMBER"], **config.get("info", {})}, f)


def fake(name, args):
    config = json.loads(os.environ["FAKE"])
    with open(os.environ["FAKE_CALLS"], "a") as f:
        f.write(json.dumps([name, *args]) + "\n")
    after = lambda flag: args[args.index(flag) + 1]
    if name == "uname":
        print(config.get("uname", "Darwin"))
    elif name == "curl":
        answer = config.get("config", {"minimumVersion": "1.0.0", "recommendedVersion": "1.0.0"})
        if answer is None:
            return 22
        print(answer if isinstance(answer, str) else json.dumps(answer))
    elif name == "dart":
        return config.get("phone_numbers", 0)
    elif name == "flutter":
        if args == ["--version"]:
            print(f"Flutter {config.get('flutter', '3.50.4')} • channel stable")
        elif args == ["analyze"]:
            return config.get("analyze", 0)
        elif args[:2] == ["build", "ios"]:
            defines = [a.partition("=")[2] for a in args if a.startswith("--dart-define=")]
            defines += ["FLUTTER_VERSION=3.50.4", *config.get("defines", [])]
            value = {a.partition("=")[0]: a.partition("=")[2] for a in args}
            Path("ios/Flutter/Generated.xcconfig").write_text("\n".join([
                "// made by Flutter", f"FLUTTER_BUILD_NAME={value['--build-name']}",
                f"FLUTTER_BUILD_NUMBER={value['--build-number']}",
                "DART_DEFINES=" + ",".join(base64.b64encode(d.encode()).decode() for d in defines), ""]))
            if config.get("flutter_commits"):
                subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.test", "commit", "-q",
                                "--allow-empty", "-m", "x"], check=True)
            if config.get("flutter_changes_project"):
                Path("ios/Runner/Runner.entitlements").write_text("changed")
        elif args == ["pub", "get"]:
            return config.get("pub_get", 0)
        elif args[0] == "test":
            print(config.get("flutter_test_says", "00:07 +35: All tests passed!"))
            return int(args[1] in config.get("failing_tests", []))
        elif args[0] == "run":
            print("flutter: hello from debug")
    elif name == "xcodebuild":
        if args == ["-help"]:
            print(config.get("help", "app-store-connect testFlightInternalTestingOnly "
                                     "manageAppVersionAndBuildNumber uploadSymbols authenticationKeyPath"))
            return 0
        print("Command line invocation: xcodebuild", *args)
        print(f"Signing Identity: \"Apple Development: Some Person ({TEAM[::-1]})\"")
        print(f"DEVELOPMENT_TEAM = {TEAM}\n{TEAM}.au.com.voiceplatform.app someone@example.test")
        if args[0] == "build":
            if config.get("build", 0):
                return config["build"]
            make_app(Path(after("-derivedDataPath")) /
                     f"Build/Products/{after('-configuration')}-iphoneos/Runner.app", config)
        elif args[0] == "archive":
            archive = Path(after("-archivePath"))
            make_app(archive / "Products/Applications/Runner.app", config)
            for dsym in config.get("dsyms", ["Runner.app", "App.framework", "Flutter.framework"]):
                (archive / f"dSYMs/{dsym}.dSYM").mkdir(parents=True)
        elif args[0] == "-exportArchive":
            options = plistlib.loads(Path(after("-exportOptionsPlist")).read_bytes())
            with open(os.environ["FAKE_CALLS"], "a") as f:
                f.write(json.dumps(["export-options", options]) + "\n")
            kind = options["destination"]
            if kind in config.get("export_fails", []):
                return 70
            if kind == "export":
                out = Path(after("-exportPath"))
                out.mkdir(parents=True)
                app = Path(after("-archivePath")) / "Products/Applications/Runner.app"
                with zipfile.ZipFile(out / "voiceplatform_app.ipa", "w") as z:
                    for p in app.rglob("*"):
                        z.write(p, "Payload/Runner.app/" + str(p.relative_to(app)))
    elif name == "codesign" and "--entitlements" in args:
        sys.stdout.write(plistlib.dumps({"aps-environment": "production", "get-task-allow": False,
                                         **config.get("signed", {})}).decode())
    elif name == "xcrun" and args[:2] == ["swift", "test"]:
        for suite in config.get("swift_suites", ["EmergencyGateTests", "EmergencyNumbersTests", "ExternalBuildTests"]):
            print(f"Test Suite '{suite}' passed at 2026-12-22 20:10:01.300")
        print(config.get("swift_says", ""))
        return config.get("swift", 0)
    elif name == "xcrun" and args[0] == "dwarfdump":
        # Every binary's UUID is made from its name.
        stem = Path(args[2]).name.split(".")[0]
        print(f"UUID: {stem.encode().hex().upper().replace('-', '')[:12]:0<36} (arm64) {args[2]}")
    elif name == "xcrun" and args[0] == "altool":
        if args[1] == "--help":
            print("--validate-app --api-key --api-issuer")
            return 0
        found = Path(os.environ["API_PRIVATE_KEYS_DIR"], f"AuthKey_{after('--api-key')}.p8").is_file()
        print("altool", *args)
        return config.get("altool", 0) if found else 1
    elif name == "xcrun" and args[0] == "devicectl":
        if args[1:3] == ["list", "devices"]:
            Path(after("--json-output")).write_text(json.dumps({"result": {"devices": config.get("devices", [phone()])}}))
        elif args[1:3] == ["device", "install"]:
            print(f"installed on {UDID}")
            return config.get("install", 0)
        elif args[1:4] == ["device", "process", "launch"]:
            print(f"registered for {TEAM}.au.com.voiceplatform.app on {UDID}", flush=True)
            if config.get("app_stays_open"):
                try:
                    time.sleep(60)
                except KeyboardInterrupt:
                    print("the last line", flush=True)
                    return 130
            return config.get("launch", 0)
    return 0


def phone(**changes):
    value = {"udid": UDID, "platform": "iOS", "transportType": "wired", "pairingState": "paired",
             "developerModeStatus": "enabled", "name": "Test phone", **changes}
    return {"identifier": "CORE-" + value["udid"],
            "hardwareProperties": {k: value[k] for k in ("udid", "platform")},
            "connectionProperties": {k: value[k] for k in ("transportType", "pairingState")},
            "deviceProperties": {k: value[k] for k in ("developerModeStatus", "name")}}


if __name__ == "__main__":
    sys.exit(fake(sys.argv[1], sys.argv[2:]))
