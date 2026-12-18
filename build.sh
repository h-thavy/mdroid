#!/bin/bash
# Builds Mdroid.app and Mdroid.zip (the release asset) into ./build. Usage: ./build.sh [--install]  (--install copies it to /Applications)
set -euo pipefail
cd "$(dirname "$0")"

SERVER_VERSION=5.0.1
# App version: VERSION=2.0.0 ./build.sh, otherwise the latest git tag.
VERSION=${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')}
VERSION=${VERSION:-2.0.0}
SERVER_SHA256=764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536
SERVER=Resources/scrcpy-server

if [ ! -f "$SERVER" ] || [ "$(shasum -a 256 "$SERVER" | cut -d' ' -f1)" != "$SERVER_SHA256" ]; then
  echo "Downloading scrcpy-server v$SERVER_VERSION…"
  curl -fsSL -o "$SERVER" "https://github.com/Genymobile/scrcpy/releases/download/v$SERVER_VERSION/scrcpy-server-v$SERVER_VERSION"
  echo "$SERVER_SHA256  $SERVER" | shasum -a 256 -c -
fi

if swift build -c release --arch arm64 --arch x86_64; then
  BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Mdroid
else
  swift build -c release
  BIN=$(swift build -c release --show-bin-path)/Mdroid
fi

APP="build/Mdroid.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Mdroid"
cp "$SERVER" "$APP/Contents/Resources/scrcpy-server"
cp Resources/scrcpy-LICENSE "$APP/Contents/Resources/scrcpy-LICENSE"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

# Bundle the lightweight Swift iOS Control Runner project (used for on-demand iOS touch & keyboard control)
if [ -d "IOSControlRunner" ]; then
  rsync -a --exclude 'xcuserdata' --exclude 'build' --exclude '.DS_Store' \
    IOSControlRunner "$APP/Contents/Resources/"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Mdroid</string>
  <key>CFBundleDisplayName</key><string>Mdroid</string>
  <key>CFBundleIdentifier</key><string>dev.mdroid.app</string>
  <key>CFBundleExecutable</key><string>Mdroid</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSCameraUsageDescription</key><string>Mdroid uses macOS external video capture to mirror USB-connected iPhones and iPads at 60fps.</string>
  <key>NSMicrophoneUsageDescription</key><string>Mdroid uses macOS external audio capture to play sound from USB-connected iPhones and iPads.</string>
  <key>NSHumanReadableCopyright</key><string>Uses scrcpy-server (Apache-2.0, Genymobile)</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || true
rm -f build/Mdroid.zip
ditto -c -k --keepParent "$APP" build/Mdroid.zip
echo "Built $APP ($(du -sh "$APP" | cut -f1)) and build/Mdroid.zip ($(du -sh build/Mdroid.zip | cut -f1))"

if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/Mdroid.app"
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Mdroid.app"
fi
