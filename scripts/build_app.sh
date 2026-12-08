#!/bin/zsh
# Compila EmuTouch y genera EmuTouch.app (firmada ad hoc) en ./dist
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=dist/EmuTouch.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/EmuTouch "$APP/Contents/MacOS/EmuTouch"
cp .build/release/emutouch-cli dist/emutouch-cli
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.eliaxs1900.EmuTouch</string>
  <key>CFBundleName</key><string>EmuTouch</string>
  <key>CFBundleDisplayName</key><string>EmuTouch</string>
  <key>CFBundleExecutable</key><string>EmuTouch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <!-- Declara la app como nativa táctil: recibe toques directos sin emulación de ratón -->
  <key>NSIsTouchNative</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "$APP"
echo "Listo: $PWD/$APP"
