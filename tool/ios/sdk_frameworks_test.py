#!/usr/bin/env python3
"""Tests sdk_frameworks.sh on a made-up app with a made-up codesign.

    python3 tool/ios/sdk_frameworks_test.py

Runs on Linux or a Mac. The made-up codesign seals a framework with a hash of its
files, so a file changed after signing shows, as it would with the real one.
Whether Xcode runs the phase at the right moment can only be seen on a Mac.
"""
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "sdk_frameworks.sh"
PROJECT = HERE.parents[1] / "ios/Runner.xcodeproj/project.pbxproj"
SHELLS = [s for s in ("sh", "bash", "dash") if shutil.which(s)]

FRAMEWORKS = ("bctoolbox bctoolbox-ios belcard belle-sip belr lime linphone "
              "mbedcrypto mbedtls mbedx509 mediastreamer2 ortp").split()
# As in docs/ios/SDK_AUDIT.md
REASONS = {
    "bctoolbox": {"FileTimestamp": ["C617.1"]},
    "belle-sip": {"FileTimestamp": ["C617.1"]},
    "linphone": {"FileTimestamp": ["C617.1"], "UserDefaults": ["1C8F.1"]},
    "mbedx509": {"FileTimestamp": ["C617.1"]},
    "mediastreamer2": {"FileTimestamp": ["C617.1"], "DiskSpace": ["E174.1"]},
}
KEEP = {
    "belcard": ["vcard_grammar.belr", "vcard3_grammar.belr"],
    "belle-sip": ["sdp_grammar.belr", "sip_grammar.belr"],
    "linphone": ["cpim_grammar.belr", "ics_grammar.belr", "identity_grammar.belr", "mwi_grammar.belr",
                 "ringback.wav", "rootca.pem"],
}
MEDIA = ("dont_wait_too_long.mkv four_hands_together.mkv house_keeping.mkv its_a_game.mkv leaving_dreams.mkv "
         "notes_of_the_optimistic.mkv silence.mkv soft_as_snow.mkv hello8000.wav hello16000.wav "
         "incoming_chat.wav oldphone-mono.wav toy-mono.wav").split()

CODESIGN = """#!/bin/sh
echo "$*" >> "$CODESIGN_LOG"
for framework; do :; done
case "$framework" in *"${CODESIGN_FAILS_ON:-nothing}"*) echo "errSecInternalComponent" >&2; exit 1 ;; esac
mkdir -p "$framework/_CodeSignature"
python3 "$SEAL" "$framework" > "$framework/_CodeSignature/CodeResources"
"""


def seal(framework):
    whole = hashlib.sha256()
    for path in sorted(Path(framework).rglob("*")):
        if path.is_file() and "_CodeSignature" not in path.parts:
            whole.update(path.name.encode() + b"\0" + path.read_bytes() + b"\0")
    return whole.hexdigest()


