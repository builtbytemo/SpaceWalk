#!/bin/sh
# SpaceWalk's tests, plus the retained Freefall suites. Works with Command Line Tools only.
#   scripts/test.sh                 everything that needs no permission
#   SPACEWALK_LIVE=1 scripts/test.sh   also the tests that drive the lab app (Accessibility needed)
set -eu
export FREEFALL_KEYCHAIN_SERVICE="${FREEFALL_KEYCHAIN_SERVICE:-app.spacewalk.tests}"
cd "$(dirname "$0")/.."
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
if [ -d "$F/Testing.framework" ] && ! xcrun --show-sdk-platform-path >/dev/null 2>&1; then
  exec swift test -Xswiftc -F -Xswiftc "$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@"
fi
exec swift test "$@"
