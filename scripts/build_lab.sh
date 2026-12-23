#!/bin/sh
# Builds the practice apps into build/lab. They are test fixtures and are not part of the product.
set -eu
cd "$(dirname "$0")/.."
swift build -c "${CONFIG:-debug}" --product SpaceWalkLab >/dev/null
BIN="$(swift build -c "${CONFIG:-debug}" --show-bin-path)/SpaceWalkLab"
OUT="$PWD/build/lab"
LOG="${LAB_LOG:-$OUT/lab.jsonl}"
mkdir -p "$OUT"
for s in trains:Trains letters:Letters charts:Charts drawers:Drawers scribbles:Scribbles controls:Controls; do
  id="${s%%:*}"; name="${s##*:}"; app="$OUT/$name.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$BIN" "$app/Contents/MacOS/$name"
  cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.spacewalk.lab.$id</string><key>CFBundleName</key><string>$name</string><key>CFBundleExecutable</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string><key>NSHighResolutionCapable</key><true/>
<key>LabScene</key><string>$id</string><key>LabLog</key><string>$LOG</string>
</dict></plist>
P
  codesign --force -s - "$app" 2>/dev/null
done
echo "$OUT"
