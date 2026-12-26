#!/bin/bash
# Makes real calls with the iOS engine, in an iPhone simulator on a Mac, against
# the SIP bench in tool/sip_bench. Prints a pass or fail for every test.
#
#   tool/ios/call_tests.sh                     # everything
#   tool/ios/call_tests.sh --first             # the short set to get working first
#   tool/ios/call_tests.sh native safety       # only these suites
#   tool/ios/call_tests.sh --show              # with the Simulator window open
#
# Suites: native (needs no server), registration, outgoing, incoming, two_calls,
# safety, storage.
#
# It makes a simulator of its own and deletes it afterwards, and takes the bench
# down, also after a failure or Ctrl-C. No other simulator is touched.
# Logs: build/call_tests/<time>/. Exit code 0 only when every test passed.
#
# Tests marked PHONE can't work in a simulator. They are listed, never counted as
# passed; docs/mobile-ios-handset-tests.md has them.
#
# Written for the bash 3.2 that comes with macOS.

set -u
cd "$(dirname "$0")/../.." || exit 1
root=$PWD
example=$root/packages/vp_linphone/example
bench=$root/tool/sip_bench/bench.sh
report=$root/tool/ios/call_tests_report.py
bundle=au.com.voiceplatform.vp-linphone-example
all="native registration outgoing incoming two_calls safety storage"
# One suite, with its build. The first build also downloads liblinphone.
limit=1800

show=0
first=""
suites=""
for arg in "$@"; do
  case "$arg" in
    --show) show=1 ;;
    --first) first="--tags=first" ;;
    -h | --help) sed -n '2,21p' "$root/tool/ios/call_tests.sh" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)
      case " $all " in
        *" $arg "*) suites="$suites $arg" ;;
        *) echo "error: no suite called $arg. There are: $all" >&2; exit 2 ;;
      esac ;;
  esac
done
if [ -z "$suites" ]; then
  suites=$all
  [ -z "$first" ] || suites="native registration outgoing incoming safety"
fi

logs=$root/build/call_tests/$(date +%Y%m%d-%H%M%S)
work=""
device=""
bench_started=0
child=""
failed=0

say() { echo "$*" | tee -a "$logs/summary.txt"; }
stop() { say "error: $*"; exit 1; }

# end_tree <pid>: a process this script started, and what that started.
end_tree() {
  local kid
  for kid in $(pgrep -P "$1" 2>/dev/null); do end_tree "$kid"; done
  kill -TERM "$1" 2>/dev/null
}

# run <log> <command...>: in the background, so Ctrl-C and the time limit work at once.
run() {
  local log=$1 until result
  shift
  until=$((SECONDS + limit))
  "$@" >>"$log" 2>&1 &
  child=$!
  while kill -0 "$child" 2>/dev/null; do
    if [ "$SECONDS" -ge "$until" ]; then
      echo "stopped after $limit s" >>"$log"
      end_tree "$child"
      break
    fi
    sleep 1
  done
  wait "$child"
  result=$?
  child=""
  return $result
}

take_down() {
  trap '' INT TERM
  [ -z "$child" ] || end_tree "$child"
  child=""
  if [ -n "$device" ]; then
    xcrun simctl shutdown "$device" >/dev/null 2>&1
    xcrun simctl delete "$device" || say "error: simulator $device is still there: xcrun simctl delete $device"
    device=""
  fi
  if [ "$bench_started" -eq 1 ]; then
    bench_started=0
    "$bench" down >>"$logs/bench.log" 2>&1
    case $? in
      0) ;;
      3) say "FAIL  AN EMERGENCY NUMBER REACHED THE BENCH ($logs/bench.log)"; failed=1 ;;
      *) say "FAIL  the bench didn't stop cleanly ($logs/bench.log)"; failed=1 ;;
    esac
  fi
  [ -z "$work" ] || rm -rf "$work"
  work=""
}

leave() {
  local code=$?
  trap - EXIT
  take_down
  [ "$failed" -eq 0 ] || [ "$code" -ne 0 ] || code=1
  exit "$code"
}

# ---- before anything is started

[ "$(uname)" = Darwin ] || { echo "error: this needs a Mac with Xcode" >&2; exit 1; }
for tool in xcrun xcodebuild flutter python3; do
  command -v "$tool" >/dev/null || { echo "error: $tool isn't on the PATH (tool/ios/build_check.sh checks the toolchain)" >&2; exit 1; }
done
[ -x "$bench" ] || { echo "error: no SIP bench at $bench" >&2; exit 1; }
ready=${VP_SIP_BENCH_DIR:-$root/tool/sip_bench/run}/ready.json
[ ! -e "$ready" ] || { echo "error: a bench is already running, maybe someone's: tool/sip_bench/bench.sh down" >&2; exit 1; }

mkdir -p "$logs"
trap leave EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
started=$(date '+%Y-%m-%d %H:%M:%S')
work=$(mktemp -d "${TMPDIR:-/tmp}/call_tests.XXXXXX") || exit 1
say "iPhone call tests, $(date '+%a %d %b %Y %H:%M'), $(git rev-parse --short HEAD 2>/dev/null)"

# ---- the bench

