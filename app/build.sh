#!/bin/zsh
# Builds DSH Touch Bar.app from Sources/main.swift.
# Usage: ./build.sh   (output: ./DSH Touch Bar.app)
set -euo pipefail
cd "$(dirname "$0")"

APP="DSH Touch Bar.app"
BIN="$APP/Contents/MacOS/dsh-touchbar"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -target arm64-apple-macos13.0 -o "$BIN" Sources/main.swift

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>DSH Touch Bar</string>
  <key>CFBundleDisplayName</key><string>DSH Touch Bar</string>
  <key>CFBundleIdentifier</key><string>dev.jay.dsh-touchbar</string>
  <key>CFBundleExecutable</key><string>dsh-touchbar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature keeps Gatekeeper quiet for a locally built app.
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "built: $(pwd)/$APP"