class SdkFrameworks(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.top = Path(temporary.name) / "a folder"  # Xcode's paths can hold spaces
        self.app = self.top / "Runner.app"
        self.frameworks = self.app / "Frameworks"
        tools = self.top / "bin"
        tools.mkdir(parents=True)
        (tools / "codesign").write_text(CODESIGN)
        (tools / "codesign").chmod(0o755)
        (self.top / "seal.py").write_text(
            f"import sys; sys.path.insert(0, {str(HERE)!r})\n"
            "from sdk_frameworks_test import seal; print(seal(sys.argv[1]))\n")
        self.log = self.top / "codesign.log"
        self.env = {
            "PATH": f"{tools}:{os.environ['PATH']}", "CODESIGN_LOG": str(self.log),
            "SEAL": str(self.top / "seal.py"), "PYTHONDONTWRITEBYTECODE": "1",
            "TARGET_BUILD_DIR": str(self.top), "FRAMEWORKS_FOLDER_PATH": "Runner.app/Frameworks",
            "PLATFORM_NAME": "iphoneos", "CODE_SIGNING_ALLOWED": "YES", "CODE_SIGNING_REQUIRED": "YES",
            "EXPANDED_CODE_SIGN_IDENTITY": "0123ABCD", "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
        }
        self.embed()

    def embed(self, signed=True):
        """What Xcode leaves: the frameworks copied in, and signed in a signed build."""
        for name in FRAMEWORKS:
            framework = self.frameworks / f"{name}.framework"
            shutil.rmtree(framework, ignore_errors=True)
            framework.mkdir(parents=True)
            for file in [name, "Info.plist", *KEEP.get(name, []), *(MEDIA if name == "linphone" else [])]:
                (framework / file).write_text(f"{name} {file}")
            if signed:
                (framework / "_CodeSignature").mkdir()
                (framework / "_CodeSignature/CodeResources").write_text(seal(framework))
        other = self.frameworks / "Flutter.framework"
        other.mkdir(exist_ok=True)
        (other / "Flutter").write_text("Flutter")

    def run_script(self, *arguments, shell="sh", **env):
        return subprocess.run([shell, str(SCRIPT), *arguments], env={**self.env, **env},
                              capture_output=True, text=True)

    def passes(self, *arguments, **options):
        done = self.run_script(*arguments, **options)
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout

    def refuses(self, says, *arguments, unchanged=True, **options):
        before = self.contents()
        done = self.run_script(*arguments, **options)
        self.assertNotEqual(done.returncode, 0)
        self.assertRegex(done.stderr, r"(?m)^error: ")  # how Xcode finds it
        self.assertIn(says, done.stderr)
        if unchanged:
            self.assertEqual(self.contents(), before)

    def contents(self):
        return {str(p.relative_to(self.app)): p.read_bytes() for p in self.app.rglob("*") if p.is_file()}

    def signings(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def assert_sealed(self, name):
        framework = self.frameworks / f"{name}.framework"
        self.assertEqual((framework / "_CodeSignature/CodeResources").read_text().strip(), seal(framework), name)

    # What it does

    def test_signed_device_build(self):
        for shell in SHELLS:
            with self.subTest(shell=shell):
                self.embed()
                before = self.contents()
                self.log.unlink(missing_ok=True)
                self.assertIn("signed again", self.passes(shell=shell))
                after = self.contents()
                self.assertEqual({Path(p).name for p in before.keys() - after.keys()}, set(MEDIA))
                self.assertEqual(after.keys() - before.keys(),
                                 {f"Frameworks/{n}.framework/PrivacyInfo.xcprivacy" for n in REASONS})
                changed = {p for p in before.keys() & after.keys() if before[p] != after[p]}
                self.assertEqual(changed, {f"Frameworks/{n}.framework/_CodeSignature/CodeResources" for n in REASONS})
                self.assertEqual(len(self.signings()), len(REASONS))
                for line in self.signings():
                    self.assertIn("--force --sign 0123ABCD", line)
                    self.assertIn("--preserve-metadata=identifier,entitlements,flags", line)
                for name in FRAMEWORKS:
                    self.assert_sealed(name)
                self.passes("--check", str(self.app), shell=shell)

    def test_manifests_hold_the_audited_reasons(self):
        self.assertEqual({p.stem for p in (HERE / "sdk_privacy").iterdir()}, set(REASONS))
        for name, reasons in REASONS.items():
            manifest = plistlib.loads((HERE / f"sdk_privacy/{name}.xcprivacy").read_bytes())
            self.assertEqual(set(manifest), {"NSPrivacyTracking", "NSPrivacyCollectedDataTypes",
                                             "NSPrivacyAccessedAPITypes"})
            self.assertIs(manifest["NSPrivacyTracking"], False)
            prefix = "NSPrivacyAccessedAPICategory"
            self.assertEqual({d["NSPrivacyAccessedAPIType"].removeprefix(prefix): d["NSPrivacyAccessedAPITypeReasons"]
                              for d in manifest["NSPrivacyAccessedAPITypes"]}, reasons)

    def test_signing_flags_are_passed_on(self):
        self.passes(OTHER_CODE_SIGN_FLAGS="--keychain ci.keychain")
        self.assertIn("--keychain ci.keychain", self.signings()[0])

    def test_unsigned_and_simulator_builds_are_changed_but_not_signed(self):
        for env in ({"CODE_SIGNING_ALLOWED": "NO", "CODE_SIGNING_REQUIRED": "NO"},
                    {"CODE_SIGNING_REQUIRED": "NO", "EXPANDED_CODE_SIGN_IDENTITY": ""},
                    {"PLATFORM_NAME": "iphonesimulator", "EXPANDED_CODE_SIGN_IDENTITY": "-"}):
            with self.subTest(env):
                self.embed(signed=False)
                self.assertIn("not signed", self.passes(**env))
                self.assertEqual(self.signings(), [])
                self.passes("--check", str(self.app))

    # Repeat builds

    def test_a_second_run_gives_the_same_app(self):
        self.passes()
        first = self.contents()
        self.passes()
        self.assertEqual(self.contents(), first)

    def test_after_xcode_copies_the_frameworks_again(self):
        self.passes()
        first = self.contents()
        self.embed()
        self.passes()
        self.assertEqual(self.contents(), first)

    def test_after_xcode_copies_over_the_top_and_leaves_our_manifest(self):
        self.passes()
        first = self.contents()
        for file in MEDIA:
            (self.frameworks / "linphone.framework" / file).write_text("back")
        self.passes()
        self.assertEqual(self.contents(), first)

    def test_finishes_what_a_stopped_build_began(self):
        self.passes()
        first = self.contents()
        self.embed()
        linphone = self.frameworks / "linphone.framework"
        shutil.copy(HERE / "sdk_privacy/linphone.xcprivacy", linphone / "PrivacyInfo.xcprivacy")
        for file in MEDIA[:4]:
            (linphone / file).unlink()
        self.passes()
        self.assertEqual(self.contents(), first)

    def test_our_older_manifest_is_replaced(self):
        manifest = self.frameworks / "mbedx509.framework/PrivacyInfo.xcprivacy"
        manifest.write_text("<!-- Added by VoicePlatform: an older one -->")
        self.passes()
        self.assertEqual(manifest.read_bytes(), (HERE / "sdk_privacy/mbedx509.xcprivacy").read_bytes())

    # What it refuses, before changing anything

    def test_any_missing_framework(self):
        for name in FRAMEWORKS:
            with self.subTest(name):
                self.embed()
                shutil.rmtree(self.frameworks / f"{name}.framework")
                self.refuses(f"{name}.framework/{name} isn't in")

    def test_bctoolbox_ios_without_its_binary(self):
        (self.frameworks / "bctoolbox-ios.framework/bctoolbox-ios").unlink()
        self.refuses("bctoolbox-ios.framework/bctoolbox-ios isn't in")

    def test_any_missing_file_that_must_stay(self):
        for name, files in KEEP.items():
            for file in files:
                with self.subTest(file):
                    self.embed()
                    (self.frameworks / f"{name}.framework" / file).unlink()
                    self.refuses(f"{file} is missing from {name}.framework")

    def test_media_that_has_gone_or_is_new(self):
        linphone = self.frameworks / "linphone.framework"
        (linphone / "silence.mkv").unlink()
        self.refuses("silence.mkv isn't in linphone.framework any more")
        (linphone / "silence.mkv").write_text("back")
        (linphone / "new_tune.mkv").write_text("new")
        self.refuses("new_tune.mkv is new")

    def test_a_manifest_that_isnt_ours(self):
        (self.frameworks / "belle-sip.framework/PrivacyInfo.xcprivacy").write_text("<plist/>")
        self.refuses("belle-sip.framework now has its own privacy manifest")

    def test_running_before_xcode_has_signed(self):
        shutil.rmtree(self.frameworks / "mediastreamer2.framework/_CodeSignature")
        self.refuses("ran too early")

    def test_a_signed_build_with_no_identity(self):
        self.refuses("no identity", EXPANDED_CODE_SIGN_IDENTITY="")

    def test_script_sandboxing(self):
        self.refuses("ENABLE_USER_SCRIPT_SANDBOXING", ENABLE_USER_SCRIPT_SANDBOXING="YES")

    def test_outside_xcode(self):
        for name in ("TARGET_BUILD_DIR", "FRAMEWORKS_FOLDER_PATH", "PLATFORM_NAME"):
            env = {k: v for k, v in self.env.items() if k != name}
            done = subprocess.run(["sh", str(SCRIPT)], env=env, capture_output=True, text=True)
            self.assertNotEqual(done.returncode, 0, name)

    def test_codesign_failing_stops_the_build(self):
        self.refuses("codesign couldn't sign linphone.framework", unchanged=False, CODESIGN_FAILS_ON="linphone.framework")
        self.passes()  # and the next build recovers
        self.assert_sealed("linphone")

    # --check

    def test_check_finds_an_app_the_phase_missed(self):
        self.refuses("doesn't have our privacy manifest", "--check", str(self.app))
        self.passes()
        (self.frameworks / "linphone.framework/silence.mkv").write_text("back")
        self.refuses("silence.mkv is still in", "--check", str(self.app))

    # The build phase

    @unittest.skipUnless(shutil.which("plutil"), "needs plutil (a Mac, or the Swift toolchain)")
    def test_the_phase_is_last_and_waits_for_the_copy_and_the_signing(self):
        done = subprocess.run(["plutil", "-convert", "json", "-o", "-", str(PROJECT)], capture_output=True, check=True)
        objects = json.loads(done.stdout)["objects"]
        runner = next(o for o in objects.values() if o["isa"] == "PBXNativeTarget" and o["name"] == "Runner")
        phase = objects[runner["buildPhases"][-1]]
        self.assertIn("tool/ios/sdk_frameworks.sh", phase["shellScript"])
        folder = "${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}/"
        wanted = {f"{folder}{n}.framework{end}" for n in REASONS for end in ("", "/_CodeSignature")}
        self.assertEqual(set(phase["inputPaths"]), wanted | {f"{folder}bctoolbox-ios.framework"})
        # With an output inside a framework, Xcode's own signing could wait for this phase: a cycle.
        self.assertEqual(phase["outputPaths"], [])


if __name__ == "__main__":
    unittest.main()
