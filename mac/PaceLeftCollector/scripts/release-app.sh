#!/bin/bash
# Makes the PaceLeft.app other people can download: Release archive, Developer ID signature,
# CloudKit production, notarization, stapling, and a Gatekeeper check. It uploads the app to
# Apple's notary service and nowhere else. What you need first: docs/build.md.
#
#   scripts/release-app.sh --check      # only list what is missing
#   scripts/release-app.sh --rehearse   # build and check with your development certificate;
#                                       # nothing is uploaded and no download is made
#   scripts/release-app.sh              # mac/PaceLeftCollector/build/release/PaceLeft.zip
#
#   --allow-provisioning-updates        # let Xcode create or update the Developer ID
#                                       # provisioning profile in your Apple account
#   PACELEFT_NOTARY_PROFILE=...         # notarytool keychain profile (default: paceleft-notary)
set -euo pipefail

MODE=release
PROVISIONING=()
for arg in "$@"; do
  case "$arg" in
    --check) MODE=check ;;
    --rehearse) MODE=rehearse ;;
    --allow-provisioning-updates) PROVISIONING=(-allowProvisioningUpdates) ;;
    *) sed -n '2,15s/^# \{0,1\}//p' "$0"; exit 2 ;;
  esac
done

cd "$(dirname "$0")/.."
ROOT=$(cd ../.. && pwd)
PROJECT="$ROOT/mac/PaceLeftMac.xcodeproj"
NOTARY_PROFILE=${PACELEFT_NOTARY_PROFILE:-paceleft-notary}

step() { printf '\n==> %s\n' "$1"; }
fail() { printf 'error: %s\n' "$1" >&2; exit 1; }

# --- What is needed ---------------------------------------------------------------------------

step "Checking requirements"
SETTINGS=$(xcodebuild -project "$PROJECT" -scheme PaceLeft -configuration Release -showBuildSettings 2>/dev/null) \
  || fail "xcodebuild can't read the project. Is Xcode selected (xcode-select or DEVELOPER_DIR)?"
setting() { sed -n "s/^ *$1 = //p" <<<"$SETTINGS" | head -1; }
TEAM=$(setting DEVELOPMENT_TEAM)
BUNDLE_ID=$(setting PRODUCT_BUNDLE_IDENTIFIER)
CONTAINER=$(setting PACELEFT_ICLOUD_CONTAINER)
ENTITLEMENTS=$(setting CODE_SIGN_ENTITLEMENTS)
VERSION=$(setting MARKETING_VERSION)

MISSING=0
missing() { printf '  missing: %s\n' "$1"; MISSING=1; }
[ -n "$TEAM" ] || missing "PACELEFT_TEAM_ID in ios/Config/Local.xcconfig"
case "$BUNDLE_ID" in com.example.*) missing "PACELEFT_BUNDLE_ID in ios/Config/Local.xcconfig" ;; esac
case "$CONTAINER" in iCloud.?*) ;; *) missing "PACELEFT_ICLOUD_CONTAINER in ios/Config/Local.xcconfig" ;; esac
case "$ENTITLEMENTS" in *iCloud*) ;; *) missing "PACELEFT_MAC_ENTITLEMENTS in ios/Config/Local.xcconfig" ;; esac
if [ "$MODE" != rehearse ]; then
  IDENTITIES=$(security find-identity -v -p codesigning)
  grep -q "\"Developer ID Application: .*($TEAM)\"" <<<"$IDENTITIES" \
    || missing "a Developer ID Application certificate, with its private key, for your team"
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
    || missing "working notarytool credentials named '$NOTARY_PROFILE'"
  [ -z "$(git -C "$ROOT" status --porcelain)" ] || missing "a clean git checkout (commit your changes first)"
fi
[ "$MISSING" = 0 ] || fail "see docs/build.md, \"A download for other people\""
echo "  ok"
[ "$MODE" != check ] || exit 0

# --- Build ------------------------------------------------------------------------------------

if [ "$MODE" = release ]; then
  OUT="$PWD/build/release"; METHOD=developer-id; AUTHORITY="Developer ID Application: "
else
  OUT="$PWD/build/rehearsal"; METHOD=debugging; AUTHORITY="Apple Development: "
fi
# A release starts from nothing; a rehearsal reuses compiled files to finish sooner.
[ "$MODE" = rehearse ] || rm -rf "$OUT"
rm -rf "$OUT/PaceLeft.xcarchive" "$OUT/export"
mkdir -p "$OUT"
ARCHIVE="$OUT/PaceLeft.xcarchive"
APP="$OUT/export/PaceLeft.app"

# Runs a command with its output in a log, and shows the end of the log only if it fails.
logged() {
  local log="$OUT/$1.log"; shift
  "$@" >"$log" 2>&1 || { tail -40 "$log" >&2; fail "failed; full log: $log"; }
}

step "Archiving PaceLeft $VERSION"
logged archive xcodebuild archive -project "$PROJECT" -scheme PaceLeft -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$OUT/DerivedData" -archivePath "$ARCHIVE"

step "Exporting with the '$METHOD' signature"
cat >"$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>$METHOD</string>
	<key>destination</key><string>export</string>
	<key>signingStyle</key><string>automatic</string>
	<key>teamID</key><string>$TEAM</string>
	<key>iCloudContainerEnvironment</key><string>Production</string>
</dict>
</plist>
PLIST
logged export xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" ${PROVISIONING[@]+"${PROVISIONING[@]}"}

