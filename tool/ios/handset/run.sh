#!/bin/bash
# Runs the iPhone suites (integration_test/) on this Mac's simulator or on an
# iPhone on a cable, and collects pictures, logs and a results table.
# See the usage below, and docs/mobile-ios-handset-tests.md for the items.
#
# The suites use the mock server and the fake engine, inside the app, so no
# phone system is needed and no call is made. A pass here never replaces the
# TestFlight run.
#
# Bash 3.2, as macOS has it.
set -euo pipefail

usage() {
  cat <<'EOF'
tool/ios/handset/run.sh [options]

  --simulator [name|UDID]  a simulator; the default. With no name, one that is
                           shut down, with the artboards' screen size if there is one
  --iphone [UDID]          a paired iPhone on a cable, unlocked
  --suite NAME             one suite (calls, dark, emergency, launcher_guard,
                           lists, me, sign_in); all of them by default
  --out DIR                where the results go (build/ios-handset/<time>)
  --replace-app            go on when the app is already on the device. The run
                           REPLACES AND THEN REMOVES it, with its data
  --check                  only check the tools and the suites, then stop
  --help
EOF
}

say() { printf '%s\n' "$*"; }
die() { printf 'run.sh: %s\n' "$*" >&2; exit 1; }

KIND=simulator WANT='' SUITE=all OUT='' REPLACE=0 CHECK_ONLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --simulator | --iphone)
      KIND=${1#--}
      WANT=''
      case "${2-}" in '' | --*) ;; *) WANT=$2; shift ;; esac
      ;;
    --suite) SUITE=${2-}; shift ;;
    --out) OUT=${2-}; [ -n "$OUT" ] || die '--out needs a folder'; shift ;;
    --replace-app) REPLACE=1 ;;
    --check) CHECK_ONLY=1 ;;
    --help | -h) usage; exit 0 ;;
    *) usage >&2; exit 64 ;;
  esac
  shift || break
done

cd "$(dirname "$0")/../../.."
BUNDLE_ID=au.com.voiceplatform.app
TARGET=integration_test/${SUITE}_test.dart
case "$SUITE" in '' | *[!a-z_]*) die "no suite called '$SUITE'" ;; esac
[ -f "$TARGET" ] || die "no suite called '$SUITE'"

handset() { dart tool/ios/handset/handset.dart "$@"; }

# ------------------------------------------------------------------- checks

[ "$(uname -s)" = Darwin ] || die 'this needs a Mac with Xcode'
for t in xcrun flutter dart git; do
  command -v "$t" >/dev/null || die "$t is not on the PATH"
done
[ -d ios ] || die 'there is no ios/ folder on this branch yet'

# Before anything is built: no suite may reach the real dialler.
handset check-suites || die 'a suite could reach the real dialler; nothing was run'

# Apple documents these only in the tools' own help, so ask that. A missing
# one is found here, not half way through.
help_has() { # <words that must be there> -- <command that prints help>
  local words=''
  while [ "$1" != -- ]; do words="$words $1"; shift; done
  shift
  local text
  text=$("$@" 2>&1) || true
  local w
  for w in $words; do
    case "$text" in *"$w"*) ;; *) die "'$*' doesn't mention $w. Has Xcode changed it?" ;; esac
  done
}
if [ "$KIND" = simulator ]; then
  help_has list boot shutdown get_app_container uninstall -- xcrun simctl help
  # The list of commands leaves this one out.
  help_has Usage: bootstatus -- xcrun simctl help bootstatus
  help_has --json -- xcrun simctl help list
else
  help_has --json-output --timeout -- xcrun devicectl help list devices
  help_has --device --bundle-id -- xcrun devicectl help device info apps
  help_has --device -- xcrun devicectl help device uninstall app
  help_has --domain-type -- xcrun devicectl help device info files
  help_has --source --destination --domain-type -- xcrun devicectl help device copy from
fi
if [ "$CHECK_ONLY" = 1 ]; then
  say 'The tools and the suites are fine.'
  exit 0
fi

# ------------------------------------------------------------ the run's own

STARTED=$(date '+%Y-%m-%d %H:%M:%S')
OUT=${OUT:-build/ios-handset/$(date '+%Y%m%d-%H%M%S')}
[ ! -e "$OUT" ] || die "$OUT exists already"
mkdir -p "$OUT/shots" "$OUT/crashes"
OUT=$(cd "$OUT" && pwd)
TMP=$(mktemp -d)

UDID='' DEVICE_NAME='' DEVICE_OS='' DEVICE_JSON='' BOOTED=0
WE_BOOTED=0  # this script started the simulator
WE_INSTALL=0 # the app wasn't there, or --replace-app: it is ours to remove

