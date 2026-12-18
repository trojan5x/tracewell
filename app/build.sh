#!/bin/bash
# Builds Tracewell.app into app/dist/.
#   ./build.sh [debug|release]
# Environment:
#   VERSION=1.0.0 BUILD=12      version shown in Finder and Settings (defaults 0.1.0 / 1)
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"
#                               signs for distribution; without it the app is signed for this Mac only.
# Both kinds of signature use the hardened runtime, so local builds behave like the released one.
set -euo pipefail
cd "$(dirname "$0")"
CONFIG="${1:-release}"
VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-1}"
swift build -c "$CONFIG" 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\]" || true
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Tracewell"
[ -x "$BIN" ] || { echo "Build failed"; exit 1; }

APP="dist/Tracewell.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Tracewell"
cp ../engine/server.py Resources/canvas.html Resources/AppIcon.icns Resources/models.lock.json Resources/ThirdPartyNotices.txt "$APP/Contents/Resources/"
cp -R Resources/locks "$APP/Contents/Resources/locks"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Tracewell</string>
  <key>CFBundleDisplayName</key><string>Tracewell</string>
  <key>CFBundleIdentifier</key><string>app.tracewell.mac</string>
  <key>CFBundleExecutable</key><string>Tracewell</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) The Tracewell Authors. Apache License 2.0. Models and packages are under their own licences.</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSArchitecturePriority</key><array><string>arm64</string></array>
  <key>LSRequiresNativeExecution</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

if [ -n "${DEVELOPER_ID:-}" ]; then
  codesign --force --options runtime --timestamp --entitlements Tracewell.entitlements --sign "$DEVELOPER_ID" "$APP"
  echo "Signed with $DEVELOPER_ID"
else
  codesign --force --options runtime --entitlements Tracewell.entitlements --sign - "$APP" >/dev/null 2>&1
fi
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION, build $BUILD)"
