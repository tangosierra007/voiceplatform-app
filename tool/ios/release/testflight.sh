#!/bin/bash
# Makes a TestFlight build, and uploads it once the owner has approved that exact
# build. docs/ios/RELEASE.md has the steps.
#
#   testflight.sh check [<version> [<build>]]     lists what is missing before a build
#   testflight.sh prepare [<version> [<build>]]   check, archive and export
#   testflight.sh upload <version> <build>        refuses without the owner's approval
#
# With no version, the one in pubspec.yaml; with no build number, the next one.
# `check` runs anywhere: what needs a Mac, Xcode or the network is listed as not checked.
#
# For people outside the company:
#
#   testflight.sh external check [<version> [<build>]]
#   testflight.sh external prepare [<version> [<build>]]
#   testflight.sh external upload <version> <build>          says what is missing, sends nothing
#   testflight.sh external upload <version> <build> --send   uploads
#
# The two kinds of build can't be swapped: each uploads only as what it was made for.
#
# Everything is kept in ~/VoicePlatformReleases/ios/<version>-<build>, outside the
# repo, with the debug symbols. VP_IOS_RELEASES moves it. If that folder is ever
# lost, set VP_IOS_BUILD_FLOOR to the last build number in App Store Connect.
set -u
. "$(dirname "$0")/common.sh"

releases=${VP_IOS_RELEASES:-$HOME/VoicePlatformReleases/ios}
mkdir -p "$releases" || exit 1
releases=$(cd "$releases" && pwd -P)
case $releases/ in "$root"/*) fail "the releases folder is inside the repo, which is public" ;; esac
chmod 700 "$releases"

external='' emergency_commit='' minimum=''
if [ "${1:-}" = external ]; then
  external=--external
  shift
fi

failed=0 missing=() unchecked=()
# gate <name> <command...>: notes a pass or a fail, and goes on to the next.
gate() {
  local name=$1
  shift
  if "$@" >"$work/gate.log" 2>&1; then
    echo "PASS  $name"
    return 0
  fi
  echo "FAIL  $name"
  tail -15 "$work/gate.log"
  failed=$((failed + 1))
  missing+=("$name: failed, see above")
  return 1
}

# need <name> <command...>: a gate whose every line is a plain reason, for the list
# at the end. In a subshell, so a command that calls `fail` doesn't end the checks.
need() {
  local name=$1 line
  shift
  if ("$@") >"$work/gate.log" 2>&1; then
    echo "PASS  $name"
    return 0
  fi
  echo "FAIL  $name"
  cat "$work/gate.log"
  failed=$((failed + 1))
  while read -r line; do
    [ -z "$line" ] || missing+=("$name: ${line#error: }")
  done <"$work/gate.log"
  return 1
}

skip() { unchecked+=("$1: needs $2"); }

print_list() {
  local item
  echo
  echo "$1"
  shift
  for item in "$@"; do echo "  - $item"; done
}

show_list() {
  [ "${#missing[@]}" -eq 0 ] || print_list "Missing before this build can be uploaded:" "${missing[@]}"
  [ "${#unchecked[@]}" -eq 0 ] || print_list "Not checked:" "${unchecked[@]}"
  local by_hand=("The app is in App Store Connect, with the bundle ID au.com.voiceplatform.app")
  [ "$sign_in" = key ] || by_hand+=("Xcode is signed in to the Apple Account")
  by_hand+=("After prepare: the owner's approval of that exact version and build")
  print_list "For a person, because no script can see it:" "${by_hand[@]}"
}

clean_tree() {
  local changed
  changed=$(git status --porcelain --untracked-files=all) || return 1
  [ -z "$changed" ] || { echo "$changed"; return 1; }
}

# Also that nobody has committed since the checks began: ready.json names the commit.
unchanged() {
  clean_tree || return 1
  [ "$(git rev-parse HEAD)" = "$commit" ] || { echo "  another commit is checked out"; return 1; }
}

no_test_settings() {
  local name bad=0
  for name in VP_TEST_CA_B64 VP_DIAL_ONLY VP_ENGINE DART_DEFINES; do
    [ -z "${!name:-}" ] || { echo "  $name is set: it's for test builds"; bad=1; }
  done
  ! env | grep -oE '^FLUTTER_XCODE_[A-Z_]*' || bad=1
  return $bad
}

# The export options this script relies on, as this Xcode knows them.
xcode_options() {
  local help word words="app-store-connect testFlightInternalTestingOnly manageAppVersionAndBuildNumber uploadSymbols"
  local bad=0
  help=$(xcodebuild -help 2>&1)
  if [ "$sign_in" = key ]; then
    help=$help$(xcrun altool --help 2>&1)
    words="$words authenticationKeyPath --validate-app --api-key"
  fi
  for word in $words; do
    case $help in *"$word"*) ;; *) echo "  Xcode's own help doesn't know $word"; bad=1 ;; esac
  done
  return $bad
}

pub_get() {
  flutter pub get || return 1
  local package
  for package in packages/*/; do
    (cd "$package" && flutter pub get) || return 1
  done
}

