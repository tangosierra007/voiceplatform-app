#!/bin/bash
# Real calls on an iPhone on the cable, against the SIP bench on this Mac, with
# nobody touching the phone: UI tests press the buttons, also on Apple's call
# screen. How it works and what it may touch: docs/ios/HANDSET_UI_TESTS.md.
#
#   tool/ios/handset_ui.sh                   # all seven tests, about 20 minutes
#   tool/ios/handset_ui.sh answer decline    # only these (or 2 3)
#   tool/ios/handset_ui.sh --no-build two    # with the app and tests built before
#
#   tool/ios/handset_ui.sh timing            # how fast a second call is answered.
#                                            # Fails when its first sound takes over 0.8 s
#
# Tests: echo answer decline cancel mute two background. echo is number 1 and
# starts from a fresh install: it removes the test app (never the real one).
#
#   --iphone UDID       which iPhone, when more than one is connected
#   --mac-address A     this Mac's own address on the Wi-Fi (else that of en0, or en1)
#   --out DIR           where the results go (build/handset_ui/<time>)
#   --allow-signing     Xcode may make the test runner's profile at Apple
#   --voice             the Mac speaks out loud for 10 s in some calls
#   --check             only look at the tools and the phone, then stop
#
# The iPhone: unlocked, Auto-Lock off, on this Mac's Wi-Fi. The bench opens for
# this one phone and closes at the end, also after a failure or Ctrl-C.
# Exit code 0 only when every test passed.
#
# Written for the bash 3.2 that comes with macOS.

set -u
cd "$(dirname "$0")/../.." || exit 1
root=$PWD
example=$root/packages/vp_linphone/example
bench=$root/tool/sip_bench/bench.sh
helper=$root/tool/ios/handset_ui.py
bundle=au.com.voiceplatform.vp-linphone-example
derived=$root/build/handset_ui_xcode

udid="" mac="" out="" signing=0 voice="" build=1 check=0 names=""
while [ $# -gt 0 ]; do
  case "$1" in
    --iphone | --mac-address | --out)
      [ $# -ge 2 ] || { echo "error: $1 needs a value" >&2; exit 2; }
      case "$1" in --iphone) udid=$2 ;; --mac-address) mac=$2 ;; --out) out=$2 ;; esac
      shift ;;
    --allow-signing) signing=1 ;;
    --voice) voice=--voice ;;
    --no-build) build=0 ;;
    --check) check=1 ;;
    -h | --help) sed -n '2,27p' "$root/tool/ios/handset_ui.sh" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "error: unknown option $1" >&2; exit 2 ;;
    *) names="$names $1" ;;
  esac
  shift
done
# shellcheck disable=SC2086 # one word for each test
tests=$(python3 "$helper" tests $names) || exit 2
keys=$(echo "$tests" | cut -d' ' -f1 | tr '\n' ' ')

work=""
bench_up=0
child=""
conductor=""
failed=0

say() { echo "$*" | tee -a "$out/summary.txt"; }
stop() { say "error: $*"; exit 1; }

# end_tree <pid>: a process this script started, and what that started.
end_tree() {
  local kid
  for kid in $(pgrep -P "$1" 2>/dev/null); do end_tree "$kid"; done
  kill -TERM "$1" 2>/dev/null
}

# run <seconds> <log> <command...>: in the background, so Ctrl-C and the time
# limit work at once.
run() {
  local limit=$1 log=$2 until=$((SECONDS + $1)) result
  shift 2
  "$@" >>"$log" 2>&1 &
  child=$!
  while kill -0 "$child" 2>/dev/null; do
    if [ "$SECONDS" -ge "$until" ]; then
      echo "stopped after $limit s" >>"$log"
      end_tree "$child"
      break
    fi
    sleep 0.5
  done
  wait "$child"
  result=$?
  child=""
  return $result
}

device() { run 60 "$out/device.log" xcrun devicectl device "$@"; }

take_down() {
  trap '' INT TERM
  [ -z "$child" ] || end_tree "$child"
  [ -z "$conductor" ] || end_tree "$conductor"
  child="" conductor=""
  if [ "$bench_up" -eq 1 ]; then
    bench_up=0
    "$bench" down >>"$out/bench.log" 2>&1
    case $? in
      0) say "The bench is closed." ;;
      3) say "FAIL  AN EMERGENCY NUMBER REACHED THE BENCH ($out/bench.log)"; failed=1 ;;
      *) say "FAIL  the bench didn't stop cleanly: run tool/sip_bench/bench.sh down"; failed=1 ;;
    esac
  fi
  [ -z "$work" ] || rm -rf "${work:?}"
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
for tool in xcrun xcodebuild flutter dart python3; do
  command -v "$tool" >/dev/null || { echo "error: $tool isn't on the PATH" >&2; exit 1; }
