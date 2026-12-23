#!/bin/sh
# Rebuilds KeyHolder/SpaceWalkKeys.xpc from KeyHolder/main.c. The built copy is kept in the repository on purpose:
# it has to stay the same, byte for byte, or people must enter their keys again. See docs/SIGNING.md.
#   scripts/build_keyholder.sh <folder>     build a copy there, to compare
set -eu
cd "$(dirname "$0")/.."
OUT="${1:-KeyHolder}/SpaceWalkKeys.xpc"
rm -rf "$OUT"; mkdir -p "$OUT/Contents/MacOS"
cp KeyHolder/Info.plist "$OUT/Contents/Info.plist"
clang -Os -Wall -Wextra -Werror -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 -framework CoreFoundation -framework Security -o "$OUT/Contents/MacOS/SpaceWalkKeys" KeyHolder/main.c
strip -x "$OUT/Contents/MacOS/SpaceWalkKeys"
codesign --force --options runtime -i app.spacewalk.mac.keys -s - "$OUT"