# The check that sends 000, 112 and 106 to the phone's own dialler. `swift test`
# also passes when its filter finds nothing, so each class has to be seen to pass.
# A skipped test isn't a pass. ExternalBuildTests is skipped until these builds
# are allowed.
emergency_tests() {
  local log=$work/emergency.log class
  run_emergency_tests >"$log" 2>&1 || { cat "$log"; return 1; }
  for class in EmergencyNumbersTests EmergencyGateTests ExternalBuildTests; do
    grep -qE "Test Suite '$class' passed" "$log" || { echo "  $class didn't run"; return 1; }
  done
  # As XCTest says it, then as Flutter does (+12 ~1).
  if grep -E 'Test skipped|\+[0-9]+ ~[0-9]+' "$log"; then
    echo "  a test was skipped, so they haven't all passed"
    return 1
  fi
  emergency_commit=$commit
}

run_emergency_tests() {
  flutter test test/emergency &&
    (cd packages/call_engine && flutter test test/emergency_rule_test.dart) &&
    (cd packages/vp_linphone && flutter test test/engine_test.dart) &&
    (cd packages/vp_linphone/ios/vp_linphone && VP_CORE_ONLY=1 xcrun swift test --filter 'Emergency|ExternalBuildTests')
}

configure() {
  # VP_ENV and the crash report address are set as Android's Play job sets them.
  # VP_INTERNAL keeps the test error in Me. A build for people outside goes without.
  local internal=--dart-define=VP_INTERNAL=true
  [ -z "$external" ] || internal=''
  logged "$work/flutter.log" flutter build ios --config-only --no-codesign --release \
    --build-name="$version" --build-number="$build" --dart-define=VP_ENV=prod \
    --dart-define=VP_API_BASE="${VP_API_BASE:-}" --dart-define=SENTRY_DSN="${SENTRY_DSN:-}" $internal &&
    tool defines ios/Flutter/Generated.xcconfig "$version" "$build" $external
}

# The app turns itself off below the platform's minimum version. A warning and not
# a gate, as the platform sets it. Nothing is asked of an address that isn't https.
minimum_version() {
  case ${VP_API_BASE:-} in https://*) ;; *) return 0 ;; esac
  curl -fsS --proto '=https' --max-time 15 -H "X-VP-App: ios/$version" \
    "$VP_API_BASE/config?platform=ios" >"$work/config.json" 2>/dev/null || : >"$work/config.json"
  tool minimum "$work/config.json" "$version"
}

