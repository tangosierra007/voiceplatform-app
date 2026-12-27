#!/usr/bin/env python3
"""Checks the iOS project's fixed facts without building it.

Bundle ID, deployment target, signing, usage strings, entitlements, icons and
the public repo rules (no Team ID, no debug-only text in the release files).
Runs on a Mac or on Linux with a Swift toolchain (both have plutil).
"""
import json
import plistlib
import re
import struct
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
ios = root / "ios"
problems = []


def check(ok, what):
    if not ok:
        problems.append(what)


def plist(path):
    with open(ios / path, "rb") as f:
        return plistlib.load(f)


BUNDLE_ID = "au.com.voiceplatform.app"
# Xcode offers an iPhone app to a Mac and an Apple Vision Pro unless these say NO.
# TestFlight and the App Store have switches of their own.
NOT_ON = ("SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD", "SUPPORTS_XR_DESIGNED_FOR_IPHONE_IPAD")
DOMAIN = "applinks:portal.voiceplatform.com.au"

# The Xcode project
raw = subprocess.run(
    ["plutil", "-convert", "json", "-o", "-", str(ios / "Runner.xcodeproj/project.pbxproj")],
    capture_output=True, check=True,
).stdout
objects = json.loads(raw)["objects"]
# plutil keeps the last of two objects with one ID and says nothing. Xcode won't open the project.
text = (ios / "Runner.xcodeproj/project.pbxproj").read_text()
ids = re.findall(r"^\t\t([0-9A-F]{24}) (?:/\*.*?\*/ )?= \{", text, re.M)
check(len(ids) >= len(objects), "the project's IDs can't be read")
for ident in sorted({i for i in ids if ids.count(i) > 1}):
    check(False, f"{ident} is the ID of two objects")


def configs(owner):
    ids = objects[owner["buildConfigurationList"]]["buildConfigurations"]
    return {objects[i]["name"]: objects[i]["buildSettings"] for i in ids}


project = next(o for o in objects.values() if o["isa"] == "PBXProject")
targets = {objects[t]["name"]: objects[t] for t in project["targets"]}
runner = configs(targets["Runner"])
check(set(runner) == {"Debug", "Release", "Profile"}, f"Runner configurations are {sorted(runner)}")
for name, settings in configs(project).items():
    check(settings.get("IPHONEOS_DEPLOYMENT_TARGET") == "17.0", f"{name}: deployment target isn't 17.0")
    # Decision IOS-27. Developers report that an iPad version can't be taken back once published.
    check(settings.get("TARGETED_DEVICE_FAMILY") == "1", f"{name}: not for iPhone only")
    for key in NOT_ON:
        check(settings.get(key) == "NO", f"{name}: {key} isn't NO")
for name, settings in runner.items():
    check(settings.get("PRODUCT_BUNDLE_IDENTIFIER") == BUNDLE_ID, f"{name}: wrong bundle ID")
    wanted = "Runner/RunnerDebug.entitlements" if name == "Debug" else "Runner/Runner.entitlements"
    check(settings.get("CODE_SIGN_ENTITLEMENTS") == wanted, f"{name}: wrong entitlements file")
for target in targets.values():
    for name, settings in configs(target).items():
        check(settings.get("TARGETED_DEVICE_FAMILY", "1") == "1", f"{name}: a target adds the iPad")
        for key in NOT_ON:
            check(settings.get(key, "NO") == "NO", f"{name}: a target sets {key}")
        check("DEVELOPMENT_TEAM" not in settings, f"{name}: a Team ID is in the project file")
        check(settings["PRODUCT_BUNDLE_IDENTIFIER"].startswith(BUNDLE_ID), f"{name}: wrong bundle ID")

# Every reference resolves, and every file that isn't generated exists.
parents = {c: i for i, o in objects.items() for c in o.get("children", [])}
for ident, o in objects.items():
    for key in ("fileRef", "productRef", "baseConfigurationReference", "buildConfigurationList"):
        check(key not in o or o[key] in objects, f"{ident}: {key} points nowhere")
    for key in ("children", "files", "buildPhases", "buildConfigurations"):
        for child in o.get(key, []):
            check(child in objects, f"{ident}: {key} has {child}, which doesn't exist")
    if o["isa"] != "PBXFileReference" or o["sourceTree"] != "<group>":
        continue
    parts, at = [o["path"]], parents.get(ident)
    while at:
        parts.insert(0, objects[at].get("path", ""))
        at = parents.get(at)
    path = Path(*[p for p in parts if p])
    generated = "ephemeral" in path.parts or path.name == "Generated.xcconfig" or path.stem == "GeneratedPluginRegistrant"
    check(generated or (ios / path).exists(), f"the project names {path}, which doesn't exist")

