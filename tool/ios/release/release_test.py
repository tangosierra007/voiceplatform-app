#!/usr/bin/env python3
"""Tests device.sh and testflight.sh with made-up Apple and Flutter tools.

    python3 tool/ios/release/release_test.py

Runs on Linux or a Mac. The made-up tools write down how they were called and make
a made-up app. What the real tools do with the same arguments only a Mac can show.
"""
import base64
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
from fake_tools import FRAMEWORKS, TEAM, UDID, phone

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
KEY_ID = "KEYID67890"
ISSUER = "11111111-2222-3333-4444-555555555555"
SECRET = "never-print-this-key"
DSN = "https://public@crash.example.test/1"
API = "https://api.example.test/app/v1"


# ---- The tests

class ReleaseTest(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.dir)
        self.repo, self.home = self.dir / "repo", self.dir / "home"
        self.releases = self.home / "VoicePlatformReleases/ios"
        for path in ("pubspec.yaml", "ios/Runner/Runner.entitlements", "ios/Runner/Info.plist",
                     "ios/Flutter/Signing.xcconfig", "tool/ios/dial_list.sh",
                     "packages/vp_linphone/ios/vp_linphone/Package.swift", ".gitignore", "ios/.gitignore",
                     *(f"tool/ios/release/{n}" for n in ("common.sh", "device.sh", "testflight.sh", "release_tool.py"))):
            (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / path, self.repo / path)
        # The real one reads the whole Xcode project. It has its own run in build_check.sh.
        (self.repo / "tool/ios/check_project.py").write_text("print('iOS project: all checks passed')\n")
        # An empty folder isn't in git, so each has a file.
        for package in ("call_engine", "vp_linphone"):
            (self.repo / f"packages/{package}/pubspec.yaml").parent.mkdir(parents=True, exist_ok=True)
            (self.repo / f"packages/{package}/pubspec.yaml").write_text("name: x\n")
        self.git("init", "-q")
        self.commit()
        self.home.mkdir()
        bin_dir = self.dir / "bin"
        bin_dir.mkdir()
        for name in ("uname", "flutter", "dart", "xcodebuild", "xcrun", "codesign", "curl"):
            (bin_dir / name).write_text(f"#!/bin/sh\nexec '{sys.executable}' -S -E '{HERE / 'fake_tools.py'}' {name} \"$@\"\n")
            (bin_dir / name).chmod(0o755)
        self.calls_file = self.dir / "calls"
        self.env = {"PATH": f"{bin_dir}:{os.environ['PATH']}", "HOME": str(self.home), "VP_API_BASE": API,
                    "FAKE_CALLS": str(self.calls_file), "VP_APPLE_TEAM_ID": TEAM}
        self.output = ""

    def git(self, *args):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.test", *args],
                       cwd=self.repo, check=True, capture_output=True)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", "x")

    def run_script(self, script, *args, fake=None, env=None):
        full = {**self.env, "FAKE": json.dumps(fake or {}), **(env or {})}
        done = subprocess.run(["bash", str(self.repo / "tool/ios/release" / script), *args], text=True,
                              env={k: v for k, v in full.items() if v is not None},
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=self.dir, timeout=60)
        self.output += done.stdout
        return done

    def passes(self, *args, **more):
        done = self.run_script(*args, **more)
        self.assertEqual(done.returncode, 0, done.stdout)
        return done.stdout

    def refuses(self, why, *args, **more):
        done = self.run_script(*args, **more)
        self.assertNotEqual(done.returncode, 0, done.stdout)
        self.assertIn(why, done.stdout)
        return done.stdout

    def calls(self, name, *start):
        if not self.calls_file.exists():
            return []
        every = [json.loads(line) for line in self.calls_file.read_text().splitlines()]
        return [c for c in every if c[: 1 + len(start)] == [name, *start]]

    def use_key(self, folder=None, name=f"AuthKey_{KEY_ID}.p8", mode=0o600):
        path = (folder or self.home) / name
        # The header is put together here, so that no secret scanner takes this file for a key.
        header = "-----BEGIN {} {}-----".format("PRIVATE", "KEY")
        path.write_text(f"{header}\n{SECRET}\n")
        path.chmod(mode)
        self.env.update(VP_ASC_KEY_PATH=str(path), VP_ASC_KEY_ID=KEY_ID, VP_ASC_ISSUER_ID=ISSUER)

    def prepare(self, **more):
        out = self.passes("testflight.sh", "prepare", **more)
        self.version, self.build = re.search(r"Ready, not uploaded: VoicePlatform (\S+) \((\S+)\)", out).groups()
        return self.releases / f"{self.version}-{self.build}"

    def approve(self, folder, text=None):
        (folder / "approval.txt").write_text(
            (text or f"I approve uploading VoicePlatform {self.version} ({self.build}) to TestFlight") + "\n")

    def nothing_leaked(self, *values):
        logs = "".join(p.read_text(errors="replace") for d in (self.repo / "build", self.releases)
                       for p in d.rglob("*.log"))
        for value in (TEAM, TEAM[::-1], SECRET, "Some Person", "someone@example.test", *values):
            self.assertNotIn(value, self.output)
            self.assertNotIn(value, logs)
        self.assertEqual(subprocess.run(["git", "status", "--porcelain"], cwd=self.repo, text=True,
                                        capture_output=True).stdout, "")

    # Before the archive

    def test_check_passes_and_builds_nothing(self):
        self.passes("testflight.sh", "check")
        self.assertEqual(self.calls("xcodebuild", "archive"), [])
        self.assertEqual(list(self.releases.iterdir()), [])

    def refused_before_archive(self, why, **more):
        before = len(self.calls("xcodebuild", "archive"))
        self.refuses(why, "testflight.sh", "prepare", **more)
        self.assertEqual(len(self.calls("xcodebuild", "archive")), before)

    def test_refuses_an_untidy_tree(self):
        (self.repo / "stray.txt").write_text("x")
        self.refused_before_archive("FAIL  Nothing uncommitted")

    def test_refuses_when_flutter_changes_the_project(self):
        self.refused_before_archive("FAIL  Still nothing uncommitted", fake={"flutter_changes_project": True})

    def test_refuses_debug_only_settings(self):
        self.refused_before_archive("VP_TEST_CA_B64 is set", env={"VP_TEST_CA_B64": "eA=="})
        self.refused_before_archive("VP_DIAL_ONLY is set", env={"VP_DIAL_ONLY": "202"})
        self.refused_before_archive("the define VP_DIAL_ONLY isn't allowed", fake={"defines": ["VP_DIAL_ONLY=202"]})
        self.refused_before_archive("VP_ENGINE is set", env={"VP_ENGINE": "fake"})
        self.refused_before_archive("FLUTTER_XCODE_ARCHS", env={"FLUTTER_XCODE_ARCHS": "x"})
        self.refused_before_archive("the define VP_TEST_CA_B64 isn't allowed", fake={"defines": ["VP_TEST_CA_B64=eA=="]})
        self.refused_before_archive("XCODE_XCCONFIG_FILE is set", env={"XCODE_XCCONFIG_FILE": "/x"})

    def test_refuses_a_wrong_server(self):
        self.refused_before_archive("VP_API_BASE isn't set", env={"VP_API_BASE": None})
        for address in ("http://api.example.test/app/v1", "https://api.example.test/", "https://<host>/app/v1",
                        "https://sam:secret@api.example.test/app/v1"):
            out = self.refuses("VP_API_BASE must be", "testflight.sh", "check", env={"VP_API_BASE": address})
            self.assertNotIn(address, out)

    def listed(self, out, title):
        lines = out.split(title + "\n")[1].split("\n\n")[0].splitlines()
        return [line[4:] for line in lines if line.startswith("  - ")]

    def test_one_run_lists_everything_that_is_missing(self):
        self.git("tag", "v99.0.0")
        (self.repo / "stray.txt").write_text("x")
        out = self.refuses("so nothing was built", "testflight.sh", "check", fake={"flutter": "3.48.0"},
                           env={"VP_API_BASE": None, "VP_APPLE_TEAM_ID": None, "VP_ASC_KEY_ID": KEY_ID,
                                "VP_ENGINE": "fake", "VP_IOS_BUILD_FLOOR": "312"})
        items = self.listed(out, "Missing before this build can be uploaded:")
        for start in ("Version: 1.0.", "Build number: 312 isn't", "Server address: VP_API_BASE isn't set",
                      "Team ID: no Team ID", "Signing in: an API key needs all three",
                      "This Mac's tools: Flutter isn't", "Nothing uncommitted: failed", "No test settings: VP_ENGINE"):
            self.assertEqual(len([i for i in items if i.startswith(start)]), 1, (start, items))
        self.assertEqual(len(items), 8, items)
        self.assertEqual(len(self.listed(out, "Not checked:")), 1)
        self.assertNotIn(KEY_ID, out)

    def test_check_says_what_it_can_without_a_mac_or_a_network(self):
        out = self.refuses("check(s) failed", "testflight.sh", "check",
                           fake={"uname": "Linux", "config": None})
        self.assertEqual(self.listed(out, "Missing before this build can be uploaded:"),
                         ["This Mac's tools: this needs a Mac"])
        self.assertIn("build settings", self.listed(out, "Not checked:")[0])
        for name in ("Version", "Build number", "Server address", "Team ID", "Project files", "Phone numbers"):
            self.assertIn(f"PASS  {name}\n", out)
        self.assertEqual(self.calls("flutter") + self.calls("xcodebuild") + self.calls("xcrun"), [])

    def test_a_failed_fetch_of_packages_leaves_the_rest_unchecked(self):
        out = self.refuses("FAIL  Packages", "testflight.sh", "check", fake={"pub_get": 1})
        self.assertIn("Analyzer and build settings: needs the packages", self.listed(out, "Not checked:")[0])

    def test_check_names_what_only_a_person_can_see(self):
        title = "For a person, because no script can see it:"
        out = self.passes("testflight.sh", "check")
        self.assertEqual(len(self.listed(out, title)), 3)
        self.assertNotIn("Missing before", out)
        self.use_key()
        self.assertEqual(len(self.listed(self.passes("testflight.sh", "check"), title)), 2)

    def test_the_version_and_build_number_can_be_given(self):
        out = self.passes("testflight.sh", "prepare", "7.1.0")
        build = re.search(r"Ready, not uploaded: VoicePlatform 7\.1\.0 \((\S+)\)", out)[1]
        day = build.rpartition(".")[0]
        self.passes("testflight.sh", "prepare", "7.1.0", f"{day}.5")
        self.assertTrue((self.releases / f"7.1.0-{day}.5/ready.json").is_file())
        flags = self.calls("flutter", "build", "ios")[-1]
        self.assertIn("--build-name=7.1.0", flags)
        self.assertIn(f"--build-number={day}.5", flags)
        for number in (f"{day}.5", f"{day}.4"):
            self.refuses("isn't higher than the last build", "testflight.sh", "prepare", "7.1.0", number)
        self.refuses("7.0.9 is lower than 7.1.0, an iPhone build made here", "testflight.sh", "prepare", "7.0.9")
        # The one in pubspec.yaml is now behind too.
        self.refuses("an iPhone build made here", "testflight.sh", "check")
        self.passes("testflight.sh", "external", "check", "7.1.0", f"{day}.6")
        self.refuses("testflight.sh check", "testflight.sh", "check", "7.1.0", f"{day}.6", "more")
        self.assertEqual(self.git_status(), "")

    def git_status(self):
        return subprocess.run(["git", "status", "--porcelain"], cwd=self.repo, text=True, capture_output=True).stdout

    def test_the_version_rule(self):
        pubspec = self.dir / "pubspec.yaml"
        pubspec.write_text("version: 1.0.7+8\n")

        def version(given="", released=""):
            return subprocess.run([sys.executable, HERE / "release_tool.py", "version", pubspec, f"--given={given}",
                                   f"--releases={self.dir}", f"--released={released}"], capture_output=True, text=True)

        self.assertEqual(version().stdout, "1.0.7\n")
        self.assertEqual(version(released="v1.0.7\nv1.0.6").stdout, "1.0.7\n")
        # As numbers, and only tags of ours.
        self.assertIn("1.0.9 is lower than 1.0.10, Android's release tag v1.0.10",
                      version("1.0.9", "v1.0.9\nv1.0.10\nv2-draft\nlab-build").stderr)
        self.assertIn("lower than 1.0.8", version(released="v1.0.8").stderr)
        self.assertEqual(version("1.0.10", "v1.0.10").stdout, "1.0.10\n")
        self.assertIn("lower than 1.0.7, the one in pubspec.yaml", version("1.0.6").stderr)
        for bad in ("1.0", "v1.0.9", "1.0.09", "1.0.9+3", "../1"):
            self.assertIn("isn't a version", version(bad).stderr)

    def test_warns_of_a_version_the_platform_would_turn_off(self):
        version = re.search(r"^version: (\S+?)\+", (ROOT / "pubspec.yaml").read_text(), re.M)[1]
        out = self.passes("testflight.sh", "check")
        self.assertIn("ok    The platform's minimum for iPhone is 1.0.0", out)
        call = self.calls("curl")[0]
        self.assertEqual(call[-1], API + "/config?platform=ios")
        self.assertIn(f"X-VP-App: ios/{version}", call)
        for config, words in (
                ({"minimumVersion": "99.0.0", "recommendedVersion": "99.0.0"},
                 f"WARN  {version} is below the platform's minimum for iPhone, 99.0.0"),
                ({"minimumVersion": version, "recommendedVersion": "99.0.0"},
                 f"WARN  {version} is below the version the platform recommends"),
                *((bad, "WARN  The platform didn't say which version iPhones need")
                  for bad in (None, "<html>", "[]", {"minimumVersion": None}, {}))):
            out = self.passes("testflight.sh", "check", fake={"config": config})
            self.assertIn(words, out)
            self.assertIn("Every check passed", out)

    def test_the_warning_is_beside_what_the_owner_approves(self):
        out = self.passes("testflight.sh", "prepare",
                          fake={"config": {"minimumVersion": "99.0.0", "recommendedVersion": "99.0.0"}})
        self.assertIn("is below the platform's minimum", out.split("Ready, not uploaded")[1])
        out = self.passes("testflight.sh", "prepare")
        self.assertNotIn("minimum", out.split("Ready, not uploaded")[1])

    def test_versions_are_compared_as_numbers(self):
        file = self.dir / "config.json"
        file.write_text(json.dumps({"minimumVersion": "1.0.10", "recommendedVersion": "1.0.10"}))
        for version, word in (("1.0.9", "WARN"), ("1.0.10", "ok"), ("1.1.0", "ok")):
            out = subprocess.run([sys.executable, str(HERE / "release_tool.py"), "minimum", str(file), version],
                                 text=True, capture_output=True, check=True).stdout
            self.assertTrue(out.startswith(word), out)

    def test_refuses_failed_checks(self):
        self.refused_before_archive("FAIL  Analyzer", fake={"analyze": 1})
        self.refused_before_archive("FAIL  Phone numbers", fake={"phone_numbers": 1})
        self.refused_before_archive("Flutter isn't", fake={"flutter": "3.48.0"})
        self.refused_before_archive("this needs a Mac", fake={"uname": "Linux"})
        self.refused_before_archive("doesn't know testFlightInternalTestingOnly",
                                    fake={"help": "app-store-connect"})

    def test_refuses_the_wrong_frameworks_in_the_source(self):
        package = self.repo / "packages/vp_linphone/ios/vp_linphone/Package.swift"
        text, checksum = package.read_text(), "0" * 64
        for name in ("msamr", "mscodec2", "msopenh264", "linphonetester", "bctoolbox-tester"):
            package.write_text(text.replace('  ("bctoolbox",', f'  ("{name}", "{checksum}"),\n  ("bctoolbox",'))
            self.commit()
            self.refused_before_archive(f"Package.swift pins {name}")
        package.write_text(re.sub(r'  \("bctoolbox-ios".*\n', "", text))
        self.commit()
        self.refused_before_archive("doesn't pin bctoolbox-ios")

    def test_refuses_no_push_entitlement(self):
        file = self.repo / "ios/Runner/Runner.entitlements"
        file.write_text(file.read_text().replace("aps-environment", "something-else"))
        self.commit()
        self.refused_before_archive("has no aps-environment")

    # The Team ID and signing in

    def test_team_id_from_the_untracked_file(self):
        file = self.repo / "ios/Flutter/Signing.local.xcconfig"
        self.refused_before_archive("no Team ID", env={"VP_APPLE_TEAM_ID": None})
        file.write_text(f"// ours\nDEVELOPMENT_TEAM = {TEAM}\n")
        self.prepare(env={"VP_APPLE_TEAM_ID": None})
        self.nothing_leaked()
        self.git("add", "-f", str(file))
        self.git("commit", "-qm", "oops")
        self.refused_before_archive("git tracks Signing.local.xcconfig", env={"VP_APPLE_TEAM_ID": None})

    def test_settings_file(self):
        folder = self.home / ".voiceplatform"
        folder.mkdir()
        file = folder / "ios-release.conf"
        file.write_text(f"# Sam's Mac\nVP_APPLE_TEAM_ID={TEAM}\nVP_API_BASE={API}")
        self.passes("testflight.sh", "check", env={"VP_APPLE_TEAM_ID": None, "VP_API_BASE": None})
        file.write_text("PATH=/tmp\n")
        self.refuses("isn't one of our settings", "testflight.sh", "check")

    def test_key_sign_in(self):
        self.use_key()
        self.prepare(env={"SENTRY_DSN": DSN})
        for call in (self.calls("xcodebuild", "archive")[0], self.calls("xcodebuild", "-exportArchive")[0]):
            self.assertIn("-allowProvisioningUpdates", call)
            for flag, value in (("-authenticationKeyPath", self.env["VP_ASC_KEY_PATH"]),
                                ("-authenticationKeyID", KEY_ID), ("-authenticationKeyIssuerID", ISSUER)):
                self.assertEqual(call[call.index(flag) + 1], value)
        self.assertEqual(len(self.calls("xcrun", "altool", "--validate-app")), 1)
        self.nothing_leaked(KEY_ID, ISSUER, self.env["VP_ASC_KEY_PATH"], DSN)

    def test_account_sign_in(self):
        self.prepare()
        self.assertNotIn("-authenticationKeyPath", self.calls("xcodebuild", "archive")[0])
        self.assertIn("-allowProvisioningUpdates", self.calls("xcodebuild", "archive")[0])
        self.nothing_leaked()

    def test_with_an_account_apple_is_not_asked_before_the_approval(self):
        said = self.passes("testflight.sh", "prepare")
        self.assertIn("Apple hasn't checked this build", said)
        self.assertNotIn("Apple's validation", said)
        self.assertEqual([c[1]["destination"] for c in self.calls("export-options")], ["export"])
        self.assertEqual(self.calls("xcrun", "altool"), [])
        self.use_key()
        said = self.passes("testflight.sh", "prepare")
        self.assertIn("PASS  Apple's validation", said)
        self.assertNotIn("hasn't checked", said)

    def test_refuses_a_badly_kept_key(self):
        self.use_key(mode=0o644)
        self.refused_before_archive("other people on this Mac can read")
        self.use_key(name="key.p8")
        self.refused_before_archive("must keep Apple's name")
        self.use_key(folder=self.repo)
        self.refused_before_archive("inside the repo")
        self.refused_before_archive("full path", env={"VP_ASC_KEY_PATH": f"AuthKey_{KEY_ID}.p8"})
        self.refused_before_archive("needs all three", env={"VP_ASC_ISSUER_ID": None})

    # The archive and the export

    def test_prepare_makes_an_internal_only_build_and_uploads_nothing(self):
        folder = self.prepare()
        exported = self.calls("export-options")[0][1]
        self.assertEqual(exported, {"method": "app-store-connect", "destination": "export", "signingStyle": "automatic",
                                    "testFlightInternalTestingOnly": True, "manageAppVersionAndBuildNumber": False,
                                    "uploadSymbols": False})
        self.assertNotIn("upload", [c[1].get("destination") for c in self.calls("export-options")])
        self.assertTrue((folder / "Runner.xcarchive/dSYMs/App.framework.dSYM").is_dir())
        self.assertFalse((folder / "approval.txt").exists())

    def not_ready(self, why, fake):
        self.refuses(why, "testflight.sh", "prepare", fake=fake)
        self.assertEqual(list(self.releases.glob("*/ready.json")), [])

    def test_refuses_a_wrong_app(self):
        self.not_ready("msopenh264.framework is in the app", {"frameworks": [*FRAMEWORKS, "msopenh264"]})
        self.not_ready("bctoolbox-ios.framework isn't in the app", {"frameworks": ["App", "Flutter"]})
        self.not_ready("Info.plist has VPTestCa", {"info": {"VPTestCa": "x"}})
        self.not_ready("Info.plist has VPDialOnly", {"info": {"VPDialOnly": "202"}})
        self.not_ready("NSLocalNetworkUsageDescription", {"info": {"NSLocalNetworkUsageDescription": "x"}})
        self.not_ready("CFBundleVersion is 1", {"info": {"CFBundleVersion": "1"}})
        self.not_ready("no debug symbols for App", {"dsyms": ["Runner.app", "Flutter.framework"]})
        self.assertEqual(self.calls("export-options"), [])

    def test_refuses_an_export_that_is_not_for_production_push(self):
        self.not_ready("push entitlement is development", {"signed": {"aps-environment": "development"}})
        self.not_ready("get-task-allow", {"signed": {"get-task-allow": True}})

    def test_refuses_when_apple_says_no(self):
        self.not_ready("the export failed", {"export_fails": ["export"]})
        self.use_key()
        self.not_ready("FAIL  Apple's validation", {"altool": 1})

    def test_build_numbers_rise(self):
        first, second = self.prepare(), self.prepare()
        self.assertRegex(first.name, r"^\d+\.\d+\.\d+-\d{4}\.\d{1,2}\.1$")
        self.assertRegex(second.name, r"\.2$")
        # A failed build uses its number up.
        self.refuses("the archive isn't fit", "testflight.sh", "prepare", fake={"dsyms": []})
        self.assertRegex(self.prepare().name, r"\.4$")

    def next_build(self, today, *made, floor="", given=""):
        folder = Path(tempfile.mkdtemp(dir=self.dir))
        for name in made:
            (folder / name).mkdir()
        return subprocess.run([sys.executable, HERE / "release_tool.py", "next-build", folder, "--today", today,
                               "--floor", floor, "--given", given], capture_output=True, text=True)

    def test_the_build_number_rule(self):
        self.assertEqual(self.next_build("2026-12-22").stdout, "2612.22.1\n")
        self.assertEqual(self.next_build("2026-12-22", "1.0.7-2612.22.9").stdout, "2612.22.10\n")
        self.assertEqual(self.next_build("2027-01-05", "1.0.7-2612.31.4").stdout, "2701.5.1\n")
        # A new version doesn't start the count again.
        self.assertEqual(self.next_build("2026-12-22", "1.0.7-2612.22.1", "1.1.0-2612.22.2").stdout, "2612.22.3\n")
        self.assertEqual(self.next_build("2026-12-22", floor="2612.22.6").stdout, "2612.22.7\n")
        self.assertIn("later than today", self.next_build("2026-12-22", "1.0.7-2612.23.1").stderr)
        self.assertEqual(self.next_build("2026-12-23", "1.0.7-2612.22.3", given="2612.22.4").stdout, "2612.22.4\n")
        for given, why in (("2612.22.3", "isn't higher"), ("2612.21.9", "isn't higher"), ("2612.24.1", "later than today"),
                           ("2612.23.0", "counts from 1"), ("2612.23.01", "counts from 1"), ("9", "isn't a build number")):
            self.assertIn(why, self.next_build("2026-12-23", "1.0.7-2612.22.3", given=given).stderr)
        self.assertIn("isn't higher", self.next_build("2026-12-23", floor="2612.23.6", given="2612.23.6").stderr)
        # An Android versionCode isn't one of ours.
        self.assertIn("isn't a build number", self.next_build("2026-12-22", floor="312").stderr)

    # The upload

    def upload(self, **more):
        return self.passes("testflight.sh", "upload", self.version, self.build, **more)

    def refuses_upload(self, why, version=None, build=None, **more):
        before = len(self.calls("export-options"))
        self.refuses(why, "testflight.sh", "upload", version or self.version, build or self.build, **more)
        self.assertEqual(len(self.calls("export-options")), before)

    def test_upload_needs_approval_of_that_exact_build(self):
        first, first_build = self.prepare(), self.build
        self.refuses_upload("the owner hasn't approved")
        self.approve(first)
        second = self.prepare()
        self.refuses_upload("the owner hasn't approved")
        shutil.copy(first / "approval.txt", second / "approval.txt")
        self.refuses_upload("doesn't say exactly")
        for text in ("yes", f"I approve uploading VoicePlatform {self.version} (*) to TestFlight"):
            self.approve(second, text)
            self.refuses_upload("doesn't say exactly")
        self.refuses_upload("wasn't made here", build="2601.1.1")
        self.refuses_upload("isn't a build number", build="../x")
        self.refuses_upload("isn't a version", version="..")
        self.build = first_build
        self.upload()

    def test_upload_goes_to_internal_testflight_once(self):
        folder = self.prepare()
        self.approve(folder)
        self.upload()
        options = self.calls("export-options")[-1][1]
        self.assertEqual((options["destination"], options["testFlightInternalTestingOnly"],
                          options["manageAppVersionAndBuildNumber"]), ("upload", True, False))
        self.refuses_upload("already uploaded")
        self.nothing_leaked()

    def test_an_upload_never_goes_backwards(self):
        first, first_build = self.prepare(), self.build
        self.approve(first)
        self.approve(self.prepare())
        self.upload()
        self.build = first_build
        self.refuses_upload("would go backwards")

    def test_refuses_an_old_approval_or_a_changed_archive(self):
        folder = self.prepare()
        self.approve(folder)
        os.utime(folder / "approval.txt", (1, 1))
        self.refuses_upload("older than the build")
        self.approve(folder)
        (folder / "Runner.xcarchive/Products/Applications/Runner.app/Runner").write_text("changed")
        self.refuses_upload("the archive has changed")

    def test_a_failed_upload_is_not_noted_as_uploaded(self):
        folder = self.prepare()
        self.approve(folder)
        self.refuses("the upload failed", "testflight.sh", "upload", self.version, self.build,
                     fake={"export_fails": ["upload"]})
        self.assertFalse((folder / "uploaded.json").exists())
        self.upload()

    # People outside the company

    def prepare_external(self, **more):
        out = self.passes("testflight.sh", "external", "prepare", **more)
        self.version, self.build = re.search(r"Ready, not uploaded: VoicePlatform (\S+) \((\S+)\)", out).groups()
        self.lines = [line[2:] for line in out.splitlines() if line.startswith("  ")]
        return self.releases / f"{self.version}-{self.build}"

    def confirm(self, folder, *lines):
        (folder / "approval.txt").write_text("\n".join(lines) + "\n")

    def refuses_external(self, why, *send):
        before = len(self.calls("export-options"))
        out = self.refuses(why, "testflight.sh", "external", "upload", self.version, self.build, *send)
        self.assertEqual(len(self.calls("export-options")), before)
        return out

    def test_external_upload_needs_every_confirmation(self):
        folder = self.prepare_external()
        self.assertEqual([c[1].get("testFlightInternalTestingOnly") for c in self.calls("export-options")
                          if c[1]["method"] == "app-store-connect"], [False])
        self.assertFalse((folder / "approval.txt").exists())
        self.assertEqual(len(self.lines), 5)
        self.refuses_external("the owner hasn't approved", "--send")
        reasons = ("hasn't approved this build for people outside", "privacy policy page isn't confirmed",
                   "checklist isn't confirmed", "hasn't confirmed the emergency check tests",
                   "export wording isn't confirmed")
        for missing, why in enumerate(reasons):
            self.confirm(folder, *(line for n, line in enumerate(self.lines) if n != missing))
            out = self.refuses_external(why, "--send")
            self.assertEqual([r for r in reasons if r in out], [why])
        self.confirm(folder, "yes")
        out = self.refuses_external(reasons[0])
        self.assertEqual([r for r in reasons if r in out], list(reasons))
        # A line that is nearly right, one that takes another back, and the internal line.
        self.confirm(folder, *self.lines[:2], self.lines[2] + ", I think", *self.lines[3:])
        self.refuses_external("checklist isn't confirmed", "--send")
        self.confirm(folder, *self.lines, "but wait until I ring you")
        out = self.refuses_external("a person must read it", "--send")
        self.assertNotIn("ring you", out)
        self.approve(folder)
        self.refuses_external(reasons[0], "--send")
        self.assertFalse((folder / "uploaded.json").exists())

    def test_external_upload_is_a_dry_run_until_told_to_send(self):
        self.use_key()
        folder = self.prepare_external()
        self.confirm(folder, *reversed(self.lines))
        before = len(self.calls("export-options"))
        out = self.passes("testflight.sh", "external", "upload", self.version, self.build)
        self.assertIn("Dry run", out)
        self.assertEqual(len(self.calls("export-options")), before)
        self.assertFalse((folder / "uploaded.json").exists())
        for wrong in ("--sent", "yes"):
            self.refuses("--send", "testflight.sh", "external", "upload", self.version, self.build, wrong)
        self.assertEqual(len(self.calls("export-options")), before)
        self.passes("testflight.sh", "external", "upload", self.version, self.build, "--send")
        options = self.calls("export-options")[-1][1]
        self.assertEqual((options["destination"], options["testFlightInternalTestingOnly"],
                          options["manageAppVersionAndBuildNumber"]), ("upload", False, False))
        self.refuses_external("already uploaded", "--send")
        self.nothing_leaked(KEY_ID, ISSUER, self.env["VP_ASC_KEY_PATH"])

    def test_external_refuses_an_old_confirmation_or_a_changed_archive(self):
        folder = self.prepare_external()
        self.confirm(folder, *self.lines)
        os.utime(folder / "approval.txt", (1, 1))
        self.refuses_external("older than the build", "--send")
        self.confirm(folder, *self.lines)
        (folder / "Runner.xcarchive/Products/Applications/Runner.app/Runner").write_text("changed")
        self.refuses_external("the archive has changed", "--send")

    def test_the_two_kinds_of_build_cannot_be_swapped(self):
        folder = self.prepare_external()
        self.confirm(folder, *self.lines)
        self.refuses_upload("made for external testing only")
        self.refuses("--send", "testflight.sh", "upload", self.version, self.build, "--send")
        folder = self.prepare()
        self.approve(folder)
        self.refuses_external("made for internal testing only", "--send")
        # Calling an internal build external doesn't make it one: its tests never ran.
        ready = json.loads((folder / "ready.json").read_text())
        (folder / "ready.json").write_text(json.dumps({**ready, "external": True}))
        self.refuses_external("emergency check tests haven't passed", "--send")

    # The test error in Me. App Review could call it a hidden feature.
    def test_only_a_build_that_stays_inside_says_that_it_is_internal(self):
        internal = "--dart-define=VP_INTERNAL=true"
        built = lambda: self.calls("flutter", "build", "ios")[-1]
        self.prepare()
        self.assertIn(internal, built())
        self.passes("device.sh")
        self.assertIn(internal, built())
        self.prepare_external()
        self.assertEqual([a for a in built() if "VP_INTERNAL" in a or not a], [])
        before = len(self.calls("xcodebuild", "archive"))
        self.refuses("VP_INTERNAL is for internal builds", "testflight.sh", "external", "prepare",
                     fake={"defines": ["VP_INTERNAL=true"]})
        self.assertEqual(len(self.calls("xcodebuild", "archive")), before)

    def test_the_internal_define_is_the_one_the_app_reads(self):
        name = re.search(r"internalBuildDefine = '(\w+)'", (ROOT / "lib/diagnostics/diagnostics.dart").read_text())[1]
        self.assertIn(f'INTERNAL_DEFINE = "{name}"', (HERE / "release_tool.py").read_text())
        for script in ("testflight.sh", "device.sh"):
            self.assertIn(f"--dart-define={name}=true", (HERE / script).read_text())

    def test_external_needs_the_emergency_check_tests_on_this_commit(self):
        for fake in ({"failing_tests": ["test/emergency"]}, {"failing_tests": ["test/emergency_rule_test.dart"]},
                     {"failing_tests": ["test/engine_test.dart"]}, {"swift": 1}, {"swift_suites": []},
                     {"swift_suites": ["EmergencyNumbersTests"]},
                     {"swift_suites": ["EmergencyNumbersTests", "EmergencyGateTests"]},
                     {"swift_says": "x.swift:10: Tests.testX : Test skipped: known fault"},
                     {"flutter_test_says": "00:07 +34 ~1: All tests passed!"}):
            with self.subTest(fake=fake):
                self.refuses("FAIL  Emergency check tests", "testflight.sh", "external", "check", fake=fake)
        self.assertEqual(self.calls("xcodebuild", "archive"), [])
        folder = self.prepare_external()
        commit = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.repo, capture_output=True, text=True).stdout.strip()
        self.assertIn(f"The emergency check tests passed on commit {commit}", self.lines)
        self.confirm(folder, *self.lines)
        ready = json.loads((folder / "ready.json").read_text())
        for tests in (None, "", "0" * 40):
            (folder / "ready.json").write_text(json.dumps({**ready, "emergency_tests": tests}))
            self.refuses_external("emergency check tests haven't passed", "--send")

    def test_ready_refuses_an_external_build_without_the_tests(self):
        done = subprocess.run([sys.executable, HERE / "release_tool.py", "ready", self.dir, "1.0.0", "2612.22.1", "abc",
                               "off", "--external"], capture_output=True, text=True)
        self.assertIn("emergency check tests haven't passed", done.stderr)
        self.assertFalse((self.dir / "ready.json").exists())

    def test_refuses_a_commit_made_during_the_checks(self):
        self.refused_before_archive("another commit is checked out", fake={"flutter_commits": True})

    def test_the_privacy_page_is_the_one_the_app_links_to(self):
        link = re.search(r"'(https://[^']+)'", (ROOT / "lib/widgets/privacy_link.dart").read_text())[1]
        self.assertIn(f'PRIVACY_POLICY = "{link}"', (HERE / "release_tool.py").read_text())

    def test_the_releases_folder_stays_out_of_the_repo(self):
        self.refuses("inside the repo", "testflight.sh", "check", env={"VP_IOS_RELEASES": str(self.repo / "out")})

    # The phone

    def app_log(self):
        return next((self.repo / "build/ios_device").glob("*/app.log")).read_text()

    def test_device_build_is_installed_started_and_logged(self):
        self.use_key()
        self.passes("device.sh")
        build = self.calls("xcodebuild", "build")[0]
        self.assertEqual(build[build.index("-destination") + 1], f"id={UDID}")
        for flag in ("-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "-authenticationKeyPath"):
            self.assertIn(flag, build)
        self.assertEqual(len(self.calls("xcrun", "devicectl", "device", "install", "app")), 1)
        launch = self.calls("xcrun", "devicectl", "device", "process", "launch")[0]
        self.assertEqual(launch[-1], "au.com.voiceplatform.app")
        self.assertIn("--console", launch)
        self.assertEqual(self.app_log(), "registered for <team>.au.com.voiceplatform.app on <phone>\n")
        self.nothing_leaked(UDID, KEY_ID, ISSUER)

    def test_the_log_stops_after_the_time_given(self):
        start = time.monotonic()
        self.passes("device.sh", "--seconds", "2", fake={"app_stays_open": True})
        self.assertLess(time.monotonic() - start, 20)
        self.assertIn("the last line", self.app_log())

    def test_debug_goes_through_flutter_run(self):
        self.passes("device.sh", "--mode", "debug", "--define", "VP_TEST_CA_B64=eA==")
        self.assertIn("--use-application-binary", self.calls("flutter", "run")[0])
        self.assertEqual(self.calls("xcrun", "devicectl", "device", "install", "app"), [])
        self.assertIn("hello from debug", self.app_log())

    # Swift in debug has the recorder. Dart in debug would need a debugger, and with
    # one iOS doesn't check pushes. --console could hold the app too, so no start.
    def test_a_push_proof_build_is_installed_and_not_started(self):
        out = self.passes("device.sh", "--mode", "push-proof", "--define", "VP_TEST_CA_B64=eA==")
        self.assertIn("push_proof.py start", out)
        self.assertIn("--debug", self.calls("flutter", "build", "ios")[0])
        build = self.calls("xcodebuild", "build")[0]
        self.assertEqual(build[build.index("-configuration") + 1], "Debug")
        self.assertIn("FLUTTER_BUILD_MODE=profile", build)
        self.assertEqual(len(self.calls("xcrun", "devicectl", "device", "install", "app")), 1)
        self.assertEqual(self.calls("xcrun", "devicectl", "device", "process", "launch"), [])
        self.assertEqual(self.calls("flutter", "run"), [])
        self.refuses("sends no push token", "device.sh", "--mode", "push-proof", "--define", "VP_DIAL_ONLY=*43")
        self.passes("device.sh")
        self.assertNotIn("FLUTTER_BUILD_MODE=profile", self.calls("xcodebuild", "build")[-1])
        self.assertIn("--release", self.calls("flutter", "build", "ios")[-1])

    # A build can be got ready while somebody is on a call on the iPhone.
    def test_no_install_only_builds(self):
        lab = ("--define", "VP_DIAL_ONLY=*43,202")
        for mode in ("release", "profile", "debug", "push-proof"):
            out = self.passes("device.sh", "--no-install", "--mode", mode, fake={"devices": []})
            self.assertIn("Built, and not installed: ", out)
            app = Path(re.search(r"not installed: (.+)", out)[1])
            self.assertTrue((app / "Info.plist").is_file(), app)
            build = self.calls("xcodebuild", "build")[-1]
            self.assertEqual(build[build.index("-destination") + 1], "generic/platform=iOS")
        self.assertEqual(self.calls("xcrun", "devicectl"), [], "the iPhone isn't even looked for")
        self.assertEqual(self.calls("flutter", "run"), [])
        # Last on the line too, and with every check of the built app.
        out = self.passes("device.sh", "--mode", "debug", *lab, "--no-install", fake={"info": {"VPDialOnly": "*43,202"}})
        self.assertIn("calls only *43,202", out)
        self.refuses("could call anyone", "device.sh", "--mode", "debug", *lab, "--no-install")
        self.refuses("the build failed", "device.sh", "--no-install", fake={"build": 65})
        for option in (("--device", "Test phone"), ("--seconds", "5")):
            self.refuses("--no-install uses no iPhone", "device.sh", "--no-install", *option)
        self.nothing_leaked(UDID)

    def test_a_lab_build_calls_only_its_list(self):
        lab = ("--define", "VP_DIAL_ONLY=*43,202")
        for mode in ("debug", "profile"):
            out = self.passes("device.sh", "--mode", mode, *lab, fake={"info": {"VPDialOnly": "*43,202"}})
            self.assertIn("calls only *43,202", out)
            self.assertIn("--dart-define=VP_DIAL_ONLY=*43,202", self.calls("flutter", "build", "ios")[-1])
        self.refuses("never for a release build", "device.sh", *lab)
        self.refuses("could call anyone", "device.sh", "--mode", "debug", *lab)
        self.refuses("could call anyone", "device.sh", "--mode", "debug", *lab, fake={"info": {"VPDialOnly": "201"}})
        for bad in ("VP_DIAL_ONLY=", "VP_DIAL_ONLY", "VP_DIAL_ONLY=*43 202", "VP_DIAL_ONLY=all"):
            self.refuses("takes numbers", "device.sh", "--mode", "debug", "--define", bad)
        for bad in ("*43,201", "202,000", "112", "0355501234", "*43,,999999", "1831202"):
            self.refuses("no lab build may call", "device.sh", "--mode", "debug", "--define", "VP_DIAL_ONLY=" + bad)

    # EngineDialOnly.swift and dial_only.dart hold the same rule and the same cases.
    def test_a_lab_list_never_has_these(self):
        def check(value):
            return subprocess.run([ROOT / "tool/ios/dial_list.sh", value], capture_output=True, cwd=self.dir).returncode
        table = (ROOT / "packages/vp_linphone/test/fixtures/emergency_numbers.txt").read_text(encoding="utf-8")
        emergency = [row[2:] for row in table.split("\n") if row.startswith("E\t")]
        self.assertGreater(len(emergency), 100)
        for number in emergency + ["201", "*201", "201#", "+202", "02", "0", "0355501234", "61355501234", "999999", "#31#202"]:
            for value in (number, "*43," + number, number + ",202"):
                self.assertEqual(check(value), 1, value)
        for value in ("*43", "*43,202", "*43,202,203,204,600", "2010", "2012,"):
            self.assertEqual(check(value), 0, value)
        for value in ("", ",", "all"):
            self.assertEqual(check(value), 1, value)

    # Flutter compiles Dart once more for its restart key (R), with the defines of
    # `flutter run`. Without them, R leaves the lab build with the made-up engine, no
    # list and no server, while the real engine stays registered and nobody can sign out.
    def test_a_restart_keeps_the_lab_defines(self):
        lab = ("--define", "VP_DIAL_ONLY=*43,202", "--define", "VP_API_BASE=https://lab.test/app/v1")
        self.passes("device.sh", "--mode", "debug", *lab, fake={"info": {"VPDialOnly": "*43,202"}})
        ran = self.calls("flutter", "run")[0]
        self.assertIn("--dart-define=VP_DIAL_ONLY=*43,202", ran)
        self.assertIn("--dart-define=VP_ENGINE=linphone", ran)
        built = self.calls("flutter", "build", "ios")[0]
        defines = lambda call: [a for a in call if a.startswith("--dart-define=")]
        self.assertEqual(defines(ran), defines(built))

    def test_the_build_phase_writes_the_list_and_refuses_it_in_a_release(self):
        plist = self.dir / "Info.plist"
        script = (ROOT / "tool/ios/debug_info_plist.sh").read_text().replace("/usr/bin/plutil", shutil.which("plutil") or "plutil")

        def run(configuration, *defines):
            env = {"PATH": os.environ["PATH"], "CONFIGURATION": configuration, "TARGET_BUILD_DIR": str(self.dir),
                   "INFOPLIST_PATH": "Info.plist",
                   "DART_DEFINES": ",".join(base64.b64encode(d.encode()).decode() for d in defines)}
            code = subprocess.run(["sh", "-c", script, ROOT / "tool/ios/debug_info_plist.sh"], env=env, capture_output=True).returncode
            with open(plist, "rb") as f:
                return code, plistlib.load(f)

        plist.write_bytes(plistlib.dumps({"a": "b"}))
        only, ca = "VP_DIAL_ONLY=*43,202", "VP_TEST_CA_B64=eA=="
        code, info = run("Debug", only, ca)
        self.assertEqual((code, info["VPDialOnly"], info["VPTestCa"]), (0, "*43,202", "eA=="))
        self.assertIn("test build", info["NSLocalNetworkUsageDescription"])
        code, info = run("Debug")
        self.assertEqual((code, set(info)), (0, {"a", "NSLocalNetworkUsageDescription"}))
        plist.write_bytes(plistlib.dumps({"a": "b"}))
        self.assertEqual(run("Profile", only, ca), (0, {"a": "b", "VPDialOnly": "*43,202"}))
        plist.write_bytes(plistlib.dumps({"a": "b"}))
        for bad in ("*43,201", "202,000", "all"):
            code, info = run("Debug", "VP_DIAL_ONLY=" + bad)
            self.assertNotEqual(code, 0, bad)
            self.assertNotIn("VPDialOnly", info)
        self.assertEqual(run("Release", "VP_API_BASE=x"), (0, {"a": "b"}))
        code, info = run("Release", only)
        self.assertNotEqual(code, 0)
        self.assertEqual(info, {"a": "b"})

    def test_device_refusals(self):
        self.refuses("only works with --mode debug", "device.sh", "--define", "VP_TEST_CA_B64=eA==")
        self.refuses("no server", "device.sh", env={"VP_API_BASE": None})
        self.refuses("--mode is", "device.sh", "--mode", "fast")
        self.refuses("no iPhone is connected", "device.sh", fake={"devices": []})
        self.refuses("no iPhone is connected", "device.sh", fake={"devices": [phone(transportType="localNetwork")]})
        self.refuses("isn't paired", "device.sh", fake={"devices": [phone(pairingState="unpaired")]})
        self.refuses("Developer Mode is off", "device.sh", fake={"devices": [phone(developerModeStatus="disabled")]})
        two = {"devices": [phone(), phone(udid="OTHER", name="Other phone")]}
        self.refuses("more than one", "device.sh", fake=two)
        self.passes("device.sh", "--device", "Test phone", fake=two)
        self.refuses("the build failed", "device.sh", fake={"build": 65})
        self.refuses("couldn't be installed", "device.sh", fake={"install": 1})
        self.refuses("didn't start", "device.sh", fake={"launch": 1})

    def test_reads_the_phone_from_xcode_27s_new_fields(self):
        old = phone()
        new = {"identifier": old["identifier"], "properties": {
            "hardware": old["hardwareProperties"], "connection": old["connectionProperties"],
            "state": old["deviceProperties"]}}
        self.passes("device.sh", fake={"devices": [new]})


if __name__ == "__main__":
    unittest.main()