# run_checks <version> <build>, both perhaps empty. Goes through every check whatever
# fails, so that one run says it all.
run_checks() {
  local mac=yes server=yes tidy=yes tags
  command -v python3 >/dev/null && command -v git >/dev/null || fail "every check needs python3 and git on the PATH"
  hide_value crash-report-address "${SENTRY_DSN:-}"
  commit=$(git rev-parse HEAD) || exit 1
  version='' build='' sign_in=account
  tags=$(git tag --list 'v*')
  need "Version" tool version pubspec.yaml --given="$1" --releases="$releases" --released="$tags" &&
    version=$(cat "$work/gate.log")
  [ -n "$tags" ] || echo "note  No release tags here, so the version wasn't compared with Android's"
  need "Build number" tool next-build "$releases" --floor="${VP_IOS_BUILD_FLOOR:-}" --given="$2" &&
    build=$(cat "$work/gate.log")
  echo "VoicePlatform ${version:-?} (${build:-?}), commit ${commit:0:9}"

  # Nothing but this folder and this computer's settings.
  need "Server address" tool server "${VP_API_BASE:-}" || server=''
  if need "Team ID" read_team; then read_team; fi
  if need "Signing in" read_sign_in; then read_sign_in; fi
  need "This Mac's tools" mac_tools || mac=''
  gate "Nothing uncommitted" clean_tree || tidy=''
  need "No test settings" no_test_settings
  need "Frameworks and push entitlement in the source" tool source "$root"
  gate "Project files" python3 tool/ios/check_project.py
  if command -v dart >/dev/null; then
    gate "Phone numbers" dart tool/check_phone_numbers.dart
  else
    skip "Phone numbers" "dart on the PATH"
  fi

  if [ -z "$mac" ]; then
    skip "Xcode's export options, packages, analyzer${external:+, emergency check tests} and build settings" "this Mac's tools"
  else
    need "This Xcode has the export options" xcode_options
    if gate "Packages" pub_get; then
      gate "Analyzer" flutter analyze
      [ -z "$external" ] || gate "Emergency check tests" emergency_tests
      if [ -n "$version" ] && [ -n "$build" ] && [ -n "$server" ]; then
        gate "Build settings" configure
      else
        skip "Build settings" "the version, build number and server address"
      fi
    else
      skip "Analyzer${external:+, emergency check tests} and build settings" "the packages, which may need the network"
    fi
    # Flutter may have changed the project, and pub get the lock file.
    [ -z "$tidy" ] || gate "Still nothing uncommitted" unchanged
  fi
  minimum=''
  [ -z "$version" ] || [ -z "$server" ] || minimum=$(minimum_version)
  [ -z "$minimum" ] || echo "$minimum"
}

check() {
  run_checks "$1" "$2"
  show_list
  echo
  passed
  echo "Every check passed. Nothing was built."
}

passed() {
  [ "$failed" -eq 0 ] || fail "$failed check(s) failed, so nothing was built"
  [ "${#unchecked[@]}" -eq 0 ] || fail "some checks couldn't run here, so nothing was built"
}

export_archive() {
  local kind=$1 out=$2
  tool export-options "$kind" "$work/$kind.plist" $external || return 1
  in_ios "$folder/logs/$kind.log" xcodebuild -exportArchive -archivePath "$folder/Runner.xcarchive" \
    -exportPath "$out" -exportOptionsPlist "$work/$kind.plist" -allowProvisioningUpdates ${auth[@]+"${auth[@]}"}
}

