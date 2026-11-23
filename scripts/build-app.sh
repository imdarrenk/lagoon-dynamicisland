#!/bin/zsh
# Builds DynamicLake.app with the Swift command-line tools (no Xcode needed).
#
#   scripts/build-app.sh            # release build into ./build/DynamicLake.app
#   scripts/build-app.sh debug      # debug build
#   scripts/build-app.sh release --run   # build, then (re)launch the app
#
# Signing: if a code-signing identity named "Dynamic Lake Local" exists
# (see scripts/setup-signing.sh) it is used, so macOS privacy permissions
# (Accessibility etc.) survive rebuilds. Otherwise the app is ad-hoc signed.
set -euo pipefail

ROOT="${0:A:h:h}"
CONFIG="${1:-release}"
RUN="${2:-}"
APP="$ROOT/build/DynamicLake.app"
IDENTITY_NAME="${DL_SIGN_IDENTITY:-Dynamic Lake Local}"
# Build products live outside ~/Documents: synced folders corrupt SwiftPM's build database.
SCRATCH="${DL_SCRATCH:-$HOME/Library/Caches/DynamicLake/.build}"

cd "$ROOT"
echo "▸ swift build ($CONFIG)"
swift build -c "$CONFIG" --arch arm64 --scratch-path "$SCRATCH"
BIN="$(swift build -c "$CONFIG" --arch arm64 --scratch-path "$SCRATCH" --show-bin-path)/DynamicLake"

echo "▸ assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/DynamicLake"

# Now Playing bridge: a small dylib that /usr/bin/perl loads to reach
# MediaRemote (macOS 15.4+ only answers platform-signed processes).
echo "▸ compiling MediaRemote bridge"
clang -dynamiclib -fobjc-arc -O2 -arch arm64 -mmacosx-version-min=14.0 \
  -framework Foundation "$ROOT/Bridge/MediaRemoteBridge.m" \
  -o "$APP/Contents/Frameworks/MediaRemoteBridge.dylib"
cp "$ROOT/Bridge/mediaremote.pl" "$APP/Contents/Resources/mediaremote.pl"
cp "$ROOT/Support/Info.plist" "$APP/Contents/Info.plist"
[[ -d "$ROOT/Support/Resources" ]] && cp -R "$ROOT/Support/Resources/." "$APP/Contents/Resources/" || true

if security find-identity -p codesigning 2>/dev/null | grep -q "\"$IDENTITY_NAME\""; then
  echo "▸ signing with \"$IDENTITY_NAME\""
  codesign --force --timestamp=none --sign "$IDENTITY_NAME" "$APP/Contents/Frameworks/MediaRemoteBridge.dylib"
  codesign --force --deep --options runtime --timestamp=none \
    --entitlements "$ROOT/Support/DynamicLake.entitlements" \
    --sign "$IDENTITY_NAME" "$APP"
else
  echo "▸ ad-hoc signing (run scripts/setup-signing.sh for a stable identity)"
  codesign --force --sign - "$APP/Contents/Frameworks/MediaRemoteBridge.dylib"
  codesign --force --deep --entitlements "$ROOT/Support/DynamicLake.entitlements" --sign - "$APP"
fi

echo "✓ built $APP"

if [[ "$RUN" == "--run" ]]; then
  pkill -x DynamicLake 2>/dev/null || true
  sleep 0.3
  open "$APP"
  echo "✓ launched"
fi
