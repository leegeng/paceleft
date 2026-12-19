#!/bin/bash
# Sends the iPhone app and widget to App Store Connect for TestFlight, using CloudKit production
# like the downloadable Mac app. What you need first: docs/build.md.
#
#   ios/scripts/testflight.sh --check      # only list what is missing
#   ios/scripts/testflight.sh --rehearse   # build and check with your development certificate;
#                                          # nothing is uploaded
#   ios/scripts/testflight.sh --upload     # build, check and upload
#
# --upload uses the Apple Account signed in to Xcode. It lets Xcode create the distribution
# certificate and App Store profiles in your team if they don't exist yet. Testers get nothing
# until you add the build to a group in App Store Connect.
set -euo pipefail

case "${1:-}" in
  --check) MODE=check ;;
  --rehearse) MODE=rehearse ;;
  --upload) MODE=upload ;;
  *) sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac

cd "$(dirname "$0")/.."
ROOT=$(cd .. && pwd)
PROJECT="$ROOT/ios/PaceLeft.xcodeproj"

step() { printf '\n==> %s\n' "$1"; }
fail() { printf 'error: %s\n' "$1" >&2; exit 1; }

# --- What is needed ---------------------------------------------------------------------------

step "Checking requirements"
SETTINGS=$(xcodebuild -project "$PROJECT" -scheme PaceLeft -configuration Release \
  -destination 'generic/platform=iOS' -showBuildSettings 2>/dev/null) \
  || fail "xcodebuild can't read the project. Is Xcode selected (xcode-select or DEVELOPER_DIR)?"
setting() { sed -n "s/^ *$1 = //p" <<<"$SETTINGS" | head -1; }
TEAM=$(setting DEVELOPMENT_TEAM)
BUNDLE_ID=$(setting PACELEFT_BUNDLE_ID)
APP_GROUP=$(setting PACELEFT_APP_GROUP)
CONTAINER=$(setting PACELEFT_ICLOUD_CONTAINER)
VERSION=$(setting MARKETING_VERSION)

MISSING=0
missing() { printf '  missing: %s\n' "$1"; MISSING=1; }
LOCAL="in ios/Config/Local.xcconfig"
[ -n "$TEAM" ] || missing "PACELEFT_TEAM_ID $LOCAL"
case "$BUNDLE_ID" in com.example.*) missing "PACELEFT_BUNDLE_ID $LOCAL" ;; esac
case "$APP_GROUP" in group.com.example.*) missing "PACELEFT_APP_GROUP $LOCAL" ;; esac
case "$CONTAINER" in iCloud.?*) ;; *) missing "PACELEFT_ICLOUD_CONTAINER $LOCAL" ;; esac
case "$(setting PACELEFT_APP_ENTITLEMENTS)" in *iCloud*) ;; *) missing "PACELEFT_APP_ENTITLEMENTS $LOCAL" ;; esac
case "$(setting PACELEFT_WIDGET_ENTITLEMENTS)" in *iCloud*) ;; *) missing "PACELEFT_WIDGET_ENTITLEMENTS $LOCAL" ;; esac
if [ "$MODE" != rehearse ]; then
  [ -z "$(git -C "$ROOT" status --porcelain)" ] || missing "a clean git checkout (commit your changes first)"
fi
[ "$MISSING" = 0 ] || fail "see docs/build.md, \"The iPhone app on TestFlight\""
echo "  ok"
if [ "$MODE" = check ]; then
  echo "  Not checked here: the app record in App Store Connect, and the Apple Account in Xcode."
  exit 0
fi

# --- Build ------------------------------------------------------------------------------------

if [ "$MODE" = upload ]; then
  OUT="$PWD/build/testflight"; METHOD=app-store-connect; PROVISIONING=(-allowProvisioningUpdates)
else
  OUT="$PWD/build/rehearsal"; METHOD=debugging; PROVISIONING=()
fi
# An upload starts from nothing; a rehearsal reuses compiled files to finish sooner.
[ "$MODE" = rehearse ] || rm -rf "$OUT"
rm -rf "$OUT/PaceLeft.xcarchive" "$OUT/export" "$OUT/unpacked"
mkdir -p "$OUT"
ARCHIVE="$OUT/PaceLeft.xcarchive"

# Runs a command with its output in a log, and shows the end of the log only if it fails.
logged() {
  local log="$OUT/$1.log"; shift
  "$@" >"$log" 2>&1 || { tail -40 "$log" >&2; fail "failed; full log: $log"; }
}

