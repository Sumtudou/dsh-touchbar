#!/bin/zsh
# Builds "DSH Touch Bar.app" from Sources/main.swift.
#
# Usage:
#   ./build.sh                  # universal app (Apple Silicon + Intel)
#   ./build.sh --dist           # + dist/DSH-TouchBar-<version>-universal.zip and .sha256
#   ARCHS=arm64 ./build.sh      # single slice, for fast local iteration
#   MIN_MACOS=13.0 ./build.sh   # raise the deployment target
set -euo pipefail
cd "$(dirname "$0")"

ROOT="$(cd .. && pwd)"
APP="DSH Touch Bar.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUILD_ROOT=".build"
DIST="$ROOT/dist"
ARCHS="${ARCHS:-arm64 x86_64}"
MIN_MACOS="${MIN_MACOS:-12.0}"

rm -rf "$APP" "$BUILD_ROOT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$BUILD_ROOT"

typeset -a slices
for arch in ${=ARCHS}; do
  out="$BUILD_ROOT/dsh-touchbar-$arch"
  echo "compiling $arch (macOS $MIN_MACOS)"
  swiftc -O -target "$arch-apple-macos$MIN_MACOS" -o "$out" Sources/main.swift
  slices+=("$out")
done

BIN="$APP/Contents/MacOS/dsh-touchbar"
if (( ${#slices} == 1 )); then
  cp "${slices[1]}" "$BIN"
else
  lipo -create "${slices[@]}" -output "$BIN"
fi
chmod +x "$BIN"

if [[ -f "Resources/AppIcon.icns" ]]; then
  cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>DSH Touch Bar</string>
  <key>CFBundleDisplayName</key><string>DSH Touch Bar</string>
  <key>CFBundleIdentifier</key><string>dev.jay.dsh-touchbar</string>
  <key>CFBundleExecutable</key><string>dsh-touchbar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License — https://github.com/Sumtudou/dsh-touchbar</string>
</dict>
</plist>
PLIST

# Ad-hoc signature keeps Gatekeeper quiet for a locally built app. It is not a
# Developer ID signature, so a browser download still needs the quarantine flag
# cleared — scripts/install.sh does that.
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

if [[ "${1:-}" == "--dist" ]]; then
  mkdir -p "$DIST"
  ZIP="$DIST/DSH-TouchBar-$VERSION-universal.zip"
  rm -f "$ZIP" "$ZIP.sha256"
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
  (cd "$DIST" && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
  echo "dist: $ZIP"
  echo "sha256: $(cut -d ' ' -f 1 "$ZIP.sha256")"
fi

echo "built: $(pwd)/$APP ($(lipo -archs "$BIN")) v$VERSION"
