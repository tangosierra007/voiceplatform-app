#!/bin/sh
# Checks a VP_DIAL_ONLY list, like *43,202: exit 1, and says why, if it has a
# number that no lab build may call. device.sh and the Xcode build phase ask it,
# so such a build is never made. The app has the same rule (EngineDialOnly.swift,
# dial_only.dart): from a list like that it calls nobody.
set -fu
list=${1-} count=0
no() { echo "error: VP_DIAL_ONLY has $1, which no lab build may call" >&2; exit 1; }
case $list in *[!0-9*#,]*) echo "error: VP_DIAL_ONLY takes numbers, like *43,202" >&2; exit 1 ;; esac
for number in $(printf %s "$list" | tr ',' ' '); do
  count=$((count + 1))
  digits=$(printf %s "$number" | tr -cd 0-9)
  case $number in 1831* | 1832* | '#31#'* | '*31#'*) no "a caller-ID prefix ($number)" ;; esac
  case $digits in
    112 | 106 | 61000 | 61112 | 61106) no "an emergency number" ;;
    0*) no "a number with a 0 in front ($number)" ;;
    201) no "a reserved extension ($number)" ;;
    ??????*) no "a number that is too long for an extension ($number)" ;;
  esac
done
[ "$count" -gt 0 ] || { echo "error: VP_DIAL_ONLY takes numbers, like *43,202" >&2; exit 1; }