done
[ -x "$bench" ] || { echo "error: no SIP bench at $bench" >&2; exit 1; }
ready=${VP_SIP_BENCH_DIR:-$root/tool/sip_bench/run}/ready.json
[ ! -e "$ready" ] || { echo "error: a bench is already running, maybe someone's: tool/sip_bench/bench.sh down" >&2; exit 1; }
# Without this one Xcode may collect a diagnosis of the whole phone after a failure.
case "$(xcodebuild -help 2>&1)" in
  *-collect-test-diagnostics*) ;;
  *) echo "error: this Xcode has no -collect-test-diagnostics; see docs/ios/HANDSET_UI_TESTS.md" >&2; exit 1 ;;
esac

out=${out:-$root/build/handset_ui/$(date +%Y%m%d-%H%M%S)}
[ ! -e "$out" ] || { echo "error: $out exists already" >&2; exit 1; }
mkdir -p "$out" && out=$(cd "$out" && pwd) || exit 1
trap leave EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
work=$(mktemp -d "${TMPDIR:-/tmp}/handset_ui.XXXXXX") || exit 1

xcrun devicectl list devices --timeout 10 --json-output "$work/devices.json" >/dev/null 2>>"$out/device.log" ||
  stop "devicectl can't list the phones: $out/device.log"
picked=$(dart tool/ios/handset/handset.dart pick-iphone "$work/devices.json" ${udid:+"$udid"}) || stop "no iPhone to test on"
UDID="" DEVICE_NAME="" DEVICE_OS=""
eval "$picked"

# unlocked: stops the run when the phone says it is locked.
unlocked() {
  rm -f "$work/lock.json"
  device info lockState --device "$UDID" --json-output "$work/lock.json"
  case "$(python3 "$helper" locked "$work/lock.json")" in
    locked) stop "the iPhone is locked. Nothing more was done with it" ;;
    unknown) say "note: the iPhone doesn't say whether it is locked" ;;
  esac
}
unlocked
# Wi-Fi is en0 on a MacBook and en1 on a Mac mini, whose en0 is the Ethernet port.
[ -n "$mac" ] || mac=$(ipconfig getifaddr en0) || mac=$(ipconfig getifaddr en1) ||
  stop "this Mac has no address on en0 or en1: give --mac-address"
about="$DEVICE_NAME, iOS $DEVICE_OS, $(date '+%a %d %b %Y %H:%M'), commit $(git rev-parse --short HEAD 2>/dev/null)"
say "iPhone UI tests: $about"
say "Tests: $keys"
[ "$check" -eq 0 ] || { say "The tools and the phone are fine. Nothing was built or installed."; exit 0; }

# ---- the app and its tests

