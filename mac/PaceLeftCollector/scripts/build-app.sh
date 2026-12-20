#!/bin/sh
# Builds PaceLeft.app (menu bar app + bundled collector) into mac/PaceLeftCollector/build/.
# Signs ad hoc for local use. For a download other people can open, use release-app.sh
# (docs/build.md).
#
#   scripts/build-app.sh            # build/PaceLeft.app
#   PACELEFT_MAC_BUNDLE_ID=... scripts/build-app.sh
set -eu

cd "$(dirname "$0")/.."
PACKAGE_DIR=$(pwd)
VERSION=0.1.1

# Bundle id: explicit, else the iOS id from Local.xcconfig + ".mac", else a placeholder.
if [ -z "${PACELEFT_MAC_BUNDLE_ID:-}" ]; then
  LOCAL=../../ios/Config/Local.xcconfig
  BASE=$( [ -f "$LOCAL" ] && sed -n 's/^PACELEFT_BUNDLE_ID *= *//p' "$LOCAL" | head -1 || true )
  PACELEFT_MAC_BUNDLE_ID="${BASE:-com.example.paceleft}.mac"
fi

swift build -c release --product PaceLeftMenuBar
swift build -c release --product paceleft-collector
BIN=$(swift build -c release --show-bin-path)

APP="$PACKAGE_DIR/build/PaceLeft.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/ko.lproj"
cp "$BIN/PaceLeftMenuBar" "$APP/Contents/MacOS/PaceLeftMenuBar"
cp "$BIN/paceleft-collector" "$APP/Contents/MacOS/paceleft-collector"
cp ../Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf '"CFBundleName" = "PaceLeft";\n' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
printf '"CFBundleName" = "PaceLeft";\n' > "$APP/Contents/Resources/ko.lproj/InfoPlist.strings"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
	<key>CFBundleDisplayName</key><string>PaceLeft</string>
	<key>CFBundleExecutable</key><string>PaceLeftMenuBar</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIdentifier</key><string>$PACELEFT_MAC_BUNDLE_ID</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>PaceLeft</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$VERSION</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>LSUIElement</key><true/>
	<key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

# Helper first, then the app. Ad hoc: runs on this Mac only.
codesign --force --sign - --options runtime --identifier "$PACELEFT_MAC_BUNDLE_ID.collector" "$APP/Contents/MacOS/paceleft-collector"
codesign --force --sign - --options runtime "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
