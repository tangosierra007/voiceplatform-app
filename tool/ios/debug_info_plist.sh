#!/bin/sh
# An Xcode build phase of Runner. A debug build's Info.plist gets:
#
# - the local network usage string: a debug build may reach a test system on the
#   same network; the released app never does, so it must not carry the string.
#   (Flutter adds its own wording to debug and profile builds when there is none.)
# - VPTestCa, the VP_TEST_CA_B64 dart define: the test stack's CA certificate
#   (G8), which the engine then trusts for SIP TLS. Never committed.
#
# A debug or profile build's also gets VPDialOnly, the VP_DIAL_ONLY dart define:
# the only numbers the engine may call. A release build with that define fails, and
# so does any build whose list has a number no lab build may call (dial_list.sh).
set -e
plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"

# Flutter passes the dart defines on as a comma list, each one in base64.
ca="" only=""
for define in $(printf %s "$DART_DEFINES" | tr ',' ' '); do
  pair=$(printf %s "$define" | /usr/bin/base64 --decode)
  case "$pair" in
    VP_TEST_CA_B64=*) ca=${pair#VP_TEST_CA_B64=} ;;
    VP_DIAL_ONLY=?*) only=${pair#VP_DIAL_ONLY=} ;;
  esac
done

# put <key> <value>, or takes the key out: an earlier build may have left one.
put() {
  if [ -n "$2" ]; then
    /usr/bin/plutil -replace "$1" -string "$2" "$plist"
  else
    /usr/bin/plutil -remove "$1" "$plist" 2>/dev/null || true
  fi
}

if [ "$CONFIGURATION" != Debug ] && [ "$CONFIGURATION" != Profile ]; then
  [ -z "$only" ] || { echo "error: VP_DIAL_ONLY is for test builds, never a release" >&2; exit 1; }
  exit 0
fi
[ -z "$only" ] || /bin/sh "$(dirname "$0")/dial_list.sh" "$only"
put VPDialOnly "$only"
[ "$CONFIGURATION" = Debug ] || exit 0
put NSLocalNetworkUsageDescription "This test build connects to a test phone system on your network."
put VPTestCa "$ca"
