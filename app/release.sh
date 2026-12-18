#!/bin/bash
# Makes a signed, notarized Tracewell-<version>.dmg in app/dist/ that anyone can download and open.
#
# One-time setup (needs an Apple Developer Program membership):
#   1. Create a "Developer ID Application" certificate (Xcode → Settings → Accounts → Manage Certificates).
#   2. Store notarization credentials in the keychain, either with an app-specific password:
#        xcrun notarytool store-credentials tracewell-notary --apple-id you@example.com --team-id TEAMID
#      or with an App Store Connect API key:
#        xcrun notarytool store-credentials tracewell-notary --key AuthKey_XXXX.p8 --key-id XXXX --issuer <issuer-uuid>
# Then:
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" VERSION=1.0.0 BUILD=1 ./release.sh
#
# The app is notarized and stapled first, so it opens offline even after it's copied out of the DMG;
# then the DMG is signed, notarized and stapled too. Without DEVELOPER_ID it stops after an unsigned
# DMG, which only opens on this Mac.
set -euo pipefail
cd "$(dirname "$0")"
NOTARY_PROFILE="${NOTARY_PROFILE:-tracewell-notary}"

if [ -n "${DEVELOPER_ID:-}" ]; then
  # Fail before the slow parts if the certificate or credentials are missing.
  security find-identity -v -p codesigning | grep -qF "$DEVELOPER_ID" \
    || { echo "No signing identity named: $DEVELOPER_ID"; exit 1; }
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null \
    || { echo "No notarization credentials in the keychain profile '$NOTARY_PROFILE' (see the top of this script)."; exit 1; }
fi

# Sends a file to Apple and waits. Stops, with Apple's log, unless it comes back "Accepted".
notarize() {
  local out id status
  out="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
  id="$(/usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1])["id"])' "$out")"
  status="$(/usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1])["status"])' "$out")"
  echo "  $status ($id)"
  if [ "$status" != "Accepted" ]; then
    xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" || true
    exit 1
  fi
}

./build.sh release
APP="dist/Tracewell.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="dist/Tracewell-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

if [ -n "${DEVELOPER_ID:-}" ]; then
  echo "Notarizing the app…"
  ditto -c -k --keepParent "$APP" "$STAGE/Tracewell.zip"
  notarize "$STAGE/Tracewell.zip"
  xcrun stapler staple "$APP"
  rm "$STAGE/Tracewell.zip"
fi

mkdir "$STAGE/dmg"
ditto "$APP" "$STAGE/dmg/Tracewell.app"
ln -s /Applications "$STAGE/dmg/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Tracewell" -srcfolder "$STAGE/dmg" -fs HFS+ -format UDZO -ov "$DMG"

if [ -z "${DEVELOPER_ID:-}" ]; then
  echo "Made $DMG, but it isn't signed or notarized: set DEVELOPER_ID to make one other Macs will open."
  exit 0
fi

echo "Notarizing the disk image…"
codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

echo "Checking…"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
spctl --assess --type execute --verbose "$APP"
(cd dist && shasum -a 256 "$(basename "$DMG")") | tee "$DMG.sha256"
echo "Ready to publish: $DMG"
