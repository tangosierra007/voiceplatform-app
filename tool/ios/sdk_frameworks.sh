#!/bin/sh
# Finishes liblinphone's frameworks inside the built app. Belledonne ships them
# without privacy manifests and with 9.3 MB of sample media we don't use, so this
# puts a manifest in each one that needs it, removes the media, and signs each
# framework it changed again. docs/ios/SDK_AUDIT.md says why.
#
#   (no arguments)       as Runner's last build phase, on the app being built
#   --check Runner.app   changes nothing: is this app what the phase leaves?
#
# The phase must run after Xcode has copied and signed the frameworks. Being last
# isn't enough: Xcode embeds a Swift package's frameworks alongside the build
# phases, not in one. The phase's input files are what make it wait: each
# framework (written by the copy) and its _CodeSignature (written by the signing).
#
# Anything unexpected stops the build. After an SDK upgrade, repeat the audit and
# correct the lists here. Test: python3 tool/ios/sdk_frameworks_test.py
set -eu

fail() { echo "error: liblinphone's frameworks: $*" >&2; exit 1; }

manifests=$(cd "$(dirname "$0")" && pwd)/sdk_privacy

# Everything Package.swift pins. Nothing links bctoolbox-ios: bctoolbox opens it by
# path, and throws if it's missing, so the app would crash as it first registers.
all="bctoolbox bctoolbox-ios belcard belle-sip belr lime linphone mbedcrypto mbedtls mbedx509 mediastreamer2 ortp"
need_manifest="bctoolbox belle-sip linphone mbedx509 mediastreamer2"
# Loaded by name while the app runs.
keep="belcard/vcard_grammar.belr belcard/vcard3_grammar.belr
  belle-sip/sdp_grammar.belr belle-sip/sip_grammar.belr
  linphone/cpim_grammar.belr linphone/ics_grammar.belr linphone/identity_grammar.belr linphone/mwi_grammar.belr
  linphone/ringback.wav linphone/rootca.pem"
# All in linphone.framework.
unused_media="dont_wait_too_long.mkv four_hands_together.mkv house_keeping.mkv its_a_game.mkv
  leaving_dreams.mkv notes_of_the_optimistic.mkv silence.mkv soft_as_snow.mkv
  hello8000.wav hello16000.wav incoming_chat.wav oldphone-mono.wav toy-mono.wav"

is_ours() { grep -q "Added by VoicePlatform" "$1"; }

check_expected() {
  for name in $all; do
    [ -s "$frameworks/$name.framework/$name" ] || fail "$name.framework/$name isn't in $frameworks"
  done
  for file in $keep; do
    [ -s "$frameworks/${file%%/*}.framework/${file#*/}" ] || fail "${file#*/} is missing from ${file%%/*}.framework"
  done
  for path in "$frameworks"/linphone.framework/*.mkv "$frameworks"/linphone.framework/*.wav; do
    [ -e "$path" ] || continue
    case " $(echo $unused_media) ringback.wav " in
      *" ${path##*/} "*) ;;
      *) fail "${path##*/} is new: is it needed, or unused media?" ;;
    esac
  done
}

if [ "${1:-}" = --check ]; then
  frameworks="${2:?which app?}/Frameworks"
  check_expected
  for name in $need_manifest; do
    cmp -s "$manifests/$name.xcprivacy" "$frameworks/$name.framework/PrivacyInfo.xcprivacy" ||
      fail "$name.framework doesn't have our privacy manifest"
  done
  for file in $unused_media; do
    [ ! -e "$frameworks/linphone.framework/$file" ] || fail "$file is still in linphone.framework"
  done
  echo "liblinphone's frameworks: as they should be in $2"
  exit 0
fi

[ "${ENABLE_USER_SCRIPT_SANDBOXING:-NO}" != YES ] ||
  fail "ENABLE_USER_SCRIPT_SANDBOXING is YES, and a sandboxed script can't change them. Set it to NO, as Flutter needs too"
frameworks="${TARGET_BUILD_DIR:?run this from Xcode}/${FRAMEWORKS_FOLDER_PATH:?run this from Xcode}"

# Sign as Xcode does. A simulator build needs no certificate and gets no new signature.
sign=yes
if [ "${PLATFORM_NAME:?run this from Xcode}" != iphoneos ] || [ "${CODE_SIGNING_ALLOWED:-YES}" = NO ]; then
  sign=no
elif [ -z "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
  [ "${CODE_SIGNING_REQUIRED:-YES}" = NO ] || fail "this build is to be signed, but Xcode gave no identity"
  sign=no
fi

# Every check comes before the first change.
check_expected
for name in $need_manifest; do
  framework=$frameworks/$name.framework
  [ -s "$manifests/$name.xcprivacy" ] || fail "$manifests/$name.xcprivacy is missing"
  if [ -e "$framework/PrivacyInfo.xcprivacy" ]; then
    is_ours "$framework/PrivacyInfo.xcprivacy" || fail "$name.framework now has its own privacy manifest: use that one"
  elif [ "$name" = linphone ]; then
    # No manifest means this copy is untouched, so all the media should be there.
    for file in $unused_media; do
      [ -e "$framework/$file" ] || fail "$file isn't in linphone.framework any more: take it off the list"
    done
  fi
  [ "$sign" = no ] || [ -d "$framework/_CodeSignature" ] ||
    fail "Xcode hasn't signed $name.framework yet, so this ran too early: check the build phase's input files"
done

for name in $need_manifest; do
  framework=$frameworks/$name.framework
  # The manifest goes in first. It marks a changed copy, so a build stopped
  # halfway through the media is finished by the next one, not refused.
  cp "$manifests/$name.xcprivacy" "$framework/PrivacyInfo.xcprivacy"
  if [ "$name" = linphone ]; then
    for file in $unused_media; do rm -f "$framework/$file"; done
  fi
  # Always, even if nothing changed this time: a stopped build may have left it
  # changed and unsigned. The same files and identity give the same code hash.
  if [ "$sign" = yes ]; then
    # Unquoted on purpose: the flags are a list, such as a keychain to use.
    codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} --timestamp=none \
      --preserve-metadata=identifier,entitlements,flags "$framework" ||
      fail "codesign couldn't sign $name.framework"
  fi
done

if [ "$sign" = yes ]; then signed="signed again"; else signed="not signed (simulator or unsigned build)"; fi
echo "liblinphone's frameworks: manifests in, sample media out, $signed"