# The archive is signed for development. Only the exported app shows what
# TestFlight would get.
exported_app() {
  local app=$work/ipa/Payload/Runner.app
  unzip -q "$folder"/export/*.ipa -d "$work/ipa" || return 1
  codesign --verify --deep --strict "$app" || return 1
  codesign -d --entitlements - --xml "$app" >"$work/entitlements.plist" 2>/dev/null
  tool entitlements "$work/entitlements.plist" && tool app "$app" "$version" "$build" --release
}

archived_app() {
  local app=$folder/Runner.xcarchive/Products/Applications/Runner.app
  tool app "$app" "$version" "$build" --release || return 1
  # Privacy manifests and unused media.
  [ ! -f tool/ios/sdk_frameworks.sh ] || sh tool/ios/sdk_frameworks.sh --check "$app"
}

# Asks Apple whether it would take the build. Nothing goes to testers. altool
# needs a key. With an Apple Account, Xcode 27.3 validates only with the
# destination "upload", and nothing here says that word to Apple before the owner's
# approval. Apple makes the same checks at the upload.
validate() {
  API_PRIVATE_KEYS_DIR=$(dirname "$VP_ASC_KEY_PATH") logged "$folder/logs/validate.log" \
    xcrun altool --validate-app "$folder"/export/*.ipa --platform ios \
    --api-key "$VP_ASC_KEY_ID" --api-issuer "$VP_ASC_ISSUER_ID"
}

prepare() {
  run_checks "$1" "$2"
  [ "$failed" -eq 0 ] && [ "${#unchecked[@]}" -eq 0 ] || show_list
  passed
  folder=$releases/$version-$build
  # Making the folder takes the number, even if a later step fails.
  mkdir "$folder" && mkdir "$folder/logs" || exit 1
  echo "... archiving"
  in_ios "$folder/logs/archive.log" xcodebuild archive -quiet -workspace Runner.xcworkspace -scheme Runner \
    -configuration Release -destination generic/platform=iOS -archivePath "$folder/Runner.xcarchive" \
    -derivedDataPath "$root/build/ios_release/derived" -allowProvisioningUpdates ${auth[@]+"${auth[@]}"} ||
    fail "the archive failed: $folder/logs/archive.log"
  gate "Nothing changed while building" unchanged
  gate "The archived app" archived_app
  gate "Debug symbols" tool symbols "$folder/Runner.xcarchive"
  [ "$failed" -eq 0 ] || fail "the archive isn't fit to export: $folder"
  echo "... exporting"
  export_archive export "$folder/export" >/dev/null ||
    { tail -15 "$folder/logs/export.log"; fail "the export failed: $folder/logs/export.log"; }
  gate "The exported app, signed for TestFlight" exported_app
  local not_asked=''
  if [ "$sign_in" = key ]; then
    gate "Apple's validation" validate
  else
    not_asked="Apple hasn't checked this build. It does at the upload, and emails if it refuses it."
  fi
  [ "$failed" -eq 0 ] || fail "this build can't be uploaded: $folder"
  local line reports=off
  [ -z "${SENTRY_DSN:-}" ] || reports=on
  line=$(tool ready "$folder" "$version" "$build" "$commit" "$reports" \
    ${external:+$external --emergency-tests "$emergency_commit"}) || exit 1
  echo
  echo "Ready, not uploaded: VoicePlatform $version ($build). Our own crash reports are $reports."
  [ -z "$not_asked" ] || echo "$not_asked"
  # Again here, where the owner decides.
  case $minimum in WARN*) echo "$minimum" ;; esac
  if [ -n "$external" ]; then
    echo "This build is for people OUTSIDE the company. The owner (nobody else) reads each line"
    echo "below, checks that it's true today, and saves them all as $folder/approval.txt."
    echo "If one isn't true yet, leave it out: the upload then refuses."
    echo "$line" | sed 's/^/  /'
    return
  fi
  echo "To approve it, the owner (nobody else) saves this one line as $folder/approval.txt:"
  echo "  $line"
}

usage() { sed -n '/^#  *testflight\.sh/s/^# *//p' "$0"; exit 2; }

upload() {
  local send=${3:-} kind="internal only"
  version=$1 build=$2 folder=$releases/$1-$2
  tool may-upload "$folder" "$version" "$build" $external || exit 1
  if [ -n "$external" ]; then
    kind="for external testers"
    if [ "$send" != --send ]; then
      echo "Dry run: VoicePlatform $version ($build) has every confirmation, and nothing was sent."
      echo "To upload it for external testers, run this again with --send."
      return
    fi
  fi
  need_mac
  read_team
  read_sign_in
  echo "Uploading VoicePlatform $version ($build), TestFlight $kind"
  export_archive upload "$folder/upload" ||
    fail "the upload failed: $folder/logs/upload.log. Look in App Store Connect before trying again"
  tool uploaded "$folder"
  echo "Uploaded. Apple emails when it's processed. No tester gets it until it's added to a group."
  [ -z "$external" ] || echo "People outside the company also wait for Apple's Beta App Review."
}

case ${1:-}:$# in
  check:[123]) check "${2:-}" "${3:-}" ;;
  prepare:[123]) prepare "${2:-}" "${3:-}" ;;
  upload:3) upload "$2" "$3" ;;
  upload:4) [ -n "$external" ] && [ "$4" = --send ] || usage; upload "$2" "$3" "$4" ;;
  *) usage ;;
esac