app_there() { # yes or no; stops the run when it can't tell
  if [ "$KIND" = simulator ]; then
    if xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" >/dev/null 2>&1; then
      echo yes
    else
      echo no
    fi
  else
    rm -f "$TMP/apps.json"
    xcrun devicectl device info apps --device "$UDID" --bundle-id "$BUNDLE_ID" \
      --json-output "$TMP/apps.json" >/dev/null
    handset app-installed "$TMP/apps.json" "$BUNDLE_ID"
  fi
}

# Undoes what this run did and nothing else.
cleanup() {
  local code=$?
  trap - EXIT INT TERM
  set +e
  if [ "$WE_INSTALL" = 1 ]; then
    # flutter drive removes the app when it ends by itself; this is for a run
    # that was stopped.
    if [ "$(app_there 2>/dev/null)" = yes ]; then
      if [ "$KIND" = simulator ]; then
        xcrun simctl uninstall "$UDID" "$BUNDLE_ID"
      else
        xcrun devicectl device uninstall app --device "$UDID" "$BUNDLE_ID" >/dev/null
      fi
    fi
  fi
  [ "$WE_BOOTED" = 1 ] && xcrun simctl shutdown "$UDID"
  rm -rf "$TMP"
  exit "$code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# --------------------------------------------------------------- the device

if [ "$KIND" = simulator ]; then
  xcrun simctl list devices available iOS --json >"$TMP/devices.json"
else
  xcrun devicectl list devices --timeout 10 --json-output "$TMP/devices.json" >/dev/null
fi
if [ -n "$WANT" ]; then
  PICKED=$(handset "pick-$KIND" "$TMP/devices.json" "$WANT") || exit 3
else
  PICKED=$(handset "pick-$KIND" "$TMP/devices.json") || exit 3
fi
eval "$PICKED"
printf '%s\n' "$DEVICE_JSON" >"$OUT/device.json"
say "Device: $DEVICE_NAME, iOS $DEVICE_OS"

if [ "$KIND" = simulator ] && [ "$BOOTED" = 0 ]; then
  WE_BOOTED=1
  xcrun simctl boot "$UDID"
  # Waits until it can install apps.
  xcrun simctl bootstatus "$UDID" >"$OUT/boot.log"
fi

THERE=$(app_there) || die "can't tell whether the app is on the device already"
if [ "$THERE" = yes ] && [ "$REPLACE" = 0 ]; then
  die "the app is on this device already, perhaps the TestFlight build. The run
would replace it and then remove it, with its data. Use another device, or add
--replace-app if that is fine."
fi
WE_INSTALL=1

# The app's crash logs on the device, to tell this run's from older ones.
list_crashes() { # <file>
  : >"$1"
  if [ "$KIND" = simulator ]; then
    # A simulator's app crashes like any Mac program.
    find "$HOME/Library/Logs/DiagnosticReports" -name 'Runner*.ips' 2>/dev/null |
      sort >"$1" || true
  else
    rm -f "$TMP/files.json"
    if xcrun devicectl device info files --device "$UDID" --domain-type systemCrashLogs \
      --json-output "$TMP/files.json" >/dev/null 2>&1; then
      handset crash-logs "$TMP/files.json" | sort >"$1"
    else
      say "The iPhone's crash logs couldn't be listed." | tee -a "$OUT/notes.log"
    fi
  fi
}
list_crashes "$TMP/crashes.before"

# ------------------------------------------------------------------ the run

say "Results: $OUT"
set +e
VP_OUT=$OUT flutter drive \
  --driver=tool/ios/handset/driver.dart \
  --target="$TARGET" \
  --device-id="$UDID" \
  --debug \
  --dart-define=VP_ENGINE=fake \
  --timeout=3600 \
  --screenshot="$OUT/device-on-failure" \
  2>&1 | tee "$OUT/flutter.log"
RUN=${PIPESTATUS[0]}
set -e

list_crashes "$TMP/crashes.after"
comm -13 "$TMP/crashes.before" "$TMP/crashes.after" >"$TMP/crashes.new"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if [ "$KIND" = simulator ]; then
    cp "$f" "$OUT/crashes/"
  else
    xcrun devicectl device copy from --device "$UDID" --domain-type systemCrashLogs \
      --source "$f" --destination "$OUT/crashes/${f##*/}" >/dev/null ||
      say "A crash log couldn't be copied: ${f##*/}" | tee -a "$OUT/notes.log"
  fi
done <"$TMP/crashes.new"

REPORT=0
handset report "$OUT" "$STARTED" || REPORT=$?
say "Table:    $OUT/results.md"
say "Pictures: $OUT/contact-sheet.html"
[ "$RUN" = 0 ] || say "flutter drive ended with $RUN; see $OUT/flutter.log"
[ "$RUN" = 0 ] && [ "$REPORT" = 0 ]
