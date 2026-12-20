#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

printf '\n=============================================\n'
printf '        VPMusic - macOS App Builder\n'
printf '=============================================\n\n'

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo 'This app can only be built on macOS.'
  exit 1
fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo 'Swift compiler not found. Install Apple Command Line Tools:'
  echo '  xcode-select --install'
  exit 1
fi
if [[ ! -f VPMusic.swift ]]; then
  echo 'Missing VPMusic.swift. Keep the source files together.'
  exit 1
fi

# Build in a temporary directory so failed builds cannot leave a broken VPMusic.app.
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vpmusic-build.XXXXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT
APP="$BUILD_DIR/VPMusic.app"
MACOS="$APP/Contents/MacOS"
RESOURCES="$APP/Contents/Resources"
mkdir -p "$MACOS" "$RESOURCES"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>VPMusic</string>
  <key>CFBundleIdentifier</key><string>com.vpmusic.player</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>VPMusic</string>
  <key>CFBundleDisplayName</key><string>VPMusic</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.2</string>
  <key>CFBundleVersion</key><string>5</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleIconFile</key><string>VPMusic</string>
</dict>
</plist>
PLIST

printf 'Checking Swift source syntax...\n'
xcrun swiftc -frontend -parse VPMusic.swift
printf 'Compiling native Swift app...\n'
xcrun swiftc -swift-version 5 -O -parse-as-library -target "$(uname -m)-apple-macos12.0" \
  -framework SwiftUI -framework AppKit -framework AVFoundation -framework MediaPlayer \
  VPMusic.swift -o "$MACOS/VPMusic"

if [[ -f VPMusicIcon.png ]]; then
  printf 'Creating macOS app icon...\n'
  ICONSET="$BUILD_DIR/VPMusic.iconset"
  mkdir -p "$ICONSET"
  for sz in 16 32 128 256 512; do
    sips -s format png -z "$sz" "$sz" VPMusicIcon.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    double=$((sz * 2))
    sips -s format png -z "$double" "$double" VPMusicIcon.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$RESOURCES/VPMusic.icns"
fi

# Ad-hoc signing works without a paid Apple developer account.
printf 'Signing app locally...\n'
codesign --force --sign - "$APP"

# Only replace any previous app after compile, icon generation and signing succeeded.
DEST="$PWD/VPMusic.app"
if [[ -d "$DEST" ]]; then
  BACKUP="$PWD/VPMusic.previous.app"
  rm -rf "$BACKUP"
  mv "$DEST" "$BACKUP"
  if ! mv "$APP" "$DEST"; then
    mv "$BACKUP" "$DEST"
    echo 'Could not install the new app; previous build was restored.'
    exit 1
  fi
  rm -rf "$BACKUP"
else
  mv "$APP" "$DEST"
fi

printf '\nBUILD COMPLETE!\n\nApp created at:\n  %s\n\n' "$DEST"
printf 'Drag VPMusic.app into Applications (quit any old copy first).\n'
open -R "$DEST"
if [[ -t 0 ]]; then
  read -r -p 'Press Return to close this window...' _ || true
fi
