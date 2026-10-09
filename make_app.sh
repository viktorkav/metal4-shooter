#!/bin/bash
# Empacota o executável SwiftPM em um .app nativo (Dock, ativação, retina).
set -euo pipefail
cd "$(dirname "$0")"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app}"
swift build "$@"
BUILD_DIR=$(swift build "$@" --show-bin-path)

APP=StarFox.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD_DIR/StarFox" "$APP/Contents/MacOS/StarFox"
ditto "$BUILD_DIR/StarFox_StarFox.bundle" "$APP/Contents/Resources/StarFox_StarFox.bundle"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>StarFox</string>
    <key>CFBundleIdentifier</key><string>com.kimi.starfox</string>
    <key>CFBundleName</key><string>StarFox</string>
    <key>CFBundleDisplayName</key><string>Star Kimi K3</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST
echo "OK: $APP pronto. Rode com: open $APP"