echo "... bench"
bench_started=1
run "$logs/bench.log" "$bench" up || stop "the bench didn't start: $(tail -3 "$logs/bench.log")"
[ -s "$ready" ] || stop "the bench is up but wrote no $ready"
ready_value() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$ready" "$1"; }
users=$(ready_value usersFile) && ca=$(ready_value caFile) || stop "$ready isn't what this script expects"

# The certificate and where the bench is. No password goes in a define: a define
# ends up in the app and in the process list.
define_ca=VP_TEST_CA_B64=$(base64 <"$ca" | tr -d '\n')
define_bench=VP_BENCH=$(base64 <"$ready" | tr -d '\n')

# ---- a simulator of our own: the newest iPhone and iOS this Mac has

echo "... simulator"
xcrun simctl list devices available --json >"$work/devices.json" || stop "simctl doesn't work: open Xcode once"
kind=$(python3 - "$work/devices.json" <<'PY'
import json, re, sys
best = None
for runtime, devices in json.load(open(sys.argv[1]))["devices"].items():
    version = re.search(r"SimRuntime\.iOS-(\d+)-(\d+)", runtime)
    if not version or int(version[1]) < 17:
        continue
    for d in devices:
        if d["name"].startswith("iPhone") and d.get("isAvailable", True) and "deviceTypeIdentifier" in d:
            model = re.search(r"\d+", d["name"])
            key = (int(version[1]), int(version[2]), int(model[0]) if model else 0)
            if best is None or key > best[0]:
                best = (key, d["deviceTypeIdentifier"], runtime)
if best:
    print(best[1], best[2])
PY
)
[ -n "$kind" ] || stop "no iPhone simulator with iOS 17 or later: xcodebuild -downloadPlatform iOS"
# shellcheck disable=SC2086 # two words: the device type and the runtime
device=$(xcrun simctl create "VP call tests" $kind) || { device=""; stop "no simulator could be made ($kind)"; }
run "$logs/simulator.log" xcrun simctl bootstatus "$device" -b || stop "the simulator didn't start: $logs/simulator.log"
[ "$show" -eq 0 ] || open -a Simulator
say "Simulator: $kind"

# ---- the app

echo "... build"
cd "$example" || exit 1
run "$logs/build.log" flutter pub get || stop "flutter pub get failed: $logs/build.log"
run "$logs/build.log" flutter build ios --debug --simulator \
  --dart-define="$define_ca" --dart-define="$define_bench" || {
  grep -E '(^|[^a-z])error:' "$logs/build.log" | sort -u | head -20
  stop "the app doesn't build: $logs/build.log"
}
app=$example/build/ios/iphonesimulator/Runner.app
[ -n "$(/usr/libexec/PlistBuddy -c 'Print :VPTestCa' "$app/Info.plist" 2>/dev/null)" ] ||
  stop "the build has no VPTestCa: tool/ios/debug_info_plist.sh doesn't pass the test CA on"
xcrun simctl install "$device" "$app" || stop "the app can't be installed"

# Installed first, then allowed. Later installs over it keep both. Asked again
# before every suite, since it costs nothing.
allow_microphone() {
  xcrun simctl privacy "$device" grant microphone "$bundle" >>"$logs/simulator.log" 2>&1 ||
    say "error: simctl couldn't allow the microphone"
}

# ---- the suites

for suite in $suites; do
  echo "... $suite"
  allow_microphone
  if [ "$suite" = native ]; then
    # Not in parallel: that would run on clones of the simulator.
    run "$logs/native.log" xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner -configuration Debug \
      -destination "platform=iOS Simulator,id=$device" -derivedDataPath build/call_tests_xcode \
      -parallel-testing-enabled NO -resultBundlePath "$logs/native.xcresult" || failed=1
  else
    # Kept installed: uninstalling would take the microphone answer with it.
    run "$logs/$suite.log" flutter test "integration_test/${suite}_test.dart" -d "$device" --no-uninstall ${first:+"$first"} \
      --dart-define="$define_ca" --dart-define="$define_bench" \
      --reporter expanded --file-reporter "json:$logs/$suite.json" || failed=1
  fi
done

# ---- what they left behind

echo "... logs"
run "$logs/device.log" xcrun simctl spawn "$device" log show --style compact --start "$started" \
  --predicate 'process == "Runner"' || say "error: the simulator's log couldn't be read"
cp "$(ready_value traceFile)" "$logs/sip_trace.log" 2>/dev/null
find "$HOME/Library/Logs/DiagnosticReports" -name 'Runner-*.ips' -newer "$work/devices.json" -exec cp {} "$logs/" \; 2>/dev/null

# shellcheck disable=SC2086
python3 "$report" table "$logs" $suites | tee -a "$logs/summary.txt"
[ "${PIPESTATUS[0]}" -eq 0 ] || failed=1

# From outside the app: its folder, and everything it and the system logged.
container=$(xcrun simctl get_app_container "$device" "$bundle" data) || container=""
[ -n "$container" ] || { say "FAIL  the app's folder can't be found, so it wasn't searched"; failed=1; }
python3 "$report" secrets "$users" "$logs" ${container:+"$container"} | tee -a "$logs/summary.txt"
[ "${PIPESTATUS[0]}" -eq 0 ] || failed=1

take_down
if [ "$failed" -eq 0 ]; then say "All passed. Logs: $logs"; else say "Failed. Logs: $logs"; fi
exit "$failed"
