# Shared by device.sh and testflight.sh, which source it. Not run by itself.
# Written for the bash 3.2 that comes with macOS.

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)
cd "$root" || exit 1
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
hide=$work/hide
flutter_version=3.50.4

tool() { python3 -I -S "$root/tool/ios/release/release_tool.py" "$@"; }
fail() { echo "error: $*" >&2; exit 1; }
# hide_value <label> <value>: never on screen or in a log from here on.
hide_value() { [ -z "$2" ] || printf '%s\t%s\n' "$1" "$2" >>"$hide"; }
# logged <log> <command...>: runs it with those values taken out of its output.
logged() { local log=$1; shift; tool run --values "$hide" --log "$log" -- "$@"; }
in_ios() { local log=$1; shift; tool run --values "$hide" --log "$log" --cwd "$root/ios" -- "$@"; }

# The Mac's own settings, outside the repo: lines of NAME=value, read as text and
# never run. A variable that is already set wins.
read_settings() {
  local file=${VP_IOS_CONFIG:-$HOME/.voiceplatform/ios-release.conf} name value
  [ -f "$file" ] || return 0
  while IFS='=' read -r name value || [ -n "$name" ]; do
    case $name in
      VP_APPLE_TEAM_ID | VP_ASC_KEY_PATH | VP_ASC_KEY_ID | VP_ASC_ISSUER_ID | VP_API_BASE | SENTRY_DSN)
        [ -n "${!name:-}" ] || printf -v "$name" '%s' "$value" ;;
      '' | '#'*) ;;
      *) fail "$file has a line that isn't one of our settings" ;;
    esac
  done <"$file"
}

# Says everything that isn't right with this computer, not only the first thing.
mac_tools() {
  [ "$(uname)" = Darwin ] || { echo "this needs a Mac"; return 1; }
  local name bad=0
  for name in flutter dart git python3 xcodebuild xcrun codesign; do
    command -v "$name" >/dev/null || { echo "$name isn't on the PATH"; bad=1; }
  done
  if command -v flutter >/dev/null; then
    flutter --version 2>/dev/null | grep -qF "Flutter $flutter_version " || { echo "Flutter isn't $flutter_version"; bad=1; }
  fi
  return $bad
}

need_mac() {
  local problems
  problems=$(mac_tools) || fail "$problems"
}

# The Team ID: VP_APPLE_TEAM_ID, or ios/Flutter/Signing.local.xcconfig.
read_team() {
  local file=$root/ios/Flutter/Signing.local.xcconfig
  # It would override every setting of the build, without a trace in the repo.
  [ -z "${XCODE_XCCONFIG_FILE:-}" ] || fail "XCODE_XCCONFIG_FILE is set: unset it"
  team=${VP_APPLE_TEAM_ID:-}
  if [ -n "$team" ]; then
    # A file, not an argument: xcodebuild prints its arguments.
    (umask 077; echo "DEVELOPMENT_TEAM = $team" >"$work/team.xcconfig")
    export XCODE_XCCONFIG_FILE=$work/team.xcconfig
  elif [ -f "$file" ]; then
    git ls-files --error-unmatch "$file" >/dev/null 2>&1 && fail "git tracks Signing.local.xcconfig, and the repo is public"
    team=$(sed -nE 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*"?([A-Za-z0-9]*).*/\1/p' "$file" | tail -1)
  fi
  [ -n "$team" ] || fail "no Team ID: set VP_APPLE_TEAM_ID, or fill in ios/Flutter/Signing.local.xcconfig"
  [[ $team =~ ^[A-Z0-9]{10}$ ]] || fail "the Team ID isn't ten capitals and digits"
  hide_value team "$team"
}

# How Xcode signs in: an API key when all three settings are there, otherwise the
# Apple Account in Xcode's settings. Fills auth[].
read_sign_in() {
  auth=()
  local set=0
  [ -z "${VP_ASC_KEY_PATH:-}" ] || set=$((set + 1))
  [ -z "${VP_ASC_KEY_ID:-}" ] || set=$((set + 1))
  [ -z "${VP_ASC_ISSUER_ID:-}" ] || set=$((set + 1))
  case $set in
    0) sign_in=account; echo "Signing in: the Apple Account in Xcode" ;;
    3)
      tool key "$VP_ASC_KEY_PATH" "$VP_ASC_KEY_ID" "$root" || exit 1
      hide_value key-path "$VP_ASC_KEY_PATH"
      hide_value key-id "$VP_ASC_KEY_ID"
      hide_value issuer "$VP_ASC_ISSUER_ID"
      sign_in=key
      auth=(-authenticationKeyPath "$VP_ASC_KEY_PATH" -authenticationKeyID "$VP_ASC_KEY_ID"
        -authenticationKeyIssuerID "$VP_ASC_ISSUER_ID")
      echo "Signing in: an App Store Connect API key" ;;
    *) fail "an API key needs all three: VP_ASC_KEY_PATH, VP_ASC_KEY_ID and VP_ASC_ISSUER_ID" ;;
  esac
}

# permission_handler reads this file to decide which permissions to compile in.
export PERMISSION_HANDLER_INFO_PLIST=$root/ios/Runner/Info.plist

read_settings
