#!/bin/bash
# Builds the iPhone app signed for development, puts it on the iPhone that is
# connected by cable, starts it and keeps its log.
#
#   tool/ios/release/device.sh [--mode release|profile|debug|push-proof] [--device NAME]
#                              [--seconds N] [--define NAME=VALUE]... [--no-install]
#
#   --mode     release (the default) is closest to TestFlight. iOS runs a debug
#              build only with a debugger attached, so `flutter run` starts that one.
#              push-proof is for tool/ios/push_proof.py: Swift in debug, for its
#              recorder, and Dart in profile, so that it runs with no debugger. It
#              is only installed, on top of an app that is signed in already.
#   --device   which iPhone, when more than one is connected
#   --seconds  stop the log, and the app, after this long. Without it: Ctrl-C.
#   --define   as Flutter's --dart-define. VP_TEST_CA_B64 needs debug or push-proof.
#              VP_DIAL_ONLY=*43,202 lets the app call those numbers only, and sends
#              no push token: debug and profile builds only. 201, an emergency
#              number and anything with a 0 or + in front are refused.
#   --no-install  build and check only, and say where the app is. No iPhone is
#              needed or touched, so one can be in use meanwhile. Not with --device
#              or --seconds. The next build of the same mode replaces the app.
#
# Log: build/ios_device/<time>/app.log. docs/ios/RELEASE.md has the set-up.
set -u
. "$(dirname "$0")/common.sh"

mode=release dart=() device='' seconds='' dial_only='' defines=() names=' ' install=yes
while [ $# -gt 0 ]; do
  if [ "$1" = --no-install ]; then install=no; shift; continue; fi
  [ $# -ge 2 ] || fail "$1 needs a value"
  case $1 in
    --mode) mode=$2 ;;
    --device) device=$2 ;;
    --seconds) seconds=$2 ;;
    --define) defines+=("--dart-define=$2"); names="$names${2%%=*} "
      case $2 in VP_DIAL_ONLY*) dial_only=${2#*=}; "$root/tool/ios/dial_list.sh" "$dial_only" || exit 1 ;; esac ;;
    *) fail "unknown option $1" ;;
  esac
  shift 2
done
case $mode in
  release) configuration=Release ;;
  profile) configuration=Profile ;;
  debug) configuration=Debug ;;
  push-proof)
    [ -z "$dial_only" ] || fail "VP_DIAL_ONLY sends no push token, so it can't go with push-proof"
    configuration=Debug dart=(FLUTTER_BUILD_MODE=profile) ;;
  *) fail "--mode is release, profile, debug or push-proof" ;;
esac
case $seconds in *[!0-9]*) fail "--seconds takes a whole number" ;; esac
[ "$install" = yes ] || [ -z "$device$seconds" ] || fail "--no-install uses no iPhone, so it can't go with --device or --seconds"
case $names in *' VP_TEST_CA_B64 '*) [ "$configuration" = Debug ] || fail "VP_TEST_CA_B64 only works with --mode debug or push-proof" ;; esac
[ -z "$dial_only" ] || [ "$mode" != release ] || fail "VP_DIAL_ONLY is never for a release build"
case $names in
  *' VP_API_BASE '*) ;;
  *)
    [ -n "${VP_API_BASE:-}" ] || fail "no server: set VP_API_BASE, or give --define VP_API_BASE=https://..."
    defines+=("--dart-define=VP_API_BASE=$VP_API_BASE") ;;
esac
# A build put on a phone by cable is ours: it keeps the test error in Me.
case $names in *' VP_INTERNAL '*) ;; *) defines+=("--dart-define=VP_INTERNAL=true") ;; esac
# A debug build would use the made-up phone engine otherwise.
case $names in *' VP_ENGINE '*) ;; *) defines+=("--dart-define=VP_ENGINE=linphone") ;; esac

need_mac
read_team
read_sign_in

logs=$root/build/ios_device/$(date +%Y%m%d-%H%M%S)
mkdir -p "$logs"

destination=generic/platform=iOS
if [ "$install" = yes ]; then
  xcrun devicectl list devices --json-output "$work/devices.json" >/dev/null ||
    fail "devicectl can't list the phones: open Xcode once and finish its set-up"
  phone=$(tool phone "$work/devices.json" --device "$device") || exit 1
  hide_value phone "$phone"
  hide_value phone-name "$device"
  destination=id=$phone
fi

version=$(tool version pubspec.yaml) || exit 1
# Count 0: never the number of a TestFlight build.
build=$(tool next-build "$work" --device) || exit 1

echo "Building $version ($build), $mode"
logged "$logs/flutter.log" flutter build ios --config-only --no-codesign "--$(echo "$configuration" | tr DPR dpr)" \
  --build-name="$version" --build-number="$build" "${defines[@]}" >/dev/null ||
  { tail -20 "$logs/flutter.log"; fail "Flutter couldn't set the build up: $logs/flutter.log"; }
derived=$root/build/ios_device/derived
app=$derived/Build/Products/$configuration-iphoneos/Runner.app
# An app from an earlier build must not be installed if this one makes none.
rm -rf "$app"
in_ios "$logs/xcodebuild.log" xcodebuild build -quiet -workspace Runner.xcworkspace -scheme Runner \
  -configuration "$configuration" -destination "$destination" -derivedDataPath "$derived" \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration ${auth[@]+"${auth[@]}"} ${dart[@]+"${dart[@]}"} ||
  fail "the build failed: $logs/xcodebuild.log"
tool app "$app" "$version" "$build" --dial-only "$dial_only" || fail "the app isn't what it should be"

[ -z "$dial_only" ] || echo "This build calls only $dial_only, and sends no push token"
if [ "$install" = no ]; then
  echo "Built, and not installed: $app"
  echo "To install it: xcrun devicectl device install app --device NAME \"$app\""
  exit 0
fi
stop=()
[ -z "$seconds" ] || stop=(--seconds "$seconds")
echo "Starting it. Log: $logs/app.log"
if [ "$mode" = debug ]; then
  # Flutter's restart key (R) compiles Dart again with these defines. Without
  # them it would leave an app with no server, no real engine and no call list.
  tool run --values "$hide" --log "$logs/app.log" --stop-is-fine ${stop[@]+"${stop[@]}"} -- \
    flutter run --debug -d "$phone" --use-application-binary "$app" "${defines[@]}" ||
    fail "it didn't start, or ended badly: $logs/app.log"
  exit 0
fi
logged "$logs/install.log" xcrun devicectl device install app --device "$phone" "$app" ||
  fail "it couldn't be installed: $logs/install.log"
if [ "$mode" = push-proof ]; then
  echo "Installed, and not started. Next: python3 tool/ios/push_proof.py start"
  exit 0
fi
# OS_ACTIVITY_DT_MODE sends NSLog and os_log to the console too, as Flutter does.
tool run --values "$hide" --log "$logs/app.log" --stop-is-fine ${stop[@]+"${stop[@]}"} -- \
  xcrun devicectl device process launch --device "$phone" --console \
  --environment-variables '{"OS_ACTIVITY_DT_MODE": "enable"}' au.com.voiceplatform.app ||
  fail "it didn't start (is the iPhone unlocked?), or ended badly: $logs/app.log"
