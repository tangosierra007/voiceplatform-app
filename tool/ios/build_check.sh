#!/bin/bash
# Checks the iPhone app on a Mac, from the toolchain to a simulator build, and
# prints a pass or fail for each step. Nothing is signed, installed or sent.
#
#   tool/ios/build_check.sh
#
# Logs: build/ios_check/<time>/, one file per step and summary.txt.
# Exit code 0 only when no step failed.
#
# Written for the bash 3.2 that comes with macOS.

set -u
cd "$(dirname "$0")/../.." || exit 1
root=$PWD
flutter_version=3.50.4
logs="$root/build/ios_check/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$logs"
summary="$logs/summary.txt"
failed=0
number=0
last_ok=1

say() { echo "$*" | tee -a "$summary"; }

# step <name> <command...>: runs it, logs it, and notes the result in last_ok.
step() {
  local name=$1 log start took
  shift
  number=$((number + 1))
  log="$logs/$number-$(echo "$name" | tr 'A-Z ' 'a-z-' | tr -cd 'a-z0-9-').log"
  echo "... $name"
  start=$SECONDS
  if "$@" >"$log" 2>&1; then
    took=$((SECONDS - start))
    say "PASS  $name (${took}s)"
    last_ok=1
  else
    took=$((SECONDS - start))
    say "FAIL  $name (${took}s)  $log"
    # The errors themselves when the log names any, otherwise how it ended.
    if grep -qiE '(^|[^a-z])error:' "$log"; then
      grep -iE '(^|[^a-z])error:' "$log" | sort -u | head -15 | sed 's/^/        /'
    else
      tail -15 "$log" | sed 's/^/        /'
    fi
    last_ok=0
    failed=$((failed + 1))
  fi
}

skip() { say "SKIP  $1: $2"; }

finish() {
  say ""
  if [ "$failed" -eq 0 ]; then say "All steps passed. Logs: $logs"; else say "$failed step(s) failed. Logs: $logs"; fi
  [ "$failed" -eq 0 ]
  exit
}

toolchain() {
  local ok=0
  [ "$(uname)" = Darwin ] || { echo "error: this needs a Mac"; return 1; }
  sw_vers
  xcode-select -p || { echo "error: Xcode isn't selected: sudo xcode-select -s /Applications/Xcode.app"; ok=1; }
  xcodebuild -version || { echo "error: Xcode isn't ready: open it once, or run sudo xcodebuild -license accept"; ok=1; }
  xcodebuild -checkFirstLaunchStatus || { echo "error: finish the Xcode set-up: sudo xcodebuild -runFirstLaunch"; ok=1; }
  xcrun --sdk iphoneos --show-sdk-version || { echo "error: no iOS SDK: xcodebuild -downloadPlatform iOS"; ok=1; }
  xcrun --sdk iphonesimulator --show-sdk-version || { echo "error: no iOS simulator SDK"; ok=1; }
  xcrun swift --version || ok=1
  command -v python3 || { echo "error: python3 isn't on the PATH"; ok=1; }
  if command -v flutter; then
    flutter --version
    flutter --version | grep -qF "Flutter $flutter_version " ||
      { echo "error: Flutter isn't $flutter_version, the version CI uses"; ok=1; }
  else
    echo "error: flutter isn't on the PATH"
    ok=1
  fi
  df -h "$root"
  return $ok
}

pub_get() {
  flutter pub get || return 1
  local package
  for package in packages/*/; do
    echo "== $package"
    (cd "$package" && flutter pub get) || return 1
  done
}

# VP_CORE_ONLY: only the tests that need no phone (see Package.swift).
core_tests() { (cd packages/vp_linphone/ios/vp_linphone && VP_CORE_ONLY=1 xcrun swift test); }

no_unwanted_plugins() {
  if grep -iE 'firebase|imagepicker' ios/Runner/GeneratedPluginRegistrant.m; then
    echo "error: the iPhone app would contain Firebase or the photo picker (ios/README.md, Stand-ins)"
    return 1
  fi
}

# built_app <Runner.app>: what the build really produced.
built_app() {
  local app=$1 plist="$1/Info.plist" ok=0
  value() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
  [ -d "$app" ] || { echo "error: $app wasn't built"; return 1; }
  [ "$(value CFBundleIdentifier)" = au.com.voiceplatform.app ] || { echo "error: wrong bundle ID"; ok=1; }
  [ "$(value MinimumOSVersion)" = 17.0 ] || { echo "error: minimum iOS isn't 17.0"; ok=1; }
  value NSLocalNetworkUsageDescription | grep -q "test build" ||
    { echo "error: the debug build has no local network text of ours"; ok=1; }
  [ -f "$app/PrivacyInfo.xcprivacy" ] || { echo "error: no privacy manifest"; ok=1; }
  [ -d "$app/Frameworks/linphone.framework" ] || { echo "error: liblinphone isn't in the app"; ok=1; }
  if find "$app" -iname '*firebase*' | grep .; then echo "error: Firebase is in the app"; ok=1; fi
  ls "$app/Frameworks"
  du -sh "$app"
  return $ok
}

simulator_tests() {
  xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner -configuration Debug \
    -destination "platform=iOS Simulator,id=$1" -derivedDataPath build/ios_check/derived
}

say "iPhone build check, $(date '+%a %d %b %Y %H:%M'), $(git rev-parse --short HEAD 2>/dev/null)"

step "Toolchain" toolchain
if [ "$last_ok" -eq 0 ]; then
  skip "Everything else" "fix the toolchain first"
  finish
fi

step "Project files" python3 tool/ios/check_project.py

step "Pub get" pub_get
have_packages=$last_ok

step "Swift tests" core_tests

if [ "$have_packages" -eq 0 ]; then
  skip "Builds" "pub get failed"
  finish
fi

# permission_handler reads this file to decide which permissions to compile in.
export PERMISSION_HANDLER_INFO_PLIST="$root/ios/Runner/Info.plist"

step "No Firebase or photo picker" no_unwanted_plugins

step "Device build, unsigned" flutter build ios --debug --no-codesign
if [ "$last_ok" -eq 1 ]; then
  step "Device app" built_app build/ios/iphoneos/Runner.app
fi

step "Simulator build" flutter build ios --debug --simulator
if [ "$last_ok" -eq 1 ]; then
  step "Simulator app" built_app build/ios/iphonesimulator/Runner.app
  simulator=$(xcrun simctl list devices available | grep -E 'iPhone' | grep -oE '[0-9A-F-]{36}' | head -1)
  if [ -n "$simulator" ]; then
    step "App tests on a simulator" simulator_tests "$simulator"
  else
    skip "App tests on a simulator" "no iPhone simulator is installed"
  fi
fi

finish
