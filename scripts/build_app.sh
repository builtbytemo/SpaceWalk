#!/bin/sh
# Builds build/SpaceWalk.app and build/SpaceWalk-<version>.dmg. Needs only Command Line Tools for Xcode.
#   SIGN_IDENTITY="Developer ID Application: …" scripts/build_app.sh   signs for sharing (then notarize)
#   scripts/build_app.sh                                               for this Mac: the "SpaceWalk Local Signing" certificate if there is one, else ad hoc
set -eu
cd "$(dirname "$0")/.."
VERSION="${VERSION:-0.1.4}"
#   SPACEWALK_HOOKS=1 scripts/build_app.sh    test build with timing and filming hooks, in build/hooks. Never share it.
if [ "${SPACEWALK_HOOKS:-}" = 1 ]; then OUT="$PWD/build/hooks"; SP="$PWD/.build-hooks"; else OUT="$PWD/build"; SP="$PWD/.build"; fi
swift build -c release --product SpaceWalk --scratch-path "$SP"
BIN="$(swift build -c release --show-bin-path --scratch-path "$SP")/SpaceWalk"
APP="$OUT/SpaceWalk.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SpaceWalk"
strip -x "$APP/Contents/MacOS/SpaceWalk" 2>/dev/null || true
swift scripts/make_icon.swift "$APP/Contents/Resources/AppIcon.icns"
cp Vendor/freefall/LICENSE "$APP/Contents/Resources/LICENSE-freefall"; cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
sed "s/@VERSION@/$VERSION/g" packaging/Info.plist > "$APP/Contents/Info.plist"
[ "${SPACEWALK_HOOKS:-}" = 1 ] && plutil -replace CFBundleIdentifier -string app.spacewalk.hooks "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
# macOS ties permissions to the signature. A certificate that stays on this Mac keeps them across rebuilds.
if [ -z "${SIGN_IDENTITY:-}" ]; then
  SIGN_IDENTITY="$(security find-identity -p codesigning | awk '/"SpaceWalk Local Signing"/ {print $2; exit}')"
fi
codesign --force --options runtime --entitlements packaging/SpaceWalk.entitlements -s "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
[ "${SPACEWALK_HOOKS:-}" = 1 ] && { echo "$APP"; exit 0; }
STAGE="$(mktemp -d)"; cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
rm -f "build/SpaceWalk-$VERSION.dmg"
hdiutil create -quiet -volname SpaceWalk -srcfolder "$STAGE" -format UDZO "build/SpaceWalk-$VERSION.dmg"
rm -rf "$STAGE"
echo "$APP"