# Info.plist
info = plist("Runner/Info.plist")
check(info["CFBundleDisplayName"] == "VoicePlatform", "wrong display name")
modes = ["audio", "fetch", "remote-notification", "voip"]
check(info["UIBackgroundModes"] == modes, f"background modes aren't {', '.join(modes)}")
# EngineRefresh.identifier: iOS ends an app that registers one not listed here.
check(
    info["BGTaskSchedulerPermittedIdentifiers"] == [f"{BUNDLE_ID}.renew-registration"],
    "the background task isn't permitted",
)
check(info["UISupportedInterfaceOrientations"] == ["UIInterfaceOrientationPortrait"], "phones aren't portrait only")
ipad = [k for k in info if k.endswith("~ipad")]
check(not ipad, f"Info.plist has iPad settings: {', '.join(ipad)}")
check(info["FlutterDeepLinkingEnabled"] is False, "Flutter would route links itself; app_links reads them")
# permission_handler compiles in exactly the permissions that have a string here.
usage = {k for k in info if k.endswith("UsageDescription")}
expected = {f"NS{n}UsageDescription" for n in ("Camera", "Contacts", "FaceID", "Microphone")}
check(usage == expected, f"usage strings differ from the expected four: {sorted(usage ^ expected)}")
for key in usage:
    check(len(info[key]) > 20, f"{key} says too little")

# Entitlements
release, debug = plist("Runner/Runner.entitlements"), plist("Runner/RunnerDebug.entitlements")
domains = "com.apple.developer.associated-domains"
check(release[domains] == [DOMAIN], "wrong associated domains in release")
check(debug[domains] == [DOMAIN + "?mode=developer"], "wrong associated domains in debug")
check("aps-environment" in release and "aps-environment" in debug, "no push entitlement")

# Privacy manifest
privacy = plist("Runner/PrivacyInfo.xcprivacy")
check(privacy["NSPrivacyTracking"] is False, "the privacy manifest says the app tracks")
check(privacy["NSPrivacyCollectedDataTypes"], "the privacy manifest lists no data")

# What our own Swift uses of Apple's list of APIs that need a reason. App Store
# Connect refuses an upload that leaves one out.
declared = {entry["NSPrivacyAccessedAPIType"].removeprefix("NSPrivacyAccessedAPICategory")
            for entry in privacy["NSPrivacyAccessedAPITypes"]}
NEEDS_REASON = {
    "SystemBootTime": r"\bsystemUptime\b|\bmach_absolute_time\b",
    "FileTimestamp": r"\b(creation|modification|contentModification)Date(Key)?\b|\battributesOfItem\b|\b[fl]?stat\(",
    "DiskSpace": r"\bvolume(Available|Total)Capacity|\bsystem(Free)?Size\b|\bstatv?fs\(",
    "UserDefaults": r"\bUserDefaults\b",
    "ActiveKeyboards": r"\bactiveInputModes\b",
}
ours = [f for folder in (ios / "Runner", root / "packages/vp_linphone/ios/vp_linphone/Sources")
        for f in folder.rglob("*.swift") if "linphonesw" not in f.parts]
for category, pattern in NEEDS_REASON.items():
    users = [f.name for f in ours if re.search(pattern, f.read_text())]
    check(not users or category in declared,
          f"the privacy manifest lacks {category}, which {', '.join(users)} uses")

# Icons: the right size, and no alpha channel (PNG colour type 2 is RGB)
icons = ios / "Runner/Assets.xcassets/AppIcon.appiconset"
for image in json.loads((icons / "Contents.json").read_text())["images"]:
    head = (icons / image["filename"]).read_bytes()[:26]
    width, height, _, colour = struct.unpack(">IIBB", head[16:26])
    size = round(float(image["size"].split("x")[0]) * int(image["scale"].rstrip("x")))
    check(width == height == size, f"{image['filename']} is {width} x {height}, not {size}")
    check(colour == 2, f"{image['filename']} isn't plain RGB")

# The system call screen's icon: 40 points square, with an alpha channel (type 6)
callkit = ios / "Runner/Assets.xcassets/CallKitIcon.imageset"
contents = json.loads((callkit / "Contents.json").read_text())
check(contents["properties"]["template-rendering-intent"] == "template", "CallKitIcon isn't a template")
check([i["scale"] for i in contents["images"]] == ["1x", "2x", "3x"], "CallKitIcon lacks a scale")
for image in contents["images"]:
    head = (callkit / image["filename"]).read_bytes()[:26]
    width, height, _, colour = struct.unpack(">IIBB", head[16:26])
    check(width == height == 40 * int(image["scale"][0]), f"{image['filename']} is {width} x {height}")
    check(colour == 6, f"{image['filename']} has no alpha channel")

# This repo is public
tracked = subprocess.run(
    ["git", "-C", str(root), "ls-files", "-z", "ios", "tool/ios", "packages/vp_linphone/ios"],
    capture_output=True, check=True,
).stdout.decode().split("\0")
check("ios/Flutter/Signing.local.xcconfig" not in tracked, "the local signing file is tracked by git")
for name in filter(None, tracked):
    if Path(name).suffix in {".png", ".swift"} or not (root / name).is_file():
        continue
    text = (root / name).read_text(errors="replace")
    team = re.search(r"DEVELOPMENT_TEAM[ \t]*=[ \t]*\"?[A-Z0-9]{10}\b", text)
    check(not team, f"{name} holds a Team ID")
    # A target's xcconfig would win over the project's own settings.
    check(not re.search(rf"({'|'.join(NOT_ON)})[ \t]*=[ \t]*\"?YES", text), f"{name} adds the Mac or Vision Pro")
    private = re.search(r"\b(10\.\d+|192\.168|172\.(1[6-9]|2\d|3[01]))\.\d+\.\d+\b", text)
    check(not private, f"{name} holds a private address")

for problem in problems:
    print(f"  {problem}")
print("iOS project: " + (f"{len(problems)} problem(s)" if problems else "all checks passed"))
sys.exit(1 if problems else 0)
