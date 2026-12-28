#!/bin/zsh
# Packages Lagoon for other people: a clean release build, zipped into
# ./dist/Lagoon-<version>.zip, ready to attach to a GitHub Release.
#
#   scripts/package.sh
#
# The app is signed with your "Lagoon Local" identity. Installed copies only
# accept updates signed by it (LagoonUpdateCertificate in Support/Info.plist),
# and it lets people keep their privacy permissions between versions. It isn't
# an Apple identity, so people open the first download once with Open Anyway
# or by clearing quarantine; see the README.
#
# With an Apple Developer account, sign and notarize so it opens with a
# plain double-click:
#
#   LAGOON_DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
#   LAGOON_NOTARY_PROFILE=lagoon scripts/package.sh
#
# Copies already installed accept only the old certificate, so change
# LagoonUpdateCertificate and expect one update by hand when you switch.
#
# Make the notary profile once with:
#   xcrun notarytool store-credentials lagoon --apple-id you@example.com --team-id TEAMID
set -euo pipefail

ROOT="${0:A:h:h}"
APP="$ROOT/build/Lagoon.app"
DIST="$ROOT/dist"
DEV_ID="${LAGOON_DEVELOPER_ID:-}"
PROFILE="${LAGOON_NOTARY_PROFILE:-}"

"$ROOT/scripts/build-app.sh" release

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
ZIP="$DIST/Lagoon-$VERSION.zip"
mkdir -p "$DIST"
rm -f "$ZIP"

if [[ -n "$DEV_ID" ]]; then
  echo "▸ signing with $DEV_ID"
  codesign --force --timestamp --options runtime --sign "$DEV_ID" \
    "$APP/Contents/Frameworks/MediaRemoteBridge.dylib"
  codesign --force --timestamp --options runtime \
    --entitlements "$ROOT/Support/Lagoon.entitlements" --sign "$DEV_ID" "$APP"
  codesign --verify --strict --deep "$APP"

  if [[ -n "$PROFILE" ]]; then
    echo "▸ notarizing (a few minutes)"
    ditto -c -k --keepParent "$APP" "$ZIP"
    xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
  else
    echo "▸ skipping notarization (set LAGOON_NOTARY_PROFILE)"
  fi
fi

PIN=$(/usr/libexec/PlistBuddy -c "Print :LagoonUpdateCertificate" "$APP/Contents/Info.plist")
if ! codesign --verify --strict --deep -R="identifier \"app.lagoon.Lagoon\" and certificate leaf = H\"$PIN\"" "$APP"; then
  echo "✗ not signed with the certificate in LagoonUpdateCertificate: Lagoon would refuse this update" >&2
  exit 1
fi

echo "▸ zipping"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
echo "✓ $ZIP ($(du -h "$ZIP" | cut -f1 | xargs))"
