#!/bin/bash
# Opens the debug build that is already on the iPhone, with LLDB attached, and
# keeps it open until the app ends or this is stopped. device.sh leaves this to
# `flutter run`, but with Xcode 27.3 LLDB attaches without printing the line that
# Flutter (3.47.8 and 3.50.4) waits for, and the app never opens.
#
# LLDB is given the app as its target first; without one it attaches, but keeps
# the process out of reach. It attaches in the background, so this waits for it.
#
#   tool/ios/open_debug.sh DEVICE_UDID [LOG]
#
# VP_LLDB: a Python file for LLDB to load before the app runs.
set -u
cd "$(dirname "$0")/../.." || exit 1
udid=${1:?the UDID of the iPhone} log=${2:-/dev/null} bundle=au.com.voiceplatform.app
app=${VP_APP:-$PWD/build/ios_device/derived/Build/Products/Debug-iphoneos/Runner.app}
helper=$PWD/ios/Flutter/ephemeral/flutter_lldb_helper.py
[ -f "$helper" ] && [ -d "$app" ] || { echo "build the app first: no $helper, or no $app"; exit 1; }
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
xcrun devicectl device process launch --device "$udid" --start-stopped --terminate-existing \
  --json-output "$out/launch.json" "$bundle" --enable-dart-profiling --enable-checked-mode >/dev/null ||
  { echo "it didn't start: is the iPhone unlocked?"; exit 1; }
pid=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"]["process"]["processIdentifier"])' "$out/launch.json") || exit 1
cat >"$out/wait.py" <<'PY'
import lldb, time

def __lldb_init_module(debugger, _):
    process, end = debugger.GetSelectedTarget().GetProcess, time.time() + 60
    while process().GetState() != lldb.eStateStopped and time.time() < end:
        time.sleep(0.1)
    print("-- attached --" if process().GetState() == lldb.eStateStopped else "-- LLDB didn't attach --")
PY
symbols=$(ls -d "$HOME/Library/Developer/Xcode/iOS DeviceSupport/"*/Symbols 2>/dev/null | tail -1)
{
  echo "device select $udid"
  [ -z "$symbols" ] || echo "platform select remote-ios --sysroot \"$symbols\""
  # What a debug build needs to run Dart: LLDB lets iOS make its code pages.
  echo "command script import \"$helper\""
  echo "script lldb.debugger.SetAsync(False)"
  echo "target create \"$app\""
  echo "device process attach --pid $pid"
  echo "command script import \"$out/wait.py\""
  [ -z "${VP_LLDB:-}" ] || echo "command script import \"$VP_LLDB\""
  # Returns when the app ends, or stops because of a crash.
  echo "process continue"
  echo "register read"
  echo "frame variable"
  echo "thread backtrace all"
  echo "detach"
  echo "quit"
} >"$out/commands"
xcrun lldb --no-lldbinit --source "$out/commands" >"$log" 2>&1
echo "the app ended"