export_archive() { # log name, destination (export or upload)
  cat >"$OUT/$1.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>$METHOD</string>
	<key>destination</key><string>$2</string>
	<key>signingStyle</key><string>automatic</string>
	<key>teamID</key><string>$TEAM</string>
	<key>iCloudContainerEnvironment</key><string>Production</string>
	<key>manageAppVersionAndBuildNumber</key><true/>
</dict>
</plist>
PLIST
  logged "$1" xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/$1" \
    -exportOptionsPlist "$OUT/$1.plist" ${PROVISIONING[@]+"${PROVISIONING[@]}"}
}

step "Archiving PaceLeft $VERSION"
logged archive xcodebuild archive -project "$PROJECT" -scheme PaceLeft -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$OUT/DerivedData" -archivePath "$ARCHIVE"

step "Exporting with the '$METHOD' signature"
export_archive export export

# --- Checks -----------------------------------------------------------------------------------

read_plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true; }

check_bundle() { # bundle, expected bundle id
  local bundle="$1" name entitlements="$OUT/entitlements.plist" info
  name=$(basename "$bundle")
  [ -d "$bundle" ] || fail "$name is missing"
  codesign --verify --strict "$bundle" || fail "the signature of $name is not valid"
  info=$(codesign -dvv "$bundle" 2>&1)
  grep -q "^TeamIdentifier=$TEAM$" <<<"$info" || fail "$name is signed by another team"
  codesign -d --entitlements - --xml "$bundle" 2>/dev/null >"$entitlements" || fail "$name has no entitlements"
  [ "$(read_plist "$entitlements" com.apple.developer.icloud-container-environment)" = Production ] \
    || fail "$name does not use CloudKit production"
  [ "$(read_plist "$entitlements" com.apple.developer.icloud-container-identifiers:0)" = "$CONTAINER" ] \
    || fail "$name has the wrong iCloud container"
  [ "$(read_plist "$entitlements" com.apple.security.application-groups:0)" = "$APP_GROUP" ] \
    || fail "$name has the wrong App Group"
  if [ "$MODE" = upload ]; then
    grep -q '^Authority=Apple Distribution: ' <<<"$info" || fail "$name has no distribution signature"
    [ "$(read_plist "$entitlements" get-task-allow)" != true ] || fail "$name allows debugging"
  fi
  rm -f "$entitlements"
  [ "$(read_plist "$bundle/Info.plist" CFBundleIdentifier)" = "$2" ] || fail "$name has the wrong bundle id"
  [ "$(read_plist "$bundle/Info.plist" CFBundleShortVersionString)" = "$VERSION" ] || fail "$name has the wrong version"
  # App Store Connect refuses apps that use these APIs without saying why.
  [ -n "$(read_plist "$bundle/PrivacyInfo.xcprivacy" NSPrivacyAccessedAPITypes:0)" ] \
    || fail "$name has no privacy manifest"
  if LC_ALL=C grep -rqF -e "$HOME" -e "$ROOT" "$bundle"; then
    fail "$name contains a path from this Mac"
  fi
}

step "Checking the app and widget"
unzip -q "$OUT/export/PaceLeft.ipa" -d "$OUT/unpacked"
APP="$OUT/unpacked/Payload/PaceLeft.app"
WIDGETS="$APP/PlugIns/PaceLeftWidgets.appex"
check_bundle "$APP" "$BUNDLE_ID"
check_bundle "$WIDGETS" "$BUNDLE_ID.widgets"
[ "$(read_plist "$APP/Info.plist" CFBundleVersion)" = "$(read_plist "$WIDGETS/Info.plist" CFBundleVersion)" ] \
  || fail "the app and widget have different build numbers"
[ "$(read_plist "$APP/Info.plist" ITSAppUsesNonExemptEncryption)" = false ] \
  || fail "the encryption answer is missing from Info.plist"
rm -rf "$OUT/unpacked"
echo "  signatures, CloudKit production, App Group, privacy manifests, versions: ok"

if [ "$MODE" = rehearse ]; then
  step "Rehearsal finished"
  echo "  Not covered: the distribution signature and Apple's own checks after an upload."
  echo "  Don't share this build: its development profile lists your devices."
  exit 0
fi

# --- Upload -----------------------------------------------------------------------------------

step "Uploading to App Store Connect"
export_archive upload upload

step "PaceLeft $VERSION is uploaded"
echo "  Apple processes it first, and emails you about any problem."
echo "  Then open TestFlight in App Store Connect: https://appstoreconnect.apple.com"