# --- Checks -----------------------------------------------------------------------------------

entitlement() { # app-or-tool key; empty if absent
  codesign -d --entitlements - --xml "$1" 2>/dev/null >"$OUT/entitlements.plist" || return 0
  [ -s "$OUT/entitlements.plist" ] || return 0
  /usr/libexec/PlistBuddy -c "Print :$2" "$OUT/entitlements.plist" 2>/dev/null || true
}

check_app() {
  local app="$1" code info
  codesign --verify --deep --strict "$app" || fail "the signature is not valid"
  for code in "$app/Contents/MacOS/PaceLeft" "$app/Contents/MacOS/paceleft-collector"; do
    [ -x "$code" ] || fail "$(basename "$code") is not in the app"
    info=$(codesign -dvv "$code" 2>&1)
    grep -q "^Authority=$AUTHORITY" <<<"$info" || fail "$(basename "$code") has the wrong certificate"
    grep -q "^TeamIdentifier=$TEAM$" <<<"$info" || fail "$(basename "$code") is signed by another team"
    grep -Eq '^CodeDirectory .*flags=.*runtime' <<<"$info" || fail "$(basename "$code") has no hardened runtime"
    [ "$(lipo -archs "$code" | tr ' ' '\n' | sort | xargs)" = "arm64 x86_64" ] || fail "$(basename "$code") is not universal"
    if [ "$MODE" = release ]; then
      grep -q '^Timestamp=' <<<"$info" || fail "$(basename "$code") has no secure timestamp"
      [ "$(entitlement "$code" com.apple.security.get-task-allow)" != true ] \
        || fail "$(basename "$code") allows debugging"
    fi
    # The public download must not show where it was built.
    if LC_ALL=C grep -aqF -e "$HOME" -e "$ROOT" "$code"; then
      fail "$(basename "$code") contains a path from this Mac"
    fi
  done
  [ "$(entitlement "$app" com.apple.developer.icloud-container-environment)" = Production ] \
    || fail "the app does not use CloudKit production"
  [ "$(entitlement "$app" com.apple.developer.icloud-container-identifiers:0)" = "$CONTAINER" ] \
    || fail "the app has the wrong iCloud container"
  [ "$(/usr/libexec/PlistBuddy -c 'Print :PaceLeftICloudContainer' "$app/Contents/Info.plist")" = "$CONTAINER" ] \
    || fail "Info.plist has the wrong iCloud container"

  [ -f "$app/Contents/Resources/AppIcon.icns" ] || fail "the app has no icon"

  # macOS refuses to open an app whose profile doesn't cover its iCloud entitlements.
  local profile="$OUT/profile.plist"
  security cms -D -i "$app/Contents/embedded.provisionprofile" >"$profile" 2>/dev/null \
    || fail "the app has no provisioning profile"
  /usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.icloud-container-environment' "$profile" 2>/dev/null \
    | grep -qw Production || fail "the provisioning profile does not allow CloudKit production"
  if [ "$MODE" = release ]; then
    [ "$(/usr/libexec/PlistBuddy -c 'Print :ProvisionsAllDevices' "$profile" 2>/dev/null)" = true ] \
      || fail "the provisioning profile is not for every Mac"
  fi
  rm -f "$profile" "$OUT/entitlements.plist"

  "$app/Contents/MacOS/paceleft-collector" help >/dev/null || fail "paceleft-collector does not run"
}

step "Checking the app"
check_app "$APP"
echo "  signatures, hardened runtime, CloudKit production, arm64 and x86_64: ok"

if [ "$MODE" = rehearse ]; then
  step "Rehearsal finished"
  echo "  Don't give this build to anyone: its development profile lists your devices."
  echo "  Not covered: Developer ID, notarization, stapling, Gatekeeper, opening the app."
  exit 0
fi

# --- Notarize ---------------------------------------------------------------------------------

step "Notarizing (usually a few minutes)"
ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
RESULT="$OUT/notarization.plist"
xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait \
  --output-format plist >"$RESULT" || true
STATUS=$(/usr/libexec/PlistBuddy -c 'Print :status' "$RESULT" 2>/dev/null || true)
if [ "$STATUS" != Accepted ]; then
  ID=$(/usr/libexec/PlistBuddy -c 'Print :id' "$RESULT" 2>/dev/null || true)
  [ -z "$ID" ] || xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" >&2 || true
  fail "Apple did not accept the app (${STATUS:-no answer})"
fi
rm "$OUT/notarize.zip"
xcrun stapler staple -q "$APP"

step "Packing and checking the download"
ZIP="$OUT/PaceLeft.zip"
# Without extended attributes: as "._" files they would break the signature for people who use unzip.
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
# Check what people will get, not what went into it.
unzip -q "$ZIP" -d "$OUT/unpacked"
check_app "$OUT/unpacked/PaceLeft.app"
xcrun stapler validate -q "$OUT/unpacked/PaceLeft.app" || fail "the notarization ticket is missing"
GATEKEEPER=$(spctl --assess --type execute -vv "$OUT/unpacked/PaceLeft.app" 2>&1) || fail "Gatekeeper rejects the app"
grep -q '^source=Notarized Developer ID$' <<<"$GATEKEEPER" || fail "Gatekeeper does not see the notarization"
rm -rf "$OUT/unpacked"

step "PaceLeft $VERSION is ready"
echo "  $ZIP"
echo "  SHA-256: $(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "  Before publishing: open it on a Mac, and deploy the CloudKit schema to production (docs/build.md)."
