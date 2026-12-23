#!/bin/sh
# Runs the benchmark as a signed bundle, so it can use the keys saved in SpaceWalk without asking for the Mac password.
#   scripts/bench.sh run anthropic --trials 3
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product spacewalk-bench >&2
APP="build/bench/SpaceWalkBench.app"; rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/XPCServices"
cp "$(swift build -c release --show-bin-path)/spacewalk-bench" "$APP/Contents/MacOS/SpaceWalk"
cp -R KeyHolder/SpaceWalkKeys.xpc "$APP/Contents/XPCServices/"
sed "s/@VERSION@/${BENCH_VERSION:-bench}/g; s/app.spacewalk.mac</app.spacewalk.bench</" packaging/Info.plist > "$APP/Contents/Info.plist"
ID="${SIGN_IDENTITY:-$(security find-identity -p codesigning | awk '/"SpaceWalk Local Signing"/ {print $2; exit}')}"
# Same identifier as the app: the key holder gives a key only to what was signed like the app that saved it.
codesign --force --options runtime -i app.spacewalk.mac -s "${ID:--}" "$APP" 2>/dev/null
exec "$APP/Contents/MacOS/SpaceWalk" "$@"