cd "$example" || exit 1
products=$derived/Build/Products
app=$products/Debug-iphoneos/Runner.app
if [ "$build" -eq 1 ]; then
  echo "... build"
  define_ca=$("$bench" ca-define --phone "$mac") || stop "the bench made no certificate for $mac"
  run 600 "$out/build.log" flutter pub get || stop "flutter pub get failed: $out/build.log"
  run 600 "$out/build.log" flutter build ios --config-only --no-codesign --debug --target lib/phone_call.dart "$define_ca" ||
    stop "Flutter couldn't set the build up: $out/build.log"
  # So that a build that makes nothing can't pass for this one.
  rm -rf "${products:?}/Debug-iphoneos/Runner.app"
  rm -f "${products:?}"/*.xctestrun
  # Swift in debug, for the bench's certificate. Dart in profile: without a
  # debugger iOS doesn't let a debug one run.
  set -- build-for-testing -workspace ios/Runner.xcworkspace -scheme HandsetUITests -configuration Debug \
    -destination "id=$UDID" -derivedDataPath "$derived" FLUTTER_BUILD_MODE=profile
  [ "$signing" -eq 0 ] || set -- "$@" -allowProvisioningUpdates
  run 1800 "$out/build.log" xcodebuild "$@" || {
    grep -E '(^|[^a-z])error:' "$out/build.log" | sort -u | head -20
    stop "the build failed: $out/build.log"
  }
fi
plutil -extract VPTestCa raw -o - "$app/Info.plist" >/dev/null 2>&1 ||
  stop "there is no app built to trust the bench at $app: run without --no-build"
testrun=$(python3 "$helper" quiet "$products") || stop "the tests can't be run: $products"

# ---- on the phone

echo "... install"
case " $keys " in
  *" echo "*)
    # Fresh, so iOS asks its questions again. Not there yet is fine.
    device uninstall app --device "$UDID" "$bundle" ;;
esac
device install app --device "$UDID" "$app" || stop "the app can't be installed: $out/device.log"
# Opened once with no account: it writes down the phone's Wi-Fi address, which
# the bench has to know before it opens.
device process launch --terminate-existing --device "$UDID" "$bundle" || stop "the app can't be opened: $out/device.log"
from_phone() { # <file in Documents> <where to>
  device copy from --device "$UDID" --domain-type appDataContainer --domain-identifier "$bundle" \
    --source "Documents/$1" --destination "$2"
}
phone=""
for _ in 1 2 3 4 5; do
  sleep 2
  rm -f "$work/wifi"
  from_phone wifi-address.txt "$work/wifi" && phone=$(head -1 "$work/wifi")
  [ -z "$phone" ] || break
done
[ -n "$phone" ] || stop "the iPhone has no Wi-Fi address"

echo "... bench"
count=$(echo "$tests" | wc -l)
minutes=$((10 + 6 * count + 6 * $(echo "$tests" | grep -c '^timing ')))
[ "$minutes" -le 60 ] || minutes=60
bench_up=1
run 120 "$out/bench.log" "$bench" up --phone "$mac" --allow "$phone" --minutes "$minutes" ||
  stop "the bench didn't open: $(tail -3 "$out/bench.log")"
users=$(python3 "$helper" value "$ready" usersFile) || stop "$ready isn't what this script expects"
# The account goes from the bench's own file to the app's, and nowhere else.
device copy to --device "$UDID" --domain-type appDataContainer --domain-identifier "$bundle" \
  --source "$users" --destination Documents/bench-user.json || stop "the bench's account can't be put on the phone"

ended=""
while read -r key method; do
  [ -z "$ended" ] || continue
  echo "... $key"
  unlocked </dev/null
  results=$out/$key
  mkdir "$results"
  # Taken first: only a registration after this is the new test's.
  since=$(python3 "$helper" now)
  # shellcheck disable=SC2086 # --voice or nothing
  python3 "$helper" conduct "$key" "$ready" "$since" $voice >"$results/conduct.log" 2>&1 </dev/null &
  conductor=$!
  allowed=480
  [ "$key" != timing ] || allowed=900
  run $((allowed + 120)) "$results/xcodebuild.log" xcodebuild test-without-building -xctestrun "$testrun" -destination "id=$UDID" \
    -only-testing:"HandsetUITests/HandsetCallTests/$method" -collect-test-diagnostics never \
    -test-timeouts-enabled YES -maximum-test-execution-time-allowance $allowed \
    -resultBundlePath "$results/result.xcresult"
  end_tree "$conductor"
  wait "$conductor" 2>/dev/null
  conductor=""

  # Only a newer bench has this command. Before collect, which clears the calls.
  if "$bench" gaps --help >/dev/null 2>&1; then
    run 60 "$results/gaps.txt" "$bench" gaps --all
  fi
  run 60 "$out/device.log" python3 "$helper" collect "$key" "$ready" "$results"
  run 60 "$out/device.log" xcrun xcresulttool export attachments --path "$results/result.xcresult" \
    --output-path "$work/$key"
  python3 "$helper" attachments "$work/$key" "$results"
  if from_phone events.txt "$results/events.txt"; then
    for name in $(python3 "$helper" call-logs "$results/events.txt"); do
      from_phone "$name" "$results/$name"
    done
  fi

  if grep -q 'STOP: ' "$results/xcodebuild.log"; then
    ended="$key met something unexpected on the phone"
  elif ! grep -Eq "$method\]' (passed|failed)" "$results/xcodebuild.log"; then
    ended="$key gave no result"
  fi
done <<LIST
$tests
LIST

# ---- the report

cp "$(python3 "$helper" value "$ready" traceFile)" "$out/sip_trace.log" 2>/dev/null
[ -z "$ended" ] || say "Stopped early: $ended."
# shellcheck disable=SC2086 # one word for each test
python3 "$helper" report "$out" "$about" $keys | tee -a "$out/summary.txt"
[ "${PIPESTATUS[0]}" -eq 0 ] || failed=1
# After the report, which unpacks the app's logs.
python3 "$root/tool/ios/call_tests_report.py" secrets "$users" "$out" | tee -a "$out/summary.txt"
[ "${PIPESTATUS[0]}" -eq 0 ] || failed=1

take_down
if [ "$failed" -eq 0 ]; then say "All passed. Report: $out/report.md"; else say "Not all passed. Report: $out/report.md"; fi
exit "$failed"
